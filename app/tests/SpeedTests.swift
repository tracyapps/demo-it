import AppKit
import AVFoundation
import SwiftUI

// How long the editor keeps the main thread for each thing a person does, in a real editor window placed off screen.
// Build with DEMOIT_RELEASE=1. DEMOIT_PROJECT is a copy of a project, or "long" for a made-up 30-minute one, which
// needs DEMOIT_LONG, a folder for its recording. DEMOIT_ONLY picks some by name.

/// Adds up the time the main thread works between its waits.
@MainActor private final class Busy {
    private var counted = 0.0, worst = 0.0
    /// What's still going on counts too: a busy run loop doesn't wait in between.
    var total: Double { counted + (since.map { CACurrentMediaTime() - $0 } ?? 0) }
    var longest: Double { max(worst, since.map { CACurrentMediaTime() - $0 } ?? 0) }
    private var since: Double? = CACurrentMediaTime()
    private var observers: [CFRunLoopObserver] = []

    init() {
        observers = [
            CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, .min) { _, _ in MainActor.assumeIsolated { self.since = CACurrentMediaTime() } },
            CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { _, _ in MainActor.assumeIsolated { self.stop() } },
        ]
        observers.forEach { CFRunLoopAddObserver(CFRunLoopGetMain(), $0, .commonModes) }
    }
    private func stop() {
        guard let since else { return }
        let t = CACurrentMediaTime() - since
        counted += t; worst = max(worst, t)
        self.since = nil
    }
    func reset() { counted = 0; worst = 0; since = CACurrentMediaTime() }
}

private final class OffWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}

private func ms(_ s: Double) -> String { String(format: "%7.1f", s * 1000) }
private func cpu() -> Double {
    var u = rusage(); getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
}
private func memory() -> Double {
    var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return Double(info.phys_footprint) / 1_048_576
}

/// 30 minutes in 320 pieces, each with its camera piece, captions and a transcript.
@MainActor private func longProject() throws -> Edit {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DEMOIT_LONG"]!)
    let screen = folder.appendingPathComponent("Clip 01.mov"), camera = folder.appendingPathComponent("Clip 01 Camera.mov")
    var e = Edit()
    e.name = "Long"
    e.canvas = VideoShape(width: 2560, height: 1662)
    let piece = 169, gap = 21, n = 320
    for i in 0..<n {
        let clip = Clip(file: screen, first: i * (piece + gap), end: i * (piece + gap) + piece)
        e.clips.append(clip)
        var cam = LayerClip(file: camera, first: clip.first, end: clip.end, start: i * piece)
        cam.box = CGRect(x: 0, y: 0.75, width: 0.14, height: 0.25)
        cam.linkedClip = clip.id
        e.layers.append(cam)
    }
    if SourceTranscript.load(for: screen) == nil {
        let some = ["now", "open", "the", "settings", "and", "pick", "a", "new", "color", "for", "it."]
        let words = (0..<5400).map { (i: Int) -> TranscriptWord in
            let a = Double(i) * 0.375, b = a + 0.3
            return TranscriptWord(text: some[i % some.count], start: a, end: b, heardStart: a, heardEnd: b)
        }
        SourceTranscript(locale: "en-US", track: 0, duration: 2030, words: words).save(for: screen)
    }
    return e
}

@MainActor let speedTests: [(String, () async throws -> Void)] = [
    ("measure speed", {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["DEMOIT_PROJECT"] else { return }
        let only = env["DEMOIT_ONLY"]
        let long = path == "long" ? try longProject() : nil
        let busy = Busy()
        print("    memory at start \(Int(memory())) MB")
        print("    ms on the main thread, each time               middle   slowest  one stall")

        /// One thing done `n` times. The cost is everything the main thread does until it's quiet, before the preview is rebuilt.
        @MainActor func each(_ name: String, _ n: Int = 20, wait: Int = 70, _ body: @MainActor (Int) -> Void) async {
            guard only.map({ name.contains($0) }) ?? true else { return }
            var costs: [Double] = [], stall = 0.0
            await settle(400)
            for i in 0..<n {
                await Task.yield()
                busy.reset()
                body(i)
                // Until it's been quiet for a moment, without counting the preview's rebuild, which waits 120 ms.
                var before = -1.0, begun = CACurrentMediaTime()
                repeat { before = busy.total; await settle(wait > 100 ? 100 : 20) } while busy.total - before > 0.001 && CACurrentMediaTime() - begun < 4
                costs.append(busy.total); stall = max(stall, busy.longest)
                if wait > 100 { await settle(wait) }
                begun = 0
            }
            costs.sort()
            print("    \(name.padding(toLength: 44, withPad: " ", startingAt: 0))\(ms(costs[costs.count / 2]))   \(ms(costs.last!))   \(ms(stall))")
        }

        // Opening, up to a quiet window.
        let m = EditorModel()
        busy.reset()
        var t = CACurrentMediaTime()
        let edit = try long ?? JSONDecoder().decode(Edit.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        m.viewMode = .timeline
        m.layout = .edit
        m.edit = edit
        let w = OffWindow(contentRect: CGRect(x: -9000, y: -9000, width: 1440, height: 900), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: EditorView(model: m))
        host.sceneBridgingOptions = .all
        w.contentView = host
        w.setFrame(CGRect(x: -9000, y: -9000, width: 1440, height: 900), display: true)
        w.orderFrontRegardless()
        await settle(20)
        print("    open: first picture of the window after       \(ms(CACurrentMediaTime() - t))")
        while m.player.currentItem?.status != .readyToPlay { await settle(5) }
        print("    open: preview ready after                     \(ms(CACurrentMediaTime() - t))")
        await settle(3000)
        print("    open: main thread in the first 3 s            \(ms(busy.total))   longest \(ms(busy.longest))")
        await m.transcripts.measured()
        if m.edit.captions.isEmpty { m.buildCaptions(); await settle(1500) }
        print("    \(m.edit.clips.count) clips, \(m.edit.layers.count) overlays, \(m.edit.captions.count) captions, \(m.edit.count / 1800) min")
        m.fit()
        m.pixelsPerFrame *= 4
        await settle(500)

        let middle = m.edit.clips.count / 2, at = m.edit.start(of: middle)
        await each("move the playhead", env["DEMOIT_N"].flatMap(Int.init) ?? 40) { m.seek(at + $0 * 7) }
        m.scrubbing = false

        // Playing.
        if only.map({ "play".contains($0) }) ?? true {
            m.seek(at); await settle(2000)
            busy.reset(); t = CACurrentMediaTime()
            let from = m.frame, c = cpu()
            m.togglePlay()
            while m.frame <= from, CACurrentMediaTime() - t < 5 { await settle(1) }
            print("    play: first frame moves after                 \(ms(CACurrentMediaTime() - t))")
            busy.reset(); t = CACurrentMediaTime()
            await settle(5000)
            let s = CACurrentMediaTime() - t
            print("    play: main thread busy \(Int(busy.total / s * 100))%, longest \(ms(busy.longest)) ms, all threads \(Int((cpu() - c) / s * 100))% of a core")
            m.togglePlay()
        }

        let id = m.edit.layers[middle].id, clip = m.edit.clips[middle].id
        m.setSelection(.clip(clip), extra: [])
        m.checkpoint()
        await each("trim a clip, dragging") { i in m.edit.clips[middle].end += i < 10 ? -1 : 1 }
        m.setSelection(.layer(id), extra: [])
        m.checkpoint()
        await each("drag an overlay along the timeline") { i in
            let l = m.edit.layers[middle]
            m.setRange(.layer(id), first: l.start + (i < 10 ? 1 : -1), end: l.stop + (i < 10 ? 1 : -1))
        }
        let box = m.edit.layers[middle].box
        m.checkpoint()
        await each("drag an overlay in the preview") { i in m.edit.layers[middle].box = box.offsetBy(dx: Double(i < 10 ? i : 19 - i) * 0.002, dy: 0) }
        m.checkpoint()
        await each("move a slider") { i in m.edit.layers[middle].cornerRadius = Double(i) }
        await each("select another item") { i in m.setSelection(i % 2 == 0 ? .clip(clip) : .layer(id), extra: []) }
        await each("undo and redo", 10, wait: 100) { i in if i % 2 == 0 { m.undo() } else { m.redo() } }
        let ppf = m.pixelsPerFrame
        await each("zoom the timeline") { i in m.pixelsPerFrame *= i < 10 ? 1.1 : 1 / 1.1 }
        m.pixelsPerFrame = ppf
        func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(scrolls) }
        func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
        if let track = all(host).max(by: { ($0.documentView?.frame.width ?? 0) < ($1.documentView?.frame.width ?? 0) }) {
            await each("scroll the timeline") { i in track.contentView.scroll(to: CGPoint(x: Double(i) * 60, y: 0)); track.reflectScrolledClipView(track.contentView) }
        }
        if let c = m.edit.captions.dropFirst(m.edit.captions.count / 2).first {
            m.setSelection(.caption(c.id), extra: [])
            m.checkpoint()
            if only.map({ "choose a caption".contains($0) }) ?? true {
                // Its inspector has the presets, which play for a while.
                m.setSelection(.clip(clip), extra: []); await settle(800)
                busy.reset(); t = CACurrentMediaTime()
                m.setSelection(.caption(c.id), extra: [])
                await settle(4000)
                print("    choose a caption: main thread busy \(Int(busy.total / (CACurrentMediaTime() - t) * 100))% for 4 s, longest \(ms(busy.longest)) ms")
                await settle(3500)
            }
            await each("type in a caption") { i in m.setCaptionText(c.id, c.text + String(repeating: "a", count: i + 1)) }
        }

        // From a change to the preview showing it.
        if only.map({ "preview".contains($0) }) ?? true {
            var waits: [Double] = [], costs: [Double] = []
            for i in 0..<6 {
                await settle(1200)
                let old = m.player.currentItem
                busy.reset(); t = CACurrentMediaTime()
                m.change { $0.layers[middle].cornerRadius = Double(20 + i) }
                while m.player.currentItem === old || m.player.currentItem?.status != .readyToPlay { await settle(3) }
                waits.append(CACurrentMediaTime() - t)
                await settle(300)
                costs.append(busy.longest)
            }
            print("    preview shows a change after                  \(ms(waits.sorted()[3]))   longest stall \(ms(costs.max()!))")
        }

        // Not a caption: its presets would play again each time, and be counted.
        m.setSelection(.clip(clip), extra: [])
        await each("show another layout", 6, wait: 500) { i in m.layout = i % 2 == 0 ? .transcript : .edit }
        m.layout = .transcript
        await settle(800)
        if let text = find(TranscriptTextView.self, in: host) {
            w.makeFirstResponder(text)
            let n = text.string.utf16.count
            await each("select in the transcript") { i in text.setSelectedRange(NSRange(location: n / 2 + i * 30, length: 24)) }
            await each("scroll the transcript") { i in text.scrollRangeToVisible(NSRange(location: n / 24 * (i + 1), length: 0)) }
            await each("move the playhead, transcript showing") { m.seek(at + $0 * 7) }
            m.checkpoint()
            await each("trim a clip, transcript showing") { i in m.edit.clips[middle].end += i < 10 ? -1 : 1 }
        }
        m.layout = .edit
        await each("switch to Storyboard and back", 6, wait: 700) { i in m.viewMode = i % 2 == 0 ? .storyboard : .timeline }
        await each("switch to Steps and back", 6, wait: 700) { i in m.viewMode = i % 2 == 0 ? .steps : .timeline }

        if let only, "doing nothing".contains(only) {
            // With nothing selected, with a caption, and with an overlay.
            for (name, item) in [("nothing", nil), ("a caption", m.edit.captions.first.map { .caption($0.id) }), ("an overlay", .layer(id))] as [(String, EditorModel.Selection?)] {
                m.setSelection(item, extra: [])
                await settle(9000)
                let c = cpu(); t = CACurrentMediaTime()
                await settle(5000)
                print("    doing nothing, \(name) selected: \(String(format: "%.1f", (cpu() - c) / (CACurrentMediaTime() - t) * 100))% of a core")
            }
        }
        if only == nil {
            await each("save the project file", 5) { _ in _ = try? EditorModel.encoded(m.edit) }
            await settle(3000)
            let c = cpu(); t = CACurrentMediaTime()
            await settle(5000)
            print("    doing nothing: \(String(format: "%.1f", (cpu() - c) / (CACurrentMediaTime() - t) * 100))% of a core")
            print("    memory now \(Int(memory())) MB")
        }
        if let minutes = env["DEMOIT_MINUTES"].flatMap(Double.init) {
            let end = CACurrentMediaTime() + minutes * 60
            var i = 0
            while CACurrentMediaTime() < end {
                m.seek((at + i * 997) % m.edit.count); m.player.play()
                await settle(4000)
                m.player.pause()
                m.change { $0.layers[middle].cornerRadius = Double(i % 40) }
                await settle(1000)
                i += 1
                if i % 24 == 0 { print("    memory after \(i * 5 / 60) min \(Int(memory())) MB") }
            }
        }
    }),
]
