import MacPaperCore
import SwiftUI

struct WebTrustSheet: View {
    let item: WallpaperItem
    let onTrustAndApply: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.orange.opacity(0.16))
                        .frame(width: 48, height: 48)
                    Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.orange)
                        .symbolRenderingMode(.hierarchical)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("确定运行交互式 Web 壁纸？")
                        .font(.headline)
                    Text(item.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Text("此壁纸会在沙盒化的 WebKit 容器中运行 HTML、CSS 和 JavaScript。MacPaper 已通过自定义 `macpaper://` 协议将文件访问限制在该壁纸目录内，请仅信任来源可靠的 Web 壁纸。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(item.directoryURL.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                } icon: {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                }

                Label {
                    Text("来源：\(item.source.displayName)\(item.workshopID.map { " · 创意工坊 ID \($0)" } ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: item.source.sfSymbol)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                    .allowsHitTesting(false)
            )

            HStack(spacing: 10) {
                Text("你可以随时在「设置 → 通用」中撤销已信任的 Web 壁纸。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                Spacer()

                Button("取消", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Button("信任并应用", action: onTrustAndApply)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 480)
        .background(.regularMaterial)
    }
}
