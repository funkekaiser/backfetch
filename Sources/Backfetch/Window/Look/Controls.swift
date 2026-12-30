import SwiftUI

// MARK: Buttons

/// A button with round ends.
struct PillButton: ButtonStyle {
    enum Kind { case primary, secondary, small }
    var kind: Kind

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        Pill(kind: kind, configuration: configuration)
    }

    private struct Pill: View {
        var kind: Kind
        var configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        private var isPrimary: Bool { kind == .primary && isEnabled }

        var body: some View {
            configuration.label
                .font(font.font)
                .lineLimit(1)
                .foregroundStyle(
                    isPrimary
                        ? Palette.onAccent : isEnabled ? Palette.text : Palette.secondaryText
                )
                .padding(.horizontal, kind == .small ? 13 : 18)
                .frame(height: kind == .small ? 28 : 36)
                .background(isPrimary ? Palette.accent : Palette.control, in: Capsule())
                .overlay {
                    Capsule().fill(Palette.text).opacity(configuration.isPressed ? 0.14 : 0)
                }
                .contentShape(Capsule())
                .contentShape(.focusEffect, Capsule())
        }

        private var font: TextStyle {
            var style = kind == .small ? TextStyle.small : .body
            style.weight = isPrimary ? .semibold : .medium
            return style
        }
    }
}

extension ButtonStyle where Self == PillButton {
    /// The one that leads on. At most one at a time.
    static var primary: PillButton { PillButton(kind: .primary) }
    static var secondary: PillButton { PillButton(kind: .secondary) }
    /// Within a line of a group.
    static var small: PillButton { PillButton(kind: .small) }
}

/// A line on a card that can be clicked as a whole.
struct CardButton: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        Card(configuration: configuration)
    }

    private struct Card: View {
        var configuration: ButtonStyleConfiguration
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 12)
            configuration.label
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    isHovered || configuration.isPressed ? Palette.selection : Palette.card,
                    in: shape
                )
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
                .onHover { isHovered = $0 }
        }
    }
}

/// A round button with only a symbol, which needs an `accessibilityLabel`.
struct RoundButton: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        Round(configuration: configuration)
    }

    private struct Round: View {
        var configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.text)
                .frame(width: 28, height: 28)
                .background(Palette.control, in: Circle())
                .overlay { Circle().fill(Palette.text).opacity(configuration.isPressed ? 0.14 : 0) }
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(Circle())
                .contentShape(.focusEffect, Circle())
        }
    }
}

extension ButtonStyle where Self == RoundButton {
    static var round: RoundButton { RoundButton() }
}

extension View {
    /// The button that the Return key presses.
    func isDefaultButton() -> some View {
        buttonStyle(.primary).keyboardShortcut(.defaultAction)
    }

    /// The button that the Escape key presses.
    func isCancelButton() -> some View {
        buttonStyle(.secondary).keyboardShortcut(.cancelAction)
    }
}

/// A button or `Link` that looks like a link on a page.
struct TextLink: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        configuration.label
            .underline()
            .textStyle(.small)
            .foregroundStyle(configuration.isPressed ? Palette.text : Palette.accent)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == TextLink {
    static var textLink: TextLink { TextLink() }
}

// MARK: Choices

/// Only its label. The plain style of macOS fades a button that is disabled until it is hard to read.
private struct BareButton: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View { configuration.label }
}

/// One of a few options, side by side. Keyboard: the arrow keys. For VoiceOver it is the control of macOS.
struct SegmentedChoice<Value: Hashable>: View {
    var label: LocalizedStringKey
    @Binding var selection: Value
    var options: [(value: Value, title: LocalizedStringKey)]
    @FocusState private var focused: Value?
    @Environment(\.isEnabled) private var isEnabled

    init(
        _ label: LocalizedStringKey, selection: Binding<Value>,
        options: [(value: Value, title: LocalizedStringKey)]
    ) {
        self.label = label
        _selection = selection
        self.options = options
    }

    var body: some View {
        SharedSpace {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    segment(option.title, isChosen: option.value == selection)
                }
                .buttonStyle(BareButton())
                .focused($focused, equals: option.value)
            }
        }
        .padding(3)
        .background(Palette.control, in: Capsule())
        .onMoveCommand { direction in
            switch direction {
            case .left: move(by: -1)
            case .right: move(by: 1)
            default: break
            }
        }
        .accessibilityRepresentation {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
            }
            .pickerStyle(.segmented)
        }
    }

    private func segment(_ title: LocalizedStringKey, isChosen: Bool) -> some View {
        Text(title)
            .font((isChosen ? TextStyle.strong : .body).font)
            .lineLimit(1)
            .foregroundStyle(isChosen && isEnabled ? Palette.text : Palette.secondaryText)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background {
                if isChosen { Capsule().fill(Palette.chosen) }
            }
            .contentShape(Capsule())
            .contentShape(.focusEffect, Capsule())
    }

    private func move(by step: Int) {
        guard let new = neighbour(of: selection, in: options.map(\.value), by: step) else {
            return
        }
        selection = new
        focused = new
    }

    /// Side by side. What is left of the width is shared out equally.
    private struct SharedSpace: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ())
            -> CGSize
        {
            let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
            let needed = sizes.map(\.width).reduce(0, +)
            return CGSize(
                width: max(needed, proposal.replacingUnspecifiedDimensions(by: .zero).width),
                height: sizes.map(\.height).max() ?? 0)
        }

        func placeSubviews(
            in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
        ) {
            let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
            let share =
                (bounds.width - widths.reduce(0, +)) / Double(max(1, subviews.count))
            var x = bounds.minX
            for (subview, width) in zip(subviews, widths) {
                let size = ProposedViewSize(width: width + share, height: bounds.height)
                subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: size)
                x += width + share
            }
        }
    }
}

/// The value that an arrow key leads to, or nil at the end.
private func neighbour<Value: Equatable>(of value: Value, in values: [Value], by step: Int)
    -> Value?
{
    guard let old = values.firstIndex(of: value), values.indices.contains(old + step) else {
        return nil
    }
    return values[old + step]
}

/// One of a few options with explanations, below each other. Keyboard: the arrow keys. For VoiceOver it is the
/// control of macOS.
struct RadioChoice<Value: Hashable>: View {
    var label: LocalizedStringKey
    @Binding var selection: Value
    var options: [(value: Value, title: String, detail: String)]
    @FocusState private var focused: Value?

    init(
        _ label: LocalizedStringKey, selection: Binding<Value>,
        options: [(value: Value, title: String, detail: String)]
    ) {
        self.label = label
        _selection = selection
        self.options = options
    }

    var body: some View {
        LinedGroup {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        mark(isChosen: option.value == selection).padding(.top, 3)
                        text(option.title, option.detail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(BareButton())
                .focused($focused, equals: option.value)
            }
        }
        .onMoveCommand { direction in
            switch direction {
            case .up: move(by: -1)
            case .down: move(by: 1)
            default: break
            }
        }
        .accessibilityRepresentation {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.value) { text($0.title, $0.detail).tag($0.value) }
            }
            .pickerStyle(.radioGroup)
        }
    }

    private func text(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).textStyle(.strong)
            Text(detail).textStyle(.body).foregroundStyle(Palette.secondaryText)
        }
    }

    private func mark(isChosen: Bool) -> some View {
        Circle().fill(Palette.paper)
            .overlay {
                Circle().strokeBorder(isChosen ? Palette.accent : Palette.border)
                if isChosen { Circle().fill(Palette.accent).padding(3) }
            }
            .frame(width: 16, height: 16)
    }

    private func move(by step: Int) {
        guard let new = neighbour(of: selection, in: options.map(\.value), by: step) else {
            return
        }
        selection = new
        focused = new
    }
}

/// A box to tick in front of a sentence. The tick of macOS is white, which is hard to see on our colour in dark
/// mode.
struct TickBoxStyle: ToggleStyle {
    func makeBody(configuration: ToggleStyleConfiguration) -> some View {
        TickBox(configuration: configuration)
    }

    private struct TickBox: View {
        var configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                HStack(spacing: 10) {
                    box
                    configuration.label
                        .foregroundStyle(isEnabled ? Palette.text : Palette.secondaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(BareButton())
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
            }
        }

        private var box: some View {
            let shape = RoundedRectangle(cornerRadius: 4)
            return shape.fill(configuration.isOn ? Palette.accent : Palette.paper)
                .overlay {
                    if configuration.isOn {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Palette.onAccent)
                    } else {
                        shape.strokeBorder(Palette.border)
                    }
                }
                .frame(width: 16, height: 16)
        }
    }
}

extension ToggleStyle where Self == TickBoxStyle {
    static var tickBox: TickBoxStyle { TickBoxStyle() }
}

/// One of a few options, in a menu that opens at the end of a line.
struct MenuChoice<Value: Hashable>: View {
    var label: LocalizedStringKey
    @Binding var selection: Value
    var options: [(value: Value, title: String)]

    init(
        _ label: LocalizedStringKey, selection: Binding<Value>,
        options: [(value: Value, title: String)]
    ) {
        self.label = label
        _selection = selection
        self.options = options
    }

    var body: some View {
        let chosen = options.first { $0.value == selection }?.title ?? ""
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 8) {
                Text(chosen)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold)).frame(width: 12)
            }
            .padding(.trailing, -4)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.small).fixedSize()
        .accessibilityLabel(label)
        .accessibilityValue(chosen)
    }
}

/// An on/off switch at the end of a line.
struct SwitchStyle: ToggleStyle {
    func makeBody(configuration: ToggleStyleConfiguration) -> some View {
        Switch(configuration: configuration)
    }

    private struct Switch: View {
        var configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reducesMotion

        var body: some View {
            HStack(spacing: 12) {
                configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    configuration.isOn.toggle()
                } label: {
                    Capsule()
                        .fill(configuration.isOn ? Palette.accent : Palette.border)
                        .frame(width: 46, height: 26)
                        .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                            Circle().fill(Palette.onAccent).frame(width: 20, height: 20).padding(3)
                        }
                        .animation(
                            reducesMotion ? nil : .snappy(duration: 0.2), value: configuration.isOn
                        )
                        .contentShape(Capsule())
                        .contentShape(.focusEffect, Capsule())
                }
                .buttonStyle(.plain)
                .opacity(isEnabled ? 1 : 0.5)
            }
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
            }
        }
    }
}

extension ToggleStyle where Self == SwitchStyle {
    static var backfetch: SwitchStyle { SwitchStyle() }
}

// MARK: Text fields

/// A `TextField` or `SecureField` of macOS in a frame of ours.
struct InputField: View {
    var label: LocalizedStringKey
    @Binding var text: String
    /// Not a `LocalizedStringKey`, which would turn an address into a link.
    var placeholder: String?
    var isSecret = false
    /// ``TextStyle/code(_:lineHeight:)`` for keys.
    var style = TextStyle.body
    var height = 34.0
    var alignment = TextAlignment.leading
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    /// - Parameter label: only for VoiceOver.
    init(
        _ label: LocalizedStringKey, text: Binding<String>, placeholder: String? = nil,
        isSecret: Bool = false, style: TextStyle = .body, height: Double = 34,
        alignment: TextAlignment = .leading
    ) {
        self.label = label
        _text = text
        self.placeholder = placeholder
        self.isSecret = isSecret
        self.style = style
        self.height = height
        self.alignment = alignment
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        Group {
            // Without a prompt, macOS would show the label in the field.
            if isSecret {
                SecureField(label, text: $text, prompt: Text(verbatim: ""))
            } else {
                TextField(label, text: $text, prompt: Text(verbatim: ""))
            }
        }
        .labelsHidden()
        .textFieldStyle(.plain)
        .font(style.font)
        .multilineTextAlignment(alignment)
        .foregroundStyle(isEnabled ? Palette.text : Palette.secondaryText)
        .focused($isFocused)
        .accessibilityHint(Text(verbatim: placeholder ?? ""))
        .overlay(alignment: alignment == .center ? .center : .leading) {
            // macOS draws its own in a grey that is hard to read, whatever colour it is given.
            if text.isEmpty, let placeholder {
                Text(verbatim: placeholder).font(style.font).lineLimit(1)
                    .foregroundStyle(Palette.secondaryText)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: height)
        .background(isEnabled ? Palette.paper : Palette.card, in: shape)
        .overlay {
            shape.strokeBorder(
                isFocused ? Palette.accent : Palette.border, lineWidth: isFocused ? 2 : 1)
        }
        .contentShape(shape)
        .onTapGesture { isFocused = true }
    }
}
