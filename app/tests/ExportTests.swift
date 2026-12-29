import AppKit
import AVFoundation
import SwiftUI

/// A project with every kind of work in it: cuts, camera pieces, an effect, text and captions.
@MainActor private func full() async throws -> EditorModel {
    let m = try await Fixture.shared().model()
    for a in [250, 200, 104, 60, 36] { m.edit.rippleDelete(a, a + 7) }
    m.edit.texts = [TextItem(first: 10, end: 60, text: "Hello")]
    let blur = VideoEffect(kind: .blur)
    m.edit.layers[1].effects = [blur]
    m.addChapter()
    return m
}

@MainActor private func folder(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("demo-it-export-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Everything in a folder, hidden files too.
private func inside(_ url: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }

/// FFmpeg processes started by this program.
private func children() -> Int {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-P", "\(getpid())", "ffmpeg"]
    p.standardOutput = out
    try? p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").count
}

/// Mixed sound waiting to go into a movie. Other programs may have some too, so only new ones count.
private func sounds() -> Int { inside(FileManager.default.temporaryDirectory).filter { $0.hasPrefix("demo-it-mix-\(getpid())-") && $0.hasSuffix(".m4a") }.count }

@MainActor private func export(_ m: EditorModel, to url: URL, _ work: ExportWork) async throws {
    let render = try await Render(edit: m.edit, silences: m.micMutes)
    try await render.export(to: url, overlays: Render.overlays(for: m.edit.texts, canvas: m.edit.canvas), work: work)
}

@MainActor let exportTests: [(String, () async throws -> Void)] = [
    ("export: time left", {
        // Steady work, with the jitter real steps have.
        var time = TimeLeft(), seed: UInt32 = 3, shown: [Double] = []
        for i in 0..<400 {
            let t = Double(i) * 0.25
            seed = seed &* 1_664_525 &+ 1_013_904_223
            time.add(elapsed: t, fraction: min(1, t / 100 * (1 + (Double(seed >> 16) / 65536 - 0.5) * 0.04)))
            if t < 9 { check(time.shown == nil, "says nothing until it's steady, at \(t) s") }
            if let s = time.shown {
                check(abs(s - (100 - t)) < 8, "\(s) left at \(t)")
                check(shown.last.map { s <= $0 } ?? true, "never goes back up")
                shown.append(s)
            }
        }
        check(shown.count > 300, "and then keeps saying")
        // A second half twice as slow: the number waits or goes, and never climbs.
        time = TimeLeft()
        var last: Double?
        for i in 0..<600 {
            let t = Double(i) * 0.25, f = t < 50 ? t / 100 : 0.5 + (t - 50) / 200
            time.add(elapsed: t, fraction: f)
            if let s = time.shown, let l = last { check(s <= l, "\(l) then \(s)") }
            last = time.shown
        }
        check(TimeLeft.text(42) == "About 50 seconds left" && TimeLeft.text(4) == "A few seconds left" && TimeLeft.text(130) == "About 2 minutes left", "in words")
    }),
    ("export: progress", {
        let m = try await full(), out = try folder("progress"), url = out.appendingPathComponent("Movie.mp4"), work = ExportWork(), before = sounds()
        defer { try? FileManager.default.removeItem(at: out) }
        var seen: [ExportWork.Reading] = [], over = false
        let watch = Task { while !over { seen.append(work.reading); try? await Task.sleep(for: .milliseconds(15)) } }
        try await export(m, to: url, work)
        over = true
        await watch.value
        check(zip(seen, seen.dropFirst()).allSatisfy { $0.fraction <= $1.fraction }, "never goes back")
        check(zip(seen, seen.dropFirst()).allSatisfy { $0.step.rawValue <= $1.step.rawValue }, "steps come in order")
        let steps = Set(seen.map(\.step))
        check(steps.isSuperset(of: [.sound, .clips, .overlays, .combine]), "says each step: \(steps)")
        check(seen.contains { $0.step == .combine && $0.fraction < 0.99 }, "moves within the last pass")
        check(work.reading.fraction == 1, "all of it is counted: \(work.reading.fraction)")
        let words = Set(seen.map(ExportRun.words))
        check(words.contains("Drawing clips, 2 of 6") && words.contains("Adding overlays and text"), "in words: \(words.sorted())")
        check(inside(out) == ["Movie.mp4"], "leaves only the movie: \(inside(out))")
        check(sounds() <= before, "and no sound file")
    }),
    ("export: cancel", {
        let m = try await full(), out = try folder("cancel"), url = out.appendingPathComponent("Movie.mp4")
        defer { try? FileManager.default.removeItem(at: out) }
        let old = Data("the file that was there".utf8), before = sounds()
        try old.write(to: url)
        for step in [ExportWork.Step.sound, .clips, .overlays, .combine] {
            let work = ExportWork()
            var when: Date?
            let watch = Task {
                while !Task.isCancelled {
                    if work.reading.step == step && work.reading.count > 0 { when = Date(); work.stop(); return }
                    try? await Task.sleep(for: .milliseconds(3))
                }
            }
            var canceled = false
            do { try await export(m, to: url, work) } catch is CancellationError { canceled = true }
            watch.cancel()
            check(canceled, "stops while \(step.doing)")
            check(when.map { Date().timeIntervalSince($0) < 1.5 } ?? false, "at once: \(when.map { Date().timeIntervalSince($0) } ?? -1) s")
            check(children() == 0, "no FFmpeg left running")
            check(inside(out) == ["Movie.mp4"] && (try? Data(contentsOf: url)) == old, "the old file is as it was: \(inside(out))")
            check(sounds() <= before, "no sound file left")
        }
    }),
    ("export: what's shown", {
        let m = try await full(), out = try folder("run"), url = out.appendingPathComponent("Movie.mp4")
        defer { try? FileManager.default.removeItem(at: out) }
        let run = m.exporting, count = m.edit.count
        var fractions: [Double] = []
        let watch = run.$fraction.sink { fractions.append($0) }
        defer { watch.cancel() }
        let snapshot = m.edit
        run.start(name: "Movie.mp4") { work in
            let render = try await Render(edit: snapshot)
            try await render.export(to: url, work: work)
            return .init(url: url, size: ExportRun.size(of: url), length: Double(count) / Double(frameRate), took: 1)
        }
        check(run.isRunning && run.sheet && m.showsExport, "shows at once")
        // Editing goes on, and the export doesn't change.
        run.sheet = false
        m.edit.rippleDelete(0, 60)
        check(m.edit.count == count - 60, "can be edited meanwhile")
        await run.wait()
        guard case .done(let r) = run.phase else { check(false, "finished: \(run.phase)"); return }
        check(fractions.dropFirst().dropLast().allSatisfy { $0 < 1 } && run.fraction == 1, "100% only when it's done")
        let made = AVURLAsset(url: url)
        let track = try await made.loadTracks(withMediaType: .video)[0]
        let length = try await track.load(.timeRange).duration.seconds
        check(abs(length - Double(count) / 30) < 0.05, "the edit as it was: \(length) s of \(Double(count) / 30)")
        check(r.size > 1000, "says its size")
        run.dismiss()
        check(!m.showsExport, "goes once it's been seen")
        // Cancelled from the sheet.
        run.start(name: "Other.mp4") { work in
            let render = try await Render(edit: snapshot)
            try await render.export(to: out.appendingPathComponent("Other.mp4"), work: work)
            return r
        }
        await settle(400)
        await run.cancelAndWait()
        check(run.phase == .idle && !run.sheet && inside(out) == ["Movie.mp4"], "cancel clears everything: \(run.phase) \(inside(out))")
    }),
    ("export: when it fails", {
        let out = try folder("fail")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: out.path); try? FileManager.default.removeItem(at: out) }
        let m = try await full(), run = ExportRun(), render = try await Render(edit: m.edit)
        @MainActor func failure() -> ExportRun.Failure? { if case .failed(let f) = run.phase { f } else { nil } }
        let result = ExportRun.Result(url: out, size: 0, length: 0, took: 0)
        // A folder that can't be written to.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: out.path)
        run.start(name: "Movie.mp4") { try await render.export(to: out.appendingPathComponent("Movie.mp4"), work: $0); return result }
        await run.wait()
        check(failure()?.advice.contains("isn’t allowed to save there") ?? false, "says to choose another folder: \(failure()?.advice ?? "nothing")")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: out.path)
        // FFmpeg refusing a clip.
        let broken = out.appendingPathComponent("Broken.mov")
        try Data(contentsOf: Fixture.shared().screen).write(to: broken)
        var e = m.edit
        e.layers = []; e.texts = []
        for i in e.clips.indices { e.clips[i].file = broken }
        let bad = try await Render(edit: e)
        try Data("not a movie".utf8).write(to: broken)
        run.start(name: "Movie.mp4", facts: [("demo it", "1")]) { try await bad.export(to: out.appendingPathComponent("Movie.mp4"), work: $0); return result }
        await run.wait()
        check(["The export stopped while drawing the clips", "The export stopped while mixing the sound"].contains(failure()?.title), "names the step: \(failure()?.title ?? "nothing")")
        check(failure()?.details.contains("demo it: 1") ?? false, "details carry the facts")
        check(inside(out) == ["Broken.mov"], "leaves nothing: \(inside(out))")
        let home = ExportRun.failure(EditorError.exportFailed("\(NSHomeDirectory())/Movies/a.mov: No such file or directory"), step: .clips)
        check(home.details.contains("~/Movies/a.mov") && !home.details.contains(NSHomeDirectory()), "home folder shortened: \(home.details)")
        check(home.advice.contains("missing"), "says what to do")
        check(ExportRun.failure(EditorError.exportFailed("x: No space left on device"), step: .combine).advice.contains("disk is full"), "a full disk")
    }),
    ("export: tutorial page", {
        let m = try await full(), out = try folder("page")
        defer { try? FileManager.default.removeItem(at: out) }
        let work = ExportWork()
        var steps: [ExportWork.Step] = [], over = false
        let watch = Task { while !over { if work.reading.count > 0 { steps.append(work.reading.step) }; try? await Task.sleep(for: .milliseconds(10)) } }
        let made = try await m.writePage(to: out, work: work)
        over = true
        await watch.value
        check(Set(steps).isSuperset(of: [.pictures, .clips, .combine]), "says each step: \(Set(steps))")
        check(work.reading.fraction == 1, "all of it is counted")
        check(inside(out) == [made.lastPathComponent] && inside(made).contains("index.html") && inside(made).contains("video.mp4"), "the page: \(inside(made))")
        let other = ExportWork()
        Task { while other.reading.step != .clips || other.reading.count == 0 { try? await Task.sleep(for: .milliseconds(5)) }; other.stop() }
        var canceled = false
        do { _ = try await m.writePage(to: out, work: other) } catch is CancellationError { canceled = true }
        check(canceled && inside(out) == [made.lastPathComponent], "cancel leaves nothing: \(inside(out))")
    }),
]
