import AppKit
import SwiftUI

/// How far a raised surface casts its light and shade. Page cards and controls use the
/// Home hero's light and shade at full strength; only the reach shrinks. The light falls
/// at 45 degrees from the top left, so the highlight and the shade are offset by the same
/// distance in opposite directions.
enum SoftElevation {
    /// Section cards: the sidebar microphone button's reach.
    case card
    /// Buttons, fields, pickers, segmented controls, switches and sliders.
    case control

    /// The blur radius of the highlight and the shade.
    var radius: CGFloat {
        switch self {
        case .card: 4
        case .control: 3
        }
    }

    /// How far the shade falls down-right and the highlight up-left, on both axes.
    var offset: CGFloat {
        switch self {
        case .card: 2
        case .control: 1.5
        }
    }
}

/// The Home hero's raised material for page cards and controls. Light comes from the top
/// left: a highlight up-left and a shade down-right, at the hero's opacities. Pressed
/// surfaces sink into an inset well with the inner shade at the top left.
struct SoftRaisedSurface<S: InsettableShape>: View {
    let shape: S
    var elevation: SoftElevation = .control
    var pressed = false
    var tint: Color? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    @Environment(\.usesFlatSurfaces) private var flatSurfaces

    var body: some View {
        if flatSurfaces {
            FlatSurface(shape: shape, role: elevation == .card ? .card : .control,
                        pressed: pressed, tint: tint)
        } else {
            sculpted
        }
    }

    @ViewBuilder private var sculpted: some View {
        let dark = scheme == .dark
        let radius = elevation.radius
        let offset = elevation.offset
        // The hero's cast shadows: palette shade at 70% (dark) or 85% (light), white light.
        let shade = Color.black.opacity(dark ? 0.525 : 0.27)
        let light = Color.white.opacity(dark ? 0.09 : 1)
        // Faces are one flat tone at the island's mid-tone, like the microphone button: light
        // and shade alone lift them. A gradient across the face reads as printed shading.
        let face: CGFloat = switch (elevation, dark) {
        case (.card, false): 0.90
        case (.card, true): 0.18
        case (.control, false): 0.91
        case (.control, true): 0.2
        }
        // The edges stay faint, at half their former strength: a visible rim outlines
        // the control instead of letting its light and shade shape it.
        let rim = Color.white.opacity(dark ? 0.024 : 0.135)
        Group {
            if pressed {
                shape.fill((tint ?? Color(white: dark ? 0.15 : 0.87))
                    .shadow(.inner(color: shade, radius: radius, x: offset, y: offset))
                    .shadow(.inner(color: light, radius: radius, x: -offset, y: -offset)))
            } else {
                shape.fill(tint ?? Color(white: face))
            }
        }
        .overlay {
            if !pressed {
                shape.strokeBorder(LinearGradient(colors: [rim, rim.opacity(0)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            }
            shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.35 : 0.0175), lineWidth: 0.5)
        }
        // One GPU-rendered layer for the face and its edges. Otherwise each
        // edge gradient is rasterized on the CPU whenever a lazy row appears.
        // Cast shadows stay outside the group, which would clip them.
        .drawingGroup()
        .background {
            if !pressed {
                SurfaceShadows(shape: shape, shadows: [
                    .init(color: shade, radius: radius, x: offset, y: offset),
                    .init(color: light, radius: radius, x: -offset, y: -offset),
                ])
            }
        }
        .physicalLight()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// A recessed track for segmented controls, switches and sliders, lit like the Home well.
struct SoftInsetTrack<S: InsettableShape>: View {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    @Environment(\.usesFlatSurfaces) private var flatSurfaces

    var body: some View {
        if flatSurfaces {
            FlatSurface(shape: shape, role: .track)
        } else {
            sculpted
        }
    }

    @ViewBuilder private var sculpted: some View {
        let dark = scheme == .dark
        shape.fill(Color(white: dark ? 0.14 : 0.85)
            .shadow(.inner(color: .black.opacity(dark ? 0.6 : 0.3), radius: 2.5, x: 1.5, y: 2))
            .shadow(.inner(color: .white.opacity(dark ? 0.08 : 0.9), radius: 2.5, x: -1.5, y: -2)))
            .overlay {
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.35 : 0.02), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// Every button, menu button, picker, segmented control and text input shares one
/// rounded-rectangle shape. Never a capsule: only switch and slider tracks stay round.
enum SoftControl {
    static let height: CGFloat = 28
    static let radius: CGFloat = 8
    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }
    /// A thumb inset by `inset` inside a control keeps its corners concentric.
    static func innerShape(inset: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: max(0, radius - inset), style: .continuous)
    }
}

// MARK: Fields

extension Text {
    /// What an empty field asks for, in the secondary color. Left to SwiftUI, renders drew it
    /// almost as dark as typed text, so an empty field looked filled in.
    static func quietPrompt(_ title: LocalizedStringResource) -> Text {
        Text(title).foregroundStyle(.secondary)
    }
}

extension TextField where Label == Text {
    init(quiet title: LocalizedStringResource, text: Binding<String>) {
        self.init(text: text, prompt: .quietPrompt(title)) { Text(title) }
    }
}

extension SecureField where Label == Text {
    init(quiet title: LocalizedStringResource, text: Binding<String>) {
        self.init(text: text, prompt: .quietPrompt(title)) { Text(title) }
    }
}

private struct SoftFieldChrome: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 9)
            .frame(minHeight: SoftControl.height)
            .background { SoftRaisedSurface(shape: SoftControl.shape) }
            .overlay {
                SoftControl.shape
                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                    .opacity(focused ? 1 : 0)
                    .allowsHitTesting(false)
            }
    }
}

private struct SoftField: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .modifier(SoftFieldChrome(focused: focused))
    }
}

extension View {
    /// A raised single-line text or secure field with an accent ring while editing.
    func softField() -> some View { modifier(SoftField()) }

    /// The same chrome for a field that already owns its focus state.
    func softField(focused: Bool) -> some View { modifier(SoftFieldChrome(focused: focused)) }
}

// MARK: Pickers

/// A raised menu picker that replaces the native bezel. The native borderless picker shows
/// the current choice and keeps VoiceOver and keyboard access; a transparent menu over the
/// whole control opens the same choices for the pointer.
///
/// AppKit draws the native picker's title at 13 points whatever SwiftUI's font, so at a
/// larger Text size the picker stays in place for VoiceOver and the keyboard but is drawn
/// transparent, and the selected choice's own label is drawn at the scaled body size
/// instead. The picker then widens only as far as that choice needs, at most with the
/// scale, so the row's title keeps the rest.
struct SoftPicker<Value: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: Value
    let width: CGFloat
    @ViewBuilder var content: Content
    @Environment(\.textScale) private var textScale

    init(_ title: LocalizedStringResource, selection: Binding<Value>, width: CGFloat, @ViewBuilder content: () -> Content) {
        self.title = String(localized: title)
        self._selection = selection
        self.width = width
        self.content = content()
    }

    /// A title computed at runtime and already localized.
    @_disfavoredOverload
    init(_ title: String, selection: Binding<Value>, width: CGFloat, @ViewBuilder content: () -> Content) {
        self.title = title
        self._selection = selection
        self.width = width
        self.content = content()
    }

    var body: some View {
        ChoiceWidthLayout(minimum: width, maximum: TextStyle.scaled(width, by: textScale)) {
            ZStack(alignment: .leading) {
                currentChoice
                    .allowsHitTesting(false)
                    .padding(.trailing, 14)
                Menu {
                    Picker(title, selection: $selection) { content }
                        .pickerStyle(.inline)
                        .labelsHidden()
                } label: {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .focusable(false)
                .accessibilityHidden(true)
            }
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 11)
        }
        .background { SoftRaisedSurface(shape: SoftControl.shape) }
        .contentShape(SoftControl.shape)
    }

    private var nativePicker: some View {
        Picker(title, selection: $selection) { content }
            .labelsHidden()
            .pickerStyle(.menu)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
    }

    /// The Default size keeps the native title exactly as designed.
    @ViewBuilder private var currentChoice: some View {
        if textScale == 1 {
            nativePicker
        } else {
            Group(subviews: content) { choices in
                if let choice = choices.first(where: { $0.containerValues.hasTag(selection) }) {
                    choice
                        .appFont(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityHidden(true)
                        // Behind the label, so only the chosen title sets the width. Not zero:
                        // SwiftUI drops fully transparent views from the accessibility tree,
                        // and the native picker must stay there.
                        .background(alignment: .leading) { nativePicker.opacity(0.001) }
                } else {
                    // A choice tagged in another type cannot be matched; keep AppKit's title.
                    nativePicker
                }
            }
        }
    }
}

/// A picker's width at the current text size: the design width, or more when the
/// chosen title needs it, up to the maximum.
private struct ChoiceWidthLayout: Layout {
    let minimum: CGFloat
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let needed = minimum < maximum ? subviews.first?.sizeThatFits(.unspecified).width.rounded(.up) ?? 0 : 0
        return CGSize(width: min(maximum, max(minimum, needed)), height: SoftControl.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(bounds.size))
    }
}

/// Widths for menu pickers whose choices are a short, known list.
enum SoftPickerWidth {
    /// The design width, or wider when a localized choice needs more: the native
    /// title's 13-point text plus the control's insets and chevron. `SoftPicker`
    /// widens the result when the scaled label needs it.
    /// `maximum` keeps a long list (system locale names) within its settings row;
    /// a longer choice then truncates its tail, with the full name in the menu.
    @MainActor static func fitting(_ titles: [String], minimum: CGFloat, maximum: CGFloat = .infinity) -> CGFloat {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let widest = titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        // 11-point insets on both sides, 14 for the chevron, the native title's own margins.
        return min(maximum, max(minimum, (widest + 22 + 14 + 12).rounded(.up)))
    }
}

/// Raised segments on a recessed track; the selected segment slides between choices.
struct SoftSegmentedPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    /// A minimum: segments widen together when a translated or larger label needs more room.
    var width: CGFloat? = nil
    var small = false

    @Namespace private var thumb
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Option labels are runtime strings; localize them where they are defined.
    init(_ title: LocalizedStringResource, selection: Binding<Value>, options: [(Value, String)], width: CGFloat? = nil, small: Bool = false) {
        self.title = String(localized: title)
        self._selection = selection
        self.options = options
        self.width = width
        self.small = small
    }

    var body: some View {
        EqualSegmentsLayout(minimumWidth: width.map { $0 - 4 }, equal: width != nil) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let selected = option.0 == selection
                Button {
                    withAnimation(reduceMotion ? nil : SelectionMotion.curve) {
                        selection = option.0
                    }
                } label: {
                    Text(option.1)
                        .appFont(small ? .supporting : .detail, weight: selected ? .semibold : .regular)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .lineLimit(1)
                        .padding(.horizontal, small ? 9 : 11)
                        .frame(maxWidth: width == nil ? nil : .infinity, maxHeight: .infinity)
                        .background {
                            if selected {
                                SoftRaisedSurface(shape: SoftControl.innerShape(inset: 2))
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(SoftControl.innerShape(inset: 2))
                }
                .buttonStyle(UndimmedButtonStyle())
                .accessibilityLabel(option.1)
                .accessibilityValue(selected ? Text("Selected") : Text("Not selected"))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .frame(height: small ? 22 : SoftControl.height)
        .background { SoftInsetTrack(shape: SoftControl.shape) }
        // The thumb is an object inside the track: its light and shade stay within it.
        .clipShape(SoftControl.shape)
        .opacity(isEnabled ? 1 : 0.5)
        // Never narrower than its widest label: a translation grows the track, toward
        // the leading side in a trailing-aligned row, instead of truncating.
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// Lays segments out side by side. With `equal`, every segment takes the widest
/// label's ideal width and the track is at least `minimumWidth`; otherwise each
/// segment keeps its own width, as an HStack would.
private struct EqualSegmentsLayout: Layout {
    var minimumWidth: CGFloat?
    var equal: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = segmentWidths(for: subviews, total: nil)
        let height = proposal.height ?? subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: widths.reduce(0, +), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, segmentWidths(for: subviews, total: bounds.width)) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }

    private func segmentWidths(for subviews: Subviews, total: CGFloat?) -> [CGFloat] {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
        guard equal, !ideal.isEmpty else { return ideal }
        let natural = max(minimumWidth ?? 0, ((ideal.max() ?? 0) * CGFloat(ideal.count)).rounded(.up))
        let width = (total ?? natural) / CGFloat(ideal.count)
        return Array(repeating: width, count: ideal.count)
    }
}

/// Draws its label as is. The plain style dims a disabled label by itself, which
/// doubles a control's own disabled look and washes out a mark that isn't an action.
struct UndimmedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

// MARK: Switches

/// A switch or slider thumb needs more contrast against its track than
/// a plain button against a card, especially in dark mode.
struct SoftThumb: View {
    @Environment(\.usesFlatSurfaces) private var flatSurfaces
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if flatSurfaces {
            Circle().fill(Color(white: 0.98))
                .overlay { Circle().strokeBorder(Color.black.opacity(0.3), lineWidth: 0.75) }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        } else {
            // On a dark card, a knob in the usual control tone all but disappears when off or
            // disabled. This one keeps 3:1 against the blue track as well as the empty one.
            SoftRaisedSurface(shape: Circle(), tint: scheme == .dark ? Color(white: 0.8) : nil)
        }
    }
}

/// A recessed track with a raised knob, lit from the top left. On fills the track with the
/// system accent so the state never depends on the knob position alone.
struct SoftSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        SoftSwitch(configuration: configuration)
    }

    private struct SoftSwitch: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.usesFlatSurfaces) private var flatSurfaces

        var body: some View {
            let on = configuration.isOn
            Button {
                withAnimation(reduceMotion ? nil : .timingCurve(0.33, 1, 0.68, 1, duration: 0.2)) {
                    configuration.isOn.toggle()
                }
            } label: {
                ZStack(alignment: on ? .trailing : .leading) {
                    SoftInsetTrack(shape: Capsule())
                    Capsule()
                        .fill(Color.accentColor.opacity(0.85))
                        // The groove around the fill is Neumorphism's inner shade; Flat has none.
                        .padding(flatSurfaces ? 0 : 1.5)
                        .opacity(on ? 1 : 0)
                    SoftThumb()
                        .frame(width: 18, height: 18)
                        .padding(2)
                }
                .frame(width: 38, height: 22)
                // The knob's light and shade stay inside its track.
                .clipShape(Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(UndimmedButtonStyle())
            .opacity(isEnabled ? 1 : 0.5)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
        }
    }
}

extension ToggleStyle where Self == SoftSwitchStyle {
    static var softSwitch: SoftSwitchStyle { SoftSwitchStyle() }
}

// MARK: Sliders

/// A recessed track with a raised knob; drag, click, use arrow keys or accessibility adjustments.
struct SoftSlider: View {
    let title: LocalizedStringResource
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    /// Seeking can use a larger keyboard increment without reducing pointer precision.
    var keyboardStep: Double? = nil
    /// What VoiceOver reads for a value, such as "0:12 of 1:05"; plain numbers otherwise.
    var valueDescription: ((Double) -> String)? = nil
    /// A media position keeps time flowing left to right in every language, like the
    /// waveforms; other values grow from the leading edge, so they mirror right to left.
    var timeline = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focused: Bool

    /// Whether the minimum sits at the physical right.
    private var mirrored: Bool { !timeline && layoutDirection == .rightToLeft }

    var body: some View {
        GeometryReader { geometry in
            let knob: CGFloat = 18
            let travel = max(1, geometry.size.width - knob)
            let span = range.upperBound - range.lowerBound
            let fraction = span > 0 ? min(1, max(0, (value - range.lowerBound) / span)) : 0
            // Laid out in physical points: the knob position, drag location and arrow keys
            // agree whichever way the value grows.
            ZStack(alignment: .leading) {
                SoftInsetTrack(shape: Capsule())
                    .frame(height: 8)
                    .padding(.horizontal, knob / 2 - 4)
                SoftThumb()
                    .frame(width: knob, height: knob)
                    .offset(x: travel * (mirrored ? 1 - fraction : fraction))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard isEnabled else { return }
                focused = true
                let position = Double((drag.location.x - knob / 2) / travel)
                set(range.lowerBound + (mirrored ? 1 - position : position) * (range.upperBound - range.lowerBound))
            })
            .environment(\.layoutDirection, .leftToRight)
        }
        .frame(height: 22)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityLabel(Text(title))
        .accessibilityValue(valueDescription?(value) ?? value.formatted(.number.precision(.fractionLength(0...2))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(value + step)
            case .decrement: set(value - step)
            @unknown default: break
            }
        }
        .focusable(isEnabled)
        .focused($focused)
        .onMoveCommand { direction in
            switch direction {
            // Left and right follow the knob on screen; down and up always lower and raise.
            case .down: set(value - (keyboardStep ?? step))
            case .up: set(value + (keyboardStep ?? step))
            case .left: set(value + (mirrored ? 1 : -1) * (keyboardStep ?? step))
            case .right: set(value + (mirrored ? -1 : 1) * (keyboardStep ?? step))
            @unknown default: break
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.accentColor, lineWidth: 1.5)
                .padding(-2)
                .opacity(focused && isEnabled ? 1 : 0)
                .allowsHitTesting(false)
        }
    }

    private func set(_ raw: Double) {
        guard isEnabled, raw.isFinite, step > 0 else { return }
        let stepped = range.lowerBound + ((raw - range.lowerBound) / step).rounded() * step
        value = min(max(stepped, range.lowerBound), range.upperBound)
    }
}
