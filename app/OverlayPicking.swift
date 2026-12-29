import AppKit
import CoreImage
import SwiftUI

// Picking overlays in the preview: which one a point is on, what they're called, and crop mode.

// MARK: - The visible part of a cut-out

/// Where each overlay with its background removed is solid, for the frames the preview drew last. The compositor
/// fills it from the picture it has just made, so picking needs no segmentation of its own. Kept as shares of the
/// upright source picture, so moving, cropping or turning the overlay doesn't make it stale.
final class CutoutShapes: @unchecked Sendable {
    struct Shape: Sendable {
        let width: Int, height: Int
        /// 0 (see-through) to 255 (solid), rows from the top.
        let alpha: [UInt8]

        /// Whether anything at least half solid is within `reach` (shares of the picture) of a point.
        func solid(at p: CGPoint, reach: CGSize) -> Bool {
            let x = p.x * CGFloat(width), y = p.y * CGFloat(height)
            // Half a cell's diagonal more, so a point always meets the cell it's in, corners included.
            let rx = reach.width * CGFloat(width) + 0.75, ry = reach.height * CGFloat(height) + 0.75
            let x0 = max(0, Int((x - rx).rounded(.down))), x1 = min(width - 1, Int((x + rx).rounded(.down)))
            let y0 = max(0, Int((y - ry).rounded(.down))), y1 = min(height - 1, Int((y + ry).rounded(.down)))
            guard x0 <= x1, y0 <= y1 else { return false }
            for row in y0...y1 {
                for column in x0...x1 where alpha[row * width + column] >= 128 {
                    let dx = (CGFloat(column) + 0.5 - x) / rx, dy = (CGFloat(row) + 0.5 - y) / ry
                    if dx * dx + dy * dy <= 1 { return true }
                }
            }
            return false
        }
    }

    private let lock = NSLock()
    private var frames: [Int: [UUID: Shape]] = [:]
    private var order: [Int] = []
    /// The shapes from before the edit was rebuilt, used until this one has some.
    private var older: CutoutShapes?
    private static let kept = 40

    init(after older: CutoutShapes? = nil) {
        self.older = older?.latest()
    }

    /// This one without what came before it, or, if nothing was drawn for it, the one before.
    private func latest() -> CutoutShapes? {
        lock.withLock {
            guard frames.isEmpty else { older = nil; return self }
            return older
        }
    }

    func put(_ shapes: [UUID: Shape], frame: Int) {
        lock.withLock {
            if frames[frame] == nil { order.append(frame) }
            frames[frame] = shapes
            while order.count > Self.kept { frames[order.removeFirst()] = nil }
        }
    }

    /// The overlay's shape at a frame, or at the nearest one drawn.
    func shape(_ id: UUID, frame: Int) -> Shape? {
        let (found, older) = lock.withLock { () -> (Shape?, CutoutShapes?) in
            if let exact = frames[frame]?[id] { return (exact, nil) }
            let near = frames.filter { $0.value[id] != nil }.min { abs($0.key - frame) < abs($1.key - frame) }
            return (near?.value[id], self.older)
        }
        return found ?? older?.shape(id, frame: frame)
    }

    /// Draws a cut-out small and keeps how solid it is.
    static func read(_ upright: CIImage, size: CGSize, context: CIContext) -> Shape? {
        guard size.width >= 1, size.height >= 1 else { return nil }
        let k = min(1, 192 / max(size.width, size.height))
        let w = max(1, Int((size.width * k).rounded())), h = max(1, Int((size.height * k).rounded()))
        let small = upright.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / size.width, y: CGFloat(h) / size.height))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        context.render(small, toBitmap: &pixels, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return Shape(width: w, height: h, alpha: stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] })
    }
}

// MARK: - What a point is on

enum OverlayPick {
    /// Whether a point (output pixels from the top left) is on something the overlay draws: inside its box as
    /// turned, inside its mask's shape, and, with the background removed, on the person or within `slack` pixels.
    static func hits(_ layer: LayerClip, at p: CGPoint, canvas: VideoShape, source: CGSize?, shape: CutoutShapes.Shape?,
                     slack: CGFloat) -> Bool {
        let box = Render.pixelBox(layer.box, canvas: canvas)
        let a = layer.rotation * .pi / 180
        let dx = p.x - box.midX, dy = p.y - box.midY
        let local = CGPoint(x: dx * cos(a) + dy * sin(a) + box.width / 2, y: -dx * sin(a) + dy * cos(a) + box.height / 2)
        // The same outline `LayerArt.mask` fills; a soft edge is half gone there.
        let f = max(0, layer.feather)
        let bounds = CGRect(origin: .zero, size: box.size)
        let edge = bounds.insetBy(dx: min(f / 2, box.width / 4), dy: min(f / 2, box.height / 4))
        guard LayerArt.path(layer.mask, in: edge, radius: max(0, layer.cornerRadius - f / 2)).contains(local) else { return false }
        // Without a cut-out the whole box is drawn (Fit's bars are black). A cut-out nobody has drawn yet counts as solid.
        guard layer.drawnEffects.cutsOut, let shape, let source else { return true }
        if layer.borderWidth > 0 {
            let inner = bounds.insetBy(dx: layer.borderWidth, dy: layer.borderWidth)
            if inner.isEmpty || !LayerArt.path(layer.mask, in: inner, radius: max(0, layer.cornerRadius - layer.borderWidth)).contains(local) { return true }
        }
        let content = LayerArt.contentRect(source: source, box: box.size, crop: layer.crop)
        return shape.solid(at: CGPoint(x: (local.x - content.minX) / content.width, y: (local.y - content.minY) / content.height),
                           reach: CGSize(width: slack / content.width, height: slack / content.height))
    }

    /// The topmost overlay at a point: one that's right under it first, then one that's near.
    static func top(at p: CGPoint, layers: [LayerClip], canvas: VideoShape, slack: CGFloat,
                    source: (LayerClip) -> CGSize?, shape: (LayerClip) -> CutoutShapes.Shape?) -> UUID? {
        for reach in [0, slack] {
            if let hit = layers.first(where: { hits($0, at: p, canvas: canvas, source: source($0), shape: shape($0), slack: reach) }) {
                return hit.id
            }
        }
        return nil
    }
}

// MARK: - Names, selection and crop mode

extension EditorModel {
    /// Overlays are numbered by when they start. The preview, timeline, inspector and VoiceOver all use this.
    var overlayNumbers: [UUID: Int] {
        Dictionary(uniqueKeysWithValues: edit.layers.sorted { $0.start < $1.start }.enumerated().map { ($1.id, $0 + 1) })
    }
    func overlayName(_ id: UUID) -> String { "Overlay \(overlayNumbers[id] ?? 1)" }

    /// The frame on screen. At the very end the player holds the last one.
    var frameOnScreen: Int { min(frame, max(0, edit.count - 1)) }
    func isOnScreen(_ layer: LayerClip) -> Bool { layer.start <= frameOnScreen && frameOnScreen < layer.stop }

    /// The overlays at the playhead, topmost first.
    var overlaysHere: [LayerClip] {
        let now = frameOnScreen, layers = edit.layers
        let here = layers.indices.filter { layers[$0].start <= now && now < layers[$0].stop }.map { layers[$0] }
        // Rows are worked out from every overlay, so only when there's an order to find.
        guard here.count > 1 else { return here }
        let rows = LayerClip.rows(layers).row
        return here.sorted { (rows[$0.id] ?? 0, $0.start) < (rows[$1.id] ?? 0, $1.start) }.reversed()
    }

    /// The overlay a click at `p` (output pixels) picks.
    func overlay(at p: CGPoint, slack: CGFloat) -> UUID? {
        OverlayPick.top(at: p, layers: overlaysHere, canvas: edit.canvas, slack: slack, source: { sourceSize($0.file) },
                        shape: { $0.drawnEffects.cutsOut ? cutouts.shape($0.id, frame: frameOnScreen) : nil })
    }

    func announceSelection(_ id: UUID) {
        guard let layer = edit.layers.first(where: { $0.id == id }) else { return }
        let where_ = isOnScreen(layer) ? "" : ", not on screen at the playhead"
        AccessibilityNotification.Announcement("\(overlayName(id)) selected\(where_)").post()
    }

    /// Whether the arrow keys move something in the preview now. What isn't in the picture isn't moved: the keys
    /// step the playhead as usual.
    var previewTakesArrows: Bool {
        guard arrowsMove, viewMode != .steps else { return false }
        if let i = selectedLayer { return isOnScreen(edit.layers[i]) }
        if case .clip(let id) = selection, let i = mainClipHere { return edit.clips[i].id == id && !inactive(.video) }
        if case .text(let id) = selection, !locked.contains(.text) {
            return edit.texts.contains { $0.id == id && $0.first <= frame && frame < $0.end }
        }
        return false
    }

    /// The keyboard's way to pick in the preview: the topmost overlay at the playhead, then the one under it, and round again.
    func selectNextOverlayHere() {
        if inactive(.video) { noteInactive(.video); return }
        let here = overlaysHere.map(\.id)
        guard !here.isEmpty else {
            status = "No overlay is on screen here."
            AccessibilityNotification.Announcement(status).post()
            return
        }
        var next = 0
        if case .layer(let id) = selection, let i = here.firstIndex(of: id) { next = (i + 1) % here.count }
        tool = .select
        setSelection(.layer(here[next]), extra: [])
        focusPreview += 1
        announceSelection(here[next])
    }

    /// Moves the playhead to the nearest moment the overlay is on screen.
    func goToOverlay(_ id: UUID) {
        guard let layer = edit.layers.first(where: { $0.id == id }), !isOnScreen(layer) else { return }
        player.pause()
        seek(frame < layer.start ? layer.start : layer.stop - 1)
        AccessibilityNotification.Announcement("Playhead moved to \(overlayName(id))").post()
    }

    // MARK: Crop mode

    func toggleCrop(_ id: UUID) { croppingLayer == id ? endCrop() : startCrop(id) }

    func startCrop(_ id: UUID) {
        guard let layer = edit.layers.first(where: { $0.id == id }) else { return }
        if inactive(.video) { noteInactive(.video); return }
        endCrop()
        player.pause()
        tool = .select
        setSelection(.layer(id), extra: [])
        goToOverlay(id)
        cropBefore = layer.crop
        croppingLayer = id
        focusPreview += 1
        AccessibilityNotification.Announcement("Cropping \(overlayName(id)). The arrow keys move the video. Return when done, Escape to cancel.").post()
    }

    /// Leaves crop mode. Cancelling puts back the crop from before it, as a step you can undo.
    func endCrop(cancel: Bool = false) {
        guard let id = croppingLayer else { return }
        let before = cropBefore
        // Cleared first: changing the edit below checks crop mode again.
        croppingLayer = nil
        cropBefore = nil
        if cancel, let before, let i = edit.layers.firstIndex(where: { $0.id == id }), edit.layers[i].crop != before {
            change { $0.layers[i].crop = before }
        }
        focusPreview += 1
        AccessibilityNotification.Announcement(cancel ? "Crop cancelled" : "Finished cropping").post()
    }

    /// Crop mode is over once its overlay isn't selected or on screen, another tool is picked, or the track is locked.
    func endCropIfAway() {
        guard let id = croppingLayer else { return }
        if selection == .layer(id), tool == .select, viewMode != .steps, !inactive(.video),
           let layer = edit.layers.first(where: { $0.id == id }), isOnScreen(layer) { return }
        endCrop()
    }

    // MARK: Crop and box

    /// Changes a crop. In Fill the picture always covers the box; in Fit its centre stays in the box.
    func setCrop(_ index: Int, _ body: (inout ContentCrop) -> Void) {
        guard edit.layers.indices.contains(index) else { return }
        var crop = edit.layers[index].crop
        body(&crop)
        crop = limited(crop, for: edit.layers[index])
        guard crop != edit.layers[index].crop else { return }
        change { $0.layers[index].crop = crop }
    }

    func limited(_ crop: ContentCrop, for layer: LayerClip) -> ContentCrop {
        guard let source = sourceSize(layer.file) else { return crop }
        return LayerArt.limited(crop, source: source, box: Render.pixelBox(layer.box, canvas: edit.canvas).size)
    }

    /// The crop that shows the same part of the picture in a box of another size.
    func crop(of layer: LayerClip, in box: CGRect) -> ContentCrop {
        guard let source = sourceSize(layer.file) else { return layer.crop }
        return LayerArt.crop(layer.crop, source: source, from: Render.pixelBox(layer.box, canvas: edit.canvas).size,
                             to: Render.pixelBox(box, canvas: edit.canvas).size)
    }

    func setLayerBox(_ index: Int, _ box: CGRect) {
        guard edit.layers.indices.contains(index) else { return }
        let crop = crop(of: edit.layers[index], in: box)
        change {
            $0.layers[index].box = box
            $0.layers[index].crop = crop
        }
    }

    // MARK: Camera takes

    /// Puts a camera take where a new one lands: small, at the corner chosen in Settings.
    func placeInCorner(_ index: Int) {
        guard edit.layers.indices.contains(index) else { return }
        let source = sourceSize(edit.layers[index].file), canvas = edit.canvas
        change { PresenterStyle.current.place(&$0.layers[index], source: source, canvas: canvas) }
    }
}

extension LayerArt {
    /// Keeps a crop in bounds: in Fill the picture covers the whole box, in Fit its centre stays in the box.
    nonisolated static func limited(_ crop: ContentCrop, source: CGSize, box: CGSize) -> ContentCrop {
        var c = crop
        c.scale = min(4, max(crop.fill ? 1 : 0.25, crop.scale))
        c.x = 0; c.y = 0
        let content = contentRect(source: source, box: box, crop: c)
        let mx = crop.fill ? max(0, -content.minX) : box.width / 2, my = crop.fill ? max(0, -content.minY) : box.height / 2
        c.x = min(mx, max(-mx, crop.x))
        c.y = min(my, max(-my, crop.y))
        return c
    }

    /// The same view of the picture in a box of another size. A crop already out of bounds (saved before there
    /// were any) is left as it is.
    nonisolated static func crop(_ crop: ContentCrop, source: CGSize, from old: CGSize, to new: CGSize) -> ContentCrop {
        guard old != new, crop.x != 0 || crop.y != 0, limited(crop, source: source, box: old) == crop else { return crop }
        var plain = crop
        plain.x = 0; plain.y = 0
        let k = contentRect(source: source, box: new, crop: plain).width / contentRect(source: source, box: old, crop: plain).width
        var next = crop
        next.x = (crop.x * k).rounded(); next.y = (crop.y * k).rounded()
        return limited(next, source: source, box: new)
    }
}
