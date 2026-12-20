import AppKit
import MacPaperCore
import MacPaperRenderers
import MacPaperSteam
import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        TabView {
            SteamAndStorageTab(
                viewModel: viewModel,
                steamSession: viewModel.steamSession,
                libraryStore: viewModel.libraryStore
            )
            .tabItem {
                Label("Steam 与存储", systemImage: "icloud.and.arrow.down")
            }

            GeneralSettingsTab(
                coordinator: viewModel.coordinator,
                libraryStore: viewModel.libraryStore,
                updater: viewModel.updater,
                onOpenUpdateSheet: { viewModel.checkForUpdatesManually() }
            )
            .tabItem {
                Label("通用", systemImage: "gearshape")
            }

            PerformanceSettingsTab(
                libraryStore: viewModel.libraryStore
            )
            .tabItem {
                Label("性能", systemImage: "gauge.with.dots.needle.67percent")
            }

            OptionalSteamKeyTab(viewModel: viewModel)
                .tabItem {
                    Label("Steam API Key", systemImage: "key.horizontal")
                }
        }
        .frame(width: 580, height: 460)
    }
}

private final class StorageCacheState: ObservableObject {
    @Published var cacheFeedback: String?
}

private struct SteamAndStorageTab: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var steamSession: SteamSessionManager
    @ObservedObject var libraryStore: WallpaperLibraryStore
    @StateObject private var cacheState = StorageCacheState()

    var body: some View {
        Form {
            Section("Steam 账号") {
                if steamSession.isLoggedIn {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(steamSession.accountName ?? "Steam 账号")
                                .font(.callout.weight(.semibold))
                            if steamSession.isReconnecting {
                                Text("正在自动重连 Steam…")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            } else if !steamSession.hasReceivedLicenseList {
                                Text("正在验证账号许可…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(steamSession.ownsWallpaperEngine
                                    ? "已检测到 Wallpaper Engine (431960) 许可"
                                    : "未检测到 Wallpaper Engine (431960) 许可")
                                    .font(.caption)
                                    .foregroundStyle(steamSession.ownsWallpaperEngine ? .green : .orange)
                            }
                        }
                        Spacer()
                        Button("退出登录", role: .destructive) {
                            viewModel.signOutSteam()
                        }
                    }
                } else {
                    HStack {
                        Text("未登录 Steam 账号")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("登录 Steam…") {
                            viewModel.presentSteamLogin()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            Section("托管 Workshop 下载目录") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(libraryStore.workshopDirectoryURL.path)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    HStack {
                        Text("占用空间：\(ByteCountFormatter.string(fromByteCount: viewModel.managedWorkshopStorageBytes, countStyle: .file))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("在 Finder 中打开") {
                            viewModel.revealWorkshopDirectory()
                        }
                        .controlSize(.small)
                    }
                    HStack {
                        if let feedback = cacheState.cacheFeedback {
                            Text(feedback)
                                .font(.caption2)
                                .foregroundStyle(.green)
                        } else {
                            Text("清理内存与磁盘缩略图缓存可释放空间并重新加载封面。")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Button("清理缩略图缓存") {
                            ThumbnailCache.shared.clearCache()
                            cacheState.cacheFeedback = "已清理缩略图缓存。"
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("辅助本地文件夹与导入（可选）") {
                HStack {
                    Text("导入本地视频或 Wallpaper Engine 目录")
                        .font(.callout)
                    Spacer()
                    Button("导入…") {
                        viewModel.importViaPanel()
                    }
                    .controlSize(.small)
                    Button("添加目录…") {
                        viewModel.addExternalFolderViaPanel()
                    }
                    .controlSize(.small)
                }

                if libraryStore.externalFolders.isEmpty && libraryStore.steamWorkshopRoots.isEmpty {
                    Text("尚未添加额外本地目录。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(libraryStore.steamWorkshopRoots, id: \.self) { url in
                        HStack {
                            Image(systemName: "externaldrive.connected.to.line.below")
                                .foregroundStyle(.secondary)
                            Text(url.path)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text("Steam")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    ForEach(libraryStore.externalFolders, id: \.self) { url in
                        HStack {
                            Image(systemName: "folder")
                                .foregroundStyle(.secondary)
                            Text(url.path)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("移除", role: .destructive) {
                                viewModel.removeExternalFolder(url)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            viewModel.refreshManagedWorkshopStorage()
        }
    }
}

private struct GeneralSettingsTab: View {
    @ObservedObject var coordinator: DesktopWallpaperCoordinator
    @ObservedObject var libraryStore: WallpaperLibraryStore
    @ObservedObject var updater: AppUpdater
    let onOpenUpdateSheet: () -> Void

    var body: some View {
        Form {
            Section("软件更新") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前版本：v\(updater.currentVersion)")
                            .font(.callout.weight(.medium))
                        Text(updateStatusText)
                            .font(.caption)
                            .foregroundStyle(updater.hasAvailableUpdate ? Color.accentColor : .secondary)
                    }
                    Spacer()
                    Button("检查更新…", action: onOpenUpdateSheet)
                        .controlSize(.small)
                }

                Toggle("启动时自动检查更新", isOn: Binding(
                    get: { libraryStore.performanceSettings.autoCheckForUpdates },
                    set: { value in
                        libraryStore.updatePerformanceSettings { $0.autoCheckForUpdates = value }
                    }
                ))
            }

            Section("启动与桌面") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("开机自动启动 MacPaper", isOn: Binding(
                        get: { coordinator.isLaunchAtLoginEnabled },
                        set: { coordinator.setLaunchAtLogin($0) }
                    ))
                    if let err = coordinator.lastError, err.localizedCaseInsensitiveContains("launch") || err.localizedCaseInsensitiveContains("login") {
                        Text("\(err)（请确保将 MacPaper.app 移至 /Applications 目录并完成签名）")
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Toggle("在菜单栏显示实时 FPS", isOn: Binding(
                    get: { libraryStore.performanceSettings.showMenuBarTelemetry },
                    set: { value in
                        libraryStore.updatePerformanceSettings { $0.showMenuBarTelemetry = value }
                    }
                ))

                Toggle("同步静态桌面壁纸快照", isOn: Binding(
                    get: { libraryStore.performanceSettings.enableDesktopSnapshotSync },
                    set: { value in
                        libraryStore.updatePerformanceSettings { $0.enableDesktopSnapshotSync = value }
                        if value {
                            for displayID in coordinator.sessions.keys {
                                coordinator.syncDesktopSnapshot(for: displayID)
                            }
                        }
                    }
                ))
            }

            Section("已信任的 Web 壁纸") {
                let trustedIDs = Array(libraryStore.performanceSettings.trustedWebWallpaperIDs).sorted()
                if trustedIDs.isEmpty {
                    Text("尚未信任任何交互式 Web 壁纸。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(trustedIDs, id: \.self) { id in
                        HStack {
                            Text(libraryStore.wallpaper(withID: id)?.title ?? id)
                                .lineLimit(1)
                            Spacer()
                            Button("撤销信任") {
                                libraryStore.markWebWallpaperTrusted(id, trusted: false)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            coordinator.refreshLaunchAtLoginStatus()
        }
    }

    private var updateStatusText: String {
        switch updater.state {
        case .checking: return "正在检查更新…"
        case .upToDate: return "已是最新版本"
        case .updateAvailable(let r): return "发现新版本 v\(r.version.description)"
        case .downloading(_, let p, _, _): return "正在下载 (\(Int(round(p * 100)))%)…"
        case .verifying: return "正在校验更新包…"
        case .readyToInstall(let r, _): return "v\(r.version.description) 已准备就绪，等待重启安装"
        case .installing: return "正在安装并重启…"
        case .error(let msg): return "检查失败：\(msg)"
        case .idle: return "点击「检查更新…」获取 GitHub Releases 最新版本"
        }
    }
}

private struct PerformanceSettingsTab: View {
    @ObservedObject var libraryStore: WallpaperLibraryStore

    var body: some View {
        Form {
            Section("帧率限制") {
                Picker("目标 FPS", selection: settingsBinding(\.targetFPS)) {
                    ForEach(PerformanceSettings.availableFPSOptions, id: \.self) { fps in
                        Text("\(fps) FPS").tag(fps)
                    }
                }

                Picker("节能降频 FPS", selection: settingsBinding(\.throttleFPS)) {
                    Text("10 FPS").tag(10)
                    Text("15 FPS").tag(15)
                    Text("24 FPS").tag(24)
                    Text("30 FPS").tag(30)
                }

                Toggle("打开 MacPaper 主窗口时暂停桌面渲染", isOn: settingsBinding(\.pauseWhileWindowVisible))
            }

            Section("智能暂停规则") {
                Picker("全屏应用", selection: settingsBinding(\.onFullscreenApp)) {
                    ForEach(PowerAction.allCases) { Text(localizedPowerAction($0)).tag($0) }
                }
                Picker("最大化窗口", selection: settingsBinding(\.onMaximizedWindow)) {
                    ForEach(PowerAction.allCases) { Text(localizedPowerAction($0)).tag($0) }
                }
                Picker("其他应用播放音频", selection: settingsBinding(\.onOtherAppAudio)) {
                    ForEach(PowerAction.allCases) { Text(localizedPowerAction($0)).tag($0) }
                }
                Picker("使用电池供电", selection: settingsBinding(\.onBatteryPower)) {
                    ForEach(PowerAction.allCases) { Text(localizedPowerAction($0)).tag($0) }
                }
                Picker("低电量模式", selection: settingsBinding(\.onLowPowerMode)) {
                    ForEach(PowerAction.allCases) { Text(localizedPowerAction($0)).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func localizedPowerAction(_ action: PowerAction) -> String {
        switch action {
        case .continuePlaying: return "继续播放"
        case .mute: return "静音"
        case .throttle: return "降频节能"
        case .pause: return "暂停"
        }
    }

    private func settingsBinding<Value>(_ keyPath: WritableKeyPath<PerformanceSettings, Value>) -> Binding<Value> {
        Binding(
            get: { libraryStore.performanceSettings[keyPath: keyPath] },
            set: { newValue in
                libraryStore.updatePerformanceSettings { $0[keyPath: keyPath] = newValue }
            }
        )
    }
}

private final class SteamKeyTabState: ObservableObject {
    @Published var draftKey: String = ""
    @Published var feedback: String?
}

private struct OptionalSteamKeyTab: View {
    @ObservedObject var viewModel: AppViewModel
    @StateObject private var uiState = SteamKeyTabState()

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("可选功能 · 本机加密存储（零弹窗、AES-256-GCM）", systemImage: "lock.shield")
                        .font(.callout.weight(.semibold))
                    Text("MacPaper 绝不内置或共享任何 Steam Web API Key。内置 Steam 登录与创意工坊下载完全不依赖此 Key。仅当你希望额外通过 Web API 刷新元数据时，才需要填写自己的个人 Key。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }

            Section("个人 Steam Web API Key（可选）") {
                SecureField("粘贴你的个人 Key", text: $uiState.draftKey)

                HStack {
                    if viewModel.hasConfiguredSteamKey {
                        Label("已保存于本机加密存储", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Text("未配置（默认无需配置）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if viewModel.hasConfiguredSteamKey {
                        Button("移除", role: .destructive) {
                            if viewModel.deleteOptionalSteamAPIKey() {
                                uiState.draftKey = ""
                                uiState.feedback = "已从本机加密存储移除。"
                            }
                        }
                    }

                    Button("保存 Key") {
                        let trimmed = uiState.draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        if viewModel.saveOptionalSteamAPIKey(trimmed) {
                            uiState.draftKey = ""
                            uiState.feedback = "已安全保存至本机加密存储（AES-256-GCM）。"
                        } else {
                            uiState.feedback = "保存至本机加密存储失败。"
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(uiState.draftKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let feedback = uiState.feedback {
                    Text(feedback)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
