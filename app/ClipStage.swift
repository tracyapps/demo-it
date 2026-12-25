import AppKit
import AVFoundation
import CoreImage
import SwiftUI

// Moving and resizing a main-row clip in the preview. While it moves, the frame on screen is drawn again from the
// source pictures the preview already has, so nothing is rebuilt until the drag ends.

// MARK: - The frame on screen

/// The source pictures behind the frame the preview drew last. The compositor fills it.
final class LiveFrame: @unchecked Sendable {
    final class Shot: @unchecked Sendable {
        let layers: [LayerSpec]
        let background: CanvasBackground?
        let size: CGSize
        let time: Double
        let buffers: [CMPersistentTrackID: CVPixelBuffer]
        /// The frame as drawn. Its color tags go on the live ones, so they look the same on screen.
        let output: CVPixelBuffer
        var frame: Int { Int((time * Double(frameRate)).rounded()) }

        init(layers: [LayerSpec], background: CanvasBackground?, size: CGSize, time: Double, buffers: [CMPersistentTrackID: CVPixelBuffer], output: CVPixelBuffer) {
            self.layers = layers
            self.background = background
            self.size = size
            self.time = time
            self.buffers = buffers
            self.output = output
        }
    }

    private let lock = NSLock()
    /// The last one drawn, and the last one for the frame the player was sent to: it draws a few frames ahead.
    private var latest: Shot?
    private var asked: Shot?
    private var wanted = -1

    func put(_ shot: Shot) {
        lock.withLock {
            latest = shot
            if shot.frame == wanted { asked = shot }
        }
    }

    func want(_ frame: Int) {
        lock.withLock {
            wanted = frame
            if asked?.frame != frame { asked = latest?.frame == frame ? latest : nil }
        }
    }

    func shot(at frame: Int) -> Shot? {
        lock.withLock { [asked, latest].compactMap { $0 }.min { abs($0.frame - frame) < abs($1.frame - frame) } }
    }

    var hasDrawn: Bool { lock.withLock { latest != nil } }
}

/// Draws one frame again and again with its main clip somewhere else. Only the newest place asked for is drawn, so a
/// slow Mac shows fewer steps rather than falling behind.
final class LiveRenderer: @unchecked Sendable {
    struct Picture: @unchecked Sendable { let buffer: CVPixelBuffer }
    struct Whole: @unchecked Sendable { let image: CGImage }

    private let queue = DispatchQueue(label: "demo-it.live", qos: .userInteractive)
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private let engine = EffectEngine(quality: .preview)
    private let lock = NSLock()
    private var next: (placement: ClipPlacement?, done: @MainActor @Sendable (Picture) -> Void)?
    private var busy = false
    /// Everything below is only touched on the queue.
    private var layers: [LayerSpec] = []
    private var buffers: [CMPersistentTrackID: CVPixelBuffer] = [:]
    private var shot: LiveFrame.Shot?
    private var pool: CVPixelBufferPool?
    /// How long each picture took to draw, for tests.
    private(set) var times: [Double] = []

    /// Takes a frame's pictures, with their effects drawn once, and hands back the main clip's whole picture.
    func prepare(_ shot: LiveFrame.Shot, whole: @escaping @MainActor @Sendable (Whole?) -> Void) {
        queue.async { [self] in
            self.shot = shot
            pool = nil
            buffers = shot.buffers
            times = []
            layers = shot.layers.map { layer in
                guard !layer.effects.isEmpty, let buffer = shot.buffers[layer.trackID], let made = Self.buffer(layer.uprightSize) else { return layer }
                let upright = engine.apply(layer.effects, to: EffectEngine.upright(buffer, upright: layer.upright, size: layer.uprightSize), key: layer.effectKey)
                let bounds = CGRect(origin: .zero, size: layer.uprightSize)
                context.render(CIImage(color: .clear).cropped(to: bounds), to: made)
                context.render(upright, to: made, bounds: bounds, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                buffers[layer.trackID] = made
                var plain = layer
                plain.effects = []
                plain.baked = layer.effects.cutsOut
                plain.transform = layer.upright.inverted().concatenating(layer.transform)
                plain.upright = .identity
                if let f = layer.frame {
                    plain.frame = MainFrame(size: f.uprightSize, orientation: .identity, placement: f.placement, zoom: f.zoom, canvas: f.canvas, background: f.background)
                }
                return plain
            }
            var image: CGImage?
            if let main = layers.first(where: { $0.frame != nil }), let buffer = buffers[main.trackID] {
                let k = min(1, 1600 / max(main.uprightSize.width, main.uprightSize.height))
                let size = CGSize(width: (main.uprightSize.width * k).rounded(), height: (main.uprightSize.height * k).rounded())
                let picture = LayerCompositor.picture(buffer, layer: main, engine: nil)
                    .placed(main.upright.concatenating(CGAffineTransform(scaleX: k, y: k)), height: size.height)
                image = context.createCGImage(picture, from: CGRect(origin: .zero, size: size), format: .BGRA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            }
            let made = image.map(Whole.init)
            DispatchQueue.main.async { MainActor.assumeIsolated { whole(made) } }
        }
    }

    func show(_ placement: ClipPlacement?, done: @escaping @MainActor @Sendable (Picture) -> Void) {
        let start = lock.withLock { () -> Bool in
            next = (placement, done)
            defer { busy = true }
            return !busy
        }
        if start { queue.async { self.draw() } }
    }

    /// Lets go of the pictures.
    func clear() {
        queue.async { [self] in shot = nil; layers = []; buffers = [:]; pool = nil }
    }

    private func draw() {
        let now = lock.withLock { () -> (placement: ClipPlacement?, done: @MainActor @Sendable (Picture) -> Void)? in
            defer { next = nil }
            if next == nil { busy = false }
            return next
        }
        guard let now else { return }
        defer { queue.async { self.draw() } }
        guard let shot, let target = output(shot) else { return }
        let started = CACurrentMediaTime()
        let moved = layers.map { layer -> LayerSpec in
            guard var frame = layer.frame else { return layer }
            var next = layer
            // As in `Clip.drawnPlacement`: with no background of its own, a cut-out needs a place to show what's behind it.
            frame.placement = now.placement ?? (layer.baked && frame.background != nil ? .filled : nil)
            next.frame = frame
            next.transform = frame.transform
            return next
        }
        let image = LayerCompositor.compose(moved, background: shot.background, size: shot.size, time: shot.time) { self.buffers[$0] }
        context.render(image, to: target, bounds: CGRect(origin: .zero, size: shot.size), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        times.append(CACurrentMediaTime() - started)
        let picture = Picture(buffer: target), done = now.done
        DispatchQueue.main.async { MainActor.assumeIsolated { done(picture) } }
    }

    private func output(_ shot: LiveFrame.Shot) -> CVPixelBuffer? {
        if pool == nil {
            CVPixelBufferPoolCreate(nil, nil, Self.attributes(shot.size) as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        if let made { CVBufferPropagateAttachments(shot.output, made) }
        return made
    }

    private static func attributes(_ size: CGSize) -> [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Int(size.width),
         kCVPixelBufferHeightKey as String: Int(size.height), kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }

    private static func buffer(_ size: CGSize) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attributes(size) as CFDictionary, &made)
        // Drawn in sRGB below, so it's read back as that.
        if let made { CVBufferSetAttachment(made, kCVImageBufferCGColorSpaceKey, CGColorSpace(name: CGColorSpace.sRGB)!, .shouldPropagate) }
        return made
    }
}

// MARK: - The drag

/// A main clip being moved or resized in the preview. Its own object, so a drag doesn't redraw the whole editor.
@MainActor
final class ClipStage: ObservableObject {
    struct Draft: Equatable { let id: UUID; var placement: ClipPlacement }
    /// Where the clip is while it's dragged. Saved when the drag ends.
    @Published private(set) var draft: Draft?
    /// The live picture covers the player's.
    @Published private(set) var showing = false
    /// The clip's whole picture, for the parts outside the video.
    @Published private(set) var whole: CGImage?
    @Published private(set) var guides = ClipPlacement.Guides()
    /// The clip whose outside parts show: while it's dragged, and until the preview has caught up.
    @Published private(set) var moving: UUID?

    weak var model: EditorModel?
    let surface = AVSampleBufferDisplayLayer()
    let renderer = LiveRenderer()
    private var start: ClipPlacement?
    private var shot: LiveFrame.Shot?
    /// Counts what was asked for, so a picture from an earlier drag isn't shown.
    private var turn = 0
    private var settling: Task<Void, Never>?

    init() { surface.videoGravity = .resizeAspect }

    private func begin(_ clip: Clip) {
        guard let model else { return }
        settling?.cancel()
        settling = nil
        moving = clip.id
        // The pictures from the last move still do when nothing else has been drawn since.
        guard let now = model.live.shot(at: model.frameOnScreen), let first = model.mainClipHere.map({ model.edit.start(of: $0) }),
              now.frame >= first, now.frame < first + clip.count, now.layers.contains(where: { $0.frame != nil }) else {
            // Nothing drawn for this clip yet: the outline still follows.
            shot = nil
            whole = nil
            showing = false
            turn += 1
            return
        }
        guard now !== shot else { return }
        shot = now
        turn += 1
        let mine = turn
        renderer.prepare(now) { [weak self] picture in
            if self?.turn == mine { self?.whole = picture?.image }
        }
    }

    private func draw(_ placement: ClipPlacement?) {
        guard shot != nil else { return }
        let mine = turn
        renderer.show(placement) { [weak self] picture in
            guard let self, turn == mine, moving != nil else { return }
            show(picture.buffer)
            if !showing { showing = true }
        }
    }

    private func show(_ buffer: CVPixelBuffer) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            list.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        if surface.sampleBufferRenderer.status == .failed { surface.sampleBufferRenderer.flush() }
        surface.sampleBufferRenderer.enqueue(sample)
    }

    /// One step of a drag. `body` works out the new placement from where the clip was when the drag began.
    func drag(_ clip: Clip, _ body: (ClipPlacement, CGSize, VideoShape) -> (placement: ClipPlacement, guides: ClipPlacement.Guides)) {
        guard let model, !model.inactive(.video), let source = model.sourceSize(clip.file) else { return }
        if start == nil {
            model.player.pause()
            start = clip.placement ?? .filled
            begin(clip)
        }
        guard let start else { return }
        let next = body(start, source, model.edit.canvas)
        if next.guides != guides { guides = next.guides }
        guard draft?.placement != next.placement else { return }
        draft = Draft(id: clip.id, placement: next.placement)
        draw(next.placement)
    }

    /// The drag ended: saves it, once.
    func commit() {
        let last = draft
        start = nil
        guides = ClipPlacement.Guides()
        draft = nil
        guard let last, let model else { finish(); return }
        let before = model.edit.clips.first { $0.id == last.id }?.placement
        model.setPlacement(last.id, last.placement)
        // Back where it was: nothing will be rebuilt.
        if model.edit.clips.first(where: { $0.id == last.id })?.placement == before { finish() }
    }

    /// A clip's placement was saved. Shows it at once, and keeps showing it until the preview has been rebuilt.
    func changed(_ id: UUID) {
        guard let model, model.player.rate == 0, let i = model.mainClipHere, model.edit.clips[i].id == id else { finish(); return }
        if moving != id || shot == nil { begin(model.edit.clips[i]) }
        draw(model.edit.clips[i].placement)
        settling?.cancel()
        let from = model.live, frame = model.frame
        settling = Task { [weak self] in
            // Up to 5 seconds, for a preview that never comes.
            for _ in 0..<300 {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, let self, let model = self.model else { return }
                if model.frame != frame || model.player.rate != 0 { break }
                if model.live !== from, model.live.hasDrawn {
                    // It's drawn; give it a moment to be on screen.
                    try? await Task.sleep(for: .milliseconds(80))
                    break
                }
            }
            if !Task.isCancelled { self?.finish() }
        }
    }

    private func finish() {
        settling?.cancel()
        settling = nil
        turn += 1
        moving = nil
        showing = false
        whole = nil
        shot = nil
        renderer.clear()
    }
}

// MARK: - In the preview

/// The live picture, over the player's while a clip moves.
struct LiveSurface: NSViewRepresentable {
    let stage: ClipStage

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = stage.surface
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// Turns the video's own pixels into the preview's points, through the zoom at the playhead.
@MainActor
struct StageMap {
    let source: CGSize
    let canvas: VideoShape
    let zoom: Zoom?
    /// Points for one output pixel.
    let k: CGFloat

    init?(_ model: EditorModel, clip: Clip, size: CGSize) {
        guard let source = model.sourceSize(clip.file), source.width > 0, source.height > 0 else { return nil }
        self.source = source
        canvas = model.edit.canvas
        zoom = model.zoomOnScreen
        k = size.width / model.edit.canvas.size.width
    }

    private var on: (scale: CGFloat, x: CGFloat, y: CGFloat) { Render.zoomFraming(zoom, canvas: canvas) ?? (1, 0, 0) }

    /// The whole recording in the preview's points.
    func rect(_ placement: ClipPlacement?) -> CGRect {
        let f = Render.framing(size: source, placement: placement, zoom: zoom, canvas: canvas)
        return CGRect(x: f.x * k, y: f.y * k, width: source.width * f.scale * k, height: source.height * f.scale * k)
    }
    /// A distance in the preview, in output pixels before the zoom.
    func pixels(_ t: CGSize) -> CGSize { CGSize(width: t.width / k / on.scale, height: t.height / k / on.scale) }
    func pixels(_ points: CGFloat) -> CGFloat { points / k / on.scale }
    func x(_ line: CGFloat) -> CGFloat { (line * on.scale + on.x) * k }
    func y(_ line: CGFloat) -> CGFloat { (line * on.scale + on.y) * k }
}

/// The parts of a moving clip outside the video, dimmed, in the space around the picture.
struct ClipOutside: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var stage: ClipStage
    let size: CGSize
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let id = stage.moving, let clip = model.edit.clips.first(where: { $0.id == id }), let map = StageMap(model, clip: clip, size: size) {
                let rect = map.rect(model.placement(of: clip))
                ZStack {
                    if let whole = stage.whole {
                        Image(decorative: whole, scale: 1).resizable().interpolation(.medium).opacity(contrast == .increased ? 0.3 : 0.45)
                    }
                    Rectangle().strokeBorder(.black.opacity(0.7), lineWidth: 2.5)
                    Rectangle().strokeBorder(.white, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                }
                .frame(width: max(1, rect.width), height: max(1, rect.height))
                .position(x: rect.midX, y: rect.midY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A selected main clip's outline, name and corner handles, and the lines it snaps to.
struct ClipBox: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var stage: ClipStage
    let index: Int
    let size: CGSize
    let onHandle: (Bool) -> Void
    let takeKeys: () -> Void

    var body: some View {
        if model.edit.clips.indices.contains(index), let map = StageMap(model, clip: model.edit.clips[index], size: size) {
            let clip = model.edit.clips[index]
            let rect = map.rect(model.placement(of: clip))
            let picture = CGRect(origin: .zero, size: size)
            // The part in the picture is outlined, so a clip bigger than the video still shows that it's selected.
            let shown = rect.intersection(picture)
            OverlayOutline(rect: shown.isNull ? .zero : shown, rotation: 0, size: size, name: "Clip \(index + 1)",
                           symbol: model.inactive(.video) ? "lock.fill" : "film", selected: true)
            if !model.inactive(.video) { handles(clip, rect: rect, map: map) }
            guides(map)
        }
    }

    private func handles(_ clip: Clip, rect: CGRect, map: StageMap) -> some View {
        let centres = Self.corners(rect, in: size)
        return ForEach([0, 2, 4, 6], id: \.self) { n in
            let h = PreviewSurface.handles[n]
            Rectangle()
                .fill(.white)
                .overlay(Rectangle().strokeBorder(.black, lineWidth: 1.5))
                .frame(width: 10, height: 10)
                .frame(width: PreviewSurface.grab, height: PreviewSurface.grab)
                .contentShape(Rectangle())
                .onHover(perform: onHandle)
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("previewFrame"))
                    .onChanged { value in
                        let flags = NSEvent.modifierFlags
                        stage.drag(clip) { start, source, canvas in
                            start.resized(corner: h.x, h.y, by: map.pixels(value.translation), fromCentre: flags.contains(.option),
                                          snap: flags.contains(.command) ? 0 : map.pixels(8), source: source, canvas: canvas)
                        }
                    }
                    .onEnded { _ in stage.commit(); onHandle(false); takeKeys() })
                .pointerStyle(.frameResize(position: PreviewSurface.position(h.x, h.y)))
                .help("Drag to resize. ⌥ resizes from the centre, ⌘ doesn’t snap.")
                .accessibilityHidden(true)
                .position(centres[n] ?? .zero)
        }
    }

    /// The corner handles, always wholly in the picture, where they can be reached.
    static func corners(_ rect: CGRect, in size: CGSize) -> [Int: CGPoint] {
        PreviewSurface.handleCentres(rect, rotation: 0, in: size).filter { $0.key % 2 == 0 }
    }

    @ViewBuilder private func guides(_ map: StageMap) -> some View {
        if let x = stage.guides.x {
            Rectangle().fill(Color.accentColor).frame(width: 1, height: size.height)
                .offset(x: min(size.width - 1, max(0, map.x(x)))).allowsHitTesting(false).accessibilityHidden(true)
        }
        if let y = stage.guides.y {
            Rectangle().fill(Color.accentColor).frame(width: size.width, height: 1)
                .offset(y: min(size.height - 1, max(0, map.y(y)))).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
