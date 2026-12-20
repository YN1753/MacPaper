import SwiftUI

struct ThemedDropdownOption<Value: Hashable>: Identifiable {
    let id: Value
    let value: Value
    let title: String
    let subtitle: String?
    let symbol: String?
    let tint: Color?

    init(
        value: Value,
        title: String,
        subtitle: String? = nil,
        symbol: String? = nil,
        tint: Color? = nil
    ) {
        self.id = value
        self.value = value
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.tint = tint
    }
}

private final class ThemedDropdownState: ObservableObject {
    @Published var isOpen: Bool = false
    @Published var isHoveringTrigger: Bool = false
    @Published var hoveredOptionIndex: Int?
}

struct ThemedDropdown<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [ThemedDropdownOption<Value>]
    var placeholder: String = "请选择"
    var popoverMinWidth: CGFloat = 176
    var fillWidth: Bool = true
    var compact: Bool = false
    var onChange: ((Value) -> Void)?

    @StateObject private var uiState = ThemedDropdownState()

    private var selectedOption: ThemedDropdownOption<Value>? {
        options.first(where: { $0.value == selection })
    }

    var body: some View {
        Button {
            uiState.isOpen.toggle()
        } label: {
            HStack(spacing: compact ? 6 : 8) {
                if let symbol = selectedOption?.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(selectedOption?.tint ?? (uiState.isOpen ? Color.accentColor : Color.secondary))
                        .frame(width: 14)
                }

                Text(selectedOption?.title ?? placeholder)
                    .font(compact ? .caption.weight(.medium) : .callout.weight(.medium))
                    .foregroundStyle(selectedOption == nil ? .secondary : .primary)
                    .lineLimit(1)

                if fillWidth {
                    Spacer(minLength: 4)
                } else {
                    Spacer(minLength: 6)
                }

                Image(systemName: "chevron.down")
                    .font(.system(size: compact ? 9.5 : 10, weight: .semibold))
                    .foregroundStyle(uiState.isOpen ? Color.accentColor : Color.secondary)
                    .rotationEffect(.degrees(uiState.isOpen ? 180 : 0))
                    .animation(.snappy(duration: 0.16), value: uiState.isOpen)
            }
            .padding(.horizontal, compact ? 9 : 10)
            .frame(minHeight: compact ? 26 : 30)
            .frame(maxWidth: fillWidth ? .infinity : nil, alignment: .leading)
            .background(triggerBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(triggerBorderColor, lineWidth: uiState.isOpen ? 1.25 : 1)
                    .allowsHitTesting(false)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            uiState.isHoveringTrigger = hovering
        }
        .popover(isPresented: $uiState.isOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(options.enumerated()), id: \.offset) { idx, option in
                    optionRow(option, index: idx)
                }
            }
            .padding(6)
            .frame(minWidth: max(popoverMinWidth, 160))
            .background(.regularMaterial)
        }
    }

    private var triggerBackground: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        uiState.isOpen
                            ? Color.accentColor.opacity(0.06)
                            : (uiState.isHoveringTrigger ? Color.primary.opacity(0.04) : Color.clear)
                    )
                    .allowsHitTesting(false)
            )
    }

    private var triggerBorderColor: Color {
        if uiState.isOpen {
            return Color.accentColor.opacity(0.6)
        }
        return Color(nsColor: .separatorColor).opacity(uiState.isHoveringTrigger ? 0.8 : 0.45)
    }

    private func optionRow(_ option: ThemedDropdownOption<Value>, index: Int) -> some View {
        let isSelected = option.value == selection
        let isHovered = uiState.hoveredOptionIndex == index

        return Button {
            if selection != option.value {
                selection = option.value
                onChange?(option.value)
            }
            uiState.isOpen = false
        } label: {
            HStack(spacing: 8) {
                if let symbol = option.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 12.5, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(isSelected ? (option.tint ?? Color.accentColor) : (option.tint ?? Color.secondary))
                        .frame(width: 16)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(option.title)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                        .lineLimit(1)
                    if let subtitle = option.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 10)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, option.subtitle == nil ? 6 : 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor.opacity(0.14)
                            : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                uiState.hoveredOptionIndex = index
            } else if uiState.hoveredOptionIndex == index {
                uiState.hoveredOptionIndex = nil
            }
        }
    }
}

private final class ThemedSegmentedState: ObservableObject {
    @Published var hoveredIndex: Int?
}

struct ThemedSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [ThemedDropdownOption<Value>]
    var equalWidth: Bool = true
    var compact: Bool = false
    var onChange: ((Value) -> Void)?

    @StateObject private var uiState = ThemedSegmentedState()

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { idx, option in
                let isSelected = option.value == selection
                let isHovered = uiState.hoveredIndex == idx

                Button {
                    if selection != option.value {
                        withAnimation(.snappy(duration: 0.16)) {
                            selection = option.value
                        }
                        onChange?(option.value)
                    }
                } label: {
                    HStack(spacing: 4) {
                        if let symbol = option.symbol {
                            Image(systemName: symbol)
                                .font(.system(size: compact ? 10 : 11, weight: isSelected ? .semibold : .medium))
                                .symbolRenderingMode(.hierarchical)
                        }
                        Text(option.title)
                            .font((compact ? Font.caption2 : Font.caption).weight(isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, compact ? 7 : 10)
                    .padding(.vertical, compact ? 4 : 5)
                    .frame(maxWidth: equalWidth ? .infinity : nil)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                isSelected
                                    ? Color(nsColor: .controlBackgroundColor)
                                    : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
                            )
                            .shadow(color: isSelected ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor.opacity(0.28) : Color.clear, lineWidth: 1)
                            .allowsHitTesting(false)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering {
                        uiState.hoveredIndex = idx
                    } else if uiState.hoveredIndex == idx {
                        uiState.hoveredIndex = nil
                    }
                }
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .animation(.snappy(duration: 0.16), value: selection)
    }
}

struct AppSectionCard<HeaderTrailing: View, Content: View>: View {
    let title: String
    let subtitle: String?
    let icon: String
    let tint: Color
    let headerTrailing: HeaderTrailing
    let content: Content

    init(
        title: String,
        subtitle: String? = nil,
        icon: String,
        tint: Color = .accentColor,
        @ViewBuilder headerTrailing: () -> HeaderTrailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.tint = tint
        self.headerTrailing = headerTrailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(tint.opacity(0.14))
                        .frame(width: 26, height: 26)
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                        .symbolRenderingMode(.hierarchical)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                headerTrailing
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()
                .opacity(0.6)

            content
                .padding(16)
        }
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
}

extension AppSectionCard where HeaderTrailing == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        icon: String,
        tint: Color = .accentColor,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            icon: icon,
            tint: tint,
            headerTrailing: { EmptyView() },
            content: content
        )
    }
}
