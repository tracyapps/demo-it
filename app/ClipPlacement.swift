import AppKit
import SwiftUI

// A main-row clip's size and place on the video: the numbers, what changes them, and their inspector.
// `ClipStage.swift` has the dragging in the preview.

/// Where a clip on the main row sits on the video. Kept as shares, so it means the same on any size of video.
struct ClipPlacement: Codable, Equatable, Sendable {
    /// 1 just fills the video, with nothing empty.
    var scale = 1.0
    /// The middle of the recording, as shares of the video from the top left.
    var x = 0.5
    var y = 0.5

    nonisolated static let filled = ClipPlacement()
    nonisolated static let maxScale = 4.0

    nonisolated var isValid: Bool { scale.isFinite && x.isFinite && y.isFinite && scale > 0 && scale <= 100 && abs(x) < 100 && abs(y) < 100 }

    /// The recording's scale when it fills the video.
    nonisolated static func fill(source: CGSize, canvas: VideoShape) -> CGFloat {
        max(canvas.size.width / source.width, canvas.size.height / source.height)
    }

    /// The size, on this scale, at which the whole recording just shows.
    nonisolated static func fitScale(source: CGSize, canvas: VideoShape) -> Double {
        min(canvas.size.width / source.width, canvas.size.height / source.height) / fill(source: source, canvas: canvas)
    }

    nonisolated static func fitted(source: CGSize, canvas: VideoShape) -> ClipPlacement {
        ClipPlacement(scale: fitScale(source: source, canvas: canvas))
    }

    nonisolated static func scales(source: CGSize, canvas: VideoShape) -> ClosedRange<Double> {
        min(0.1, fitScale(source: source, canvas: canvas))...maxScale
    }

    /// The whole recording in output pixels from the top left, before any zoom.
    nonisolated func rect(source: CGSize, canvas: VideoShape) -> CGRect {
        let k = Self.fill(source: source, canvas: canvas) * scale
        let w = source.width * k, h = source.height * k
        return CGRect(x: x * canvas.size.width - w / 2, y: y * canvas.size.height - h / 2, width: w, height: h)
    }

    /// From a rectangle in the recording's proportions.
    nonisolated init(rect: CGRect, source: CGSize, canvas: VideoShape) {
        scale = rect.width / source.width / Self.fill(source: source, canvas: canvas)
        x = rect.midX / canvas.size.width
        y = rect.midY / canvas.size.height
    }

    nonisolated init(scale: Double = 1, x: Double = 0.5, y: Double = 0.5) {
        self.scale = scale
        self.x = x
        self.y = y
    }

    /// Where the left (or top) edge may go. At least half of the smaller of the two, recording or video, stays covered,
    /// so a clip can go partly off the video but can't be lost.
    nonisolated static func reach(_ length: CGFloat, in total: CGFloat) -> ClosedRange<CGFloat> {
        let keep = min(length, total) / 2
        return (keep - length)...(total - keep)
    }

    nonisolated func limited(source: CGSize, canvas: VideoShape) -> ClipPlacement {
        let range = Self.scales(source: source, canvas: canvas)
        var next = self
        next.scale = min(range.upperBound, max(range.lowerBound, scale))
        var r = next.rect(source: source, canvas: canvas)
        let rx = Self.reach(r.width, in: canvas.size.width), ry = Self.reach(r.height, in: canvas.size.height)
        r.origin.x = min(rx.upperBound, max(rx.lowerBound, r.minX))
        r.origin.y = min(ry.upperBound, max(ry.lowerBound, r.minY))
        next.x = r.midX / canvas.size.width
        next.y = r.midY / canvas.size.height
        return next
    }

    /// Limited, and with its left and top edges on whole pixels.
    nonisolated func settled(source: CGSize, canvas: VideoShape) -> ClipPlacement {
        let next = limited(source: source, canvas: canvas)
        var r = next.rect(source: source, canvas: canvas)
        r.origin = CGPoint(x: r.minX.rounded(), y: r.minY.rounded())
        return ClipPlacement(scale: next.scale, x: r.midX / canvas.size.width, y: r.midY / canvas.size.height)
    }

    /// Nothing of the background shows.
    nonisolated func covers(source: CGSize, canvas: VideoShape) -> Bool {
        rect(source: source, canvas: canvas).insetBy(dx: -0.5, dy: -0.5).contains(CGRect(origin: .zero, size: canvas.size))
    }

    /// The same as having no placement, give or take a rounding of the edges.
    nonisolated func isFilled(source: CGSize, canvas: VideoShape) -> Bool {
        abs(scale - 1) < 0.0005 && abs(x - 0.5) * canvas.size.width < 0.6 && abs(y - 0.5) * canvas.size.height < 0.6
    }

    /// Moved the least it takes to leave nothing empty along each side it's long enough for.
    nonisolated func covering(source: CGSize, canvas: VideoShape) -> ClipPlacement {
        func place(_ from: CGFloat, _ length: CGFloat, _ total: CGFloat) -> CGFloat {
            length >= total - 0.01 ? min(0, max(total - length, from)) : from
        }
        var r = rect(source: source, canvas: canvas)
        r.origin = CGPoint(x: place(r.minX, r.width, canvas.size.width), y: place(r.minY, r.height, canvas.size.height))
        return ClipPlacement(scale: scale, x: r.midX / canvas.size.width, y: r.midY / canvas.size.height)
    }

    /// Another size, keeping the middle of what shows where it is.
    nonisolated func resized(to scale: Double, source: CGSize, canvas: VideoShape) -> ClipPlacement {
        let r = rect(source: source, canvas: canvas), shown = r.intersection(CGRect(origin: .zero, size: canvas.size))
        let middle = shown.isNull ? CGPoint(x: r.midX, y: r.midY) : CGPoint(x: shown.midX, y: shown.midY)
        return resized(to: scale, about: middle, source: source, canvas: canvas)
    }

    /// Another size, with the part of the recording at `anchor` (output pixels) staying there.
    nonisolated func resized(to scale: Double, about anchor: CGPoint, source: CGSize, canvas: VideoShape) -> ClipPlacement {
        let k = scale / self.scale, r = rect(source: source, canvas: canvas)
        return ClipPlacement(scale: scale, x: (anchor.x + (r.midX - anchor.x) * k) / canvas.size.width,
                             y: (anchor.y + (r.midY - anchor.y) * k) / canvas.size.height)
    }

    /// The part of the recording that shows, as shares of it. Empty when none does.
    nonisolated func visible(source: CGSize, canvas: VideoShape) -> CGRect {
        let r = rect(source: source, canvas: canvas), shown = r.intersection(CGRect(origin: .zero, size: canvas.size))
        guard !shown.isNull else { return .zero }
        return CGRect(x: (shown.minX - r.minX) / r.width, y: (shown.minY - r.minY) / r.height, width: shown.width / r.width, height: shown.height / r.height)
    }

    /// The placement for another shape of video: the part of the recording that showed still shows, all of it where
    /// it can. A clip that left nothing empty still leaves nothing empty, which can crop it closer; one that did
    /// keeps its size against the video and its place.
    nonisolated func reshaped(source: CGSize, from old: VideoShape, to new: VideoShape) -> ClipPlacement {
        let part = visible(source: source, canvas: old)
        guard part.width > 0, part.height > 0 else { return .filled }
        let before = rect(source: source, canvas: old)
        let shown = CGRect(x: before.minX + part.minX * before.width, y: before.minY + part.minY * before.height,
                           width: part.width * before.width, height: part.height * before.height)
        // How much of the old video the part took up, along the side where it was tightest.
        let share = max(shown.width / old.size.width, shown.height / old.size.height)
        let whole = min(new.size.width / (part.width * source.width), new.size.height / (part.height * source.height))
        let covered = covers(source: source, canvas: old)
        var next = ClipPlacement(scale: share * whole / Self.fill(source: source, canvas: new))
        if covered { next.scale = max(1, next.scale) }
        next.scale = min(Self.maxScale, next.scale)
        // The middle of the part goes where it was; for a clip that covered the video that's the middle of the video.
        let size = next.rect(source: source, canvas: new).size
        let left = shown.midX / old.size.width * new.size.width - part.midX * size.width
        let top = shown.midY / old.size.height * new.size.height - part.midY * size.height
        var r = CGRect(origin: CGPoint(x: left, y: top), size: size)
        // One that was wholly on the video stays wholly on it.
        if part.width > 0.999, size.width <= new.size.width + 0.01 { r.origin.x = min(new.size.width - size.width, max(0, left)) }
        if part.height > 0.999, size.height <= new.size.height + 0.01 { r.origin.y = min(new.size.height - size.height, max(0, top)) }
        next = ClipPlacement(rect: r, source: source, canvas: new)
        if covered { next = next.covering(source: source, canvas: new) }
        return next.settled(source: source, canvas: new)
    }

    // MARK: Dragging

    /// Lines a drag snapped to, in output pixels.
    struct Guides: Equatable, Sendable { var x: CGFloat?; var y: CGFloat? }

    /// Moved by `t` output pixels. Its edges and middle snap to the video's when they're within `snap`.
    nonisolated func moved(by t: CGSize, snap: CGFloat, source: CGSize, canvas: VideoShape) -> (placement: ClipPlacement, guides: Guides) {
        var r = rect(source: source, canvas: canvas).offsetBy(dx: t.width, dy: t.height)
        var guides = Guides()
        func pull(_ from: CGFloat, _ length: CGFloat, _ total: CGFloat) -> (CGFloat, CGFloat)? {
            [(from, 0, 0), (from + length - total, total - length, total), (from + length / 2 - total / 2, (total - length) / 2, total / 2)]
                .filter { abs($0.0) < snap }.min { abs($0.0) < abs($1.0) }.map { ($0.1, $0.2) }
        }
        if let hit = pull(r.minX, r.width, canvas.size.width) { r.origin.x = hit.0; guides.x = hit.1 }
        if let hit = pull(r.minY, r.height, canvas.size.height) { r.origin.y = hit.0; guides.y = hit.1 }
        let next = ClipPlacement(scale: scale, x: r.midX / canvas.size.width, y: r.midY / canvas.size.height)
        return (next.limited(source: source, canvas: canvas), guides)
    }

    /// Resized by dragging a corner (`hx`, `hy` are -1 or 1) by `t` output pixels, in proportion. The corner opposite
    /// stays put, or the middle does with `fromCentre`. A corner off the video is held at the video's edge, where its
    /// handle is, so the picture under the handle follows the pointer.
    nonisolated func resized(corner hx: CGFloat, _ hy: CGFloat, by t: CGSize, fromCentre: Bool, snap: CGFloat,
                             source: CGSize, canvas: VideoShape) -> (placement: ClipPlacement, guides: Guides) {
        let r = rect(source: source, canvas: canvas), W = canvas.size.width, H = canvas.size.height
        func corner(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: min(W, max(0, r.midX + x * r.width / 2)), y: min(H, max(0, r.midY + y * r.height / 2)))
        }
        let held = corner(hx, hy), anchor = fromCentre ? CGPoint(x: r.midX, y: r.midY) : corner(-hx, -hy)
        let v = CGSize(width: held.x - anchor.x, height: held.y - anchor.y), long = v.width * v.width + v.height * v.height
        guard long > 1 else { return (self, Guides()) }
        var k = max(0.01, ((v.width + t.width) * v.width + (v.height + t.height) * v.height) / long)
        var guides = Guides()
        // An edge that comes near the video's own edge on its side stops there.
        var best = snap
        for (edge, target, from, across) in [(r.minX, 0, anchor.x, true), (r.maxX, W, anchor.x, true), (r.minY, 0, anchor.y, false), (r.maxY, H, anchor.y, false)] {
            let arm = edge - from
            guard abs(arm) > 1, abs(from + arm * k - target) < best, (target - from) / arm > 0 else { continue }
            best = abs(from + arm * k - target)
            guides = across ? Guides(x: target) : Guides(y: target)
            k = (target - from) / arm
        }
        let range = Self.scales(source: source, canvas: canvas)
        let next = min(range.upperBound, max(range.lowerBound, scale * k))
        if abs(next - scale * k) > 0.0001 { guides = Guides() }
        return (resized(to: next, about: anchor, source: source, canvas: canvas).limited(source: source, canvas: canvas), guides)
    }
}

/// What shows where no clip covers the video.
struct CanvasBackground: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case color, blur
        var id: String { rawValue }
        var label: String { self == .color ? "Color" : "Blurred Clip" }
    }
    var kind = Kind.color
    var color = "#000000"

    /// How FFmpeg writes the color. A blurred clip has black under it, which shows once the clips end.
    nonisolated var fill: String {
        let hex = color.hasPrefix("#") ? String(color.dropFirst()) : color
        guard kind == .color, hex.count == 6, UInt32(hex, radix: 16) != nil else { return "black" }
        return "0x" + hex
    }

    nonisolated var ciColor: CIColor {
        guard let v = UInt32(fill.dropFirst(2), radix: 16), fill != "black" else { return .black }
        return CIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255)
    }

    /// The same softness on every size of video.
    nonisolated func sigma(_ canvas: VideoShape) -> Double { 40 * canvas.unit }
}

extension Clip {
    /// The placement to draw with. A clip that fills the video needs one only when its background was removed and
    /// there's something of the project's own to show behind it.
    func drawnPlacement(on background: CanvasBackground?) -> ClipPlacement? {
        placement ?? (background != nil && drawnEffects.cutsOut ? .filled : nil)
    }
}

extension LayerClip {
    /// Shows a placed clip's picture just where it was on the main row. The box is the part on the video, so its
    /// handles can be reached, and the crop keeps the rest.
    mutating func take(_ placement: ClipPlacement, source: CGSize, canvas: VideoShape) {
        let r = Render.placedRect(size: source, placement: placement, zoom: nil, canvas: canvas)
        var shown = r.intersection(CGRect(origin: .zero, size: canvas.size))
        guard !shown.isNull, shown.width >= 2, shown.height >= 2 else { return }
        let base = max(shown.width / source.width, shown.height / source.height)
        // A crop scales up to 4 times. A thin sliver would need more, so it keeps the whole picture as its box.
        if r.width / source.width / base > 4 { shown = r }
        box = CGRect(x: shown.minX / canvas.size.width, y: shown.minY / canvas.size.height,
                     width: shown.width / canvas.size.width, height: shown.height / canvas.size.height)
        crop = .none
        guard shown != r else { return }
        crop.scale = max(1, r.width / source.width / base)
        crop.x = (r.midX - shown.midX).rounded()
        crop.y = (r.midY - shown.midY).rounded()
    }

    /// The placement that shows a cropped full-frame overlay the same on the main row. An inset fills the video there,
    /// as a clip does by default.
    func mainPlacement(source: CGSize?, canvas: VideoShape) -> ClipPlacement? {
        guard isFullFrame, rotation == 0, crop != .none, let source else { return nil }
        let r = LayerArt.contentRect(source: source, box: canvas.size, crop: crop)
        let next = ClipPlacement(rect: r, source: source, canvas: canvas)
        return next.isFilled(source: source, canvas: canvas) ? nil : next.limited(source: source, canvas: canvas)
    }
}

// MARK: - Changing it

extension EditorModel {
    /// The main clip in the picture at the playhead.
    var mainClipHere: Int? {
        let now = frameOnScreen, clips = edit.clips
        var start = 0
        for i in clips.indices {
            let stop = start + clips[i].count
            if now < stop { return now >= start ? i : nil }
            start = stop
        }
        return nil
    }

    /// The zoom the preview shows at the playhead. The one being redrawn is left out.
    var zoomOnScreen: Zoom? { edit.zooms.last { $0.first <= frameOnScreen && frameOnScreen < $0.end && $0.id != framingZoom } }

    /// Where a clip is now, following a drag that isn't finished.
    func placement(of clip: Clip) -> ClipPlacement? {
        if let draft = stage.draft, draft.id == clip.id { return draft.placement }
        return clip.placement
    }

    /// Saves a clip's size and place, or nil to fill the video.
    func setPlacement(_ id: UUID, _ placement: ClipPlacement?) {
        guard let i = edit.clips.firstIndex(where: { $0.id == id }), let source = sourceSize(edit.clips[i].file) else { return }
        guard !locked.contains(.video) else { noteInactive(.video); return }
        var next = placement?.settled(source: source, canvas: edit.canvas)
        if next?.isFilled(source: source, canvas: edit.canvas) == true { next = nil }
        guard next != edit.clips[i].placement else { return }
        change { $0.clips[i].placement = next }
        stage.changed(id)
    }

    enum PlacementPreset { case fill, fit, reset }

    /// Fill keeps the part it can of what shows; Reset goes back to the middle.
    func place(_ id: UUID, _ preset: PlacementPreset) {
        guard let clip = edit.clips.first(where: { $0.id == id }), let source = sourceSize(clip.file) else { return }
        switch preset {
        case .fill: setPlacement(id, (clip.placement ?? .filled).resized(to: 1, source: source, canvas: edit.canvas).covering(source: source, canvas: edit.canvas))
        case .fit: setPlacement(id, .fitted(source: source, canvas: edit.canvas))
        case .reset: setPlacement(id, nil)
        }
        if let now = edit.clips.first(where: { $0.id == id }) { AccessibilityNotification.Announcement(placementValue(now)).post() }
    }

    func isPlaced(_ clip: Clip, _ preset: PlacementPreset) -> Bool {
        guard let p = clip.placement, let source = sourceSize(clip.file) else { return preset != .fit }
        switch preset {
        case .fill: return abs(p.scale - 1) < 0.0005 && p.covers(source: source, canvas: edit.canvas)
        case .fit: return p == ClipPlacement.fitted(source: source, canvas: edit.canvas).settled(source: source, canvas: edit.canvas)
        case .reset: return false
        }
    }

    /// Gives every clip on the main row this one's size and place.
    func usePlacementForAll(_ id: UUID) {
        guard !locked.contains(.video) else { noteInactive(.video); return }
        guard let from = edit.clips.first(where: { $0.id == id }) else { return }
        let next = edit.clips.map { clip -> ClipPlacement? in
            guard let p = from.placement, let source = sourceSize(clip.file) else { return from.placement }
            return p.limited(source: source, canvas: edit.canvas)
        }
        if next != edit.clips.map(\.placement) {
            change { edit in for i in edit.clips.indices { edit.clips[i].placement = next[i] } }
        }
        status = "Position used for all \(edit.clips.count) clips."
        AccessibilityNotification.Announcement(status).post()
    }

    var sharesPlacement: Bool { Set(edit.clips.map { "\($0.placement.map { "\($0.scale) \($0.x) \($0.y)" } ?? "")" }).count < 2 }

    func nudgeClip(_ id: UUID, dx: CGFloat, dy: CGFloat) {
        guard !inactive(.video) else { noteInactive(.video); return }
        guard let clip = edit.clips.first(where: { $0.id == id }) else { return }
        var p = clip.placement ?? .filled
        p.x += dx / edit.canvas.size.width
        p.y += dy / edit.canvas.size.height
        setPlacement(id, p)
    }

    /// Larger or smaller, for VoiceOver.
    func scaleClip(_ id: UUID, by step: Double) {
        guard !inactive(.video) else { noteInactive(.video); return }
        guard let clip = edit.clips.first(where: { $0.id == id }), let source = sourceSize(clip.file) else { return }
        let now = clip.placement ?? .filled, range = ClipPlacement.scales(source: source, canvas: edit.canvas)
        setPlacement(id, now.resized(to: min(range.upperBound, max(range.lowerBound, now.scale + step)), source: source, canvas: edit.canvas))
    }

    /// Selects a clip in the preview and gives it the arrow keys, moving the playhead to it if it isn't showing.
    func moveClipInPreview(_ id: UUID) {
        guard let i = edit.clips.firstIndex(where: { $0.id == id }) else { return }
        guard !inactive(.video) else { noteInactive(.video); return }
        player.pause()
        tool = .select
        if viewMode == .steps { viewMode = .timeline }
        if mainClipHere != i { seek(edit.start(of: i)) }
        setSelection(.clip(id), extra: [])
        focusPreview += 1
        AccessibilityNotification.Announcement("Clip \(i + 1) selected. The arrow keys move it.").post()
    }

    /// A clip's size and place in words: "37 percent, 0 across, 656 down".
    func placementValue(_ clip: Clip) -> String {
        guard let source = sourceSize(clip.file) else { return "" }
        guard let p = placement(of: clip) else { return "Fills the video" }
        let r = p.rect(source: source, canvas: edit.canvas)
        return "\(Int((p.scale * 100).rounded())) percent, \(Int(r.minX.rounded())) across, \(Int(r.minY.rounded())) down"
            + (p.covers(source: source, canvas: edit.canvas) ? "" : ", background shows")
    }

    /// Black is what a project has without one, so that's what's saved.
    func setBackground(_ background: CanvasBackground, undoable: Bool = true) {
        let next = background == CanvasBackground() ? nil : background
        guard next != edit.background else { return }
        if undoable { checkpoint() }
        edit.background = next
    }
}

// MARK: - Inspector and menus

/// A clip's size and place on the video.
struct PositionSection: View {
    @ObservedObject var model: EditorModel
    let clip: Clip
    let source: CGSize

    var body: some View {
        let canvas = model.edit.canvas
        let now = clip.placement ?? .filled
        let rect = now.rect(source: source, canvas: canvas)
        let scales = ClipPlacement.scales(source: source, canvas: canvas)
        let state: Int = model.isPlaced(clip, .fill) ? 0 : model.isPlaced(clip, .fit) ? 1 : 2
        InspectorSection("Position") {
            Picker("Position", selection: Binding(get: { state }, set: { model.place(clip.id, $0 == 1 ? .fit : .fill) })) {
                Text("Fill").tag(0)
                Text("Fit").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Fill or fit the video")
            .accessibilityValue(state == 0 ? "Fill" : state == 1 ? "Fit" : "Custom")
            .help("Fill leaves nothing empty and may crop the clip. Fit shows all of it.")
            .arrowsCycle(state, through: [0, 1]) { model.place(clip.id, $0 == 1 ? .fit : .fill) }
            HStack(spacing: 8) {
                NumberField(label: "Size", value: now.scale * 100, range: (scales.lowerBound * 100).rounded(.up)...scales.upperBound * 100, unit: "percent") { v in
                    guard v != (now.scale * 100).rounded() else { return }
                    model.setPlacement(clip.id, now.resized(to: v / 100, source: source, canvas: canvas))
                }
                Text("%").foregroundStyle(.secondary).accessibilityHidden(true)
                Button("Reset") { model.place(clip.id, .reset) }
                    .disabled(clip.placement == nil)
                    .accessibilityLabel("Reset position")
                    .help("Fills the video again, centred")
            }
            HStack(spacing: 8) {
                NumberField(label: "X", value: rect.minX, range: Self.whole(ClipPlacement.reach(rect.width, in: canvas.size.width))) { v in
                    move(dx: v - rect.minX.rounded(), dy: 0)
                }
                NumberField(label: "Y", value: rect.minY, range: Self.whole(ClipPlacement.reach(rect.height, in: canvas.size.height))) { v in
                    move(dx: 0, dy: v - rect.minY.rounded())
                }
            }
            Button("Use for All Clips") { model.usePlacementForAll(clip.id) }
                .disabled(model.edit.clips.count < 2 || model.sharesPlacement)
                .help("Gives every clip on the main row this size and position")
            Text("100% fills the video. Click the clip in the preview to select it, then drag to move it, or drag a corner to resize it (⌥ from the centre, ⌘ without snapping). To pan during a clip, split it and place each piece.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !now.covers(source: source, canvas: canvas) || clip.drawnEffects.cutsOut { BackgroundControls(model: model) }
        }
    }

    private static func whole(_ range: ClosedRange<CGFloat>) -> ClosedRange<Double> {
        let low = range.lowerBound.rounded(.up)
        return low...max(low, range.upperBound.rounded(.down))
    }

    private func move(dx: CGFloat, dy: CGFloat) {
        guard dx != 0 || dy != 0 else { return }
        model.nudgeClip(clip.id, dx: dx, dy: dy)
    }
}

/// The project's background, wherever no clip covers the video.
struct BackgroundControls: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let now = model.edit.background ?? CanvasBackground()
        let set = { (kind: CanvasBackground.Kind) in
            var next = now
            next.kind = kind
            model.setBackground(next)
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("Project background").foregroundStyle(.secondary).accessibilityHidden(true)
            Picker("Project background", selection: Binding(get: { now.kind }, set: set)) {
                ForEach(CanvasBackground.Kind.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Project background")
            .arrowsCycle(now.kind, through: CanvasBackground.Kind.allCases, set: set)
            .help("What shows where a clip doesn’t cover the video, for the whole project")
            if now.kind == .color {
                ColorSwatchPicker(label: "Project background color", hex: now.color, begin: model.checkpoint) { hex in
                    var next = now
                    next.color = hex
                    model.setBackground(next, undoable: false)
                }
            }
        }
    }
}

/// Size and position in a clip's menus.
struct PositionMenu: View {
    @ObservedObject var model: EditorModel
    let id: UUID
    var title = "Position"

    var body: some View {
        Menu(title) {
            if let clip = model.edit.clips.first(where: { $0.id == id }) {
                Toggle("Fill Video", isOn: Binding(get: { model.isPlaced(clip, .fill) }, set: { _ in model.place(id, .fill) }))
                Toggle("Fit in Video", isOn: Binding(get: { model.isPlaced(clip, .fit) }, set: { _ in model.place(id, .fit) }))
                Button("Reset Position") { model.place(id, .reset) }.disabled(clip.placement == nil)
                Divider()
                Button("Move in Preview") { model.moveClipInPreview(id) }
                Button("Use Position for All Clips") { model.usePlacementForAll(id) }
                    .disabled(model.edit.clips.count < 2 || model.sharesPlacement)
            }
        }
    }
}
