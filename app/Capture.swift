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
        didSet { defaults.set(area.rawValue, forKey: "capture.area"); region.isVisible = area == .region && isOpen && screenOn; updateOutline(); reshapePreview() }
    }
    @Published var preset: CapturePreset {
        didSet { defaults.set(preset.rawValue, forKey: "capture.preset"); region.apply(preset: preset); reshapePreview() }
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
            // Turning the camera on, or choosing another, shows its preview even if the last one was closed.
            if oldValue != cameraID { previewClosed = false }
            if isOpen && !isCapturing { startCamera() }
        }
    }
    let camera = CameraRecorder()
    /// The preview was closed. It comes back when the camera is next turned on, or from the camera menu.
    @Published private(set) var previewClosed = false
    /// With the screen off, the camera records a talking-head take from the editor's playhead.
    var cameraOnly: Bool { !screenOn && cameraName != nil }
    /// This recording records the camera, fixed when it starts.
    private var recordsCamera = false
    private var withoutCamera = false
    private var cameraTakes: [(file: URL, start: Int)] = []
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

    /// The bar is on another display, or the displays changed. With no display chosen, or the chosen one unplugged,
    /// Whole Screen records the bar's, so its name in the bar and the outline follow.
    func barScreenChanged() {
        objectWillChange.send()
        // Once recording, the outline stays on the display being recorded, wherever the bar goes.
        if !isCapturing { updateOutline() }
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
    /// Writes what the stream sends into a file for each clip.
    private let recorder = ScreenRecorder()
    /// The file of the clip being recorded now. Ended clips are only in `saves`.
    private var recording: ClipWriter?
    /// The picture's size in pixels, fixed when recording starts.
    private var pictureSize = (width: 0, height: 0)
    /// Every clip's file until it's finished. A clip ends while the next one is already recording.
    private let saves = ClipSaves()
    /// The same for the camera's files.
    private let cameraSaves = ClipSaves()
    /// The stream ended on its own, so there's nothing left to stop.
    private var streamDied = false
    /// Why the recording ended before Stop was pressed, to say in the editor.
    private var endedEarly: String?
    /// From Stop until the editor has been given what was recorded, a little longer than `.finishing`.
    private(set) var isHandingOver = false
    private var clips: [URL] = []
    private var folder: URL?
    private var ticker: Timer?
    /// Saving is taking long enough after Stop to say so.
    @Published private(set) var savingSlowly = false
    private var countdownTask: Task<Void, Never>?
    private var segmentStart: Date?
    private var banked: TimeInterval = 0
    private let input = InputLog()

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
        camera.failed = { [weak self] in self?.cameraFailed() }
        recorder.level = { [weak self] peak in Task { @MainActor in self?.meter.take(peak) } }
        recorder.failed = { [weak self] clip, error in self?.clipBroke(clip, error) }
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
        previewClosed = false
        let last = defaults.string(forKey: "capture.cameraLast") ?? ""
        cameraID = AVCaptureDevice(uniqueID: last) != nil ? last : (AVCaptureDevice.default(for: .video)?.uniqueID ?? "")
        if cameraID.isEmpty { message = "No camera is connected." }
        else if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { allowCamera() }
    }

    func allowCamera() {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { ok in
                Task { @MainActor [weak self] in self?.startCamera() }
            }
        } else {
            Permissions.openSettings(.camera)
        }
    }

    /// Runs the chosen camera for the preview while the bar is open; it records only while recording.
    func startCamera() {
        guard isOpen, cameraName != nil, Permissions.granted(.camera) else {
            camera.stop()
            refreshPreview()
            return
        }
        cameraProblem = nil
        do {
            if camera.deviceID != cameraID || !camera.running { try camera.start(deviceID: cameraID, quality: .current) }
        } catch {
            cameraProblem = error.localizedDescription
        }
        refreshPreview()
    }

    /// Why the chosen camera couldn't start or stopped, for the preview to say.
    private var cameraProblem: String?

    /// The preview should be on screen: the camera is on, and the preview is neither closed nor off in Settings.
    var previewWanted: Bool {
        isOpen && !cameraID.isEmpty && !previewClosed && defaults.object(forKey: "camera.showBubble") as? Bool ?? true
    }

    /// Shows, updates or hides the preview to match the camera and the settings.
    func refreshPreview() {
        guard previewWanted else { CameraBubble.shared.hide(); return }
        guard let name = cameraName else {
            // A camera that isn't connected counts as off, unless it was just unplugged.
            if let cameraProblem { CameraBubble.shared.show(problem: cameraProblem) } else { CameraBubble.shared.hide() }
            return
        }
        guard Permissions.granted(.camera) else {
            let new = AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined
            CameraBubble.shared.show(problem: new ? "demo it needs your permission to use the camera." : "demo it isn’t allowed to use the camera. Turn it on in System Settings.",
                                     button: new ? "Allow Camera…" : "Open Settings…")
            return
        }
        if let cameraProblem { CameraBubble.shared.show(problem: cameraProblem); return }
        CameraBubble.shared.show(recorder: camera, name: name, aspect: takeAspect)
    }

    /// The cutout preview has the video's shape, which depends on what will be recorded.
    private func reshapePreview() {
        if isOpen, !isCapturing, PresenterStyle.current.removeBackground, camera.running { refreshPreview() }
    }

    func showPreview() {
        previewClosed = false
        defaults.set(true, forKey: "camera.showBubble")
        refreshPreview()
    }

    /// Hides the preview. The camera stays on and still records.
    func closePreview() {
        previewClosed = true
        CameraBubble.shared.hide()
        let words = "Camera preview hidden. The camera is still on. Show the preview again from the arrow beside the camera button."
        message = words
        AccessibilityNotification.Announcement(words).post()
    }

    func setPreviewSize(_ size: Double) {
        defaults.set(size, forKey: "camera.bubbleSize")
        objectWillChange.send()
        refreshPreview()
    }

    /// The shape of the video the camera take will land in, width over height: the open project's, or the
    /// one a new project will take from this recording.
    private var takeAspect: CGFloat {
        let edit = EditorModel.shared.edit
        if narrating || !edit.hasNoContent { return edit.canvas.aspect }
        let size = area == .region ? region.captureRect.size : chosenScreen.frame.size
        return VideoShape.fitting(size).aspect
    }

    private func stopCamera() {
        camera.stop()
        CameraBubble.shared.hide()
    }

    /// The camera went away: what it recorded is kept, the screen carries on.
    private func cameraLost() {
        cameraProblem = "The camera disconnected. Connect it again, or choose another from the arrow beside the camera button."
        refreshPreview()
        if recordsCamera {
            recordsCamera = false
            message = "The camera disconnected. What it recorded so far is kept; the screen keeps recording."
            endCamera()
        }
        // After its file has ended, so that turning the camera on again starts it afresh.
        camera.stop()
    }

    /// The camera's file broke partway through a clip. The next clip gets a new file.
    private func cameraFailed() {
        guard phase == .recording || phase == .paused else { return }
        let text = narrating ? "The camera stopped recording. Everything else is still being recorded."
                             : "The camera stopped recording this clip. The screen is still being recorded."
        message = text
        AccessibilityNotification.Announcement(text).post()
    }

    /// Ends the camera's file at once; `cameraSaves` says when it's written. The next clip's file can begin
    /// right after this: both go through the camera's queue in order.
    private func endCamera() {
        let start = narrating ? pendingCameraStart : nil
        pendingCameraStart = nil
        let token = NSObject()
        cameraSaves.begin(token)
        camera.end { [weak self] file in
            guard let self else { return }
            if let file, let start { self.cameraTakes.append((file, start)) }
            self.cameraSaves.settle(token)
        }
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
        guard phase == .recording, let segmentStart else { return nil }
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
        defer { muteSpans = [] }
        guard recordsMic || recordsSystem else { return }
        // `ClipWriter` always puts the mic first.
        let sound = RecordedSound(mic: recordsMic, system: recordsSystem, mutes: muteSpans, micLevels: [], track: recordsMic ? 0 : nil)
        guard let data = try? JSONEncoder().encode(sound) else { return }
        try? data.write(to: clip.deletingPathExtension().appendingPathExtension("audio.json"), options: .atomic)
    }

    /// Called four times a second while recording: notices a mic that stays very quiet, or clips.
    private func watchLevel() {
        guard phase == .recording, recordsMic else { return }
        let (peak, clips) = meter.read()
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
            resetSaves()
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
            EditorModel.shared.player.pause()
            EditorModel.shared.player.isMuted = false
            try? await stream?.stopCapture()
            stream = nil
            phase = .idle
            message = error.localizedDescription
        }
    }

    /// The Mac's sound with the screen off: a stream of the display whose tiny, once-a-second picture is never written.
    private func startSystemAudio() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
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
        // The whole display without demo it: the kind of filter that leaves other windows' buttons alone.
        let ours = content.applications.filter { $0.processID == ownPID }
        try await startStream(SCContentFilter(display: display, excludingApplications: ours, exceptingWindows: []), config)
    }

    /// Starts the one stream that every clip of this recording is written from.
    private func startStream(_ filter: SCContentFilter, _ config: SCStreamConfiguration) async throws {
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        recorder.reset()
        try stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: recorder.queue)
        if config.capturesAudio { try stream.addStreamOutput(recorder, type: .audio, sampleHandlerQueue: recorder.queue) }
        if config.captureMicrophone { try stream.addStreamOutput(recorder, type: .microphone, sampleHandlerQueue: recorder.queue) }
        self.stream = stream
        try await stream.startCapture()
        recorder.follow(stream)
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
            recordsMic = config.captureMicrophone
            recordsSystem = config.capturesAudio
            // From here the stream's own microphone samples drive the level meter.
            if recordsMic { meter.stop() }
            pictureSize = (config.width, config.height)
            try await startStream(filter, config)
            folder = try makeSessionFolder()
            clips = []
            resetSaves()
            clipCount = 0
            banked = 0
            try startClip()
            phase = .recording
            startTicker()
            warned = []
            quietFor = 0
            heardAnything = false
            micNote = (micMuted && micName != nil && !withoutMic) ? .muted : nil
        } catch {
            // The stream may be running even though the clip couldn't start.
            try? await stream?.stopCapture()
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
        endClip()
        phase = .paused
        if narrating { EditorModel.shared.player.pause() }
    }

    func resume() {
        guard phase == .paused else { return }
        do {
            if narrating { EditorModel.shared.player.play() }
            try startClip()
            phase = .recording
        } catch {
            if narrating { EditorModel.shared.player.pause() }
            report(error)
        }
    }

    /// Ends this clip and starts the next at the same moment; the ended one is finished in the background.
    func clipBreak() {
        // A second press right after the first would only make an empty clip.
        guard phase == .recording, let segmentStart, Date().timeIntervalSince(segmentStart) >= 0.5 else { return }
        // If the next clip can't start, this one carries on.
        do { try startClip() } catch { report(error) }
    }

    /// The clip's file broke while it was being recorded (a full disk, say). The stream is fine, so a new clip
    /// takes over, unless that one broke at once too.
    private func clipBroke(_ clip: ClipWriter, _ error: Error?) {
        guard phase == .recording, clip === recording, let segmentStart else { return }
        let name = clip.url.deletingPathExtension().lastPathComponent
        let why = error?.localizedDescription ?? ""
        do {
            guard Date().timeIntervalSince(segmentStart) > 2 else { throw error ?? CaptureError.cantWrite }
            try startClip()
            message = "\(name) stopped saving partway, so a new clip has started. \(why)"
        } catch {
            endClip()
            phase = .paused
            if narrating { EditorModel.shared.player.pause() }
            message = "\(name) stopped saving, so recording is paused. Press Resume to try again. \(why)"
        }
        if let message { AccessibilityNotification.Announcement(message).post() }
    }

    func stop() {
        guard phase == .recording || phase == .paused else { return }
        endClip()
        phase = .finishing
        isHandingOver = true
        ticker?.invalidate()
        micNote = nil
        if narrating { EditorModel.shared.player.pause() }
        savingSlowly = false
        let notice = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, phase == .finishing else { return }
            savingSlowly = true
            AccessibilityNotification.Announcement(Self.savingText).post()
        }
        Task {
            defer { isHandingOver = false }
            // The stream still owes the last clip its final moments, so it stops after every clip is finished.
            if await !saves.wait(limit: 60) { NSLog("demo it: gave up waiting for a clip to save") }
            _ = await cameraSaves.wait(limit: 30)
            if !streamDied { try? await stream?.stopCapture() }
            stream = nil
            recorder.reset()
            notice.cancel()
            withoutCamera = false
            if narrating {
                narration.stop()
                let editor = EditorModel.shared
                editor.player.pause()
                editor.player.isMuted = false
                let made = takes
                let filmed = cameraTakes.sorted { $0.start < $1.start }
                var heard: [(file: URL, start: Int)] = []
                var lost: [URL] = []
                for take in systemTakes {
                    if await ClipSaves.isReadable(take.file, .audio) { heard.append(take) } else { lost.append(take.file) }
                }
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
                PendingClips.shared.put([], note: note(lost: lost))
                // Opened from the welcome window, or the editor was hidden: show it with the new takes.
                NotificationCenter.default.post(name: .demoItCaptureFinished, object: [URL]())
                return
            }
            let made = clips
            var finished: [URL] = [], lost: [URL] = []
            for clip in made {
                if await ClipSaves.isReadable(clip, .video) { finished.append(clip) } else { lost.append(clip) }
            }
            let words = note(lost: lost)
            phase = .idle
            elapsed = 0
            micNote = nil
            if isOpen { meter.start(deviceID: micID) }
            close(recorded: !made.isEmpty)
            if !made.isEmpty {
                // With no readable clip the editor still opens, to say what happened.
                PendingClips.shared.put([], note: words)
                NotificationCenter.default.post(name: .demoItCaptureFinished, object: finished)
                NSApp.activate()
            }
        }
    }

    // MARK: Clips

    static let savingText = "Saving your recording…"

    private func resetSaves() {
        saves.reset()
        cameraSaves.reset()
        streamDied = false
        endedEarly = nil
    }

    /// What to say in the editor about a recording that didn't go to plan, or nil when it did.
    private func note(lost: [URL]) -> String? {
        var parts: [String] = []
        if let endedEarly { parts.append("The recording ended early. \(endedEarly)") }
        if !lost.isEmpty {
            lost.forEach { NSLog("demo it: clip can't be read: %@", $0.path) }
            let names = lost.map { $0.deletingPathExtension().lastPathComponent }.formatted(.list(type: .and))
            let place = lost[0].deletingLastPathComponent().lastPathComponent
            parts.append(lost.count == 1 ? "\(names) can’t be read. Its file is kept in “\(place)”."
                                         : "\(names) can’t be read. Their files are kept in “\(place)”.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Starts the next clip, and ends the one being recorded, if any, at the same moment. Everything that can fail
    /// comes first, so when this throws, nothing has changed.
    private func startClip() throws {
        guard let folder else { return }
        let number = clipCount + 1
        func file(_ name: String) -> URL { folder.appendingPathComponent(String(format: "%@ %02d.mov", name, number)) }
        var writer: ClipWriter?
        if !narrating {
            writer = try ClipWriter(url: file("Clip"), size: pictureSize, mic: recordsMic, system: recordsSystem)
        } else if recordsSystem {
            writer = try ClipWriter(url: file("Computer Sound"), size: nil, mic: false, system: true)
        }
        var narrationTake: URL?
        if narrating, recordsMic {
            do { narrationTake = try narration.begin(folder.appendingPathComponent(String(format: "Narration %02d", number))) } catch {
                writer?.discard()
                throw error
            }
        }

        if let writer { saves.begin(writer) }
        let mark = recorder.cut(to: writer) { [weak self] clip in self?.saves.settle(clip) }
        let now = Date()
        closeSegment(at: now)
        clipCount = number
        recording = writer
        segmentStart = now
        muteSpans = []
        mutedSince = micMuted ? 0 : nil

        if narrating {
            let at = narrationStart + Int((banked * Double(frameRate)).rounded())
            if recordsCamera {
                pendingCameraStart = at
                camera.begin(file("Camera"), at: cameraTime(mark))
            }
            if let narrationTake { clips.append(narrationTake); takes.append((narrationTake, at)) }
            if let writer { systemTakes.append((writer.url, at)) }
            return
        }
        guard let writer else { return }
        // The camera's file notes how long after this moment its first frame came.
        if recordsCamera { camera.begin(CameraTake.camera(for: writer.url), at: cameraTime(mark)) }
        clips.append(writer.url)
        let keysAllowed = input.start(clip: writer.url, at: now, region: area == .region ? region.captureRect : nil,
                                      clicks: logClicks, shortcuts: logShortcuts && !withoutShortcuts)
        if keysAllowed { needsInputMonitoring = false }
        if logShortcuts && !withoutShortcuts && !keysAllowed && !needsInputMonitoring {
            needsInputMonitoring = true
            message = "To show shortcuts, turn on \(Permissions.appName) under Input Monitoring. Clicks are still recorded."
        }
    }

    /// A moment on the host's clock, on the camera's.
    private func cameraTime(_ mark: CMTime) -> CMTime {
        CMSyncConvertTime(mark, from: CMClockGetHostTimeClock(), to: camera.clock)
    }

    /// Ends the clip being recorded, without waiting for its files: `saves` and `cameraSaves` say when they're
    /// written.
    private func endClip() {
        guard segmentStart != nil else { return }   // Paused: the clip has already ended.
        recorder.cut(to: nil)
        let now = Date()
        if narrating { narration.end() }
        closeSegment(at: now)
        recording = nil
    }

    /// Ends the camera's file and writes everything kept beside the clip that ended at `now`.
    private func closeSegment(at now: Date) {
        guard let started = segmentStart else { return }
        let seconds = now.timeIntervalSince(started)
        if recordsCamera { endCamera() }
        if !narrating { input.finish() }
        if !narrating || recordsMic, let clip = clips.last { saveMuteSpans(for: clip, endingAt: seconds) }
        banked += seconds
        segmentStart = nil
    }

    // MARK: Filters

    /// Whole Screen and Region leave out demo it as an app, which covers windows it opens later (the camera
    /// preview, say). Of the filters tried in macOS 26, only those that leave things out keep other windows'
    /// close, minimize and zoom buttons; one that lists windows, or a single window, puts the sharing icon there.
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
        // Sound comes from the same stream as the picture, so they share one clock and stay in sync.
        config.capturesAudio = systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        if !withoutMic, micName != nil, Permissions.granted(.microphone) {
            config.captureMicrophone = true
            config.microphoneCaptureDeviceID = micID
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 8   // The most there is: the encoder and the next clip's first picture hold some.
        // What the file holds, so nothing is converted on the way.
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.colorSpaceName = CGColorSpace.itur_709
        func setSize(_ size: CGSize) {
            let full = (width: even(size.width * scale), height: even(size.height * scale))
            let size = ClipWriter.fitting(width: full.width, height: full.height)
            config.width = size.width
            config.height = size.height
            if size != full { config.scalesToFit = true }
        }
        let withoutUs = SCContentFilter(display: display, excludingApplications: ours, exceptingWindows: [])

        switch area {
        case .display:
            setSize(CGSize(width: display.width, height: display.height))
            return (withoutUs, config)
        case .region:
            // Keep the rectangle on its own display.
            let rect = region.captureRect.intersection(screen.frame).integral
            guard !rect.isNull, rect.width > 1, rect.height > 1 else { throw CaptureError.noDisplay }
            // ScreenCaptureKit wants the rectangle in the display's own points, measured from its top-left corner.
            config.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY,
                                       width: rect.width, height: rect.height)
            setSize(rect.size)
            return (withoutUs, config)
        case .window:
            guard let window = frontWindow(in: content, excluding: ownPID) else { throw CaptureError.noWindow }
            setSize(window.frame.size)
            return (SCContentFilter(desktopIndependentWindow: window), config)
        }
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
        message = "Turn on \(Permissions.appName) under Screen & System Audio Recording, then quit and reopen it."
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
    case noDisplay, noWindow, nothingToRecord, cantWrite
    var errorDescription: String? {
        switch self {
        case .nothingToRecord: "Turn on the camera, mic or computer sound to record."
        case .cantWrite: "Can’t save the recording. Check that your disk isn’t full."
        case .noDisplay: "Can’t find a display to record."
        case .noWindow: "Click the window you want to record, then press Record."
        }
    }
}

extension CaptureModel: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in self.streamStopped(stream, error) }
    }

    private func streamStopped(_ stopped: SCStream, _ error: Error) {
        guard stopped === stream else { NSLog("demo it: an old stream stopped: %@", error.localizedDescription); return }
        report(error)
        streamDied = true
        // Stopping from macOS's own screen sharing menu is a choice, not a fault.
        // After Stop, everything was already recorded, so it didn't end early.
        if phase == .recording || phase == .paused, (error as? SCStreamError)?.code != .userStopped {
            endedEarly = endedEarly ?? error.localizedDescription
        }
        stop()
    }
}

// MARK: - Clips being saved

/// Follows each clip's file until it's finished. A clip can end while others are still being finished, so each is
/// known by its own writer: settling one never touches another, a callback nobody is waiting for yet still counts,
/// and one that comes twice does nothing.
@MainActor
final class ClipSaves {
    /// `file` is held so its identity can't be reused by a later one.
    private struct Save { let file: AnyObject; var settled = false }
    private var saves: [ObjectIdentifier: Save] = [:]
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    func reset() { giveUp(); saves = [:] }

    /// `file` started being written.
    func begin(_ file: AnyObject) { saves[ObjectIdentifier(file)] = Save(file: file) }

    /// It's finished, or never will be. Whether it can be read is checked on the file itself.
    func settle(_ file: AnyObject) {
        let id = ObjectIdentifier(file)
        guard saves[id] != nil else { return }
        saves[id]?.settled = true
        wakeIfDone()
    }

    private func giveUp() {
        for id in saves.keys { saves[id]?.settled = true }
        wakeIfDone()
    }

    var isPending: Bool { saves.values.contains { !$0.settled } }

    /// Returns when everything has settled (true), or after `limit` seconds (false).
    func wait(limit: Double) async -> Bool {
        guard isPending else { return true }
        let id = UUID()
        await withCheckedContinuation { waiter in
            waiters[id] = waiter
            Task {
                try? await Task.sleep(for: .seconds(limit))
                self.waiters.removeValue(forKey: id)?.resume()
            }
        }
        return !isPending
    }

    private func wakeIfDone() {
        guard !isPending else { return }
        let ready = waiters.values
        waiters = [:]
        ready.forEach { $0.resume() }
    }

    /// The file opens and has something in it.
    nonisolated static func isReadable(_ file: URL, _ kind: AVMediaType) async -> Bool {
        let asset = AVURLAsset(url: file)
        guard let tracks = try? await asset.loadTracks(withMediaType: kind), !tracks.isEmpty,
              let duration = try? await asset.load(.duration) else { return false }
        return duration.seconds.isFinite && duration.seconds > 0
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
    func start(clip: URL, at start: Date, region: CGRect?, clicks: Bool, shortcuts: Bool) -> Bool {
        finish()
        self.clip = clip
        self.region = region ?? NSScreen.main?.frame
        self.start = start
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
    /// Nil until the bar first opens. Only `show()` makes it: the bar's own title asks which display the bar is on
    /// while it's being made, so nothing that answers a question may build it.
    private var panel: FloatingPanel?

    private func makePanel() -> FloatingPanel {
        let panel = FloatingPanel(size: CGSize(width: 1040, height: 340))
        panel.contentView = BarHostingView(rootView: CaptureHUD(model: model))
        // The bar sits over other apps, not in a demo it window, so it stays dark in light mode too:
        // one look to find, whatever is behind it. Its menus match.
        panel.appearance = NSAppearance(named: .darkAqua)
        return panel
    }

    /// The display the capture bar is on, or nil while it's closed.
    var screen: NSScreen? {
        guard let panel, panel.isVisible else { return nil }
        return panel.screen
    }

    private var screenObserver: NSObjectProtocol?

    private init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.displaysChanged() }
        }
    }

    /// A display was connected, unplugged or rearranged: keep the bar where it can be reached, and name the right display.
    private func displaysChanged() {
        guard let panel, panel.isVisible else { return }
        panel.setFrameOrigin(clamped(panel.frame.origin, of: panel, on: RegionOverlay.screen(containing: barFrame) ?? panel.screen ?? NSScreen.withMouse))
        model.barScreenChanged()
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let screen = NSScreen.withMouse
        let v = screen.visibleFrame
        var origin = CGPoint(x: v.midX - panel.frame.width / 2, y: v.minY + 12)
        if let saved = defaults.string(forKey: barKey(screen)) {
            let offset = NSPointFromString(saved)
            origin = CGPoint(x: v.minX + offset.x, y: v.minY + offset.y)
        }
        panel.setFrameOrigin(clamped(origin, of: panel, on: screen))
        panel.orderFrontRegardless()
        model.open()
        model.barScreenChanged()
    }

    // MARK: Moving the bar

    var barOrigin: CGPoint { panel?.frame.origin ?? .zero }

    /// The bar as you see it, at the bottom of its larger clear panel.
    var barFrame: CGRect {
        guard let panel else { return .zero }
        return CGRect(x: panel.frame.midX - 330, y: panel.frame.minY + 8, width: 660, height: 76)
    }

    func moveBar(by delta: CGSize, from origin: CGPoint) {
        guard let panel else { return }
        let before = panel.screen
        let target = CGPoint(x: origin.x + delta.width, y: origin.y + delta.height)
        let screen = RegionOverlay.screen(containing: CGRect(origin: CGPoint(x: target.x + panel.frame.width / 2, y: target.y + 40),
                                                             size: CGSize(width: 1, height: 1))) ?? panel.screen ?? NSScreen.withMouse
        panel.setFrameOrigin(clamped(target, of: panel, on: screen))
        let v = screen.visibleFrame
        defaults.set(NSStringFromPoint(CGPoint(x: panel.frame.minX - v.minX, y: panel.frame.minY - v.minY)), forKey: barKey(screen))
        CameraBubble.shared.barMoved(to: screen)
        if panel.screen != before { model.barScreenChanged() }
    }

    func resetBar() {
        guard let panel else { return }
        let screen = panel.screen ?? NSScreen.withMouse
        let v = screen.visibleFrame
        panel.setFrameOrigin(CGPoint(x: v.midX - panel.frame.width / 2, y: v.minY + 12))
        defaults.removeObject(forKey: barKey(screen))
    }

    /// Keeps the bar itself on screen. It sits centred at the bottom of a larger, transparent panel.
    private func clamped(_ origin: CGPoint, of panel: NSPanel, on screen: NSScreen) -> CGPoint {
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

    func hide() { panel?.orderOut(nil) }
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
                // Where social apps' captions begin, on tall video only. A line, so clicks inside the region still reach the app below.
                if s.width < s.height * 0.7 {
                    Line().stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .frame(height: 1)
                        .padding(.bottom, s.height * 0.26)
                }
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
