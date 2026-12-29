import AVFoundation

/// The mix the preview plays, as mono samples at 48 kHz.
@MainActor private func played(_ render: Render) throws -> [Float] {
    let reader = try AVAssetReader(asset: render.asset)
    let output = AVAssetReaderAudioMixOutput(audioTracks: render.asset.tracks(withMediaType: .audio), audioSettings: pcm)
    output.audioMix = render.audioMix
    reader.add(output)
    return samples(reader, output)
}

private let pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                                  AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1]

private func samples(_ reader: AVAssetReader, _ output: AVAssetReaderOutput) -> [Float] {
    reader.startReading()
    var out: [Float] = []
    while let b = output.copyNextSampleBuffer() {
        guard let block = b.dataBuffer else { continue }
        var part = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: part.count * 4, destination: &part)
        out += part
    }
    return out
}

private func level(_ s: ArraySlice<Float>) -> Double { 10 * log10(Double(s.reduce(0) { $0 + $1 * $1 }) / Double(max(1, s.count)) + 1e-10) }

/// Mean difference of two pictures, 0 to 255.
private func difference(_ a: CGImage, _ b: CGImage) -> Double {
    func bytes(_ i: CGImage) -> [UInt8] {
        var d = [UInt8](repeating: 0, count: 160 * 90 * 4)
        let c = CGContext(data: &d, width: 160, height: 90, bitsPerComponent: 8, bytesPerRow: 640, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.draw(i, in: CGRect(x: 0, y: 0, width: 160, height: 90))
        return d
    }
    return zip(bytes(a), bytes(b)).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(160 * 90 * 3)
}

@MainActor let soundTests: [(String, () async throws -> Void)] = [
    ("sound: fades at cuts", {
        let f = try Fixture.shared()
        // Cut in the middle of words, where a click would be loudest.
        var e = f.edit()
        for a in [250, 200, 104, 60, 36] { e.rippleDelete(a, a + 7) }
        var split = e
        let c = split.clips[2]
        split.clips[2].end = c.first + 5
        split.clips.insert(Clip(file: c.file, first: c.first + 5, end: c.end), at: 3)
        let sound = try played(try await Render(edit: e)), again = try played(try await Render(edit: split))
        // The same pieces butted together, straight from the recording.
        let source = try played(try await Render(edit: f.edit()))
        let plain = e.clips.flatMap { source[($0.first * 1600)..<min(source.count, $0.end * 1600)] }
        var at = 0
        for clip in e.clips.dropLast() {
            at += clip.count
            let i = at * 1600
            // Against the same cut without fades: down to nothing at the join, untouched 6 ms away.
            let edge = sound[(i - 12)...(i + 12)].map(abs).max() ?? 1, bare = plain[(i - 12)...(i + 12)].map(abs).max() ?? 0
            check(edge < max(0.01, bare * 0.2), "quiet at the cut at \(at): \(edge), \(bare) without")
            for r in [(i - 1600)..<(i - 288), (i + 288)..<(i + 1600)] {
                check(abs(level(sound[r]) - level(plain[r])) < 0.3 || level(plain[r]) < -55, "and only there: \(level(sound[r])), \(level(plain[r])) dB")
            }
        }
        // A plain split carries on without a dip.
        check(abs(sound.count - again.count) < 5 && zip(sound, again).allSatisfy { abs($0 - $1) < 0.001 }, "a split can't be heard")
    }),
    ("sound: preview and export match at cuts", {
        let f = try Fixture.shared(), m = try await f.model()
        let tokens = m.transcriptTokens(pause: 0.7, cut: false)
        m.rippleCut(tokens.filter { $0.kind == .pause || $0.filler }.compactMap { m.plan([$0], in: tokens)?.range }, what: "test", auto: true)
        let render = try await Render(edit: m.edit)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("demo-it-test-\(getpid()).mp4")
        defer { try? FileManager.default.removeItem(at: out) }
        try? FileManager.default.removeItem(at: out)
        try await render.export(to: out)
        let asset = AVURLAsset(url: out)
        let track = try await asset.loadTracks(withMediaType: .audio)[0]
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: pcm)
        reader.add(output)
        let exported = samples(reader, output), preview = try played(render)
        check(abs(exported.count - preview.count) < 4800, "\(exported.count) and \(preview.count) samples")
        let shown = AVAssetImageGenerator(asset: render.asset), saved = AVAssetImageGenerator(asset: asset)
        shown.videoComposition = render.video
        for g in [shown, saved] { g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero }
        var at = 0
        for clip in m.edit.clips.dropLast() {
            at += clip.count
            // Loudness every 20 ms around the cut.
            for k in -10..<10 {
                let i = at * 1600 + k * 960
                let a = level(preview[i..<(i + 960)]), b = level(exported[i..<min(exported.count, i + 960)])
                check(abs(a - b) < 3 || max(a, b) < -50, "sound at \(at) \(k * 20) ms: \(a) and \(b) dB")
            }
            for n in [at - 1, at] {
                let t = CMTime(value: CMTimeValue(n) * 2 + 1, timescale: frameRate * 2)
                let d = difference(try await shown.image(at: t).image, try await saved.image(at: t).image)
                check(d < 6, "picture \(n): \(d)")
                // The frames either side don't match as well, so it's this very frame.
                for k in [n - 1, n + 1] {
                    let other = difference(try await shown.image(at: t).image, try await saved.image(at: CMTime(value: CMTimeValue(k) * 2 + 1, timescale: frameRate * 2)).image)
                    check(other > d + 1, "picture \(n) against \(k): \(other)")
                }
            }
        }
    }),
    ("sound: overlays keep their last frame", {
        // An overlay a third of a second long at each of 30 starts, so every rounding of a start time is tried.
        let f = try Fixture.shared()
        var e = f.edit()
        let camera = e.layers[0]
        e.layers = (0..<30).map { i in
            var l = LayerClip(file: camera.file, first: 0, end: 3, start: i * 7)
            l.box = CGRect(x: 0, y: 0, width: 1, height: 1)
            return l
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("demo-it-test-last-\(getpid()).mp4")
        defer { try? FileManager.default.removeItem(at: out) }
        try await Render(edit: e).export(to: out)
        let saved = AVAssetImageGenerator(asset: AVURLAsset(url: out)), source = AVAssetImageGenerator(asset: AVURLAsset(url: f.screen))
        for g in [saved, source] { g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero }
        var lost: [Int] = [], late: [Int] = []
        for l in e.layers {
            for (n, shown) in [(l.stop - 1, true), (l.stop, false)] {
                let t = CMTime(value: CMTimeValue(n) * 2 + 1, timescale: frameRate * 2)
                let bare = difference(try await saved.image(at: t).image, try await source.image(at: t).image) < 6
                if bare == shown { if shown { lost.append(n) } else { late.append(n) } }
            }
        }
        check(lost.isEmpty && late.isEmpty, "missing on \(lost), still there on \(late)")
    }),
]
