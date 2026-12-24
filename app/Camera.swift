import AppKit
import AVFoundation
import CoreImage
import os
import SwiftUI
import Vision

private let defaults = UserDefaults.standard

// MARK: - Recording the camera

/// Records the camera to its own movie, one file per clip, beside the screen recording. The capture session
/// also feeds the presenter bubble, so it runs whenever the capture bar is open with a camera chosen.
/// Video only: the mic goes into the screen clip (or the narration take), never twice.
final class CameraRecorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "demo it camera")
    private let output = AVCaptureVideoDataOutput()
    // The rest is only touched on `queue`.
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var url: URL?
    private var mark: CMTime = .invalid
    private var firstFrame: CMTime = .invalid
    private var lastFrame: CMTime = .invalid
    private(set) var deviceID: String?
    /// Called on the main actor when the camera goes away mid-session (unplugged, taken by another app).
    var lost: (@MainActor () -> Void)?
    /// Called on the main actor when the file being recorded breaks. The camera itself keeps running.
    var failed: (@MainActor () -> Void)?
    private var observers: [NSObjectProtocol] = []
    private let seen = OSAllocatedUnfairLock<Date?>(initialState: nil)
    /// When the camera last sent a picture.
    var lastPicture: Date? { seen.withLock { $0 } }

    /// The clock frames are stamped with, so the start of a clip can be marked on the same clock.
    var clock: CMClock { session.synchronizationClock ?? CMClockGetHostTimeClock() }
    var running: Bool { session.isRunning }

    /// Starts the camera. Safe to call again with another camera.
    func start(deviceID: String, quality: CameraQuality) throws {
        guard let device = AVCaptureDevice(uniqueID: deviceID) else { throw CameraError.missing }
        let input = try AVCaptureDeviceInput(device: device)
        queue.sync {
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            if session.outputs.isEmpty {
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
                output.setSampleBufferDelegate(self, queue: queue)
                if session.canAddOutput(output) { session.addOutput(output) }
            }
            if session.canAddInput(input) { session.addInput(input) }
            let preset = quality.preset
            session.sessionPreset = session.canSetSessionPreset(preset) ? preset : .high
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            self.deviceID = deviceID
        }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = [
            NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lost?() }
            },
            NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lost?() }
            },
        ]
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        queue.async { [session] in
            session.stopRunning()
            session.inputs.forEach(session.removeInput)
        }
        deviceID = nil
    }

    /// Starts a new file. Frames from `mark` on go in; the file's first frame is stamped so the editor can
    /// line it up with the screen clip that started at `mark`.
    func begin(_ url: URL, at mark: CMTime) {
        queue.async {
            self.url = url
            self.mark = mark
            self.firstFrame = .invalid
            self.lastFrame = .invalid
            self.writer = nil
            self.input = nil
        }
    }

    /// Finishes the current file, and hands it over once it's written: nil when no frame arrived or it broke.
    /// `begin` can follow at once. Both run on the camera's queue in the order they're called, and the file
    /// being finished is no longer the recorder's by then.
    func end(_ done: @escaping @MainActor (URL?) -> Void) {
        let finish = { (file: URL?) in _ = Task { @MainActor in done(file) } }
        queue.async {
            guard let writer = self.writer, let input = self.input, let url = self.url else {
                self.url = nil
                finish(nil)
                return
            }
            let offset = CMTimeSubtract(self.firstFrame, self.mark).seconds
            self.writer = nil
            self.input = nil
            self.url = nil
            // It can break after its last frame was handed over. Finishing a broken writer isn't allowed.
            guard writer.status == .writing else { self.reportBroken(writer); finish(nil); return }
            input.markAsFinished()
            if self.lastFrame.isValid { writer.endSession(atSourceTime: self.lastFrame) }
            writer.finishWriting {
                guard writer.status == .completed else { self.reportBroken(writer); finish(nil); return }
                CameraTake(offset: offset.isFinite ? offset : 0).save(for: url)
                finish(url)
            }
        }
    }

    /// The file broke, or couldn't be started. Says so once, and leaves out the rest of this clip's frames.
    private func broke(_ writer: AVAssetWriter?) {
        reportBroken(writer)
        self.writer = nil
        input = nil
        url = nil
        if let failed { Task { @MainActor in failed() } }
    }

    private func reportBroken(_ writer: AVAssetWriter?) {
        let error = writer?.error as NSError?
        NSLog("demo it: camera file failed: %@ (%@ %ld)", error?.localizedDescription ?? "unknown", error?.domain ?? "", error?.code ?? 0)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        seen.withLock { $0 = Date() }
        write(sample)
        if let cutout, let pixels = CMSampleBufferGetImageBuffer(sample) { cutout.offer(pixels) }
    }

    /// When set, frames also go to the bubble's live cutout (background removed, as the editor will show it).
    /// Read and written on the camera queue.
    private var cutout: CutoutPreview?
    func setCutout(_ preview: CutoutPreview?) { queue.async { self.cutout = preview } }

    private func write(_ sample: CMSampleBuffer) {
        guard let url else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        if mark.isValid && CMTimeCompare(time, mark) < 0 { return }
        if writer == nil {
            guard let format = CMSampleBufferGetFormatDescription(sample) else { return }
            let size = CMVideoFormatDescriptionGetDimensions(format)
            guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { broke(nil); return }
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(size.width) * Int(size.height) * 6],
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { broke(writer); return }
            writer.add(input)
            guard writer.startWriting() else { broke(writer); return }
            writer.startSession(atSourceTime: time)
            self.writer = writer
            self.input = input
            firstFrame = time
        }
        guard let writer, let input else { return }
        // Cameras sometimes repeat a timestamp or step back a little. One such frame breaks the whole file, so
        // leave it out.
        guard time.isNumeric, !lastFrame.isValid || CMTimeCompare(time, lastFrame) > 0 else { return }
        if writer.status == .writing {
            guard input.isReadyForMoreMediaData else { return }
            if input.append(sample) { lastFrame = time; return }
        }
        broke(writer)
    }
}

enum CameraError: LocalizedError {
    case missing
    var errorDescription: String? { "The camera isn't connected. Choose another in the camera menu." }
}

/// How finely the camera records. The camera's own best size is used when it can't do the one asked for.
enum CameraQuality: String, CaseIterable, Identifiable {
    case hd720, hd1080, best
    var id: String { rawValue }
    var title: String {
        switch self { case .hd720: "720p"; case .hd1080: "1080p"; case .best: "Best available" }
    }
    var preset: AVCaptureSession.Preset {
        switch self { case .hd720: .hd1280x720; case .hd1080: .hd1920x1080; case .best: .high }
    }
    static var current: CameraQuality { CameraQuality(rawValue: defaults.string(forKey: "camera.quality") ?? "") ?? .hd1080 }
}

/// What the editor needs to line a camera file up with its screen clip, kept beside the camera file.
struct CameraTake: Codable {
    /// Seconds from the screen clip's start to the camera file's first frame.
    var offset: Double

    static func sidecar(for camera: URL) -> URL { camera.deletingPathExtension().appendingPathExtension("camera.json") }
    /// The camera file recorded with a screen clip: "Clip 01.mov" → "Clip 01 Camera.mov".
    static func camera(for clip: URL) -> URL {
        clip.deletingLastPathComponent().appendingPathComponent(clip.deletingPathExtension().lastPathComponent + " Camera.mov")
    }
    /// Recorded by demo it's camera, not a cutaway or an imported video.
    static func isTake(_ file: URL) -> Bool {
        file.deletingPathExtension().lastPathComponent.hasSuffix(" Camera") || load(for: file) != nil
    }
    func save(for camera: URL) { try? JSONEncoder().encode(self).write(to: Self.sidecar(for: camera)) }
    static func load(for camera: URL) -> CameraTake? {
        (try? Data(contentsOf: sidecar(for: camera))).flatMap { try? JSONDecoder().decode(CameraTake.self, from: $0) }
    }
}

// MARK: - Presenter defaults

/// How a camera take is placed when it lands in the editor. Settings › Video.
struct PresenterStyle {
    enum Corner: String, CaseIterable, Identifiable {
        case bottomLeft, bottomRight, topLeft, topRight
        var id: String { rawValue }
        var title: String {
            switch self { case .bottomLeft: "Bottom Left"; case .bottomRight: "Bottom Right"; case .topLeft: "Top Left"; case .topRight: "Top Right" }
        }
    }
    var shape: MaskShape
    var corner: Corner
    /// Share of the output's short side, 0–1 (its width, on tall video).
    var size: Double
    var removeBackground: Bool

    static var current: PresenterStyle {
        PresenterStyle(shape: MaskShape(rawValue: defaults.string(forKey: "presenter.shape") ?? "") ?? .ellipse,
                       corner: Corner(rawValue: defaults.string(forKey: "presenter.corner") ?? "") ?? .bottomLeft,
                       size: (defaults.object(forKey: "presenter.size") as? Double ?? 28) / 100,
                       removeBackground: defaults.bool(forKey: "presenter.removeBackground"))
    }

    /// The box for an inset presenter, square on screen, inset from the chosen corner.
    func box(in canvas: VideoShape) -> CGRect {
        let short = min(canvas.size.width, canvas.size.height), side = min(0.9, max(0.05, size)) * short
        let w = side / canvas.size.width, h = side / canvas.size.height
        let mx = 0.04 * short / canvas.size.width, my = 0.04 * short / canvas.size.height
        let x = corner == .bottomLeft || corner == .topLeft ? mx : 1 - mx - w
        let y = corner == .topLeft || corner == .topRight ? my : 1 - my - h
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// The size that Settings starts with. A person without their background is 45% of the video's height at it.
    static let standardSize = 0.28

    /// The box for a presenter without their background: the camera's own shape, so nothing is cropped and no edge
    /// cuts through the person, against the bottom (or top) and side of the chosen corner. Bigger and smaller with
    /// `size`, up to the video's full width or height.
    func cutoutBox(source: CGSize?, in canvas: VideoShape) -> CGRect {
        let camera = source.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? CGSize(width: 16, height: 9)
        let aspect = camera.width / camera.height
        var h = min(1, 0.45 * max(0.05, size) / Self.standardSize) * canvas.size.height, w = h * aspect
        if w > canvas.size.width { w = canvas.size.width; h = w / aspect }
        // Whole, even pixels, as the export draws it, so it sits exactly on the edges.
        w = max(2, (w / 2).rounded() * 2); h = max(2, (h / 2).rounded() * 2)
        let x = corner == .bottomLeft || corner == .topLeft ? 0 : canvas.size.width - w
        let y = corner == .topLeft || corner == .topRight ? 0 : canvas.size.height - h
        return CGRect(x: x / canvas.size.width, y: y / canvas.size.height, width: w / canvas.size.width, height: h / canvas.size.height)
    }

    /// Where `place` puts this take.
    func box(for layer: LayerClip, source: CGSize?, in canvas: VideoShape) -> CGRect {
        layer.drawnEffects.cutsOut ? cutoutBox(source: source, in: canvas) : box(in: canvas)
    }

    /// The corner a take is still in, exactly where `place` puts it (within 2 pixels). Nil once it's been moved or resized.
    func corner(of layer: LayerClip, source: CGSize?, in canvas: VideoShape) -> Corner? {
        Corner.allCases.first { corner in
            var style = self
            style.corner = corner
            let a = layer.box, b = style.box(for: layer, source: source, in: canvas)
            return abs(a.minX - b.minX) * canvas.size.width < 2 && abs(a.maxX - b.maxX) * canvas.size.width < 2
                && abs(a.minY - b.minY) * canvas.size.height < 2 && abs(a.maxY - b.maxY) * canvas.size.height < 2
        }
    }

    /// Places a camera take small at the chosen corner: the whole camera picture when its background is removed,
    /// otherwise the chosen shape.
    func place(_ layer: inout LayerClip, source: CGSize?, canvas: VideoShape) {
        layer.crop = .none
        layer.rotation = 0
        layer.box = box(for: layer, source: source, in: canvas)
        if layer.drawnEffects.cutsOut {
            layer.mask = .rectangle
            layer.cornerRadius = 0
            layer.shadow.on = false
        } else {
            layer.mask = shape
            layer.cornerRadius = shape == .roundedRectangle ? 48 * canvas.unit : 0
            layer.shadow.on = true
        }
    }

    /// Dresses a new camera take: its background removed if that's on, then placed.
    func apply(to layer: inout LayerClip, source: CGSize?, canvas: VideoShape) {
        if removeBackground {
            var cutout = VideoEffect(kind: .removeBackground)
            cutout.mode = .person
            layer.effects = [cutout]
        }
        place(&layer, source: source, canvas: canvas)
    }
}

// MARK: - Live cutout

/// Removes the background from camera frames for the bubble, so what you see while recording matches the
/// "remove background" presenter the take lands as. Drops frames while one is still being worked on.
final class CutoutPreview: @unchecked Sendable {
    private let work = DispatchQueue(label: "demo it cutout")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let request: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()
    private let lock = NSLock()
    private var busy = false
    /// The output's shape, width over height, that the frame is cropped to (the take lands full frame).
    let aspect: CGFloat
    /// Called on the main actor with each finished frame.
    let show: @MainActor (CGImage) -> Void

    init(aspect: CGFloat, show: @escaping @MainActor (CGImage) -> Void) {
        self.aspect = aspect
        self.show = show
    }

    func offer(_ pixels: CVPixelBuffer) {
        lock.lock()
        if busy { lock.unlock(); return }
        busy = true
        lock.unlock()
        work.async { [self] in
            defer { lock.lock(); busy = false; lock.unlock() }
            guard let image = render(pixels) else { return }
            let show = self.show
            DispatchQueue.main.async { MainActor.assumeIsolated { show(image) } }
        }
    }

    private func render(_ pixels: CVPixelBuffer) -> CGImage? {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, options: [:])
        guard (try? handler.perform([request])) != nil, let mask = request.results?.first?.pixelBuffer else { return nil }
        let frame = CIImage(cvPixelBuffer: pixels)
        var matte = CIImage(cvPixelBuffer: mask)
        matte = matte.transformed(by: CGAffineTransform(scaleX: frame.extent.width / matte.extent.width,
                                                        y: frame.extent.height / matte.extent.height))
        let cut = frame.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: matte])
        // Crop to the output's shape around the centre, as a full-frame layer fills the frame.
        let e = frame.extent
        var crop = e
        if e.width / e.height > aspect { crop.size.width = e.height * aspect; crop.origin.x = e.midX - crop.width / 2 }
        else { crop.size.height = e.width / aspect; crop.origin.y = e.midY - crop.height / 2 }
        // Small: it's a preview. 360 px tall is plenty for a bubble.
        let scale = min(1, 360 / crop.height)
        let small = cut.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(small, from: small.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}

// MARK: - Presenter bubble

/// What the camera preview shows: the picture, or why there isn't one.
@MainActor final class BubbleState: ObservableObject {
    struct Problem: Equatable {
        var text: String
        var button: String?
    }
    @Published var problem: Problem?
    /// The latest frame with its background removed.
    @Published var cutoutImage: CGImage?
    /// Shows the cutout rather than the plain picture.
    @Published var cutout = false
    /// Frames are arriving from the camera.
    @Published var live = false
}

/// A small live view of the camera for the person recording. It belongs to demo it, so the screen
/// recording leaves it out like the capture bar; the camera is recorded on its own.
@MainActor
final class CameraBubble {
    static let shared = CameraBubble()
    private let state = BubbleState()
    private weak var recorder: CameraRecorder?
    private var watch: Task<Void, Never>?
    private var screens: NSObjectProtocol?

    private lazy var panel: FloatingPanel = {
        let panel = FloatingPanel(size: CGSize(width: 180, height: 180))
        panel.title = "Camera Preview"
        screens = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        return panel
    }()

    var isVisible: Bool { panel.isVisible }

    static var size: CGFloat { CGFloat(defaults.object(forKey: "camera.bubbleSize") as? Double ?? 180) }

    /// Shows the camera's picture. With "remove background" on, it shows the cutout the take will land as,
    /// in the shape of the video (`aspect`, width over height), instead of a round preview.
    func show(recorder: CameraRecorder, name: String, aspect: CGFloat) {
        let cutout = PresenterStyle.current.removeBackground
        state.problem = nil
        state.cutout = cutout
        state.cutoutImage = nil
        state.live = false
        self.recorder = recorder
        if cutout {
            recorder.setCutout(CutoutPreview(aspect: aspect) { [state] in state.cutoutImage = $0 })
        } else {
            recorder.setCutout(nil)
        }
        present(size: Self.panelSize(cutout: cutout, aspect: aspect), session: recorder.session)
        watchPicture(name: name)
    }

    /// Says why there's no picture, where the picture would be. `button` is what the person can do about it.
    func show(problem text: String, button: String? = nil) {
        watch?.cancel()
        recorder?.setCutout(nil)
        let changed = state.problem?.text != text || !panel.isVisible
        state.problem = .init(text: text, button: button)
        present(size: CGSize(width: 240, height: 180), session: nil)
        if changed { AccessibilityNotification.Announcement("Camera preview. \(text)").post() }
    }

    func hide() {
        watch?.cancel()
        recorder?.setCutout(nil)
        panel.orderOut(nil)
        panel.contentView = nil
    }

    static func panelSize(cutout: Bool, aspect: CGFloat) -> CGSize {
        let side = size
        guard cutout else { return CGSize(width: side, height: side) }
        let long = side * 1.5
        return aspect < 1 ? CGSize(width: (long * aspect).rounded(), height: long.rounded())
                          : CGSize(width: long.rounded(), height: (long / aspect).rounded())
    }

    private func present(size: CGSize, session: AVCaptureSession?) {
        panel.contentView = BarHostingView(rootView: BubbleView(state: state, session: session, drag: drag))
        panel.setContentSize(size)
        place()
        panel.orderFrontRegardless()
    }

    /// Watches for frames, so a camera that sends none says so rather than showing an empty preview.
    private func watchPicture(name: String) {
        watch?.cancel()
        let began = Date()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, let recorder = self.recorder else { return }
                let last = recorder.lastPicture
                let live = last.map { $0 > began && Date().timeIntervalSince($0) < 3 } ?? false
                if self.state.live != live { self.state.live = live }
                if live {
                    if self.state.problem != nil { self.state.problem = nil }
                    // The cutout is taking too long: the plain picture is better than none.
                    if self.state.cutout, self.state.cutoutImage == nil, Date().timeIntervalSince(began) > 5 { self.state.cutout = false }
                } else if Date().timeIntervalSince(began) > 5, self.state.problem == nil {
                    let text = "No picture from \(name). Another app may be using it, or it may be asleep or closed."
                    self.state.problem = .init(text: text)
                    AccessibilityNotification.Announcement("Camera preview. \(text)").post()
                }
            }
        }
    }

    // MARK: Place

    /// Puts the preview where it was last left on the bar's display, or beside the bar, and always wholly on screen.
    func place() {
        guard let screen = CaptureCoordinator.shared.screen ?? NSScreen.main else { return }
        let v = screen.visibleFrame
        let origin = defaults.string(forKey: Self.key(screen)).map(NSPointFromString).map { CGPoint(x: v.minX + $0.x, y: v.minY + $0.y) }
        panel.setFrameOrigin(Self.fit(origin ?? Self.beside(bar: CaptureCoordinator.shared.barFrame, size: panel.frame.size, in: v),
                                      size: panel.frame.size, in: v))
    }

    /// Follows the bar to another display.
    func barMoved(to screen: NSScreen) {
        if panel.isVisible, panel.screen != screen { place() }
    }

    /// Left of the bar, or right of it, or above it when there's no room at its sides.
    static func beside(bar: CGRect, size: CGSize, in area: CGRect) -> CGPoint {
        if bar.minX - 12 - size.width >= area.minX { return CGPoint(x: bar.minX - 12 - size.width, y: bar.minY) }
        if bar.maxX + 12 + size.width <= area.maxX { return CGPoint(x: bar.maxX + 12, y: bar.minY) }
        return CGPoint(x: area.minX + 24, y: bar.maxY + 24)
    }

    /// The nearest place that keeps all of the preview inside `area`.
    static func fit(_ origin: CGPoint, size: CGSize, in area: CGRect) -> CGPoint {
        CGPoint(x: max(area.minX, min(origin.x, area.maxX - size.width)), y: max(area.minY, min(origin.y, area.maxY - size.height)))
    }

    /// Kept for each display, from its corner, as the bar's place is.
    private static func key(_ screen: NSScreen) -> String { "camera.bubbleOffset.\(screen.displayID)" }

    private func remember() {
        guard let screen = RegionOverlay.screen(containing: panel.frame) ?? panel.screen else { return }
        let v = screen.visibleFrame
        panel.setFrameOrigin(Self.fit(panel.frame.origin, size: panel.frame.size, in: v))
        defaults.set(NSStringFromPoint(CGPoint(x: panel.frame.minX - v.minX, y: panel.frame.minY - v.minY)), forKey: Self.key(screen))
    }

    enum Spot: String, CaseIterable, Identifiable {
        case bar = "Beside the Bar", topLeft = "Top Left", topRight = "Top Right", bottomLeft = "Bottom Left", bottomRight = "Bottom Right"
        var id: String { rawValue }
    }

    /// Moves the preview without dragging it.
    func move(to spot: Spot) {
        guard let screen = CaptureCoordinator.shared.screen ?? panel.screen else { return }
        if spot == .bar {
            defaults.removeObject(forKey: Self.key(screen))
            place()
            return
        }
        let v = screen.visibleFrame.insetBy(dx: 24, dy: 24), s = panel.frame.size
        let left = spot == .topLeft || spot == .bottomLeft, bottom = spot == .bottomLeft || spot == .bottomRight
        panel.setFrameOrigin(CGPoint(x: left ? v.minX : v.maxX - s.width, y: bottom ? v.minY : v.maxY - s.height))
        remember()
    }

    /// Where the drag started, on screen. The drag is measured with the mouse's screen position: the
    /// gesture's own coordinates move with the window being dragged, which fed back into itself and made
    /// the bubble flicker and slide back.
    private var dragStart: (mouse: CGPoint, origin: CGPoint)?

    private lazy var drag = BubbleDrag(
        changed: { [weak self] in self?.dragChanged() },
        ended: { [weak self] in self?.dragEnded() })

    private func dragChanged() {
        let mouse = NSEvent.mouseLocation
        if dragStart == nil { dragStart = (mouse, panel.frame.origin) }
        guard let start = dragStart else { return }
        panel.setFrameOrigin(CGPoint(x: start.origin.x + mouse.x - start.mouse.x, y: start.origin.y + mouse.y - start.mouse.y))
    }

    private func dragEnded() {
        dragStart = nil
        remember()
    }
}

@MainActor struct BubbleDrag {
    let changed: @MainActor () -> Void
    let ended: @MainActor () -> Void

    var gesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { _ in MainActor.assumeIsolated { changed() } }
            .onEnded { _ in MainActor.assumeIsolated { ended() } }
    }
}

/// The camera preview: the picture (or the cutout, or why there's neither) with a close button.
struct BubbleView: View {
    @ObservedObject var state: BubbleState
    let session: AVCaptureSession?
    let drag: BubbleDrag
    @AppStorage("capture.cameraMirror") private var mirror = true
    @AppStorage("presenter.shape") private var shape = MaskShape.ellipse.rawValue

    var body: some View {
        ZStack(alignment: .topTrailing) {
            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(drag.gesture)
                .contextMenu { CameraPreviewMenu(model: CaptureCoordinator.shared.model) }
                .accessibilityElement(children: state.problem == nil ? .ignore : .contain)
                .accessibilityLabel("Camera preview")
                .accessibilityValue(state.problem?.text ?? (state.live ? "On. Not part of the screen recording." : "Starting"))
                .accessibilityActions {
                    ForEach(CameraBubble.Spot.allCases) { spot in
                        Button("Move, \(spot.rawValue)") { CameraBubble.shared.move(to: spot) }
                    }
                }
                .help("Your camera, for you only: it isn’t in the screen recording. Drag to move.")
            Button { CaptureCoordinator.shared.model.closePreview() } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(.black.opacity(0.7), in: .circle)
                    .overlay(Circle().strokeBorder(.white.opacity(0.5)))
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .padding(4)
            .accessibilityLabel("Hide camera preview")
            .accessibilityHint("The camera stays on. Show it again from the menu beside the camera button.")
            .help("Hide the preview. The camera stays on.")
        }
    }

    @ViewBuilder private var picture: some View {
        if let problem = state.problem {
            VStack(spacing: 10) {
                Image(systemName: "video.slash").font(.system(size: 20)).accessibilityHidden(true)
                Text(problem.text).font(.system(size: 12)).multilineTextAlignment(.center).minimumScaleFactor(0.7)
                if let button = problem.button {
                    Button(button) { CaptureCoordinator.shared.model.allowCamera() }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.85), in: .rect(cornerRadius: 16))
        } else if state.cutout {
            ZStack {
                if let image = state.cutoutImage {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(x: mirror ? -1 : 1, y: 1)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // A faint outline shows the frame's edges, so the cutout reads as "you, over the video".
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
        } else if let session {
            let round = shape != MaskShape.roundedRectangle.rawValue
            let clip = round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 28))
            CameraPreviewView(session: session, mirrored: mirror)
                .clipShape(clip)
                .overlay { if !state.live { ProgressView().controlSize(.small) } }
                .overlay(clip.stroke(.white.opacity(0.55), lineWidth: 3))
                .glassEffect(.regular, in: clip)
                .padding(6)
        }
    }
}

// MARK: - Capture bar button

/// Shows, sizes and moves the camera preview. In the camera button's menu and the preview's own.
struct CameraPreviewMenu: View {
    @ObservedObject var model: CaptureModel

    var body: some View {
        Toggle("Show Camera Preview", isOn: Binding(get: { model.previewWanted }, set: { $0 ? model.showPreview() : model.closePreview() }))
            .disabled(model.cameraName == nil)
        Picker("Preview Size", selection: Binding(get: { Double(CameraBubble.size) }, set: { model.setPreviewSize($0) })) {
            Text("Small").tag(130.0)
            Text("Medium").tag(180.0)
            Text("Large").tag(260.0)
        }
        Menu("Move Preview") {
            ForEach(CameraBubble.Spot.allCases) { spot in
                Button(spot.rawValue) { CameraBubble.shared.move(to: spot) }
            }
        }
        .disabled(!model.previewWanted)
    }
}

/// The camera beside the mic: click turns it on or off, the arrow chooses which camera.
struct CameraButton: View {
    @ObservedObject var model: CaptureModel

    var body: some View {
        let name = model.cameraName
        HUDSplit(label: "Camera menu", help: "Choose a camera, and show or move its preview") {
            Button { model.toggleCamera() } label: {
                SourceGlyph(symbol: "video.fill", off: "video.slash", on: name != nil)
            }
            .buttonStyle(HUDButtonStyle())
            .disabled(model.isCapturing)
            .contextMenu { menu }
            .accessibilityLabel("Camera")
            .accessibilityValue(name.map { "on, \($0)" } ?? "off")
            .accessibilityAddTraits(.isToggle)
            .accessibilityHint(name == nil ? "Turns the camera on and shows its preview" : "Turns the camera off")
            .help(name.map { "\($0) is on. Click to turn the camera off." } ?? "Camera off. Click to record your camera too.")
        } items: {
            menu
        }
    }

    @ViewBuilder private var menu: some View {
        Picker("Camera", selection: $model.cameraID) {
            Text("None").tag("")
            ForEach(Cameras.all, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
        }
        .pickerStyle(.inline)
        // Which camera is fixed while recording; its preview can still be hidden and shown.
        .disabled(model.isCapturing)
        Divider()
        CameraPreviewMenu(model: model)
        if model.cameraName != nil && !Permissions.granted(.camera) {
            Button("Allow Camera…") { model.allowCamera() }
        }
        Divider()
        Button("Camera Settings…") { openMediaSettings("video") }
    }
}
