import AppKit
import AVFoundation
import CoreImage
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
    private var observers: [NSObjectProtocol] = []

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

    /// Finishes the current file. Returns it, or nil when no frame arrived.
    func end() async -> URL? {
        await withCheckedContinuation { (done: CheckedContinuation<URL?, Never>) in
            queue.async {
                guard let writer = self.writer, let input = self.input, let url = self.url else {
                    self.url = nil
                    done.resume(returning: nil)
                    return
                }
                let offset = CMTimeSubtract(self.firstFrame, self.mark).seconds
                self.writer = nil
                self.input = nil
                self.url = nil
                input.markAsFinished()
                if self.lastFrame.isValid { writer.endSession(atSourceTime: self.lastFrame) }
                writer.finishWriting {
                    guard writer.status == .completed else {
                        NSLog("demo it: camera file failed: %@", writer.error?.localizedDescription ?? "unknown")
                        done.resume(returning: nil)
                        return
                    }
                    CameraTake(offset: offset.isFinite ? offset : 0).save(for: url)
                    done.resume(returning: url)
                }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        write(sample)
        if let cutout, let pixels = CMSampleBufferGetImageBuffer(sample) { cutout.offer(pixels) }
    }

    /// When set, frames also go to the bubble's live cutout (background removed, as the editor will show it).
    /// Read and written on the camera queue.
    private var cutout: CutoutPreview?
    func setCutout(_ preview: CutoutPreview?) { queue.async { self.cutout = preview } }

    /// Hands a frame in as the camera would (for checks without a camera).
    func feed(_ sample: CMSampleBuffer) { queue.async { self.write(sample) } }

    private func write(_ sample: CMSampleBuffer) {
        guard let url else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        if mark.isValid && CMTimeCompare(time, mark) < 0 { return }
        if writer == nil {
            guard let format = CMSampleBufferGetFormatDescription(sample) else { return }
            let size = CMVideoFormatDescriptionGetDimensions(format)
            guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(size.width) * Int(size.height) * 6],
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { return }
            writer.add(input)
            guard writer.startWriting() else { return }
            writer.startSession(atSourceTime: time)
            self.writer = writer
            self.input = input
            firstFrame = time
        }
        guard let input, input.isReadyForMoreMediaData else { return }
        if input.append(sample) { lastFrame = time }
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
    /// Share of the output's width, 0–1.
    var size: Double
    var removeBackground: Bool

    static var current: PresenterStyle {
        PresenterStyle(shape: MaskShape(rawValue: defaults.string(forKey: "presenter.shape") ?? "") ?? .ellipse,
                       corner: Corner(rawValue: defaults.string(forKey: "presenter.corner") ?? "") ?? .bottomLeft,
                       size: (defaults.object(forKey: "presenter.size") as? Double ?? 28) / 100,
                       removeBackground: defaults.bool(forKey: "presenter.removeBackground"))
    }

    /// The box for an inset presenter, square on screen, inset from the chosen corner.
    var box: CGRect {
        let w = min(0.9, max(0.05, size))
        let h = w * renderSize.width / renderSize.height
        let mx = 0.04, my = 0.04 * renderSize.width / renderSize.height
        let x = corner == .bottomLeft || corner == .topLeft ? mx : 1 - mx - w
        let y = corner == .topLeft || corner == .topRight ? my : 1 - my - h
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Dresses a camera take: an inset in the chosen shape, or with the background removed, full frame.
    func apply(to layer: inout LayerClip) {
        if removeBackground {
            layer.box = LayerClip.fullFrame
            // Fill, so the person fills the frame (cropped at the sides) as the recording bubble shows.
            layer.crop.fill = true
            layer.mask = .rectangle
            layer.shadow.on = false
            var cutout = VideoEffect(kind: .removeBackground)
            cutout.mode = .person
            layer.effects = [cutout]
        } else {
            layer.box = box
            layer.crop.fill = true
            layer.mask = shape
            layer.cornerRadius = shape == .roundedRectangle ? 48 : 0
            layer.shadow.on = true
        }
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

/// A small live view of the camera for the person recording. It belongs to demo it, so the screen
/// recording leaves it out like the capture bar; the camera is recorded on its own.
@MainActor
final class CameraBubble {
    static let shared = CameraBubble()
    private var panel: NSPanel?

    static var size: CGFloat { CGFloat(defaults.object(forKey: "camera.bubbleSize") as? Double ?? 180) }

    /// Shows the bubble. With "remove background" on, it shows the cutout the take will land as instead
    /// of a round preview; `recorder` then gets the frames to cut out.
    func show(session: AVCaptureSession, recorder: CameraRecorder) {
        let side = Self.size
        let cutout = PresenterStyle.current.removeBackground
        let aspect = renderSize.width / renderSize.height
        let size = cutout ? CGSize(width: (side * 1.5 * aspect).rounded(), height: (side * 1.5).rounded()) : CGSize(width: side, height: side)
        let panel = self.panel ?? FloatingPanel(size: size)
        if cutout {
            let frame = CutoutFrame()
            recorder.setCutout(CutoutPreview(aspect: aspect) { frame.image = $0 })
            panel.contentView = NSHostingView(rootView: CutoutBubbleView(frame: frame, drag: drag))
        } else {
            recorder.setCutout(nil)
            panel.contentView = NSHostingView(rootView: BubbleView(session: session, drag: drag))
        }
        panel.setContentSize(size)
        if self.panel == nil {
            let v = NSScreen.withMouse.visibleFrame
            var origin = CGPoint(x: v.minX + 24, y: v.minY + 120)
            if let saved = defaults.string(forKey: "camera.bubbleOrigin") { origin = NSPointFromString(saved) }
            panel.setFrameOrigin(origin)
        }
        self.panel = panel
        self.recorder = recorder
        panel.orderFrontRegardless()
    }

    private weak var recorder: CameraRecorder?

    func hide() {
        recorder?.setCutout(nil)
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    /// Where the drag started, on screen. The drag is measured with the mouse's screen position: the
    /// gesture's own coordinates move with the window being dragged, which fed back into itself and made
    /// the bubble flicker and slide back.
    private var dragStart: (mouse: CGPoint, origin: CGPoint)?

    private lazy var drag = BubbleDrag(
        changed: { [weak self] in self?.dragChanged() },
        ended: { [weak self] in self?.dragEnded() })

    private func dragChanged() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        if dragStart == nil { dragStart = (mouse, panel.frame.origin) }
        guard let start = dragStart else { return }
        panel.setFrameOrigin(CGPoint(x: start.origin.x + mouse.x - start.mouse.x, y: start.origin.y + mouse.y - start.mouse.y))
    }

    private func dragEnded() {
        dragStart = nil
        if let panel { defaults.set(NSStringFromPoint(panel.frame.origin), forKey: "camera.bubbleOrigin") }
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

/// The latest cutout frame, for the bubble to draw.
@MainActor final class CutoutFrame: ObservableObject {
    @Published var image: CGImage?
}

private struct CutoutBubbleView: View {
    @ObservedObject var frame: CutoutFrame
    let drag: BubbleDrag
    @AppStorage("capture.cameraMirror") private var mirror = true

    var body: some View {
        ZStack {
            if let image = frame.image {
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
        .contentShape(Rectangle())
        .gesture(drag.gesture)
        .accessibilityElement()
        .accessibilityLabel("Camera preview with the background removed. Not part of the screen recording.")
        .help("Your camera as the take will look, background removed. For you only. Drag to move.")
    }
}

private struct BubbleView: View {
    let session: AVCaptureSession
    let drag: BubbleDrag
    @AppStorage("capture.cameraMirror") private var mirror = true
    @AppStorage("presenter.shape") private var shape = MaskShape.ellipse.rawValue

    var body: some View {
        let round = shape != MaskShape.roundedRectangle.rawValue
        let clip = round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 28))
        CameraPreviewView(session: session, mirrored: mirror)
            .clipShape(clip)
            .overlay(clip.stroke(.white.opacity(0.55), lineWidth: 3))
            .glassEffect(.regular, in: clip)
            .padding(6)
            .contentShape(clip)
            .gesture(drag.gesture)
            .accessibilityElement()
            .accessibilityLabel("Camera preview. Not part of the screen recording.")
            .help("Your camera, for you only. Drag to move. The camera is recorded separately.")
    }
}

// MARK: - Capture bar button

/// The camera beside the mic: click turns it on or off, the arrow chooses which camera.
struct CameraButton: View {
    @ObservedObject var model: CaptureModel
    @AppStorage("camera.showBubble") private var showBubble = true
    @AppStorage("camera.bubbleSize") private var bubbleSize = 180.0

    var body: some View {
        let name = model.cameraName
        HUDSplit(label: "Choose camera", help: "Choose a camera") {
            Button { model.toggleCamera() } label: {
                SourceGlyph(symbol: "video.fill", off: "video.slash", on: name != nil)
            }
            .buttonStyle(HUDButtonStyle())
            .disabled(model.isCapturing)
            .contextMenu { menu }
            .accessibilityLabel("Camera")
            .accessibilityValue(name.map { "on, \($0)" } ?? "off")
            .accessibilityAddTraits(.isToggle)
            .accessibilityHint(name == nil ? "Turns the camera on" : "Turns the camera off")
            .help(name.map { "\($0) is on. Click to turn the camera off." } ?? "Camera off. Click to record your camera too.")
        } items: {
            menu
        }
        .disabled(model.isCapturing)
    }

    @ViewBuilder private var menu: some View {
        Picker("Camera", selection: $model.cameraID) {
            Text("None").tag("")
            ForEach(Cameras.all, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
        }
        .pickerStyle(.inline)
        Divider()
        Toggle("Show Preview Bubble", isOn: $showBubble)
        Picker("Bubble Size", selection: $bubbleSize) {
            Text("Small").tag(130.0)
            Text("Medium").tag(180.0)
            Text("Large").tag(260.0)
        }
        if model.cameraName != nil && !Permissions.granted(.camera) {
            Button("Allow Camera…") { model.allowCamera() }
        }
        Divider()
        Button("Camera Settings…") { openMediaSettings("video") }
    }
}
