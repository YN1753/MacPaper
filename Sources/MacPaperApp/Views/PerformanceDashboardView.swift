import MacPaperCore
import MacPaperRenderers
import SwiftUI

struct PerformanceDashboardView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var libraryStore: WallpaperLibraryStore
    @ObservedObject var coordinator: DesktopWallpaperCoordinator
    @ObservedObject var governor: PerformanceGovernor
    @ObservedObject var telemetryModel: TelemetryViewModel

    private let targetFPSOptions: [ThemedDropdownOption<Int>] = PerformanceSettings.availableFPSOptions.map {
        ThemedDropdownOption(value: $0, title: "\($0)")
    }

    private let throttleFPSOptions: [ThemedDropdownOption<Int>] = [10, 15, 24, 30].map {
        ThemedDropdownOption(value: $0, title: "\($0)")
    }

    private let powerActionOptions: [ThemedDropdownOption<PowerAction>] = [
        ThemedDropdownOption(value: .continuePlaying, title: "继续播放", symbol: "play.circle", tint: .green),
        ThemedDropdownOption(value: .mute, title: "静音", symbol: "speaker.slash", tint: .blue),
        ThemedDropdownOption(value: .throttle, title: "降频节能", symbol: "tortoise", tint: .orange),
        ThemedDropdownOption(value: .pause, title: "暂停", symbol: "pause.circle", tint: .secondary)
    ]

    var body: some View {
        let snap = telemetryModel.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                telemetryCards(snap: snap)
                systemSignalStrip

                AppSectionCard(
                    title: "显示器会话与性能调度",
                    subtitle: "每个显示器的实时帧率与自动节能状态",
                    icon: "display.2",
                    tint: .blue
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        if viewModel.connectedDisplays.isEmpty {
                            Text("未检测到显示器。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(viewModel.connectedDisplays.enumerated()), id: \.element.id) { idx, display in
                                displaySessionRow(for: display)
                                if idx < viewModel.connectedDisplays.count - 1 {
                                    Divider().opacity(0.6)
                                }
                            }
                        }
                    }
                }

                AppSectionCard(
                    title: "帧率与智能暂停规则",
                    subtitle: "针对 Apple Silicon 统一内存与续航优化的渲染策略",
                    icon: "slider.horizontal.3",
                    tint: .purple
                ) {
                    VStack(alignment: .leading, spacing: 16) {
                        // 2-column side-by-side FPS row
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14)], spacing: 12) {
                            fpsCard(
                                title: "全局目标 FPS",
                                subtitle: "正常状态下的渲染帧率上限",
                                selection: settingsBinding(\.targetFPS),
                                options: targetFPSOptions
                            )
                            fpsCard(
                                title: "节能降频 FPS",
                                subtitle: "触发降频规则时的目标帧率",
                                selection: settingsBinding(\.throttleFPS),
                                options: throttleFPSOptions
                            )
                        }

                        // 2-column responsive smart pause rules grid
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 12)], spacing: 10) {
                            ruleCard(
                                icon: "arrow.up.left.and.arrow.down.right",
                                tint: .indigo,
                                title: "全屏应用",
                                subtitle: "游戏或视频全屏独占时",
                                keyPath: \.onFullscreenApp
                            )
                            ruleCard(
                                icon: "macwindow.on.rectangle",
                                tint: .blue,
                                title: "最大化窗口",
                                subtitle: "桌面被大窗口遮挡时",
                                keyPath: \.onMaximizedWindow
                            )
                            ruleCard(
                                icon: "waveform",
                                tint: .teal,
                                title: "其他应用播放音频",
                                subtitle: "避免背景声音互相干扰",
                                keyPath: \.onOtherAppAudio
                            )
                            ruleCard(
                                icon: "battery.50percent",
                                tint: .orange,
                                title: "使用电池供电",
                                subtitle: "拔掉电源适配器后生效",
                                keyPath: \.onBatteryPower
                            )
                            ruleCard(
                                icon: "leaf.fill",
                                tint: .green,
                                title: "macOS 低电量模式",
                                subtitle: "系统启用节能时自动降载",
                                keyPath: \.onLowPowerMode
                            )
                            ruleCard(
                                icon: "moon.zzz.fill",
                                tint: .purple,
                                title: "屏幕休眠",
                                subtitle: "显示器熄屏或锁屏时",
                                keyPath: \.onScreenSleep
                            )
                        }

                        // Clean single-row toggle at bottom
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.12))
                                    .frame(width: 30, height: 30)
                                Image(systemName: "macwindow")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .symbolRenderingMode(.hierarchical)
                            }

                            VStack(alignment: .leading, spacing: 1) {
                                Text("打开主窗口时暂停桌面渲染")
                                    .font(.callout.weight(.medium))
                                Text("减少配置壁纸时的 GPU 与 CPU 开销，关闭或最小化窗口后自动恢复")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 10)

                            Toggle("", isOn: settingsBinding(\.pauseWhileWindowVisible))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(0.028))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.32), lineWidth: 1)
                                .allowsHitTesting(false)
                        )
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
    }

    private func telemetryCards(snap: TelemetrySnapshot) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14)], spacing: 14) {
            metricCard(
                title: "Apple Silicon",
                value: snap.chipName,
                subtitle: String(format: "%.0f GB 统一内存 · %d 核", snap.physicalMemoryGB, snap.coreCount),
                symbol: "cpu",
                tint: .purple
            )
            metricCard(
                title: "CPU 占用（整机）",
                value: String(format: "%.1f%%", snap.processCPUUsagePercent),
                subtitle: String(format: "单核基准 %.1f%%", snap.singleCoreCPUPercent),
                symbol: "waveform.path.ecg",
                tint: .blue
            )
            metricCard(
                title: "内存占用",
                value: String(format: "%.0f MB", snap.processMemoryMB),
                subtitle: "物理内存足迹 (phys_footprint)",
                symbol: "memorychip",
                tint: .teal
            )
            metricCard(
                title: "平均帧率",
                value: coordinator.sessions.isEmpty
                    ? "空闲"
                    : "\(Int(round(snap.averageFPS))) FPS",
                subtitle: "\(coordinator.sessions.count) 个活动显示器",
                symbol: "speedometer",
                tint: .green
            )
        }
    }

    private func metricCard(title: String, value: String, subtitle: String, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(0.14))
                        .frame(width: 28, height: 28)
                    Image(systemName: symbol)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(tint)
                        .symbolRenderingMode(.hierarchical)
                }
            }
            Text(value)
                .font(.title2.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: Color.black.opacity(0.035), radius: 6, y: 2)
    }

    private var systemSignalStrip: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], spacing: 10) {
            signalPill(
                title: "电源",
                value: governor.isOnBattery ? "电池供电" : "交流电源",
                symbol: governor.isOnBattery ? "battery.75percent" : "bolt.fill",
                tint: governor.isOnBattery ? .orange : .green
            )
            signalPill(
                title: "低电量模式",
                value: governor.isLowPowerMode ? "已开启" : "正常",
                symbol: "leaf.fill",
                tint: governor.isLowPowerMode ? .orange : .secondary
            )
            signalPill(
                title: "音频状态",
                value: governor.isOtherAudioActive ? "其他音频播放中" : "空闲",
                symbol: "waveform",
                tint: governor.isOtherAudioActive ? .blue : .secondary
            )
            signalPill(
                title: "屏幕状态",
                value: governor.isScreenSleeping ? "休眠中" : "唤醒",
                symbol: governor.isScreenSleeping ? "moon.zzz.fill" : "sun.max.fill",
                tint: governor.isScreenSleeping ? .purple : .green
            )
        }
    }

    private func signalPill(title: String, value: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .symbolRenderingMode(.hierarchical)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func fpsCard(
        title: String,
        subtitle: String,
        selection: Binding<Int>,
        options: [ThemedDropdownOption<Int>]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout.weight(.medium))
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(selection.wrappedValue) FPS")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
            }
            ThemedSegmentedControl(selection: selection, options: options)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.028))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.32), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func ruleCard(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        keyPath: WritableKeyPath<PerformanceSettings, PowerAction>
    ) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.12))
                    .frame(width: 30, height: 30)
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .symbolRenderingMode(.hierarchical)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            ThemedDropdown(
                selection: settingsBinding(keyPath),
                options: powerActionOptions,
                popoverMinWidth: 150,
                compact: true
            )
            .frame(width: 126)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.028))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.32), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func displaySessionRow(for display: ConnectedDisplay) -> some View {
        let session = coordinator.sessions[display.id]
        let govState = governor.perDisplayStates[display.id] ?? .active(fps: libraryStore.performanceSettings.targetFPS)
        let fps = coordinator.displayFPS[display.screenID] ?? 0

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((session == nil ? Color.secondary : Color.accentColor).opacity(0.12))
                    .frame(width: 34, height: 34)
                Image(systemName: "display")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(session == nil ? Color.secondary : Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(display.displayLabel)
                    .font(.callout.weight(.semibold))
                if let session {
                    Text("\(session.wallpaper.title) · \(session.wallpaper.type.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("未分配动态壁纸")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            if let session {
                Text(String(format: "%.0f FPS", fps))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)

                Button {
                    coordinator.setDisplayPaused(!session.isManuallyPaused, for: display.id)
                } label: {
                    Image(systemName: session.isManuallyPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help(session.isManuallyPaused ? "恢复此显示器" : "暂停此显示器")
            }

            governorBadge(for: session?.isManuallyPaused == true ? .paused(reason: "手动暂停") : govState)
        }
        .padding(.vertical, 2)
    }

    private func governorBadge(for state: GovernorState) -> some View {
        let color: Color
        switch state {
        case .active: color = .green
        case .muted: color = .blue
        case .throttled: color = .orange
        case .paused: color = .secondary
        }
        return Text(state.badgeText)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private func settingsBinding<Value>(_ keyPath: WritableKeyPath<PerformanceSettings, Value>) -> Binding<Value> {
        Binding(
            get: { libraryStore.performanceSettings[keyPath: keyPath] },
            set: { newValue in
                libraryStore.updatePerformanceSettings { settings in
                    settings[keyPath: keyPath] = newValue
                }
            }
        )
    }
}
