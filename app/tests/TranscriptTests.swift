import AppKit
import SwiftUI

/// A window that takes real mouse and key events without being on screen.
final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

@MainActor func window<V: View>(_ view: V, _ size: CGSize, dark: Bool = false) -> KeyWindow {
    let w = KeyWindow(contentRect: CGRect(origin: CGPoint(x: -5000, y: -5000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    w.orderFrontRegardless()
    return w
}

@MainActor func settle(_ ms: Int = 250) async { try? await Task.sleep(for: .milliseconds(ms)) }

@MainActor func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
    guard let view else { return nil }
    if let v = view as? T { return v }
    for s in view.subviews { if let v = find(type, in: s) { return v } }
    return nil
}

@MainActor private struct Driver {
    let model: EditorModel, window: KeyWindow, text: TranscriptTextView

    init() async throws {
        model = try await Fixture.shared().model()
        window = DemoItTests.window(TranscriptPanel(model: model), CGSize(width: 340, height: 560))
        await settle(400)
        text = find(TranscriptTextView.self, in: window.contentView)!
        window.makeFirstResponder(text)
    }

    func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = [], _ c: String = "") async {
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!)
        await settle()
    }

    /// The middle of some text in the transcript, in the window.
    func place(_ s: String) -> CGPoint {
        let r = (text.string as NSString).range(of: s)
        guard r.location != NSNotFound, let layout = text.layoutManager, let box = text.textContainer else { check(false, "no “\(s)” in the transcript"); return .zero }
        let g = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: box)
        return text.convert(CGPoint(x: g.midX + text.textContainerOrigin.x + 0.3, y: g.midY + text.textContainerOrigin.y + 0.3), to: nil)
    }

    func click(_ s: String, count: Int = 1, mods: NSEvent.ModifierFlags = []) async {
        let p = place(s)
        for n in 1...count {
            func event(_ t: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: p, modifierFlags: mods, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1)!
            }
            NSApp.postEvent(event(.leftMouseUp), atStart: false)
            // Straight to the view: a window drops the first click while its app is in the background.
            text.mouseDown(with: event(.leftMouseDown))
        }
        await settle()
    }

    var selected: String { (text.string as NSString).substring(with: text.selectedRange()) }
}

@MainActor let transcriptTests: [(String, () async throws -> Void)] = [
    ("transcript: select, cut, bring back", {
        let d = try await Driver(), m = d.model
        let whole = m.edit.count
        await d.click("think")
        check(d.selected == "think", "a click selects a word: “\(d.selected)”")
        check(abs(m.frame - Int(2.88 * 30)) <= 1, "and moves the playhead: \(m.frame)")
        await d.click("safe", mods: .shift)
        check(d.selected.hasPrefix("think") && d.selected.hasSuffix("safe"), "shift extends: “\(d.selected)”")
        // What a drag from inside one word to inside another takes in.
        let all = d.text.string as NSString, from = all.range(of: "half").location + 2, to = all.range(of: "umm").location + 1
        check(all.substring(with: d.text.selectionRange(forProposedRange: NSRange(location: from, length: to - from), granularity: .selectByCharacter)) == "half fish umm", "a drag takes whole words")
        await d.click("hat", count: 2)
        check(d.selected == "hat", "a double-click selects: “\(d.selected)”")
        await d.key(51)
        check(m.edit.madeCuts.count == 1 && m.edit.count < whole, "⌫ cuts")
        check(d.text.string.contains("hat ↩\u{FE0E}"), "a way back beside it")
        await d.click("↩\u{FE0E}")
        check(m.edit.madeCuts.isEmpty && m.edit.count == whole, "one click restores")
        m.undo(); await settle()
        check(m.edit.madeCuts.count == 1, "undo works on it")
        m.undo(); await settle()
        check(m.edit.madeCuts.isEmpty && m.edit.count == whole, "and again")
    }),
    ("transcript: adjusting a cut", {
        let d = try await Driver(), m = d.model
        let tokens = m.transcriptTokens(pause: 0.7, cut: false)
        m.rippleCut(tokens.filter { $0.kind == .pause || $0.filler }.compactMap { m.plan([$0], in: tokens)?.range }, what: "test", auto: true)
        await settle()
        check(d.text.string.filter { $0 == "│" }.count == 3 && d.text.string.filter { $0 == "↩\u{FE0E}" }.count == 2, d.text.string)
        await d.click("first")
        await d.key(124, .option)
        let cuts = m.edit.madeCuts
        check(m.pickedCut == cuts[0].id, "⌥→ goes to the first cut")
        await d.key(124, .option)
        check(m.pickedCut == cuts[1].id, "and the next, a pause")
        let before = m.edit
        await d.key(33)
        check(m.edit.madeCuts[1].first == cuts[1].first - 1 && m.pickedCut == cuts[1].id, "[ starts it a frame earlier")
        await d.key(30); await d.key(30)
        check(m.edit.madeCuts[1].first == cuts[1].first + 1, "] later")
        await d.key(33, .shift); await d.key(30, .shift); await d.key(30, .shift)
        check(m.edit.madeCuts[1].end == cuts[1].end + 1, "⇧] ends it later")
        checkSync(m.edit)
        for _ in 0..<6 { m.undo() }
        await settle()
        check(m.edit.clips.map(\.end) == before.clips.map(\.end), "each press is one undo")
        await d.key(124, .option); await d.key(123, .option)
        await d.key(51)
        check(m.edit.madeCuts.count == cuts.count - 1, "⌫ restores a cut pause: \(m.edit.madeCuts.count)")
        await d.key(36)
        await d.click("│")
        check(m.pickedCut != nil, "a click picks a cut")
        await d.click("half")
        check(m.pickedCut == nil, "and another word lets go")
        check(d.text.accessibilityCustomActions()?.contains { $0.name == "Next cut" } == true, "VoiceOver actions")
    }),
    ("transcript: listening", {
        let d = try await Driver(), m = d.model
        await d.click("this"); await d.key(51)
        await d.key(123, .option); await d.key(124, .option)
        let at = m.edit.madeCuts[0].at
        m.pickedCut = m.edit.madeCuts[0].id
        m.listen(around: at)
        await settle(900)
        check(m.player.rate != 0, "plays")
        check(m.frame >= at - 31 && m.frame < at + 31, "near the cut: \(m.frame), cut at \(at)")
        await settle(2200)
        check(m.player.rate == 0 && abs(m.frame - at) <= 1, "stops, back at the cut: \(m.frame)")
    }),
]
