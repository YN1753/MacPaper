import AppKit
import MacPaperCore
import MacPaperRenderers
import MacPaperSteam
import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        TabView {
            GeneralSettingsTab(
                coordinator: viewModel.coordinator,
                libraryStore: viewModel.libraryStore,
                updater: viewModel.updater,
                onOpenUpdateSheet: { viewModel.checkForUpdatesManually() }
            )
            .tabItem {
                Label("通用与更新", systemImage: "gearshape")
            }

            SteamAndStorageTab(
                viewModel: viewModel,
                steamSession: viewModel.steamSession,
                libraryStore: viewModel.libraryStore
            )
            .tabItem {
                Label("Steam 与存储", systemImage: "icloud.and.arrow.down")
            }
        }
        .frame(width: 540, height: 420)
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

                if libraryStore.externalFolders.isEmpty {
                    Text("尚未添加额外本地目录。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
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
                        .buttonStyle(.borderedProminent)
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
