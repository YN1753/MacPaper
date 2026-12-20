import AppKit
import MacPaperCore
import SwiftUI

struct UpdateSheet: View {
    @ObservedObject var updater: AppUpdater
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            Divider()

            contentBody
                .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)

            Divider()

            footerActions
        }
        .padding(22)
        .frame(width: 500)
        .background(.regularMaterial)
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.15))
                    .frame(width: 46, height: 46)
                Image(systemName: headerSymbol)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(headerColor)
                    .symbolRenderingMode(.hierarchical)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(headerTitle)
                    .font(.headline)
                Text("当前版本：v\(updater.currentVersion)\(latestVersionSuffix)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("关闭")
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch updater.state {
        case .idle, .checking:
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                Text("正在检查 GitHub Releases 最新版本…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

        case .upToDate(let current, let checkedAt):
            VStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(.green)
                    .symbolRenderingMode(.hierarchical)
                Text("当前已是最新版本 (v\(current))")
                    .font(.title3.weight(.semibold))
                Text("上次检查时间：\(formatDate(checkedAt))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

        case .updateAvailable(let release):
            releaseDetailsView(release)

        case .downloading(let release, let progress, let received, let total):
            VStack(alignment: .leading, spacing: 12) {
                Text("正在下载 MacPaper v\(release.version.description)…")
                    .font(.callout.weight(.semibold))

                ProgressView(value: max(0, min(1, progress)))
                    .controlSize(.regular)

                HStack {
                    Text("\(Int(round(progress * 100)))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    let receivedStr = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
                    if total > 0 {
                        let totalStr = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                        Text("\(receivedStr) / \(totalStr)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(receivedStr)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                securityBadge
            }

        case .verifying(let release):
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("正在校验 SHA-256、签名并解压 v\(release.version.description)…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                securityBadge
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

        case .readyToInstall(let release, _):
            VStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.green)
                    .symbolRenderingMode(.hierarchical)
                Text("v\(release.version.description) 已准备就绪")
                    .font(.title3.weight(.semibold))
                Text("点击「安装并重启 MacPaper」，应用将自动完成原子替换、清除隔离属性并重新启动，无需手动执行 xattr 命令。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                securityBadge
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

        case .installing(let release):
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("正在安装 v\(release.version.description) 并重启 MacPaper…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

        case .error(let message):
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("更新失败")
                            .font(.callout.weight(.semibold))
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.22), lineWidth: 1)
                        .allowsHitTesting(false)
                )

                Text("你也可以点击下方按钮重试检查，或直接前往 GitHub Releases 页面手动下载。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func releaseDetailsView(_ release: GitHubReleaseInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(release.name.isEmpty ? "MacPaper v\(release.version.description)" : release.name)
                    .font(.callout.weight(.semibold))
                Spacer()
                if let published = release.publishedAt {
                    Text(formatDate(published))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                Text(release.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "此版本未附带更新日志。"
                    : release.body)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
            }
            .frame(maxHeight: 160)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .clipped()

            securityBadge

            if !updater.canSelfReplaceCurrentBundle {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                    Text("当前运行目录不支持原地替换（例如位于只读磁盘或非 .app 包）。请前往 GitHub Releases 手动下载更新。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var securityBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.shield.fill")
                .foregroundStyle(.green)
                .font(.caption)
            Text("应用内更新将校验 SHA-256 与代码签名，并自动移除 quarantine 隔离属性，无需手动执行 xattr -cr。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var footerActions: some View {
        HStack(spacing: 10) {
            if let release = updater.latestRelease {
                Button("前往 GitHub Releases") {
                    NSWorkspace.shared.open(release.htmlURL)
                }
                .buttonStyle(.link)
                .font(.caption)
            } else if let fallbackURL = URL(string: "https://github.com/\(updater.repository)/releases") {
                Button("前往 GitHub Releases") {
                    NSWorkspace.shared.open(fallbackURL)
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            Spacer()

            switch updater.state {
            case .downloading:
                Button("取消下载") {
                    updater.cancelDownload()
                }
                .keyboardShortcut(.cancelAction)

            case .verifying, .installing:
                Button("关闭", action: onClose)
                    .disabled(true)

            case .updateAvailable(let release):
                Button("稍后提醒", action: onClose)
                    .keyboardShortcut(.cancelAction)

                if updater.canSelfReplaceCurrentBundle, release.zipAsset != nil {
                    Button("立即下载并更新") {
                        Task { @MainActor in
                            await updater.downloadAndPrepareUpdate(release)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("前往下载页") {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }

            case .readyToInstall:
                Button("稍后重启", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("安装并重启 MacPaper") {
                    updater.installPreparedUpdateAndRelaunch()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

            case .error:
                Button("关闭", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("重试检查") {
                    Task { @MainActor in
                        await updater.checkForUpdates(userInitiated: true)
                    }
                }
                .buttonStyle(.borderedProminent)

            case .idle, .checking, .upToDate:
                Button("重新检查") {
                    Task { @MainActor in
                        await updater.checkForUpdates(userInitiated: true)
                    }
                }
                Button("关闭", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var headerTitle: String {
        switch updater.state {
        case .updateAvailable(let r): return "发现新版本 v\(r.version.description)"
        case .downloading(let r, _, _, _): return "正在下载 v\(r.version.description)"
        case .verifying(let r): return "正在校验 v\(r.version.description)"
        case .readyToInstall(let r, _): return "准备安装 v\(r.version.description)"
        case .installing(let r): return "正在安装 v\(r.version.description)"
        case .upToDate: return "软件更新"
        case .error: return "检查更新遇到问题"
        case .idle, .checking: return "正在检查更新"
        }
    }

    private var headerSymbol: String {
        switch updater.state {
        case .updateAvailable, .readyToInstall: return "arrow.down.app.fill"
        case .upToDate: return "checkmark.seal.fill"
        case .error: return "exclamationmark.triangle.fill"
        default: return "arrow.triangle.2.circlepath"
        }
    }

    private var headerColor: Color {
        switch updater.state {
        case .upToDate, .readyToInstall: return .green
        case .error: return .red
        default: return .accentColor
        }
    }

    private var latestVersionSuffix: String {
        if let latest = updater.latestRelease, updater.hasAvailableUpdate {
            return "  →  最新：v\(latest.version.description)"
        }
        return ""
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
