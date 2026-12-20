import MacPaperCore
import MacPaperSteam
import SwiftUI

private enum SteamFeedTab: String, CaseIterable, Identifiable {
    case subscriptions = "我的订阅"
    case favorites = "我的收藏"

    var id: String { rawValue }
}

private final class SteamSubscriptionsViewState: ObservableObject {
    @Published var feedTab: SteamFeedTab = .subscriptions
    @Published var workshopInput: String = ""
}

struct SteamSubscriptionsView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var steamSession: SteamSessionManager
    @ObservedObject var downloadManager: WorkshopDownloadManager
    @ObservedObject var libraryStore: WallpaperLibraryStore
    @StateObject private var uiState = SteamSubscriptionsViewState()

    private let columns = [
        GridItem(.adaptive(minimum: 235, maximum: 330), spacing: 16, alignment: .top)
    ]

    var body: some View {
        if !steamSession.isLoggedIn {
            signedOutWelcome
        } else {
            VStack(spacing: 0) {
                headerToolbar
                    .zIndex(1)
                Divider()

                if steamSession.hasReceivedLicenseList && !steamSession.ownsWallpaperEngine {
                    ownershipWarningBanner
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                }

                if let err = steamSession.lastSyncError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                        Spacer()
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                }

                let items = filteredItems
                if steamSession.isSyncingWorkshop && items.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("正在同步你的创意工坊\(uiState.feedTab.rawValue)…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if items.isEmpty {
                    emptyFeedState
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(items) { item in
                                SteamWorkshopCard(
                                    item: item,
                                    isInstalled: libraryStore.isWorkshopItemInstalled(String(item.workshopID)),
                                    isSubscribed: steamSession.isSubscribed(item.workshopID),
                                    isSubscriptionPending: viewModel.pendingSubscriptionIDs.contains(item.workshopID),
                                    downloadTask: downloadManager.task(for: item.workshopID),
                                    onDownload: { viewModel.downloadWorkshopItem(item) },
                                    onCancel: { downloadManager.cancel(workshopID: item.workshopID) },
                                    onRetry: { downloadManager.retry(workshopID: item.workshopID) },
                                    onApply: { viewModel.applyInstalledWorkshopItem(workshopID: item.workshopID) },
                                    onToggleSubscribe: { viewModel.toggleSubscription(for: item) }
                                )
                            }
                        }
                        .padding(20)
                    }
                    .clipped()
                }
            }
        }
    }

    private var signedOutWelcome: some View {
        VStack(spacing: 20) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.2), Color.blue.opacity(0.12)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 88, height: 88)
                Image(systemName: "icloud.and.arrow.down.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.accentColor)
                    .symbolRenderingMode(.hierarchical)
            }

            VStack(spacing: 8) {
                Text("登录 Steam 同步创意工坊壁纸")
                    .font(.title2.weight(.semibold))
                Text("由于 Steam 版 Wallpaper Engine 仅支持 Windows，Mac 用户无需准备本地壁纸目录——登录你自己的 Steam 账号，即可直接同步订阅与收藏，并通过原生 Apple Silicon Steam CDN 并发下载。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }

            HStack(spacing: 12) {
                Button {
                    viewModel.presentSteamLogin()
                } label: {
                    Label("登录我的 Steam 账号", systemImage: "person.badge.key.fill")
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

            Text("纯 Swift 原生协议 · 零 .NET · 零 DepotDownloader · 零共享 API Key")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var headerToolbar: some View {
        let feedOptions: [ThemedDropdownOption<SteamFeedTab>] = [
            ThemedDropdownOption(
                value: .subscriptions,
                title: "我的订阅 (\(steamSession.subscriptions.count))",
                symbol: "icloud.and.arrow.down"
            ),
            ThemedDropdownOption(
                value: .favorites,
                title: "我的收藏 (\(steamSession.favorites.count))",
                symbol: "heart"
            )
        ]

        return HStack(spacing: 12) {
            ThemedSegmentedControl(
                selection: $uiState.feedTab,
                options: feedOptions
            )
            .frame(maxWidth: 280)

            Spacer(minLength: 10)

            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "link")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("输入创意工坊 ID 或链接下载…", text: $uiState.workshopInput)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .onSubmit { triggerQuickDownload() }
                    if !uiState.workshopInput.isEmpty {
                        Button {
                            uiState.workshopInput = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(width: 248, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                        .allowsHitTesting(false)
                )

                Button("下载") {
                    triggerQuickDownload()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(uiState.workshopInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Button {
                Task { @MainActor in
                    await viewModel.refreshSteamSubscriptions(silent: false)
                }
            } label: {
                if steamSession.isSyncingWorkshop {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(.bordered)
            .disabled(steamSession.isSyncingWorkshop)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
    }

    private var ownershipWarningBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("未在当前账号许可中检测到 Wallpaper Engine (AppID 431960)")
                    .font(.callout.weight(.medium))
                Text("Steam CDN 仅会向已购买 Wallpaper Engine 的账号下发 Depot 解密密钥。你仍可浏览列表，若账号刚购买请点击刷新重试。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private var emptyFeedState: some View {
        VStack(spacing: 12) {
            Image(systemName: viewModel.searchText.isEmpty ? "tray" : "magnifyingglass")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text(viewModel.searchText.isEmpty ? "当前列表暂无内容" : "没有匹配的创意工坊壁纸")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text(viewModel.searchText.isEmpty
                ? "在 Steam 创意工坊订阅或收藏 Wallpaper Engine 壁纸后，点击刷新即可自动同步。"
                : "请尝试更换搜索关键词或直接粘贴创意工坊 ID 下载。")
                .font(.callout)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var filteredItems: [SteamWorkshopItem] {
        let base = uiState.feedTab == .subscriptions
            ? steamSession.subscriptions
            : steamSession.favorites
        let query = viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return base }
        return base.filter { item in
            item.title.lowercased().contains(query)
                || item.shortDescription.lowercased().contains(query)
                || item.tags.contains(where: { $0.lowercased().contains(query) })
                || String(item.workshopID).contains(query)
        }
    }

    private func triggerQuickDownload() {
        let input = uiState.workshopInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        viewModel.downloadByWorkshopInput(input)
        uiState.workshopInput = ""
    }
}

private final class SubCardHoverState: ObservableObject {
    @Published var isHovered: Bool = false
}

private struct SteamWorkshopCard: View {
    let item: SteamWorkshopItem
    let isInstalled: Bool
    let isSubscribed: Bool
    let isSubscriptionPending: Bool
    let downloadTask: SteamDownloadTask?
    let onDownload: () -> Void
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onApply: () -> Void
    let onToggleSubscribe: () -> Void

    @StateObject private var hoverState = SubCardHoverState()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                CachedThumbnailView(
                    url: item.thumbnailURL(),
                    fallbackSymbol: "photo",
                    fallbackColors: [Color.accentColor.opacity(0.45), Color.indigo.opacity(0.55)],
                    maxPixelSize: 512
                )
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
                .allowsHitTesting(false)

                if isInstalled {
                    Text("已安装")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.9), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if item.fileSize > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(item.fileSize), countStyle: .file))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if !item.tags.isEmpty {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(item.tags.prefix(2).joined(separator: ", "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            if let failMsg = downloadTask?.status.failureMessage {
                Text(failMsg)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .help(failMsg)
            }

            actionBar
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    hoverState.isHovered ? Color.accentColor.opacity(0.65) : Color(nsColor: .separatorColor).opacity(0.35),
                    lineWidth: hoverState.isHovered ? 1.5 : 1
                )
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(hoverState.isHovered ? 0.14 : 0.05), radius: hoverState.isHovered ? 8 : 3, y: hoverState.isHovered ? 3 : 1)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                hoverState.isHovered = hovering
            }
        }
        .contextMenu {
            if isInstalled {
                Button("立即应用", action: onApply)
            } else if downloadTask?.status.isFailed == true {
                Button("重试下载", action: onRetry)
            } else {
                Button("下载", action: onDownload)
            }
            Divider()
            Button(isSubscribed ? "取消订阅" : "订阅", role: isSubscribed ? .destructive : nil, action: onToggleSubscribe)
        }
    }

    @ViewBuilder
    private var actionBar: some View {
        if let task = downloadTask, task.status.isActive {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: task.progress)
                    .controlSize(.small)
                HStack {
                    Text("\(Int(round(task.progress * 100)))% · \(statusText(task))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("取消", action: onCancel)
                        .font(.caption2)
                        .buttonStyle(.link)
                }
            }
        } else {
            HStack(spacing: 6) {
                Button(action: onToggleSubscribe) {
                    if isSubscriptionPending {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: isSubscribed ? "checkmark" : "plus")
                    }
                }
                .buttonStyle(.bordered)
                .tint(isSubscribed ? .green : .secondary)
                .controlSize(.small)
                .disabled(isSubscriptionPending)
                .help(isSubscribed ? "取消订阅" : "订阅")

                if isInstalled {
                    Button(action: onApply) {
                        Label("立即应用", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else if downloadTask?.status.isFailed == true {
                    Button(action: onRetry) {
                        Label("重试下载", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .controlSize(.small)
                } else {
                    Button(action: onDownload) {
                        Label("下载", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func statusText(_ task: SteamDownloadTask) -> String {
        switch task.status {
        case .queued: return "排队中"
        case .resolving: return "解析清单"
        case .validating: return "校验中"
        case .downloading:
            if task.speedBytesPerSecond > 0 {
                return "\(ByteCountFormatter.string(fromByteCount: Int64(task.speedBytesPerSecond), countStyle: .file))/s"
            }
            return "下载中"
        default:
            return ""
        }
    }
}
