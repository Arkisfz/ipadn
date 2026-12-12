import Compression
import Foundation

// Minimal stand-ins for iPadn app-wide helpers used by NativeInstaller.swift.
// LiteInstaller is Chinese-only, so AppText returns the source string as-is.
enum ToolError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

enum AppText {
    static func text(_ value: String.LocalizationValue) -> String {
        String(localized: value)
    }
}

enum LocalResources {
    static var isPreview: Bool { false }
}

final class InstallLog: @unchecked Sendable {
    static let shared = InstallLog()
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        lines.append(line)
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
    }
    var text: String {
        lock.lock(); defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}

/// Reads bundle ID / name / version from an IPA's Payload/*.app/Info.plist
/// with a minimal ZIP reader (stored + deflate entries only).
enum IPAInfo {
    struct Info: Equatable {
        let bundleID: String
        let name: String
        let version: String
        let build: String
    }

    static func read(_ url: URL) throws -> Info {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let plistData = try entry(in: data, matching: { name in
            let parts = name.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app")
                && parts[2] == "Info.plist"
        }) else {
            throw ToolError.message("这个文件不是有效的 IPA 安装包。")
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else {
            throw ToolError.message("无法读取安装包信息。")
        }
        let name = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String) ?? bundleID
        let version = (plist["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (plist["CFBundleVersion"] as? String) ?? "?"
        return Info(bundleID: bundleID, name: name, version: version, build: build)
    }

    private static func entry(in data: Data, matching: (String) -> Bool) throws -> Data? {
        func u16(_ offset: Int) -> Int {
            Int(data[offset]) | Int(data[offset + 1]) << 8
        }
        func u32(_ offset: Int) -> Int {
            Int(data[offset]) | Int(data[offset + 1]) << 8
                | Int(data[offset + 2]) << 16 | Int(data[offset + 3]) << 24
        }
        // End of central directory record, searched from the tail.
        let minSize = 22
        guard data.count >= minSize else { return nil }
        var eocd: Int?
        let start = max(0, data.count - minSize - 65536)
        var i = data.count - minSize
        while i >= start {
            if u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard let eocd else { return nil }
        var cursor = u32(eocd + 16) // central directory offset
        let count = u16(eocd + 10)
        for _ in 0..<count {
            guard cursor + 46 <= data.count, u32(cursor) == 0x02014b50 else { return nil }
            let method = u16(cursor + 10)
            let compressedSize = u32(cursor + 20)
            let uncompressedSize = u32(cursor + 24)
            let nameLength = u16(cursor + 28)
            let extraLength = u16(cursor + 30)
            let commentLength = u16(cursor + 32)
            let localOffset = u32(cursor + 42)
            let nameStart = cursor + 46
            let name = String(decoding: data[nameStart..<nameStart + nameLength], as: UTF8.self)
            if matching(name) {
                guard localOffset + 30 <= data.count, u32(localOffset) == 0x04034b50 else { return nil }
                let localName = u16(localOffset + 26)
                let localExtra = u16(localOffset + 28)
                let bodyStart = localOffset + 30 + localName + localExtra
                let body = data[bodyStart..<bodyStart + compressedSize]
                if method == 0 { return Data(body) }
                guard method == 8, uncompressedSize > 0, uncompressedSize < 16 * 1024 * 1024 else { return nil }
                var output = Data(count: uncompressedSize)
                let written = output.withUnsafeMutableBytes { dst in
                    body.withUnsafeBytes { src in
                        compression_decode_buffer(
                            dst.baseAddress!.assumingMemoryBound(to: UInt8.self), uncompressedSize,
                            src.baseAddress!.assumingMemoryBound(to: UInt8.self), compressedSize,
                            nil, COMPRESSION_ZLIB)
                    }
                }
                guard written == uncompressedSize else { return nil }
                return output
            }
            cursor = nameStart + nameLength + extraLength + commentLength
        }
        return nil
    }
}
