import SwiftUI

/// The standard editor panel: a title row pinned at the top, and a body that scrolls under it.
/// A hairline appears under the title only once the body has scrolled. Panels are attached: flat, edge to edge,
/// with a `Splitter`'s hairline between them. Use it for every side panel, so new panels look and behave the same.
struct EditorPanel<Accessory: View, Content: View>: View {
    let title: String
    var subtitle: String? = nil
    /// A small coloured dot before the title, matching the selected item's track or chapter.
    var dot: Color? = nil
    /// Shown in the dot's color instead of the dot, when the item has an icon of its own.
    var symbol: String? = nil
    /// Off for content that scrolls itself, such as the transcript's text: it then fills the panel.
    var scrolls = true
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content
    @State private var scrolled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        if let symbol {
                            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(dot ?? .secondary)
                                .accessibilityHidden(true)
                        } else if let dot { Circle().fill(dot).frame(width: 8, height: 8).accessibilityHidden(true) }
                        Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    }
                    if let subtitle {
                        Text(subtitle).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                accessory
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)
            if scrolls {
                Divider().opacity(scrolled ? 1 : 0)
                ScrollView {
                    PanelFlow(spacing: 14) { content }
                        .font(.system(size: 12))
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .scrollIndicators(.automatic)
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 1 } action: { _, now in scrolled = now }
            } else {
                VStack(alignment: .leading, spacing: 0) { content }
                    .font(.system(size: 12))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Brand.panel)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

extension EditorPanel where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, dot: Color? = nil, symbol: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, dot: dot, symbol: symbol, accessory: { EmptyView() }, content: content)
    }
}

/// Lays a panel's sections out in one column, or in two or three side by side when the panel is wide
/// (each at least `columnWidth`). Each section goes under the shortest column so far, keeping the order
/// they're written in for VoiceOver and the keyboard.
struct PanelFlow: Layout {
    var spacing: CGFloat = 14
    var columnWidth: CGFloat = 290
    var maxColumns = 3

    private func columns(for width: CGFloat) -> Int {
        // An unbounded or odd width (a scroll view measuring its ideal size) gets one column.
        guard width.isFinite, width > 0 else { return 1 }
        return max(1, min(maxColumns, Int((width + spacing) / (columnWidth + spacing))))
    }

    /// The width to lay out in: the one offered, or one column's width when none is.
    private func usable(_ width: CGFloat?) -> CGFloat {
        guard let width, width.isFinite, width > 0 else { return columnWidth }
        return width
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        let n = columns(for: width)
        let w = max(0, n == 1 ? width : (width - spacing * CGFloat(n - 1)) / CGFloat(n))
        var heights = Array(repeating: CGFloat(0), count: n)
        var frames: [CGRect] = []
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: w, height: nil))
            if size.height == 0 { frames.append(.zero); continue }
            let c = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            let y = heights[c] == 0 ? 0 : heights[c] + spacing
            frames.append(CGRect(x: CGFloat(c) * (w + spacing), y: y, width: w, height: size.height))
            heights[c] = y + size.height
        }
        return (frames, heights.max() ?? 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = usable(proposal.width)
        return CGSize(width: width, height: place(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = place(subviews, width: usable(bounds.width)).frames
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

/// A titled group inside a panel (Position, Style, Timing…), styled the same in every panel.
struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Brand.hairline).frame(height: 1).padding(.bottom, 4).accessibilityHidden(true)
            Text(title).font(.system(size: 12, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(.top, 2)
    }
}

/// The hairline between two attached panels. It takes 1 point of room, with an 11-point grab area over it. Drag it, or focus it and use the arrow keys (⇧ for bigger steps);
/// double-click to put the split back to its default. VoiceOver can adjust it too.
struct Splitter: View {
    let axis: Axis
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    var inverted = false
    let name: String
    /// The size a double-click returns to.
    var reset: CGFloat? = nil
    @State private var start: CGFloat?
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        let active = hovering || start != nil
        Rectangle()
            .fill(focused || active ? Color.accentColor : Brand.hairline)
            .frame(width: axis == .horizontal ? 1 : nil, height: axis == .vertical ? 1 : nil)
            .overlay {
                Capsule().fill(Color.accentColor)
                    .frame(width: axis == .horizontal ? 3 : nil, height: axis == .vertical ? 3 : nil)
                    .opacity(focused || active ? 1 : 0)
            }
            .overlay { grab.frame(width: axis == .horizontal ? 11 : nil, height: axis == .vertical ? 11 : nil) }
            .zIndex(2)
    }

    private var grab: some View {
        Color.clear
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .pointerStyle(axis == .horizontal ? .columnResize : .rowResize)
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
            if start == nil { start = value }
            let delta = axis == .horizontal ? drag.translation.width : drag.translation.height
            set((start ?? value) + (inverted ? -delta : delta))
        }.onEnded { _ in start = nil })
        .simultaneousGesture(TapGesture(count: 2).onEnded { if let reset { set(reset) } })
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: axis == .horizontal ? [.leftArrow, .rightArrow] : [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
            let step: CGFloat = press.modifiers.contains(.shift) ? 50 : 10
            let forward = press.key == .rightArrow || press.key == .downArrow
            set(value + ((forward != inverted) ? step : -step))
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel("Resize \(name)")
        .accessibilityValue("\(Int(value)) points")
        .accessibilityAdjustableAction { direction in set(value + (direction == .increment ? 20 : -20)) }
        .accessibilityAction(named: "Reset to default") { if let reset { set(reset) } }
        .help("Drag to resize \(name). Double-click to reset; arrow keys when focused.")
    }

    private func set(_ next: CGFloat) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { value = min(range.upperBound, max(range.lowerBound, next.rounded())) }
    }
}

// MARK: - Value fields

/// The standard number field. Type a value and press Return, or use ↑/↓ to step by one unit and
/// ⇧↑/⇧↓ to step by ten. VoiceOver can adjust it the same way. Use it for every number in a panel.
struct NumberField: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    /// One arrow press. ⇧ steps ten of these.
    var step: Double = 1
    var showsLabel = true
    /// What one unit is called, for VoiceOver ("pixels", "degrees").
    var unit = "pixels"
    var format: (Double) -> String = { String(Int($0.rounded())) }
    var parse: (String) -> Double? = { Double($0.trimmingCharacters(in: .whitespaces)) }
    let commit: (Double) -> Void
    @State private var text = ""
    @State private var monitor: Any?
    @FocusState private var focused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 4) {
            if showsLabel { Text(label).foregroundStyle(.secondary) }
            TextField(label, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12).monospacedDigit())
                .padding(.horizontal, 7).frame(height: 24)
                .background(Brand.lanes, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focused ? Color.accentColor : .primary.opacity(contrast == .increased ? 0.6 : 0.2),
                                                                        lineWidth: focused ? 2 : 1))
                // A number never needs the whole panel's width.
                .frame(minWidth: 56, maxWidth: 140)
                .labelsHidden()
                .onSubmit(apply)
                .onAppear { text = format(value) }
                .onChange(of: value) { text = format(value) }
                .focused($focused)
                .onChange(of: focused) { listen(focused) }
                .onDisappear { listen(false) }
                .accessibilityLabel(label)
                .accessibilityValue("\(format(value)) \(unit)")
                .accessibilityAdjustableAction { direction in nudge(direction == .increment ? step : -step) }
                .help("\(label). ↑ or ↓ changes it by \(format(step)), ⇧ by \(format(step * 10)).")
        }
    }

    /// ↑/↓ while this field is being typed in. The text field's editor would otherwise take them to move
    /// the insertion point, so they're caught before it sees them, and only while this field has focus.
    private func listen(_ on: Bool) {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard on else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 126 || event.keyCode == 125 else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control])
            guard mods.isEmpty else { return event }
            let amount = event.modifierFlags.contains(.shift) ? step * 10 : step
            nudge(event.keyCode == 126 ? amount : -amount)
            return nil
        }
    }

    private func nudge(_ amount: Double) {
        // Step from what's typed, so a half-typed value isn't lost.
        let base = parse(text) ?? value
        let next = min(range.upperBound, max(range.lowerBound, base + amount))
        commit(next)
        text = format(next)
    }

    private func apply() {
        if let v = parse(text) { commit(min(range.upperBound, max(range.lowerBound, v))) }
        text = format(value)
    }
}

/// A time field on the standard pattern: ↑/↓ step one frame, ⇧ ten frames.
struct TimecodeField: View {
    let label: String
    let frames: Int
    var range: ClosedRange<Int> = 0...Int.max / 2
    let commit: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            NumberField(label: "\(label) time", value: Double(frames),
                        range: Double(range.lowerBound)...Double(range.upperBound), showsLabel: false,
                        unit: "", format: { clock(frames: Int($0.rounded())) },
                        parse: { parseClock($0).map(Double.init) }) { commit(Int($0.rounded())) }
        }
    }
}

extension View {
    /// ←/→ step a focused segmented control through its choices.
    func arrowsCycle<T: Hashable>(_ selection: T, through all: [T], set: @escaping (T) -> Void) -> some View {
        onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard let i = all.firstIndex(of: selection) else { return .ignored }
            let j = min(all.count - 1, max(0, i + (press.key == .rightArrow ? 1 : -1)))
            if j != i { set(all[j]) }
            return .handled
        }
    }
}

// MARK: - Cursors

/// The rotate cursors drawn for EXP [design], one per corner so the arrows always curl around the box.
enum RotateCursor {
    static func near(corner: CGPoint, center: CGPoint) -> NSCursor {
        let top = corner.y <= center.y, left = corner.x <= center.x
        return top ? (left ? topLeft : topRight) : (left ? bottomLeft : bottomRight)
    }
    /// The SwiftUI pointer for the rotate area outside corner (hx, hy) of a box turned by `degrees`.
    /// SwiftUI owns the cursor over its views, so pushing an NSCursor from onHover gets overridden;
    /// a pointer style is the way that sticks.
    static func style(hx: CGFloat, hy: CGFloat, degrees: Double) -> PointerStyle {
        let a = degrees * .pi / 180
        let x = hx * cos(a) - hy * sin(a), y = hx * sin(a) + hy * cos(a)
        let name = y <= 0 ? (x <= 0 ? "cursor-rotate-top-left" : "cursor-rotate-top-right")
                          : (x <= 0 ? "cursor-rotate-bottom-left" : "cursor-rotate-bottom-right")
        return .image(Image(nsImage: image(name)), hotSpot: .center)
    }

    private static var images: [String: NSImage] = [:]
    private static func image(_ name: String) -> NSImage {
        if let cached = images[name] { return cached }
        let made = (NSImage(named: NSImage.Name(name))?.copy() as? NSImage) ?? fallback.image
        made.size = NSSize(width: 24, height: 24)
        images[name] = made
        return made
    }

    private static let topLeft = make("cursor-rotate-top-left")
    private static let topRight = make("cursor-rotate-top-right")
    private static let bottomLeft = make("cursor-rotate-bottom-left")
    private static let bottomRight = make("cursor-rotate-bottom-right")

    private static func make(_ name: String) -> NSCursor {
        guard let source = NSImage(named: NSImage.Name(name)), let image = source.copy() as? NSImage else { return fallback }
        image.size = NSSize(width: 24, height: 24)
        return NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
    }

    /// Used if the asset catalog isn't in the bundle (the swiftc fallback build).
    private static let fallback: NSCursor = {
        let size = NSSize(width: 24, height: 24)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.white.withAlphaComponent(0.92).setFill()
            NSBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 22, height: 22)).fill()
            if let symbol = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Rotate") {
                symbol.draw(in: CGRect(x: 4, y: 4, width: 16, height: 16))
            }
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
    }()
}

// MARK: - Blade cursor

/// The blade tool's pointer: the same scissors as its toolbar button, with a thin upright line where the cut
/// lands. The hot spot is on the line. Drawn as vectors, so it's sharp on any display, and outlined so it
/// shows on light and dark.
enum BladeCursor {
    static let size = NSSize(width: 30, height: 34)
    static let lineX: CGFloat = 7

    static let image: NSImage = NSImage(size: size, flipped: false) { rect in
        // The cut line: dark under light, full height.
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(rect: CGRect(x: lineX - 1.5, y: 0, width: 3, height: rect.height)).fill()
        NSColor.white.setFill()
        NSBezierPath(rect: CGRect(x: lineX - 0.5, y: 1, width: 1, height: rect.height - 2)).fill()
        // A small tick across the line where the hot spot is.
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(rect: CGRect(x: lineX - 4, y: rect.midY - 1.5, width: 8, height: 3)).fill()
        NSColor.white.setFill()
        NSBezierPath(rect: CGRect(x: lineX - 3, y: rect.midY - 0.5, width: 6, height: 1)).fill()
        // The scissors, top right of the line, with a light halo.
        let box = CGRect(x: lineX + 4, y: rect.height - 19, width: 18, height: 18)
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        if let symbol = NSImage(systemSymbolName: "scissors", accessibilityDescription: "Blade")?.withSymbolConfiguration(config) {
            func tinted(_ color: NSColor) -> NSImage {
                let copy = NSImage(size: symbol.size, flipped: false) { r in
                    symbol.draw(in: r)
                    color.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                return copy
            }
            let halo = tinted(.white), ink = tinted(.black)
            for dx in [-1.2, 0, 1.2] { for dy in [-1.2, 0, 1.2] where dx != 0 || dy != 0 {
                halo.draw(in: box.offsetBy(dx: dx, dy: dy))
            } }
            ink.draw(in: box)
        }
        return true
    }

    /// For SwiftUI's `.pointerStyle`.
    static let style: PointerStyle = .image(Image(nsImage: image), hotSpot: UnitPoint(x: lineX / size.width, y: 0.5))
}

/// The arrow with a small lock: over an item on a locked or collapsed track, which can't be picked.
enum LockedCursor {
    static let size = NSSize(width: 28, height: 28)

    static let image: NSImage = NSImage(size: size, flipped: true) { _ in
        let arrow = NSCursor.arrow.image
        arrow.draw(in: CGRect(x: 0, y: 0, width: min(arrow.size.width, 20), height: min(arrow.size.height, 24)))
        let badge = CGRect(x: 13, y: 13, width: 14, height: 14)
        NSColor.black.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 4, yRadius: 4).fill()
        let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)
        if let lock = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Locked")?.withSymbolConfiguration(config) {
            let tinted = NSImage(size: lock.size, flipped: false) { r in
                lock.draw(in: r)
                NSColor.white.set()
                r.fill(using: .sourceAtop)
                return true
            }
            let s = tinted.size
            tinted.draw(in: CGRect(x: badge.midX - s.width / 2, y: badge.midY - s.height / 2, width: s.width, height: s.height))
        }
        return true
    }

    /// For SwiftUI's `.pointerStyle`; the hot spot is the arrow's tip.
    static let style: PointerStyle = .image(Image(nsImage: image), hotSpot: UnitPoint(x: 4 / size.width, y: 4 / size.height))
}
