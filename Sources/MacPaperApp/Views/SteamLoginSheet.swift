import AppKit
import MacPaperSteam
import SwiftUI

private enum SteamLoginTab: String, CaseIterable, Identifiable {
    case qr = "扫码登录"
    case credentials = "账号密码登录"

    var id: String { rawValue }
}

private final class SteamLoginSheetState: ObservableObject {
    @Published var selectedTab: SteamLoginTab = .qr
    @Published var username: String = ""
    @Published var password: String = ""
    @Published var guardCode: String = ""
    var hasAutoStartedQR: Bool = false

    func clearSensitiveFields() {
        password = ""
        guardCode = ""
    }

    func shouldStartQR(for authState: SteamAuthState) -> Bool {
        switch authState {
        case .signedOut, .awaitingCredentials, .error:
            return true
        case .connecting, .awaitingQRScan, .awaitingGuardCode, .awaitingMobileConfirmation, .loggingIn, .loggedIn:
            return false
        }
    }
}

struct SteamLoginSheet: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var session: SteamSessionManager
    @StateObject private var uiState = SteamLoginSheetState()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 44, height: 44)
                    Image(systemName: "person.badge.key.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .symbolRenderingMode(.hierarchical)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("登录 Steam 账号")
                        .font(.headline)
                    Text("同步你自己的 Wallpaper Engine (431960) 创意工坊订阅与收藏")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    closeSheet()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }

            Picker("登录方式", selection: $uiState.selectedTab) {
                ForEach(SteamLoginTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: uiState.selectedTab) { _, newTab in
                if newTab == .qr && uiState.shouldStartQR(for: session.authState) {
                    uiState.clearSensitiveFields()
                    Task { @MainActor in
                        await session.startQRLogin()
                    }
                } else if newTab == .credentials {
                    session.cancelAuth()
                }
            }

            Group {
                switch uiState.selectedTab {
                case .qr:
                    qrLoginContent
                case .credentials:
                    credentialsLoginContent
                }
            }
            .frame(maxWidth: .infinity, minHeight: 268)

            if case .error(let message) = session.authState {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Divider()

            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                Text("直连官方 Steam 服务器，零共享/内置 API Key，会话保存于本机加密存储（零弹窗、AES-256-GCM）。仅面向已拥有 Wallpaper Engine 的账号。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("取消") {
                    closeSheet()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 470)
        .background(.regularMaterial)
        .onAppear {
            guard !uiState.hasAutoStartedQR else { return }
            uiState.hasAutoStartedQR = true
            if uiState.selectedTab == .qr && uiState.shouldStartQR(for: session.authState) {
                Task { @MainActor in
                    await session.startQRLogin()
                }
            }
        }
        .onDisappear {
            uiState.clearSensitiveFields()
        }
        .onChange(of: session.authState) { _, newState in
            if case .loggedIn = newState, viewModel.isShowingSteamLogin {
                uiState.clearSensitiveFields()
                viewModel.handleSteamLoginSucceeded()
            }
        }
    }

    private func closeSheet() {
        uiState.clearSensitiveFields()
        session.cancelAuth()
        viewModel.isShowingSteamLogin = false
    }

    @ViewBuilder
    private var qrLoginContent: some View {
        VStack(spacing: 14) {
            switch session.authState {
            case .connecting, .loggingIn:
                ProgressView()
                    .controlSize(.large)
                    .padding(.vertical, 40)
                Text(session.authState == .loggingIn ? "正在验证身份并登录 Steam…" : "正在连接官方 Steam 服务器…")
                    .font(.callout)
                    .foregroundStyle(.secondary)

            case .awaitingQRScan(_, let qrImage):
                if let qrImage {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 196, height: 196)
                        .padding(10)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                }
                VStack(spacing: 4) {
                    Text("使用 Steam 手机 App 扫码登录")
                        .font(.callout.weight(.semibold))
                    Text("打开 Steam 手机端 → 右下角菜单 → 扫描二维码")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button {
                    Task { @MainActor in
                        await session.startQRLogin()
                    }
                } label: {
                    Label("刷新二维码", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)

            default:
                Image(systemName: "qrcode")
                    .font(.system(size: 48))
                    .foregroundStyle(.tertiary)
                Button {
                    Task { @MainActor in
                        await session.startQRLogin()
                    }
                } label: {
                    Label("获取登录二维码", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var credentialsLoginContent: some View {
        switch session.authState {
        case .awaitingGuardCode(let type, let hint):
            VStack(spacing: 14) {
                Image(systemName: type == .totp ? "iphone.and.arrow.forward" : "envelope.badge")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.accentColor)
                    .symbolRenderingMode(.hierarchical)

                VStack(spacing: 4) {
                    Text(type == .totp ? "输入 Steam 令牌动态码" : "输入邮箱验证码")
                        .font(.headline)
                    Text(hint.isEmpty ? "请查收来自 Steam 的安全验证码并填写在下方。" : hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                TextField("5 位验证码", text: $uiState.guardCode)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3.monospaced())
                    .multilineTextAlignment(.center)
                    .frame(width: 210)

                HStack(spacing: 10) {
                    Button("返回") {
                        uiState.clearSensitiveFields()
                        session.cancelAuth()
                    }
                    .buttonStyle(.bordered)

                    Button("验证并登录") {
                        let code = uiState.guardCode.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !code.isEmpty else { return }
                        uiState.guardCode = ""
                        Task { @MainActor in
                            await session.submitGuardCode(code)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(uiState.guardCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .awaitingMobileConfirmation(let message):
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text("请在 Steam 手机 App 中确认登录")
                    .font(.headline)
                Text(message.isEmpty ? "打开 Steam 手机端并在通知中允许此次 macOS 登录请求。" : message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                Button("取消等待") {
                    uiState.clearSensitiveFields()
                    session.cancelAuth()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .connecting, .loggingIn:
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text(session.authState == .loggingIn ? "正在完成安全会话登录…" : "正在加密密码并连接 Steam…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        default:
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Steam 用户名")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("输入 Steam 账号名", text: $uiState.username)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("密码")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    SecureField("输入密码（通过 RSA PKCS#1 v1.5 加密传输）", text: $uiState.password)
                        .textFieldStyle(.roundedBorder)
                }

                Text("支持 Steam 邮箱验证码、手机令牌动态码以及手机 App 一键确认。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                Spacer()

                HStack {
                    Spacer()
                    Button("登录 Steam") {
                        let user = uiState.username.trimmingCharacters(in: .whitespacesAndNewlines)
                        let pass = uiState.password
                        guard !user.isEmpty, !pass.isEmpty else { return }
                        uiState.password = ""
                        Task { @MainActor in
                            await session.beginCredentialsLogin(accountName: user, password: pass)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(uiState.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || uiState.password.isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
