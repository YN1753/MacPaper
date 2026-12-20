import MacPaperCore
import SwiftUI

private final class PlaylistsViewState: ObservableObject {
    @Published var selectedPlaylistID: String?
    @Published var newPlaylistName: String = ""
    @Published var showingNewSheet: Bool = false
}

struct PlaylistsView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var libraryStore: WallpaperLibraryStore
    @StateObject private var uiState = PlaylistsViewState()

    private let switchModeOptions: [ThemedDropdownOption<PlaylistSwitchMode>] = [
        ThemedDropdownOption(value: .timer, title: "定时", symbol: "timer"),
        ThemedDropdownOption(value: .onWake, title: "唤醒时", symbol: "sunrise"),
        ThemedDropdownOption(value: .videoEnd, title: "视频结束", symbol: "film"),
        ThemedDropdownOption(value: .manual, title: "仅手动", symbol: "hand.tap")
    ]

    private let orderOptions: [ThemedDropdownOption<PlaylistOrder>] = [
        ThemedDropdownOption(value: .sequential, title: "顺序", symbol: "list.number"),
        ThemedDropdownOption(value: .random, title: "随机", symbol: "shuffle")
    ]

    var body: some View {
        HSplitView {
            playlistListColumn
                .frame(minWidth: 210, idealWidth: 250, maxWidth: 300)

            playlistEditorColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if uiState.selectedPlaylistID == nil {
                uiState.selectedPlaylistID = libraryStore.playlists.first?.id
            }
        }
        .sheet(isPresented: $uiState.showingNewSheet) {
            createPlaylistSheet
        }
    }

    private var playlistListColumn: some View {
        VStack(spacing: 0) {
            HStack {
                Text("播放列表")
                    .font(.headline)
                Spacer()
                Button {
                    uiState.newPlaylistName = "播放列表 \(libraryStore.playlists.count + 1)"
                    uiState.showingNewSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("新建播放列表")
            }
            .padding(12)

            Divider()

            if libraryStore.playlists.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("暂无播放列表")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                    Button("创建播放列表") {
                        uiState.newPlaylistName = "日常轮换"
                        uiState.showingNewSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                List(selection: $uiState.selectedPlaylistID) {
                    ForEach(libraryStore.playlists) { playlist in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(playlist.name)
                                    .font(.callout.weight(.medium))
                                Text("\(playlist.wallpaperIDs.count) 项 · \(localizedSwitchMode(playlist.switchMode))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if playlist.isEnabled {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 7, height: 7)
                            }
                        }
                        .tag(playlist.id)
                        .contextMenu {
                            Button("立即切换下一张") {
                                viewModel.coordinator.advancePlaylist(playlist)
                            }
                            Divider()
                            Button("删除播放列表", role: .destructive) {
                                libraryStore.deletePlaylist(id: playlist.id)
                                if uiState.selectedPlaylistID == playlist.id {
                                    uiState.selectedPlaylistID = libraryStore.playlists.first?.id
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
    }

    @ViewBuilder
    private var playlistEditorColumn: some View {
        if let playlistID = uiState.selectedPlaylistID,
           let playlist = libraryStore.playlists.first(where: { $0.id == playlistID }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        TextField("播放列表名称", text: binding(for: playlist, keyPath: \.name))
                            .font(.title2.weight(.semibold))
                            .textFieldStyle(.plain)

                        Spacer()

                        Toggle("启用", isOn: binding(for: playlist, keyPath: \.isEnabled))
                            .toggleStyle(.switch)

                        Button {
                            viewModel.coordinator.advancePlaylist(playlist)
                        } label: {
                            Label("立即切换下一张", systemImage: "forward.end.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(playlist.wallpaperIDs.isEmpty)

                        Button(role: .destructive) {
                            libraryStore.deletePlaylist(id: playlist.id)
                            uiState.selectedPlaylistID = libraryStore.playlists.first?.id
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.bordered)
                        .help("删除播放列表")
                    }

                    AppSectionCard(
                        title: "轮换计划与行为",
                        subtitle: "配置目标显示器、触发条件与过渡效果",
                        icon: "repeat",
                        tint: .blue
                    ) {
                        VStack(alignment: .leading, spacing: 14) {
                            settingRow(label: "目标显示器") {
                                ThemedDropdown(
                                    selection: binding(for: playlist, keyPath: \.screenID),
                                    options: displayOptions,
                                    popoverMinWidth: 240
                                )
                                .frame(maxWidth: 320)
                            }

                            Divider().opacity(0.5)

                            settingRow(label: "切换触发") {
                                ThemedSegmentedControl(
                                    selection: binding(for: playlist, keyPath: \.switchMode),
                                    options: switchModeOptions
                                )
                                .frame(maxWidth: 380)
                            }

                            if playlist.switchMode == .timer {
                                Divider().opacity(0.5)
                                settingRow(label: "切换间隔") {
                                    HStack(spacing: 10) {
                                        Slider(
                                            value: binding(for: playlist, keyPath: \.intervalMinutes),
                                            in: 0.5...180,
                                            step: 0.5
                                        )
                                        Text(formatInterval(playlist.intervalMinutes))
                                            .font(.callout.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 72, alignment: .trailing)
                                    }
                                    .frame(maxWidth: 380)
                                }
                            }

                            Divider().opacity(0.5)

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 16)], spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("播放顺序")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    ThemedSegmentedControl(
                                        selection: binding(for: playlist, keyPath: \.order),
                                        options: orderOptions
                                    )
                                }

                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("淡入淡出")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text(String(format: "%.1f 秒", playlist.crossfadeSeconds))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    Slider(
                                        value: binding(for: playlist, keyPath: \.crossfadeSeconds),
                                        in: 0...3,
                                        step: 0.1
                                    )
                                }
                            }
                        }
                    }

                    AppSectionCard(
                        title: "列表中的壁纸",
                        subtitle: "当前共 \(playlist.wallpaperIDs.count) 张壁纸参与轮换",
                        icon: "photo.stack",
                        tint: .purple
                    ) {
                        let available = libraryStore.wallpapers.filter { !playlist.wallpaperIDs.contains($0.id) }
                        if !available.isEmpty {
                            Menu {
                                ForEach(available) { item in
                                    Button(item.title) {
                                        var updated = playlist
                                        updated.wallpaperIDs.append(item.id)
                                        libraryStore.updatePlaylist(updated)
                                    }
                                }
                            } label: {
                                Label("添加壁纸", systemImage: "plus.circle.fill")
                                    .font(.caption.weight(.semibold))
                            }
                            .menuStyle(.borderedButton)
                            .controlSize(.small)
                        }
                    } content: {
                        VStack(alignment: .leading, spacing: 10) {
                            if playlist.wallpaperIDs.isEmpty {
                                Text("从右上角添加壁纸以开始自动轮换。")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 8)
                            } else {
                                ForEach(Array(playlist.wallpaperIDs.enumerated()), id: \.element) { idx, wid in
                                    if let item = libraryStore.wallpaper(withID: wid) {
                                        HStack(spacing: 12) {
                                            AsyncThumbnailImage(url: item.previewURL, fallbackType: item.type, maxPixelSize: 200)
                                                .frame(width: 68, height: 38)
                                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.title)
                                                    .font(.callout.weight(.medium))
                                                    .lineLimit(1)
                                                Text(item.type.displayName)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Button {
                                                var updated = playlist
                                                updated.wallpaperIDs.removeAll { $0 == wid }
                                                libraryStore.updatePlaylist(updated)
                                            } label: {
                                                Image(systemName: "minus.circle")
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.borderless)
                                            .help("从播放列表移除")
                                        }
                                        if idx < playlist.wallpaperIDs.count - 1 {
                                            Divider().opacity(0.6)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: 920)
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "list.bullet.rectangle.portrait")
                    .font(.system(size: 36))
                    .foregroundStyle(.tertiary)
                Text("选择或创建播放列表")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("支持按定时、唤醒或视频结束自动轮换桌面壁纸。")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var displayOptions: [ThemedDropdownOption<String>] {
        var opts: [ThemedDropdownOption<String>] = [
            ThemedDropdownOption(value: "all", title: "全部显示器", symbol: "display.2", tint: .accentColor)
        ]
        for display in viewModel.connectedDisplays {
            opts.append(
                ThemedDropdownOption(
                    value: display.screenID,
                    title: display.displayLabel,
                    symbol: "display"
                )
            )
        }
        return opts
    }

    private func settingRow<Control: View>(label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 16) {
            Text(label)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 90, alignment: .leading)
            control()
            Spacer(minLength: 0)
        }
    }

    private var createPlaylistSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建播放列表")
                .font(.headline)
            TextField("播放列表名称", text: $uiState.newPlaylistName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { uiState.showingNewSheet = false }
                Button("创建") {
                    let trimmed = uiState.newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    let created = WallpaperPlaylist(name: trimmed, isEnabled: true)
                    libraryStore.addPlaylist(created)
                    uiState.selectedPlaylistID = created.id
                    uiState.showingNewSheet = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func binding<Value>(
        for playlist: WallpaperPlaylist,
        keyPath: WritableKeyPath<WallpaperPlaylist, Value>
    ) -> Binding<Value> {
        Binding(
            get: { playlist[keyPath: keyPath] },
            set: { newValue in
                var updated = playlist
                updated[keyPath: keyPath] = newValue
                libraryStore.updatePlaylist(updated)
            }
        )
    }

    private func localizedSwitchMode(_ mode: PlaylistSwitchMode) -> String {
        switch mode {
        case .timer: return "定时"
        case .onWake: return "唤醒时"
        case .videoEnd: return "视频结束"
        case .manual: return "仅手动"
        }
    }

    private func formatInterval(_ minutes: Double) -> String {
        if minutes < 1 {
            return "\(Int(round(minutes * 60))) 秒"
        }
        if minutes == floor(minutes) {
            return "\(Int(minutes)) 分钟"
        }
        return String(format: "%.1f 分钟", minutes)
    }
}
