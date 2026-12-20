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
                VStack(alignment: .leading, spacing: 20) {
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

                    GroupBox("轮换计划与行为") {
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                            GridRow {
                                Text("目标显示器")
                                    .foregroundStyle(.secondary)
                                Picker("目标显示器", selection: binding(for: playlist, keyPath: \.screenID)) {
                                    Text("全部显示器").tag("all")
                                    ForEach(viewModel.connectedDisplays) { display in
                                        Text(display.displayLabel).tag(display.screenID)
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: 280)
                            }

                            GridRow {
                                Text("切换触发")
                                    .foregroundStyle(.secondary)
                                Picker("切换触发", selection: binding(for: playlist, keyPath: \.switchMode)) {
                                    ForEach(PlaylistSwitchMode.allCases) { mode in
                                        Text(localizedSwitchMode(mode)).tag(mode)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                            }

                            if playlist.switchMode == .timer {
                                GridRow {
                                    Text("切换间隔")
                                        .foregroundStyle(.secondary)
                                    HStack {
                                        Slider(
                                            value: binding(for: playlist, keyPath: \.intervalMinutes),
                                            in: 0.5...180,
                                            step: 0.5
                                        )
                                        Text(formatInterval(playlist.intervalMinutes))
                                            .font(.callout.monospacedDigit())
                                            .frame(width: 72, alignment: .trailing)
                                    }
                                }
                            }

                            GridRow {
                                Text("播放顺序")
                                    .foregroundStyle(.secondary)
                                Picker("播放顺序", selection: binding(for: playlist, keyPath: \.order)) {
                                    ForEach(PlaylistOrder.allCases) { order in
                                        Text(order == .sequential ? "顺序" : "随机").tag(order)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                            }

                            GridRow {
                                Text("淡入淡出")
                                    .foregroundStyle(.secondary)
                                HStack {
                                    Slider(
                                        value: binding(for: playlist, keyPath: \.crossfadeSeconds),
                                        in: 0...3,
                                        step: 0.1
                                    )
                                    Text(String(format: "%.1f 秒", playlist.crossfadeSeconds))
                                        .font(.callout.monospacedDigit())
                                        .frame(width: 72, alignment: .trailing)
                                }
                            }
                        }
                        .padding(8)
                    }

                    GroupBox("列表中的壁纸（\(playlist.wallpaperIDs.count)）") {
                        VStack(alignment: .leading, spacing: 10) {
                            if playlist.wallpaperIDs.isEmpty {
                                Text("从下方添加壁纸以开始自动轮换。")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 8)
                            } else {
                                ForEach(playlist.wallpaperIDs, id: \.self) { wid in
                                    if let item = libraryStore.wallpaper(withID: wid) {
                                        HStack(spacing: 10) {
                                            AsyncThumbnailImage(url: item.previewURL, fallbackType: item.type, maxPixelSize: 200)
                                                .frame(width: 64, height: 36)
                                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(item.title)
                                                    .font(.callout.weight(.medium))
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
                                        Divider()
                                    }
                                }
                            }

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
                                    Label("添加壁纸…", systemImage: "plus.circle")
                                }
                                .menuStyle(.borderedButton)
                            }
                        }
                        .padding(8)
                    }
                }
                .padding(24)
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
