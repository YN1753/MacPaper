import MacPaperCore
import MacPaperRenderers
import MacPaperSteam
import SwiftUI
import UniformTypeIdentifiers

private final class MainContentViewState: ObservableObject {
    @Published var columnVisibility: NavigationSplitViewVisibility = .all
    @Published var isSearchPresented: Bool = false
}

struct MainContentView: View {
    @ObservedObject var viewModel: AppViewModel
    @StateObject private var uiState = MainContentViewState()

    var body: some View {
        NavigationSplitView(columnVisibility: $uiState.columnVisibility) {
            SidebarView(
                viewModel: viewModel,
                libraryStore: viewModel.libraryStore,
                coordinator: viewModel.coordinator,
                steamSession: viewModel.steamSession,
                downloadManager: viewModel.downloadManager,
                updater: viewModel.updater,
                telemetryModel: viewModel.telemetryModel
            )
            .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 268)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .overlay(alignment: .bottom) {
                    if let message = viewModel.statusMessage {
                        statusToast(message, isError: viewModel.statusIsError)
                            .padding(.bottom, 16)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.22), value: viewModel.statusMessage)
        }
        .inspector(isPresented: inspectorBinding) {
            InspectorView(
                viewModel: viewModel,
                libraryStore: viewModel.libraryStore,
                coordinator: viewModel.coordinator
            )
            .inspectorColumnWidth(min: 256, ideal: 286, max: 340)
        }
        .navigationTitle(viewModel.selectedSection.title)
        .navigationSubtitle(viewModel.navigationSubtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if viewModel.selectedSection.isGallerySection {
                    Menu {
                        Picker("排序方式", selection: $viewModel.sortOption) {
                            ForEach(WallpaperSortOption.allCases) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                    } label: {
                        Label("排序", systemImage: "arrow.up.arrow.down")
                    }
                    .help("排序壁纸")

                    Button {
                        viewModel.importViaPanel()
                    } label: {
                        Label("导入", systemImage: "plus")
                    }
                    .help("导入本地壁纸文件夹或视频 (⌘I)")

                    ToolbarRescanButton(libraryStore: viewModel.libraryStore) {
                        viewModel.rescanLibraries()
                    }

                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            viewModel.showInspector.toggle()
                        }
                    } label: {
                        Label("检查器", systemImage: "sidebar.right")
                    }
                    .help("显示/隐藏检查器 (⌥⌘I)")
                }

                ToolbarPlaybackButtons(coordinator: viewModel.coordinator)

                ToolbarUpdateButton(updater: viewModel.updater) {
                    viewModel.checkForUpdatesManually()
                }
            }
        }
        .modifier(ConditionalSearchableModifier(
            enabled: viewModel.selectedSection.isGallerySection || viewModel.selectedSection == .steamSubscriptions,
            text: $viewModel.searchText,
            isPresented: $uiState.isSearchPresented,
            prompt: viewModel.selectedSection == .steamSubscriptions ? "搜索订阅标题、标签或 ID" : "搜索壁纸名称、标签或 Workshop ID"
        ))
        .onChange(of: viewModel.searchFocusTrigger) { _, _ in
            uiState.isSearchPresented = true
        }
        .onDrop(of: [.fileURL], isTargeted: $viewModel.isDropTargeted) { providers in
            viewModel.handleDrop(providers: providers)
        }
        .overlay {
            if viewModel.isDropTargeted {
                dropOverlay
            }
        }
        .sheet(isPresented: $viewModel.isShowingSteamLogin) {
            SteamLoginSheet(viewModel: viewModel, session: viewModel.steamSession)
        }
        .sheet(isPresented: $viewModel.isShowingUpdateSheet) {
            UpdateSheet(
                updater: viewModel.updater,
                onClose: { viewModel.isShowingUpdateSheet = false }
            )
        }
        .sheet(item: $viewModel.pendingWebTrustItem) { item in
            WebTrustSheet(
                item: item,
                onTrustAndApply: { viewModel.trustAndApplyPendingWeb() },
                onCancel: { viewModel.cancelPendingWebTrust() }
            )
        }
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.showInspector && viewModel.selectedSection.isGallerySection },
            set: { newValue in
                if viewModel.selectedSection.isGallerySection {
                    viewModel.showInspector = newValue
                }
            }
        )
    }

    @ViewBuilder
    private var detailContent: some View {
        switch viewModel.selectedSection {
        case .all, .favorites, .type:
            WallpaperGridView(
                viewModel: viewModel,
                libraryStore: viewModel.libraryStore,
                coordinator: viewModel.coordinator,
                steamSession: viewModel.steamSession
            )
        case .workshopBrowse:
            SteamWorkshopBrowseView(
                viewModel: viewModel,
                steamSession: viewModel.steamSession,
                downloadManager: viewModel.downloadManager,
                libraryStore: viewModel.libraryStore
            )
        case .steamSubscriptions:
            SteamSubscriptionsView(
                viewModel: viewModel,
                steamSession: viewModel.steamSession,
                downloadManager: viewModel.downloadManager,
                libraryStore: viewModel.libraryStore
            )
        case .downloads:
            DownloadsView(
                viewModel: viewModel,
                downloadManager: viewModel.downloadManager
            )
        case .playlists:
            PlaylistsView(
                viewModel: viewModel,
                libraryStore: viewModel.libraryStore
            )
        case .performance:
            PerformanceDashboardView(
                viewModel: viewModel,
                libraryStore: viewModel.libraryStore,
                coordinator: viewModel.coordinator,
                governor: viewModel.governor,
                telemetryModel: viewModel.telemetryModel
            )
        }
    }

    private var dropOverlay: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                .padding(20)
            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Color.accentColor)
                    .symbolRenderingMode(.hierarchical)
                Text("拖放以导入本地壁纸")
                    .font(.title3.weight(.semibold))
                Text("支持 Wallpaper Engine 目录或 .mp4 / .mov / .m4v / .webm / .mkv 视频文件")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .allowsHitTesting(false)
    }

    private func statusToast(_ message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isError ? Color.white : Color.accentColor)
            Text(message)
                .font(.callout)
                .foregroundStyle(isError ? Color.white : Color.primary)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background {
            if isError {
                Capsule().fill(Color.red.opacity(0.92))
            } else {
                Capsule().fill(.regularMaterial)
            }
        }
        .overlay(
            Capsule()
                .strokeBorder(
                    isError ? Color.white.opacity(0.25) : Color(nsColor: .separatorColor).opacity(0.6),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.16), radius: 10, y: 3)
        .allowsHitTesting(false)
    }
}

private struct ToolbarRescanButton: View {
    @ObservedObject var libraryStore: WallpaperLibraryStore
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if libraryStore.isScanning {
                ProgressView()
                    .controlSize(.small)
            } else {
                Label("刷新", systemImage: "arrow.clockwise")
            }
        }
        .disabled(libraryStore.isScanning)
        .help("重新扫描壁纸库 (⌘⇧R)")
    }
}

private struct ToolbarPlaybackButtons: View {
    @ObservedObject var coordinator: DesktopWallpaperCoordinator

    var body: some View {
        Button {
            coordinator.toggleAllPaused()
        } label: {
            Label(
                coordinator.isAllPaused ? "恢复" : "暂停",
                systemImage: coordinator.isAllPaused ? "play.fill" : "pause.fill"
            )
        }
        .help("播放或暂停全部壁纸 (⇧Space)")

        Button {
            coordinator.toggleAllMuted()
        } label: {
            Label(
                coordinator.isAllMuted ? "取消静音" : "静音",
                systemImage: coordinator.isAllMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
            )
        }
        .help("静音或恢复壁纸音频 (⌘M)")
    }
}

private struct ToolbarUpdateButton: View {
    @ObservedObject var updater: AppUpdater
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                if case .checking = updater.state {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: updater.hasAvailableUpdate ? "arrow.down.app.fill" : "arrow.down.app")
                        .foregroundStyle(updater.hasAvailableUpdate ? Color.accentColor : Color.primary)
                }
                if updater.hasAvailableUpdate {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .offset(x: 2, y: -2)
                        .allowsHitTesting(false)
                }
            }
        }
        .help(updater.hasAvailableUpdate
            ? "发现新版本 v\(updater.latestRelease?.version.description ?? "")，点击更新"
            : "检查软件更新…")
    }
}

private struct ConditionalSearchableModifier: ViewModifier {
    let enabled: Bool
    @Binding var text: String
    @Binding var isPresented: Bool
    let prompt: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.searchable(
                text: $text,
                isPresented: $isPresented,
                placement: .toolbar,
                prompt: prompt
            )
        } else {
            content
        }
    }
}
