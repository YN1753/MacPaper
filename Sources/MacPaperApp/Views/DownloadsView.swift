import MacPaperSteam
import SwiftUI

struct DownloadsView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var downloadManager: WorkshopDownloadManager

    var body: some View {
        let tasks = downloadManager.tasks

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("下载任务")
                        .font(.headline)
                    Text("进行中 \(downloadManager.activeCount) · 总计 \(tasks.count) 项")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if downloadManager.activeCount > 0 {
                    HStack(spacing: 8) {
                        ProgressView(value: downloadManager.totalProgress)
                            .frame(width: 120)
                            .controlSize(.small)
                        Text("\(Int(round(downloadManager.totalProgress * 100)))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Button("打开下载目录") {
                    viewModel.revealWorkshopDirectory()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("清除失败") {
                    downloadManager.clearFailed()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!tasks.contains(where: { $0.status.isFailed }))

                Button("清除已完成") {
                    downloadManager.clearCompleted()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!tasks.contains(where: { $0.status == .completed || $0.status == .cancelled }))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
            .zIndex(1)

            Divider()

            if tasks.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 38))
                        .foregroundStyle(.tertiary)
                    Text("暂无下载任务")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("前往「Steam 订阅」选择你喜爱的 Wallpaper Engine 壁纸，原生 CDN 下载器将并发拉取并校验文件。")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 400)
                    Button("浏览 Steam 订阅") {
                        viewModel.selectedSection = .steamSubscriptions
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(tasks) { task in
                            DownloadTaskRow(
                                task: task,
                                onCancel: { downloadManager.cancel(workshopID: task.workshopID) },
                                onRetry: { downloadManager.retry(workshopID: task.workshopID) },
                                onRemove: { downloadManager.removeTask(workshopID: task.workshopID) },
                                onApply: { viewModel.applyInstalledWorkshopItem(workshopID: task.workshopID) }
                            )
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: 960)
                    .frame(maxWidth: .infinity)
                }
                .clipped()
            }
        }
    }
}

private struct DownloadTaskRow: View {
    let task: SteamDownloadTask
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onRemove: () -> Void
    let onApply: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            CachedThumbnailView(
                url: SteamWorkshopItem.resizedPreviewURL(task.previewURL, width: 256, height: 144),
                fallbackSymbol: "arrow.down.doc",
                fallbackColors: [Color.secondary.opacity(0.25), Color.secondary.opacity(0.15)],
                maxPixelSize: 256
            )
            .frame(width: 96, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(task.title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    statusPill
                }

                ProgressView(value: task.status == .completed ? 1.0 : task.progress)
                    .controlSize(.small)

                HStack(spacing: 10) {
                    Text(byteProgressText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    if task.totalChunks > 0 {
                        Text("分块 \(task.completedChunks)/\(task.totalChunks)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if case .downloading = task.status, task.speedBytesPerSecond > 0 {
                        Text(String(format: "%.2f MB/s", task.speedBytesPerSecond / (1024 * 1024)))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }

                    if let eta = task.etaSeconds, eta > 0, case .downloading = task.status {
                        Text("剩余 \(formatETA(eta))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if let failMsg = task.status.failureMessage {
                        Text(failMsg)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .help(failMsg)
                    }

                    Spacer()
                }
            }

            rowActions
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    @ViewBuilder
    private var rowActions: some View {
        switch task.status {
        case .queued, .resolving, .downloading, .validating:
            Button("取消", action: onCancel)
                .buttonStyle(.bordered)
                .controlSize(.small)
        case .completed:
            HStack(spacing: 6) {
                Button {
                    onApply()
                } label: {
                    Label("应用到桌面", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("移除此记录")
            }
        case .failed, .cancelled:
            HStack(spacing: 6) {
                Button("重试", action: onRetry)
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                Button(action: onRemove) {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("移除此记录")
            }
        }
    }

    private var statusPill: some View {
        let (label, color): (String, Color) = {
            switch task.status {
            case .queued: return ("排队中", .secondary)
            case .resolving: return ("解析中", .blue)
            case .downloading: return ("下载中 \(Int(round(task.progress * 100)))%", .accentColor)
            case .validating: return ("校验中", .orange)
            case .completed: return ("已完成", .green)
            case .failed: return ("失败", .red)
            case .cancelled: return ("已取消", .secondary)
            }
        }()

        return Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private var byteProgressText: String {
        let done = ByteCountFormatter.string(fromByteCount: task.downloadedBytes, countStyle: .file)
        if task.totalBytes > 0 {
            let total = ByteCountFormatter.string(fromByteCount: task.totalBytes, countStyle: .file)
            return "\(done) / \(total)"
        }
        return done
    }

    private func formatETA(_ seconds: Double) -> String {
        let s = Int(ceil(seconds))
        if s < 60 { return "\(s)秒" }
        let m = s / 60
        let rem = s % 60
        return "\(m)分\(rem)秒"
    }
}
