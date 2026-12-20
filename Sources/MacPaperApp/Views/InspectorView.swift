import AppKit
import MacPaperCore
import MacPaperRenderers
import SwiftUI

struct InspectorView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var libraryStore: WallpaperLibraryStore
    @ObservedObject var coordinator: DesktopWallpaperCoordinator

    var body: some View {
        Group {
            if let item = viewModel.selectedWallpaper {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerSection(for: item)
                        Divider()
                        displayControlsSection(for: item)
                        Divider()
                        playbackSection(for: item)
                        Divider()
                        colorAdjustmentSection(for: item)

                        if !item.properties.isEmpty {
                            Divider()
                            userPropertiesSection(for: item)
                        }

                        if !item.tags.isEmpty || !item.descriptionText.isEmpty || item.workshopID != nil {
                            Divider()
                            metadataSection(for: item)
                        }
                    }
                    .padding(14)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("未选择壁纸")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("点击任意壁纸卡片以调节显示器分配、播放参数与自定义属性")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(.ultraThinMaterial)
    }

    private func headerSection(for item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            AsyncThumbnailImage(url: item.previewURL, fallbackType: item.type, maxPixelSize: 512)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
                        .allowsHitTesting(false)
                )

            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.headline)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(item.type.displayName)
                        Text("·")
                        Text(item.source.displayName)
                        if item.fileSizeBytes > 0 {
                            Text("·")
                            Text(item.formattedFileSize)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    viewModel.toggleFavorite(item)
                } label: {
                    Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(item.isFavorite ? .pink : .secondary)
                }
                .buttonStyle(.borderless)
                .help(item.isFavorite ? "取消收藏" : "添加到收藏")
            }
        }
    }

    private func displayControlsSection(for item: WallpaperItem) -> some View {
        let targetID = viewModel.targetDisplayID()
        let activeSession = targetID.flatMap { coordinator.sessions[$0] }
        let isActiveOnTarget = activeSession?.wallpaper.id == item.id

        return VStack(alignment: .leading, spacing: 10) {
            Text("显示器")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if viewModel.connectedDisplays.count > 1 {
                Picker("目标显示器", selection: Binding(
                    get: { viewModel.targetDisplayID() ?? 0 },
                    set: { viewModel.selectedDisplayID = $0 }
                )) {
                    ForEach(viewModel.connectedDisplays) { display in
                        Text(display.displayLabel)
                            .tag(display.id)
                    }
                }
                .labelsHidden()
            } else if let primary = viewModel.connectedDisplays.first {
                HStack {
                    Image(systemName: "display")
                        .foregroundStyle(.secondary)
                    Text(primary.name)
                        .font(.callout)
                    Spacer()
                    Text(primary.resolutionText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    viewModel.applyWallpaper(item)
                } label: {
                    Label(isActiveOnTarget ? "重新应用" : "应用到桌面", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                if viewModel.connectedDisplays.count > 1 {
                    Button {
                        viewModel.applyWallpaper(item, allDisplays: true)
                    } label: {
                        Text("全部")
                    }
                    .buttonStyle(.bordered)
                    .help("应用到全部已连接显示器")
                }
            }

            HStack(spacing: 8) {
                Button {
                    if let targetID, let session = coordinator.sessions[targetID], isActiveOnTarget {
                        coordinator.setDisplayPaused(!session.isManuallyPaused, for: targetID)
                    } else {
                        coordinator.toggleAllPaused()
                    }
                } label: {
                    let paused = (isActiveOnTarget ? activeSession?.isManuallyPaused : coordinator.isAllPaused) ?? false
                    Label(paused ? "恢复" : "暂停", systemImage: paused ? "play.circle" : "pause.circle")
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

                if isActiveOnTarget, let targetID {
                    Button {
                        viewModel.clearDisplay(targetID)
                    } label: {
                        Image(systemName: "stop.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("停止此显示器上的壁纸")
                }
            }
        }
    }

    private func playbackSection(for item: WallpaperItem) -> some View {
        let assignment = viewModel.currentAssignment(for: item)

        return VStack(alignment: .leading, spacing: 10) {
            Text("播放与填充")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Picker("填充模式", selection: Binding(
                get: { assignment.fillMode },
                set: { mode in
                    var updated = assignment
                    updated.fillMode = mode
                    viewModel.updateAssignment(updated)
                }
            )) {
                ForEach(FillMode.allCases) { mode in
                    Text(localizedFillMode(mode)).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            sliderRow(
                label: "音量",
                valueText: "\(Int(round(assignment.volume * 100)))%",
                value: Binding(
                    get: { assignment.volume },
                    set: { val in
                        var updated = assignment
                        updated.volume = val
                        viewModel.updateAssignment(updated)
                    }
                ),
                range: 0...1
            )

            sliderRow(
                label: "速度",
                valueText: String(format: "%.2fx", assignment.playbackRate),
                value: Binding(
                    get: { assignment.playbackRate },
                    set: { val in
                        var updated = assignment
                        updated.playbackRate = val
                        viewModel.updateAssignment(updated)
                    }
                ),
                range: 0.25...2.5
            )

            HStack {
                Text("帧率上限")
                    .font(.callout)
                Spacer()
                Picker("帧率上限", selection: Binding(
                    get: { assignment.fpsLimit },
                    set: { fps in
                        var updated = assignment
                        updated.fpsLimit = fps
                        viewModel.updateAssignment(updated)
                    }
                )) {
                    ForEach(PerformanceSettings.availableFPSOptions, id: \.self) { fps in
                        Text("\(fps) FPS").tag(fps)
                    }
                }
                .labelsHidden()
                .frame(width: 104)
            }
        }
    }

    private func colorAdjustmentSection(for item: WallpaperItem) -> some View {
        let assignment = viewModel.currentAssignment(for: item)
        let isNeutral = abs(assignment.brightness) < 0.001
            && abs(assignment.contrast - 1.0) < 0.001
            && abs(assignment.saturation - 1.0) < 0.001

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("色彩调整")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !isNeutral {
                    Button("重置") {
                        var updated = assignment
                        updated.brightness = 0.0
                        updated.contrast = 1.0
                        updated.saturation = 1.0
                        viewModel.updateAssignment(updated)
                    }
                    .font(.caption)
                    .buttonStyle(.link)
                }
            }

            sliderRow(
                label: "亮度",
                valueText: String(format: "%+.2f", assignment.brightness),
                value: Binding(
                    get: { assignment.brightness },
                    set: { val in
                        var updated = assignment
                        updated.brightness = val
                        viewModel.updateAssignment(updated)
                    }
                ),
                range: -0.5...0.5
            )

            sliderRow(
                label: "对比度",
                valueText: String(format: "%.2f", assignment.contrast),
                value: Binding(
                    get: { assignment.contrast },
                    set: { val in
                        var updated = assignment
                        updated.contrast = val
                        viewModel.updateAssignment(updated)
                    }
                ),
                range: 0.5...1.8
            )

            sliderRow(
                label: "饱和度",
                valueText: String(format: "%.2f", assignment.saturation),
                value: Binding(
                    get: { assignment.saturation },
                    set: { val in
                        var updated = assignment
                        updated.saturation = val
                        viewModel.updateAssignment(updated)
                    }
                ),
                range: 0.0...2.0
            )
        }
    }

    private func userPropertiesSection(for item: WallpaperItem) -> some View {
        let assignment = viewModel.currentAssignment(for: item)
        let resolved = assignment.resolvedProperties(for: item)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("自定义属性")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重置") {
                    viewModel.resetProperties(for: item)
                }
                .font(.caption)
                .buttonStyle(.link)
            }

            ForEach(item.properties) { prop in
                propertyControl(
                    for: prop,
                    currentValue: resolved[prop.key] ?? prop.defaultValue,
                    item: item
                )
            }
        }
    }

    @ViewBuilder
    private func propertyControl(
        for def: WallpaperPropertyDefinition,
        currentValue: WallpaperPropertyValue,
        item: WallpaperItem
    ) -> some View {
        switch def.type {
        case .bool:
            Toggle(def.text, isOn: Binding(
                get: { currentValue.boolValue ?? false },
                set: { viewModel.updateProperty(key: def.key, value: .bool($0), for: item) }
            ))
            .font(.callout)

        case .slider:
            let minV = def.min ?? 0
            let maxV = max(def.max ?? 1, minV + 0.01)
            sliderRow(
                label: def.text,
                valueText: formatPropertyNumber(currentValue.numberValue ?? minV),
                value: Binding(
                    get: { min(max(currentValue.numberValue ?? minV, minV), maxV) },
                    set: { viewModel.updateProperty(key: def.key, value: .number($0), for: item) }
                ),
                range: minV...maxV
            )

        case .color:
            let tuple = currentValue.colorTuple ?? (1.0, 1.0, 1.0)
            HStack {
                Text(def.text)
                    .font(.callout)
                    .lineLimit(1)
                Spacer()
                ColorPicker(
                    def.text,
                    selection: Binding(
                        get: { Color(red: tuple.r, green: tuple.g, blue: tuple.b) },
                        set: { newColor in
                            if let rgb = extractRGB(from: newColor) {
                                viewModel.updateProperty(
                                    key: def.key,
                                    value: .color(r: rgb.r, g: rgb.g, b: rgb.b),
                                    for: item
                                )
                            }
                        }
                    ),
                    supportsOpacity: false
                )
                .labelsHidden()
            }

        case .combo:
            VStack(alignment: .leading, spacing: 4) {
                Text(def.text)
                    .font(.callout)
                Picker(def.text, selection: Binding(
                    get: { currentValue.stringValue },
                    set: { viewModel.updateProperty(key: def.key, value: .string($0), for: item) }
                )) {
                    ForEach(def.options) { opt in
                        Text(opt.label).tag(opt.value)
                    }
                }
                .labelsHidden()
            }

        case .text, .file, .scenetexture, .unknown:
            VStack(alignment: .leading, spacing: 4) {
                Text(def.text)
                    .font(.callout)
                TextField(def.text, text: Binding(
                    get: { currentValue.stringValue },
                    set: { viewModel.updateProperty(key: def.key, value: .string($0), for: item) }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func metadataSection(for item: WallpaperItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("详情")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if !item.descriptionText.isEmpty {
                Text(item.descriptionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !item.tags.isEmpty {
                Text(item.tags.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if let workshopID = item.workshopID {
                HStack {
                    Text("创意工坊 ID")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(workshopID)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }

                if viewModel.hasConfiguredSteamKey {
                    Button {
                        viewModel.fetchOptionalSteamMetadata(for: item)
                    } label: {
                        if viewModel.isFetchingSteamMetadata {
                            ProgressView()
                                .controlSize(.small)
                            Text("获取中…")
                        } else {
                            Label("刷新 Steam 元数据", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(viewModel.isFetchingSteamMetadata)
                }
            }

            Button {
                viewModel.revealInFinder(item)
            } label: {
                Label("在 Finder 中显示", systemImage: "folder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func localizedFillMode(_ mode: FillMode) -> String {
        switch mode {
        case .fill: return "填充"
        case .fit: return "适应"
        case .stretch: return "拉伸"
        case .center: return "居中"
        }
    }

    private func sliderRow(
        label: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                    .font(.callout)
                    .lineLimit(1)
                Spacer()
                Text(valueText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }

    private func formatPropertyNumber(_ value: Double) -> String {
        if abs(value - value.rounded()) < 0.001 {
            return String(Int(value.rounded()))
        }
        return String(format: "%.2f", value)
    }

    private func extractRGB(from color: Color) -> (r: Double, g: Double, b: Double)? {
        let nsColor = NSColor(color)
        guard let converted = nsColor.usingColorSpace(.sRGB) else { return nil }
        return (Double(converted.redComponent), Double(converted.greenComponent), Double(converted.blueComponent))
    }
}
