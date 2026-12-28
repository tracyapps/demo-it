import SwiftUI
import AppKit

// MARK: - Panel

/// The edit's words, in the order they play. Select words and press ⌫ to cut them from every track;
/// crossed-out words were cut and can be brought back.
struct TranscriptPanel: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var store: TranscriptStore
    @AppStorage("transcript.hideCut") private var hideCut = false
    @AppStorage("transcript.pause") private var pause = 1.0
    @State private var review: Review?
    @StateObject private var cache = TokenCache()

    init(model: EditorModel) {
        self.model = model
        _store = ObservedObject(wrappedValue: model.transcripts)
    }

    enum Review: String, Identifiable { case pauses, fillers; var id: String { rawValue } }

    var body: some View {
        let tokens = cache.tokens(model: model, store: store, pause: pause, showCut: !hideCut)
        let words = tokens.filter { $0.kind == .word }.count
        EditorPanel(title: "Transcript", scrolls: false, accessory: { accessory(words: words) }) {
            if model.edit.clips.isEmpty && model.edit.sounds.isEmpty {
                ScrollView { placeholder.padding(16) }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    toolbar(tokens)
                        .padding(.horizontal, 16)
                    notices
                        .padding(.horizontal, 16)
                    if tokens.isEmpty {
                        ScrollView { emptyNote.padding(.horizontal, 16).padding(.top, 8) }
                    } else {
                        TranscriptText(model: model, tokens: tokens, labels: TranscriptLayout.placements(model.edit).map(\.label))
                            .padding(.leading, 10).padding(.trailing, 4).padding(.bottom, 8)
                    }
                }
            }
        }
        .sheet(item: $review) { kind in
            TranscriptReview(model: model, kind: kind, pause: $pause).allowsQuitting()
        }
    }

    @ViewBuilder private func accessory(words: Int) -> some View {
        if let working = store.pending.first, case .working(let p) = store.state(for: working) {
            Text("Transcribing \(Int(p * 100))%").monospacedDigit()
        } else if !store.pending.isEmpty {
            Text("Waiting…")
        } else if words > 0 {
            Text("\(words) word\(words == 1 ? "" : "s")").monospacedDigit()
        }
    }

    private func toolbar(_ tokens: [WordToken]) -> some View {
        HStack(spacing: 6) {
            Text("Remove").font(.system(size: 12)).foregroundStyle(.secondary).accessibilityHidden(true)
            Button("Pauses…") { review = .pauses }
                .accessibilityLabel("Remove pauses")
                .disabled(tokens.isEmpty || model.locked.contains(.video))
                .help("Review the pauses longer than a length you pick, then cut them in one step")
            Button("Fillers…") { review = .fillers }
                .accessibilityLabel("Remove fillers")
                .disabled(tokens.isEmpty || model.locked.contains(.video))
                .help("Review filler words such as “um” and “uh”, then cut them in one step")
            Spacer(minLength: 0)
            Menu {
                Toggle("Hide Cut Words", isOn: $hideCut)
                Menu("Show Pauses Longer Than") {
                    ForEach([0.5, 0.75, 1.0, 1.5, 2.0], id: \.self) { v in
                        Toggle(String(format: "%.2g s", v), isOn: Binding(get: { abs(pause - v) < 0.001 }, set: { if $0 { pause = v } }))
                    }
                }
                Divider()
                Picker("Language", selection: $store.localeID) {
                    Text("System Language").tag("")
                    ForEach(store.locales.sorted { name($0) < name($1) }, id: \.identifier) { locale in
                        Text(name(locale)).tag(locale.identifier)
                    }
                }
                Toggle("Include Computer Sound", isOn: $store.includeComputerSound)
                Divider()
                Button("Transcribe Again") { store.transcribeAgain() }
                Divider()
                Button(model.edit.captions.isEmpty ? "Build Captions" : "Rebuild Captions") { model.buildCaptions() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.button).buttonStyle(.borderless).fixedSize()
            .accessibilityLabel("Transcript options")
            .help("Language, pauses, cut words and captions")
        }
        .controlSize(.small)
    }

    private func name(_ locale: Locale) -> String { Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier }

    @ViewBuilder private var notices: some View {
        switch store.modelState {
        case .needed:
            VStack(alignment: .leading, spacing: 6) {
                Text("Transcribing needs the \(store.localeName) speech model, about a few hundred MB, downloaded once from Apple. Everything stays on this Mac.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Download Speech Model") { store.downloadModel() }.controlSize(.small)
            }
        case .downloading(let p):
            VStack(alignment: .leading, spacing: 4) {
                Text("Downloading the \(store.localeName) speech model…").foregroundStyle(.secondary)
                ProgressView(value: p).accessibilityLabel("Speech model download").accessibilityValue("\(Int(p * 100)) percent")
            }
        case .unavailable(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .checking, .ready:
            EmptyView()
        }
        if let working = store.pending.first, case .working(let p) = store.state(for: working) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Transcribing \(working.lastPathComponent)…").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                ProgressView(value: p).accessibilityLabel("Transcription of \(working.lastPathComponent)")
                    .accessibilityValue("\(Int(p * 100)) percent")
            }
        }
        ForEach(store.failures, id: \.0) { file, message in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
                Text("\(file.lastPathComponent): \(message)").foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 0)
                Button("Retry") { store.retry(file) }.controlSize(.small)
            }
        }
    }

    @ViewBuilder private var emptyNote: some View {
        if !store.pending.isEmpty || store.modelState == .checking {
            Text("The words appear here as each source is transcribed.").foregroundStyle(.secondary)
        } else if store.modelState == .ready {
            VStack(alignment: .leading, spacing: 6) {
                Text("No speech found").font(.system(size: 13, weight: .semibold))
                Text(store.includeComputerSound
                     ? "None of this edit's sound has words in it."
                     : "None of this edit's mic sound has words in it. The computer's own sound is left out; include it from the ⋯ menu.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "mic")
                .font(.system(size: 17))
                .frame(width: 40, height: 40)
                .background(.primary.opacity(0.05), in: .circle)
                .accessibilityHidden(true)
            Text("Edit video by editing words").font(.system(size: 13, weight: .semibold))
            Text("Record with a mic and the transcript appears here, made on this Mac. Delete a word to cut it, and remove pauses and filler words in one go.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Keeps the token list until something it's made from changes, so playback doesn't rebuild it every frame.
@MainActor
final class TokenCache: ObservableObject {
    private var key = 0
    private var cached: [WordToken] = []

    func tokens(model: EditorModel, store: TranscriptStore, pause: Double, showCut: Bool) -> [WordToken] {
        var h = Hasher()
        h.combine(store.revision); h.combine(pause); h.combine(showCut)
        for clip in model.edit.clips { h.combine(clip.file.path); h.combine(clip.first); h.combine(clip.end); h.combine(clip.audio.detached) }
        for s in model.edit.sounds { h.combine(s.file.path); h.combine(s.start); h.combine(s.first); h.combine(s.end); h.combine(s.narration) }
        for (k, v) in model.edit.wordText.sorted(by: { $0.key < $1.key }) { h.combine(k); h.combine(v) }
        let now = h.finalize()
        if now != key {
            key = now
            cached = model.transcriptTokens(pause: pause, cut: showCut)
        }
        return cached
    }
}

// MARK: - Model actions

extension EditorModel {
    /// Changes how a word is spelled in the transcript and in captions made from it. The sound is untouched.
    func setWordText(_ token: WordToken, _ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.key.isEmpty, !trimmed.isEmpty else { return }
        let original = token.file.flatMap { transcripts.transcript(for: $0) }.flatMap { t in
            t.words.indices.contains(token.index) ? t.words[token.index].text : nil
        }
        let store = transcripts.transcripts
        change { edit in
            edit.wordText[token.key] = trimmed == original ? nil : trimmed
            edit.refreshCaptionText(TranscriptLayout.tokens(edit: edit, transcripts: store, pause: .infinity, cut: false))
        }
    }

    /// Plays from a word.
    func play(from token: WordToken) {
        seek(Int((token.start * Double(frameRate)).rounded(.down)))
        if player.rate == 0 { player.play() }
    }

    /// Voiced stretches no word covers, in edit seconds: likely fillers the transcriber left out.
    func unwordedSounds() -> [(start: Double, end: Double)] {
        let fps = Double(frameRate)
        var out: [(Double, Double)] = []
        for place in TranscriptLayout.placements(edit) {
            guard let t = transcripts.transcript(for: place.file) else { continue }
            for sound in t.sounds where sound.count == 2 {
                let mid = (sound[0] + sound[1]) / 2 * fps
                guard mid >= Double(place.first), mid < Double(place.end) else { continue }
                let s = (Double(place.start) + sound[0] * fps - Double(place.first)) / fps
                let e = (Double(place.start) + sound[1] * fps - Double(place.first)) / fps
                out.append((max(Double(place.start) / fps, s), min(Double(place.start + place.end - place.first) / fps, e)))
            }
        }
        return out.sorted { $0.0 < $1.0 }
    }
}

// MARK: - Review before cutting

struct TranscriptReview: View {
    @ObservedObject var model: EditorModel
    let kind: TranscriptPanel.Review
    @Binding var pause: Double
    @Environment(\.dismiss) private var dismiss
    @State private var unchecked: Set<String> = []
    @State private var longer = 1.0

    struct Candidate: Identifiable {
        let id: String
        let title: String
        let detail: String
        let start: Double
        let range: (Int, Int)
        let preset: Bool
    }

    private var candidates: [Candidate] {
        let tokens = model.transcriptTokens(pause: kind == .pauses ? longer : .infinity, cut: false)
        let fps = Double(frameRate)
        switch kind {
        case .pauses:
            return tokens.filter { $0.kind == .pause }.compactMap { t in
                guard let r = TranscriptLayout.cutRange([t], in: tokens) else { return nil }
                let before = tokens.last { $0.kind == .word && $0.end <= t.start }?.text ?? "Start"
                let after = tokens.first { $0.kind == .word && $0.start >= t.end }?.text ?? "end"
                return Candidate(id: t.id, title: String(format: "%.1f s pause", t.end - t.start),
                                 detail: "\(before) … \(after) · at \(shortClock(frames: Int(t.start * fps)))",
                                 start: t.start, range: r, preset: true)
            }
        case .fillers:
            let words: [Candidate] = tokens.filter { $0.kind == .word && $0.filler }.compactMap { t in
                guard let r = TranscriptLayout.cutRange([t], in: tokens) else { return nil }
                return Candidate(id: t.id, title: "“\(t.text)”", detail: "at \(shortClock(frames: Int(t.start * fps)))",
                                 start: t.start, range: r, preset: true)
            }
            let sounds: [Candidate] = model.unwordedSounds().map { s in
                let a = max(0, Int(((s.start - 0.02) * fps).rounded(.down))), b = Int(((s.end + 0.02) * fps).rounded(.up))
                return Candidate(id: "sound@\(a)", title: String(format: "Sound without words, %.1f s", s.end - s.start),
                                 detail: "Maybe an “um” · at \(shortClock(frames: a))", start: s.start, range: (a, b), preset: false)
            }
            return (words + sounds).sorted { $0.start < $1.start }
        }
    }

    var body: some View {
        let list = candidates
        let picked = list.filter { isOn($0) }
        VStack(alignment: .leading, spacing: 12) {
            Text(kind == .pauses ? "Remove Pauses" : "Remove Fillers").font(.headline)
            if kind == .pauses {
                HStack {
                    Text("Pauses longer than").foregroundStyle(.secondary)
                    NumberField(label: "Pause length", value: longer, range: 0.3...10, step: 0.1, showsLabel: false, unit: "seconds",
                                format: { String(format: "%.1f s", $0) },
                                parse: { Double($0.replacingOccurrences(of: "s", with: "").trimmingCharacters(in: .whitespaces)) }) { v in
                        longer = v
                    }
                    .frame(width: 70)
                }
                Text("Each pause is shortened to a breath, not removed entirely. Everything after it moves up on every track.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Filler words are checked. Sounds without words are often an “um” the transcriber left out: check the ones to cut. Play any to hear it first.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if list.isEmpty {
                Text(kind == .pauses ? "No pauses that long." : "No filler words found.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                List(list) { c in
                    HStack {
                        Toggle(isOn: Binding(get: { isOn(c) }, set: { on in
                            if on == c.preset { unchecked.remove(c.id) } else { unchecked.insert(c.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.title)
                                Text(c.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button { preview(c) } label: { Image(systemName: "play.fill") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Play \(c.title)")
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAction(named: "Play") { preview(c) }
                }
                .frame(minHeight: 220)
            }
            HStack {
                Text("\(picked.count) of \(list.count) selected").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Remove \(picked.count)") {
                    let what = kind == .pauses ? "\(picked.count) pause\(picked.count == 1 ? "" : "s")"
                                               : "\(picked.count) filler\(picked.count == 1 ? "" : "s")"
                    model.rippleCut(picked.map(\.range), what: what)
                    if kind == .pauses { pause = min(pause, longer) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(picked.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440, height: 440)
        .onAppear { longer = pause }
    }

    private func isOn(_ c: Candidate) -> Bool { unchecked.contains(c.id) ? !c.preset : c.preset }

    /// Plays a second around it.
    private func preview(_ c: Candidate) {
        let from = max(0, c.range.0 - Int(frameRate) / 2)
        model.seek(from)
        model.player.play()
        let stop = Double(c.range.1 - from) / Double(frameRate) + 0.5
        DispatchQueue.main.asyncAfter(deadline: .now() + stop) { model.player.pause() }
    }
}

// MARK: - The text

struct TranscriptText: NSViewRepresentable {
    @ObservedObject var model: EditorModel
    let tokens: [WordToken]
    let labels: [String]
    @Environment(\.colorSchemeContrast) private var contrast

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let text = TranscriptTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 300), textContainer: container)
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 4, height: 6)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.minSize = NSSize(width: 0, height: 0)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.setAccessibilityLabel("Transcript")
        text.setAccessibilityHelp("Words in the order they play. Arrow keys move by word, Shift extends, Delete cuts, Return plays.")
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? TranscriptTextView else { return }
        let model = model
        text.onCut = { run in model.cutWords(run, in: text.tokens) }
        text.onRestore = { run in model.restoreWords(run) }
        text.onPlay = { token in model.play(from: token) }
        text.onTogglePlay = { model.togglePlay() }
        text.onSeek = { token in
            model.seek(Int((token.start * Double(frameRate)).rounded(.down)))
        }
        text.onRespell = { token, spelling in model.setWordText(token, spelling) }
        text.onEmphasize = { tokens, on in model.setEmphasis(tokens.map(\.key), on) }
        text.isEmphasized = { token in model.edit.captionStyle.emphasis && model.isEmphasized(token.key) }
        text.onShuttle = { model.shuttle($0) }
        text.highContrast = contrast == .increased
        text.show(tokens, labels: labels)
        let time = Double(model.frame) / Double(frameRate)
        text.highlight(at: time, follow: model.rate != 0)
    }
}

/// Selection always covers whole words. Keys: ←/→ by word (⇧ extends), ⌫ cuts (or restores crossed-out
/// words), Return plays from the word, ⌥Return or a double-click respells it, Space plays and pauses.
final class TranscriptTextView: NSTextView {
    private(set) var tokens: [WordToken] = []
    private var labels: [String] = []
    private var ranges: [NSRange] = []
    private var anchor = 0
    private var focus = 0
    private var programmatic = false
    private var current: Int?
    var highContrast = false { didSet { if highContrast != oldValue { rebuild() } } }

    var onCut: ([WordToken]) -> Void = { _ in }
    var onRestore: ([WordToken]) -> Void = { _ in }
    var onPlay: (WordToken) -> Void = { _ in }
    var onTogglePlay: () -> Void = {}
    var onSeek: (WordToken) -> Void = { _ in }
    var onRespell: (WordToken, String) -> Void = { _, _ in }
    /// Emphasizes the words in captions, or stops emphasizing them.
    var onEmphasize: ([WordToken], Bool) -> Void = { _, _ in }
    var isEmphasized: (WordToken) -> Bool = { _ in false }
    var onShuttle: (Int) -> Void = { _ in }

    override var acceptsFirstResponder: Bool { true }

    // MARK: Contents

    func show(_ new: [WordToken], labels newLabels: [String]) {
        guard new != tokens || newLabels != labels else { return }
        let kept = selectedTokenIndices.map { tokens[$0].id }
        let firstKept = selectedTokenIndices.first
        tokens = new
        labels = newLabels
        rebuild()
        // Keep the selection on the same words, or where the cut ones were.
        let again = tokens.indices.filter { kept.contains(tokens[$0].id) }
        if let a = again.first, let b = again.last { select(a, b, seek: false) }
        else if let f = firstKept, !tokens.isEmpty { let i = min(f, tokens.count - 1); select(i, i, seek: false) }
    }

    private func rebuild() {
        let body = NSFont.systemFont(ofSize: 14)
        let small = NSFont.systemFont(ofSize: 11, weight: .medium)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacing = 6
        let ink: NSColor = .labelColor
        let cutInk: NSColor = highContrast ? .secondaryLabelColor : .tertiaryLabelColor
        let out = NSMutableAttributedString()
        ranges = []
        var paragraph: Int?
        var source: (file: URL?, main: Bool)?
        for token in tokens {
            // A new paragraph where another source starts: clips cut from one recording read on as one.
            let starts = paragraph == nil || token.paragraph != paragraph && token.file != nil
                && (token.file != source?.file || !token.main || source?.main == false)
            if token.file != nil { source = (token.file, token.main) }
            if starts {
                if paragraph != nil { out.append(NSAttributedString(string: "\n")) }
                paragraph = token.paragraph
                let label = labels.indices.contains(token.paragraph) ? labels[token.paragraph] : ""
                if !label.isEmpty {
                    out.append(NSAttributedString(string: label.uppercased() + "\n", attributes: [
                        .font: small, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style, .kern: 0.4,
                    ]))
                }
            } else if !out.string.isEmpty && !out.string.hasSuffix("\n") {
                out.append(NSAttributedString(string: " ", attributes: [.font: body, .paragraphStyle: style]))
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: ink, .paragraphStyle: style]
            var text = token.text
            switch token.kind {
            case .word:
                if token.filler {
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
                    attributes[.underlineColor] = NSColor.systemOrange
                }
            case .cut:
                attributes[.foregroundColor] = cutInk
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributes[.strikethroughColor] = cutInk
            case .pause:
                text = "⏸ " + token.text
                attributes[.font] = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
                attributes[.foregroundColor] = NSColor.secondaryLabelColor
                attributes[.backgroundColor] = NSColor.quaternaryLabelColor
            }
            let start = out.length
            out.append(NSAttributedString(string: text, attributes: attributes))
            ranges.append(NSRange(location: start, length: out.length - start))
        }
        programmatic = true
        textStorage?.setAttributedString(out)
        programmatic = false
        current = nil
    }

    // MARK: Selection

    var selectedTokenIndices: [Int] {
        let r = selectedRange()
        guard !ranges.isEmpty else { return [] }
        if r.length == 0 { return [] }
        return ranges.indices.filter { NSIntersectionRange(ranges[$0], r).length > 0 }
    }

    private var selectedRun: [WordToken] { selectedTokenIndices.map { tokens[$0] } }

    private func tokenIndex(near location: Int) -> Int? {
        guard !ranges.isEmpty else { return nil }
        if let i = ranges.firstIndex(where: { NSLocationInRange(location, $0) }) { return i }
        return ranges.firstIndex { $0.location >= location } ?? ranges.count - 1
    }

    private func select(_ a: Int, _ b: Int, seek: Bool) {
        guard !tokens.isEmpty else { return }
        let lo = max(0, min(a, b)), hi = min(tokens.count - 1, max(a, b))
        anchor = a; focus = b
        programmatic = true
        setSelectedRange(NSUnionRange(ranges[lo], ranges[hi]))
        programmatic = false
        scrollRangeToVisible(ranges[min(max(0, b), tokens.count - 1)])
        if seek { onSeek(tokens[min(max(0, b), tokens.count - 1)]) }
        NSAccessibility.post(element: self, notification: .selectedTextChanged)
    }

    /// Mouse selections grow to whole words.
    override func selectionRange(forProposedRange proposed: NSRange, granularity: NSSelectionGranularity) -> NSRange {
        guard !ranges.isEmpty else { return super.selectionRange(forProposedRange: proposed, granularity: granularity) }
        let first = ranges.firstIndex { NSMaxRange($0) > proposed.location } ?? ranges.count - 1
        let lastEdge = max(proposed.location, NSMaxRange(proposed) - 1)
        let last = ranges.lastIndex { $0.location <= lastEdge } ?? first
        let lo = min(first, last), hi = max(first, last)
        return NSUnionRange(ranges[lo], ranges[hi])
    }

    override func setSelectedRanges(_ list: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(list, affinity: affinity, stillSelecting: stillSelecting)
        guard !programmatic, !stillSelecting, let picked = selectedTokenIndices.first else { return }
        anchor = picked
        focus = selectedTokenIndices.last ?? picked
        onSeek(tokens[picked])
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            let point = convert(event.locationInWindow, from: nil)
            let index = characterIndexForInsertion(at: point)
            if let i = tokenIndex(near: index), tokens[i].kind != .pause {
                select(i, i, seek: true)
                respell(i)
                return
            }
        }
        super.mouseDown(with: event)
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let shift = mods == .shift
        let plain = mods.isEmpty
        switch event.keyCode {
        case 123 where plain || shift: move(-1, extend: shift)          // ←
        case 124 where plain || shift: move(1, extend: shift)           // →
        case 51 where plain, 117 where plain: deleteOrRestore()         // ⌫ ⌦
        case 36 where plain, 76 where plain:                            // Return
            if let i = selectedTokenIndices.first ?? (tokens.isEmpty ? nil : 0) { onPlay(tokens[i]) }
        case 36 where mods == .option:                                  // ⌥Return
            if let i = selectedTokenIndices.first { respell(i) }
        case 49 where plain: onTogglePlay()                             // Space
        case 53: programmatic = true; setSelectedRange(NSRange(location: 0, length: 0)); programmatic = false  // Esc
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "j" where plain: onShuttle(-1)
            case "k" where plain: onShuttle(0)
            case "l" where plain: onShuttle(1)
            default: super.keyDown(with: event)
            }
        }
    }

    private func move(_ by: Int, extend: Bool) {
        guard !tokens.isEmpty else { return }
        let selected = selectedTokenIndices
        if selected.isEmpty {
            let start = current ?? (by > 0 ? 0 : tokens.count - 1)
            select(start, start, seek: true)
            return
        }
        if extend {
            let next = max(0, min(tokens.count - 1, focus + by))
            select(anchor, next, seek: true)
        } else {
            let edge = by > 0 ? (selected.last ?? focus) : (selected.first ?? focus)
            let next = selected.count > 1 ? edge : max(0, min(tokens.count - 1, edge + by))
            select(next, next, seek: true)
        }
    }

    /// ⌫ cuts the selection; on crossed-out words alone, it brings them back.
    func deleteOrRestore() {
        let run = selectedRun
        guard !run.isEmpty else { NSSound.beep(); return }
        if run.allSatisfy({ $0.kind == .cut }) { onRestore(run) } else { onCut(run) }
    }

    @objc func cutWords(_ sender: Any?) { onCut(selectedRun) }
    @objc func restoreWords(_ sender: Any?) { onRestore(selectedRun) }
    @objc func playFromSelection(_ sender: Any?) { if let t = selectedRun.first { onPlay(t) } }
    @objc func respellSelection(_ sender: Any?) { if let i = selectedTokenIndices.first { respell(i) } }
    @objc func toggleEmphasis(_ sender: Any?) {
        let words = selectedRun.filter { $0.kind == .word }
        guard !words.isEmpty else { return }
        onEmphasize(words, !words.allSatisfy(isEmphasized))
    }

    override func selectAll(_ sender: Any?) {
        guard !tokens.isEmpty else { return }
        select(0, tokens.count - 1, seek: false)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if let i = tokenIndex(near: characterIndexForInsertion(at: point)), !selectedTokenIndices.contains(i) { select(i, i, seek: true) }
        let run = selectedRun
        let menu = NSMenu()
        let cut = menu.addItem(withTitle: run.count > 1 ? "Cut \(run.filter { $0.kind != .cut }.count) Words" : "Cut", action: #selector(cutWords(_:)), keyEquivalent: "\u{8}")
        cut.keyEquivalentModifierMask = []
        cut.isEnabled = run.contains { $0.kind != .cut }
        let restore = menu.addItem(withTitle: "Restore", action: #selector(restoreWords(_:)), keyEquivalent: "")
        restore.isEnabled = run.contains { $0.kind == .cut && $0.main }
        menu.addItem(withTitle: "Play from Here", action: #selector(playFromSelection(_:)), keyEquivalent: "\r").keyEquivalentModifierMask = []
        let spell = menu.addItem(withTitle: "Edit Spelling…", action: #selector(respellSelection(_:)), keyEquivalent: "")
        spell.isEnabled = run.count == 1 && run[0].kind != .pause
        let words = run.filter { $0.kind == .word }
        let emphasized = !words.isEmpty && words.allSatisfy(isEmphasized)
        let emphasis = menu.addItem(withTitle: emphasized ? "Don't Emphasize in Captions" : "Emphasize in Captions",
                                    action: #selector(toggleEmphasis(_:)), keyEquivalent: "")
        emphasis.isEnabled = !words.isEmpty
        menu.addItem(.separator())
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "c")
        for item in menu.items { item.target = self }
        return menu
    }

    // MARK: VoiceOver

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [
            NSAccessibilityCustomAction(name: "Cut selected words") { [weak self] in self?.onCut(self?.selectedRun ?? []); return true },
            NSAccessibilityCustomAction(name: "Restore selected words") { [weak self] in self?.onRestore(self?.selectedRun ?? []); return true },
            NSAccessibilityCustomAction(name: "Play from selection") { [weak self] in
                guard let t = self?.selectedRun.first else { return false }
                self?.onPlay(t); return true
            },
            NSAccessibilityCustomAction(name: "Emphasize in captions") { [weak self] in
                guard let self else { return false }
                self.toggleEmphasis(nil); return true
            },
            NSAccessibilityCustomAction(name: "Edit spelling") { [weak self] in
                guard let i = self?.selectedTokenIndices.first else { return false }
                self?.respell(i); return true
            },
        ]
    }

    // MARK: Playhead

    /// Marks the word playing at `time`, and keeps it in view while playing.
    func highlight(at time: Double, follow: Bool) {
        guard let layout = layoutManager else { return }
        var found: Int?
        // Binary search on start among words; cut tokens have no time of their own.
        var lo = 0, hi = tokens.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if tokens[mid].start <= time { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        if let f = found {
            var i = f
            while i >= 0, tokens[i].kind != .word { i -= 1 }
            found = i >= 0 && time < tokens[i].end + 0.15 ? i : nil
        }
        guard found != current else { return }
        if let old = current, ranges.indices.contains(old) {
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: ranges[old])
        }
        current = found
        guard let now = found, ranges.indices.contains(now) else { return }
        let color = NSColor(Brand.live).withAlphaComponent(highContrast ? 0.5 : 0.32)
        layout.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: ranges[now])
        if follow { scrollRangeToVisible(ranges[now]) }
    }

    // MARK: Spelling

    private func respell(_ i: Int) {
        guard tokens.indices.contains(i), tokens[i].kind != .pause, let layout = layoutManager, let container = textContainer else { return }
        let token = tokens[i]
        let glyphs = layout.glyphRange(forCharacterRange: ranges[i], actualCharacterRange: nil)
        var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        let popover = NSPopover()
        popover.behavior = .transient
        let field = SpellingField(text: token.text) { [weak self, weak popover] value in
            popover?.close()
            guard let value else { return }
            self?.onRespell(token, value)
        }
        popover.contentViewController = NSHostingController(rootView: field)
        popover.show(relativeTo: rect, of: self, preferredEdge: .maxY)
    }
}

private struct SpellingField: View {
    @State var text: String
    let done: (String?) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Spelling").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            TextField("Word", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
                .focused($focused)
                .onSubmit { done(text) }
                .onExitCommand { done(nil) }
                .accessibilityLabel("Spelling")
            Text("Changes only the text, here and in captions.").font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(12)
        .onAppear { focused = true }
    }
}
