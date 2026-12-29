import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Editor state

/// The playhead, apart from the rest of the editor's state so a new frame redraws only what shows it.
@MainActor
final class PlayClock: ObservableObject {
    @Published fileprivate(set) var frame = 0
}

/// In place of `@ObservedObject` for the model, in a view that shows something about the frame under the playhead:
/// it's redrawn when the playhead moves as well.
@MainActor @propertyWrapper
struct FollowsPlayhead: DynamicProperty {
    @ObservedObject private var model: EditorModel
    @ObservedObject private var clock: PlayClock

    init(wrappedValue: EditorModel) { model = wrappedValue; clock = wrappedValue.clock }
    var wrappedValue: EditorModel { model }
    var projectedValue: ObservedObject<EditorModel>.Wrapper { $model }
}

/// Everything the editor window shows and changes. One shared instance, so menu commands can reach it.
@MainActor
final class EditorModel: ObservableObject {
    static let shared = EditorModel()

    enum Tool: String, CaseIterable, Identifiable {
        case select, blade, framing, text
        var id: String { rawValue }
        var label: String {
            switch self {
            case .select: "Select and move"
            case .blade: "Blade"
            case .framing: "Framing"
            case .text: "Text"
            }
        }
        var command: EditorCommand {
            switch self {
            case .select: .select
            case .blade: .blade
            case .framing: .framing
            case .text: .text
            }
        }
        @MainActor var key: String { KeyMap.shared.label(command) }
        var symbol: String {
            switch self {
            case .select: "cursorarrow"
            case .blade: "scissors"
            case .framing: "viewfinder"
            case .text: "textformat"
            }
        }
    }

    enum Selection: Hashable, Codable {
        case clip(UUID), zoom(UUID), text(UUID), chapter(UUID), layer(UUID)
        /// A block on the Captions track.
        case caption(UUID)
        /// Sound on its own on the Audio track (detached or narration).
        case sound(UUID)
        /// A recorded click or shortcut, by its "file name@seconds" key.
        case input(String)
    }

    enum Track: String, CaseIterable, Identifiable {
        // In the order the timeline shows them. Captions sit under Audio, next to the words they come from.
        case zoom = "Zoom", text = "Text", input = "Input", video = "Video", audio = "Audio", caption = "Captions"
        var id: String { rawValue }
    }

    enum Layout: Int, CaseIterable, Identifiable {
        case edit = 1, transcript, framing, review, vertical
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .edit: "Edit"
            case .transcript: "Transcript"
            case .framing: "Framing"
            case .review: "Review"
            case .vertical: "Vertical"
            }
        }
        var help: String {
            switch self {
            case .edit: "Transcript, preview, inspector and timeline"
            case .transcript: "A wide transcript beside the preview"
            case .framing: "A large preview with the inspector and timeline"
            case .review: "Just the preview and playback"
            case .vertical: "The preview on the right at full height, best for vertical video, with a shorter timeline"
            }
        }
    }

    enum Panel: String, CaseIterable, Codable { case transcript, inspector, timeline }

    /// Panel sizes and visibility for one layout. Kept between launches.
    struct PanelPrefs: Codable, Equatable {
        var left: CGFloat = 268
        var right: CGFloat = 292
        var preview: CGFloat = 440
        var timeline: CGFloat = 300
        var shown: Set<Panel> = Set(Panel.allCases)

        static func defaults(_ layout: Layout) -> PanelPrefs {
            var p = PanelPrefs()
            switch layout {
            case .edit: break
            case .transcript: p.left = 420; p.shown = [.transcript]
            case .framing: p.shown = [.inspector, .timeline]
            case .review: p.shown = []
            case .vertical: p.timeline = 220; p.left = 260; p.preview = 1200
            }
            return p
        }
    }

    enum ViewMode: String { case storyboard, timeline, steps }

    /// Placeholder chapter used while the edit has none, so the timeline always has one.
    static let wholeEdit = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let chapterColors: [Color] = [
        Color(red: 0x4C / 255, green: 0x7B / 255, blue: 0xE0 / 255),
        Color(red: 0xD9 / 255, green: 0x82 / 255, blue: 0x2B / 255),
        Color(red: 0x2E / 255, green: 0x9E / 255, blue: 0x8F / 255),
    ]

    @Published var edit = Edit() {
        didSet {
            // Linked camera takes follow their clips. Setting `edit` here calls this again, once.
            if !linking {
                linking = true
                if sharing { shareLooks(from: oldValue) }
                edit.followLinks(from: oldValue)
                linking = false
            }
            // Words about a step don't change the picture, so typing them doesn't rebuild the preview.
            if !wordsOnly { scheduleRender() }
            noteChange()
            if !wordsOnly { transcripts.sync(speechSources) }
            endCropIfAway()
        }
    }
    private var linking = false
    /// Off while the whole edit is swapped (undo, opening a project), which isn't a change to pass on.
    var sharing = true
    /// The last change to a piece of a recording that its other pieces don't have, for Apply to All.
    @Published var lookChange: LookChange?
    /// The piece being changed on its own while the others change together.
    @Published var onlyThis: UUID?
    /// The cut picked in the transcript, by the clip before it.
    @Published var pickedCut: UUID?
    /// Playing around a cut, to hear it.
    var listening: Task<Void, Never>?
    private var wordsOnly = false
    /// Changes step or page text without rebuilding the video preview.
    func changeWords(_ body: (inout Edit) -> Void) {
        wordsOnly = true
        body(&edit)
        wordsOnly = false
    }
    /// The step screenshots, drawn from the edit.
    let stills = StepStills()
    /// Set to move the keyboard to the selected step's title field.
    @Published var focusStepTitle = false
    /// Goes up when a text field is finished with, so single-key shortcuts work again.
    @Published var refocus = 0
    /// Which appearance the tutorial page preview shows.
    @Published var pageAppearance = PageAppearance.system
    /// The sheet that checks and exports the tutorial page.
    @Published var exportingPage = false
    /// Where to put the page once its sheet has closed. Nil when it was cancelled.
    var pageParent: URL?
    /// The sheet that makes a new project from this one.
    @Published var copyingProject = false
    /// The step whose text is being drafted on this Mac.
    @Published var drafting: UUID?
    /// Every source's words, transcribed on this Mac.
    let transcripts = TranscriptStore()
    let captionTiming = CaptionTimingCache()
    /// The item the inspector shows. Others selected with it (⇧/⌘-click, a drag box, a group) are in `extra`.
    @Published var selection: Selection? {
        didSet {
            arrowsMove = false   // The preview takes them back when it's the one picking.
            if !keepExtra && !extra.isEmpty { extra = [] }
            if selection != oldValue { onlyThis = nil }
            endCropIfAway()
        }
    }
    /// The drag box on the timeline, in its coordinates, while it's drawn.
    @Published var marquee: CGRect?
    /// Selected along with `selection`: they move, nudge and delete together.
    @Published var extra: Set<Selection> = []
    private var keepExtra = false
    /// Tracks folded to a thin strip: their items can't be clicked or dragged, like a locked track.
    @Published var collapsed: Set<Track> = []
    /// A short note shown over the timeline, such as why a locked item can't be picked.
    @Published var lockNote: (text: String, track: Track)?
    private var lockNoteTask: Task<Void, Never>?
    /// The frame a dragged item has snapped to, drawn as a line across the timeline while dragging.
    @Published var snapFrame: Int?
    /// The overlay clip whose crop is being edited in the preview.
    @Published var croppingLayer: UUID?
    /// Its crop when crop mode began, for Cancel.
    var cropBefore: ContentCrop?
    /// Goes up to give the preview the keyboard.
    @Published var focusPreview = 0
    /// The arrow keys move the selection in the preview, since that's where it was last clicked, dragged or picked.
    /// Picking or scrubbing in the timeline gives them back to the playhead.
    var arrowsMove = false
    /// Where the preview's cut-outs are solid.
    private(set) var cutouts = CutoutShapes()
    /// Set when the text tool adds text, so the inspector's text box takes the keyboard.
    @Published var focusTextEditor = false
    @Published var tool: Tool = .select { didSet { if tool != .framing { framingZoom = nil }; endCropIfAway() } }
    /// The last layout and view are kept between launches.
    @Published var layout: Layout = Layout(rawValue: UserDefaults.standard.integer(forKey: "editor.lastLayout")) ?? .edit {
        didSet { UserDefaults.standard.set(layout.rawValue, forKey: "editor.lastLayout") }
    }
    @Published var viewMode: ViewMode = ViewMode(rawValue: UserDefaults.standard.string(forKey: "editor.lastView") ?? "") ?? .timeline {
        didSet {
            UserDefaults.standard.set(viewMode.rawValue, forKey: "editor.lastView")
            if viewMode == .steps { enterSteps() }
            endCropIfAway()
        }
    }
    /// Kept in `clock`, not published here: it changes on every frame while playing, and only a few views show it.
    var frame: Int {
        get { clock.frame }
        set {
            guard newValue != clock.frame else { return }
            clock.frame = newValue
            endCropIfAway()
        }
    }
    let clock = PlayClock()
    @Published var rate: Float = 0
    @Published var pixelsPerFrame: CGFloat = 3
    /// Dragged edges snap to nearby edit points. ⌘ while dragging does the opposite.
    /// Whether a drag snaps now: ⌘ does the opposite of the setting.
    var snapsNow: Bool { snapping != NSEvent.modifierFlags.contains(.command) }
    @Published var snapping = UserDefaults.standard.object(forKey: "editor.snapping") as? Bool ?? true {
        didSet { UserDefaults.standard.set(snapping, forKey: "editor.snapping") }
    }
    @Published var hidden: Set<Track> = [] {
        // Hiding the Audio track mutes the preview and the export.
        didSet { if hidden.contains(.audio) != oldValue.contains(.audio) { scheduleRender() } }
    }
    @Published var locked: Set<Track> = [] { didSet { endCropIfAway() } }
    @Published var folded: Set<UUID> = []
    @Published var guide = false
    /// The project file this edit was opened from or last saved to.
    @Published var fileURL: URL? { didSet { projectFiles[project] = fileURL } }
    /// Which project is open, and each one's file, so an undo that goes back to another project saves to that one's.
    private var project = UUID()
    private var projectFiles: [UUID: URL] = [:]
    /// The timeline frame under the pointer, for right-click commands that act "here".
    var pointerFrame: Int?
    /// How many sub-rows the Text track and the Video track's overlay rows need.
    var rows: TimelineRows {
        TimelineRows(text: textLanes.count, overlay: LayerClip.rows(edit.layers).count, input: inputLanes.count, sound: soundLanes.count,
                     collapsed: collapsed)
    }
    /// Sound items stack below the clips' own sound, a row for each that overlaps in time. Narration
    /// always goes on rows below detached sound, so a voice never shares a row with clip sound.
    var soundLanes: (row: [UUID: Int], count: Int) {
        var row: [UUID: Int] = [:]
        var total = 0
        if edit.sounds.isEmpty { return (row, total) }
        let starts = edit.starts
        // Detached clip sound stays on the clips' own row (-1) where it fits, so detaching changes
        // nothing you can see but the link; it only drops to a row of its own when something's in the way.
        var taken: [(Int, Int)] = edit.clips.indices.compactMap { i in
            edit.clips[i].audio.detached ? nil : (starts[i], starts[i] + edit.clips[i].count)
        }
        for item in edit.sounds.filter({ !$0.narration }).sorted(by: { ($0.start, $0.stop) < ($1.start, $1.stop) }) {
            if !taken.contains(where: { $0.0 < item.stop && item.start < $0.1 }) {
                row[item.id] = -1
                taken.append((item.start, item.stop))
            }
        }
        for narration in [false, true] {
            var ends: [Int] = []
            for item in edit.sounds.filter({ $0.narration == narration && row[$0.id] == nil }).sorted(by: { ($0.start, $0.stop) < ($1.start, $1.stop) }) {
                if let free = ends.firstIndex(where: { $0 <= item.start }) { row[item.id] = total + free; ends[free] = item.stop }
                else { row[item.id] = total + ends.count; ends.append(item.stop) }
            }
            total += ends.count
        }
        return (row, total)
    }
    /// Row names for the Audio track's extra rows, top to bottom.
    var soundLaneNames: [String] {
        let rows = soundLanes
        var names = Array(repeating: "Sound", count: rows.count)
        for item in edit.sounds where item.narration { if let r = rows.row[item.id], r >= 0 { names[r] = "Narration" } }
        return names
    }
    var canDetachAudio: Bool {
        switch selection {
        case .clip(let id): edit.clips.first { $0.id == id }.map { !$0.audio.detached } ?? false
        case .layer(let id): edit.layers.first { $0.id == id }.map { !$0.audio.detached } ?? false
        default: false
        }
    }
    var selectedSound: Int? {
        guard case .sound(let id) = selection else { return nil }
        return edit.sounds.firstIndex { $0.id == id }
    }

    /// Makes a clip's sound an item of its own on the Audio track, at the same time and with the same
    /// level and fades; the clip itself goes silent. Then it can be moved, trimmed and split on its own.
    func detachAudio(_ selection: Selection) {
        guard !locked.contains(.audio) else { return }
        var made: SoundClip?
        switch selection {
        case .clip(let id):
            guard let i = edit.clips.firstIndex(where: { $0.id == id }), !edit.clips[i].audio.detached else { return }
            let clip = edit.clips[i]
            var audio = clip.audio; audio.detached = false
            made = SoundClip(file: clip.file, first: clip.first, end: clip.end, start: edit.start(of: i), audio: audio,
                             sourceFrames: sourceLength(clip))
            change { $0.clips[i].audio.detached = true; $0.sounds.append(made!) }
        case .layer(let id):
            guard let i = edit.layers.firstIndex(where: { $0.id == id }), !edit.layers[i].audio.detached else { return }
            let layer = edit.layers[i]
            var audio = layer.audio; audio.detached = false
            made = SoundClip(file: layer.file, first: layer.first, end: layer.end, start: layer.start, audio: audio,
                             sourceFrames: sourceLength(Clip(file: layer.file, first: 0, end: layer.end)))
            change { $0.layers[i].audio.detached = true; $0.sounds.append(made!) }
        default: return
        }
        if let made { self.selection = .sound(made.id) }
        AccessibilityNotification.Announcement("Audio unlinked. It stays where it was and now moves on its own.").post()
    }

    /// Removes a clip's own sound: the clip plays silent. Undo brings it back.
    func deleteClipAudio(_ id: UUID) {
        guard !locked.contains(.audio), let i = edit.clips.firstIndex(where: { $0.id == id }), !edit.clips[i].audio.detached else { return }
        change { $0.clips[i].audio.detached = true }
        AccessibilityNotification.Announcement("Clip audio deleted").post()
    }

    /// The clip an unlinked sound came from, when it still lines up with it exactly.
    func relinkTarget(_ soundID: UUID) -> Int? {
        guard let sound = edit.sounds.first(where: { $0.id == soundID }), !sound.narration else { return nil }
        return edit.clips.indices.first { i in
            let clip = edit.clips[i]
            return clip.audio.detached && clip.file == sound.file && clip.first == sound.first
                && clip.end == sound.end && edit.start(of: i) == sound.start
        }
    }

    /// Puts an unlinked sound back into its clip, with its level and fades.
    func relink(_ soundID: UUID) {
        guard let i = relinkTarget(soundID), let sound = edit.sounds.first(where: { $0.id == soundID }) else { return }
        let clipID = edit.clips[i].id
        change { edit in
            var audio = sound.audio; audio.detached = false
            edit.clips[i].audio = audio
            edit.sounds.removeAll { $0.id == soundID }
        }
        selection = .clip(clipID)
        AccessibilityNotification.Announcement("Audio linked").post()
    }

    func setSoundAudio(_ id: UUID, undoable: Bool = true, _ body: (inout ClipAudio) -> Void) {
        guard let i = edit.sounds.firstIndex(where: { $0.id == id }), !locked.contains(.audio) else { return }
        if undoable { checkpoint() }
        body(&edit.sounds[i].audio)
    }

    /// Adds recorded narration on the Audio track: each file at its start frame.
    /// Camera takes made from the editor (Record Camera…): overlays from where each take started.
    /// A camera take and the mic recorded with it, from the screen-off recorder: linked, so they move together.
    func addCameraTakes(_ takes: [(file: URL, start: Int)], narration: [(file: URL, start: Int)]) async {
        let sounds = await addNarration(narration)
        let layers = await addCameraTakes(takes)
        var links: [(sound: UUID, layer: UUID)] = []
        for layer in layers {
            guard let l = edit.layers.first(where: { $0.id == layer }) else { continue }
            if let sound = edit.sounds.first(where: { sounds.contains($0.id) && $0.start == l.start && $0.linkedLayer == nil }) {
                links.append((sound.id, layer))
            }
        }
        guard !links.isEmpty else { return }
        for link in links {
            if let i = edit.sounds.firstIndex(where: { $0.id == link.sound }) { edit.sounds[i].linkedLayer = link.layer }
        }
    }

    @discardableResult func addCameraTakes(_ takes: [(file: URL, start: Int)]) async -> [UUID] {
        var added: [LayerClip] = []
        let style = PresenterStyle.current, canvas = edit.canvas
        for take in takes {
            guard let length = try? await load(take.file) else { continue }
            var layer = LayerClip(file: take.file, first: 0, end: length, start: take.start)
            if style.removeBackground { style.apply(to: &layer, source: sourceSizes[take.file], canvas: canvas) }
            added.append(layer)
        }
        guard !added.isEmpty else { return [] }
        change { $0.layers.append(contentsOf: added) }
        settleLayerRows()
        selection = .layer(added[0].id)
        AccessibilityNotification.Announcement("Camera added").post()
        return added.map(\.id)
    }

    /// The camera take recorded with each new screen clip, as an overlay linked to it.
    func cameraLayers(for clips: [Clip], startingAt offset: Int, canvas: VideoShape) async -> [LayerClip] {
        var layers: [LayerClip] = []
        var start = offset
        let style = PresenterStyle.current
        for clip in clips {
            defer { start += clip.count }
            let file = CameraTake.camera(for: clip.file)
            guard FileManager.default.fileExists(atPath: file.path), let length = try? await load(file) else { continue }
            let shift = Int(((CameraTake.load(for: file)?.offset ?? 0) * Double(frameRate)).rounded())
            var layer = LayerClip(file: file, first: 0, end: length, start: max(0, start + shift))
            layer.linkedClip = clip.id
            layer.linkOffset = shift
            // The mic is in the screen clip; the camera file has no sound of its own.
            style.apply(to: &layer, source: sourceSizes[file], canvas: canvas)
            layers.append(layer)
        }
        return layers
    }

    /// Unlinks a sound from its overlay, or an overlay from its sounds. Both stay where they are.
    func unlinkSound(_ selection: Selection) {
        switch selection {
        case .sound(let id):
            guard let i = edit.sounds.firstIndex(where: { $0.id == id }), edit.sounds[i].linkedLayer != nil else { return }
            change { $0.sounds[i].linkedLayer = nil }
        case .layer(let id):
            guard edit.sounds.contains(where: { $0.linkedLayer == id }) else { return }
            change { edit in for i in edit.sounds.indices where edit.sounds[i].linkedLayer == id { edit.sounds[i].linkedLayer = nil } }
        default: return
        }
        AccessibilityNotification.Announcement("Audio unlinked").post()
    }

    /// The item linked to the selection, which shows as selected with it.
    var linkedToSelection: Set<UUID> {
        switch selection {
        case .sound(let id): edit.sounds.first { $0.id == id }?.linkedLayer.map { [$0] } ?? []
        case .layer(let id): Set(edit.linkedSounds(of: id))
        default: []
        }
    }

    func unlink(_ id: UUID) {
        guard let i = edit.layers.firstIndex(where: { $0.id == id }), edit.layers[i].linkedClip != nil else { return }
        change { $0.layers[i].linkedClip = nil }
        AccessibilityNotification.Announcement("Unlinked").post()
    }

    /// The Mac's sound recorded with the screen off, on a sound row from where each take started.
    func addSounds(_ takes: [(file: URL, start: Int)]) async {
        var added: [SoundClip] = []
        for take in takes {
            guard let duration = try? await AVURLAsset(url: take.file).load(.duration), duration.seconds > 0.05 else { continue }
            let frames = Int((duration.seconds * Double(frameRate)).rounded(.down))
            added.append(SoundClip(file: take.file, first: 0, end: frames, start: take.start, narration: false, sourceFrames: frames))
        }
        guard !added.isEmpty else { return }
        change { $0.sounds.append(contentsOf: added) }
    }

    @discardableResult func addNarration(_ takes: [(file: URL, start: Int)]) async -> [UUID] {
        var added: [SoundClip] = []
        for take in takes {
            let asset = AVURLAsset(url: take.file)
            guard let duration = try? await asset.load(.duration), duration.seconds > 0.05 else { continue }
            let frames = Int((duration.seconds * Double(frameRate)).rounded(.down))
            var item = SoundClip(file: take.file, first: 0, end: frames, start: take.start, narration: true, sourceFrames: frames)
            if let sound = RecordedSound.load(for: take.file), !sound.spans.isEmpty {
                micMutes[take.file] = SourceSilence(spans: sound.spans, track: nil)
            }
            item.audio = ClipAudio()
            added.append(item)
        }
        guard !added.isEmpty else { return [] }
        change { $0.sounds.append(contentsOf: added) }
        selection = .sound(added[0].id)
        AccessibilityNotification.Announcement("Narration added").post()
        return added.map(\.id)
    }
    /// Text items that overlap in time go on separate sub-rows of the Text track: each item's row, and how many rows.
    var textLanes: (row: [UUID: Int], count: Int) {
        var ends: [Int] = []
        var row: [UUID: Int] = [:]
        for item in edit.texts.sorted(by: { ($0.first, $0.end) < ($1.first, $1.end) }) {
            if let free = ends.firstIndex(where: { $0 <= item.first }) {
                row[item.id] = free; ends[free] = item.end
            } else {
                row[item.id] = ends.count; ends.append(item.end)
            }
        }
        return (row, max(1, ends.count))
    }

    /// The frame a right-click "Here" command acts on: under the pointer, else the playhead.
    var hereFrame: Int { min(max(0, pointerFrame ?? frame), max(0, edit.count - 1)) }
    /// Where the pointer is over the preview, 0–1 across and down, for "Add Text Here".
    var pointerPoint: CGPoint?
    /// A short message for the header. It goes after a few seconds unless it's an error.
    @Published var status = "" {
        didSet {
            statusIsError = statusWillBeError
            statusWillBeError = false
            guard !status.isEmpty else { return }
            AccessibilityNotification.Announcement(status).post()
            let token = UUID()
            statusToken = token
            DispatchQueue.main.asyncAfter(deadline: .now() + max(4, Double(status.count) / 10)) { [weak self] in
                guard let self, self.statusToken == token, !self.statusIsError else { return }
                self.status = ""
            }
        }
    }
    @Published private(set) var statusIsError = false
    private var statusWillBeError = false
    private var statusToken = UUID()
    /// Shows an error in the header until it's dismissed.
    func fail(_ message: String) {
        NSLog("demo it: error: %@", message)
        statusWillBeError = true
        status = message
    }
    /// The export that's running or just ended, and whether there is one to show in the toolbar.
    let exporting = ExportRun()
    @Published private(set) var showsExport = false
    @Published var busy = false

    // MARK: Autosave

    enum SaveState: Equatable { case clean, dirty, saving, saved }
    @Published var saveState: SaveState = .clean
    private var savedData: Data?
    private var autosaveTask: Task<Void, Never>?
    private var lifecycle: [Any] = []
    static var autosaveOn: Bool { UserDefaults.standard.object(forKey: "autosave") as? Bool ?? true }

    private func noteChange() {
        if saveState != .dirty { saveState = .dirty }
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.autosave()
        }
    }

    /// Marks the edit as matching what's on disk, after opening or starting a project.
    private func markClean(_ url: URL?) {
        autosaveTask?.cancel()
        savedData = url == nil ? nil : try? Self.encoded(edit)
        saveState = .clean
    }

    static func encoded(_ edit: Edit) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(edit)
    }

    /// Where a project that was never saved goes: beside its recordings.
    static var autosaveFolder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/demo it") }

    /// Saves now if autosave is on and something changed.
    func autosave() {
        autosaveTask?.cancel()
        guard Self.autosaveOn, saveState == .dirty, !edit.clips.isEmpty else { return }
        saveIfNeeded()
    }

    /// Saves what isn't on disk yet, to the project's own file or a new one in `autosaveFolder`. False if it couldn't.
    @discardableResult func saveIfNeeded() -> Bool {
        autosaveTask?.cancel()
        do {
            let data = try Self.encoded(edit)
            if data == savedData, fileURL != nil { saveState = .clean; return true }
            if let url = fileURL { return write(data, to: url) }
            guard write(data, to: nil) else { return false }
            if let url = fileURL { status = "Autosaving to Movies › demo it › \(url.lastPathComponent)" }
            return true
        } catch { fail(error.localizedDescription); return false }
    }

    /// Writes the project file in place, or a new one when there's no `url`. Small JSON, so it's quick enough to do right away.
    @discardableResult private func write(_ data: Data, to url: URL?) -> Bool {
        saveState = .saving
        do {
            if let url { try data.write(to: url, options: .atomic) }
            let saved = try url ?? ProjectFile.create(data, named: title, in: Self.autosaveFolder)
            savedData = data
            fileURL = saved
            RecentProjects.add(saved)
            saveState = .saved
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                if self?.saveState == .saved { self?.saveState = .clean }
            }
            return true
        } catch {
            saveState = .dirty
            fail("Couldn't save \(url?.lastPathComponent ?? title): \(error.localizedDescription)")
            return false
        }
    }
    /// The project's name, kept in the edit. It starts as the first recording's folder name.
    var title: String {
        get { edit.name ?? "Untitled" }
        set {
            let name = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != edit.name else { return }
            change { $0.name = name }
        }
    }
    @Published var prefs: [Layout: PanelPrefs] = [:]
    /// Preview magnification: nil fits the preview to its panel; 1 shows the output at actual pixels.
    @Published var previewZoom: CGFloat?
    @Published var previewPan: CGSize = .zero
    /// The actual-pixels scale at which the preview fits its panel, kept current by the preview.
    var previewFitScale: CGFloat = 0.5
    /// The editor window, while it is hidden for a recording that adds clips.
    var hiddenEditor: NSWindow?
    /// The zoom whose framing is being redrawn on the preview. The preview leaves it out so the whole frame shows.
    @Published var framingZoom: UUID? { didSet { if framingZoom != oldValue { scheduleRender() } } }
    @Published private(set) var events: [URL: [InputEvent]] = [:]
    /// Spans of each source, in seconds, where the mic was muted while recording. The sound is still in
    /// the file; the preview and export leave it out.
    @Published private(set) var micMutes: [URL: SourceSilence] = [:]
    @Published private(set) var sourceLengths: [URL: Int] = [:]
    /// Each source's picture size, upright.
    @Published private(set) var sourceSizes: [URL: CGSize] = [:]
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    let player = AVPlayer()
    private var priming: Task<Void, Never>?
    /// The frame on screen, and the main clip being moved on it.
    private(set) var live = LiveFrame()
    let stage = ClipStage()
    var visibleWidth: CGFloat = 900
    private var undoStack: [(edit: Edit, project: UUID)] = []
    private var redoStack: [(edit: Edit, project: UUID)] = []
    private(set) var renderTask: Task<Void, Never>?
    private var observer: Any?
    var scrubbing = false { didSet { if scrubbing { arrowsMove = false } } }

    init() {
        stage.model = self
        exporting.$phase.map { $0 != .idle }.removeDuplicates().assign(to: &$showsExport)
        for layout in Layout.allCases {
            if let data = UserDefaults.standard.data(forKey: "editor.layout.\(layout.rawValue)"),
               var saved = try? JSONDecoder().decode(PanelPrefs.self, from: data) {
                // Vertical's preview used to default to 440 pt; it now fills the height unless dragged narrower.
                if layout == .vertical && saved.preview == 440 { saved.preview = 1200 }
                prefs[layout] = saved
            } else {
                prefs[layout] = .defaults(layout)
            }
        }
        // Delete (⌫) and Forward Delete (⌦) remove the selection from anywhere in the editor window,
        // whichever view has focus, but never while a text field is being typed in.
        deleteKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] incoming in
            // Monitors run on the main thread; the event is only read there. True means it was handled.
            nonisolated(unsafe) let event = incoming
            let handled = MainActor.assumeIsolated { () -> Bool in
                // ⌘A selects every item on the timeline, unless a text field is being typed in.
                if let self, event.keyCode == 0, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                   let window = NSApp.keyWindow, window.identifier?.rawValue.hasPrefix("editor") == true,
                   !(window.firstResponder is NSText) {
                    // The Steps view shows no timeline items, so it doesn't select ones you can't see.
                    if self.viewMode != .steps { self.selectAll() }
                    return true
                }
                // ⌘G groups and ⇧⌘G ungroups here, before the menus, so a Find Next item can't take them.
                if let self, event.keyCode == 5, !(NSApp.keyWindow?.firstResponder is NSText),
                   NSApp.keyWindow?.identifier?.rawValue.hasPrefix("editor") == true {
                    let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
                    if mods == .command { self.groupSelection(); return true }
                    if mods == [.command, .shift] { self.ungroupSelection(); return true }
                }
                guard let self, event.keyCode == 51 || event.keyCode == 117,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      let window = NSApp.keyWindow, window.identifier?.rawValue.hasPrefix("editor") == true,
                      !(window.firstResponder is NSText), self.selection != nil else { return false }
                self.deleteSelection()
                return true
            }
            return handled ? nil : incoming
        }
        // Save when switching away from the app or quitting, so nothing waits on the 2-second pause.
        for name in [NSApplication.willResignActiveNotification, NSApplication.willTerminateNotification] {
            lifecycle.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.autosave() }
            })
        }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] current in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.rate != self.player.rate { self.rate = self.player.rate }
                if !self.scrubbing, current.seconds.isFinite {
                    let f = max(0, min(self.edit.count, Int((current.seconds * Double(frameRate)).rounded())))
                    if f != self.frame { self.frame = f }
                }
            }
        }
    }

    // MARK: Layout

    var panel: PanelPrefs {
        get { prefs[layout] ?? .defaults(layout) }
        set {
            prefs[layout] = newValue
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: "editor.layout.\(layout.rawValue)")
            }
        }
    }

    func shows(_ p: Panel) -> Bool { panel.shown.contains(p) }

    func toggle(_ p: Panel) {
        var current = panel
        if current.shown.contains(p) { current.shown.remove(p) } else { current.shown.insert(p) }
        panel = current
    }

    func resetLayout() { panel = .defaults(layout) }

    // MARK: Preview zoom

    static let previewSteps: [CGFloat] = [0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4]

    /// Steps the preview zoom up or down from what is showing now. `fitScale` is the actual-pixels scale of Fit.
    func stepPreviewZoom(_ direction: Int, fitScale: CGFloat) {
        let current = previewZoom ?? fitScale
        if direction > 0 {
            previewZoom = Self.previewSteps.first { $0 > current + 0.01 } ?? Self.previewSteps.last
        } else {
            let next = Self.previewSteps.last { $0 < current - 0.01 }
            previewZoom = next.map { $0 <= fitScale ? nil : $0 } ?? nil
        }
        if previewZoom == nil { previewPan = .zero }
    }

    func fitPreview() { previewZoom = nil; previewPan = .zero }

    // MARK: Projects and recording

    /// Starts an empty project. Undo brings the previous one back.
    func newProject() {
        player.pause()
        autosave()
        if !edit.clips.isEmpty || edit.name != nil {
            checkpoint()
            edit = Edit()
        }
        selection = nil
        folded = []
        frame = 0
        status = ""
        project = UUID()
        fileURL = nil
        markClean(nil)
    }

    private var deleteKeys: Any?

    private var editorWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("editor") == true && $0.isVisible }
    }

    /// Records more clips into this project. The editor steps aside so the capture bar is the only thing showing.
    func addClip() {
        player.pause()
        if let window = editorWindow {
            hiddenEditor = window
            window.orderOut(nil)
        }
        CaptureCoordinator.shared.model.openScreen()
    }

    /// Records narration over the edit from the playhead. The editor stays where it is; the capture bar
    /// opens in its narration mode (mic, pause, new clip, stop).
    func recordCamera() {
        player.pause()
        CaptureCoordinator.shared.model.openCameraTake()
    }

    func recordNarration() {
        player.pause()
        CaptureCoordinator.shared.model.openNarration()
    }

    /// Brings back an editor hidden by `addClip`. Returns false when none was hidden.
    @discardableResult
    func restoreEditor() -> Bool {
        guard let window = hiddenEditor else { return false }
        hiddenEditor = nil
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return true
    }

    // MARK: Lookups

    var selectedClip: Int? {
        guard case .clip(let id) = selection else { return nil }
        return edit.clips.firstIndex { $0.id == id }
    }
    var selectedZoom: Int? {
        guard case .zoom(let id) = selection else { return nil }
        return edit.zooms.firstIndex { $0.id == id }
    }
    var selectedLayer: Int? {
        guard case .layer(let id) = selection else { return nil }
        return edit.layers.firstIndex { $0.id == id }
    }
    var selectedText: Int? {
        guard case .text(let id) = selection else { return nil }
        return edit.texts.firstIndex { $0.id == id }
    }

    /// Chapters as spans of edit time. With none saved, one chapter covers the whole edit.
    struct ChapterSpan: Identifiable {
        let id: UUID
        let index: Int
        /// Its number on the tutorial page and everywhere it's named; nil when it's left off the page.
        let number: Int?
        let first: Int
        let end: Int
        let title: String
        let color: Color
        let implicit: Bool
        /// "2 · Add a dark variant", or just the title for a step that isn't on the page.
        var label: String { number.map { "\($0) · \(title)" } ?? title }
        /// "Step 2, Add a dark variant".
        var spoken: String { number.map { "Step \($0), \(title)" } ?? "Step \(title), not on the page" }
    }

    var chapterSpans: [ChapterSpan] {
        let count = max(edit.count, 1)
        let sorted = edit.chapters.sorted { $0.start < $1.start }
        guard !sorted.isEmpty else {
            return [ChapterSpan(id: Self.wholeEdit, index: 0, number: 1, first: 0, end: count, title: "Step 1",
                                color: Self.chapterColors[0], implicit: true)]
        }
        let numbers = edit.stepNumbers
        return sorted.enumerated().map { i, chapter in
            let end = i + 1 < sorted.count ? sorted[i + 1].start : count
            return ChapterSpan(id: chapter.id, index: i, number: numbers[chapter.id], first: chapter.start, end: max(end, chapter.start + 1),
                               title: chapter.title, color: Self.chapterColors[chapter.color % Self.chapterColors.count],
                               implicit: false)
        }
    }

    var map: TimelineMap {
        TimelineMap(spans: chapterSpans.map { ($0.first, $0.end, folded.contains($0.id)) }, pixelsPerFrame: pixelsPerFrame)
    }

    /// Recorded clicks and shortcuts placed in edit time through each clip's trim and order.
    struct PlacedEvent: Identifiable {
        var id: String { key }
        let frame: Int
        let event: InputEvent
        /// Stable name for hiding and styling this event: "file name@seconds".
        let key: String
        let file: URL
        /// The clip it was recorded in.
        let clip: Clip
        /// Left out of the video, but still on the Input track so it can be shown again.
        let hidden: Bool
        var click: Bool { event.kind == "click" }
    }

    var placedEvents: [PlacedEvent] {
        var result: [PlacedEvent] = []
        var start = 0
        for clip in edit.clips {
            for event in events[clip.file] ?? [] {
                let source = Int((event.seconds * Double(frameRate)).rounded())
                let key = "\(clip.file.lastPathComponent)@\(String(format: "%.3f", event.seconds))"
                if source >= clip.first && source < clip.end {
                    result.append(PlacedEvent(frame: start + source - clip.first, event: event, key: key, file: clip.file, clip: clip,
                                              hidden: edit.hiddenEvents.contains(key)))
                }
            }
            start += clip.count
        }
        return result
    }

    func inputStyle(_ key: String) -> InputStyle { edit.inputOverrides[key] ?? edit.inputStyle }

    /// When a click or shortcut shows in the edit, after any nudging. A click with ⇧, ⌘ or another modifier
    /// lasts while the button was held (at least the badge length); a plain click lasts its ripple.
    func inputSpan(_ item: PlacedEvent) -> (first: Int, end: Int) {
        let style = inputStyle(item.key)
        let timing = edit.inputTiming[item.key] ?? InputTiming()
        let first = max(0, item.frame + timing.shift)
        let held = item.event.until.map { Int((($0 - item.event.seconds) * Double(frameRate)).rounded()) } ?? 0
        let natural = item.click ? (item.event.modifiers != nil ? max(style.keyFrames, held) : style.clickFrames) : style.keyFrames
        return (first, first + max(3, timing.length ?? natural))
    }

    /// Input items that overlap in time go on separate rows of the Input track, like text.
    var inputLanes: (row: [String: Int], count: Int) {
        var ends: [Int] = []
        var row: [String: Int] = [:]
        for (key, span) in placedEvents.map({ ($0.key, inputSpan($0)) }).sorted(by: { ($0.1.first, $0.1.end) < ($1.1.first, $1.1.end) }) {
            if let free = ends.firstIndex(where: { $0 <= span.first }) { row[key] = free; ends[free] = span.end }
            else { row[key] = ends.count; ends.append(span.end) }
        }
        return (row, max(1, ends.count))
    }

    /// The clicks and shortcuts the video shows, where and when. The preview and the export both draw these.
    /// Badges that show at the same time stack rather than replace each other.
    var inputMarks: [InputMark] { inputMarks(without: nil) }

    /// - Parameter framing: a zoom to leave out, as the preview does while its framing is redrawn.
    func inputMarks(without framing: UUID?) -> [InputMark] {
        let zooms = edit.zooms.filter { $0.id != framing }
        let placed = placedEvents.filter { !$0.hidden }.map { ($0, inputSpan($0)) }.sorted { $0.1.first < $1.1.first }
        var marks: [InputMark] = []
        var badges: [InputMark] = []
        for (item, span) in placed {
            // Sized for a picture 1080 pixels on its short side, like text.
            var style = inputStyle(item.key)
            style.clickSize *= edit.canvas.unit
            style.keySize *= edit.canvas.unit
            if item.click {
                guard let x = item.event.x, let y = item.event.y, let size = sourceSize(item.file) else { continue }
                let ripple = item.event.modifiers == nil ? span.end : span.first + max(1, style.clickFrames)
                marks.append(InputMark(key: item.key, first: span.first, end: ripple, click: true, keys: nil,
                                       path: clickPath(item, x: x, y: y, source: size, first: span.first, end: ripple, zooms: zooms), style: style))
                guard let mods = item.event.modifiers else { continue }
                badges.append(InputMark(key: item.key + "#keys", first: span.first, end: span.end, click: false,
                                        keys: mods + (item.event.drag == true ? " Drag" : " Click"), style: style))
            } else {
                badges.append(InputMark(key: item.key, first: span.first, end: span.end, click: false,
                                        keys: item.event.keys, style: style))
            }
        }
        // Each badge takes the lowest row free for its whole time on screen.
        var ends: [Int] = []
        for var badge in badges {
            if let free = ends.firstIndex(where: { $0 <= badge.first }) { badge.row = free; ends[free] = badge.end }
            else { badge.row = ends.count; ends.append(badge.end) }
            marks.append(badge)
        }
        return marks
    }

    /// Where a click's spot is on the video from `first` up to `end`. It stays on what was clicked while zooms and
    /// the recording's place change under it. Once the video cuts to another recording the spot is gone, so the
    /// mark finishes where it was.
    private func clickPath(_ item: PlacedEvent, x: Double, y: Double, source: CGSize, first: Int, end: Int, zooms: [Zoom]) -> [InputMark.Stop] {
        var shown: [(first: Int, end: Int, clip: Clip)] = []
        var start = 0
        for clip in edit.clips { shown.append((start, start + clip.count, clip)); start += clip.count }
        let edges = Set(shown.map(\.first) + zooms.flatMap { [$0.first, $0.end] }).filter { $0 > first && $0 < end }
        var path: [InputMark.Stop] = []
        for frame in [first] + edges.sorted() {
            let here = shown.first { $0.first <= frame && frame < $0.end }?.clip
            // Nudged off its own recording, it starts where that recording has it.
            guard here?.file == item.file || path.isEmpty else { continue }
            let clip = here.flatMap { $0.file == item.file ? $0 : nil } ?? item.clip
            let point = Render.outputPoint(source: source, x: x, y: y, placement: placement(of: clip),
                                           zoom: zooms.last { $0.first <= frame && frame < $0.end }, canvas: edit.canvas)
            if point != path.last?.point { path.append(InputMark.Stop(frame: frame, point: point)) }
        }
        return path
    }

    /// Changes how one click or shortcut looks, or every one when it isn't styled on its own.
    func setInputStyle(_ key: String?, _ body: (inout InputStyle) -> Void) {
        change { edit in
            if let key, var own = edit.inputOverrides[key] { body(&own); edit.inputOverrides[key] = own }
            else { body(&edit.inputStyle) }
        }
    }

    func setInputOwnStyle(_ key: String, _ own: Bool) {
        change { edit in edit.inputOverrides[key] = own ? edit.inputStyle : nil }
    }

    func setEventHidden(_ key: String, _ hidden: Bool) {
        change { edit in if hidden { edit.hiddenEvents.insert(key) } else { edit.hiddenEvents.remove(key) } }
    }

    /// Edit points for previous and next: clip starts, zoom and text edges, chapter starts.
    var editPoints: [Int] {
        var points = Set<Int>([0, edit.count])
        var start = 0
        for clip in edit.clips { points.insert(start); start += clip.count }
        for zoom in edit.zooms { points.insert(zoom.first); points.insert(zoom.end) }
        for text in edit.texts { points.insert(text.first); points.insert(text.end) }
        for caption in edit.captions { points.insert(caption.first); points.insert(caption.end) }
        for chapter in edit.chapters { points.insert(chapter.start) }
        return points.sorted()
    }

    func track(of selection: Selection?) -> Track {
        switch selection {
        case .zoom: .zoom
        case .text: .text
        case .caption: .caption
        case .input: .input
        case .sound: .audio
        default: .video
        }
    }

    // MARK: Undo

    /// Call before a change. A drag calls it once at its start, so the whole drag undoes in one step.
    func checkpoint() {
        undoStack.append((edit, project))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
        canUndo = true
        canRedo = false
    }

    func change(_ body: (inout Edit) -> Void) {
        checkpoint()
        body(&edit)
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append((edit, project))
        restore(previous)
        validateSelection()
        canUndo = !undoStack.isEmpty
        canRedo = true
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((edit, project))
        restore(next)
        validateSelection()
        canUndo = true
        canRedo = !redoStack.isEmpty
    }

    /// Undo can reach back past New Project and Open. The project it returns to gets its own file back, so it's never
    /// saved over the one that was open.
    private func restore(_ state: (edit: Edit, project: UUID)) {
        sharing = false
        edit = state.edit
        sharing = true
        lookChange = nil
        guard state.project != project else { return }
        project = state.project
        fileURL = projectFiles[project]
        savedData = nil
    }

    /// Makes this the first state undo can reach.
    func forgetUndo() {
        undoStack = []
        redoStack = []
        canUndo = false
        canRedo = false
    }

    private func validateSelection() {
        switch selection {
        case .clip(let id) where !edit.clips.contains(where: { $0.id == id }): selection = nil
        case .zoom(let id) where !edit.zooms.contains(where: { $0.id == id }): selection = nil
        case .text(let id) where !edit.texts.contains(where: { $0.id == id }): selection = nil
        case .caption(let id) where !edit.captions.contains(where: { $0.id == id }): selection = nil
        case .chapter(let id) where !edit.chapters.contains(where: { $0.id == id }): selection = nil
        case .layer(let id) where !edit.layers.contains(where: { $0.id == id }): selection = nil
        case .sound(let id) where !edit.sounds.contains(where: { $0.id == id }): selection = nil
        case .input(let key) where !placedEvents.contains(where: { $0.key == key }): selection = nil
        default: break
        }
    }

    // MARK: Preview

    private func scheduleRender() {
        renderTask?.cancel()
        let snapshot = edit
        let exclude = framingZoom
        renderTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled else { return }
            let resume = self.frame
            let wasPlaying = self.player.rate
            guard snapshot.count > 0 else { self.player.replaceCurrentItem(with: nil); return }
            var preview = snapshot
            if let exclude { preview.zooms.removeAll { $0.id == exclude } }
            do {
                let shapes = CutoutShapes(after: cutouts), frames = LiveFrame()
                let render = try await Render(edit: preview, muted: hidden.contains(.audio), silences: micMutes, cutouts: shapes, live: frames)
                guard !Task.isCancelled else { return }
                cutouts = shapes
                live = frames
                let item = render.item()
                self.player.replaceCurrentItem(with: item)
                Task { @MainActor [weak item] in
                    try? await Task.sleep(for: .seconds(2))
                    if let item, item.status == .failed {
                        NSLog("demo it: preview failed: %@", item.error?.localizedDescription ?? "unknown")
                    }
                }
                self.seek(resume)
                if wasPlaying != 0 { self.player.rate = wasPlaying }
            } catch {
                NSLog("demo it: preview render failed: %@", String(describing: error))
                if !Task.isCancelled { self.player.replaceCurrentItem(with: nil); self.fail(error.localizedDescription) }
            }
        }
    }

    // MARK: Playback

    func seek(_ target: Int) {
        let f = max(0, min(edit.count, target))
        frame = f
        live.want(frameOnScreen)
        player.seek(to: time(f), toleranceBefore: .zero, toleranceAfter: .zero)
        prime()
    }

    /// Once the playhead rests, gets the next moment ready, so Play starts at once.
    private func prime() {
        priming?.cancel()
        guard player.rate == 0 else { return }
        priming = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            // A preview that was just rebuilt isn't ready to be asked yet.
            for _ in 0..<50 {
                guard !Task.isCancelled, let self, self.player.rate == 0, let item = self.player.currentItem, item.status != .failed else { return }
                if item.status == .readyToPlay, self.player.status == .readyToPlay {
                    self.player.preroll(atRate: 1) { _ in }
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func step(_ frames: Int) {
        player.pause()
        seek(frame + frames)
    }

    func togglePlay() {
        if player.rate != 0 {
            player.pause()
        } else {
            if frame >= edit.count - 1 { seek(0) }
            player.play()
        }
    }

    /// J, K and L: each press of J or L doubles the speed in that direction, up to 4×. K stops.
    func shuttle(_ direction: Int) {
        guard direction != 0 else { player.pause(); return }
        let current = player.rate
        if direction > 0 {
            player.rate = current > 0 ? min(current * 2, 4) : 1
        } else {
            player.rate = current < 0 ? max(current * 2, -4) : -1
        }
    }

    func previousEdit() { seek(editPoints.last { $0 < frame } ?? 0) }
    func nextEdit() { seek(editPoints.first { $0 > frame } ?? edit.count) }

    // MARK: Clips

    func split(at target: Int? = nil) {
        let at = target ?? frame
        // A selected overlay, text or zoom under the playhead splits instead of the main row.
        if let selection, case .clip = selection {} else if let selection, let (a, b) = range(of: selection), a < at, at < b {
            splitItem(selection, at: at)
            return
        }
        guard !locked.contains(.video) else { status = "Unlock the Video track to split."; return }
        var start = 0
        for index in edit.clips.indices {
            let clip = edit.clips[index]
            if start < at && at < start + clip.count {
                var tail = clip
                tail.id = UUID()
                tail.first += at - start
                tail.audio.fadeIn = 0          // the fade out stays with the second half, the fade in with the first
                change { edit in
                    edit.clips[index].end = tail.first
                    edit.clips[index].audio.fadeOut = 0
                    edit.clips.insert(tail, at: index + 1)
                }
                selection = .clip(tail.id)
                status = ""
                return
            }
            start += clip.count
        }
        status = "Move the playhead inside a clip to split it."
    }

    /// Splits an overlay clip, text or zoom in two at `at`. Both halves keep every setting; the second
    /// half of an overlay starts further into its source.
    func splitItem(_ item: Selection, at: Int) {
        guard !locked.contains(track(of: item)), let (a, b) = range(of: item), a + 1 <= at, at <= b - 1 else {
            status = "Click inside the item, away from its ends, to split it."
            return
        }
        switch item {
        case .sound(let id):
            guard let i = edit.sounds.firstIndex(where: { $0.id == id }) else { return }
            var tail = edit.sounds[i]
            tail.id = UUID()
            tail.first += at - tail.start
            tail.start = at
            tail.audio.fadeIn = 0
            change { edit in
                edit.sounds[i].end = tail.first
                edit.sounds[i].audio.fadeOut = 0
                edit.sounds.append(tail)
            }
            selection = .sound(tail.id)
        case .layer(let id):
            guard let i = edit.layers.firstIndex(where: { $0.id == id }) else { return }
            var tail = edit.layers[i]
            tail.id = UUID()
            tail.first += at - tail.start
            tail.start = at
            tail.audio.fadeIn = 0
            change { edit in
                edit.layers[i].end = tail.first
                edit.layers[i].audio.fadeOut = 0
                edit.layers.append(tail)
            }
            selection = .layer(tail.id)
        case .text(let id):
            guard let i = edit.texts.firstIndex(where: { $0.id == id }) else { return }
            var tail = edit.texts[i]
            tail.id = UUID(); tail.first = at
            change { edit in edit.texts[i].end = at; edit.texts.append(tail) }
            selection = .text(tail.id)
        case .caption(let id):
            guard let i = edit.captions.firstIndex(where: { $0.id == id }) else { return }
            var tail = edit.captions[i]
            tail.id = UUID(); tail.first = at
            change { edit in edit.captions[i].end = at; edit.captions.append(tail) }
            selection = .caption(tail.id)
        case .zoom(let id):
            guard let i = edit.zooms.firstIndex(where: { $0.id == id }) else { return }
            var tail = edit.zooms[i]
            tail.id = UUID(); tail.first = at
            change { edit in edit.zooms[i].end = at; edit.zooms.append(tail) }
            selection = .zoom(tail.id)
        default:
            split(at: at)
        }
        AccessibilityNotification.Announcement("Split at \(shortClock(frames: at))").post()
    }

    func moveClip(_ id: UUID, to destination: Int) {
        guard !locked.contains(.video), let index = edit.clips.firstIndex(where: { $0.id == id }) else { return }
        let target = max(0, min(edit.clips.count - 1, destination))
        guard target != index else { return }
        change { edit in
            let clip = edit.clips.remove(at: index)
            edit.clips.insert(clip, at: target)
        }
    }

    func trimClip(startEdge: Bool) {
        guard let index = selectedClip, !locked.contains(.video) else { return }
        let start = edit.start(of: index)
        let offset = frame - start
        guard offset > 0, offset < edit.clips[index].count else {
            status = "Move the playhead inside the selected clip."
            return
        }
        change { edit in
            if startEdge { edit.clips[index].first += offset } else { edit.clips[index].end = edit.clips[index].first + offset }
        }
        if startEdge { seek(start) }
        status = ""
    }

    /// Longest the clip can run, from the source file's length.
    func sourceLength(_ clip: Clip) -> Int { sourceLengths[clip.file] ?? clip.end }

    // MARK: Zooms and text

    func addZoom(first: Int, end: Int, box: CGRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)) {
        guard !locked.contains(.zoom), edit.count > 0 else { return }
        let a = max(0, min(first, end)), b = min(edit.count, max(first, end))
        guard b - a >= 3 else { return }
        let zoom = Zoom(first: a, end: b, box: box)
        change { $0.zooms.append(zoom) }
        selection = .zoom(zoom.id)
    }

    func setZoomScale(_ index: Int, _ scale: CGFloat) {
        let box = edit.zooms[index].box
        let side = 1 / max(1, min(4, scale))
        let aspect = box.height > 0 ? box.width / box.height : 1
        var w = aspect >= 1 ? side : side * aspect
        var h = aspect >= 1 ? side / aspect : side
        w = min(1, w); h = min(1, h)
        let x = min(max(0, box.midX - w / 2), 1 - w)
        let y = min(max(0, box.midY - h / 2), 1 - h)
        edit.zooms[index].box = CGRect(x: x, y: y, width: w, height: h)
    }

    func addText(at target: Int) {
        guard !locked.contains(.text), edit.count > 0 else { return }
        let first = max(0, min(target, edit.count - 1))
        let item = TextItem(first: first, end: min(edit.count, first + 2 * Int(frameRate)), text: "New text")
        change { $0.texts.append(item) }
        selection = .text(item.id)
    }

    /// Adds a 2-second zoom starting at `target`, centred at 2×.
    func addZoom(at target: Int) {
        addZoom(first: target, end: min(edit.count, target + 2 * Int(frameRate)))
    }

    /// Adds text at `target`, centred on `point` in the frame (0–1) when given.
    func addText(at target: Int, point: CGPoint?) {
        addText(at: target)
        guard let point, let i = selectedText else { return }
        edit.texts[i].x = min(0.95, max(0.05, point.x))
        edit.texts[i].y = min(0.95, max(0.05, point.y))
    }

    /// Copies the selected zoom or text to start right after the original.
    func duplicateSelection() {
        guard let selection, !locked.contains(track(of: selection)) else { return }
        switch selection {
        case .zoom(let id):
            guard var copy = edit.zooms.first(where: { $0.id == id }) else { return }
            let length = copy.end - copy.first
            copy.id = UUID(); copy.first = min(copy.end, edit.count - length); copy.end = copy.first + length
            change { $0.zooms.append(copy) }
            self.selection = .zoom(copy.id)
        case .text(let id):
            guard var copy = edit.texts.first(where: { $0.id == id }) else { return }
            let length = copy.end - copy.first
            copy.id = UUID(); copy.first = min(copy.end, edit.count - length); copy.end = copy.first + length
            change { $0.texts.append(copy) }
            self.selection = .text(copy.id)
        case .caption(let id):
            guard var copy = edit.captions.first(where: { $0.id == id }) else { return }
            let length = copy.end - copy.first
            copy.id = UUID(); copy.first = min(copy.end, edit.count - length); copy.end = copy.first + length
            change { $0.captions.append(copy) }
            self.selection = .caption(copy.id)
        case .layer(let id):
            guard var copy = edit.layers.first(where: { $0.id == id }) else { return }
            copy.id = UUID(); copy.start = min(copy.stop, max(0, edit.count - copy.count))
            change { $0.layers.append(copy) }
            self.selection = .layer(copy.id)
        default:
            status = "Duplicate works on zooms, text and overlay clips."
        }
    }

    func setTransition(_ transition: Zoom.Transition) {
        guard case .zoom(let id) = selection, let i = edit.zooms.firstIndex(where: { $0.id == id }), !locked.contains(.zoom) else { return }
        change { $0.zooms[i].transition = transition }
    }

    /// Starts redrawing the selected zoom's framing on the preview.
    func editFraming() {
        guard case .zoom(let id) = selection else { tool = .framing; return }
        framingZoom = id
        tool = .framing
    }

    /// Shows the selected clip's source movie in Finder.
    func revealSelectedClip() {
        guard let i = selectedClip else { return }
        NSWorkspace.shared.activateFileViewerSelecting([edit.clips[i].file])
    }

    func hideEvent(_ key: String) { change { $0.hiddenEvents.insert(key) } }
    func showAllEvents() { change { $0.hiddenEvents = [] } }

    func setChapterColor(_ id: UUID, _ color: Int) {
        guard let i = edit.chapters.firstIndex(where: { $0.id == id }) else { return }
        change { $0.chapters[i].color = color }
    }

    func toggleFold(_ id: UUID) {
        if folded.contains(id) { folded.remove(id) } else { folded.insert(id) }
    }

    /// Moves or resizes an item. A move (same length) carries the rest of the selection and the
    /// item's group by the same number of frames; a trim changes only the item.
    func setRange(_ selection: Selection, first: Int, end: Int) {
        let before = range(of: selection)
        setRangeOne(selection, first: first, end: end)
        guard let before, let after = range(of: selection), after.1 - after.0 == before.1 - before.0 else { return }
        let shift = after.0 - before.0
        guard shift != 0 else { return }
        for mate in companions(of: selection) {
            guard let (a, b) = range(of: mate) else { continue }
            setRangeOne(mate, first: a + shift, end: b + shift)
        }
    }

    /// Moves or resizes a zoom or text range, kept within the edit and at least three frames long.
    private func setRangeOne(_ selection: Selection, first: Int, end: Int) {
        let total = edit.count
        let length = max(3, end - first)
        let a = max(0, min(first, total - length))
        let b = min(total, a + length)
        switch selection {
        case .input(let key):
            // Inputs may start anywhere from 0; the recording isn't touched, only a shift and a length.
            guard let item = placedEvents.first(where: { $0.key == key }) else { return }
            let start = max(0, first)
            let current = inputSpan(item)
            // A move keeps the length as it was (following the style unless it was set); an edge sets it.
            let length = end - first == current.end - current.first ? edit.inputTiming[key]?.length : max(3, end - first)
            edit.inputTiming[key] = InputTiming(shift: start - item.frame, length: length)
        case .zoom(let id):
            if let i = edit.zooms.firstIndex(where: { $0.id == id }) { edit.zooms[i].first = a; edit.zooms[i].end = b }
        case .text(let id):
            if let i = edit.texts.firstIndex(where: { $0.id == id }) { edit.texts[i].first = a; edit.texts[i].end = b }
        case .caption(let id):
            if let i = edit.captions.firstIndex(where: { $0.id == id }) { edit.captions[i].first = a; edit.captions[i].end = b }
        case .layer(let id):
            // Overlays aren't held inside the edit: they can start anywhere from 0 and run past the main clips.
            guard let i = edit.layers.firstIndex(where: { $0.id == id }) else { return }
            var layer = edit.layers[i]
            let source = sourceLength(Clip(file: layer.file, first: 0, end: layer.end))
            if end - first == layer.count {
                layer.start = max(0, first)                                   // moved
            } else if first != layer.start {
                let shift = max(-layer.first, min(layer.count - 3, max(0, first) - layer.start))
                layer.first += shift                                          // start edge: trims the in point
                layer.start += shift
            } else {
                layer.end = max(layer.first + 3, min(source, layer.first + (end - first)))   // end edge
            }
            edit.layers[i] = layer
        case .sound(let id):
            // Like overlays: anywhere from 0, past the end too. The edges trim the source in and out points.
            guard let i = edit.sounds.firstIndex(where: { $0.id == id }) else { return }
            var item = edit.sounds[i]
            if end - first == item.count {
                item.start = max(0, first)
            } else if first != item.start {
                let shift = max(-item.first, min(item.count - 3, max(0, first) - item.start))
                item.first += shift
                item.start += shift
            } else {
                item.end = max(item.first + 3, min(item.sourceFrames, item.first + (end - first)))
            }
            edit.sounds[i] = item
        default: break
        }
    }

    // MARK: Overlay clips

    /// Lifts a main clip onto an overlay row, where it plays over the clips below: from where it was,
    /// or from `start` when it was dragged there.
    func moveClipToOverlay(_ id: UUID, start: Int? = nil, row: Int = 0) {
        guard !locked.contains(.video), let i = edit.clips.firstIndex(where: { $0.id == id }) else { return }
        guard edit.clips.count > 1 else { status = "Keep at least one clip on the main row."; return }
        let clip = edit.clips[i]
        var layer = LayerClip(file: clip.file, first: clip.first, end: clip.end, start: max(0, start ?? edit.start(of: i)))
        layer.row = row
        layer.effects = clip.effects
        layer.effectsBypassed = clip.effectsBypassed
        layer.audio = clip.audio
        if let placement = clip.placement, let source = sourceSize(clip.file) { layer.take(placement, source: source, canvas: edit.canvas) }
        // Select the new item first, so nothing on screen looks up the clip after it's gone.
        selection = nil
        change { edit in
            edit.clips.remove(at: i)
            edit.layers.append(layer)
        }
        selection = .layer(layer.id)
        settleLayerRows()
        announceLayer(layer.id)
    }

    /// Stores each overlay's row as it's shown, so a later move starts from what you see.
    func settleLayerRows() {
        let rows = LayerClip.rows(edit.layers).row
        for i in edit.layers.indices where edit.layers[i].row != rows[edit.layers[i].id] {
            edit.layers[i].row = rows[edit.layers[i].id] ?? 0
        }
    }

    /// Puts an overlay on a shown row; one past the top makes a new row. Used live while dragging.
    func setLayerRow(_ id: UUID, _ row: Int) {
        settleLayerRows()
        guard let i = edit.layers.firstIndex(where: { $0.id == id }) else { return }
        let top = LayerClip.rows(edit.layers).count
        let target = max(0, min(row, top))
        if edit.layers[i].row != target { edit.layers[i].row = target }
    }

    /// ⌥↑ / ⌥↓: up or down an overlay row. Down from the lowest row goes back to the main row.
    func moveLayerRow(_ id: UUID, by step: Int) {
        guard !locked.contains(.video), edit.layers.contains(where: { $0.id == id }) else { return }
        let current = LayerClip.rows(edit.layers).row[id] ?? 0
        if current + step < 0 { moveLayerToMain(id); return }
        checkpoint()
        setLayerRow(id, current + step)
        settleLayerRows()
        announceLayer(id)
    }

    /// Says where an overlay is now, for VoiceOver.
    func announceLayer(_ id: UUID) {
        guard let layer = edit.layers.first(where: { $0.id == id }) else { return }
        let rows = LayerClip.rows(edit.layers).row
        let text = "\(overlayName(id)), row \((rows[id] ?? 0) + 2), \(layer.isFullFrame ? "full frame" : "inset"), \(shortClock(frames: layer.start)) to \(shortClock(frames: layer.stop))"
        AccessibilityNotification.Announcement(text).post()
    }

    // MARK: Snapping

    /// Frames an item's edges snap to while it's dragged: the playhead, the start, every clip
    /// boundary on the main row, chapter starts, and the edges of every other zoom, text and overlay. What moves
    /// along with the item is left out, or the item would stick to where its partners were a moment ago.
    func snapTargets(excluding item: Selection, moving: Bool) -> [Int] {
        var out: Set<Selection> = [item]
        if moving { out.formUnion(companions(of: item)) }
        // A camera take and its sound stay together through moves and trims.
        for one in out {
            if case .layer(let id) = one { out.formUnion(edit.linkedSounds(of: id).map { .sound($0) }) }
            if case .sound(let id) = one, let layer = edit.sounds.first(where: { $0.id == id })?.linkedLayer {
                out.insert(.layer(layer))
                out.formUnion(edit.linkedSounds(of: layer).map { .sound($0) })
            }
        }
        // Not `edit.count`: when this item is the last one, that's its own end.
        var points = Set([0, edit.mainCount, frame])
        var start = 0
        for clip in edit.clips { points.insert(start); start += clip.count }
        for zoom in edit.zooms where !out.contains(.zoom(zoom.id)) { points.formUnion([zoom.first, zoom.end]) }
        for text in edit.texts where !out.contains(.text(text.id)) { points.formUnion([text.first, text.end]) }
        for caption in edit.captions where !out.contains(.caption(caption.id)) { points.formUnion([caption.first, caption.end]) }
        for layer in edit.layers where !out.contains(.layer(layer.id)) { points.formUnion([layer.start, layer.stop]) }
        for sound in edit.sounds where !out.contains(.sound(sound.id)) { points.formUnion([sound.start, sound.stop]) }
        for chapter in edit.chapters { points.insert(chapter.start) }
        return points.sorted()
    }

    /// What a main clip's edges snap to while it's trimmed or lifted onto an overlay row: the playhead, the clips
    /// before it, and everything on the other tracks. Its own end and the clips after it move with it, so not those.
    func snapTargets(forClip id: UUID) -> [Int] {
        guard let index = edit.clips.firstIndex(where: { $0.id == id }) else { return [] }
        var points = Set([0, frame])
        for i in 0..<index { points.insert(edit.start(of: i)) }
        for zoom in edit.zooms { points.formUnion([zoom.first, zoom.end]) }
        for text in edit.texts { points.formUnion([text.first, text.end]) }
        for caption in edit.captions { points.formUnion([caption.first, caption.end]) }
        for layer in edit.layers where layer.linkedClip != id { points.formUnion([layer.start, layer.stop]) }
        for sound in edit.sounds { points.formUnion([sound.start, sound.stop]) }
        return points.sorted()
    }

    /// How far to shift so the nearest of `edges` lands on a target within `reach` frames, and that target.
    static func snap(_ edges: [Int], to targets: [Int], reach: Int) -> (shift: Int, frame: Int)? {
        var best: (shift: Int, frame: Int)?
        for edge in edges {
            for target in targets where abs(target - edge) <= reach {
                if best == nil || abs(target - edge) < abs(best!.shift) { best = (target - edge, target) }
            }
        }
        return best
    }

    /// Puts an overlay clip back into the main sequence, at the clip boundary nearest its start.
    func moveLayerToMain(_ id: UUID) {
        guard !locked.contains(.video), let i = edit.layers.firstIndex(where: { $0.id == id }) else { return }
        let layer = edit.layers[i]
        var index = edit.clips.count
        var s = 0
        for (n, c) in edit.clips.enumerated() {
            if layer.start < s + c.count / 2 { index = n; break }
            s += c.count
        }
        var clip = Clip(file: layer.file, first: layer.first, end: layer.end)
        clip.effects = layer.effects
        clip.effectsBypassed = layer.effectsBypassed
        clip.audio = layer.audio
        clip.placement = layer.mainPlacement(source: sourceSize(layer.file), canvas: edit.canvas)
        selection = nil
        change { edit in
            edit.layers.remove(at: i)
            edit.clips.insert(clip, at: index)
        }
        selection = .clip(clip.id)
    }

    private var sizing: Set<URL> = []
    @Published private(set) var waveforms: [URL: [Float]] = [:]
    private var reading: Set<URL> = []

    /// A source's upright picture size, loading it if it isn't known yet.
    /// A file's waveform, loaded once in the background: nil while reading, empty when it has no sound.
    func waveform(_ file: URL) -> [Float]? {
        if let peaks = waveforms[file] { return peaks }
        guard !reading.contains(file) else { return nil }
        reading.insert(file)
        Task {
            var tracks = await Task.detached(priority: .utility) { await Waveform.trackPeaks(file) }.value
            // Muted while recording: drawn flat on the mic's track, as it plays.
            if let silence = micMutes[file] {
                for k in tracks.indices where silence.track == nil || silence.track == k {
                    for span in silence.spans {
                        let from = max(0, Int(span.lowerBound * Double(frameRate)))
                        let to = min(tracks[k].count, Int(span.upperBound * Double(frameRate)) + 1)
                        if from < to { for i in from..<to { tracks[k][i] = 0 } }
                    }
                }
            }
            let length = tracks.map(\.count).max() ?? 0
            waveforms[file] = (0..<length).map { i in tracks.map { i < $0.count ? $0[i] : 0 }.max() ?? 0 }
        }
        return nil
    }

    /// Changes a main clip's sound. Fade-handle drags checkpoint once at the start and pass `undoable: false`.
    func setClipAudio(_ id: UUID, undoable: Bool = true, _ body: (inout ClipAudio) -> Void) {
        guard let i = edit.clips.firstIndex(where: { $0.id == id }), !locked.contains(.audio) else { return }
        if undoable { checkpoint() }
        body(&edit.clips[i].audio)
    }

    // MARK: Effects

    /// Copied with Copy Effects, for Paste Effects on another clip.
    @Published var copiedEffects: [VideoEffect]?

    /// The effects of a main clip or overlay, or nil for anything else.
    func effects(of item: Selection?) -> (list: [VideoEffect], bypassed: Bool)? {
        switch item {
        case .clip(let id): edit.clips.first { $0.id == id }.map { ($0.effects, $0.effectsBypassed) }
        case .layer(let id): edit.layers.first { $0.id == id }.map { ($0.effects, $0.effectsBypassed) }
        default: nil
        }
    }

    func setEffects(_ item: Selection, undoable: Bool = true, _ body: (inout [VideoEffect]) -> Void) {
        guard !locked.contains(.video) else { return }
        switch item {
        case .clip(let id):
            guard let i = edit.clips.firstIndex(where: { $0.id == id }) else { return }
            if undoable { checkpoint() }
            body(&edit.clips[i].effects)
        case .layer(let id):
            guard let i = edit.layers.firstIndex(where: { $0.id == id }) else { return }
            if undoable { checkpoint() }
            body(&edit.layers[i].effects)
        default: return
        }
    }

    func setEffectsBypassed(_ item: Selection, _ value: Bool) {
        switch item {
        case .clip(let id): if let i = edit.clips.firstIndex(where: { $0.id == id }) { change { $0.clips[i].effectsBypassed = value } }
        case .layer(let id): if let i = edit.layers.firstIndex(where: { $0.id == id }) { change { $0.layers[i].effectsBypassed = value } }
        default: return
        }
        AccessibilityNotification.Announcement(value ? "Effects bypassed" : "Effects on").post()
    }

    func copyEffects(_ item: Selection?) {
        guard let list = effects(of: item)?.list, !list.isEmpty else { return }
        copiedEffects = list
        status = "Copied \(list.count) \(list.count == 1 ? "effect" : "effects")."
    }

    func pasteEffects(_ item: Selection?) {
        guard let item, let copied = copiedEffects, effects(of: item) != nil else { return }
        // Fresh ids, so the same effect can be edited on each clip separately.
        setEffects(item) { $0 += copied.map { var e = $0; e.id = UUID(); return e } }
    }

    func setLayerAudio(_ id: UUID, _ body: (inout ClipAudio) -> Void) {
        guard let i = edit.layers.firstIndex(where: { $0.id == id }) else { return }
        change { body(&$0.layers[i].audio) }
    }

    func sourceSize(_ file: URL) -> CGSize? {
        if let size = sourceSizes[file] { return size }
        guard !sizing.contains(file) else { return nil }
        sizing.insert(file)
        Task {
            let asset = AVURLAsset(url: file)
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let (size, orientation) = try? await track.load(.naturalSize, .preferredTransform) {
                sourceSizes[file] = CGRect(origin: .zero, size: size).applying(orientation).size
            }
        }
        return nil
    }

    /// Sets an overlay's mask shape. A rounded rectangle starts with rounded corners if it had none.
    func setMask(_ index: Int, _ shape: MaskShape) {
        guard edit.layers.indices.contains(index) else { return }
        change { edit in
            edit.layers[index].mask = shape
            if shape == .roundedRectangle && edit.layers[index].cornerRadius == 0 { edit.layers[index].cornerRadius = 40 }
            // Square corners: no radius, which is also how a saved project tells the two apart.
            if shape == .rectangle { edit.layers[index].cornerRadius = 0 }
        }
    }

    /// Fill or Fit. Choosing Fit on an inset also shrinks the box to the picture, so its outline and
    /// handles sit on what you can see instead of around empty bars.
    func setLayerFill(_ index: Int, _ fill: Bool) {
        guard edit.layers.indices.contains(index) else { return }
        var layer = edit.layers[index]
        layer.crop.fill = fill
        if !fill, !layer.isFullFrame, let box = fittedBox(layer) { layer.box = box }
        layer.crop = limited(layer.crop, for: layer)
        change { $0.layers[index] = layer }
    }

    /// The box shrunk around the picture it shows in Fit, keeping its centre. Nil when it already fits
    /// or the source's size isn't known yet.
    func fittedBox(_ layer: LayerClip) -> CGRect? {
        guard let source = sourceSize(layer.file), source.width > 0, source.height > 0 else { return nil }
        let w = layer.box.width * canvas.width, h = layer.box.height * canvas.height
        let aspect = source.width / source.height
        let fw = min(w, h * aspect), fh = min(h, w / aspect)
        guard abs(fw - w) > 1 || abs(fh - h) > 1 else { return nil }
        let box = CGRect(x: (layer.box.midX * canvas.width - fw / 2) / canvas.width,
                         y: (layer.box.midY * canvas.height - fh / 2) / canvas.height,
                         width: fw / canvas.width, height: fh / canvas.height)
        return box
    }

    func fitBoxToPicture(_ index: Int) {
        guard edit.layers.indices.contains(index), let box = fittedBox(edit.layers[index]) else { return }
        setLayerBox(index, box)
    }

    /// Makes an overlay full frame (a cutaway) or a smaller box (an inset). A camera take's inset is where a new
    /// take lands.
    func setLayerFrame(_ index: Int, inset: Bool) {
        guard edit.layers.indices.contains(index) else { return }
        if inset, CameraTake.isTake(edit.layers[index].file) { placeInCorner(index); return }
        let box = inset ? CGRect(x: 0.46, y: 0.04, width: 0.5, height: 0.5) : LayerClip.fullFrame
        guard !inset, CameraTake.isTake(edit.layers[index].file), edit.layers[index].mask != .rectangle else { setLayerBox(index, box); return }
        // The corner's circle or rounded shape is for the corner; full frame, a camera take fills the picture.
        let crop = crop(of: edit.layers[index], in: box)
        change {
            $0.layers[index].box = box
            $0.layers[index].crop = crop
            $0.layers[index].mask = .rectangle
            $0.layers[index].cornerRadius = 0
        }
    }

    func range(of selection: Selection) -> (Int, Int)? {
        switch selection {
        case .zoom(let id): edit.zooms.first { $0.id == id }.map { ($0.first, $0.end) }
        case .text(let id): edit.texts.first { $0.id == id }.map { ($0.first, $0.end) }
        case .caption(let id): edit.captions.first { $0.id == id }.map { ($0.first, $0.end) }
        case .layer(let id): edit.layers.first { $0.id == id }.map { ($0.start, $0.stop) }
        case .sound(let id): edit.sounds.first { $0.id == id }.map { ($0.start, $0.stop) }
        case .input(let key): placedEvents.first { $0.key == key }.map { inputSpan($0) }
        default: nil
        }
    }

    /// Comma and period: move the selected range, or nudge the playhead when nothing movable is selected.
    func nudge(_ frames: Int) {
        guard let selection, let (a, b) = range(of: selection), !locked.contains(track(of: selection)) else {
            step(frames)
            return
        }
        checkpoint()
        setRange(selection, first: a + frames, end: b + frames)
    }

    // MARK: Chapters

    func addChapter(at target: Int? = nil) {
        guard edit.count > 0 else { status = EditorError.empty.localizedDescription; return }
        let at = max(0, min(target ?? frame, max(0, edit.count - 1)))
        if edit.chapters.contains(where: { $0.start == at }) { status = "A step already starts here." }
        else { change { edit in
            if edit.chapters.isEmpty { edit.chapters.append(Chapter(start: 0, title: "Step 1", color: 0)) }
            guard !edit.chapters.contains(where: { $0.start == at }) else { return }
            let next = edit.chapters.count
            edit.chapters.append(Chapter(start: at, title: "Step \(next + 1)", color: next))
            edit.chapters.sort { $0.start < $1.start }
        } }
        if let made = edit.chapters.first(where: { $0.start == at }) { selection = .chapter(made.id) }
        // Type its name right away, unless steps are being marked while the video plays.
        if viewMode == .steps && player.rate == 0 { focusStepTitle = true }
    }

    var currentChapter: ChapterSpan? { chapterSpans.last { $0.first <= frame } ?? chapterSpans.first }

    func foldCurrent() { if let c = currentChapter { folded.insert(c.id) } }
    func unfoldCurrent() {
        if let c = currentChapter, folded.contains(c.id) { folded.remove(c.id) } else { folded = [] }
    }
    func focusCurrent() {
        guard let c = currentChapter else { return }
        folded = Set(chapterSpans.map(\.id)).subtracting([c.id])
    }

    // MARK: Selection

    func deleteSelection() {
        let all = selectedSet.filter { !locked.contains(track(of: $0)) }
        guard !all.isEmpty else { if let selection { noteInactive(track(of: selection)) }; return }
        // A breadcrumb for crash reports: what was deleted.
        NSLog("demo it: delete %@", String(describing: all))
        change { edit in
            for selection in all { switch selection {
            case .clip(let id): edit.clips.removeAll { $0.id == id }
            case .zoom(let id): edit.zooms.removeAll { $0.id == id }
            case .text(let id): edit.texts.removeAll { $0.id == id }
            case .caption(let id): edit.captions.removeAll { $0.id == id }
            case .chapter(let id): edit.chapters.removeAll { $0.id == id }
            case .layer(let id):
                // Its linked sound (a camera take's mic) goes with it.
                edit.sounds.removeAll { $0.linkedLayer == id }
                edit.layers.removeAll { $0.id == id }
            case .sound(let id): edit.sounds.removeAll { $0.id == id }
            case .input(let key): edit.hiddenEvents.insert(key)
            } }
            // The first step always starts with the video, so deleting it hands its time to the next one.
            if all.contains(where: { if case .chapter = $0 { true } else { false } }),
               let i = edit.chapters.indices.min(by: { edit.chapters[$0].start < edit.chapters[$1].start }) {
                edit.chapters[i].move(to: 0)
            }
            // Groups lose what was deleted; one left on its own isn't a group.
            edit.groups = edit.groups.map { $0.filter { !all.contains($0) } }.filter { $0.count > 1 }
        }
        setSelection(nil, extra: [])
        if all.count > 1 { AccessibilityNotification.Announcement("Deleted \(all.count) items").post() }
    }

    // MARK: Several at once

    var selectedSet: Set<Selection> { selection.map { extra.union([$0]) } ?? extra }
    func isSelected(_ item: Selection) -> Bool { selection == item || extra.contains(item) }
    /// Locked or collapsed: its items can't be picked or moved directly.
    func inactive(_ track: Track) -> Bool { locked.contains(track) || collapsed.contains(track) }

    /// A click: ⌘ adds or removes it, ⇧ adds it, a plain click selects it and its group (⌥ just it).
    func select(_ item: Selection) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) || flags.contains(.shift) {
            if flags.contains(.command) && isSelected(item) {
                var rest = selectedSet
                rest.remove(item)
                setSelection(rest.first, extra: Set(rest.dropFirst()))
            } else {
                setSelection(item, extra: selectedSet.subtracting([item]).union(flags.contains(.option) ? [] : groupMates(of: item)))
            }
        } else if flags.contains(.option) {
            setSelection(item, extra: [])
        } else {
            setSelection(item, extra: groupMates(of: item))
        }
        let n = selectedSet.count
        if n > 1 { AccessibilityNotification.Announcement("\(n) items selected").post() }
    }

    func setSelection(_ primary: Selection?, extra others: Set<Selection>) {
        keepExtra = true
        selection = primary
        extra = primary == nil ? [] : others.subtracting([primary!])
        keepExtra = false
    }

    /// Selects every item on unlocked, open tracks (not chapters or recorded input).
    func selectAll() {
        var all: [Selection] = []
        if !inactive(.video) { all += edit.clips.map { .clip($0.id) } + edit.layers.map { .layer($0.id) } }
        if !inactive(.zoom) { all += edit.zooms.map { .zoom($0.id) } }
        if !inactive(.text) { all += edit.texts.map { .text($0.id) } }
        if !inactive(.caption) { all += edit.captions.map { .caption($0.id) } }
        if !inactive(.audio) { all += edit.sounds.map { .sound($0.id) } }
        setSelection(all.first, extra: Set(all.dropFirst()))
        AccessibilityNotification.Announcement("\(all.count) items selected").post()
    }

    /// Items moved together with `item`: the rest of the selection and its group. Main clips keep their
    /// order on the main row, so they don't move with others.
    private func companions(of item: Selection) -> [Selection] {
        var mates = selectedSet.union(groupMates(of: item))
        for other in selectedSet { mates.formUnion(groupMates(of: other)) }
        mates.remove(item)
        return mates.filter { mate in
            if case .clip = mate { return false }
            if case .chapter = mate { return false }
            if case .input = mate { return false }
            return !inactive(track(of: mate))
        }
    }

    // MARK: Groups

    var groups: [[Selection]] { edit.groups }
    func groupMates(of item: Selection) -> Set<Selection> {
        guard let g = edit.groups.first(where: { $0.contains(item) }) else { return [] }
        return Set(g).subtracting([item])
    }
    func groupSize(of item: Selection) -> Int { edit.groups.first { $0.contains(item) }?.count ?? 0 }
    var canGroup: Bool { selectedSet.filter { if case .clip = $0 { return false }; if case .chapter = $0 { return false }; return true }.count > 1 }
    var canUngroup: Bool { selectedSet.contains { groupSize(of: $0) > 0 } }

    /// Groups the selected items (not main clips or chapters) so they move as one. Any groups they
    /// were in are merged into the new one.
    func groupSelection() {
        let members = selectedSet.filter { if case .clip = $0 { return false }; if case .chapter = $0 { return false }; return true }
        guard members.count > 1 else {
            status = "Select two or more items to group: ⇧- or ⌘-click them, or drag a box on the timeline. Main-row clips can't be grouped."
            NSSound.beep()
            return
        }
        change { edit in
            var merged = Set(members)
            for g in edit.groups where !Set(g).isDisjoint(with: members) { merged.formUnion(g) }
            edit.groups.removeAll { !Set($0).isDisjoint(with: merged) }
            edit.groups.append(Array(merged))
        }
        AccessibilityNotification.Announcement("Grouped \(members.count) items. They move together; ⌥-click picks one.").post()
    }

    func ungroupSelection() {
        let picked = selectedSet
        guard canUngroup else { status = "Nothing selected is in a group."; NSSound.beep(); return }
        change { edit in edit.groups.removeAll { !Set($0).isDisjoint(with: picked) } }
        AccessibilityNotification.Announcement("Ungrouped").post()
    }

    // MARK: Locked and collapsed tracks

    func toggleCollapsed(_ track: Track) {
        if collapsed.contains(track) { collapsed.remove(track) } else {
            collapsed.insert(track)
            setSelection(nil, extra: [])
        }
    }

    /// Says why an item can't be picked, once per gesture, with a way out.
    func noteInactive(_ track: Track) {
        let why = locked.contains(track) ? "locked" : "collapsed"
        if lockNote?.text.contains(track.rawValue) == true { return }
        lockNote = ("\(track.rawValue) track is \(why). \(why == "locked" ? "Unlock" : "Expand") it to edit.", track)
        AccessibilityNotification.Announcement(lockNote!.text).post()
        lockNoteTask?.cancel()
        lockNoteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.lockNote = nil }
        }
    }

    func clearInactive(_ track: Track) {
        locked.remove(track)
        collapsed.remove(track)
        lockNote = nil
    }

    func toggleHidden(_ track: Track) { if hidden.contains(track) { hidden.remove(track) } else { hidden.insert(track) } }
    func toggleLocked(_ track: Track) { if locked.contains(track) { locked.remove(track) } else { locked.insert(track) } }

    // MARK: Timeline zoom

    func zoomTimeline(_ factor: CGFloat) { pixelsPerFrame = min(40, max(0.05, pixelsPerFrame * factor)) }

    func fit() {
        guard edit.count > 0 else { return }
        folded = []
        pixelsPerFrame = min(40, max(0.05, (visibleWidth - 2 * TimelineMap.inset) / CGFloat(edit.count)))
    }

    // MARK: Files

    func run(_ operation: @escaping @MainActor () async throws -> Void) {
        busy = true
        status = ""
        Task {
            defer { busy = false }
            do { try await operation() } catch { fail(error.localizedDescription) }
        }
    }

    func importVideo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.allowsMultipleSelection = true
        let details = ImportDetails(project: edit.hasNoContent ? nil : edit.canvas)
        details.attach(to: panel)
        guard panel.runAllowingQuit() == .OK else { return }
        add(panel.urls)
    }

    /// Appends movies as clips, from Import or from a finished recording. A file that can't be read is left out
    /// and named, and the rest still come in. `note` is something more to say about them.
    func add(_ files: [URL], note: String? = nil) {
        // A camera take comes in with its screen clip, not as a main clip of its own.
        let files = files.filter { f in !files.contains { CameraTake.camera(for: $0).standardizedFileURL == f.standardizedFileURL } }
        guard !files.isEmpty else {
            if let note { fail(note) }
            return
        }
        run {
            var imported: [Clip] = []
            var unreadable: [String] = []
            for file in files {
                do {
                    let length = try await self.load(file)
                    imported.append(Clip(file: file, first: 0, end: length))
                } catch {
                    NSLog("demo it: can't import %@: %@", file.path, error.localizedDescription)
                    unreadable.append(file.lastPathComponent)
                }
            }
            defer {
                let skipped = unreadable.isEmpty ? nil : "Can’t read \(unreadable.formatted(.list(type: .and))), so \(unreadable.count == 1 ? "it was" : "they were") left out."
                let words = [note, skipped].compactMap { $0 }
                if !words.isEmpty { self.fail(words.joined(separator: " ")) }
            }
            guard !imported.isEmpty else { return }
            let folderName = files.first?.deletingLastPathComponent().lastPathComponent
            // The first recording gives a new project its shape. A project with anything in it keeps its own.
            let shape = self.edit.hasNoContent ? self.sourceSizes[imported[0].file].map(VideoShape.fitting) ?? self.edit.canvas : self.edit.canvas
            let cameras = await self.cameraLayers(for: imported, startingAt: self.edit.clips.reduce(0) { $0 + $1.count }, canvas: shape)
            self.change { edit in
                edit.canvas = shape
                if edit.name == nil { edit.name = folderName }
                edit.clips.append(contentsOf: imported)
                edit.layers.append(contentsOf: cameras)
            }
            if !cameras.isEmpty { self.settleLayerRows() }
            if let clip = imported.first { self.selection = .clip(clip.id) }
            if self.edit.clips.count == imported.count { self.fitSoon() }
        }
    }

    private func fitSoon() {
        Task { try? await Task.sleep(for: .milliseconds(50)); self.fit() }
    }

    /// Reads a movie's length in frames, and its recorded input events when they exist.
    func load(_ file: URL) async throws -> Int {
        guard FileManager.default.fileExists(atPath: file.path) else { throw EditorError.missing(file) }
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw EditorError.invalidVideo(file) }
        let range = try await track.load(.timeRange)
        // The sound can run on past the last picture (the screen stopped changing), so the clip is as
        // long as the longer of the two; the render holds the last frame.
        var end = range.end
        for audio in (try? await asset.loadTracks(withMediaType: .audio)) ?? [] {
            if let r = try? await audio.load(.timeRange), r.end.seconds.isFinite { end = max(end, r.end) }
        }
        let seconds = (end - range.start).seconds
        guard range.duration.seconds.isFinite, seconds.isFinite, seconds >= 1 / Double(frameRate) else { throw EditorError.invalidVideo(file) }
        let length = Int((seconds * Double(frameRate)).rounded(.down))
        sourceLengths[file] = length
        if let (size, orientation) = try? await track.load(.naturalSize, .preferredTransform) {
            sourceSizes[file] = CGRect(origin: .zero, size: size).applying(orientation).size
        }
        let log = file.deletingPathExtension().appendingPathExtension("events.json")
        if let data = try? Data(contentsOf: log), let list = try? JSONDecoder().decode([InputEvent].self, from: data) {
            events[file] = list
        }
        if let sound = RecordedSound.load(for: file), !sound.spans.isEmpty {
            // With mic and system audio in one file, find the mic's track so a mute leaves system audio alone.
            let tracks = sound.system ? await Task.detached(priority: .utility) { await Waveform.trackPeaks(file) }.value : []
            micMutes[file] = SourceSilence(spans: sound.spans, track: sound.micTrack(in: tracks))
        }
        return length
    }

    func openEdit() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ProjectFile.openable
        panel.message = "Choose a demo it project (.\(ProjectFile.ext)) or an older .json edit."
        guard panel.runAllowingQuit() == .OK, let url = panel.url else { return }
        openEdit(url)
    }

    func openEdit(_ url: URL, then next: (() -> Void)? = nil) {
        autosave()
        run {
            try await self.open(url)
            next?()
        }
    }

    func open(_ url: URL) async throws {
        let candidate = try JSONDecoder().decode(Edit.self, from: Data(contentsOf: url))
        guard candidate.clips.allSatisfy({ $0.first >= 0 && $0.end > $0.first }),
              candidate.zooms.allSatisfy({ $0.first >= 0 && $0.end > $0.first &&
                  !$0.box.isEmpty && $0.box.width.isFinite && $0.box.height.isFinite }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for file in Set(candidate.clips.map(\.file)) { _ = try await load(file) }
        if candidate.count > 0 { _ = try await Render(edit: candidate) }
        let files = Set(candidate.clips.map(\.file) + candidate.layers.map(\.file) + candidate.sounds.map(\.file))
        let missing = files.filter { !FileManager.default.fileExists(atPath: $0.path) }
        NSLog("demo it: opened %@ — %d clips, %d overlays, %d sounds, %d texts, %d frames, %d missing files",
              url.lastPathComponent, candidate.clips.count, candidate.layers.count, candidate.sounds.count,
              candidate.texts.count, candidate.count, missing.count)
        var opened = candidate
        if opened.name == nil { opened.name = url.deletingPathExtension().lastPathComponent }
        checkpoint()
        project = UUID()
        sharing = false
        edit = opened
        sharing = true
        lookChange = nil
        // Changing the shape needs every overlay's size, and nothing else asks for them all.
        for layer in opened.layers { _ = sourceSize(layer.file) }
        // An old .json edit is read but not written over: the next Save asks for a .demoit name.
        fileURL = url.pathExtension.lowercased() == ProjectFile.ext ? url : nil
        markClean(fileURL)
        RecentProjects.add(url)
        selection = nil
        folded = []
        fitSoon()
    }

    /// Save writes to the open project file, or asks for a name the first time.
    func saveEdit() {
        if let url = fileURL { write(to: url) } else { saveEditAs() }
    }

    func saveEditAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [ProjectFile.type]
        panel.nameFieldStringValue = "\(title).\(ProjectFile.ext)"
        guard panel.runAllowingQuit() == .OK, let url = panel.url else { return }
        write(to: url)
    }

    private func write(to url: URL) {
        if edit.name == nil { edit.name = url.deletingPathExtension().lastPathComponent }
        do { write(try Self.encoded(edit), to: url) } catch { fail(error.localizedDescription) }
    }

    func export() {
        guard !exporting.isRunning else { exporting.sheet = true; return }
        guard !edit.clips.isEmpty else { status = EditorError.empty.localizedDescription; return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = "\(title).mp4"
        let options = ExportOptions(hasCaptions: !edit.captions.isEmpty, captionsShown: !hidden.contains(.caption))
        panel.accessoryView = options.view
        guard panel.runAllowingQuit() == .OK, let url = panel.url else { return }
        options.remember()
        let sources = edit.clips.map(\.file) + edit.layers.map(\.file) + edit.sounds.map(\.file)
        guard !sources.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) else {
            status = "Choose a different filename to keep the source video."
            return
        }
        player.pause()
        let snapshot = edit
        // A hidden Text track is left out of the export (the preview dims it).
        let overlays = (hidden.contains(.text) ? [] : Render.overlays(for: edit.texts, canvas: edit.canvas)) + Render.stepCaptions(edit)
        let captionTimes = options.burnIn ? edit.captions.map { ($0, self.captionWords($0)) } : []
        let captionStyle = edit.captionStyle
        let srt = options.srt, vtt = options.vtt
        let marks = hidden.contains(.input) ? [] : inputMarks
        let muted = hidden.contains(.audio)
        let silences = micMutes
        exporting.start(name: url.lastPathComponent, facts: FeedbackReport.facts(self)) { work in
            let started = Date()
            let captions = captionTimes.isEmpty ? [] : await Render.captionStills(captionTimes, style: captionStyle, canvas: snapshot.canvas)
            let render = try await Render(edit: snapshot, muted: muted, silences: silences)
            try await render.export(to: url, overlays: overlays, captions: captions, inputs: marks, work: work)
            // Caption files come last, so a stopped export doesn't replace the ones already there.
            var note: String?
            if srt || vtt {
                do {
                    let files = try snapshot.writeSubtitles(beside: url, srt: srt, vtt: vtt)
                    note = "Captions saved beside it: " + files.map(\.lastPathComponent).joined(separator: ", ")
                } catch { note = "The caption files couldn’t be saved: \(error.localizedDescription)" }
            }
            return .init(url: url, size: ExportRun.size(of: url), length: Double(snapshot.count) / Double(frameRate),
                         took: Date().timeIntervalSince(started), note: note)
        }
    }
}

/// Sub-rows in the timeline: the Text track's, and the Video track's overlay rows above the main row.
struct TimelineRows: Equatable {
    var text: Int
    var overlay: Int
    var input: Int = 1
    /// Rows of detached sound and narration, below the clips' own sound.
    var sound: Int = 0
    /// Tracks folded to a thin strip.
    var collapsed: Set<EditorModel.Track> = []
}

// MARK: - Time ↔ position

/// Maps edit frames to timeline x positions. Folded chapters take a fixed narrow width; the rest scale with zoom.
struct TimelineMap {
    static let inset: CGFloat = 12
    static let foldedWidth: CGFloat = 40

    struct Span {
        let first: Int
        let end: Int
        let folded: Bool
        let x: CGFloat
        let width: CGFloat
    }

    /// How near an edge has to be to snap: 8 pt, in frames.
    var snapReach: Int { max(1, Int((8 / max(0.01, pixelsPerFrame)).rounded(.up))) }
    let spans: [Span]
    let pixelsPerFrame: CGFloat
    let width: CGFloat

    init(spans list: [(Int, Int, Bool)], pixelsPerFrame: CGFloat) {
        var x = Self.inset
        var built: [Span] = []
        for (first, end, folded) in list {
            let w = folded ? Self.foldedWidth : CGFloat(end - first) * pixelsPerFrame
            built.append(Span(first: first, end: end, folded: folded, x: x, width: w))
            x += w
        }
        spans = built
        self.pixelsPerFrame = pixelsPerFrame
        width = x + Self.inset
    }

    func x(_ frame: Int) -> CGFloat {
        guard let span = spans.last(where: { $0.first <= frame }) ?? spans.first else { return Self.inset }
        let length = CGFloat(max(1, span.end - span.first))
        let offset = CGFloat(min(frame, span.end) - span.first)
        return span.x + (span.folded ? span.width * offset / length : offset * pixelsPerFrame)
    }

    func frame(_ x: CGFloat) -> Int {
        guard let span = spans.last(where: { $0.x <= x }) ?? spans.first else { return 0 }
        let length = CGFloat(max(1, span.end - span.first))
        let offset = span.folded ? (x - span.x) / span.width * length : (x - span.x) / pixelsPerFrame
        return max(span.first, min(span.end, span.first + Int(offset.rounded())))
    }

    func isFolded(_ frame: Int) -> Bool { spans.last { $0.first <= frame }?.folded ?? false }
}

// MARK: - Formatting

/// "00:12.35": minutes, seconds and hundredths.
func clock(frames: Int) -> String {
    let seconds = Double(frames) / Double(frameRate)
    let minutes = Int(seconds) / 60
    return String(format: "%02d:%05.2f", minutes, seconds - Double(minutes * 60))
}

/// Short form for labels: "0:12".
func shortClock(frames: Int) -> String {
    let total = frames / Int(frameRate)
    return "\(total / 60):" + String(format: "%02d", total % 60)
}

/// Accepts "1:02.5", "62.5" or "0:12.00" and returns frames.
func parseClock(_ text: String) -> Int? {
    let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":")
    var seconds = 0.0
    for part in parts {
        guard let value = Double(part) else { return nil }
        seconds = seconds * 60 + value
    }
    guard !parts.isEmpty, seconds >= 0 else { return nil }
    return Int((seconds * Double(frameRate)).rounded())
}

func spoken(frames: Int) -> String {
    let s = Double(frames) / Double(frameRate)
    return String(format: "%.1f seconds", s)
}

// MARK: - Recent projects

/// Saved edits and recording folders, newest first, for the welcome window.
enum RecentProjects {
    private static let key = "recent.edits"

    static func add(_ url: URL) {
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        list.removeAll { $0 == url.path }
        list.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(8)), forKey: key)
    }

    static var edits: [URL] {
        (UserDefaults.standard.stringArray(forKey: key) ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Recording folders in ~/Movies/demo it, newest first.
    static var recordings: [URL] {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/demo it")
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                                    options: [.skipsHiddenFiles])) ?? []
        return folders
            .filter { !movies(in: $0).isEmpty }
            .sorted { modified($0) > modified($1) }
            .prefix(6).map { $0 }
    }

    static func movies(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "mov" || $0.pathExtension.lowercased() == "mp4" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}

extension InputEvent {
    /// "Click", "Drag", "⇧ Drag", "⌘ Click", or "Shortcut ⌘S".
    var title: String {
        guard kind == "click" else { return "Shortcut \(keys ?? "")" }
        let action = drag == true ? "Drag" : "Click"
        return modifiers.map { "\($0) \(action)" } ?? action
    }
}
