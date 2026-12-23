import AppKit
import AVFoundation
import Carbon.HIToolbox
import Combine
import ScreenCaptureKit
import SwiftUI

// MARK: - Capture settings

enum CaptureArea: String, CaseIterable, Identifiable {
    case display, window, region
    var id: String { rawValue }
    var label: String {
        switch self {
        case .display: "Display"
        case .window: "Window"
        case .region: "Region"
        }
    }
    var symbol: String {
        switch self {
        case .display: "display"
        case .window: "macwindow"
        case .region: "viewfinder"
        }
    }
}

/// The region's shape. Raw values are stored in user defaults, so keep the existing ones.
enum CapturePreset: String, CaseIterable, Identifiable {
    case free, social, help, square, portrait, classic
    var id: String { rawValue }
    var label: String {
        switch self {
        case .free: "Free"
        case .social: "Social demo · 9:16"
        case .help: "Help video · 16:9"
        case .square: "Square · 1:1"
        case .portrait: "Portrait · 4:5"
        case .classic: "Classic · 4:3"
        }
    }
    /// The ratio alone, for the region chip. Empty for Free.
    var ratio: String {
        switch self {
        case .free: ""
        case .social: "9:16"
        case .help: "16:9"
        case .square: "1:1"
        case .portrait: "4:5"
        case .classic: "4:3"
        }
    }
    /// Width over height of the capture region, or nil when the shape is free.
    var aspect: CGFloat? {
        switch self {
        case .free: nil
        case .social: 9.0 / 16.0
        case .help: 16.0 / 9.0
        case .square: 1
        case .portrait: 4.0 / 5.0
        case .classic: 4.0 / 3.0
        }
    }
}

extension Notification.Name {
    /// Posted on the main actor when a capture session ends. The object is `[URL]`, one movie per clip.
    static let demoItCaptureFinished = Notification.Name("demoItCaptureFinished")
    /// Posted when the capture bar closes without a finished recording.
    static let demoItCaptureClosed = Notification.Name("demoItCaptureClosed")
}

private let defaults = UserDefaults.standard

// MARK: - Capture model

@MainActor
final class CaptureModel: NSObject, ObservableObject {
    enum Phase: Equatable { case idle, countdown(Int), starting, recording, paused, finishing }

    @Published var phase: Phase = .idle
    @Published var area: CaptureArea {
        didSet { defaults.set(area.rawValue, forKey: "capture.area"); region.isVisible = area == .region && isOpen && screenOn; updateOutline() }
    }
    @Published var preset: CapturePreset {
        didSet { defaults.set(preset.rawValue, forKey: "capture.preset"); region.apply(preset: preset) }
    }
    @Published var countdownEnabled: Bool { didSet { defaults.set(countdownEnabled, forKey: "capture.countdown") } }
    @Published var showCursor: Bool { didSet { defaults.set(showCursor, forKey: "capture.cursor") } }
    @Published var logClicks: Bool { didSet { defaults.set(logClicks, forKey: "capture.clicks") } }
    @Published var logShortcuts: Bool { didSet { defaults.set(logShortcuts, forKey: "capture.shortcuts") } }
    /// The microphone's unique ID, or empty for none.
    @Published var micID: String {
        didSet { defaults.set(micID, forKey: "capture.mic"); if isOpen && !isCapturing { meter.start(deviceID: micID) } }
    }
    /// The Mac's own sound (apps, alerts), not demo it's.
    @Published var systemAudio: Bool { didSet { defaults.set(systemAudio, forKey: "capture.systemAudio") } }
    let meter = MicMeter()
    /// The camera's unique ID, or empty for none. Recorded to its own file beside each screen clip.
    @Published var cameraID: String {
        didSet {
            defaults.set(cameraID, forKey: "capture.camera")
            if !cameraID.isEmpty { defaults.set(cameraID, forKey: "capture.cameraLast") }
            if isOpen && !isCapturing { startCamera() }
        }
    }
    let camera = CameraRecorder()
    /// With the screen off, the camera records a talking-head take from the editor's playhead.
    var cameraOnly: Bool { !screenOn && cameraName != nil }
    /// This recording records the camera, fixed when it starts.
    private var recordsCamera = false
    private var withoutCamera = false
    private var cameraTakes: [(file: URL, start: Int)] = []
    private var cameraMark: CMTime = .invalid
    /// The bar records narration in the editor (mic only, no screen) rather than a screen clip.
    /// Records the screen. Off, the bar records the camera, mic and Mac's sound over the edit, from the
    /// playhead, with the editor playing silently (Record Camera…, Record Narration…).
    @Published var screenOn = true {
        didSet {
            region.isVisible = area == .region && isOpen && screenOn
            updateOutline()
            if !screenOn && isOpen { EditorModel.shared.player.pause() }
        }
    }
    var narrating: Bool { !screenOn }

    /// The display Whole Screen records; 0 means the one the capture bar is on.
    @Published var displayID: UInt32 = UInt32(defaults.integer(forKey: "capture.display")) {
        didSet { defaults.set(Int(displayID), forKey: "capture.display"); updateOutline() }
    }

    /// The display Whole Screen records: the one chosen, if it's still connected, else the bar's.
    var chosenScreen: NSScreen {
        NSScreen.screens.first { $0.displayID == displayID } ?? CaptureCoordinator.shared.screen ?? NSScreen.withMouse
    }

    /// Outlines every display; hovering one highlights it, clicking it records it, Esc cancels.
    func pickDisplay() {
        guard !isCapturing else { return }
        DisplayOutline.shared.pick(current: chosenScreen.displayID) { [weak self] id in
            guard let self else { return }
            if let id { self.displayID = id; self.area = .display }
            self.updateOutline()
        }
    }

    /// The outline around the display Whole Screen records, while the bar is open.
    func updateOutline() {
        guard !DisplayOutline.shared.picking else { return }
        if area == .display && isOpen && screenOn { DisplayOutline.shared.show(on: chosenScreen) }
        else { DisplayOutline.shared.hide() }
    }
    /// At least one source is on, so there's something to record.
    var hasSource: Bool { screenOn || cameraName != nil || micName != nil || systemAudio }
    private var systemTakes: [(file: URL, start: Int)] = []
    private let narration = NarrationRecorder()
    /// The edit frame where this narration session started, and the takes it has made.
    private var narrationStart = 0
    private var takes: [(file: URL, start: Int)] = []
    /// This recording goes ahead without the microphone, as asked.
    private var withoutMic = false
    /// The mic is muted: it keeps recording, but the spans are logged beside the clip and left silent in the editor.
    @Published var micMuted = false { didSet { if micMuted != oldValue { muteChanged() } } }
    /// A small note about the mic's level, shown above the bar while recording.
    @Published var micNote: MicNote?
    private var muteSpans: [[Double]] = []
    private var micLevels: [[Double]] = []
    /// What this recording captures, fixed when it starts.
    private var recordsMic = false, recordsSystem = false
    private var mutedSince: Double?
    private var quietFor: TimeInterval = 0
    private var heardAnything = false
    private var clipping: [Date] = []
    private var warned: Set<MicNote> = []
    @Published var elapsed: TimeInterval = 0
    @Published var clipCount = 0
    @Published var message: String?
    @Published var needsPermission = false
    /// Shortcuts are on but macOS hasn't allowed demo it to see key presses yet.
    @Published var needsInputMonitoring = false
    /// A permission to settle before recording starts: the bar asks, and nothing records until it's answered.
    @Published var gate: Permissions.Kind?
    @Published var dontAskInput = false
    /// This recording goes ahead without shortcuts, as asked.
    private var withoutShortcuts = false
    private var screenTried = false

    let region = RegionOverlay()
    private(set) var isOpen = false
    private var stream: SCStream?
    private var recording: SCRecordingOutput?
    private var recordingDone: CheckedContinuation<Void, Never>?
    private var clips: [URL] = []
    private var folder: URL?
    private var ticker: Timer?
    private var windowWatch: Timer?
    private var capturedWindows: Set<CGWindowID> = []
    private var countdownTask: Task<Void, Never>?
    private var segmentStart: Date?
    private var banked: TimeInterval = 0
    private let input = InputLog()
    private let sink = FrameSink()

    override init() {
        area = CaptureArea(rawValue: defaults.string(forKey: "capture.area") ?? "") ?? .region
        preset = CapturePreset(rawValue: defaults.string(forKey: "capture.preset") ?? "") ?? .social
        countdownEnabled = defaults.object(forKey: "capture.countdown") as? Bool ?? true
        showCursor = defaults.object(forKey: "capture.cursor") as? Bool ?? true
        logClicks = defaults.object(forKey: "capture.clicks") as? Bool ?? true
        logShortcuts = defaults.object(forKey: "capture.shortcuts") as? Bool ?? true
        micID = defaults.string(forKey: "capture.mic") ?? ""
        systemAudio = defaults.object(forKey: "capture.systemAudio") as? Bool ?? false
        cameraID = defaults.string(forKey: "capture.camera") ?? ""
        super.init()
        camera.lost = { [weak self] in self?.cameraLost() }
        sink.level = { [weak self] peak in Task { @MainActor in self?.meter.take(peak) } }
        NotificationCenter.default.addObserver(forName: .demoItCaptureKeysChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isOpen == true { self?.registerHotKeys() } }
        }
        region.apply(preset: preset)
    }

    var isCapturing: Bool {
        switch phase {
        case .recording, .paused, .starting, .finishing: true
        default: false
        }
    }

    // MARK: Session

    func open() {
        isOpen = true
        region.validate(preferring: NSScreen.withMouse)
        region.isVisible = area == .region && screenOn
        updateOutline()
        registerHotKeys()
        meter.start(deviceID: micID)
        startCamera()
    }

    // MARK: Camera

    /// The chosen camera's name, or nil for none (or one that's been unplugged).
    var cameraName: String? { cameraID.isEmpty ? nil : AVCaptureDevice(uniqueID: cameraID)?.localizedName }

    func toggleCamera() {
        guard !isCapturing else { return }
        if cameraName != nil { cameraID = ""; return }
        let last = defaults.string(forKey: "capture.cameraLast") ?? ""
        cameraID = AVCaptureDevice(uniqueID: last) != nil ? last : (AVCaptureDevice.default(for: .video)?.uniqueID ?? "")
        if cameraID.isEmpty { message = "No camera is connected." }
    }

    func allowCamera() {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { ok in
                Task { @MainActor [weak self] in if ok { self?.startCamera() } }
            }
        } else {
            Permissions.openSettings(.camera)
        }
    }

    /// Runs the chosen camera for the bubble while the bar is open; it records only while recording.
    func startCamera() {
        guard isOpen, cameraName != nil, Permissions.granted(.camera) else { stopCamera(); return }
        do {
            if camera.deviceID != cameraID || !camera.running { try camera.start(deviceID: cameraID, quality: .current) }
            if defaults.object(forKey: "camera.showBubble") as? Bool ?? true {
                CameraBubble.shared.show(session: camera.session, recorder: camera)
            } else {
                CameraBubble.shared.hide()
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func stopCamera() {
        camera.stop()
        CameraBubble.shared.hide()
    }

    /// The camera went away: what it recorded is kept, the screen carries on.
    private func cameraLost() {
        CameraBubble.shared.hide()
        guard recordsCamera else { return }
        recordsCamera = false
        message = "The camera disconnected. What it recorded so far is kept; the screen keeps recording."
        Task { if let file = await camera.end() { self.keepCamera(file) } }
    }

    private func keepCamera(_ file: URL) {
        guard let take = pendingCameraStart else { return }
        cameraTakes.append((file, take))
        pendingCameraStart = nil
    }
    private var pendingCameraStart: Int?

    /// The capture shortcuts, as set in Settings › Keyboard.
    private func registerHotKeys() {
        HotKeys.shared.unregisterAll()
        let actions: [(UInt32, CaptureCommand, @MainActor () -> Void)] = [
            (1, .record, { [weak self] in self?.recordOrStop() }),
            (2, .clipBreak, { [weak self] in self?.clipBreak() }),
            (3, .pause, { [weak self] in self?.pauseOrResume() }),
            (4, .mute, { [weak self] in self?.toggleMute() }),
        ]
        for (id, command, action) in actions {
            guard let shortcut = CaptureKeys.shared.shortcut(command) else { continue }
            HotKeys.shared.register(id, key: Int(shortcut.code), modifiers: shortcut.carbonModifiers, action: action)
        }
    }

    /// The chosen microphone's name, or nil for none (or one that's been unplugged).
    var micName: String? { micID.isEmpty ? nil : AVCaptureDevice(uniqueID: micID)?.localizedName }

    // MARK: Microphone mute and level notes

    /// Before recording, the mic button turns the mic on or off, like the other sources.
    func toggleMic() {
        guard !isCapturing else { toggleMute(); return }
        if micName != nil {
            defaults.set(micID, forKey: "capture.micLast")
            micID = ""
            AccessibilityNotification.Announcement("Microphone off").post()
            return
        }
        let last = defaults.string(forKey: "capture.micLast") ?? ""
        if AVCaptureDevice(uniqueID: last) != nil { micID = last; micMuted = false } else { toggleMute(); return }
        AccessibilityNotification.Announcement("Microphone on").post()
    }

    /// Click on the mic: mutes or unmutes it, or with no mic chosen, turns on the Mac's default one.
    func toggleMute() {
        if micName == nil {
            guard let device = AVCaptureDevice.default(for: .audio) else { return }
            micID = device.uniqueID
            micMuted = false
            AccessibilityNotification.Announcement("Microphone on, \(device.localizedName)").post()
            return
        }
        micMuted.toggle()
        AccessibilityNotification.Announcement(micMuted ? "Microphone muted" : "Microphone on").post()
    }

    /// Seconds into the clip being recorded, or nil when nothing is recording.
    private var clipTime: Double? {
        guard phase == .recording, recording != nil || narrating, let segmentStart else { return nil }
        return Date().timeIntervalSince(segmentStart)
    }

    private func muteChanged() {
        if micMuted {
            if let t = clipTime { mutedSince = t }
        } else {
            if micNote == .muted { micNote = nil }
            if let start = mutedSince, let t = clipTime, t > start { muteSpans.append([start, t]) }
            mutedSince = nil
        }
    }

    /// Writes what the clip's sound holds beside it, as `Clip 01.audio.json` (see `RecordedSound`).
    private func saveMuteSpans(for clip: URL, endingAt end: Double) {
        if let start = mutedSince, end > start { muteSpans.append([start, end]) }
        mutedSince = nil
        defer { muteSpans = []; micLevels = [] }
        guard recordsMic || recordsSystem else { return }
        let sound = RecordedSound(mic: recordsMic, system: recordsSystem, mutes: muteSpans,
                                  micLevels: recordsMic && recordsSystem ? micLevels : [])
        guard let data = try? JSONEncoder().encode(sound) else { return }
        try? data.write(to: clip.deletingPathExtension().appendingPathExtension("audio.json"), options: .atomic)
    }

    /// Called four times a second while recording: notices a mic that stays very quiet, or clips.
    private func watchLevel() {
        guard phase == .recording, recordsMic else { return }
        let (peak, clips) = meter.read()
        if let t = clipTime { micLevels.append([(t * 100).rounded() / 100, Double(peak)]) }
        guard !micMuted, defaults.object(forKey: "capture.quietWarning") as? Bool ?? true else { quietFor = 0; return }
        // Very quiet: even the loudest moment stays below −40 dB for 8 seconds.
        if peak < 0.01 { quietFor += 0.25 } else { quietFor = 0 }
        if peak > 0 { heardAnything = true }
        // Nothing at all, not even room noise, usually means the wrong mic (a closed laptop's built-in mic
        // is silent), so say that rather than "move closer". Checked sooner, at 4 seconds.
        if quietFor >= 4 && !heardAnything && !warned.contains(.silent) { warned.insert(.silent); micNote = .silent }
        if quietFor >= 8 && heardAnything && !warned.contains(.quiet) { warned.insert(.quiet); micNote = .quiet }
        if peak > 0.03 && (micNote == .quiet || micNote == .silent) { micNote = nil }
        // Clipping: hitting full scale three or more times within two seconds.
        let now = Date()
        clipping = clipping.filter { now.timeIntervalSince($0) < 2 } + Array(repeating: now, count: clips)
        if clipping.count >= 3 && !warned.contains(.clipping) { warned.insert(.clipping); micNote = .clipping }
    }

    /// Opens the bar to record narration over the edit, from the playhead. The editor stays in front.
    func openNarration() {
        guard !isCapturing else { return }
        screenOn = false
        if cameraName != nil { cameraID = "" }
        if micName == nil { toggleMute() }
        if !isOpen { CaptureCoordinator.shared.show() }
    }

    /// Opens the bar to record the screen, with the camera and mic as last used.
    func openScreen() {
        guard !isCapturing else { return }
        screenOn = true
        if !isOpen { CaptureCoordinator.shared.show() }
    }

    /// Opens the bar to record the camera (and the mic, on its own row) from the playhead, for a
    /// talking-head piece. The editor stays in front.
    func openCameraTake() {
        guard !isCapturing else { return }
        screenOn = false
        if cameraName == nil { toggleCamera() }
        if micName == nil { toggleMute() }
        if !isOpen { CaptureCoordinator.shared.show() }
    }

    func toggleScreen() {
        guard !isCapturing else { return }
        screenOn.toggle()
        AccessibilityNotification.Announcement(screenOn ? "Screen on" : "Screen off").post()
    }

    func toggleSystemAudio() {
        guard !isCapturing else { return }
        systemAudio.toggle()
        AccessibilityNotification.Announcement(systemAudio ? "Computer sound on" : "Computer sound off").post()
    }

    func close(recorded: Bool = false) {
        guard !isCapturing else { return }
        countdownTask?.cancel()
        phase = .idle
        isOpen = false
        // The next time the bar opens on its own (from the welcome window), it records the screen.
        screenOn = true
        meter.stop()
        stopCamera()
        micNote = nil
        region.isVisible = false
        DisplayOutline.shared.hide()
        HotKeys.shared.unregisterAll()
        CaptureCoordinator.shared.hide()
        if !recorded { NotificationCenter.default.post(name: .demoItCaptureClosed, object: nil) }
    }

    func recordOrStop() {
        switch phase {
        case .idle: record()
        case .countdown: cancelCountdown()
        case .recording, .paused: stop()
        default: break
        }
    }

    func record(skippingMic: Bool = false) {
        guard phase == .idle else { return }
        message = nil
        withoutShortcuts = false
        withoutMic = skippingMic
        guard hasSource else { message = "Turn on the screen, camera, mic or computer sound to record."; return }
        if narrating {
            if cameraName != nil && !withoutCamera && !Permissions.granted(.camera) { gate = .camera; return }
            if micName != nil && !skippingMic && !Permissions.granted(.microphone) { gate = .microphone; return }
            if systemAudio && !screenTried && !Permissions.granted(.screen) { gate = .screen; return }
            proceed()
            return
        }
        if cameraName != nil && !withoutCamera && !Permissions.granted(.camera) { gate = .camera; return }
        if !screenTried && !Permissions.granted(.screen) { gate = .screen; return }
        if !skippingMic && micName != nil && !Permissions.granted(.microphone) { gate = .microphone; return }
        if logShortcuts && !Permissions.granted(.input) {
            if Permissions.skipInputPrompt { withoutShortcuts = true } else { gate = .input; return }
        }
        proceed()
    }

    // MARK: Permission check before recording

    func gateOpenSettings() {
        guard let gate else { return }
        if gate == .camera && AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.gate = nil
                    if granted { self.startCamera(); self.record() } else { self.gate = .camera }
                }
            }
            return
        }
        if gate == .microphone && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            // The first time, macOS asks in its own dialog; a yes goes straight on to recording.
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.gate = nil
                    if granted { self.meter.start(deviceID: self.micID); self.record() } else { self.gate = .microphone }
                }
            }
            return
        }
        Permissions.openSettings(gate)
    }

    /// Screen Recording: macOS sometimes reports it as off when it isn't, so this tries anyway.
    func gateTryAnyway() {
        gate = nil
        screenTried = true
        record()
    }

    func gateRecordWithoutShortcuts() {
        if dontAskInput { Permissions.skipInputPrompt = true }
        gate = nil
        withoutShortcuts = true
        proceed()
    }

    func gateRecordWithoutMic() {
        gate = nil
        record(skippingMic: true)
    }

    func gateRecordWithoutCamera() {
        gate = nil
        withoutCamera = true
        record(skippingMic: withoutMic)
    }

    func gateCancel() { gate = nil; withoutCamera = false }

    private func proceed() {
        guard countdownEnabled else { Task { await begin() }; return }
        countdownTask = Task { [weak self] in
            for n in stride(from: 3, through: 1, by: -1) {
                guard let self, !Task.isCancelled else { return }
                self.phase = .countdown(n)
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, !Task.isCancelled else { return }
            await self.begin()
        }
    }

    func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        phase = .idle
    }

    private func beginNarration() async {
        phase = .starting
        do {
            meter.stop()
            recordsMic = micName != nil && !withoutMic
            if recordsMic { try narration.start(deviceID: micID) { [weak self] peak in self?.meter.take(peak) } }
            recordsSystem = systemAudio
            if recordsSystem { try await startSystemAudio() }
            recordsCamera = cameraName != nil && camera.running && !withoutCamera
            guard recordsMic || recordsSystem || recordsCamera else { throw CaptureError.nothingToRecord }
            folder = try makeSessionFolder(prefix: recordsCamera ? "Camera" : "Narration")
            clips = []
            takes = []
            cameraTakes = []
            systemTakes = []
            clipCount = 0
            banked = 0
            let editor = EditorModel.shared
            narrationStart = editor.frame
            // The edit plays along, silent, so the mic doesn't pick it up.
            editor.player.isMuted = true
            editor.player.play()
            try startClip()
            phase = .recording
            startTicker()
            warned = []
            quietFor = 0
            heardAnything = false
            micNote = micMuted ? .muted : nil
        } catch {
            narration.stop()
            try? await stream?.stopCapture()
            stream = nil
            phase = .idle
            message = error.localizedDescription
        }
    }

    /// The Mac's sound with the screen off: a stream of the display that keeps only its sound. The
    /// picture is a tiny, once-a-second placeholder that the editor never shows.
    private func startSystemAudio() async throws {
        // All windows, on screen or not, so one that comes forward later isn't seen either.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw CaptureError.noDisplay }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let config = SCStreamConfiguration()
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        // Every other app's sound, but none of their windows: macOS marks each window a stream can see
        // (in macOS 26 the mark replaces its close, minimize and zoom buttons), and a sound-only stream
        // has no reason to see any.
        let others = content.applications.filter { $0.processID != ownPID }
        let othersWindows = content.windows.filter { $0.owningApplication.map { $0.processID != ownPID } ?? true }
        let filter = SCContentFilter(display: display, including: others, exceptingWindows: othersWindows)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
        try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
        try await stream.startCapture()
        self.stream = stream
    }

    private func begin() async {
        if narrating { await beginNarration(); return }
        phase = .starting
        recordsCamera = cameraName != nil && camera.running && !withoutCamera
        cameraTakes = []
        // Try the capture first: the preflight answer can be stale, and ScreenCaptureKit's own check is the one that counts.
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let (filter, config) = try makeFilter(content: content)
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
            // ScreenCaptureKit wants a receiver for each kind of sample it captures; the recording output
            // writes the file either way. The microphone's samples also drive the level meter.
            if config.capturesAudio { try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue) }
            recordsMic = config.captureMicrophone
            recordsSystem = config.capturesAudio
            if config.captureMicrophone {
                try stream.addStreamOutput(sink, type: .microphone, sampleHandlerQueue: sink.queue)
                meter.stop()
            }
            self.stream = stream
            try await stream.startCapture()
            folder = try makeSessionFolder()
            clips = []
            clipCount = 0
            banked = 0
            try startClip()
            phase = .recording
            startTicker()
            warned = []
            quietFor = 0
            heardAnything = false
            micNote = (micMuted && micName != nil && !withoutMic) ? .muted : nil
            if area == .region { watchWindows() }
        } catch {
            stream = nil
            phase = .idle
            report(error)
        }
    }

    func pauseOrResume() {
        switch phase {
        case .recording: pause()
        case .paused: resume()
        default: break
        }
    }

    /// Pausing ends the current clip. Resuming starts the next clip, so every pause is also a clip boundary.
    func pause() {
        guard phase == .recording else { return }
        banked += segmentStart.map { Date().timeIntervalSince($0) } ?? 0
        segmentStart = nil
        phase = .paused
        if narrating { EditorModel.shared.player.pause() }
        Task { await endClip() }
    }

    func resume() {
        guard phase == .paused else { return }
        do {
            if narrating { EditorModel.shared.player.play() }
            try startClip()
            phase = .recording
        } catch { report(error) }
    }

    func clipBreak() {
        guard phase == .recording else { return }
        Task {
            banked += segmentStart.map { Date().timeIntervalSince($0) } ?? 0
            await endClip()
            do { try startClip() } catch { report(error) }
        }
    }

    func stop() {
        guard phase == .recording || phase == .paused else { return }
        phase = .finishing
        ticker?.invalidate()
        Task {
            await endClip()
            try? await stream?.stopCapture()
            stream = nil
            withoutCamera = false
            if narrating {
                narration.stop()
                let editor = EditorModel.shared
                editor.player.pause()
                editor.player.isMuted = false
                let made = takes
                let filmed = cameraTakes
                let heard = systemTakes
                takes = []
                cameraTakes = []
                systemTakes = []
                phase = .idle
                elapsed = 0
                micNote = nil
                close(recorded: true)
                await editor.addSounds(heard)
                // The camera and its mic land linked, so they move together.
                await editor.addCameraTakes(filmed, narration: made)
                // Opened from the welcome window, or the editor was hidden: show it with the new takes.
                NotificationCenter.default.post(name: .demoItCaptureFinished, object: [URL]())
                return
            }
            let finished = clips
            phase = .idle
            elapsed = 0
            micNote = nil
            if isOpen { meter.start(deviceID: micID) }
            windowWatch?.invalidate()
            windowWatch = nil
            close(recorded: !finished.isEmpty)
            if !finished.isEmpty {
                NotificationCenter.default.post(name: .demoItCaptureFinished, object: finished)
                NSApp.activate()
            }
        }
    }

    // MARK: Clips

    private func startClip() throws {
        if narrating {
            guard let folder else { return }
            clipCount += 1
            let at = narrationStart + Int((banked * Double(frameRate)).rounded())
            if recordsCamera {
                pendingCameraStart = at
                camera.begin(folder.appendingPathComponent(String(format: "Camera %02d.mov", clipCount)), at: CMClockGetTime(camera.clock))
            }
            if recordsMic {
                let url = try narration.begin(folder.appendingPathComponent(String(format: "Narration %02d", clipCount)))
                clips.append(url)
                takes.append((url, at))
            }
            if recordsSystem, let stream {
                let url = folder.appendingPathComponent(String(format: "Computer Sound %02d.mov", clipCount))
                let configuration = SCRecordingOutputConfiguration()
                configuration.outputURL = url
                configuration.outputFileType = .mov
                let output = SCRecordingOutput(configuration: configuration, delegate: self)
                try stream.addRecordingOutput(output)
                recording = output
                systemTakes.append((url, at))
            }
            segmentStart = Date()
            muteSpans = []
            micLevels = []
            mutedSince = micMuted ? 0 : nil
            return
        }
        guard let stream, let folder else { return }
        clipCount += 1
        let url = folder.appendingPathComponent(String(format: "Clip %02d.mov", clipCount))
        let configuration = SCRecordingOutputConfiguration()
        configuration.outputURL = url
        configuration.outputFileType = .mov
        configuration.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: configuration, delegate: self)
        if recordsCamera {
            // Both start from this moment; the camera file notes how far after it its first frame came.
            camera.begin(CameraTake.camera(for: url), at: CMClockGetTime(camera.clock))
        }
        try stream.addRecordingOutput(output)
        recording = output
        clips.append(url)
        segmentStart = Date()
        muteSpans = []
        micLevels = []
        mutedSince = micMuted ? 0 : nil
        let keysAllowed = input.start(clip: url, region: area == .region ? region.captureRect : nil,
                                      clicks: logClicks, shortcuts: logShortcuts && !withoutShortcuts)
        if keysAllowed { needsInputMonitoring = false }
        if logShortcuts && !withoutShortcuts && !keysAllowed && !needsInputMonitoring {
            needsInputMonitoring = true
            message = "To show shortcuts, turn on demo it under Input Monitoring. Clicks are still recorded."
        }
    }

    private func endClip() async {
        if recordsCamera, let file = await camera.end(), narrating { keepCamera(file) }
        if narrating {
            if recordsMic {
                narration.end()
                if let take = clips.last {
                    saveMuteSpans(for: take, endingAt: segmentStart.map { Date().timeIntervalSince($0) } ?? 0)
                }
            }
            if let stream, let output = recording {
                recording = nil
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    recordingDone = done
                    do { try stream.removeRecordingOutput(output) } catch {
                        recordingDone = nil
                        done.resume()
                    }
                }
            }
            return
        }
        guard let stream, let output = recording else { return }
        input.finish()
        if let clip = clips.last {
            saveMuteSpans(for: clip, endingAt: segmentStart.map { Date().timeIntervalSince($0) } ?? 0)
        }
        recording = nil
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            recordingDone = done
            do { try stream.removeRecordingOutput(output) } catch {
                recordingDone = nil
                done.resume()
                report(error)
            }
        }
    }

    // MARK: Filters

    private func makeFilter(content: SCShareableContent) throws -> (SCContentFilter, SCStreamConfiguration) {
        // Record the display the region is on, or for the other modes the one the capture bar is on.
        let screen = area == .display ? chosenScreen
            : (area == .region ? region.screen : nil) ?? CaptureCoordinator.shared.screen ?? NSScreen.withMouse
        let screenID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == screenID }) ?? content.displays.first else {
            throw CaptureError.noDisplay
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ours = content.applications.filter { $0.processID == ownPID }
        let scale = screen.backingScaleFactor
        let config = SCStreamConfiguration()
        config.showsCursor = showCursor
        // Sound goes into the same file as the picture, so they share one clock and stay in sync.
        // The recording output keeps system audio and the microphone as separate audio tracks.
        config.capturesAudio = systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        if !withoutMic, micName != nil, Permissions.granted(.microphone) {
            config.captureMicrophone = true
            config.microphoneCaptureDeviceID = micID
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 6

        switch area {
        case .display:
            config.width = even(CGFloat(display.width) * scale)
            config.height = even(CGFloat(display.height) * scale)
            return (SCContentFilter(display: display, excludingApplications: ours, exceptingWindows: []), config)
        case .region:
            // Keep the rectangle on its own display.
            let rect = region.captureRect.intersection(screen.frame).integral
            guard !rect.isNull, rect.width > 1, rect.height > 1 else { throw CaptureError.noDisplay }
            // ScreenCaptureKit wants the rectangle in the display's own points, measured from its top-left corner.
            config.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY,
                                       width: rect.width, height: rect.height)
            config.width = even(rect.width * scale)
            config.height = even(rect.height * scale)
            return (regionFilter(display: display, content: content, rect: rect), config)
        case .window:
            guard let window = frontWindow(in: content, excluding: ownPID) else { throw CaptureError.noWindow }
            config.width = even(window.frame.width * scale)
            config.height = even(window.frame.height * scale)
            return (SCContentFilter(desktopIndependentWindow: window), config)
        }
    }

    /// Captures only the windows that overlap the region, not the whole display. macOS marks every window a stream
    /// captures (in macOS 26 the mark replaces the window's close, minimize and zoom buttons), so a display-wide
    /// filter marked every window on the screen even though only the region was recorded.
    private func regionFilter(display: SCDisplay, content: SCShareableContent, rect: CGRect) -> SCContentFilter {
        let windows = regionWindows(content: content, rect: rect)
        capturedWindows = Set(windows.map(\.windowID))
        return SCContentFilter(display: display, including: windows)
    }

    /// On-screen windows of other apps whose frame overlaps the region, including the desktop picture.
    private func regionWindows(content: SCShareableContent, rect: CGRect) -> [SCWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        // SCWindow frames are in global display points measured from the top-left of the main display.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let flipped = CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        return content.windows.filter { window in
            window.isOnScreen && window.owningApplication?.processID != ownPID && window.frame.intersects(flipped)
        }
    }

    /// Windows move and open while recording, so the region's window list is refreshed once a second.
    private func watchWindows() {
        windowWatch?.invalidate()
        windowWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshRegionWindows() }
        }
    }

    private func refreshRegionWindows() async {
        guard let stream, area == .region, phase == .recording || phase == .paused,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
        let screen = region.screen ?? NSScreen.withMouse
        let screenID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == screenID }) ?? content.displays.first else { return }
        let rect = region.captureRect.intersection(screen.frame).integral
        let windows = regionWindows(content: content, rect: rect)
        let ids = Set(windows.map(\.windowID))
        guard ids != capturedWindows else { return }
        capturedWindows = ids
        try? await stream.updateContentFilter(SCContentFilter(display: display, including: windows))
    }

    /// The frontmost normal window that belongs to another app.
    private func frontWindow(in content: SCShareableContent, excluding pid: pid_t) -> SCWindow? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? pid_t) != pid,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let window = content.windows.first(where: { $0.windowID == number }) else { continue }
            return window
        }
        return nil
    }

    private func even(_ value: CGFloat) -> Int { max(2, Int(value.rounded()) / 2 * 2) }

    private func makeSessionFolder(prefix: String = "Recording") throws -> URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stamp = formatter.string(from: Date())
        let url = movies.appendingPathComponent("demo it", isDirectory: true)
            .appendingPathComponent("\(prefix) \(stamp)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.elapsed = self.banked + (self.segmentStart.map { Date().timeIntervalSince($0) } ?? 0)
                self.watchLevel()
            }
        }
    }

    private func report(_ error: Error) {
        NSLog("demo it: capture failed: %@ (%@ %ld)", error.localizedDescription, (error as NSError).domain, (error as NSError).code)
        if (error as? SCStreamError)?.code == .userDeclined {
            // Asking registers demo it in Screen & System Audio Recording, so there is a switch to turn on.
            _ = CGRequestScreenCaptureAccess()
            askForPermission()
        } else {
            message = error.localizedDescription
        }
    }

    private func askForPermission() {
        needsPermission = true
        message = "Turn on demo it under Screen & System Audio Recording, then quit and reopen demo it."
    }

    func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

enum CaptureError: LocalizedError {
    case noDisplay, noWindow, nothingToRecord
    var errorDescription: String? {
        switch self {
        case .nothingToRecord: "Turn on the camera, mic or computer sound to record."
        case .noDisplay: "Can’t find a display to record."
        case .noWindow: "Click the window you want to record, then press Record."
        }
    }
}

extension CaptureModel: SCStreamDelegate, SCRecordingOutputDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            self.report(error)
            if self.isCapturing { self.stop() }
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            self.recordingDone?.resume()
            self.recordingDone = nil
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in
            self.report(error)
            self.recordingDone?.resume()
            self.recordingDone = nil
        }
    }
}

/// ScreenCaptureKit needs a screen output on the stream; the movie itself comes from SCRecordingOutput.
final class FrameSink: NSObject, SCStreamOutput {
    let queue = DispatchQueue(label: "demo it frame sink")
    /// The microphone's loudest sample in each buffer, for the level meter.
    nonisolated(unsafe) var level: (Float) -> Void = { _ in }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .microphone { level(AudioLevel.peak(sampleBuffer)) }
    }
}

// MARK: - Input events (editable metadata, never typed text)

struct InputEvent: Codable {
    var seconds: Double
    var kind: String          // "click" or "shortcut"
    var x: Double?            // 0...1 across the captured region, from the left
    var y: Double?            // 0...1 down the captured region, from the top
    var keys: String?         // e.g. "⌘B". Only recorded when ⌘, ⌃ or ⌥ is held, so typed text is never kept.
    /// Clicks: modifier keys held during the click, e.g. "⇧" or "⌥⌘".
    var modifiers: String? = nil
    /// Clicks: the button was moved more than a few points before it came up.
    var drag: Bool? = nil
    /// Clicks: when the button came up, in seconds like `seconds`.
    var until: Double? = nil
}

@MainActor
final class InputLog {
    private var monitors: [Any] = []
    private var events: [InputEvent] = []
    private var start = Date()
    private var clip: URL?
    private var region: CGRect?

    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?

    /// Starts logging. Returns false when shortcuts are wanted but macOS doesn't allow listening to keys yet
    /// (Input Monitoring); asking also adds demo it to that list in System Settings.
    @discardableResult
    func start(clip: URL, region: CGRect?, clicks: Bool, shortcuts: Bool) -> Bool {
        finish()
        self.clip = clip
        self.region = region ?? NSScreen.main?.frame
        start = Date()
        events = []
        if clicks, let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp], handler: { [weak self] event in
            let point = NSEvent.mouseLocation
            let down = event.type == .leftMouseDown
            let mods = InputLog.modifierLabel(event.modifierFlags)
            MainActor.assumeIsolated { if down { self?.click(at: point, modifiers: mods) } else { self?.release(at: point, modifiers: mods) } }
        }) { monitors.append(m) }
        guard shortcuts else { return true }
        // A listen-only event tap: it sees key presses in other apps once the person allows demo it under
        // Privacy & Security › Input Monitoring. It can't change or block them.
        guard CGPreflightListenEventAccess() else {
            CGRequestListenEventAccess()
            return false
        }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            if type == .keyDown, let refcon, let text = InputLog.label(for: event) {
                let log = Unmanaged<InputLog>.fromOpaque(refcon).takeUnretainedValue()
                MainActor.assumeIsolated { log.shortcut(text) }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = port
        tapSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    /// What a key press shows as, or nil when it isn't a shortcut. Only presses with ⌘, ⌃ or ⌥, or a few
    /// named keys (Return, Escape, Tab), are kept, so typed text is never recorded; nothing is kept while
    /// a password field has secure input on.
    nonisolated static func label(for event: CGEvent) -> String? {
        if IsSecureEventInputEnabled() { return nil }
        let flags = event.flags
        let command = flags.contains(.maskCommand), control = flags.contains(.maskControl)
        let option = flags.contains(.maskAlternate), shift = flags.contains(.maskShift)
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let named: [Int: String] = [36: "↩", 76: "↩", 53: "⎋", 48: "⇥", 51: "⌫", 117: "⌦", 49: "Space",
                                    123: "←", 124: "→", 125: "↓", 126: "↑"]
        let alone: Set<Int> = [36, 76, 53, 48]
        guard command || control || option || alone.contains(code) else { return nil }
        var key = named[code]
        if key == nil {
            // The key's own character, without the modifiers' effect (⌥ would otherwise give ∑ for W).
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let plain = event.copy()
            plain?.flags = []
            plain?.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
            key = String(utf16CodeUnits: chars, count: length).uppercased()
        }
        guard let key, !key.isEmpty, key.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        var label = ""
        if control { label += "⌃" }
        if option { label += "⌥" }
        if shift { label += "⇧" }
        if command { label += "⌘" }
        return label + key
    }

    private var pressed: (index: Int, point: CGPoint)?

    private func click(at point: CGPoint, modifiers: String) {
        guard let region, region.contains(point) else { pressed = nil; return }
        events.append(InputEvent(seconds: Date().timeIntervalSince(start), kind: "click",
                                 x: (point.x - region.minX) / region.width,
                                 y: (region.maxY - point.y) / region.height, keys: nil,
                                 modifiers: modifiers.isEmpty ? nil : modifiers))
        pressed = (events.count - 1, point)
    }

    /// The button came up: note how long it was held, whether it moved, and any modifier pressed meanwhile
    /// (⇧ pressed partway through a drag, say).
    private func release(at point: CGPoint, modifiers: String) {
        guard let (index, from) = pressed, events.indices.contains(index) else { return }
        pressed = nil
        events[index].until = Date().timeIntervalSince(start)
        if hypot(point.x - from.x, point.y - from.y) > 4 { events[index].drag = true }
        if events[index].modifiers == nil && !modifiers.isEmpty { events[index].modifiers = modifiers }
    }

    nonisolated static func modifierLabel(_ flags: NSEvent.ModifierFlags) -> String {
        var label = ""
        if flags.contains(.control) { label += "⌃" }
        if flags.contains(.option) { label += "⌥" }
        if flags.contains(.shift) { label += "⇧" }
        if flags.contains(.command) { label += "⌘" }
        return label
    }

    private func shortcut(_ keys: String) {
        events.append(InputEvent(seconds: Date().timeIntervalSince(start), kind: "shortcut", x: nil, y: nil, keys: keys))
    }

    func finish() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tap = nil
        tapSource = nil
        guard let clip else { return }
        let url = clip.deletingPathExtension().appendingPathExtension("events.json")
        if let data = try? JSONEncoder().encode(events) { try? data.write(to: url, options: .atomic) }
        self.clip = nil
    }
}

// MARK: - Global shortcuts (registered only while the capture HUD is open)

final class HotKeys {
    static let shared = HotKeys()
    fileprivate var actions: [UInt32: @MainActor () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    func register(_ id: UInt32, key: Int, modifiers: Int, action: @escaping @MainActor () -> Void) {
        install()
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x44454D4F), id: id) // "DEMO"
        if RegisterEventHotKey(UInt32(key), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr,
           let ref {
            refs.append(ref)
            actions[id] = action
        }
    }

    func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        actions = [:]
    }

    private func install() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            let id = hotKey.id
            DispatchQueue.main.async { MainActor.assumeIsolated { HotKeys.shared.actions[id]?() } }
            return noErr
        }, 1, &spec, nil, &handler)
    }
}

// MARK: - Windows

/// A borderless floating panel that never steals focus and is left out of every screen capture.
final class FloatingPanel: NSPanel {
    init(size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        // Recordings leave these out through the capture filter (every filter excludes demo it's own
        // windows), so macOS screenshots can still show the bar.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }
    override var canBecomeKey: Bool { true }
}

@MainActor
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()
    let model = CaptureModel()
    private lazy var panel: FloatingPanel = {
        let panel = FloatingPanel(size: CGSize(width: 1040, height: 340))
        panel.contentView = BarHostingView(rootView: CaptureHUD(model: model))
        // The bar sits over other apps, not in a demo it window, so it stays dark in light mode too:
        // one look to find, whatever is behind it. Its menus match.
        panel.appearance = NSAppearance(named: .darkAqua)
        return panel
    }()

    /// The display the capture bar is on.
    var screen: NSScreen? { panel.isVisible ? panel.screen : nil }

    func show() {
        let screen = NSScreen.withMouse
        let v = screen.visibleFrame
        var origin = CGPoint(x: v.midX - panel.frame.width / 2, y: v.minY + 12)
        if let saved = defaults.string(forKey: barKey(screen)) {
            let offset = NSPointFromString(saved)
            origin = CGPoint(x: v.minX + offset.x, y: v.minY + offset.y)
        }
        panel.setFrameOrigin(clamped(origin, on: screen))
        panel.orderFrontRegardless()
        model.open()
    }

    // MARK: Moving the bar

    var barOrigin: CGPoint { panel.frame.origin }

    func moveBar(by delta: CGSize, from origin: CGPoint) {
        let target = CGPoint(x: origin.x + delta.width, y: origin.y + delta.height)
        let screen = RegionOverlay.screen(containing: CGRect(origin: CGPoint(x: target.x + panel.frame.width / 2, y: target.y + 40),
                                                             size: CGSize(width: 1, height: 1))) ?? panel.screen ?? NSScreen.withMouse
        panel.setFrameOrigin(clamped(target, on: screen))
        let v = screen.visibleFrame
        defaults.set(NSStringFromPoint(CGPoint(x: panel.frame.minX - v.minX, y: panel.frame.minY - v.minY)), forKey: barKey(screen))
    }

    func resetBar() {
        let screen = panel.screen ?? NSScreen.withMouse
        let v = screen.visibleFrame
        panel.setFrameOrigin(CGPoint(x: v.midX - panel.frame.width / 2, y: v.minY + 12))
        defaults.removeObject(forKey: barKey(screen))
    }

    /// Keeps the bar itself on screen. It sits centred at the bottom of a larger, transparent panel.
    private func clamped(_ origin: CGPoint, on screen: NSScreen) -> CGPoint {
        let v = screen.visibleFrame
        let half = panel.frame.width / 2
        let x = min(max(origin.x, v.minX - half + 330), v.maxX - half - 330)
        let y = min(max(origin.y, v.minY - 8), v.maxY - 84)
        return CGPoint(x: x, y: y)
    }

    private func barKey(_ screen: NSScreen) -> String {
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        return "capture.barOffset.\(id)"
    }

    func hide() { panel.orderOut(nil) }
}

// MARK: - Region overlay

/// A border around the display Whole Screen will record, with its name, so with several displays
/// it's clear which one. It belongs to demo it, so recordings leave it out; it never takes clicks.
@MainActor
final class DisplayOutline {
    static let shared = DisplayOutline()
    private var panel: NSPanel?

    func show(on screen: NSScreen) {
        let panel = self.panel ?? {
            let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.level = .floating
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            return p
        }()
        let size = "\(Int(screen.frame.width * screen.backingScaleFactor)) × \(Int(screen.frame.height * screen.backingScaleFactor))"
        let changed = self.panel == nil || panel.frame != screen.frame || !panel.isVisible
        panel.contentView = NSHostingView(rootView: DisplayOutlineView(name: screen.localizedName, size: size,
                                                                        several: NSScreen.screens.count > 1))
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        if changed && NSScreen.screens.count > 1 {
            AccessibilityNotification.Announcement("Whole Screen records \(screen.localizedName)").post()
        }
    }

    func hide() { panel?.orderOut(nil) }

    // MARK: Choosing by clicking

    private(set) var picking = false
    private var pickPanels: [PickPanel] = []
    private var keys: Any?
    private var done: ((UInt32?) -> Void)?

    func pick(current: UInt32, done: @escaping (UInt32?) -> Void) {
        end(nil)
        hide()
        picking = true
        self.done = done
        let pickState = DisplayPickState(hovered: current)
        for screen in NSScreen.screens {
            let p = PickPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.acceptsMouseMovedEvents = true
            let id = screen.displayID
            let size = "\(Int(screen.frame.width * screen.backingScaleFactor)) × \(Int(screen.frame.height * screen.backingScaleFactor))"
            p.contentView = NSHostingView(rootView: DisplayPickView(state: pickState, id: id, name: screen.localizedName, size: size,
                                                                     choose: { [weak self] in self?.end(id) }))
            p.setFrame(screen.frame, display: true)
            p.orderFrontRegardless()
            pickPanels.append(p)
        }
        NSApp.activate()
        pickPanels.first { $0.frame.contains(NSEvent.mouseLocation) }?.makeKey()
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.picking else { return event }
            switch event.keyCode {
            case 53: self.end(nil); return nil   // Esc
            case 36, 76: self.end(pickState.hovered); return nil   // Return chooses the highlighted one
            case 48, 123, 124, 125, 126:   // Tab and arrows move the highlight
                let ids = NSScreen.screens.sorted { $0.frame.minX < $1.frame.minX }.map(\.displayID)
                let i = ids.firstIndex(of: pickState.hovered) ?? 0
                let back = event.keyCode == 123 || event.keyCode == 126 || event.modifierFlags.contains(.shift)
                pickState.hovered = ids[(i + (back ? ids.count - 1 : 1)) % ids.count]
                let name = NSScreen.screens.first { $0.displayID == pickState.hovered }?.localizedName ?? ""
                AccessibilityNotification.Announcement(name).post()
                return nil
            default: return event
            }
        }
        AccessibilityNotification.Announcement("Choose a display to record: point at one and click, or use the arrow keys and Return. Escape cancels.").post()
    }

    private func end(_ id: UInt32?) {
        guard picking else { return }
        picking = false
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        pickPanels.forEach { $0.orderOut(nil) }
        pickPanels = []
        let done = self.done
        self.done = nil
        done?(id)
    }
}

private final class PickPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
private final class DisplayPickState: ObservableObject {
    @Published var hovered: UInt32
    init(hovered: UInt32) { self.hovered = hovered }
}

private struct DisplayPickView: View {
    @ObservedObject var state: DisplayPickState
    let id: UInt32
    let name: String
    let size: String
    let choose: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let on = state.hovered == id
        ZStack {
            Color.accentColor.opacity(on ? 0.12 : 0.001)
            Rectangle().strokeBorder(Color.accentColor.opacity(on ? 1 : (contrast == .increased ? 0.7 : 0.4)), lineWidth: on ? 6 : 2)
            VStack(spacing: 6) {
                Text(on ? "Click to record \(name)" : name).font(.system(size: 20, weight: .semibold))
                Text("\(size) · Esc to cancel").font(.system(size: 13))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(on ? Color.accentColor : Color.black.opacity(0.6), in: .rect(cornerRadius: 12))
        }
        .contentShape(Rectangle())
        .onHover { if $0 { state.hovered = id } }
        .onTapGesture { choose() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Record \(name), \(size)")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { choose() }
    }
}

private struct DisplayOutlineView: View {
    let name: String
    let size: String
    let several: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack(alignment: .top) {
            Rectangle().strokeBorder(Color.accentColor.opacity(contrast == .increased ? 1 : 0.85), lineWidth: 4)
            if several {
                Text("Records \(name) · \(size)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.accentColor, in: Capsule())
                    .padding(.top, 34)
            }
        }
        .accessibilityHidden(true)
    }
}

extension NSScreen {
    var displayID: UInt32 { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 ?? 0 }

    /// The display under the pointer, which is where the person is working.
    static var withMouse: NSScreen {
        let mouse = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? main ?? screens[0]
    }
}

@MainActor
final class RegionOverlay: ObservableObject {
    enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        var name: String {
            switch self {
            case .topLeft: "top left"
            case .topRight: "top right"
            case .bottomLeft: "bottom left"
            case .bottomRight: "bottom right"
            }
        }
        var isTop: Bool { self == .topLeft || self == .topRight }
        var isRight: Bool { self == .topRight || self == .bottomRight }
        /// Position in the region's SwiftUI frame, which measures y downward.
        func point(in size: CGSize) -> CGPoint {
            CGPoint(x: isRight ? size.width : 0, y: isTop ? 0 : size.height)
        }
    }

    /// Room around the region for the corner handles' hit areas.
    static let pad: CGFloat = 12
    static let chip: CGFloat = 30
    /// The region's short side never gets smaller than this.
    static let minShortSide: CGFloat = 160
    static let fitMargin: CGFloat = 24

    @Published var size = CGSize(width: 9, height: 16)
    @Published private(set) var preset: CapturePreset = .social
    /// Pixels per point on the region's display. Kept here so the chip never has to ask the panel while it is being built.
    @Published private var scale: CGFloat = 2
    private var screenObserver: NSObjectProtocol?

    private lazy var panel: FloatingPanel = {
        let panel = FloatingPanel(size: .zero)
        panel.level = .statusBar
        panel.contentView = NSHostingView(rootView: RegionFrame(overlay: self))
        return panel
    }()

    init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.validate(preferring: NSScreen.withMouse) }
        }
    }

    /// The recorded rectangle in global AppKit coordinates (origin at the bottom left of the main display).
    var captureRect: CGRect {
        let f = panel.frame
        return CGRect(x: f.minX + Self.pad, y: f.minY + Self.pad, width: size.width, height: size.height)
    }

    /// The display that holds most of the recorded rectangle.
    var screen: NSScreen? { Self.screen(containing: captureRect) }

    static func screen(containing rect: CGRect) -> NSScreen? {
        func area(_ s: NSScreen) -> CGFloat {
            let r = s.frame.intersection(rect)
            return r.isNull ? 0 : r.width * r.height
        }
        guard let best = NSScreen.screens.max(by: { area($0) < area($1) }), area(best) > 0 else { return nil }
        return best
    }

    var isVisible = false {
        didSet { isVisible ? panel.orderFrontRegardless() : panel.orderOut(nil) }
    }

    // MARK: Geometry

    /// Where the region may go on a screen: its visible frame, less room for the chip above the region.
    private func usable(_ screen: NSScreen) -> CGRect {
        let v = screen.visibleFrame
        return CGRect(x: v.minX, y: v.minY, width: v.width, height: v.height - Self.chip)
    }

    /// The smallest width at the locked ratio, so the short side stays at least `minShortSide`.
    private func minWidth(_ aspect: CGFloat) -> CGFloat {
        aspect < 1 ? Self.minShortSide : Self.minShortSide * aspect
    }

    /// The chip's text: the ratio and the size that will be recorded, in pixels.
    var chipText: String {
        let px = "\(Int(size.width * scale)) × \(Int(size.height * scale)) px"
        return preset.ratio.isEmpty ? px : "\(preset.ratio) · \(px)"
    }

    private func fits(_ rect: CGRect) -> Bool {
        guard rect.width >= Self.minShortSide - 1, rect.height >= Self.minShortSide - 1 else { return false }
        if let aspect = preset.aspect, abs(rect.width / rect.height - aspect) > 0.02 { return false }
        return NSScreen.screens.contains { usable($0).insetBy(dx: -1, dy: -1).contains(rect) }
    }

    private func defaultRect(on screen: NSScreen, fit: Bool) -> CGRect {
        let aspect = preset.aspect ?? 16.0 / 9.0
        let area = usable(screen)
        let bounds = fit ? area.insetBy(dx: Self.fitMargin, dy: Self.fitMargin) : area
        if fit && preset.aspect == nil { return bounds.integral }
        var height = fit ? bounds.height : (screen.visibleFrame.height * 0.78).rounded()
        var width = (height * aspect).rounded()
        let widest = fit ? bounds.width : (screen.visibleFrame.width * 0.8).rounded()
        if width > widest {
            width = widest
            height = (width / aspect).rounded()
        }
        return CGRect(x: (bounds.midX - width / 2).rounded(), y: (bounds.midY - height / 2).rounded(),
                      width: width, height: height)
    }

    private func setRect(_ rect: CGRect, save: Bool) {
        size = rect.size
        scale = Self.screen(containing: rect)?.backingScaleFactor ?? NSScreen.withMouse.backingScaleFactor
        panel.setFrame(CGRect(x: rect.minX - Self.pad, y: rect.minY - Self.pad,
                              width: rect.width + Self.pad * 2, height: rect.height + Self.pad + Self.chip),
                       display: true)
        if save { defaults.set(NSStringFromRect(rect), forKey: "capture.regionFrame.\(preset.rawValue)") }
    }

    // MARK: Changes

    func apply(preset: CapturePreset) {
        self.preset = preset
        if let saved = defaults.string(forKey: "capture.regionFrame.\(preset.rawValue)") {
            let rect = NSRectFromString(saved)
            if fits(rect) { setRect(rect, save: false); return }
        }
        setRect(defaultRect(on: NSScreen.withMouse, fit: false), save: false)
    }

    /// Keeps the region if it still sits fully on a connected display, otherwise puts it back on `screen`.
    func validate(preferring screen: NSScreen) {
        if !fits(captureRect) { setRect(defaultRect(on: screen, fit: false), save: false) }
    }

    /// The largest region that fits the current display with a margin, centred.
    func fitToScreen() {
        setRect(defaultRect(on: screen ?? NSScreen.withMouse, fit: true), save: true)
    }

    func move(by delta: CGSize, from origin: CGPoint, preset: CapturePreset) {
        panel.setFrameOrigin(CGPoint(x: origin.x + delta.width, y: origin.y + delta.height))
        scale = screen?.backingScaleFactor ?? scale
        defaults.set(NSStringFromRect(captureRect), forKey: "capture.regionFrame.\(preset.rawValue)")
    }

    var origin: CGPoint { panel.frame.origin }

    /// Resizes from a corner drag. `dx` and `dy` grow the region when positive, whatever the corner.
    func drag(_ corner: Corner, from start: CGRect, dx: CGFloat, dy: CGFloat) {
        var target = CGSize(width: start.width + dx, height: start.height + dy)
        if let aspect = preset.aspect {
            // Follow whichever axis the pointer moved further along, scaled to the ratio.
            if abs(dx) >= abs(dy * aspect) { target.height = target.width / aspect } else { target.width = target.height * aspect }
        }
        resize(corner, from: start, to: target)
    }

    /// Resizes toward `target` while the corner opposite `corner` stays put, within the display's visible frame.
    func resize(_ corner: Corner, from start: CGRect, to target: CGSize) {
        let area = usable(Self.screen(containing: start) ?? NSScreen.withMouse)
        let roomX = corner.isRight ? area.maxX - start.minX : start.maxX - area.minX
        let roomY = corner.isTop ? area.maxY - start.minY : start.maxY - area.minY
        var w: CGFloat, h: CGFloat
        if let aspect = preset.aspect {
            let least = minWidth(aspect)
            w = min(max(target.width, least), max(least, min(roomX, roomY * aspect))).rounded()
            h = (w / aspect).rounded()
        } else {
            w = min(max(target.width, Self.minShortSide), max(Self.minShortSide, roomX)).rounded()
            h = min(max(target.height, Self.minShortSide), max(Self.minShortSide, roomY)).rounded()
        }
        let x = corner.isRight ? start.minX : start.maxX - w
        let y = corner.isTop ? start.minY : start.maxY - h
        setRect(CGRect(x: x, y: y, width: w, height: h), save: true)
    }

    /// Grows or shrinks by `factor`, for VoiceOver's adjustable action.
    func step(_ factor: CGFloat, from corner: Corner) {
        let start = captureRect
        resize(corner, from: start, to: CGSize(width: start.width * factor, height: start.height * factor))
    }
}

struct RegionFrame: View {
    @ObservedObject var overlay: RegionOverlay
    @State private var dragStart: (mouse: CGPoint, origin: CGPoint)?

    var body: some View {
        let s = overlay.size
        VStack(alignment: .leading, spacing: 0) {
            Label("\(overlay.chipText) · drag to move · double-click to fit",
                  systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 8).frame(height: 22)
                .background(.black.opacity(0.72), in: .rect(cornerRadius: 7))
                .frame(height: RegionOverlay.chip, alignment: .top)
                .onTapGesture(count: 2) { overlay.fitToScreen() }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { _ in
                        let mouse = NSEvent.mouseLocation
                        if dragStart == nil { dragStart = (mouse, overlay.origin) }
                        guard let start = dragStart else { return }
                        overlay.move(by: CGSize(width: mouse.x - start.mouse.x, height: mouse.y - start.mouse.y),
                                     from: start.origin, preset: CaptureCoordinator.shared.model.preset)
                    }
                    .onEnded { _ in dragStart = nil })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Recording region, \(overlay.preset.label), \(Int(s.width)) by \(Int(s.height)) points")
                .accessibilityHint("Drag to move the region. Double-click to fit it to the screen.")
                .accessibilityAction(named: "Fit to screen") { overlay.fitToScreen() }
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 3).strokeBorder(.white, lineWidth: 1.5)
                    .shadow(color: .black.opacity(0.5), radius: 1)
                // Caption safe area guide: a line only, so clicks inside the region still reach the app below.
                Line().stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .frame(height: 1)
                    .padding(.bottom, s.height * 0.26)
            }
            .frame(width: s.width, height: s.height)
            .allowsHitTesting(false)
            // Only the handles take clicks; the inside of the region stays click-through.
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(RegionOverlay.Corner.allCases, id: \.self) { corner in
                        CornerHandle(corner: corner, overlay: overlay)
                            .position(corner.point(in: s))
                    }
                }
                .frame(width: s.width, height: s.height, alignment: .topLeading)
            }
        }
        .padding(.horizontal, RegionOverlay.pad)
        .padding(.bottom, RegionOverlay.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

private struct CornerHandle: View {
    let corner: RegionOverlay.Corner
    @ObservedObject var overlay: RegionOverlay
    @State private var dragStart: (mouse: CGPoint, rect: CGRect)?

    var body: some View {
        let s = overlay.size
        RoundedRectangle(cornerRadius: 2.5)
            .fill(.white)
            .overlay(RoundedRectangle(cornerRadius: 2.5).strokeBorder(.black.opacity(0.45), lineWidth: 1))
            .frame(width: 10, height: 10)
            .shadow(color: .black.opacity(0.4), radius: 1)
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { _ in
                    let mouse = NSEvent.mouseLocation
                    if dragStart == nil { dragStart = (mouse, overlay.captureRect) }
                    guard let start = dragStart else { return }
                    overlay.drag(corner, from: start.rect,
                                 dx: (mouse.x - start.mouse.x) * (corner.isRight ? 1 : -1),
                                 dy: (mouse.y - start.mouse.y) * (corner.isTop ? 1 : -1))
                }
                .onEnded { _ in dragStart = nil })
            .accessibilityElement()
            .accessibilityLabel("Resize region, \(corner.name) corner")
            .accessibilityValue("\(Int(s.width)) by \(Int(s.height)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: overlay.step(1.05, from: corner)
                case .decrement: overlay.step(1 / 1.05, from: corner)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Fit to screen") { overlay.fitToScreen() }
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: rect.minX, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
    }
}
