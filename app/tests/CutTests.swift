import Foundation

@MainActor let cutTests: [(String, () async throws -> Void)] = [
    ("cuts: whole words stay", {
        let f = try Fixture.shared(), m = try await f.model()
        let tokens = m.transcriptTokens(pause: 0.7, cut: false)
        let picked = tokens.filter { $0.kind == .pause || $0.filler }
        check(picked.count == 5, "3 pauses and 2 fillers, got \(picked.count)")
        var old = m.edit
        for r in EditorModel.merge(picked.compactMap { TranscriptLayout.cutRange([$0], in: tokens) }).reversed() { old.rippleDelete(r.0, r.1) }
        check(f.lost(old).count >= 3, "the reported times alone clip words here: \(f.lost(old))")
        let plans = picked.compactMap { m.plan([$0], in: tokens) }
        check(plans.count == 5 && !plans.contains(where: \.joined), "\(plans)")
        let whole = m.edit.count
        m.rippleCut(plans.map(\.range), what: "test", auto: true)
        check(m.edit.madeCuts.count == 5, "\(m.edit.madeCuts.count) cuts")
        check(f.lost(m.edit).isEmpty, "nothing lost: \(f.lost(m.edit))")
        // The fillers are gone, and most of each pause.
        for w in f.truth where w.text == "umm" {
            let left = m.edit.clips.reduce(0.0) { $0 + max(0, min(Double($1.end) / 30, w.end) - max(Double($1.first) / 30, w.start)) }
            check(left < 0.04, "\(left) s of an um left")
        }
        check(whole - m.edit.count > 75, "\(whole - m.edit.count) frames removed")
        check(m.clippedCuts().isEmpty, "\(m.clippedCuts().count) reported as clipped")
    }),
    ("cuts: fixing old ones", {
        let f = try Fixture.shared(), m = try await f.model()
        let tokens = m.transcriptTokens(pause: 0.7, cut: false)
        m.rippleCut(tokens.filter { $0.kind == .pause || $0.filler }.compactMap { TranscriptLayout.cutRange([$0], in: tokens) }, what: "old way", auto: true)
        let before = m.edit, lost = f.lost(before)
        check(lost.count >= 3, "\(lost)")
        let found = m.clippedCuts()
        check(!found.isEmpty, "finds them")
        m.fixCuts(found)
        check(f.lost(m.edit).isEmpty, "all given back: \(f.lost(m.edit))")
        check(m.edit.madeCuts.count == before.madeCuts.count, "still \(before.madeCuts.count) cuts")
        checkSync(m.edit)
        m.undo()
        check(m.edit.count == before.count && m.edit.clips.map(\.first) == before.clips.map(\.first), "one undo puts it back")
    }),
    ("cuts: a filler run into the next word", {
        // 40 dB of sound from 1.0 to 2.0 with no break: "um" up to 1.4, a word after it.
        var over = [Float](repeating: 0, count: 800)
        for i in 100..<160 { over[i] = 40 }
        for i in 200..<400 { over[i] = 42 }
        let p = CutPlanner(map: SoundMap(over: over, quiet: 12))
        func w(_ a: Double, _ b: Double) -> TranscriptWord { TranscriptWord(text: "", start: a, end: b, heardStart: a, heardEnd: b) }
        let e = p.edges(before: w(0.5, 0.75), cut: [w(1.05, 1.4)], after: w(1.4, 1.95))
        check(e.joinedAfter && !e.joinedBefore, "\(e)")
        // A pause before a word with sound stuck to its front leaves that sound.
        let q = p.edges(before: w(0.5, 0.75), cut: [], after: w(1.7, 1.95))
        check(q.nextStart <= 1.001 && q.joinedAfter, "\(q)")
        let r = CutPlanner.frames(q, pause: true, hasBefore: true, hasAfter: true)
        check(Double(r.1) / 30 <= 1.0 && Double(r.0) / 30 >= 0.8, "\(r)")
        // A clear dip in the sound is a break.
        for i in 276..<284 { over[i] = 20 }
        let d = CutPlanner(map: SoundMap(over: over, quiet: 12)).edges(before: w(0.5, 0.75), cut: [w(1.05, 1.4)], after: w(1.4, 1.95))
        check(!d.joined && abs(d.cutTo - 1.4) < 0.03, "\(d)")
    }),
    ("cuts: a sound cut on purpose isn't a clipped word", {
        let f = try Fixture.shared()
        // Without its word, an "umm" is only a measured sound. A copy, so it can have a transcript of its own.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("demo-it-test-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let screen = folder.appendingPathComponent("Clip 01.mov")
        try FileManager.default.copyItem(at: f.screen, to: screen)
        let um = f.truth.first { $0.text == "umm" }!
        var t = f.transcript
        t.words.removeAll { $0.text == "umm" }
        t.sounds = [[um.start, um.end]]
        t.save(for: screen)
        let m = EditorModel()
        m.edit.clips = [Clip(file: screen, first: 0, end: Int(t.duration * Double(frameRate)))]
        for _ in 0..<200 where m.transcripts.transcript(for: screen) == nil { try await Task.sleep(for: .milliseconds(20)) }
        await m.transcripts.measured()
        let place = TranscriptLayout.placements(m.edit).first { $0.main }!
        let p = TranscriptLayout.plan(sound: (um.start, um.end), in: place, words: t.words, map: m.transcripts.maps[screen]!)!
        m.rippleCut([p.range], what: "test", auto: true)
        check(m.edit.madeCuts.count == 1 && f.lost(m.edit).isEmpty, "cut whole")
        check(m.clippedCuts().isEmpty, "not offered for repair")
    }),
]
