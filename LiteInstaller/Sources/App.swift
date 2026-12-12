import SwiftUI
import UniformTypeIdentifiers

// LiteInstaller: local IPA installer extracted from iPadn (GPL-2.0).
// Only installation: pick a local IPA, install it through the loopback VPN
// + remote pairing file. No store, no account, no downloads.
@main
struct LiteInstallerApp: App {
    @StateObject private var model = InstallerModel()
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(model)
                .onOpenURL { model.open(url: $0) }
        }
    }
}

@MainActor
final class InstallerModel: ObservableObject {
    @Published var packageURL: URL?
    @Published var info: IPAInfo.Info?
    @Published var phase: NativeInstaller.Phase?
    @Published var result: String?
    @Published var error: String?
    @Published var hasPairing = NativeInstaller.hasPairingFile
    @Published var installed: NativeInstaller.InstalledApp?
    private var installTask: Task<Void, Never>?

    var isInstalling: Bool { installTask != nil }

    func open(url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Copy into our container so the file stays readable during install.
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("import-\(UUID().uuidString).ipa")
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            select(dest)
        } catch {
            self.error = "无法读取这个文件：\(error.localizedDescription)"
        }
    }

    func select(_ url: URL) {
        error = nil; result = nil; installed = nil
        do {
            info = try IPAInfo.read(url)
            packageURL = url
            lookupInstalled()
        } catch {
            info = nil; packageURL = nil
            self.error = error.localizedDescription
        }
    }

    func lookupInstalled() {
        guard let info, hasPairing else { return }
        Task {
            installed = try? await NativeInstaller.lookup(bundleID: info.bundleID)
        }
    }

    func importPairing(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try NativeInstaller.importPairingFile(Data(contentsOf: url))
            hasPairing = true
            error = nil
            lookupInstalled()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func removePairing() {
        try? NativeInstaller.removePairingFile()
        hasPairing = false
    }

    func refreshPairing() {
        hasPairing = NativeInstaller.hasPairingFile
        if hasPairing { lookupInstalled() }
    }

    func install() {
        guard let packageURL, let info, !isInstalling else { return }
        error = nil; result = nil; phase = .connecting
        installTask = Task { [weak self] in
            do {
                let outcome = try await NativeInstaller.install(package: packageURL, bundleID: info.bundleID) { phase in
                    Task { @MainActor in self?.phase = phase }
                }
                self?.result = outcome.upgraded ? "安装完成（已覆盖更新）" : "安装完成"
                self?.installed = outcome.after
            } catch is CancellationError {
                self?.error = "已取消"
            } catch {
                self?.error = error.localizedDescription
            }
            self?.phase = nil
            self?.installTask = nil
        }
    }

    func cancelInstall() {
        installTask?.cancel()
        NativeInstaller.cancel()
    }
}

struct ContentView: View {
    @EnvironmentObject var model: InstallerModel
    @StateObject private var pairing = OnDevicePairing()
    @State private var pickingIPA = false
    @State private var pickingPairing = false

    var body: some View {
        NavigationStack {
            List {
                Section("安装包") {
                    if let info = model.info {
                        LabeledContent("应用", value: info.name)
                        LabeledContent("版本", value: "\(info.version) (\(info.build))")
                        LabeledContent("Bundle ID", value: info.bundleID)
                        if let installed = model.installed, installed.installed {
                            LabeledContent("设备上已装", value: installed.version ?? "是")
                        }
                    } else {
                        Text("还没选安装包").foregroundStyle(.secondary)
                    }
                    Button("选择 IPA 文件") { pickingIPA = true }
                        .disabled(model.isInstalling)
                }

                Section("配对文件") {
                    if model.hasPairing {
                        Label("已导入配对文件", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button("删除配对文件", role: .destructive) { model.removePairing() }
                    } else {
                        Text("安装前需要配对文件").foregroundStyle(.secondary)
                        if OnDevicePairing.isSupported {
                            pairingControls
                        }
                        Button("导入配对文件") { pickingPairing = true }
                    }
                }

                Section {
                    if model.isInstalling {
                        progressRow
                        Button("取消", role: .destructive) { model.cancelInstall() }
                    } else {
                        Button("开始安装") { model.install() }
                            .disabled(model.info == nil || !model.hasPairing)
                            .font(.headline)
                    }
                    if let result = model.result {
                        Label(result, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    if let error = model.error {
                        Text(error).foregroundStyle(.red)
                    }
                } footer: {
                    Text("安装前请先在 LocalDevVPN 中点按连接，并保持 Wi-Fi 开启。安装的是本地 IPA 文件，系统会保留 App Store 购买记录并原地覆盖。\n\n基于 iPadn（GPL-2.0）精简，只保留安装功能。")
                }
            }
            .navigationTitle("本地安装器")
            .fileImporter(isPresented: $pickingIPA,
                          allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { result in
                if case .success(let url) = result { model.open(url: url) }
            }
            .fileImporter(isPresented: $pickingPairing,
                          allowedContentTypes: [.propertyList, .data]) { result in
                if case .success(let url) = result { model.importPairing(url) }
            }
            .onChange(of: pairing.phase) { _, phase in
                if phase == .finished { model.refreshPairing() }
            }
        }
    }

    @ViewBuilder private var pairingControls: some View {
        switch pairing.phase {
        case .idle, .finished:
            Button("在本机生成配对文件（iOS 27）") { pairing.start() }
        case .waiting:
            Text("去「设置 › 隐私与安全性 › 开发者模式」，选择 \(OnDevicePairing.hostName)")
            Button("取消配对", role: .destructive) { pairing.cancel() }
        case .connected:
            Text("已连接，等待配对码…")
            Button("取消配对", role: .destructive) { pairing.cancel() }
        case .code(let code):
            Text("在「设置」中输入配对码：").foregroundStyle(.secondary)
            Text(OnDevicePairing.formattedCode(code))
                .font(.system(size: 36, weight: .bold, design: .monospaced))
            Button("取消配对", role: .destructive) { pairing.cancel() }
        case .failed(let message):
            Text(message).foregroundStyle(.red)
            Button("重新生成配对文件") { pairing.start() }
        }
    }

    @ViewBuilder private var progressRow: some View {
        switch model.phase {
        case .connecting, nil:
            HStack { ProgressView(); Text("正在连接本机安装服务…") }
        case .uploading(let fraction):
            VStack(alignment: .leading) {
                Text("正在传输安装包 \(Int(fraction * 100))%")
                ProgressView(value: fraction)
            }
        case .installing(let fraction):
            VStack(alignment: .leading) {
                Text("系统安装中 \(Int(fraction * 100))%")
                ProgressView(value: fraction)
            }
        }
    }
}
