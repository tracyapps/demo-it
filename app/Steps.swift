import AppKit
import AVFoundation
import SwiftUI
import Vision

// MARK: - Model

/// The tutorial page's own words. Everything else on it comes from the steps, the video and the transcript.
struct TutorialPage: Codable, Equatable {
    /// A short line above the title, such as "Help · Color tokens".
    var eyebrow = ""
    /// The page's title; the project's name when empty.
    var title = ""
    var intro = ""
    /// The steps in page order. Empty follows the video. Reordering never moves video.
    var order: [UUID] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        eyebrow = try c.decodeIfPresent(String.self, forKey: .eyebrow) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        intro = try c.decodeIfPresent(String.self, forKey: .intro) ?? ""
        order = try c.decodeIfPresent([UUID].self, forKey: .order) ?? []
    }
}

/// How the page preview looks: the reader's system setting, or one appearance on its own.
enum PageAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { switch self { case .system: "Match System"; case .light: "Light"; case .dark: "Dark" } }
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

private func blank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

extension Chapter {
    static let altLimit = 150

    enum AltState { case missing, draft, long, ready }
    var altState: AltState {
        if blank(alt) { return .missing }
        if altDraft { return .draft }
        return alt.count > Self.altLimit ? .long : .ready
    }

    /// Starts the step at `frame`, keeping its chosen screenshot on the same picture.
    mutating func move(to frame: Int) {
        if let still { self.still = max(0, start + still - frame) }
        start = frame
    }
}

extension Edit {
    var stepsInTime: [Chapter] { chapters.sorted { $0.start < $1.start } }

    /// The steps in the order the page shows them. One added after a reorder goes after the step before it in the video.
    var orderedSteps: [Chapter] {
        let timed = stepsInTime
        guard !page.order.isEmpty else { return timed }
        var out = page.order.compactMap { id in timed.first { $0.id == id } }
        for (i, step) in timed.enumerated() where !out.contains(where: { $0.id == step.id }) {
            let before = i > 0 ? out.firstIndex { $0.id == timed[i - 1].id } : nil
            out.insert(step, at: before.map { $0 + 1 } ?? 0)
        }
        return out
    }

    var pageOrderDiffers: Bool { orderedSteps.map(\.id) != stepsInTime.map(\.id) }

    /// Each step's number on the page. A step left off the page has none.
    var stepNumbers: [UUID: Int] {
        Dictionary(uniqueKeysWithValues: orderedSteps.filter(\.onPage).enumerated().map { ($1.id, $0 + 1) })
    }

    mutating func moveStep(_ id: UUID, to index: Int) {
        var ids = orderedSteps.map(\.id)
        guard let from = ids.firstIndex(of: id) else { return }
        ids.remove(at: from)
        ids.insert(id, at: min(ids.count, max(0, index)))
        page.order = ids == stepsInTime.map(\.id) ? [] : ids
    }

    func stepRange(_ id: UUID) -> (first: Int, end: Int)? {
        let timed = stepsInTime
        guard let i = timed.firstIndex(where: { $0.id == id }) else { return nil }
        let end = i + 1 < timed.count ? timed[i + 1].start : count
        return (timed[i].start, max(end, timed[i].start + 1))
    }

    /// The edit frame a step's screenshot is taken from: the chosen one, or the middle of the step.
    func stillFrame(_ step: Chapter) -> Int {
        guard let (first, end) = stepRange(step.id) else { return 0 }
        let frame = min(end - 1, first + (step.still ?? (end - first) / 2))
        return max(0, min(frame, count - 1))
    }
}

// MARK: - Step captions in the video

extension Render {
    /// The caption style, calmed down for a line that stays up for a whole step: nothing animates, and it sits
    /// at the other end of the picture when the Captions track is in use.
    static func stepCaptionStyle(_ edit: Edit) -> CaptionStyle {
        var style = edit.captionStyle
        style.active = .none
        style.entrance = .none
        style.wordsAtOnce = 0
        style.emphasis = false
        style.uppercase = false
        style.size = min(style.size, 54)
        style.maxChars = max(style.maxChars, 26)
        style.maxLines = 99
        if !edit.captions.isEmpty { style.position = style.position == .top ? .bottom : .top }
        return style
    }

    static func stepCaptionLook(_ step: Chapter, style: CaptionStyle) -> CaptionLook {
        let words = step.instruction.split(whereSeparator: \.isWhitespace).enumerated().map { i, word in
            CaptionWord(text: String(word), first: 0, end: 1, key: "step:\(i)")
        }
        return CaptionLook.make(words: words, style: style, frame: 0, captionFirst: 0, motion: false)
    }

    /// The instructions of the steps that show them, as stills for the export.
    static func stepCaptions(_ edit: Edit) -> [Overlay] {
        let style = stepCaptionStyle(edit), size = edit.canvas.size
        return edit.chapters.compactMap { step in
            guard step.showCaption, !blank(step.instruction), let (first, end) = edit.stepRange(step.id) else { return nil }
            let renderer = ImageRenderer(content: CaptionOverlay(look: stepCaptionLook(step, style: style), style: style, canvas: edit.canvas, size: size)
                .frame(width: size.width, height: size.height))
            renderer.scale = 1
            renderer.isOpaque = false
            return renderer.cgImage.map { Overlay(png: LayerArt.png($0), first: first, end: end) }
        }
    }
}

/// The current step's instruction over the preview, when the step shows it in the video.
struct StepCaptionView: View {
    @FollowsPlayhead var model: EditorModel
    let size: CGSize
    var body: some View {
        if let step = model.edit.stepsInTime.last(where: { $0.start <= model.frame }), step.showCaption, !blank(step.instruction) {
            let style = Render.stepCaptionStyle(model.edit)
            CaptionOverlay(look: Render.stepCaptionLook(step, style: style), style: style, canvas: model.edit.canvas, size: size)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Step caption")
                .accessibilityValue(step.instruction)
        }
    }
}

// MARK: - Screenshots

/// Single frames of an edit, exactly as its preview and export draw them.
@MainActor
final class EditFrames {
    private let generator: AVAssetImageGenerator
    private let edit: Edit
    private let marks: [InputMark]
    private let texts: [TextItem]

    /// - Parameter marks: the clicks and shortcuts to draw. - Parameter texts: the text items to draw.
    init(edit: Edit, marks: [InputMark], texts: [TextItem]) async throws {
        let render = try await Render(edit: edit)
        generator = AVAssetImageGenerator(asset: render.asset)
        generator.videoComposition = render.video
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        self.edit = edit; self.marks = marks; self.texts = texts
    }

    /// The composited picture without clicks or text on it.
    func plain(at frame: Int) async throws -> CGImage {
        try await generator.image(at: time(max(0, min(frame, edit.count - 1)))).image
    }

    /// The picture a reader sees: clicks, shortcuts and text included, captions left out.
    func image(at frame: Int) async throws -> CGImage {
        let base = try await plain(at: frame)
        let size = edit.canvas.size
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return base }
        context.interpolationQuality = .high
        context.draw(base, in: CGRect(origin: .zero, size: size))
        func draw(_ image: CGImage, centre: CGPoint) {
            let w = CGFloat(image.width), h = CGFloat(image.height)
            context.draw(image, in: CGRect(x: centre.x - w / 2, y: size.height - centre.y - h / 2, width: w, height: h))
        }
        for mark in marks where mark.first <= frame && frame < mark.end {
            if mark.click {
                let progress = CGFloat(frame - mark.first) / CGFloat(max(1, mark.end - mark.first))
                if let image = InputArt.click(mark.style, progress: progress) { draw(image, centre: mark.point(at: frame)) }
            } else if let keys = mark.keys, let image = InputArt.keys(keys, style: mark.style) {
                draw(image, centre: InputArt.keyCentre(mark.style, row: mark.row, canvas: edit.canvas))
            }
        }
        for overlay in Render.overlays(for: texts.filter { $0.first <= frame && frame < $0.end }, canvas: edit.canvas) {
            if let source = CGImageSourceCreateWithData(overlay.png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                context.draw(image, in: CGRect(origin: .zero, size: size))
            }
        }
        return context.makeImage() ?? base
    }

    static func jpeg(_ image: CGImage, width: Int = 1920, quality: Double = 0.86) -> Data? {
        var image = image
        if width < image.width {
            let height = image.height * width / image.width
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let small = context.makeImage() else { return nil }
            image = small
        }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}

/// The steps' screenshots for the Steps view, redrawn a moment after the picture or a step's frame changes.
@MainActor
final class StepStills: ObservableObject {
    struct Still { let image: CGImage; let revision: Int; let jpeg: Data }
    @Published private(set) var stills: [UUID: Still] = [:]
    private var keys: [UUID: String] = [:]
    private var revision = 0
    private var task: Task<Void, Never>?

    /// Everything that changes the picture, and nothing that doesn't.
    private static func signature(_ edit: Edit, hidden: Set<EditorModel.Track>, marks: Int) -> String {
        var visual = edit
        visual.name = nil
        visual.chapters = []
        visual.page = TutorialPage()
        visual.captions = []
        visual.captionStyle = CaptionStyle()
        visual.wordText = [:]
        visual.captionEmphasis = [:]
        visual.groups = []
        visual.sounds = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(visual)) ?? Data()
        return "\(data.hashValue)-\(hidden.contains(.text))-\(hidden.contains(.input))-\(marks)"
    }

    func refresh(_ model: EditorModel) {
        task?.cancel()
        task = Task { [weak self, weak model] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, let model, !Task.isCancelled else { return }
            let edit = model.edit
            let live = Set(edit.chapters.map(\.id))
            if self.stills.keys.contains(where: { !live.contains($0) }) { self.stills = self.stills.filter { live.contains($0.key) } }
            self.keys = self.keys.filter { live.contains($0.key) }
            guard edit.count > 0, !edit.chapters.isEmpty else { return }
            let marks = model.hidden.contains(.input) ? [] : model.inputMarks
            let base = Self.signature(edit, hidden: model.hidden, marks: marks.count)
            let wanted = edit.orderedSteps.map { ($0.id, edit.stillFrame($0)) }.filter { self.keys[$0.0] != "\(base)@\($0.1)" }
            guard !wanted.isEmpty else { return }
            do {
                let frames = try await EditFrames(edit: edit, marks: marks, texts: model.hidden.contains(.text) ? [] : edit.texts)
                for (id, frame) in wanted {
                    let image = try await frames.image(at: frame)
                    guard !Task.isCancelled else { return }
                    // Enough for the page preview, where a wide video fills the column and a vertical one doesn't.
                    guard let jpeg = EditFrames.jpeg(image, width: edit.canvas.isSocial ? 540 : 1376) else { continue }
                    self.revision += 1
                    self.stills[id] = Still(image: image, revision: self.revision, jpeg: jpeg)
                    self.keys[id] = "\(base)@\(frame)"
                }
            } catch {
                if !Task.isCancelled { NSLog("demo it: step screenshots failed: %@", error.localizedDescription) }
            }
        }
    }
}

// MARK: - Suggestions

/// Drafts a step's words from what was recorded. Everything runs on this Mac: Vision reads the text on
/// screen and the rest is plain rules. (Apple's on-device model was tried for alt text. It can't see the picture, and
/// given only the words it made things up.)
enum StepDraft {
    struct Label: Sendable { let text: String; let box: CGRect }

    /// The words on the picture, in pixels from the top left. A line with wide gaps (a menu bar, a row of tabs) is split.
    static func labels(in image: CGImage) async -> [Label] {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return [] }
            let size = CGSize(width: image.width, height: image.height)
            func pixels(_ r: CGRect) -> CGRect {
                CGRect(x: r.minX * size.width, y: (1 - r.maxY) * size.height, width: r.width * size.width, height: r.height * size.height)
            }
            var out: [Label] = []
            for line in request.results ?? [] {
                guard let best = line.topCandidates(1).first, best.confidence >= 0.5 else { continue }
                var words: [Label] = []
                var at = best.string.startIndex
                while at < best.string.endIndex {
                    guard let from = best.string[at...].firstIndex(where: { !$0.isWhitespace }) else { break }
                    let to = best.string[from...].firstIndex(where: \.isWhitespace) ?? best.string.endIndex
                    let box = (try? best.boundingBox(for: from..<to))?.boundingBox ?? line.boundingBox
                    words.append(Label(text: String(best.string[from..<to]), box: pixels(box)))
                    at = to
                }
                var run: Label?
                for word in words {
                    if let have = run, word.box.minX - have.box.maxX < max(have.box.height, word.box.height) * 0.9 {
                        run = Label(text: have.text + " " + word.text, box: have.box.union(word.box))
                    } else {
                        if let run { out.append(run) }
                        run = word
                    }
                }
                if let run { out.append(run) }
            }
            // Icons read as stray symbols at the ends of a label.
            let edge = CharacterSet.alphanumerics.inverted
            return out.map { Label(text: $0.text.trimmingCharacters(in: edge.subtracting(CharacterSet(charactersIn: ")]?!…%"))), box: $0.box) }
                .filter { !$0.text.isEmpty }
        }.value
    }

    /// The words around a point, read from an enlarged piece of the picture: names on a full-screen recording are tiny.
    static func labels(in image: CGImage, around point: CGPoint) async -> [Label] {
        let k: CGFloat = 3
        let piece = CGRect(x: point.x - 300, y: point.y - 90, width: 600, height: 180)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard !piece.isEmpty, let crop = image.cropping(to: piece),
              let context = CGContext(data: nil, width: Int(piece.width * k), height: Int(piece.height * k), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return [] }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: piece.width * k, height: piece.height * k))
        guard let large = context.makeImage() else { return [] }
        return await labels(in: large).map {
            Label(text: $0.text, box: CGRect(x: $0.box.minX / k + piece.minX, y: $0.box.minY / k + piece.minY,
                                             width: $0.box.width / k, height: $0.box.height / k))
        }
    }

    /// The label under a click, or just beside it. Long runs of text are content, not a control's name.
    static func label(at point: CGPoint, in labels: [Label]) -> Label? {
        labels.filter { $0.text.count <= 40 && $0.text.contains(where: \.isLetter) }
            .map { label -> (Label, CGFloat) in
                let dx = max(label.box.minX - point.x, 0, point.x - label.box.maxX)
                let dy = max(label.box.minY - point.y, 0, point.y - label.box.maxY)
                return (label, hypot(dx, dy))
            }
            .filter { $0.1 <= max(14, $0.0.box.height * 0.8) }
            .min { $0.1 < $1.1 }?.0
    }

    enum Action: Equatable {
        case click(String?, modifiers: String?), drag(String?), keys(String)
    }

    /// "Click “Tokens”, then press ⌘B."
    static func sentence(_ actions: [Action]) -> String? {
        var unique: [Action] = []
        // A click with no readable name only helps when nothing else was read.
        let named = actions.filter { if case .click(nil, _) = $0 { false } else if case .drag(nil) = $0 { false } else { true } }
        for action in named.isEmpty ? actions : named where unique.last != action { unique.append(action) }
        guard !unique.isEmpty else { return nil }
        var parts = unique.prefix(4).map { action -> String in
            switch action {
            case .click(let label, let modifiers):
                let verb = modifiers.map { "\($0)-click" } ?? "click"
                return label.map { "\(verb) “\($0)”" } ?? "\(verb) where the video shows"
            case .drag(let label): return label.map { "drag from “\($0)”" } ?? "drag where the video shows"
            case .keys(let keys): return "press \(keys)"
            }
        }
        if unique.count > 4 { parts.append("follow the rest in the video") }
        let text = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + ", then " + parts.last!
        return text.prefix(1).uppercased() + text.dropFirst() + "."
    }

    static func trimmed(_ text: String, to limit: Int = Chapter.altLimit) -> String {
        var text = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        guard text.count > limit else { return text }
        var out = ""
        for word in text.split(separator: " ") {
            if out.count + word.count + 1 >= limit { break }
            out += (out.isEmpty ? "" : " ") + word
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:–-")) + "…"
    }

    /// Alt text from the words on the picture. It's a start for a person to check, not a description of the picture.
    static func alt(title: String, labels: [Label]) -> String {
        // Bigger text first: headings and buttons say more about a screen than body text.
        let seen = labels.filter { $0.text.count > 1 && $0.text.contains(where: \.isLetter) }
            .sorted { $0.box.height > $1.box.height }.map(\.text)
        var unique: [String] = []
        for text in seen where !unique.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) { unique.append(text) }
        let named = unique.filter { $0.count >= 3 && $0.count <= 32 }.prefix(3).map { "“\($0)”" }
        guard !named.isEmpty else { return "" }
        let list = named.count == 1 ? named[0] : named.dropLast().joined(separator: ", ") + " and " + named.last!
        return trimmed("\(title): the screen shows \(list).")
    }
}

// MARK: - Editing

extension EditorModel {
    var selectedStep: Chapter? {
        guard case .chapter(let id) = selection else { return nil }
        return edit.chapters.first { $0.id == id }
    }

    /// The Steps view works on one step at a time: the selected one, or the one at the playhead.
    func enterSteps() {
        tool = .select
        stills.refresh(self)
        if let step = selectedStep { setSelection(.chapter(step.id), extra: []); return }
        let current = edit.stepsInTime.last { $0.start <= frame } ?? edit.stepsInTime.first
        setSelection(current.map { .chapter($0.id) }, extra: [])
    }

    func selectStep(_ id: UUID) {
        setSelection(.chapter(id), extra: [])
        if let (first, end) = edit.stepRange(id), frame < first || frame >= end { player.pause(); seek(first) }
    }

    func selectStep(by offset: Int) {
        let steps = edit.orderedSteps
        guard !steps.isEmpty else { return }
        let index = selectedStep.flatMap { step in steps.firstIndex { $0.id == step.id } }
        let next = index.map { min(steps.count - 1, max(0, $0 + offset)) } ?? (offset > 0 ? 0 : steps.count - 1)
        guard next != index else { return }
        selectStep(steps[next].id)
        AccessibilityNotification.Announcement(stepSpoken(steps[next])).post()
    }

    func stepSpoken(_ step: Chapter) -> String {
        edit.stepNumbers[step.id].map { "Step \($0), \(step.title)" } ?? "\(step.title), not on the page"
    }

    func moveStep(_ id: UUID, to index: Int) {
        var next = edit
        next.moveStep(id, to: index)
        guard next.page.order != edit.page.order else { return }
        checkpoint()
        changeWords { $0.page.order = next.page.order }
        let place = (edit.orderedSteps.firstIndex { $0.id == id } ?? 0) + 1
        AccessibilityNotification.Announcement("Moved to \(place) of \(edit.chapters.count)").post()
    }

    func moveStep(_ id: UUID, by offset: Int) {
        guard let i = edit.orderedSteps.firstIndex(where: { $0.id == id }),
              edit.orderedSteps.indices.contains(i + offset) else { return }
        moveStep(id, to: i + offset)
    }

    func moveSelectedStep(by offset: Int) { if let step = selectedStep { moveStep(step.id, by: offset) } }

    func useVideoOrder() {
        checkpoint()
        changeWords { $0.page.order = [] }
        AccessibilityNotification.Announcement("Steps follow the video").post()
    }

    func deleteStep(_ id: UUID) {
        setSelection(.chapter(id), extra: [])
        let steps = edit.orderedSteps
        let i = steps.firstIndex { $0.id == id } ?? 0
        deleteSelection()
        let left = edit.orderedSteps
        if !left.isEmpty { setSelection(.chapter(left[min(i, left.count - 1)].id), extra: []) }
    }

    /// Changes one step without redrawing the video.
    func changeStep(_ id: UUID, undoable: Bool = true, _ body: (inout Chapter) -> Void) {
        guard let i = edit.chapters.firstIndex(where: { $0.id == id }) else { return }
        if undoable { checkpoint() }
        changeWords { body(&$0.chapters[i]) }
    }

    /// Moves a step's start, between the steps on either side. The first step always starts with the video.
    func setStepStart(_ id: UUID, _ frame: Int) {
        let timed = edit.stepsInTime
        guard let i = timed.firstIndex(where: { $0.id == id }), i > 0 else { return }
        let low = timed[i - 1].start + 1
        let high = max(low, (i + 1 < timed.count ? timed[i + 1].start : edit.count) - 1)
        changeStep(id) { $0.move(to: min(high, max(low, frame))) }
        stills.refresh(self)
    }

    /// Takes the step's screenshot from the playhead, or from the middle of the step with nil.
    func setStill(_ id: UUID, _ at: Int?) {
        guard let (first, end) = edit.stepRange(id) else { return }
        changeStep(id) {
            $0.still = at.map { min(end - 1, max(first, $0)) - first }
            // The words described the old picture.
            if !blank($0.alt) { $0.altDraft = true }
        }
        stills.refresh(self)
        AccessibilityNotification.Announcement("Screenshot changed").post()
    }

    func addStepsFromClips() {
        guard edit.chapters.isEmpty, !edit.clips.isEmpty else { return }
        change { edit in
            edit.chapters = edit.clips.indices.map { Chapter(start: edit.start(of: $0), title: "Step \($0 + 1)", color: $0) }
        }
        enterSteps()
    }

    /// Writes the instruction from the clicks and shortcuts recorded in the step, or from what was said in it.
    func suggestInstruction(_ id: UUID) {
        guard drafting == nil, let (first, end) = edit.stepRange(id) else { return }
        drafting = id
        let snapshot = edit
        let events = placedEvents.filter { !$0.hidden && $0.frame >= first && $0.frame < end }.sorted { $0.frame < $1.frame }
        let spoken = transcriptWords(from: first, to: end)
        Task {
            defer { drafting = nil }
            var actions: [StepDraft.Action] = []
            let clicks = events.contains { $0.click }
            let frames = clicks ? try? await EditFrames(edit: snapshot, marks: [], texts: []) : nil
            for event in events {
                guard event.click else {
                    // Switching apps is the presenter's business, not a step.
                    if let keys = event.event.keys, !keys.contains("⇥") { actions.append(.keys(keys)) }
                    continue
                }
                var label: String?
                if let x = event.event.x, let y = event.event.y, let size = sourceSize(event.file), let frames {
                    let zoom = snapshot.zooms.last { $0.first <= event.frame && event.frame < $0.end }
                    let point = Render.outputPoint(source: size, x: x, y: y, placement: event.clip.placement, zoom: zoom, canvas: snapshot.canvas)
                    // A few frames early, before the click changes the screen. The pointer often covers part of the
                    // name by then, so where the same label was there half a second before, that reading wins.
                    func read(_ back: Int) async -> StepDraft.Label? {
                        guard let image = try? await frames.plain(at: max(0, event.frame - back)) else { return nil }
                        return StepDraft.label(at: point, in: await StepDraft.labels(in: image, around: point))
                    }
                    let near = await read(3), early = await read(15)
                    if let near, let early {
                        let shared = near.box.intersection(early.box), whole = near.box.union(early.box)
                        label = shared.width * shared.height > 0.6 * whole.width * whole.height ? early.text : near.text
                    } else { label = near?.text }
                }
                actions.append(event.event.drag == true ? .drag(label) : .click(label, modifiers: event.event.modifiers))
            }
            var text = StepDraft.sentence(actions)
            if text == nil, !spoken.isEmpty {
                let sentence = spoken.prefix { !($0.last.map { ".?!".contains($0) } ?? false) }.count + 1
                text = StepDraft.trimmed(spoken.prefix(sentence).joined(separator: " "), to: 200)
            }
            guard let text else {
                status = "Nothing to suggest from: no clicks, shortcuts or speech were recorded in this step."
                return
            }
            changeStep(id) { $0.instruction = text }
            AccessibilityNotification.Announcement("Suggested: \(text)").post()
        }
    }

    func suggestAlt(_ id: UUID) {
        guard drafting == nil, let step = edit.chapters.first(where: { $0.id == id }) else { return }
        drafting = id
        let snapshot = edit, texts = hidden.contains(.text) ? [] : edit.texts
        Task {
            defer { drafting = nil }
            do {
                let frames = try await EditFrames(edit: snapshot, marks: [], texts: texts)
                let text = StepDraft.alt(title: step.title, labels: await StepDraft.labels(in: try await frames.image(at: snapshot.stillFrame(step))))
                guard !text.isEmpty else { status = "No readable text in this screenshot to suggest from."; return }
                changeStep(id) { $0.alt = text; $0.altDraft = true }
                AccessibilityNotification.Announcement("Suggested alt text: \(text). Check it before you export.").post()
            } catch { fail(error.localizedDescription) }
        }
    }

    /// The words said between two edit frames.
    func transcriptWords(from first: Int, to end: Int) -> [String] {
        let fps = Double(frameRate)
        return captionTiming.tokens(self).filter {
            let middle = ($0.start + $0.end) / 2 * fps
            return $0.kind == .word && middle >= Double(first) && middle < Double(end) && !$0.text.isEmpty
        }.sorted { $0.start < $1.start }.map(\.text)
    }

    /// ⌘E exports what you're looking at: the page in the Steps view, the video everywhere else.
    func exportCurrent() { if viewMode == .steps { exportPage() } else { export() } }

    func exportPage() {
        guard !exporting.isRunning else { exporting.sheet = true; return }
        guard !edit.clips.isEmpty else { status = EditorError.empty.localizedDescription; return }
        player.pause()
        exportingPage = true
    }
}
