import AppKit
import MacPaperCore
import MacPaperRenderers
import MacPaperSteam
import SwiftUI

struct WallpaperGridView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var libraryStore: WallpaperLibraryStore
    @ObservedObject var coordinator: DesktopWallpaperCoordinator
    @ObservedObject var steamSession: SteamSessionManager

    private let columns = [
        GridItem(.adaptive(minimum: 225, maximum: 320), spacing: 16, alignment: .top)
    ]

    var body: some View {
        let items = viewModel.filteredWallpapers
        if items.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(items) { item in
                        WallpaperCardView(
                            item: item,
                            isSelected: viewModel.selectedWallpaperID == item.id,
                            activeScreens: coordinator.activeScreenNames(for: item.id),
                            onSelect: {
                                viewModel.selectedWallpaperID = item.id
                            },
                            onApply: {
                                viewModel.applyWallpaper(item)
                            },
                            onApplyAll: {
                                viewModel.applyWallpaper(item, allDisplays: true)
                            },
                            onToggleFavorite: {
                                viewModel.toggleFavorite(item)
                            },
                            onReveal: {
                                viewModel.revealInFinder(item)
                            },
                            onRemove: {
                                viewModel.removeWallpaper(item)
                            }
                        )
                    }
                }
                .padding(20)
            }
            .clipped()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.18), Color.purple.opacity(0.12)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 82, height: 82)
                Image(systemName: viewModel.searchText.isEmpty ? "sparkles.rectangle.stack" : "magnifyingglass")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .symbolRenderingMode(.hierarchical)
            }

            VStack(spacing: 6) {
                Text(emptyTitle)
                    .font(.title2.weight(.semibold))
                Text(emptySubtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            HStack(spacing: 10) {
                if !viewModel.searchText.isEmpty {
                    Button("清除搜索") {
                        viewModel.searchText = ""
                    }
                    .buttonStyle(.borderedProminent)
                } else if steamSession.isLoggedIn {
                    let subCount = steamSession.subscriptions.count
                    Button {
                        viewModel.selectedSection = .steamSubscriptions
                    } label: {
                        Label("前往我的订阅 (\(subCount))", systemImage: "icloud.and.arrow.down.fill")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        let newFilter: String
                        if case .type(let t) = viewModel.selectedSection {
                            newFilter = t.displayName
                        } else {
                            newFilter = "All"
                        }
                        let changed = viewModel.browseTypeFilter != newFilter
                        viewModel.browseTypeFilter = newFilter
                        viewModel.selectedSection = .workshopBrowse
                        if changed && !viewModel.browseResults.isEmpty {
                            Task { @MainActor in
                                await viewModel.browseWorkshop(reset: true)
                            }
                        }
                    } label: {
                        if case .type(let t) = viewModel.selectedSection {
                            Label("前往创意工坊浏览 \(t.displayName)", systemImage: "safari.fill")
                        } else {
                            Label("浏览创意工坊", systemImage: "safari.fill")
                        }
                    }
                    .buttonStyle(.bordered)

                    Button {
                        viewModel.generateSamples()
                    } label: {
                        if libraryStore.isGeneratingSamples {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在生成…")
                        } else {
                            Label("生成内置样例", systemImage: "wand.and.stars")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(libraryStore.isGeneratingSamples)

                    Button {
                        viewModel.importViaPanel()
                    } label: {
                        Label("导入本地视频", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        viewModel.presentSteamLogin()
                    } label: {
                        Label("登录 Steam 获取我的订阅", systemImage: "person.badge.key.fill")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        viewModel.generateSamples()
                    } label: {
                        if libraryStore.isGeneratingSamples {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在生成…")
                        } else {
                            Label("生成内置样例", systemImage: "wand.and.stars")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(libraryStore.isGeneratingSamples)

                    Button {
                        viewModel.importViaPanel()
                    } label: {
                        Label("导入本地文件/视频", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.top, 4)

            if viewModel.searchText.isEmpty && libraryStore.wallpapers.isEmpty && !steamSession.isLoggedIn {
                Text("零共享 Steam API Key，无需安装 Windows 或 DepotDownloader。登录后直接同步你账号下的 Wallpaper Engine (431960) 订阅。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyTitle: String {
        if !viewModel.searchText.isEmpty {
            return "未找到匹配的壁纸"
        }
        switch viewModel.selectedSection {
        case .favorites: return "暂无收藏壁纸"
        case .type(let t): return "暂无 \(t.displayName) 类型壁纸"
        default: return "壁纸库还是空的"
        }
    }

    private var emptySubtitle: String {
        if !viewModel.searchText.isEmpty {
            return "请尝试其他关键词、标签或 Workshop ID。"
        }
        if viewModel.selectedSection == .favorites {
            return "点击任意壁纸卡片上的爱心图标，即可固定到此分类。"
        }
        if steamSession.isLoggedIn {
            let name = steamSession.accountName ?? "Steam 账号"
            let subCount = steamSession.subscriptions.count
            return "已登录 \(name)，已同步 \(subCount) 个 Steam 订阅。前往「Steam 订阅」或「浏览创意工坊」下载壁纸，或先生成样例。"
        }
        return "登录你的 Steam 账号即可同步并下载 Wallpaper Engine 订阅，也可以先生成原生 Apple Silicon 样例或导入本地视频。"
    }
}

private final class HoverStateBox: ObservableObject {
    @Published var isHovered: Bool = false
}

private struct WallpaperCardView: View {
    let item: WallpaperItem
    let isSelected: Bool
    let activeScreens: [String]
    let onSelect: () -> Void
    let onApply: () -> Void
    let onApplyAll: () -> Void
    let onToggleFavorite: () -> Void
    let onReveal: () -> Void
    let onRemove: () -> Void

    @StateObject private var hoverState = HoverStateBox()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                AsyncThumbnailImage(url: item.previewURL, fallbackType: item.type)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack {
                    HStack(spacing: 6) {
                        badgePill(item.type.badgeLabel, color: typeTintColor(item.type))
                        Spacer()
                        if !activeScreens.isEmpty {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 6, height: 6)
                                Text(activeScreens.count == 1 ? activeScreens[0] : "\(activeScreens.count) 显示器")
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.ultraThinMaterial, in: Capsule())
                            .foregroundStyle(.primary)
                        }
                    }
                    .padding(8)

                    Spacer()

                    if hoverState.isHovered {
                        HStack {
                            Button(action: onApply) {
                                Label("应用", systemImage: "play.fill")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Spacer()

                            Button(action: onToggleFavorite) {
                                Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(item.isFavorite ? .pink : .primary)
                                    .frame(width: 26, height: 24)
                                    .background(.regularMaterial, in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(8)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color(nsColor: .separatorColor).opacity(hoverState.isHovered ? 0.7 : 0.35),
                        lineWidth: isSelected ? 2.5 : 1
                    )
                    .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(hoverState.isHovered ? 0.16 : 0.08), radius: hoverState.isHovered ? 10 : 4, y: hoverState.isHovered ? 4 : 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if item.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(.pink)
                    }
                }

                HStack(spacing: 6) {
                    Label(item.source.displayName, systemImage: item.source.sfSymbol)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if item.fileSizeBytes > 0 {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(item.formattedFileSize)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if !item.properties.isEmpty {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text("\(item.properties.count) 属性")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                hoverState.isHovered = hovering
            }
        }
        .onTapGesture(count: 2) {
            onSelect()
            onApply()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .contextMenu {
            Button("应用到当前显示器", action: onApply)
            Button("应用到全部显示器", action: onApplyAll)
            Divider()
            Button(item.isFavorite ? "取消收藏" : "添加到收藏", action: onToggleFavorite)
            Button("在 Finder 中显示", action: onReveal)
            Divider()
            Button("从壁纸库移除", role: .destructive, action: onRemove)
        }
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .tracking(0.3)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3)
            .background(color.opacity(0.85), in: Capsule())
            .foregroundStyle(.white)
    }

    private func typeTintColor(_ type: WallpaperType) -> Color {
        switch type {
        case .scene: return .purple
        case .video: return .blue
        case .web: return .teal
        case .application: return .orange
        case .unknown: return .gray
        }
    }
}

struct AsyncThumbnailImage: View {
    let url: URL?
    let fallbackType: WallpaperType
    var maxPixelSize: Int = 640

    var body: some View {
        CachedThumbnailView(
            url: url,
            fallbackSymbol: fallbackType.sfSymbol,
            fallbackColors: gradientColors(for: fallbackType),
            maxPixelSize: maxPixelSize
        )
    }

    private func gradientColors(for type: WallpaperType) -> [Color] {
        switch type {
        case .scene: return [Color.indigo.opacity(0.75), Color.purple.opacity(0.65)]
        case .video: return [Color.blue.opacity(0.75), Color.cyan.opacity(0.55)]
        case .web: return [Color.teal.opacity(0.75), Color.green.opacity(0.55)]
        case .application: return [Color.orange.opacity(0.7), Color.pink.opacity(0.55)]
        case .unknown: return [Color.gray.opacity(0.6), Color.secondary.opacity(0.5)]
        }
    }
}
