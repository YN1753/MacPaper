# MacPaper

> 受 MirageWallpaper 启发，专为 **Apple Silicon (M 系列) + macOS 14+** 从零打造的原生动态壁纸引擎。**零 .NET、零 DepotDownloader CLI、零第三方 Swift 包、零 Xcode 依赖**，仅使用 Swift CommandLineTools 即可编译、测试与打包。
>
> GitHub 仓库：[https://github.com/YN1753/MacPage](https://github.com/YN1753/MacPage)

## 一键安装（免 Gatekeeper 隔离提示）

```bash
curl -fsSL https://raw.githubusercontent.com/YN1753/MacPage/main/scripts/install.sh | bash
```

安装脚本会自动：
1. 从 GitHub Releases 获取最新 `arm64.zip` 与 `.sha256`
2. 校验 SHA-256 哈希与 `codesign --verify --deep --strict` 签名完整性
3. 解压并原子安装至 `/Applications/MacPaper.app`
4. 自动清除 `com.apple.quarantine` 隔离属性并启动应用（首次安装也无需手动执行 `xattr -cr`）

## 应用内自动更新（GitHub Releases）

MacPaper 内置纯 Swift 的 `AppUpdater`（无需 Sparkle 或第三方依赖）：
- 启动后自动静默检查 `YN1753/MacPage` 最新 GitHub Release（每 6 小时最多检查一次，也可在「设置 → 通用与更新」中关闭自动检查）。
- 提供多处醒目的更新入口：**主界面顶部工具栏按钮**、**侧边栏底部版本 / 更新按钮**、**菜单栏弹出面板**以及**设置面板**；`v1.0.1` 及后续版本均通过 GitHub Releases 工作流自动构建发布。
- 发现新版本后，应用内下载 `arm64.zip`，使用 `CryptoKit.SHA256` 校验 `digest` 或伴随 `.sha256` 文件，解压并验证 `CFBundleIdentifier` 与 `codesign --verify --deep --strict`。
- 在替换当前 `.app` 前自动清除 `com.apple.quarantine` 扩展属性并通过独立替换脚本原子切换（失败自动回滚）后自动重启，因此通过应用内更新升级**无需手动执行 `xattr -cr`**。

> **关于公证（Notarization）与未来规划**：当前 Release 默认采用 ad-hoc 签名以支持零成本开源分发；后续如配置 Apple Developer ID 证书与公证（`SIGN_IDENTITY` + `notarytool`），`scripts/bundle_app.sh` 已预留 `--options runtime` 签名支持，也可按需无缝迁移至 Sparkle 签名更新通道。

## 核心特性

### 原生 Steam 登录与创意工坊下载（`MacPaperSteam`）
无需在 Mac 上预装 Windows 版 Wallpaper Engine，MacPaper **不内置、不共享、不分发**任何 Steam Web API Key：
- **纯 Swift Steam CM 登录**：基于 `URLSessionWebSocketTask` 直连 Valve WebSocket CM（自动遵循系统代理），支持 **扫码登录**（原生 `CIFilter.qrCodeGenerator()`）与 **账号密码 + Steam Guard（邮箱验证码 / 2FA TOTP / 手机确认）**，使用 `Security.framework` 完成 RSA PKCS#1 v1.5 加密，会话凭据通过本机 AES-256-GCM 加密文件保存（零钥匙串弹窗）。
- **订阅与收藏自动同步**：登录后直接通过 Steam Protobuf RPC 同步你账号下 Wallpaper Engine（AppID `431960`）的创意工坊订阅与收藏列表，也支持按 ID 或创意工坊链接查询下载。
- **原生 Steam CDN 多分块并发下载器**：支持最多 3 个壁纸并发 × 8 路分块工作线程、CDN 节点故障转移、**PKZIP Deflate（`zlib`）/ VZip LZMA1（`liblzma`）/ VZstd（`libzstd`）** 解压、AES-256 文件名解密、Adler-32 分块校验与断点续传，以及旧版 `file_url` 直链回退。
- **开箱即用本地落盘**：所有下载内容原子写入并落盘至 `~/Library/Application Support/MacPaper/Workshop/431960/<workshopID>/`，完成后自动入库并交由 Apple Silicon 原生引擎渲染。
- **辅助本地导入**：仍保留外部/Windows/NAS 目录添加、视频/壁纸目录拖放导入以及内置三类原生示例壁纸生成（用于自检与快速体验）。

### Apple Silicon 原生渲染架构
- **Metal 3 场景引擎（`MacPaperSceneEngine`）**
  - 内置 MSL 3.0 着色器源码，运行时通过 `MTLDevice.makeLibrary(source:options:)` 动态编译，无需安装完整 Xcode 或 `xcrun metal`。
  - 充分利用 Apple Silicon **统一内存（Unified Memory）** 与 `storageModeShared` 缓冲，结合三缓冲 Uniforms 与零每帧堆分配粒子池，降低 CPU/GPU 开销。
  - 原生支持硬件 **BC1 / BC2 / BC3（DXT1 / DXT3 / DXT5）** 纹理压缩格式上传（运行时检测 `device.supportsBCTextureCompression`），内置纯 Swift 边界安全 **LZ4 块解压器**、`PKGV0001–PKGV0023+` 资源包解析器与 `TEXV0001–TEXV0005` / `TEXB0001–TEXB0004` / `TEXS0001–TEXS0003` 纹理与图集解析器。
  - 支持 `scene.json` 模型、材质、粒子、音轨、文本层（CoreText，含 SceneScript 实时时钟）、相机视差、鼠标交互、属性绑定及多种图层特效（`scroll` / `shake` / `waterwaves` / `pulse` / `tint` / `foliage` / `godrays` / `spin` / `twirl` 等）。
- **AVFoundation 硬件解码视频引擎（`VideoWallpaperRenderer`）**
  - 基于 `AVQueuePlayer` + `AVPlayerLooper` + `AVPlayerLayer` 硬件解码无缝循环播放 `.mp4` / `.mov` / `.m4v` 等视频（`.webm` 自动回退至轻量 `WKWebView` 播放器）。
  - 支持填充模式（Fill / Fit / Stretch / Center）、倍速、音量与静音控制；仅在亮度、对比度、饱和度偏离默认值（0 / 1 / 1）时启用 CoreImage `CIColorControls` 滤镜。
- **WKWebView 沙盒网页引擎（`WebWallpaperRenderer`）**
  - 通过自定义 `WKURLSchemeHandler` 注册 `macpaper://` 协议加载本地网页壁纸，严格校验路径并防御路径穿越，安全处理请求取消生命周期。
  - 注入 `window.wallpaperPropertyListener`、`window.wallpaperRegisterAudioListener` 等 Wallpaper Engine 兼容接口，并支持节流鼠标事件转发与 `requestAnimationFrame`/CSS 动画暂停控制。
  - 首次运行未受信任的 Web 壁纸前弹出安全确认提示。

### 智能性能调度器与 macOS HIG 体验
- **智能调度（`PerformanceGovernor`）**
  - 严格按优先级评估系统与屏幕状态：`屏幕休眠 > 全屏应用 > 最大化窗口覆盖 > 自身窗口可见（可选） > 低电量模式 > 电池供电 > 其他应用播放音频`。
  - 对每个显示器独立输出状态（`Active` / `Muted` / `Eco 降帧` / `Paused`），全屏或休眠时直接停止渲染提交；所有性能与智能暂停规则均集中配置于「性能监控」页面。
- **原生桌面与界面体验**
  - 桌面壁纸窗口置于 `CGWindowLevelForKey(.desktopIconWindow) - 1`（严格位于系统壁纸/WindowManager 之上、Finder 桌面图标之下），支持多显示器独立绑定、热插拔适配与平滑淡入淡出切换。
  - 遵循 macOS HIG 的三栏 `NavigationSplitView` 主界面，提供壁纸库筛选/搜索（`⌘F`）、拖放导入（`⌘I`）、刷新（`⌘⇧R`）、暂停/恢复（`⇧Space`）、检查器动态属性编辑、播放列表轮播（定时 / 唤醒 / 视频结束触发）、实时遥测与性能规则面板、精简双标签设置（`通用与更新`、`Steam 与存储`）以及常驻菜单栏控制（`MenuBarExtra`）。
  - 支持开机自启（`SMAppService.mainApp`）与可选桌面静态缩略图同步。

## 目录结构

```text
.
├── Package.swift
├── VERSION                      # 应用语义化版本号（bundle_app.sh 与 CI Release 读取）
├── .github/workflows/
│   └── release.yml              # 推送 v* 标签自动测试、打包 arm64.zip/.sha256 并发布 Release
├── Sources/
│   ├── MacPaperCore/            # 模型、project.json/本地加密存储、库管理、性能调度、遥测与 AppUpdater
│   ├── MacPaperSteam/           # 纯 Swift Protobuf、Steam CM WebSocket、加密/解压、创意工坊与 CDN 下载器
│   ├── MacPaperSceneEngine/     # LZ4、PKG、TEX、SceneDocument 与 Metal 3 渲染引擎
│   ├── MacPaperRenderers/       # 桌面窗口、Video/Web/Scene 渲染器与多屏协调器
│   └── MacPaperApp/             # SwiftUI 原生界面、Menu Bar、设置与 --self-check 入口
├── Tests/
│   └── MacPaperTests/           # 解析器、性能调度、PKG/TEX、Steam 协议/加密、Metal 离屏渲染与回归测试
└── scripts/
    ├── generate_icon.swift      # CoreGraphics 生成 macOS Squircle 风格 AppIcon.icns
    ├── bundle_app.sh            # 编译 release arm64、内嵌 libzstd、写入版本、签名并支持 --zip
    └── install.sh               # GitHub Releases 一键下载校验安装脚本（免隔离提示）
```

## 构建、测试与打包

### 环境要求
- Apple Silicon Mac（`arm64`）
- macOS 14.0+
- Swift CommandLineTools（无需安装完整 Xcode、.NET 或 DepotDownloader CLI）

### 运行单元测试

```bash
swift test
```

### 打包 `dist/MacPaper.app`（及发布压缩包）

```bash
# 仅构建并打包本地 .app
./scripts/bundle_app.sh

# 同时生成 GitHub Release 所需的 arm64.zip 与 .sha256
./scripts/bundle_app.sh --zip

# 可选环境变量：覆盖版本号、构建号或 Developer ID 签名身份（自动附加 --options runtime）
APP_VERSION=1.1.0 SIGN_IDENTITY="Developer ID Application: ..." ./scripts/bundle_app.sh --zip
```

该脚本会依次执行：
1. `swift build -c release --arch arm64`
2. 创建 `dist/MacPaper.app/Contents/{MacOS,Frameworks,Resources}` 并复制可执行文件
3. 自动查找 `/opt/homebrew/lib/libzstd.1.dylib`（或 `/usr/local/lib/libzstd.1.dylib`），解引用复制至 `Contents/Frameworks/libzstd.1.dylib` 并签名，使 Steam CDN `VSZa` 解压开箱即用
4. 读取 `VERSION` / `git rev-list --count HEAD` 写入动态 `Contents/Info.plist`（最低系统版本 `14.0`）
5. 运行 `scripts/generate_icon.swift` 生成多尺寸 `AppIcon.icns`
6. 执行 `codesign --force --deep --sign "${SIGN_IDENTITY:--}" dist/MacPaper.app` 完成签名（指定非 `-` 证书时自动启用 `--options runtime`）
7. 传入 `--zip` 时，使用 `ditto` 生成 `dist/MacPaper-<version>-arm64.zip` 与 `dist/MacPaper-<version>-arm64.zip.sha256`

### 验证签名、架构与自检

```bash
# 验证应用签名完整性
codesign --verify --deep --strict dist/MacPaper.app

# 确认产物为原生 arm64 架构
file dist/MacPaper.app/Contents/MacOS/MacPaperApp

# 运行无 GUI 启动自检（验证 Metal 设备、着色器运行时编译、解压/加密与临时样本生成）
dist/MacPaper.app/Contents/MacOS/MacPaperApp --self-check

# 可选：验证 Steam CM WebSocket 实时握手与二维码生成
dist/MacPaper.app/Contents/MacOS/MacPaperApp --live-steam-test
```
