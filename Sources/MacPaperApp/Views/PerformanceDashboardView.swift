import MacPaperCore
import MacPaperRenderers
import SwiftUI

struct PerformanceDashboardView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var libraryStore: WallpaperLibraryStore
    @ObservedObject var coordinator: DesktopWallpaperCoordinator
    @ObservedObject var governor: PerformanceGovernor
    @ObservedObject var telemetryModel: TelemetryViewModel

    var body: some View {
        let snap = telemetryModel.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                telemetryCards(snap: snap)

                GroupBox("显示器会话与性能调度状态") {
                    VStack(alignment: .leading, spacing: 10) {
                        if viewModel.connectedDisplays.isEmpty {
                            Text("未检测到显示器。")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(viewModel.connectedDisplays) { display in
                                displaySessionRow(for: display)
                                if display.id != viewModel.connectedDisplays.last?.id {
                                    Divider()
                                }
                            }
                        }
                    }
                    .padding(10)
                }

                GroupBox("帧率与智能暂停规则") {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                        GridRow {
                            Text("全局目标 FPS")
                                .foregroundStyle(.secondary)
                            Picker("目标 FPS", selection: settingsBinding(\.targetFPS)) {
                                ForEach(PerformanceSettings.availableFPSOptions, id: \.self) { fps in
                                    Text("\(fps) FPS").tag(fps)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        GridRow {
                            Text("节能降频 FPS")
                                .foregroundStyle(.secondary)
                            Picker("降频 FPS", selection: settingsBinding(\.throttleFPS)) {
                                Text("10 FPS").tag(10)
                                Text("15 FPS").tag(15)
                                Text("24 FPS").tag(24)
                                Text("30 FPS").tag(30)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        ruleRow("全屏应用", keyPath: \.onFullscreenApp)
                        ruleRow("最大化窗口", keyPath: \.onMaximizedWindow)
                        ruleRow("其他应用播放音频", keyPath: \.onOtherAppAudio)
                        ruleRow("使用电池供电", keyPath: \.onBatteryPower)
                        ruleRow("macOS 低电量模式", keyPath: \.onLowPowerMode)
                        ruleRow("屏幕休眠", keyPath: \.onScreenSleep)

                        GridRow {
                            Text("打开主窗口时暂停")
                                .foregroundStyle(.secondary)
                            Toggle("打开 MacPaper 主窗口时暂停桌面渲染", isOn: settingsBinding(\.pauseWhileWindowVisible))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                    }
                    .padding(10)
                }

                GroupBox("系统状态信号") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], alignment: .leading, spacing: 10) {
                        statusChip(
                            label: governor.isOnBattery ? "电池供电" : "交流电源",
                            symbol: governor.isOnBattery ? "battery.75percent" : "bolt.fill",
                            tint: governor.isOnBattery ? .orange : .green
                        )
                        statusChip(
                            label: governor.isLowPowerMode ? "低电量已开启" : "正常电源模式",
                            symbol: "leaf.fill",
                            tint: governor.isLowPowerMode ? .orange : .secondary
                        )
                        statusChip(
                            label: governor.isOtherAudioActive ? "其他音频播放中" : "音频空闲",
                            symbol: "waveform",
                            tint: governor.isOtherAudioActive ? .blue : .secondary
                        )
                        statusChip(
                            label: governor.isScreenSleeping ? "屏幕休眠中" : "屏幕唤醒",
                            symbol: governor.isScreenSleeping ? "moon.zzz.fill" : "sun.max.fill",
                            tint: governor.isScreenSleeping ? .purple : .green
                        )
                    }
                    .padding(10)
                }
            }
            .padding(24)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
    }

    private func telemetryCards(snap: TelemetrySnapshot) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 14)], spacing: 14) {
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
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .symbolRenderingMode(.hierarchical)
            }
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func displaySessionRow(for display: ConnectedDisplay) -> some View {
        let session = coordinator.sessions[display.id]
        let govState = governor.perDisplayStates[display.id] ?? .active(fps: libraryStore.performanceSettings.targetFPS)
        let fps = coordinator.displayFPS[display.screenID] ?? 0

        return HStack(spacing: 12) {
            Image(systemName: "display")
                .font(.title3)
                .foregroundStyle(session == nil ? Color.secondary : Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(display.displayLabel)
                        .font(.callout.weight(.semibold))
                }
                if let session {
                    Text("\(session.wallpaper.title) · \(session.wallpaper.type.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("未分配动态壁纸")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            if session != nil {
                Text(String(format: "%.0f FPS", fps))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }

            governorBadge(for: session?.isManuallyPaused == true ? .paused(reason: "手动暂停") : govState)
        }
        .padding(.vertical, 4)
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

    private func ruleRow(_ label: String, keyPath: WritableKeyPath<PerformanceSettings, PowerAction>) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
            Picker(label, selection: settingsBinding(keyPath)) {
                ForEach(PowerAction.allCases) { action in
                    Text(localizedPowerAction(action)).tag(action)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 220)
        }
    }

    private func localizedPowerAction(_ action: PowerAction) -> String {
        switch action {
        case .continuePlaying: return "继续播放"
        case .mute: return "静音"
        case .throttle: return "降频节能"
        case .pause: return "暂停"
        }
    }

    private func statusChip(label: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            Text(label)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12), in: Capsule())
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
