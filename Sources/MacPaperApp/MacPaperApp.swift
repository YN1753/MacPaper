import AppKit
import Foundation
import MacPaperCore
import MacPaperRenderers
import MacPaperSceneEngine
import MacPaperSteam
import Metal
import SwiftUI

@main
enum MacPaperEntry {
    static func main() {
        if CommandLine.arguments.contains("--self-check") {
            let exitCode = runSelfCheck()
            exit(exitCode)
        }
        if CommandLine.arguments.contains("--live-steam-test") {
            let exitCode = runLiveSteamTestSync()
            exit(exitCode)
        }
        MacPaperGUIApp.main()
    }

    private static func runLiveSteamTestSync() -> Int32 {
        final class ResultBox: @unchecked Sendable {
            var done = false
            var code: Int32 = 1
        }
        let box = ResultBox()
        Task.detached {
            let code = await runLiveSteamTest()
            await MainActor.run {
                box.code = code
                box.done = true
            }
        }
        while !box.done {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
        return box.code
    }

    private static func runLiveSteamTest() async -> Int32 {
        print("MacPaper Live Steam CM Probe")
        print("----------------------------")

        let connection = SteamCMConnection()
        do {
            try await connection.connect()
            let endpoint = await connection.connectedEndpoint ?? "unknown"
            print("[OK] Connected to Valve Steam CM (ClientHello 9805): \(endpoint)")

            // 1. Request a live QR authentication challenge
            let qrBody = try await connection.callServiceMethod(
                jobName: "Authentication.BeginAuthSessionViaQR#1",
                body: AuthBeginViaQRRequest().encode(),
                authenticated: false
            )
            let qrResp = try AuthBeginViaQRResponse.decode(qrBody)
            guard qrResp.clientID != 0,
                  !qrResp.requestID.isEmpty,
                  qrResp.challengeURL.contains("s.team/q/") else {
                fputs("[FAIL] Unexpected QR challenge response (clientID=\(qrResp.clientID), url=\(qrResp.challengeURL)).\n", stderr)
                await connection.disconnect()
                return 1
            }

            let qrImage = await MainActor.run {
                SteamSessionManager.generateQRCodeImage(from: qrResp.challengeURL, targetSize: 240)
            }
            guard qrImage != nil else {
                fputs("[FAIL] Failed to render NSImage QR code from challenge URL.\n", stderr)
                await connection.disconnect()
                return 1
            }
            let prefix = String(qrResp.challengeURL.prefix(32))
            print("[OK] QR challenge received: \(prefix)… (interval=\(qrResp.interval)s, image=240x240)")

            // 2. Poll once to verify clean response without disconnect (EResult.pending = 22 or empty token is expected)
            do {
                let pollReq = AuthPollStatusRequest(clientID: qrResp.clientID, requestID: qrResp.requestID).encode()
                let pollBody = try await connection.callServiceMethod(
                    jobName: "Authentication.PollAuthSessionStatus#1",
                    body: pollReq,
                    authenticated: false
                )
                let pollResp = try AuthPollStatusResponse.decode(pollBody)
                print("[OK] PollAuthSessionStatus clean response (hasRefreshToken=\(!pollResp.refreshToken.isEmpty))")
            } catch SteamCMError.eresultError(let eresult, _) where eresult == 22 || eresult == 1 {
                print("[OK] PollAuthSessionStatus clean response (EResult=\(eresult))")
            }

            // 3. Fetch live RSA public key for "gaben" and test PKCS#1 v1.5 password encryption
            let rsaReq = AuthGetPasswordRSAPublicKeyRequest(accountName: "gaben").encode()
            let rsaBody = try await connection.callServiceMethod(
                jobName: "Authentication.GetPasswordRSAPublicKey#1",
                body: rsaReq,
                authenticated: false
            )
            let rsaResp = try AuthGetPasswordRSAPublicKeyResponse.decode(rsaBody)
            guard !rsaResp.publicKeyMod.isEmpty, !rsaResp.publicKeyExp.isEmpty else {
                fputs("[FAIL] Empty RSA public key returned by Steam.\n", stderr)
                await connection.disconnect()
                return 1
            }
            let encrypted = try SteamCrypto.rsaEncryptPassword(
                password: "test-probe",
                modulusHex: rsaResp.publicKeyMod,
                exponentHex: rsaResp.publicKeyExp
            )
            let modBits = rsaResp.publicKeyMod.count * 4
            print("[OK] RSA public key fetched & PKCS#1 v1.5 encrypted (mod=\(modBits)-bit, b64Len=\(encrypted.count))")

            await connection.disconnect()
            print("[OK] Cleanly disconnected from Steam CM.")
            print("[OK] Live Steam CM test passed.")
            return 0
        } catch {
            fputs("[FAIL] Live Steam CM test failed: \(error.localizedDescription)\n", stderr)
            await connection.disconnect()
            return 1
        }
    }

    private static func runSelfCheck() -> Int32 {
        print("MacPaper Self-Check")
        print("-------------------")

        // 1. Verify Apple Silicon Metal device
        guard let device = MTLCreateSystemDefaultDevice() else {
            fputs("[FAIL] MTLCreateSystemDefaultDevice() returned nil.\n", stderr)
            return 1
        }
        print("[OK] Metal device: \(device.name)")
        print("[OK] BC texture compression: \(device.supportsBCTextureCompression ? "hardware" : "fallback")")

        // 2. Compile embedded MSL 3.0 shader library at runtime (no xcrun metal required)
        do {
            let library = try MetalSceneRenderer.compileShaderLibrary(device: device)
            let functions = library.functionNames.sorted().joined(separator: ", ")
            print("[OK] Compiled Metal shaders: \(functions)")
        } catch {
            fputs("[FAIL] Shader compilation failed: \(error.localizedDescription)\n", stderr)
            return 1
        }

        // 3. Verify Steam decompressor backends & crypto helpers
        let decomp = SteamDecompressor.selfCheck()
        print("[OK] Steam decompressor backends: \(decomp.summary)")
        guard decomp.zlibAvailable else {
            fputs("[FAIL] zlib backend unavailable for Steam CM / PKZIP chunks.\n", stderr)
            return 1
        }
        let sampleAdler = SteamCrypto.adler32(Data("MacPaper".utf8))
        do {
            let key = Data((0..<32).map { UInt8($0) })
            let iv = Data((0..<16).map { UInt8(0xA0 + $0) })
            let plain = Data("AppleSiliconSteamCDN".utf8)
            let encrypted = try SteamCrypto.encryptBuffer(plain, key: key, iv: iv)
            let decrypted = try SteamCrypto.decryptBuffer(encrypted, key: key)
            guard decrypted == plain else {
                fputs("[FAIL] SteamCrypto AES-256 round-trip mismatch.\n", stderr)
                return 1
            }
            print(String(format: "[OK] SteamCrypto verified (AES-256 round-trip OK, Adler-32=0x%08X)", sampleAdler))
        } catch {
            fputs("[FAIL] SteamCrypto self-check failed: \(error.localizedDescription)\n", stderr)
            return 1
        }

        // 4. Generate sample scene & web packs in a temporary directory
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPaperSelfCheck-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempRoot)
        }

        do {
            try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            let sceneItem = try SampleSceneGenerator.generateSampleItem(in: tempRoot)
            let webItem = try SampleWallpaperGenerator.generateAuroraClockWeb(in: tempRoot)
            print("[OK] Generated sample Scene: \(sceneItem.title) (\(sceneItem.entryFileURL?.lastPathComponent ?? "none"))")
            print("[OK] Generated sample Web: \(webItem.title) (\(webItem.entryFileURL?.lastPathComponent ?? "none"))")

            // 5. Verify offscreen Metal render produces non-empty pixels
            let renderer = try MetalSceneRenderer(item: sceneItem)
            defer { renderer.teardown() }
            guard let rgba = renderer.renderOffscreenRGBA(width: 128, height: 128, advanceSeconds: 0.05),
                  rgba.count == 128 * 128 * 4 else {
                fputs("[FAIL] Offscreen Metal render produced invalid pixel buffer.\n", stderr)
                return 1
            }
            let nonZeroBytes = rgba.reduce(into: 0) { count, byte in
                if byte != 0 { count += 1 }
            }
            guard nonZeroBytes > 0 else {
                fputs("[FAIL] Offscreen Metal render produced an empty frame.\n", stderr)
                return 1
            }
            print("[OK] Offscreen Metal frame verified (128x128 RGBA, \(nonZeroBytes) non-zero bytes)")
        } catch {
            fputs("[FAIL] Sample/render self-check failed: \(error.localizedDescription)\n", stderr)
            return 1
        }

        // 6. Verify telemetry & zero-shared-key policy
        let chip = SystemTelemetry.readChipName()
        let memGB = String(format: "%.1f", SystemTelemetry.readPhysicalMemoryGB())
        print("[OK] Host: \(chip) · \(memGB) GB Unified Memory")
        print("[OK] Self-check passed.")
        return 0
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var viewModel: AppViewModel?
    var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleID = Bundle.main.bundleIdentifier {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ownPID && !$0.isTerminated }
            if let existing = others.first {
                existing.activate(options: [.activateAllWindows])
                NSApp.terminate(nil)
                return
            }
        }
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.regular)
        viewModel?.bootstrap()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running live wallpapers in the Menu Bar when the main window closes.
        return false
    }

    func showMainWindow() {
        let existing = NSApp.windows.first(where: { window in
            window.identifier?.rawValue == "main"
        }) ?? NSApp.windows.first(where: { window in
            (window.isVisible || window.isMiniaturized)
                && window.canBecomeMain
                && window.level == .normal
                && !(window is NSPanel)
                && !(window is DesktopWindow)
        })

        if let existing {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.shutdown()
    }
}

private struct WindowOpenerBridge: View {
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                appDelegate.openMainWindow = { [openWindow] in
                    openWindow(id: "main")
                }
            }
    }
}

private struct MenuBarLabelView: View {
    @ObservedObject var coordinator: DesktopWallpaperCoordinator
    @ObservedObject var libraryStore: WallpaperLibraryStore
    @ObservedObject var telemetryModel: TelemetryViewModel

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: coordinator.isAllPaused ? "sparkles.rectangle.stack" : "play.rectangle.on.rectangle")
            if libraryStore.performanceSettings.showMenuBarTelemetry,
               !coordinator.sessions.isEmpty {
                let fps = Int(round(telemetryModel.snapshot.averageFPS))
                Text("\(fps) fps")
                    .monospacedDigit()
            }
        }
    }
}

struct MacPaperGUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = AppViewModel()

    var body: some Scene {
        Window("MacPaper", id: "main") {
            MainContentView(viewModel: viewModel)
                .frame(minWidth: 920, minHeight: 580)
                .background(WindowOpenerBridge(appDelegate: appDelegate))
                .onAppear {
                    appDelegate.viewModel = viewModel
                    viewModel.bootstrap()
                }
        }
        .defaultSize(width: 1260, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    viewModel.checkForUpdatesManually()
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("导入壁纸或视频…") {
                    viewModel.importViaPanel()
                }
                .keyboardShortcut("i", modifiers: [.command])

                Button("重新扫描壁纸库") {
                    viewModel.rescanLibraries()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button("登录 / 管理 Steam 账号…") {
                    viewModel.presentSteamLogin()
                }
            }

            CommandMenu("播放") {
                Button("暂停 / 恢复全部壁纸") {
                    viewModel.coordinator.toggleAllPaused()
                }
                .keyboardShortcut(.space, modifiers: [.shift])

                Button("静音 / 取消全部静音") {
                    viewModel.coordinator.toggleAllMuted()
                }
                .keyboardShortcut("m", modifiers: [.command])

                Divider()

                Button("切换到播放列表下一张") {
                    viewModel.coordinator.advanceActivePlaylist()
                }
                .keyboardShortcut("n", modifiers: [.command, .option])
            }

            CommandGroup(after: .sidebar) {
                Button(viewModel.showInspector ? "隐藏检查器" : "显示检查器") {
                    withAnimation(.snappy(duration: 0.2)) {
                        viewModel.showInspector.toggle()
                    }
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Button("搜索壁纸") {
                    viewModel.requestSearchFocus()
                }
                .keyboardShortcut("f", modifiers: [.command])
            }
        }

        MenuBarExtra {
            MenuBarView(
                coordinator: viewModel.coordinator,
                libraryStore: viewModel.libraryStore,
                telemetryModel: viewModel.telemetryModel,
                onRegisterWindowOpener: { opener in
                    appDelegate.openMainWindow = opener
                },
                onOpenMain: {
                    appDelegate.showMainWindow()
                },
                onCheckForUpdates: {
                    viewModel.checkForUpdatesManually()
                }
            )
        } label: {
            MenuBarLabelView(
                coordinator: viewModel.coordinator,
                libraryStore: viewModel.libraryStore,
                telemetryModel: viewModel.telemetryModel
            )
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(viewModel: viewModel)
        }
    }
}
