import SwiftUI
@preconcurrency import AVFoundation

// MARK: - Audio settings

/// Settings › Audio: choose and test the microphone without starting a recording. The live meter and the
/// test run only while this pane is open.
struct AudioSettings: View {
    @ObservedObject private var capture = CaptureCoordinator.shared.model
    @StateObject private var meter = MicMeter()
    @StateObject private var tester = MicTester()
    @AppStorage("capture.quietWarning") private var quietWarning = true
    @State private var allowed = Permissions.granted(.microphone)

    var body: some View {
        Form {
            Section("Microphone") {
                Picker("Microphone", selection: $capture.micID) {
                    Text("None").tag("")
                    ForEach(AudioDevices.microphones, id: \.uniqueID) { device in
                        Text(device.localizedName).tag(device.uniqueID)
                    }
                }
                if capture.micName != nil && !allowed {
                    HStack {
                        Text("demo it isn't allowed to use the microphone yet.").foregroundStyle(.secondary)
                        Spacer()
                        Button(AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined ? "Allow Microphone" : "Open Settings") {
                            Permissions.openSettings(.microphone)
                        }
                    }
                }
                LabeledContent("Input level") {
                    DecibelMeter(level: capture.micName == nil ? 0 : meter.level)
                }
                HStack {
                    Button(tester.buttonTitle) { tester.toggle(deviceID: capture.micID) }
                        .disabled(capture.micName == nil || !allowed)
                    Text(tester.status).foregroundStyle(.secondary).font(.callout)
                        .accessibilityLabel(tester.status)
                }
                HStack {
                    Text("Input volume is set by macOS.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Sound Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input")!)
                    }
                }
            }
            Section("While recording") {
                Toggle("Record system audio", isOn: $capture.systemAudio)
                Text("The Mac's own sound: apps, videos, alerts. demo it's own sounds are left out. Kept as its own track.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("Tell me when the mic is very quiet or clipping", isOn: $quietWarning)
                LabeledContent("Mute or unmute the mic", value: CaptureKeys.shared.label(.mute))
                Text("Change the shortcut in Settings › Keyboard. Click the mic beside the capture bar to mute it. Muted parts stay in the source file and are left silent in the editor.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear { allowed = Permissions.granted(.microphone); meter.start(deviceID: capture.micID) }
        .onDisappear { meter.stop(); tester.stop() }
        .onChange(of: capture.micID) { _, id in tester.stop(); meter.start(deviceID: id) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            allowed = Permissions.granted(.microphone)
            meter.start(deviceID: capture.micID)
        }
    }
}

/// A wide level meter with a decibel scale and quiet / good / loud zones.
struct DecibelMeter: View {
    let level: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private static let floor = -60.0
    private func x(_ db: Double, _ width: CGFloat) -> CGFloat { width * CGFloat((db - Self.floor) / -Self.floor) }

    var body: some View {
        let db = 20 * log10(max(0.000_01, Double(level)))
        let shown = max(Self.floor, min(0, db))
        let zone = db > -6 ? "loud" : db > -45 ? "good" : "quiet"
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.1))
                    // Zones: too quiet, good, too loud.
                    Rectangle().fill(.green.opacity(contrast == .increased ? 0.35 : 0.18))
                        .frame(width: x(-6, w) - x(-45, w)).offset(x: x(-45, w))
                    Rectangle().fill(.red.opacity(contrast == .increased ? 0.4 : 0.2))
                        .frame(width: w - x(-6, w)).offset(x: x(-6, w))
                    Rectangle().fill(db > -3 ? Color.red : db > -12 ? .yellow : .green)
                        .frame(width: max(0, x(shown, w)))
                        .animation(reduceMotion ? nil : .linear(duration: 0.08), value: shown)
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            GeometryReader { g in
                ForEach([-60.0, -45, -24, -12, 0], id: \.self) { mark in
                    Text(mark == 0 ? "0 dB" : "\(Int(mark))")
                        .font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize()
                        .position(x: min(g.size.width - 12, max(8, x(mark, g.size.width))), y: 6)
                }
            }
            .frame(height: 12)
            .accessibilityHidden(true)
        }
        .frame(width: 260)
        .accessibilityElement()
        .accessibilityLabel("Input level")
        .accessibilityValue(level < 0.001 ? "silent" : "\(Int(db.rounded())) decibels, \(zone)")
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Records five seconds from the chosen microphone, then plays it back.
@MainActor
final class MicTester: NSObject, ObservableObject, AVCaptureFileOutputRecordingDelegate, AVAudioPlayerDelegate {
    enum Phase { case idle, recording, playing }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var status = "Records 5 seconds, then plays them back."
    private var session: AVCaptureSession?
    private var output: AVCaptureAudioFileOutput?
    private var player: AVAudioPlayer?
    private var timer: Task<Void, Never>?
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("demo-it-mic-test.m4a")

    var buttonTitle: String {
        switch phase {
        case .idle: "Test Microphone"
        case .recording: "Stop Test"
        case .playing: "Stop Playback"
        }
    }

    func toggle(deviceID: String) {
        if phase == .idle { record(deviceID: deviceID) } else { stop() }
    }

    private func record(deviceID: String) {
        guard let device = AVCaptureDevice(uniqueID: deviceID), let input = try? AVCaptureDeviceInput(device: device) else {
            status = "That microphone isn't available."
            return
        }
        let session = AVCaptureSession()
        let output = AVCaptureAudioFileOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else { status = "Couldn't use that microphone."; return }
        session.addInput(input)
        session.addOutput(output)
        session.startRunning()
        try? FileManager.default.removeItem(at: file)
        output.startRecording(to: file, outputFileType: .m4a, recordingDelegate: self)
        self.session = session
        self.output = output
        phase = .recording
        timer = Task { [weak self] in
            for left in stride(from: 5, through: 1, by: -1) {
                guard let self, !Task.isCancelled else { return }
                self.status = "Recording… say something. \(left)"
                try? await Task.sleep(for: .seconds(1))
            }
            self?.output?.stopRecording()
        }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
                                from connections: [AVCaptureConnection], error: Error?) {
        Task { @MainActor in self.play(url) }
    }

    private func play(_ url: URL) {
        session?.stopRunning()
        session = nil
        output = nil
        guard phase == .recording, let player = try? AVAudioPlayer(contentsOf: url) else {
            if phase == .recording { status = "Nothing was recorded." }
            phase = .idle
            return
        }
        player.delegate = self
        self.player = player
        phase = .playing
        status = "Playing back…"
        player.play()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.phase = .idle
            self.status = "Done. Test again any time."
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        if phase == .recording { phase = .idle; output?.stopRecording() }
        session?.stopRunning()
        session = nil
        output = nil
        player?.stop()
        player = nil
        if phase != .idle { phase = .idle }
        status = "Records 5 seconds, then plays them back."
    }
}

// MARK: - Video settings

enum Cameras {
    static var all: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
                                         mediaType: .video, position: .unspecified).devices
    }
}

/// Settings › Video: the camera, how it records, and where a camera take lands in the edit. The camera
/// runs here only while this pane is open, and macOS asks for permission only when you first preview.
struct VideoSettings: View {
    @AppStorage("capture.camera") private var cameraID = ""
    @AppStorage("capture.cameraMirror") private var mirror = true
    @AppStorage("camera.quality") private var quality = CameraQuality.hd1080.rawValue
    @AppStorage("camera.showBubble") private var showBubble = true
    @AppStorage("presenter.shape") private var shape = MaskShape.ellipse.rawValue
    @AppStorage("presenter.corner") private var corner = PresenterStyle.Corner.bottomLeft.rawValue
    @AppStorage("presenter.size") private var size = 28.0
    @AppStorage("presenter.removeBackground") private var removeBackground = false
    @StateObject private var preview = CameraPreview()
    @State private var status = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        Form {
            Section("Camera") {
                Picker("Camera", selection: $cameraID) {
                    Text("None").tag("")
                    ForEach(Cameras.all, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                }
                previewBox
                Toggle("Mirror the preview", isOn: $mirror)
                    .help("Mirrors what you see here and in the bubble. Recordings are never mirrored.")
                HStack {
                    Text("Center Stage, Portrait and Studio Light are macOS video effects.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Video Effects…") { AVCaptureDevice.showSystemUserInterface(.videoEffects) }
                        .disabled(!preview.running)
                        .help("Opens Video Effects in Control Center while the camera is on")
                }
            }
            Section("Recording") {
                Picker("Quality", selection: $quality) {
                    ForEach(CameraQuality.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Show the camera preview beside the capture bar", isOn: $showBubble)
                    .onChange(of: showBubble) { _, on in
                        let model = CaptureCoordinator.shared.model
                        on ? model.showPreview() : model.refreshPreview()
                    }
                Text("The camera records to its own file beside each screen clip. The preview is for you: it's left out of the screen recording.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Presenter") {
                Toggle("Remove the background automatically", isOn: $removeBackground)
                    .onChange(of: removeBackground) { CaptureCoordinator.shared.model.refreshPreview() }
                    .help("Puts you over the screen recording without your background, with Remove Background › Person")
                Picker("Shape", selection: $shape) {
                    Text("Circle").tag(MaskShape.ellipse.rawValue)
                    Text("Rounded Rectangle").tag(MaskShape.roundedRectangle.rawValue)
                }
                .disabled(removeBackground)
                Picker("Corner", selection: $corner) {
                    ForEach(PresenterStyle.Corner.allCases) { Text($0.title).tag($0.rawValue) }
                }
                LabeledContent("Size") {
                    NumberField(label: "Presenter size", value: size, range: 10...60, showsLabel: false, unit: removeBackground ? "" : "percent of the video's short side") { size = $0 }
                        .frame(width: 60)
                }
                Text(removeBackground
                     ? "Your whole camera picture shows, without its background, against the corner's edges. At size 28 it's 45% of the video's height; other sizes grow and shrink from there."
                     : "Size is the percent of the video's short side.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Each camera take lands on an overlay row above its screen clip, in step with it, and moves when the clip moves. Change any of it in the editor.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if cameraID.isEmpty || AVCaptureDevice(uniqueID: cameraID) == nil {
                cameraID = AVCaptureDevice.default(for: .video)?.uniqueID ?? ""
            }
            status = AVCaptureDevice.authorizationStatus(for: .video)
            if status == .authorized { preview.start(deviceID: cameraID) }
        }
        .onDisappear { preview.stop() }
        .onChange(of: cameraID) { _, id in if status == .authorized { preview.start(deviceID: id) } }
    }

    @ViewBuilder private var previewBox: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.85))
            if cameraID.isEmpty {
                Text("No camera").foregroundStyle(.white.opacity(0.7))
            } else if status == .authorized {
                CameraPreviewView(session: preview.session, mirrored: mirror)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel("Camera preview")
            } else if status == .notDetermined {
                Button("Allow Camera to Preview") {
                    AVCaptureDevice.requestAccess(for: .video) { ok in
                        Task { @MainActor in
                            status = AVCaptureDevice.authorizationStatus(for: .video)
                            if ok { preview.start(deviceID: cameraID) }
                        }
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Text("demo it isn't allowed to use the camera.").foregroundStyle(.white.opacity(0.8))
                    Button("Open Settings") { Permissions.openSettings(.camera) }
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .frame(width: 320, height: 180)
        .frame(maxWidth: .infinity)
    }
}

/// A camera capture session for previewing only; nothing is recorded.
@MainActor
final class CameraPreview: ObservableObject {
    let session = AVCaptureSession()
    @Published private(set) var running = false
    private let queue = DispatchQueue(label: "demo it camera preview")

    func start(deviceID: String) {
        stop()
        guard let device = AVCaptureDevice(uniqueID: deviceID), let input = try? AVCaptureDeviceInput(device: device) else { return }
        let session = session
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        if session.canAddInput(input) { session.addInput(input) }
        session.commitConfiguration()
        running = true
        queue.async { session.startRunning() }
    }

    func stop() {
        let session = session
        running = false
        queue.async {
            session.stopRunning()
            session.inputs.forEach(session.removeInput)
        }
    }
}

struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession
    let mirrored: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let layer = view.layer as? AVCaptureVideoPreviewLayer else { return }
        // Mirroring is applied to the layer, so it holds even before the connection exists.
        layer.setAffineTransform(mirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
    }
}
