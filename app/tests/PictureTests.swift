import AppKit
import SwiftUI

/// Draws the new controls, light and dark, twice the size. Saved where DEMOIT_PICTURES says, or not at all.
@MainActor private func picture<V: View>(_ name: String, _ size: CGSize, wait: Int = 700, _ view: V, then: (KeyWindow) async -> Void = { _ in }) async throws {
    for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let w = window(view.environment(\.colorScheme, dark ? .dark : .light).background(Color(nsColor: .windowBackgroundColor)), size, dark: dark)
        await settle(wait)
        await then(w)
        let host = w.contentView!
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        w.effectiveAppearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: rep) }
        var seen = Set<UInt32>()
        for y in stride(from: 0, to: rep.pixelsHigh, by: 9) { for x in stride(from: 0, to: rep.pixelsWide, by: 9) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            seen.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
        } }
        check(seen.count > 8, "\(name) drew something: \(seen.count) colors")
        if let folder = ProcessInfo.processInfo.environment["DEMOIT_PICTURES"] {
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(dark ? "dark" : "light").png"))
        }
        w.orderOut(nil)
    }
}

@MainActor private func tidied() async throws -> EditorModel {
    let m = try await Fixture.shared().model(), tokens = m.transcriptTokens(pause: 0.7, cut: false)
    m.rippleCut(tokens.filter { $0.kind == .pause || $0.filler }.compactMap { m.plan([$0], in: tokens)?.range }, what: "test", auto: true)
    return m
}

@MainActor let pictureTests: [(String, () async throws -> Void)] = [
    ("pictures: transcript", {
        let m = try await tidied()
        try await picture("transcript", CGSize(width: 340, height: 420), TranscriptPanel(model: m))
        try await picture("transcript-cut", CGSize(width: 340, height: 420), TranscriptPanel(model: m)) { w in
            // With the keyboard, as a person would: ⌥→ to the second cut.
            let text = find(TranscriptTextView.self, in: w.contentView)!
            w.makeFirstResponder(text)
            text.setSelectedRange(NSRange(location: 0, length: 0))
            m.pickedCut = nil
            for _ in 0..<2 {
                w.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                             characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124)!)
                await settle(300)
            }
            check(m.pickedCut == m.edit.madeCuts[1].id, "the second cut is picked")
        }
    }),
    ("pictures: fix clipped words", {
        let m = try await Fixture.shared().model(), tokens = m.transcriptTokens(pause: 0.7, cut: false)
        m.rippleCut(tokens.filter { $0.kind == .pause || $0.filler }.compactMap { TranscriptLayout.cutRange([$0], in: tokens) }, what: "old way", auto: true)
        try await picture("fix-clipped", CGSize(width: 440, height: 440), TranscriptReview(model: m, kind: .clipped, pause: .constant(0.7)))
    }),
    ("pictures: change all together", {
        let m = try await tidied()
        m.setSelection(.layer(m.edit.layers[1].id), extra: [])
        try await picture("together-inspector", CGSize(width: 300, height: 420), InspectorPanel(model: m))
        try await picture("together-on", CGSize(width: 460, height: 70), PreviewNotes(model: m))
        m.setTogether(false)
        m.change { $0.layers[1].cornerRadius = 40 }
        try await picture("together-apply", CGSize(width: 460, height: 70), PreviewNotes(model: m))
        try await picture("together-inspector-off", CGSize(width: 300, height: 420), InspectorPanel(model: m))
    }),
    ("pictures: export", {
        let run = ExportRun(), url = FileManager.default.temporaryDirectory.appendingPathComponent("Getting started.mp4")
        let size = CGSize(width: 440, height: 300)
        var finish = false
        // Made-up work at a steady speed, so the time left has time to show.
        run.start(name: url.lastPathComponent) { work in
            let units = (0..<40).map { _ in work.plan(.clips, cost: 1) }
            work.plan(.combine, cost: 10)
            for i in 0..<120 where !finish { work.set(units[i / 5], Double(i % 5 + 1) / 5); try await Task.sleep(for: .milliseconds(100)) }
            while !finish { try await Task.sleep(for: .milliseconds(50)) }
            return .init(url: url, size: 48_200_000, length: 367, took: 64, note: "Captions saved beside it: Getting started.srt")
        }
        await settle(11_000)
        check(run.left != nil, "says how long is left")
        try await picture("export-running", size, ExportSheet(run: run))
        try await picture("export-toolbar", CGSize(width: 140, height: 44), ExportButton(run: run))
        finish = true
        await run.wait()
        try await picture("export-done", size, ExportSheet(run: run))
        run.start(name: url.lastPathComponent) { work in
            try work.doing(work.plan(.overlays, cost: 1)) { throw EditorError.exportFailed("av_interleaved_write_frame(): No space left on device") }
            return .init(url: url, size: 0, length: 0, took: 0)
        }
        await run.wait()
        try await picture("export-failed", size, ExportSheet(run: run))
    }),
]
