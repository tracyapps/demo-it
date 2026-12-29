import AVFoundation

/// Measures a real project, given in DEMOIT_PROJECT (a copy, with its sources beside it). Prints counts only.
@MainActor let measureTests: [(String, () async throws -> Void)] = [
    ("measure cuts", {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["DEMOIT_PROJECT"], let out = env["DEMOIT_OUT"] else { print("    Set DEMOIT_PROJECT and DEMOIT_OUT."); return }
        let old = try JSONDecoder().decode(Edit.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let model = EditorModel()
        model.edit = old
        for _ in 0..<100 where Set(old.clips.map { $0.file.standardizedFileURL }).contains(where: { model.transcripts.transcripts[$0] == nil }) { try await Task.sleep(for: .milliseconds(50)) }
        let t0 = Date()
        await model.transcripts.measured()
        print("    measured \(model.transcripts.maps.count) sources in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        let fps = Double(frameRate)

        // Repair what's there.
        let all = model.clippedCuts(), found = all.filter { !$0.unsure }
        print("    \(all.count - found.count) more are flagged, unchecked: maybe an um run into the word")
        model.fixCuts(found)
        try JSONEncoder().encode(model.edit).write(to: URL(fileURLWithPath: out + "/repaired.json"))
        print("    repair: \(found.count) cuts, \(found.reduce(0) { $0 + $1.tail + $1.head }) frames back; left after: \(model.clippedCuts().count)")

        // Make the same cuts again from the uncut edit.
        var whole = old
        let cuts = old.madeCuts
        for c in cuts.reversed() { whole.adjustCut(after: c.id, tail: c.removed, head: 0) }
        print("    uncut: \(whole.clips.count) clips, \(whole.layers.count) overlays, \(whole.count) frames (was \(old.count) + \(cuts.reduce(0) { $0 + $1.removed }))")
        model.edit = whole
        let tokens = model.transcriptTokens(pause: 0.3, cut: false)
        var ranges: [(Int, Int)] = [], joined = 0
        for c in cuts {
            let clip = old.clips.first { $0.id == c.id }!
            let place = TranscriptLayout.placements(whole).first { $0.main && $0.file == clip.file.standardizedFileURL && $0.first <= c.first && $0.end >= c.end }!
            func inside(_ s: Double, _ e: Double) -> Bool { let m = (s + e) / 2 * fps; return m >= Double(c.first) && m < Double(c.end) }
            var mine: [PlannedCut] = [], left = 0
            for p in tokens where p.kind == .pause {
                let s = p.start * fps - Double(place.start) + Double(place.first), e = p.end * fps - Double(place.start) + Double(place.first)
                if s < Double(c.end), e > Double(c.first), (min(e, Double(c.end)) - max(s, Double(c.first))) > 0.5 * (e - s), let r = model.plan([p], in: tokens) { mine.append(r) }
            }
            let pauses = mine
            let words = tokens.filter { $0.kind == .word && $0.file == place.file && inside($0.sourceStart, $0.sourceEnd) }
            for w in words { if let p = model.plan([w], in: tokens) { if p.joined { left += 1 } else { mine.append(p) } } }
            let t = model.transcripts.transcript(for: place.file)!
            for s in t.sounds where inside(s[0], s[1]) {
                if let p = TranscriptLayout.plan(sound: (s[0], s[1]), in: place, words: t.words, map: model.transcripts.maps[place.file]!),
                   !pauses.contains(where: { $0.first <= p.first && $0.end >= p.end }) { if p.joined { left += 1 } else { mine.append(p) } }
            }
            joined += left
            ranges += mine.map(\.range)
        }
        model.rippleCut(ranges, what: "again", auto: true)
        let new = model.edit
        print("    again: \(new.madeCuts.count) cuts of \(cuts.count), \(joined) left alone because they run into a word, removed \(String(format: "%.1f", Double(new.madeCuts.reduce(0) { $0 + $1.removed }) / fps)) s; was \(String(format: "%.1f", Double(cuts.reduce(0) { $0 + $1.removed }) / fps)) s; found clipped by the app: \(model.clippedCuts().count)")
        try JSONEncoder().encode(new).write(to: URL(fileURLWithPath: out + "/again.json"))
        for c in model.clippedCuts() {
            let clip = new.clips.first { $0.id == c.cut.id }!, file = clip.file.standardizedFileURL
            let map = model.transcripts.maps[file]!, w = model.words(around: c.cut), t = model.transcripts.transcript(for: file)!
            let a = Double(c.cut.first) / fps, b = Double(c.cut.end) / fps
            func p(_ x: Double, _ y: Double) -> String { String(format: "%.0f", y > x ? map.peak(x, y) - map.quiet : -99) }
            print("      tail \(c.tail) head \(c.head) of \(c.cut.removed); words cut \(w.cut.count), sounds in it \(t.sounds.filter { $0[0] < b && $0[1] > a }.count), breaks \(map.breaks(at: a)) \(map.breaks(at: b)), over quiet: \(p(a, a + Double(c.tail) / fps)) \(p(b - Double(c.head) / fps, b)) dB")
        }
    }),
    // An independent check: the speech recognizer hears each version, and its words are compared with the transcript's
    // near every cut. Prints counts only.
    ("measure heard", {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["DEMOIT_PROJECT"], let out = env["DEMOIT_OUT"], let version = env["DEMOIT_VERSION"] else { return }
        let edit = try JSONDecoder().decode(Edit.self, from: Data(contentsOf: URL(fileURLWithPath: version == "old" ? path : "\(out)/\(version).json")))
        let render = try await Render(edit: edit)
        let file = URL(fileURLWithPath: "\(out)/heard-\(version).m4a")
        try? FileManager.default.removeItem(at: file)
        let session = AVAssetExportSession(asset: render.asset, presetName: AVAssetExportPresetAppleM4A)!
        session.audioMix = render.audioMix
        try await session.export(to: file, as: .m4a)
        let locale = Locale(identifier: "en-US")
        let heard = try await Transcriber.run(file, track: 0, locale: locale) { _ in }
        try JSONEncoder().encode(heard.words).write(to: URL(fileURLWithPath: "\(out)/heard-\(version).json"))
        print("    \(version): \(heard.words.count) words heard")
    }),
    // Exports DEMOIT_PROJECT to DEMOIT_OUT/DEMOIT_VERSION.mp4 and says how long it took.
    // What the preview shows and plays, to compare two versions of the app: a line for each picture, and the sound.
    ("measure preview", {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["DEMOIT_PROJECT"], let out = env["DEMOIT_OUT"] else { print("    Set DEMOIT_PROJECT and DEMOIT_OUT."); return }
        let edit = try JSONDecoder().decode(Edit.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let render = try await Render(edit: edit)
        let sound = try played(render)
        try sound.withUnsafeBytes { Data($0) }.write(to: URL(fileURLWithPath: out + ".pcm"))
        let shown = AVAssetImageGenerator(asset: render.asset)
        shown.videoComposition = render.video
        shown.requestedTimeToleranceBefore = .zero; shown.requestedTimeToleranceAfter = .zero
        // Both sides of every cut and overlay edge, and some between.
        var wanted = Set(stride(from: 0, to: edit.count, by: max(1, edit.count / 60)))
        for l in edit.layers { wanted.formUnion([l.start - 1, l.start, l.stop - 1, l.stop]) }
        var lines: [String] = []
        for n in wanted.sorted() where n >= 0 && n < edit.count {
            let image = try await shown.image(at: CMTime(value: CMTimeValue(n) * 2 + 1, timescale: frameRate * 2)).image
            let bytes = image.dataProvider!.data! as Data
            lines.append("\(n) \(bytes.withUnsafeBytes { $0.reduce(into: UInt64(14695981039346656037)) { $0 = ($0 ^ UInt64($1)) &* 1099511628211 } })")
        }
        try lines.joined(separator: "\n").write(toFile: out + ".txt", atomically: true, encoding: .utf8)
        print("    \(lines.count) pictures, \(sound.count) samples")
    }),
    ("measure export", {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["DEMOIT_PROJECT"], let out = env["DEMOIT_OUT"], let version = env["DEMOIT_VERSION"] else { return }
        let edit = try JSONDecoder().decode(Edit.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let url = URL(fileURLWithPath: "\(out)/\(version).mp4")
        try? FileManager.default.removeItem(at: url)
        let t = Date()
        let overlays = Render.overlays(for: edit.texts, canvas: edit.canvas)
        let render = try await Render(edit: edit)
        print("    prepared in \(String(format: "%.2f", Date().timeIntervalSince(t))) s")
        // When each tenth of the bar was reached, as a share of the whole time: the closer the pairs, the more even it is.
        let work = ExportWork(), start = Date()
        var tenths: [Double] = [], steps: [(String, Double)] = []
        let watch = Task {
            while !Task.isCancelled {
                let r = work.reading, t = Date().timeIntervalSince(start)
                while r.fraction * 10 >= Double(tenths.count + 1) { tenths.append(t) }
                if steps.last?.0 != r.step.doing { steps.append((r.step.doing, t)) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        try await render.export(to: url, overlays: overlays, work: work)
        watch.cancel()
        let all = Date().timeIntervalSince(start)
        print("    tenths at " + tenths.map { "\(Int($0 / all * 100))%" }.joined(separator: " "))
        for s in steps { print("    from \(String(format: "%.1f", s.1)) s \(s.0)") }
        print("    \(edit.count) frames exported in \(String(format: "%.1f", Date().timeIntervalSince(t))) s")
    }),
]
