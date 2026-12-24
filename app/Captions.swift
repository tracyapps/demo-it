import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Model

/// One caption block on the Captions track: what is said from `first` up to `end`, in edit frames.
struct CaptionItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var first: Int
    var end: Int
    var text: String
    /// Made from the transcript. Its text follows the words in its time; retyping it makes it the person's own.
    var auto = true

    init(first: Int, end: Int, text: String, auto: Bool = true) {
        self.first = first; self.end = end; self.text = text; self.auto = auto
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        first = try c.decode(Int.self, forKey: .first)
        end = try c.decode(Int.self, forKey: .end)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        auto = try c.decodeIfPresent(Bool.self, forKey: .auto) ?? true
    }
}

/// How every caption looks. One style for the whole track, so captions read as one voice. A preset fills
/// these fields; any of them can then be changed.
struct CaptionStyle: Codable, Equatable {
    enum Position: String, Codable, CaseIterable, Identifiable {
        case bottom, middle, top
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    enum Shadow: String, Codable, CaseIterable, Identifiable {
        case none, soft, hard, glow
        var id: String { rawValue }
        var title: String {
            switch self { case .none: "None"; case .soft: "Soft"; case .hard: "Hard"; case .glow: "Glow" }
        }
    }

    /// How the word being said stands out.
    enum Active: String, Codable, CaseIterable, Identifiable {
        case none, grow, box, reveal, spoken, typewriter
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: "None"
            case .grow: "Accent and grow"
            case .box: "Box behind it"
            case .reveal: "Appear as said"
            case .spoken: "Darken as said"
            case .typewriter: "Type on"
            }
        }
    }

    /// How a caption, or each word, comes in when Motion is on.
    enum Entrance: String, Codable, CaseIterable, Identifiable {
        case none, pop, bounce, rise
        var id: String { rawValue }
        var title: String {
            switch self { case .none: "None"; case .pop: "Pop each word"; case .bounce: "Bounce in"; case .rise: "Fade and rise" }
        }
    }

    /// The preset this style started from.
    var preset = "clean"
    /// Font family name, or "" for the system font.
    var family = ""
    var weight = TextStyle.Weight.bold
    /// In output pixels.
    var size: Double = 54
    var color = "#FFFFFF"
    /// The highlight: the word being said, keywords, the box behind a word, the glow, the typing cursor.
    var accent = "#FFD60A"
    /// Words not said yet, when they darken as said.
    var pending = "#767676"
    /// A rounded panel behind the lines: on by default, since it keeps captions readable on any picture.
    var box = true
    var boxColor = "#000000"
    var boxOpacity: Double = 0.75
    /// Corner radius as a share of the text size: 0.28 rounded, 0.9 a pill.
    var boxCorner: Double = 0.28
    /// Outline width in output pixels; 0 for none.
    var outline: Double = 0
    var outlineColor = "#000000"
    var shadow = Shadow.none
    var uppercase = false
    /// One keyword per caption in the accent color: the longest word, or the ones picked by hand.
    var emphasis = false
    var active = Active.none
    /// Show this many words at a time, paging through the caption; 0 shows the whole caption.
    var wordsAtOnce = 0
    var entrance = Entrance.none
    /// Animate the active word and entrances in the export. The preview also follows Reduce Motion.
    var motion = true
    var position = Position.bottom
    /// Keep the block inside the area social apps leave clear.
    var safeArea = true
    /// Lines wrap at about this many characters.
    var maxChars = 26
    var maxLines = 2

    init() {}

    private enum LegacyKeys: String, CodingKey { case shadow }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CaptionStyle()
        preset = try c.decodeIfPresent(String.self, forKey: .preset) ?? d.preset
        family = try c.decodeIfPresent(String.self, forKey: .family) ?? d.family
        weight = try c.decodeIfPresent(TextStyle.Weight.self, forKey: .weight) ?? d.weight
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? d.size
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? d.color
        accent = try c.decodeIfPresent(String.self, forKey: .accent) ?? d.accent
        pending = try c.decodeIfPresent(String.self, forKey: .pending) ?? d.pending
        box = try c.decodeIfPresent(Bool.self, forKey: .box) ?? d.box
        boxColor = try c.decodeIfPresent(String.self, forKey: .boxColor) ?? d.boxColor
        boxOpacity = try c.decodeIfPresent(Double.self, forKey: .boxOpacity) ?? d.boxOpacity
        boxCorner = try c.decodeIfPresent(Double.self, forKey: .boxCorner) ?? d.boxCorner
        outline = try c.decodeIfPresent(Double.self, forKey: .outline) ?? d.outline
        outlineColor = try c.decodeIfPresent(String.self, forKey: .outlineColor) ?? d.outlineColor
        if let kind = try? c.decodeIfPresent(Shadow.self, forKey: .shadow) {
            shadow = kind
        } else {
            // The first caption round saved the shadow as on or off.
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            shadow = (try? legacy.decodeIfPresent(Bool.self, forKey: .shadow)) == true ? .soft : .none
        }
        uppercase = try c.decodeIfPresent(Bool.self, forKey: .uppercase) ?? d.uppercase
        emphasis = try c.decodeIfPresent(Bool.self, forKey: .emphasis) ?? d.emphasis
        active = try c.decodeIfPresent(Active.self, forKey: .active) ?? d.active
        wordsAtOnce = try c.decodeIfPresent(Int.self, forKey: .wordsAtOnce) ?? d.wordsAtOnce
        entrance = try c.decodeIfPresent(Entrance.self, forKey: .entrance) ?? d.entrance
        motion = try c.decodeIfPresent(Bool.self, forKey: .motion) ?? d.motion
        position = try c.decodeIfPresent(Position.self, forKey: .position) ?? d.position
        safeArea = try c.decodeIfPresent(Bool.self, forKey: .safeArea) ?? d.safeArea
        maxChars = try c.decodeIfPresent(Int.self, forKey: .maxChars) ?? d.maxChars
        maxLines = try c.decodeIfPresent(Int.self, forKey: .maxLines) ?? d.maxLines
    }

    func font(scale: CGFloat) -> Font {
        var text = TextStyle()
        text.family = family; text.weight = weight; text.size = size
        return text.font(scale: scale)
    }

    /// Where the block may sit, as shares of the frame.
    func region(in canvas: VideoShape) -> CGRect {
        safeArea ? SafeArea.rect(canvas) : SafeArea.margin
    }

    /// The same look, whichever preset it names.
    func matches(_ other: CaptionStyle) -> Bool {
        var a = self, b = other
        a.preset = ""; b.preset = ""
        return a == b
    }
}

// MARK: - Line breaks and building

enum CaptionText {
    /// A clear full frame, for the gaps between captions in the export.
    nonisolated static func clearFrame(_ canvas: VideoShape) -> Data {
        let w = canvas.width, h = canvas.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else { return Data() }
        return LayerArt.png(image)
    }

    /// Breaks `text` into balanced lines of about `maxChars`: as few lines as greedy wrapping needs, each
    /// as even as it can be. A line break the person typed is kept.
    static func lines(_ text: String, maxChars: Int) -> [String] {
        let limit = max(8, maxChars)
        return text.components(separatedBy: .newlines).flatMap { paragraph -> [String] in
            let words = paragraph.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !words.isEmpty else { return [] }
            let count = greedy(words, width: limit).count
            guard count > 1 else { return [words.joined(separator: " ")] }
            // The narrowest width that still needs no more lines.
            var low = words.map(\.count).max() ?? 1, high = limit
            while low < high {
                let mid = (low + high) / 2
                if greedy(words, width: mid).count <= count { high = mid } else { low = mid + 1 }
            }
            return greedy(words, width: low)
        }
    }

    private static func greedy(_ words: [String], width: Int) -> [String] {
        var out: [String] = []
        var line = ""
        for word in words {
            if line.isEmpty { line = word }
            else if line.count + 1 + word.count <= width { line += " " + word }
            else { out.append(line); line = word }
        }
        if !line.isEmpty { out.append(line) }
        return out
    }

    /// Caption blocks from the words as they play: a new block after a pause, at the end of a sentence,
    /// when the lines are full, or after six seconds.
    static func build(from tokens: [WordToken], style: CaptionStyle) -> [CaptionItem] {
        let fps = Double(frameRate)
        let words = tokens.filter { $0.kind == .word && !$0.text.isEmpty }.sorted { $0.start < $1.start }
        var groups: [[WordToken]] = []
        var current: [WordToken] = []
        let capacity = style.maxChars * max(1, style.maxLines)
        for word in words {
            if let last = current.last {
                let text = (current + [word]).map(\.text).joined(separator: " ")
                let gap = word.start - last.end
                let full = text.count > capacity || lines(text, maxChars: style.maxChars).count > style.maxLines
                let long = word.end - current[0].start > 6
                if gap > 0.6 || full || long || word.paragraph != last.paragraph && gap > 0.25 {
                    groups.append(current); current = []
                }
            }
            current.append(word)
            let joined = current.map(\.text).joined(separator: " ")
            if let mark = word.text.last, ".?!…".contains(mark) { groups.append(current); current = [] }
            else if let mark = word.text.last, ",;:".contains(mark), joined.count >= style.maxChars { groups.append(current); current = [] }
        }
        if !current.isEmpty { groups.append(current) }
        var out: [CaptionItem] = groups.map { group in
            let first = Int((group[0].start * fps).rounded(.down))
            let end = Int((group.last!.end * fps).rounded(.up))
            return CaptionItem(first: first, end: max(first + 1, end), text: group.map(\.text).joined(separator: " "))
        }
        // Each stays up a moment after its last word, and at least 0.7 s, without running into the next.
        let hold = Int(0.3 * fps), least = Int(0.7 * fps)
        for i in out.indices {
            let next = i + 1 < out.count ? out[i + 1].first : Int.max
            var end = out[i].end + hold
            end = max(end, out[i].first + least)
            out[i].end = max(out[i].first + 1, min(end, next))
        }
        return out
    }
}

// MARK: - Subtitle files

enum Subtitles {
    private static func stamp(_ frames: Int, separator: Character) -> String {
        let ms = Int((Double(frames) / Double(frameRate) * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, String(separator), ms % 1000)
    }

    private static func cues(_ captions: [CaptionItem], style: CaptionStyle) -> [(Int, Int, String)] {
        captions.sorted { $0.first < $1.first }.compactMap { c in
            let text = CaptionText.lines(c.text, maxChars: style.maxChars).joined(separator: "\n")
            return text.isEmpty || c.end <= c.first ? nil : (c.first, c.end, text)
        }
    }

    static func srt(_ captions: [CaptionItem], style: CaptionStyle) -> String {
        cues(captions, style: style).enumerated().map { i, cue in
            "\(i + 1)\n\(stamp(cue.0, separator: ",")) --> \(stamp(cue.1, separator: ","))\n\(cue.2)\n"
        }.joined(separator: "\n")
    }

    static func vtt(_ captions: [CaptionItem], style: CaptionStyle) -> String {
        "WEBVTT\n\n" + cues(captions, style: style).map { cue in
            let text = cue.2.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            return "\(stamp(cue.0, separator: ".")) --> \(stamp(cue.1, separator: "."))\n\(text)\n"
        }.joined(separator: "\n")
    }
}

// MARK: - Editing

extension EditorModel {
    var selectedCaption: Int? {
        guard case .caption(let id) = selection else { return nil }
        return edit.captions.firstIndex { $0.id == id }
    }

    /// Replaces the Captions track with blocks made from the transcript, in one undo step.
    func buildCaptions() {
        guard !locked.contains(.caption) else { noteInactive(.caption); return }
        let tokens = transcriptTokens(pause: .infinity, cut: false)
        guard tokens.contains(where: { $0.kind == .word }) else {
            status = "No transcript yet: captions are made from the words."
            return
        }
        let made = CaptionText.build(from: tokens, style: edit.captionStyle)
        change { $0.captions = made }
        hidden.remove(.caption)
        let message = "Made \(made.count) caption\(made.count == 1 ? "" : "s") from the transcript"
        status = message
        AccessibilityNotification.Announcement(message).post()
    }

    func clearCaptions() {
        guard !edit.captions.isEmpty else { return }
        guard !locked.contains(.caption) else { noteInactive(.caption); return }
        if case .caption = selection { setSelection(nil, extra: []) }
        change { $0.captions = [] }
        status = "Removed captions"
    }

    /// A new caption at `frame`, with the words under it when there are any.
    func addCaption(at frame: Int) {
        guard !locked.contains(.caption) else { noteInactive(.caption); return }
        let fps = Double(frameRate)
        let next = edit.captions.filter { $0.first > frame }.map(\.first).min() ?? frame + 2 * Int(frameRate)
        let end = max(frame + 1, min(frame + 2 * Int(frameRate), next))
        let words = transcriptTokens(pause: .infinity, cut: false).filter {
            $0.kind == .word && ($0.start + $0.end) / 2 * fps >= Double(frame) && ($0.start + $0.end) / 2 * fps < Double(end)
        }
        let item = CaptionItem(first: frame, end: end, text: words.isEmpty ? "Caption" : words.map(\.text).joined(separator: " "),
                               auto: !words.isEmpty)
        change { $0.captions.append(item) }
        hidden.remove(.caption)
        select(.caption(item.id))
    }

    func setCaptionText(_ id: UUID, _ text: String) {
        guard let i = edit.captions.firstIndex(where: { $0.id == id }) else { return }
        edit.captions[i].text = text
        edit.captions[i].auto = false
    }

    func setCaptionStyle(_ body: (inout CaptionStyle) -> Void) {
        guard !locked.contains(.caption) else { noteInactive(.caption); return }
        change { body(&$0.captionStyle) }
    }

    /// The caption showing at `frame`, if any.
    func caption(at frame: Int) -> CaptionItem? {
        edit.captions.last { $0.first <= frame && frame < $0.end }
    }

    /// Writes the captions as SubRip and WebVTT files beside `movie`.
    func writeSubtitles(beside movie: URL, srt: Bool, vtt: Bool) throws -> [URL] {
        var written: [URL] = []
        let base = movie.deletingPathExtension()
        if srt {
            let url = base.appendingPathExtension("srt")
            try Subtitles.srt(edit.captions, style: edit.captionStyle).write(to: url, atomically: true, encoding: .utf8)
            written.append(url)
        }
        if vtt {
            let url = base.appendingPathExtension("vtt")
            try Subtitles.vtt(edit.captions, style: edit.captionStyle).write(to: url, atomically: true, encoding: .utf8)
            written.append(url)
        }
        return written
    }
}

// MARK: - Inspector

struct CaptionInspector: View {
    @ObservedObject var model: EditorModel
    let id: UUID

    var body: some View {
        if let index = model.edit.captions.firstIndex(where: { $0.id == id }) { content(index) }
    }

    @ViewBuilder private func content(_ index: Int) -> some View {
        let item = model.edit.captions[index]
        TextEditor(text: Binding(get: { item.text }, set: { model.setCaptionText(item.id, $0) }))
            .font(.system(size: 13))
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 4).padding(.vertical, 5)
            .frame(minHeight: 48, maxHeight: 110)
            .background(Brand.lanes, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.15)))
            .accessibilityLabel("Caption text")
            .accessibilityHint("Return adds a line break")
        Text(item.auto ? "Follows the transcript: cutting words updates it. Type here to make it your own."
                       : "Your own text: cutting words no longer changes it.")
            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        InspectorSection("Timing") {
            HStack(spacing: 8) {
                TimecodeField(label: "In", frames: item.first) { f in model.checkpoint(); model.setRange(.caption(item.id), first: f, end: item.end) }
                TimecodeField(label: "Out", frames: item.end) { f in model.checkpoint(); model.setRange(.caption(item.id), first: item.first, end: f) }
            }
        }
        CaptionStyleControls(model: model)
        DeleteButton(title: "Delete Caption", detail: "Undo with ⌘Z.", action: model.deleteSelection)
    }
}

/// The whole track's caption style: a preset to start from, then every field it sets.
struct CaptionStyleControls: View {
    @ObservedObject var model: EditorModel

    private func color(_ label: String, _ hex: String, _ set: @escaping (inout CaptionStyle, String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            ColorSwatchPicker(label: "Caption \(label.lowercased())", hex: hex, begin: model.checkpoint) { hex in
                set(&model.edit.captionStyle, hex)
            }
        }
    }

    private func toggle(_ title: String, _ value: Bool, help: String = "", _ set: @escaping (inout CaptionStyle, Bool) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { value }, set: { v in model.setCaptionStyle { set(&$0, v) } }))
            .help(help)
    }

    var body: some View {
        let style = model.edit.captionStyle
        InspectorSection("Caption Style") {
            Text("Applies to every caption. A preset fills the settings below; change any of them.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            CaptionPresetGallery(model: model)
            if let preset = model.captionPresetChanged {
                HStack(spacing: 6) {
                    Image(systemName: "pencil.circle").accessibilityHidden(true)
                    Text("\(preset.name), modified").font(.system(size: 11, weight: .medium))
                    Spacer()
                    Button("Reset to Preset") { model.applyCaptionPreset(preset) }
                        .controlSize(.small)
                        .help("Puts back every setting \(preset.name) chose")
                }
                .accessibilityElement(children: .combine)
            }
        }
        InspectorSection("Text") {
            FontChooser(family: style.family, fontsUsed: { Set(model.edit.texts.map(\.style.family) + [model.edit.captionStyle.family]) }) { family in
                model.setCaptionStyle { $0.family = family }
            }
            HStack(spacing: 8) {
                Picker("Weight", selection: Binding(get: { style.weight }, set: { w in model.setCaptionStyle { $0.weight = w } })) {
                    ForEach(TextStyle.Weight.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .accessibilityLabel("Caption weight")
                NumberField(label: "Caption size", value: style.size, range: 20...200, showsLabel: false) { v in
                    model.setCaptionStyle { $0.size = v }
                }
                .frame(width: 64)
                .help("Size in output pixels")
            }
            color("Color", style.color) { $0.color = $1 }
            toggle("Uppercase", style.uppercase) { $0.uppercase = $1 }
            HStack(spacing: 8) {
                NumberField(label: "Outline", value: style.outline, range: 0...24, unit: "pixels") { v in
                    model.setCaptionStyle { $0.outline = v }
                }
                .help("Outline width in output pixels; 0 for none")
                Picker("Shadow", selection: Binding(get: { style.shadow }, set: { v in model.setCaptionStyle { $0.shadow = v } })) {
                    ForEach(CaptionStyle.Shadow.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityLabel("Caption shadow")
                .help("Glow uses the accent color")
            }
            if style.outline > 0 { color("Outline color", style.outlineColor) { $0.outlineColor = $1 } }
        }
        InspectorSection("Highlight") {
            color("Accent", style.accent) { $0.accent = $1 }
            Picker("Word being said", selection: Binding(get: { style.active }, set: { v in model.setCaptionStyle { $0.active = v } })) {
                ForEach(CaptionStyle.Active.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityLabel("How the word being said stands out")
            if style.active == .spoken { color("Not said yet", style.pending) { $0.pending = $1 } }
            toggle("Emphasize a keyword", style.emphasis,
                   help: "The longest word in each caption, in the accent color and a little larger. Pick words by hand from the transcript's or the caption's menu.") {
                $0.emphasis = $1
            }
        }
        InspectorSection("Box") {
            toggle("Background box", style.box, help: "A rounded panel behind the lines keeps captions readable over any picture") { $0.box = $1 }
            if style.box {
                color("Box color", style.boxColor) { $0.boxColor = $1 }
                HStack(spacing: 8) {
                    NumberField(label: "Box opacity", value: style.boxOpacity * 100, range: 10...100, unit: "percent",
                                format: { "\(Int($0.rounded()))%" },
                                parse: { Double($0.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) }) { v in
                        model.setCaptionStyle { $0.boxOpacity = v / 100 }
                    }
                    NumberField(label: "Corners", value: style.boxCorner * 100, range: 0...100, unit: "percent",
                                format: { "\(Int($0.rounded()))%" },
                                parse: { Double($0.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) }) { v in
                        model.setCaptionStyle { $0.boxCorner = v / 100 }
                    }
                    .help("Corner rounding as a share of the text size: 90% makes a pill")
                }
            }
        }
        InspectorSection("Motion") {
            toggle("Motion", style.motion,
                   help: "Animates the word being said and how captions come in, in the export. The preview also follows Reduce Motion.") {
                $0.motion = $1
            }
            Picker("Entrance", selection: Binding(get: { style.entrance }, set: { v in model.setCaptionStyle { $0.entrance = v } })) {
                ForEach(CaptionStyle.Entrance.allCases) { Text($0.title).tag($0) }
            }
            .disabled(!style.motion)
            .accessibilityLabel("Caption entrance")
            NumberField(label: "Words at a time", value: Double(style.wordsAtOnce), range: 0...8, unit: "words",
                        format: { $0 < 0.5 ? "All" : "\(Int($0.rounded()))" },
                        parse: { $0.lowercased() == "all" ? 0 : Double($0) }) { v in
                model.setCaptionStyle { $0.wordsAtOnce = Int(v.rounded()) }
            }
            .help("Shows this many words at a time, page by page; All shows the whole caption")
        }
        InspectorSection("Layout") {
            Picker("Position", selection: Binding(get: { style.position }, set: { p in model.setCaptionStyle { $0.position = p } })) {
                ForEach(CaptionStyle.Position.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Caption position")
            .arrowsCycle(style.position, through: CaptionStyle.Position.allCases) { p in model.setCaptionStyle { $0.position = p } }
            // Other shapes have the same margin either way.
            if model.edit.canvas.isSocial {
                toggle("Keep inside the safe area", style.safeArea, help: "Keeps captions clear of where social apps draw their own buttons and text") {
                    $0.safeArea = $1
                }
            }
            HStack(spacing: 8) {
                NumberField(label: "Characters per line", value: Double(style.maxChars), range: 10...60, unit: "characters",
                            format: { "\(Int($0.rounded()))" }, parse: { Double($0) }) { v in
                    model.setCaptionStyle { $0.maxChars = Int(v.rounded()) }
                }
                NumberField(label: "Lines", value: Double(style.maxLines), range: 1...3, unit: "lines",
                            format: { "\(Int($0.rounded()))" }, parse: { Double($0) }) { v in
                    model.setCaptionStyle { $0.maxLines = Int(v.rounded()) }
                }
            }
            Text("Lines over the limit show as the next page. Rebuild to make captions that fit.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Rebuild from Transcript") { model.buildCaptions() }
                Spacer()
            }
        }
    }
}

// MARK: - Export choices

/// Checkboxes under the Export save panel: burn captions into the picture, and save subtitle files beside it.
@MainActor
final class ExportOptions {
    let view: NSView
    private let burnBox: NSButton
    private let srtBox: NSButton
    private let vttBox: NSButton

    var burnIn: Bool { burnBox.isEnabled && burnBox.state == .on }
    var srt: Bool { srtBox.isEnabled && srtBox.state == .on }
    var vtt: Bool { vttBox.isEnabled && vttBox.state == .on }

    init(hasCaptions: Bool, captionsShown: Bool) {
        let defaults = UserDefaults.standard
        burnBox = NSButton(checkboxWithTitle: "Burn in captions", target: nil, action: nil)
        srtBox = NSButton(checkboxWithTitle: "Save captions as SRT", target: nil, action: nil)
        vttBox = NSButton(checkboxWithTitle: "Save captions as WebVTT", target: nil, action: nil)
        // Burning in follows the Captions track: a hidden track is left out, as text is.
        burnBox.state = captionsShown ? .on : .off
        srtBox.state = defaults.bool(forKey: "export.srt") ? .on : .off
        vttBox.state = defaults.bool(forKey: "export.vtt") ? .on : .off
        for box in [burnBox, srtBox, vttBox] { box.isEnabled = hasCaptions }
        burnBox.toolTip = "Draws the captions into the video, as the preview shows them"
        srtBox.toolTip = "Saves a .srt subtitle file with the same name, beside the video"
        vttBox.toolTip = "Saves a .vtt subtitle file with the same name, beside the video"
        var views: [NSView] = [burnBox, srtBox, vttBox]
        if !hasCaptions {
            let note = NSTextField(labelWithString: "No captions yet: build them from the transcript on the Captions track.")
            note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            note.textColor = .secondaryLabelColor
            views.append(note)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        stack.setAccessibilityLabel("Caption options")
        view = stack
    }

    func remember() {
        guard srtBox.isEnabled else { return }
        UserDefaults.standard.set(srtBox.state == .on, forKey: "export.srt")
        UserDefaults.standard.set(vttBox.state == .on, forKey: "export.vtt")
    }
}
