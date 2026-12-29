import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Presets

/// A starting point for the caption style. Choosing one fills every style field; any can then be changed.
struct CaptionPreset: Identifiable {
    let id: String
    let name: String
    let summary: String
    let style: CaptionStyle

    private static func make(_ id: String, _ change: (inout CaptionStyle) -> Void) -> CaptionStyle {
        var style = CaptionStyle()
        style.preset = id
        change(&style)
        return style
    }

    static let all: [CaptionPreset] = [
        CaptionPreset(id: "clean", name: "Clean",
                      summary: "White bold text on a dark rounded box. No motion.",
                      style: CaptionStyle()),
        CaptionPreset(id: "karaoke", name: "Karaoke",
                      summary: "The whole line shows; the word being said turns the accent color and grows.",
                      style: make("karaoke") {
                          $0.weight = .black; $0.size = 64; $0.box = false; $0.outline = 6; $0.shadow = .soft
                          $0.active = .grow; $0.accent = "#FFD60A"; $0.maxChars = 22
                      }),
        CaptionPreset(id: "pop", name: "Pop",
                      summary: "A few large words at a time with a thick outline, each popping in as it's said.",
                      style: make("pop") {
                          $0.weight = .black; $0.size = 92; $0.box = false; $0.outline = 10; $0.shadow = .soft
                          $0.active = .reveal; $0.entrance = .pop; $0.wordsAtOnce = 3; $0.position = .middle
                          $0.maxChars = 16
                      }),
        CaptionPreset(id: "highlight", name: "Highlight Box",
                      summary: "The word being said sits on an accent-colored box that moves from word to word.",
                      style: make("highlight") {
                          $0.weight = .heavy; $0.size = 66; $0.box = false; $0.shadow = .soft
                          $0.active = .box; $0.accent = "#7C3AED"; $0.maxChars = 20
                      }),
        CaptionPreset(id: "pill", name: "Progress Pill",
                      summary: "Dark text on a white pill. Words not said yet are grey and darken as they're said.",
                      style: make("pill") {
                          $0.weight = .bold; $0.size = 56; $0.color = "#111111"; $0.pending = "#767676"
                          $0.boxColor = "#FFFFFF"; $0.boxOpacity = 1; $0.boxCorner = 0.9; $0.active = .spoken
                          $0.maxChars = 24
                      }),
        CaptionPreset(id: "punch", name: "Punch",
                      summary: "Uppercase heavy type with a thick stroke and hard shadow; one keyword in the accent color.",
                      style: make("punch") {
                          $0.weight = .black; $0.size = 84; $0.uppercase = true; $0.box = false; $0.outline = 9
                          $0.shadow = .hard; $0.emphasis = true; $0.accent = "#FFE600"; $0.entrance = .bounce
                          $0.position = .middle; $0.maxChars = 18
                      }),
        CaptionPreset(id: "glow", name: "Glow",
                      summary: "Light text with a soft colored halo and no box, fading up into place.",
                      style: make("glow") {
                          $0.weight = .semibold; $0.size = 62; $0.box = false; $0.shadow = .glow
                          $0.accent = "#C2185B"; $0.entrance = .rise; $0.maxChars = 22
                      }),
        CaptionPreset(id: "typewriter", name: "Typewriter",
                      summary: "Monospaced letters typing on as they're said, with a blinking cursor.",
                      style: make("typewriter") {
                          $0.family = "Menlo"; $0.weight = .bold; $0.size = 50; $0.color = "#F5F5F5"
                          $0.boxOpacity = 0.8; $0.boxCorner = 0.16; $0.active = .typewriter; $0.accent = "#34D399"
                          $0.maxChars = 24
                      }),
    ]

    static func named(_ id: String) -> CaptionPreset? { all.first { $0.id == id } }
}

// MARK: - Word timing

/// One word of a caption, in edit frames.
struct CaptionWord: Equatable {
    var text: String
    var first: Int
    var end: Int
    /// Where a hand-picked keyword is saved: the transcript word's key, or the caption and word number.
    var key: String
    var emphasized = false
}

enum CaptionTiming {
    private static let common: Set<String> = [
        "the", "and", "but", "for", "nor", "yet", "with", "from", "into", "onto", "that", "this", "these", "those",
        "there", "their", "they", "them", "then", "than", "what", "when", "where", "which", "while", "who", "whom",
        "your", "you're", "yours", "you", "our", "ours", "his", "her", "hers", "its", "it's", "i'm", "i've", "i'll",
        "we're", "we've", "we'll", "they're", "was", "were", "are", "is", "be", "been", "being", "have", "has", "had",
        "do", "does", "did", "doing", "can", "could", "would", "should", "will", "shall", "may", "might", "must",
        "just", "very", "really", "also", "some", "any", "all", "not", "don't", "didn't", "isn't", "about", "over",
        "like", "okay", "yeah", "here", "now", "how", "why", "too", "out", "off", "because", "gonna", "wanna",
    ]

    static func letters(_ s: String) -> Int { s.filter(\.isLetter).count }

    /// Worth emphasizing: three letters or more, and not a small joining word.
    static func isContent(_ s: String) -> Bool {
        let w = s.lowercased().filter { $0.isLetter || $0 == "'" || $0 == "’" }.replacingOccurrences(of: "’", with: "'")
        return w.count >= 3 && !common.contains(w)
    }

    /// The caption's words with their times: from the transcript when its words line up with the caption's,
    /// otherwise spread over the caption by length.
    static func words(for caption: CaptionItem, tokens: [WordToken], emphasis: [String: Bool], style: CaptionStyle) -> [CaptionWord] {
        let fps = Double(frameRate)
        let texts = caption.text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !texts.isEmpty, caption.end > caption.first else { return [] }
        let heard = tokens.filter {
            $0.kind == .word && ($0.start + $0.end) / 2 * fps >= Double(caption.first) && ($0.start + $0.end) / 2 * fps < Double(caption.end)
        }
        let last = caption.end - 1
        var out: [CaptionWord]
        if heard.count == texts.count {
            out = zip(texts, heard).enumerated().map { i, pair in
                let a = min(last, max(caption.first, Int((pair.1.start * fps).rounded())))
                let b = min(caption.end, max(a + 1, Int((pair.1.end * fps).rounded())))
                return CaptionWord(text: pair.0, first: a, end: b, key: pair.1.key.isEmpty ? "\(caption.id.uuidString):\(i)" : pair.1.key)
            }
        } else {
            let tail = min(Int(0.3 * fps), (caption.end - caption.first) / 4)
            let from = heard.first.map { min(last, max(caption.first, Int(($0.start * fps).rounded()))) } ?? caption.first
            let to = heard.last.map { min(caption.end, Int(($0.end * fps).rounded())) } ?? caption.end - tail
            let span = Double(max(texts.count, to - from))
            let weights = texts.map { Double($0.count + 1) }
            let total = weights.reduce(0, +)
            var at = 0.0
            out = texts.enumerated().map { i, text in
                let a = min(last, from + Int((at / total * span).rounded()))
                at += weights[i]
                let b = min(caption.end, max(a + 1, from + Int((at / total * span).rounded())))
                return CaptionWord(text: text, first: a, end: b, key: "\(caption.id.uuidString):\(i)")
            }
        }
        for i in out.indices.dropFirst() where out[i].first < out[i - 1].first { out[i].first = out[i - 1].first }
        guard style.emphasis else { return out }
        let picked = out.indices.filter { emphasis[out[$0].key] == true }
        if !picked.isEmpty {
            for i in picked { out[i].emphasized = true }
        } else if let best = out.indices.filter({ emphasis[out[$0].key] != false && isContent(out[$0].text) })
            .max(by: { letters(out[$0].text) < letters(out[$1].text) }) {
            out[best].emphasized = true
        }
        return out
    }
}

/// The transcript's words for caption timing, rebuilt only when the clips, sounds or transcripts change.
@MainActor
final class CaptionTimingCache {
    private var key = 0
    private var cached: [WordToken] = []

    func tokens(_ model: EditorModel) -> [WordToken] {
        var h = Hasher()
        h.combine(model.transcripts.revision)
        for clip in model.edit.clips { h.combine(clip.file.path); h.combine(clip.first); h.combine(clip.end); h.combine(clip.audio.detached) }
        for s in model.edit.sounds { h.combine(s.file.path); h.combine(s.start); h.combine(s.first); h.combine(s.end) }
        for (k, v) in model.edit.wordText.sorted(by: { $0.key < $1.key }) { h.combine(k); h.combine(v) }
        let now = h.finalize()
        if now != key {
            key = now
            cached = model.transcriptTokens(pause: .infinity, cut: false)
        }
        return cached
    }
}

// MARK: - One frame's look

/// Everything that decides how a caption looks at one frame. Equal looks draw the same picture, so the export
/// renders each one once and holds it.
struct CaptionLook: Hashable {
    struct Word: Hashable {
        var text: String
        var color: String
        var scale: Double = 1
        var opacity: Double = 1
        /// The accent box behind the word being said.
        var box = false
        var boxScale: Double = 1
        /// Characters showing while it types on; nil shows them all.
        var typed: Int?
        /// The typing cursor after this word: 0 none, 1 showing, 2 hidden in its blink (it keeps its space).
        var cursor = 0
    }

    var lines: [[Word]] = []
    var scale: Double = 1
    var opacity: Double = 1
    /// How far below its place the block sits, as a share of the text size.
    var rise: Double = 0

    var isEmpty: Bool { lines.isEmpty }

    private static func round(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }

    /// A spring from `from` to 1 that settles in 0.4 s, overshooting a little.
    private static func spring(_ age: Int, from: Double) -> Double {
        let t = Double(age) / Double(frameRate)
        guard t >= 0 else { return from }
        guard t < 0.4 else { return 1 }
        return round(1 - (1 - from) * exp(-t * 12) * cos(t * 24))
    }

    private static func ease(_ age: Int, over seconds: Double) -> Double {
        let p = min(1, max(0, Double(age) / (seconds * Double(frameRate))))
        return round(1 - (1 - p) * (1 - p))
    }

    /// The look of a caption whose words are `words`, at edit frame `frame`. With `motion` off every
    /// animation shows its end state; words still appear or darken as they're said.
    static func make(words: [CaptionWord], style: CaptionStyle, frame f: Int, captionFirst: Int, motion: Bool) -> CaptionLook {
        guard !words.isEmpty else { return CaptionLook() }
        let display = { (text: String) in style.uppercase ? text.uppercased() : text }
        func lineGroups(_ idx: [Int]) -> [[Int]] {
            let lines = CaptionText.lines(idx.map { display(words[$0].text) }.joined(separator: " "), maxChars: style.maxChars)
            var out: [[Int]] = []
            var k = 0
            for line in lines where k < idx.count {
                let n = line.split(whereSeparator: \.isWhitespace).count
                guard n > 0 else { continue }
                out.append(Array(idx[k..<min(idx.count, k + n)]))
                k += n
            }
            if k < idx.count {
                if out.isEmpty { out = [Array(idx[k...])] } else { out[out.count - 1] += idx[k...] }
            }
            return out
        }
        // Pages: a few words at a time, or as many lines as the style allows.
        var pages: [[[Int]]] = []
        if style.wordsAtOnce > 0 {
            var chunks: [[Int]] = [[]]
            for i in words.indices {
                if chunks[chunks.count - 1].count >= style.wordsAtOnce { chunks.append([]) }
                chunks[chunks.count - 1].append(i)
                if let mark = words[i].text.last, ".?!,;:…".contains(mark), i < words.count - 1 { chunks.append([]) }
            }
            pages = chunks.filter { !$0.isEmpty }.map(lineGroups)
        } else {
            let all = lineGroups(Array(words.indices))
            let per = max(1, style.maxLines)
            pages = stride(from: 0, to: all.count, by: per).map { Array(all[$0..<min(all.count, $0 + per)]) }
        }
        guard !pages.isEmpty else { return CaptionLook() }
        let page = pages.lastIndex { words[$0[0][0]].first <= f } ?? 0
        let shown = pages[page].flatMap { $0 }
        let pageStart = page == 0 ? captionFirst : words[shown[0]].first
        let activeIndex = shown.last { words[$0].first <= f }

        var look = CaptionLook()
        look.lines = pages[page].map { line in
            line.map { i in
                let word = words[i]
                var w = Word(text: display(word.text), color: word.emphasized ? style.accent : style.color)
                let said = f >= word.first
                let age = f - word.first
                let active = i == activeIndex
                switch style.active {
                case .none: break
                case .grow:
                    if active {
                        w.color = style.accent
                        w.scale = round(1 + 0.12 * (motion ? ease(age, over: 0.1) : 1))
                    }
                case .box:
                    w.scale = active ? 1.04 : 1
                    if active { w.box = true; w.boxScale = motion ? spring(age, from: 0.8) : 1 }
                case .reveal:
                    w.opacity = said ? 1 : 0
                case .spoken:
                    if !said { w.color = style.pending }
                    if active { w.scale = 1.06 }
                case .typewriter:
                    let n = w.text.count
                    let frames = max(1, min(word.end - word.first, n * 3))
                    if !said { w.typed = 0 } else if motion {
                        let t = Int((Double(age + 1) * Double(n) / Double(frames)).rounded(.up))
                        w.typed = t >= n ? nil : t
                    }
                    if active {
                        if w.typed != nil || !motion { w.cursor = 1 } else {
                            // Blinks once a second, well under three flashes.
                            let since = age - frames
                            w.cursor = (since / 15) % 2 == 0 ? 1 : 2
                        }
                    } else if activeIndex == nil && i == shown[0] {
                        w.cursor = 1
                    }
                }
                // A keyword is bigger as well as colored, so it reads without color.
                if word.emphasized { w.scale = max(w.scale, 1.08) }
                if style.entrance == .pop && motion && said { w.scale = round(w.scale * spring(age, from: 0.55)) }
                return w
            }
        }
        if motion {
            let age = f - pageStart
            switch style.entrance {
            case .bounce: look.scale = spring(age, from: 0.8)
            case .rise:
                let e = ease(age, over: 0.3)
                look.opacity = e
                look.rise = round((1 - e) * 0.5)
            case .none, .pop: break
            }
        }
        return look
    }

    /// A few sample words timed one after another, for the preset tiles.
    static let sampleWords: [CaptionWord] = ["Say", "it", "loud"].enumerated().map { i, text in
        CaptionWord(text: text, first: 6 + i * 12, end: 18 + i * 12, key: "sample:\(i)", emphasized: false)
    }
}

// MARK: - Drawing

private struct CaptionShadow: ViewModifier {
    let kind: CaptionStyle.Shadow
    let accent: Color
    let scale: CGFloat

    func body(content: Content) -> some View {
        switch kind {
        case .none: content
        case .soft: content.shadow(color: .black.opacity(0.7), radius: 6 * scale, x: 0, y: 2 * scale)
        case .hard: content.shadow(color: .black, radius: 0, x: 5 * scale, y: 6 * scale)
        case .glow:
            content
                .shadow(color: .black.opacity(0.55), radius: 2 * scale)
                .shadow(color: accent.opacity(0.95), radius: 14 * scale)
                .shadow(color: accent.opacity(0.8), radius: 30 * scale)
        }
    }
}

/// One word, with its outline, shadow, typing and highlight box.
private struct CaptionWordView: View {
    let word: CaptionLook.Word
    let style: CaptionStyle
    let font: Font
    /// The text size in points.
    let px: CGFloat
    let scale: CGFloat

    private func text(_ ink: Color?) -> Text {
        let main = ink ?? (Color(hex: word.color) ?? .white)
        let chars = Array(word.text)
        let shown = min(word.typed ?? chars.count, chars.count)
        let typed = Text(String(chars[..<shown])).foregroundStyle(main)
        let cursorInk = ink ?? (Color(hex: style.accent) ?? .white)
        let cursor = Text(word.cursor > 0 ? "▌" : "").foregroundStyle(word.cursor == 1 ? cursorInk : .clear)
        let rest = Text(shown < chars.count ? String(chars[shown...]) : "").foregroundStyle(.clear)
        return Text("\(typed)\(cursor)\(rest)").font(font)
    }

    var body: some View {
        let width = style.outline * scale
        let accent = Color(hex: style.accent) ?? .yellow
        let boxed = style.active == .box
        ZStack {
            if width > 0 {
                let ink = Color(hex: style.outlineColor) ?? .black
                ForEach(0..<16, id: \.self) { k in
                    let a = Double(k) * .pi / 8
                    text(ink).offset(x: cos(a) * width, y: sin(a) * width)
                }
                ForEach(0..<8, id: \.self) { k in
                    let a = Double(k) * .pi / 4 + .pi / 8
                    text(ink).offset(x: cos(a) * width * 0.55, y: sin(a) * width * 0.55)
                }
            }
            text(nil)
        }
        .compositingGroup()
        .modifier(CaptionShadow(kind: style.shadow, accent: accent, scale: scale))
        // Room for the box is kept on every word, so the line doesn't shift as the box moves.
        .padding(.horizontal, boxed ? px * 0.16 : 0)
        .padding(.vertical, boxed ? px * 0.03 : 0)
        .background {
            if word.box {
                RoundedRectangle(cornerRadius: px * 0.22, style: .continuous).fill(accent).scaleEffect(word.boxScale)
            }
        }
        .scaleEffect(word.scale)
        .opacity(word.opacity)
    }
}

/// A caption's lines at one frame, at `scale` preview points per output pixel. Not positioned.
struct CaptionBlock: View {
    let look: CaptionLook
    let style: CaptionStyle
    let scale: CGFloat

    var body: some View {
        let px = style.size * scale
        let font = style.font(scale: scale)
        VStack(spacing: px * 0.1) {
            ForEach(look.lines.indices, id: \.self) { l in
                HStack(spacing: px * (style.active == .box ? 0.08 : 0.26)) {
                    ForEach(look.lines[l].indices, id: \.self) { i in
                        CaptionWordView(word: look.lines[l][i], style: style, font: font, px: px, scale: scale).fixedSize()
                    }
                }
            }
        }
        .padding(.horizontal, style.box ? px * 0.42 : 0)
        .padding(.vertical, style.box ? px * 0.2 : 0)
        .background {
            if style.box {
                RoundedRectangle(cornerRadius: px * style.boxCorner, style: .continuous)
                    .fill((Color(hex: style.boxColor) ?? .black).opacity(style.boxOpacity))
            }
        }
        .scaleEffect(look.scale)
        .opacity(look.opacity)
        .offset(y: look.rise * px)
    }
}

/// One caption in a frame of `size`, placed by the style. The preview and the export both draw this.
struct CaptionOverlay: View {
    let look: CaptionLook
    let style: CaptionStyle
    let canvas: VideoShape
    let size: CGSize

    var body: some View {
        let region = style.region(in: canvas)
        let alignment: Alignment = switch style.position {
        case .bottom: .bottom
        case .middle: .center
        case .top: .top
        }
        CaptionBlock(look: look, style: style, scale: size.width / canvas.size.width * canvas.unit)
            .frame(width: region.width * size.width, height: region.height * size.height, alignment: alignment)
            .position(x: region.midX * size.width, y: region.midY * size.height)
            .frame(width: size.width, height: size.height)
    }
}

extension Render {
    /// The captions as transparent full-frame stills, one for each look they take on, held for its frames.
    /// Drawn with the view the preview uses; it yields between stills so the editor stays responsive.
    @MainActor
    static func captionStills(_ captions: [(CaptionItem, [CaptionWord])], style: CaptionStyle, canvas: VideoShape) async -> [Overlay] {
        let size = canvas.size
        var out: [Overlay] = []
        var drawn: [CaptionLook: Data] = [:]
        func png(_ look: CaptionLook) -> Data? {
            if let data = drawn[look] { return data }
            let renderer = ImageRenderer(content: CaptionOverlay(look: look, style: style, canvas: canvas, size: size)
                .frame(width: size.width, height: size.height))
            renderer.scale = 1
            renderer.isOpaque = false
            guard let image = renderer.cgImage else { return nil }
            let data = LayerArt.png(image)
            drawn[look] = data
            return data
        }
        for (item, words) in captions.sorted(by: { $0.0.first < $1.0.first }) where item.end > item.first && !words.isEmpty {
            var start = item.first
            var current: CaptionLook?
            for f in item.first...item.end {
                let look = f < item.end
                    ? CaptionLook.make(words: words, style: style, frame: f, captionFirst: item.first, motion: style.motion) : nil
                guard look != current else { continue }
                if let current, !current.isEmpty, let data = png(current) {
                    out.append(Overlay(png: data, first: start, end: f))
                    await Task.yield()
                }
                start = f
                current = look
            }
        }
        return out
    }
}

// MARK: - Editing

extension EditorModel {
    /// The words of `caption` with their times and keywords.
    func captionWords(_ caption: CaptionItem) -> [CaptionWord] {
        CaptionTiming.words(for: caption, tokens: captionTiming.tokens(self), emphasis: edit.captionEmphasis, style: edit.captionStyle)
    }

    /// The caption showing at `frame`, as it looks then.
    func captionLook(at frame: Int, motion: Bool) -> (CaptionItem, CaptionLook)? {
        guard let caption = caption(at: frame) else { return nil }
        let look = CaptionLook.make(words: captionWords(caption), style: edit.captionStyle, frame: frame,
                                    captionFirst: caption.first, motion: motion && edit.captionStyle.motion)
        return (caption, look)
    }

    func applyCaptionPreset(_ preset: CaptionPreset) {
        guard !locked.contains(.caption) else { noteInactive(.caption); return }
        change { $0.captionStyle = preset.style }
        let message = "Caption style: \(preset.name)"
        status = message
        AccessibilityNotification.Announcement(message).post()
    }

    /// The preset the caption style started from, when it has been changed since.
    var captionPresetChanged: CaptionPreset? {
        guard let preset = CaptionPreset.named(edit.captionStyle.preset), !preset.style.matches(edit.captionStyle) else { return nil }
        return preset
    }

    /// Emphasizes, or stops emphasizing, words in captions. Turning one on turns keywords on for the track.
    func setEmphasis(_ keys: [String], _ on: Bool) {
        let keys = keys.filter { !$0.isEmpty }
        guard !keys.isEmpty else { return }
        guard !locked.contains(.caption) else { noteInactive(.caption); return }
        change { edit in
            for key in keys { edit.captionEmphasis[key] = on }
            if on { edit.captionStyle.emphasis = true }
        }
        status = on ? "Emphasized in captions" : "No longer emphasized in captions"
    }

    func isEmphasized(_ key: String) -> Bool { edit.captionEmphasis[key] == true }
}

// MARK: - Preset gallery

/// The presets as small live tiles. Arrows move between them, Return chooses.
struct CaptionPresetGallery: View {
    @ObservedObject var model: EditorModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var highlight = 0
    /// They all play when the gallery opens, then rest: playing on would keep the Mac working for as long as a caption is selected.
    @State private var resting = false

    private func choose(_ i: Int) {
        highlight = i
        model.applyCaptionPreset(CaptionPreset.all[i])
    }

    var body: some View {
        let current = model.edit.captionStyle.preset
        let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(Array(CaptionPreset.all.enumerated()), id: \.element.id) { i, preset in
                CaptionPresetTile(preset: preset, selected: current == preset.id, highlighted: focused && highlight == i,
                                  resting: resting, animate: !reduceMotion) { choose(i) }
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            let step = switch press.key { case .leftArrow: -1; case .rightArrow: 1; case .upArrow: -2; default: 2 }
            highlight = min(CaptionPreset.all.count - 1, max(0, highlight + step))
            return .handled
        }
        .onKeyPress(keys: [.return]) { _ in choose(highlight); return .handled }
        .onAppear { highlight = CaptionPreset.all.firstIndex { $0.id == current } ?? 0 }
        .task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { resting = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Caption presets")
    }
}

private struct CaptionPresetTile: View {
    let preset: CaptionPreset
    let selected: Bool
    let highlighted: Bool
    let resting: Bool
    let animate: Bool
    @State private var pointed = false
    let action: () -> Void

    private static let loop = 60

    private func sample(_ frame: Int, motion: Bool) -> some View {
        let style = preset.style
        var words = CaptionLook.sampleWords
        words[2].emphasized = style.emphasis
        let look = CaptionLook.make(words: words, style: style, frame: frame, captionFirst: 0, motion: motion && style.motion)
        return CaptionBlock(look: look, style: style, scale: min(0.26, 14 / style.size))
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.36), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                    // At rest, the one under the pointer or picked with the arrows still plays.
                    if animate, !resting || pointed || highlighted {
                        TimelineView(.periodic(from: .now, by: 1.0 / 15)) { context in
                            sample(Int(context.date.timeIntervalSinceReferenceDate * Double(frameRate)) % Self.loop, motion: true)
                        }
                    } else {
                        sample(Self.loop - 1, motion: false)
                    }
                }
                .frame(height: 62)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.18), lineWidth: selected ? 2.5 : 1))
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .font(.system(size: 13))
                            .padding(3)
                    }
                }
                Text(preset.name)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(3)
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: highlighted ? 3 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { pointed = $0 }
        .help(preset.summary)
        .accessibilityLabel(preset.name)
        .accessibilityHint(preset.summary)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
