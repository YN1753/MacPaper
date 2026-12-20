import AppKit
import MacPaperCore
import MacPaperRenderers
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var coordinator: DesktopWallpaperCoordinator
    @ObservedObject var libraryStore: WallpaperLibraryStore
    @ObservedObject var telemetryModel: TelemetryViewModel
    let onRegisterWindowOpener: (@escaping () -> Void) -> Void
    let onOpenMain: () -> Void
    let onCheckForUpdates: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .symbolRenderingMode(.hierarchical)
                VStack(alignment: .leading, spacing: 1) {
                    Text("MacPaper")
                        .font(.headline)
                    Text(telemetryModel.snapshot.chipName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                telemetryPill
            }

            Divider()

            if coordinator.sessions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "display")
                        .foregroundStyle(.tertiary)
                    Text("当前没有运行中的动态壁纸")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(coordinator.sessions.values.sorted(by: { $0.displayID < $1.displayID }))) { session in
                        HStack(spacing: 8) {
                            AsyncThumbnailImage(
                                url: session.wallpaper.previewURL,
                                fallbackType: session.wallpaper.type,
                                maxPixelSize: 160
                            )
                            .frame(width: 48, height: 27)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(session.wallpaper.title)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                Text(session.governorState.badgeText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                coordinator.setDisplayPaused(!session.isManuallyPaused, for: session.displayID)
                            } label: {
                                Image(systemName: session.isManuallyPaused ? "play.fill" : "pause.fill")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .help(session.isManuallyPaused ? "恢复此显示器" : "暂停此显示器")
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                Button {
                    coordinator.toggleAllPaused()
                } label: {
                    Label(
                        coordinator.isAllPaused ? "恢复" : "暂停",
                        systemImage: coordinator.isAllPaused ? "play.fill" : "pause.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    coordinator.toggleAllMuted()
                } label: {
                    Label(
                        coordinator.isAllMuted ? "取消静音" : "静音",
                        systemImage: coordinator.isAllMuted ? "speaker.slash" : "speaker.wave.2"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if libraryStore.playlists.contains(where: \.isEnabled) {
                    Button {
                        coordinator.advanceActivePlaylist()
                    } label: {
                        Image(systemName: "forward.end.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("切换到播放列表下一张")
                }
            }

            HStack(spacing: 6) {
                Button("打开 MacPaper") {
                    onRegisterWindowOpener { [openWindow] in
                        openWindow(id: "main")
                    }
                    onOpenMain()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    onRegisterWindowOpener { [openWindow] in
                        openWindow(id: "main")
                    }
                    onOpenMain()
                    onCheckForUpdates()
                } label: {
                    Label("检查更新", systemImage: "arrow.down.app")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("检查软件更新…")

                Spacer()

                Button("退出") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            onRegisterWindowOpener { [openWindow] in
                openWindow(id: "main")
            }
        }
    }

    private var telemetryPill: some View {
        let snap = telemetryModel.snapshot
        let cpu = String(format: "%.0f%%", snap.processCPUUsagePercent)
        let mem = String(format: "%.0fM", snap.processMemoryMB)
        let fps = coordinator.sessions.isEmpty ? "—" : "\(Int(round(snap.averageFPS)))fps"

        return Text("\(cpu) · \(mem) · \(fps)")
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
            .foregroundStyle(Color.accentColor)
    }
}
