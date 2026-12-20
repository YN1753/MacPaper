import MacPaperCore
import MacPaperRenderers
import MacPaperSteam
import SwiftUI

struct SidebarView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var libraryStore: WallpaperLibraryStore
    @ObservedObject var coordinator: DesktopWallpaperCoordinator
    @ObservedObject var steamSession: SteamSessionManager
    @ObservedObject var downloadManager: WorkshopDownloadManager
    @ObservedObject var updater: AppUpdater
    let telemetryModel: TelemetryViewModel

    var body: some View {
        List(selection: $viewModel.selectedSection) {
            Section("壁纸库") {
                sidebarRow(.all, count: libraryStore.wallpapers.count)
                sidebarRow(.favorites, count: libraryStore.wallpapers.filter(\.isFavorite).count)
            }

            Section("类型") {
                sidebarRow(.type(.scene), count: libraryStore.wallpapers.filter { $0.type == .scene }.count)
                sidebarRow(.type(.video), count: libraryStore.wallpapers.filter { $0.type == .video }.count)
                sidebarRow(.type(.web), count: libraryStore.wallpapers.filter { $0.type == .web }.count)
            }

            Section("Steam 创意工坊") {
                sidebarRow(.workshopBrowse, count: 0)
                sidebarRow(.steamSubscriptions, count: steamSession.subscriptions.count)
                sidebarRow(.downloads, count: downloadManager.activeCount, highlightBadge: downloadManager.activeCount > 0)
            }

            Section("自动化与系统") {
                sidebarRow(.playlists, count: libraryStore.playlists.count)
                sidebarRow(.performance, count: coordinator.sessions.count)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(.ultraThinMaterial)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if updater.hasAvailableUpdate, let latest = updater.latestRelease {
                    Divider()
                    Button {
                        viewModel.isShowingUpdateSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.app.fill")
                                .foregroundStyle(.white)
                                .font(.caption)
                            Text("发现新版本 v\(latest.version.description)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text("更新")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(0.24), in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                Divider()
                steamAccountCard
                Divider()
                SidebarTelemetryFooter(
                    coordinator: coordinator,
                    telemetryModel: telemetryModel
                )
            }
        }
    }

    private func sidebarRow(_ section: SidebarSection, count: Int, highlightBadge: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: section.sfSymbol)
                .imageScale(.medium)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(iconColor(for: section))
                .frame(width: 18)

            Text(section.title)
                .lineLimit(1)

            Spacer()

            if count > 0 || section == .all {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(highlightBadge ? .white : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(highlightBadge ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
            }
        }
        .tag(section)
    }

    private func iconColor(for section: SidebarSection) -> Color {
        switch section {
        case .favorites: return .pink
        case .type(.scene): return .purple
        case .type(.video): return .blue
        case .type(.web): return .teal
        case .workshopBrowse: return .cyan
        case .steamSubscriptions: return .accentColor
        case .downloads: return .blue
        case .performance: return .green
        default: return .accentColor
        }
    }

    @ViewBuilder
    private var steamAccountCard: some View {
        if steamSession.isLoggedIn {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.18))
                            .frame(width: 28, height: 28)
                        Image(systemName: "person.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(steamSession.accountName ?? "Steam 账号")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)

                        HStack(spacing: 4) {
                            let statusColor: Color = steamSession.isReconnecting
                                ? .orange
                                : (!steamSession.hasReceivedLicenseList ? .secondary : (steamSession.ownsWallpaperEngine ? .green : .orange))
                            Circle()
                                .fill(statusColor)
                                .frame(width: 5, height: 5)
                            Text(accountStatusText)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    Button {
                        viewModel.signOutSteam()
                    } label: {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("退出 Steam 登录")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        } else {
            VStack(spacing: 6) {
                Button {
                    viewModel.presentSteamLogin()
                } label: {
                    Label("登录 Steam", systemImage: "person.badge.key.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
    }

    private var accountStatusText: String {
        if steamSession.isReconnecting {
            return "正在重连…"
        }
        if !steamSession.hasReceivedLicenseList {
            return "正在验证许可…"
        }
        return steamSession.ownsWallpaperEngine ? "已拥有 431960" : "未检测到 431960"
    }
}

private struct SidebarTelemetryFooter: View {
    @ObservedObject var coordinator: DesktopWallpaperCoordinator
    @ObservedObject var telemetryModel: TelemetryViewModel

    var body: some View {
        let snap = telemetryModel.snapshot
        HStack(spacing: 8) {
            Circle()
                .fill(coordinator.sessions.isEmpty ? Color.secondary.opacity(0.5) : (coordinator.isAllPaused ? Color.orange : Color.green))
                .frame(width: 6, height: 6)

            Text(String(format: "CPU %.1f%% · %.0f MB", snap.processCPUUsagePercent, snap.processMemoryMB))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            Spacer()

            if !coordinator.sessions.isEmpty {
                Text("\(Int(round(snap.averageFPS))) FPS")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}
