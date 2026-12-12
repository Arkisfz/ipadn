import AVFoundation
import Foundation
import UIKit
@preconcurrency import UserNotifications

// Adapted from iPadn (GPL-2.0, https://github.com/mengangs/ipadn)
// OnDevicePairing.swift, without Live Activity: creates the pairing file on
// the device itself (iOS 27+). The app advertises itself as a computer over
// Bonjour; the user picks it in Settings > Privacy & Security > Developer
// Mode and types the code shown here (also sent as a notification, since the
// user is in Settings when the code appears).
@MainActor
final class OnDevicePairing: ObservableObject {
    enum Phase: Equatable {
        case idle
        case waiting
        case connected
        case code(String)
        case finished
        case failed(String)
    }
    @Published private(set) var phase = Phase.idle

    static var isSupported: Bool {
        if #available(iOS 27.0, *) { return NativeInstaller.pairingIsAvailable }
        return false
    }
    static let hostName = "LiteInstaller"
    static let serviceType = "_remotepairing-pairable-host._tcp."

    private var service: NetService?
    private var pairTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private let keepAlive = BackgroundKeepAlive(name: "LiteInstaller pairing")
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        phase = .waiting
        // Must keep answering while Settings is in front.
        keepAlive.start()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        InstallLog.shared.add("on-device pairing started")
        pairTask = Task { [weak self] in
            do {
                let data = try await NativeInstaller.pair(name: Self.hostName) { [weak self] event in
                    Task { @MainActor in
                        guard let self else { return }
                        let previous = self.eventTask
                        self.eventTask = Task { @MainActor in
                            await previous?.value
                            self.handle(event)
                        }
                    }
                }
                guard let self else { return }
                await self.eventTask?.value
                try NativeInstaller.importPairingFile(data)
                InstallLog.shared.add("on-device pairing finished")
                finish(.finished)
                notify("配对完成", body: "回到安装器继续。")
            } catch is CancellationError {
                self?.finish(.idle)
            } catch {
                InstallLog.shared.add("on-device pairing failed: \(error.localizedDescription)")
                self?.finish(.failed(error.localizedDescription))
            }
        }
    }

    func cancel() {
        guard running else { return }
        pairTask?.cancel()
        NativeInstaller.cancelPairing()
    }

    static func formattedCode(_ code: String) -> String {
        let digits = Array(code)
        guard digits.count == 6 else { return code }
        return String(digits[0..<3]) + " " + String(digits[3...])
    }

    private func handle(_ event: NativeInstaller.PairingEvent) {
        guard running else { return }
        switch event {
        case .ready(let port, let identifier, let txt):
            let service = NetService(domain: "local.", type: Self.serviceType, name: identifier, port: Int32(port))
            service.includesPeerToPeer = true
            service.setTXTRecord(NetService.data(fromTXTRecord: txt.mapValues { Data($0.utf8) }))
            service.publish()
            self.service = service
            InstallLog.shared.add("pairable host advertised on port \(port)")
        case .connected:
            phase = .connected
        case .code(let code):
            phase = .code(code)
            notify("配对码：\(Self.formattedCode(code))", body: "在「设置」中输入这个配对码。")
        }
    }

    private func finish(_ phase: Phase) {
        guard running else { return }
        pairTask = nil
        service?.stop(); service = nil
        keepAlive.stop()
        running = false
        self.phase = phase
    }

    private func notify(_ title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "liteinstaller-pairing", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

/// Keeps the app running in the background by playing silence mixed with
/// other audio while the user pairs in Settings. From iPadn (GPL-2.0).
@MainActor
final class BackgroundKeepAlive {
    private let name: String
    private var player: AVAudioPlayer?
    private var background = UIBackgroundTaskIdentifier.invalid

    init(name: String) { self.name = name }

    func start() {
        beginBackgroundTask()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            let player = try AVAudioPlayer(data: Self.silence)
            player.numberOfLoops = -1
            player.volume = 0
            player.play()
            self.player = player
        } catch {
            InstallLog.shared.add("pairing keep-alive unavailable: \(error.localizedDescription)")
        }
    }

    func stop() {
        player?.stop(); player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        endBackgroundTask()
    }

    private func beginBackgroundTask() {
        endBackgroundTask()
        background = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
    }

    /// One second of 8 kHz, 16-bit mono silence as a WAV file.
    private static let silence: Data = {
        let rate: UInt32 = 8000, samples: UInt32 = 8000
        let bytes = samples * 2
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(rate); append(rate * 2); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        data.append(Data(count: Int(bytes)))
        return data
    }()
}
