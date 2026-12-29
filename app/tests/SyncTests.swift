import Foundation

/// The camera shows the same moment as the screen all through, and every frame of it is covered once.
@MainActor func checkSync(_ e: Edit, line: Int = #line) {
    var start = 0
    for c in e.clips {
        for f in [0, c.count - 1] {
            let here = e.layers.filter { $0.start <= start + f && $0.stop > start + f }
            check(here.count == 1 && here[0].first + start + f - here[0].start == c.first + f, "camera out of step at \(start + f)", line: line)
        }
        start += c.count
    }
}

/// What an edit shows, without ids.
@MainActor private func shape(_ e: Edit) -> String {
    "\(e.clips.map { [$0.first, $0.end] }) \(e.layers.map { [$0.first, $0.end, $0.start] }) \(e.sounds.map { [$0.first, $0.end, $0.start] }) \(e.captions.map { [$0.first, $0.end] }) \(e.zooms.map { [$0.first, $0.end] }) \(e.chapters.map { [$0.start, $0.still ?? -1] })"
}

@MainActor private func full(_ f: Fixture) -> Edit {
    var e = f.edit()
    e.sounds = [SoundClip(file: f.screen, first: 0, end: e.count, start: 0, sourceFrames: e.count)]
    e.captions = [CaptionItem(first: 10, end: 60, text: "a"), CaptionItem(first: 90, end: 200, text: "b")]
    e.zooms = [Zoom(first: 50, end: 240, box: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))]
    var step = Chapter(start: 140, title: "Step", color: 0); step.still = 20
    e.chapters = [Chapter(start: 0, title: "Start", color: 0), step]
    return e
}

@MainActor let syncTests: [(String, () async throws -> Void)] = [
    ("sync: cut and give back", {
        let whole = full(try Fixture.shared())
        for (a, b) in [(70, 85), (100, 130), (55, 58), (145, 155), (5, 9), (250, 300)] {
            var e = whole
            e.rippleDelete(a, b)
            checkSync(e)
            let cut = e.madeCuts[0]
            // An edge at a time, both ways.
            var n = e
            n.adjustCut(after: cut.id, tail: 1, head: 0); checkSync(n)
            check(n.count == e.count + 1 && n.clips[0].end == a + 1, "tail \(a)")
            n.adjustCut(after: cut.id, tail: -1, head: 0); checkSync(n)
            check(shape(n) == shape(e), "tail there and back \(a)\n\(shape(n))\n\(shape(e))")
            n.adjustCut(after: cut.id, tail: 0, head: 1); checkSync(n)
            check(n.clips[1].first == b - 1, "head \(a)")
            n.adjustCut(after: cut.id, tail: 0, head: -1); checkSync(n)
            check(shape(n) == shape(e), "head there and back \(a)\n\(shape(n))\n\(shape(e))")
            // All of it.
            e.adjustCut(after: cut.id, tail: b - a, head: 0)
            check(e.clips.count == 1 && e.layers.count == 1 && e.sounds.count == 1, "one clip again \(a)")
            check(shape(e) == shape(whole), "as it was \(a)\n\(shape(e))\n\(shape(whole))")
        }
    }),
    ("sync: many cuts at random", {
        var seed: UInt64 = 42
        func random(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        for _ in 0..<150 {
            var e = try Fixture.shared().edit()
            let total = e.count
            for _ in 0..<6 { let a = 1 + random(e.count - 40); e.rippleDelete(a, a + 1 + random(30)) }
            for _ in 0..<8 {
                guard let c = e.madeCuts.isEmpty ? nil : e.madeCuts[random(e.madeCuts.count)] else { break }
                e.adjustCut(after: c.id, tail: random(9) - 4, head: random(9) - 4)
                checkSync(e)
            }
            for c in e.madeCuts.reversed() { e.adjustCut(after: c.id, tail: c.removed, head: 0) }
            check(e.clips.count == 1 && e.layers.count == 1 && e.count == total, "whole again: \(e.clips.count) clips, \(e.layers.count) overlays, \(e.count) of \(total)")
        }
    }),
    // The quick ways to find what's at the playhead give what the plain ones do.
    ("sync: what's at the playhead", {
        let m = try await Fixture.shared().model()
        var seed: UInt64 = 7
        func random(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        for _ in 0..<40 {
            m.change { edit in
                for i in edit.layers.indices {
                    edit.layers[i].start = random(edit.mainCount + 60)
                    edit.layers[i].row = random(3)
                }
                if let l = edit.layers.first, edit.layers.count < 9 { var c = l; c.id = UUID(); c.linkedClip = nil; edit.layers.append(c) }
                if edit.clips.count < 9 { let a = 1 + random(edit.mainCount - 20); edit.rippleDelete(a, a + 3) }
            }
            let e = m.edit
            let main = e.clips.reduce(0) { $0 + $1.count }
            check(e.count == max(main, e.layers.map(\.stop).max() ?? 0, e.sounds.map(\.stop).max() ?? 0), "length")
            check(e.clips.indices.allSatisfy { i in e.start(of: i) == e.clips.prefix(i).reduce(0) { $0 + $1.count } && e.starts[i] == e.start(of: i) }, "starts")
            for f in [0, e.count / 3, main - 1, main, e.count - 1, e.count] {
                m.frame = f
                let now = min(m.frame, max(0, e.count - 1))
                let here = LayerClip.drawOrder(e.layers).filter { $0.start <= now && now < $0.stop }.reversed().map(\.id)
                check(m.overlaysHere.map(\.id) == here, "overlays at \(f): \(here.count)")
                check(m.mainClipHere == e.clips.indices.first { e.start(of: $0) <= now && now < e.start(of: $0) + e.clips[$0].count }, "clip at \(f)")
            }
        }
    }),
    ("sync: restoring words", {
        let f = try Fixture.shared(), m = try await f.model()
        let whole = m.edit.count
        var tokens = m.transcriptTokens(pause: .infinity)
        m.cutWords(Array(tokens[4...6]), in: tokens)
        checkSync(m.edit)
        tokens = m.transcriptTokens(pause: .infinity)
        let cut = tokens.filter { $0.kind == .cut }
        check(cut.map(\.index) == [4, 5, 6], "\(cut.map(\.index))")
        m.restoreWords([cut[1]])
        checkSync(m.edit)
        check(m.transcriptTokens(pause: .infinity).filter { $0.kind == .cut }.map(\.index) == [4, 6], "only the middle one is back")
        check(f.lost(m.edit).isEmpty, "whole words: \(f.lost(m.edit))")
        m.restoreWords(m.transcriptTokens(pause: .infinity).filter { $0.kind == .cut })
        check(m.edit.count == whole && m.edit.clips.count == 1 && m.edit.layers.count == 1, "\(m.edit.count) of \(whole), \(m.edit.clips.count) clips, \(m.edit.layers.count) overlays")
    }),
]
