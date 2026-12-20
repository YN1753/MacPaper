import MacPaperCore
import MacPaperSteam
import SwiftUI

struct SteamWorkshopBrowseView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var steamSession: SteamSessionManager
    @ObservedObject var downloadManager: WorkshopDownloadManager
    @ObservedObject var libraryStore: WallpaperLibraryStore

    private let columns = [
        GridItem(.adaptive(minimum: 235, maximum: 330), spacing: 16, alignment: .top)
    ]

    private let popularTags = [
        "Anime", "Cyberpunk", "Landscape", "Abstract", "Sci-Fi", "Minimal", "Music", "4K"
    ]

    private let typeOptions: [ThemedDropdownOption<String>] = [
        ThemedDropdownOption(value: "All", title: "全部"),
        ThemedDropdownOption(value: "Scene", title: "Scene"),
        ThemedDropdownOption(value: "Video", title: "Video"),
        ThemedDropdownOption(value: "Web", title: "Web")
    ]

    private let sortOptions: [ThemedDropdownOption<SteamWorkshopQueryType>] = SteamWorkshopQueryType.allCases
        .filter { $0 != .textSearch }
        .map { qType in
            let symbol: String
            switch qType {
            case .trend: symbol = "flame"
            case .mostSubscribed: symbol = "arrow.down.circle"
            case .topRated: symbol = "star"
            case .latest: symbol = "clock"
            case .recentlyUpdated: symbol = "arrow.triangle.2.circlepath"
            case .textSearch: symbol = "magnifyingglass"
            }
            return ThemedDropdownOption(value: qType, title: qType.displayName, symbol: symbol)
        }

    var body: some View {
        if !steamSession.isLoggedIn {
            signedOutPrompt
        } else {
            VStack(spacing: 0) {
                filterHeader
                    .zIndex(1)
                Divider()

                if let error = viewModel.browseError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.caption)
                        Spacer()
                        Button("重试") {
                            Task { @MainActor in
                                await viewModel.browseWorkshop(reset: true)
                            }
                        }
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                }

                if viewModel.isBrowsingWorkshop && viewModel.browseResults.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("正在加载 Steam 创意工坊…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.browseResults.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        VStack(spacing: 18) {
                            LazyVGrid(columns: columns, spacing: 16) {
                                ForEach(viewModel.browseResults) { item in
                                    BrowseWorkshopCard(
                                        item: item,
                                        isSubscribed: steamSession.isSubscribed(item.workshopID),
                                        isSubscriptionPending: viewModel.pendingSubscriptionIDs.contains(item.workshopID),
                                        isInstalled: libraryStore.isWorkshopItemInstalled(String(item.workshopID)),
                                        downloadTask: downloadManager.task(for: item.workshopID),
                                        onToggleSubscribe: { viewModel.toggleSubscription(for: item) },
                                        onDownload: { viewModel.downloadWorkshopItem(item) },
                                        onCancelDownload: { downloadManager.cancel(workshopID: item.workshopID) },
                                        onRetryDownload: { downloadManager.retry(workshopID: item.workshopID) },
                                        onApply: { viewModel.applyInstalledWorkshopItem(workshopID: item.workshopID) }
                                    )
                                }
                            }

                            footerLoadMore
                        }
                        .padding(20)
                    }
                    .clipped()
                }
            }
            .onAppear {
                if viewModel.browseResults.isEmpty && !viewModel.isBrowsingWorkshop {
                    Task { @MainActor in
                        await viewModel.browseWorkshop(reset: true)
                    }
                }
            }
        }
    }

    private var signedOutPrompt: some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.cyan.opacity(0.2), Color.accentColor.opacity(0.14)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 84, height: 84)
                Image(systemName: "safari.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.accentColor)
                    .symbolRenderingMode(.hierarchical)
            }

            VStack(spacing: 6) {
                Text("浏览 Wallpaper Engine 创意工坊")
                    .font(.title2.weight(.semibold))
                Text("登录你自己的 Steam 账号后，即可零 API Key 直接浏览热门、最多订阅、评分最高与最新发布的壁纸，并一键订阅或下载到 Mac。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            Button {
                viewModel.presentSteamLogin()
            } label: {
                Label("登录 Steam 账号", systemImage: "person.badge.key.fill")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var filterHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ThemedDropdown(
                    selection: $viewModel.browseQueryType,
                    options: sortOptions,
                    popoverMinWidth: 150,
                    onChange: { newType in
                        if newType == .mostSubscribed || newType == .topRated {
                            viewModel.browseTimeRange = .allTime
                        } else if newType == .trend && viewModel.browseTimeRange == .allTime {
                            viewModel.browseTimeRange = .week
                        }
                        Task { @MainActor in
                            await viewModel.browseWorkshop(reset: true)
                        }
                    }
                )
                .frame(width: 128)

                if viewModel.browseQueryType == .trend
                    || viewModel.browseQueryType == .mostSubscribed
                    || viewModel.browseQueryType == .topRated {
                    let timeOptions: [ThemedDropdownOption<WorkshopTimeRange>] = WorkshopTimeRange.allCases
                        .filter { viewModel.browseQueryType == .trend ? $0 != .allTime : true }
                        .map { ThemedDropdownOption(value: $0, title: $0.displayName, symbol: "calendar") }
                    ThemedDropdown(
                        selection: $viewModel.browseTimeRange,
                        options: timeOptions,
                        popoverMinWidth: 136,
                        onChange: { _ in
                            Task { @MainActor in
                                await viewModel.browseWorkshop(reset: true)
                            }
                        }
                    )
                    .frame(width: 112)
                }

                // Themed search field capsule
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("搜索创意工坊壁纸…", text: $viewModel.browseSearchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .onSubmit {
                            Task { @MainActor in
                                await viewModel.browseWorkshop(reset: true)
                            }
                        }
                    if !viewModel.browseSearchText.isEmpty {
                        Button {
                            viewModel.browseSearchText = ""
                            Task { @MainActor in
                                await viewModel.browseWorkshop(reset: true)
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(minWidth: 170, maxWidth: 320, minHeight: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                        .allowsHitTesting(false)
                )

                Button {
                    Task { @MainActor in
                        await viewModel.browseWorkshop(reset: true)
                    }
                } label: {
                    Text("搜索")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Spacer(minLength: 8)

                ThemedSegmentedControl(
                    selection: $viewModel.browseTypeFilter,
                    options: typeOptions,
                    onChange: { _ in
                        Task { @MainActor in
                            await viewModel.browseWorkshop(reset: true)
                        }
                    }
                )
                .frame(width: 232)
            }

            HStack(spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(popularTags, id: \.self) { tag in
                            let selected = viewModel.browseSelectedTags.contains(tag)
                            Button {
                                if selected {
                                    viewModel.browseSelectedTags.remove(tag)
                                } else {
                                    viewModel.browseSelectedTags.insert(tag)
                                }
                                Task { @MainActor in
                                    await viewModel.browseWorkshop(reset: true)
                                }
                            } label: {
                                Text(tag)
                                    .font(.caption.weight(selected ? .semibold : .regular))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(
                                        selected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Divider()
                    .frame(height: 16)

                HStack(spacing: 10) {
                    Text("大众")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Toggle("敏感", isOn: $viewModel.includeQuestionable)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .onChange(of: viewModel.includeQuestionable) { _, _ in
                            Task { @MainActor in await viewModel.browseWorkshop(reset: true) }
                        }
                    Toggle("成人", isOn: $viewModel.includeMature)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .onChange(of: viewModel.includeMature) { _, _ in
                            Task { @MainActor in await viewModel.browseWorkshop(reset: true) }
                        }
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
    }

    private var footerLoadMore: some View {
        HStack(spacing: 12) {
            Text("已加载 \(viewModel.browseResults.count) / 共 \(viewModel.browseTotal) 项")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !viewModel.browseNextCursor.isEmpty && viewModel.browseNextCursor != "*" {
                Button {
                    Task { @MainActor in
                        await viewModel.loadMoreWorkshop()
                    }
                } label: {
                    if viewModel.isBrowsingWorkshop {
                        ProgressView()
                            .controlSize(.small)
                        Text("加载中…")
                    } else {
                        Text("加载更多")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBrowsingWorkshop)
            }
        }
        .padding(.top, 4)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text("未找到符合条件的创意工坊壁纸")
                .font(.headline)
                .foregroundStyle(.secondary)
            Button("重置筛选并重新加载") {
                viewModel.browseSearchText = ""
                viewModel.browseTypeFilter = "All"
                viewModel.browseSelectedTags.removeAll()
                viewModel.browseQueryType = .trend
                viewModel.browseTimeRange = .week
                Task { @MainActor in
                    await viewModel.browseWorkshop(reset: true)
                }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private final class BrowseCardHoverState: ObservableObject {
    @Published var isHovered: Bool = false
}

private struct BrowseWorkshopCard: View {
    let item: SteamWorkshopItem
    let isSubscribed: Bool
    let isSubscriptionPending: Bool
    let isInstalled: Bool
    let downloadTask: SteamDownloadTask?
    let onToggleSubscribe: () -> Void
    let onDownload: () -> Void
    let onCancelDownload: () -> Void
    let onRetryDownload: () -> Void
    let onApply: () -> Void

    @StateObject private var hoverState = BrowseCardHoverState()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                CachedThumbnailView(
                    url: item.thumbnailURL(),
                    fallbackSymbol: "photo",
                    fallbackColors: [Color.cyan.opacity(0.35), Color.indigo.opacity(0.45)],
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
                        Button("取消", action: onCancelDownload)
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
                            Label(
                                isSubscribed ? "已订阅" : "订阅",
                                systemImage: isSubscribed ? "checkmark" : "plus"
                            )
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(isSubscribed ? .green : .secondary)
                    .controlSize(.small)
                    .disabled(isSubscriptionPending)

                    if isInstalled {
                        Button(action: onApply) {
                            Label("立即应用", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else if downloadTask?.status.isFailed == true {
                        Button(action: onRetryDownload) {
                            Label("重试", systemImage: "arrow.clockwise")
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
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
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
