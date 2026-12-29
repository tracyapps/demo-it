import AVFoundation

/// A made-up recording session: words spoken by the Mac's own voice with known gaps, over a quiet room, with a screen
/// and a camera picture. The transcript beside it is wrong the way the real one is: starts late, ends early.
struct Fixture {
    let folder: URL, screen: URL, camera: URL
    /// Where each word really sounds, in seconds.
    let truth: [(text: String, start: Double, end: Double)]
    let transcript: SourceTranscript

    static let rate = 16_000
    @MainActor private static var made: Fixture?

    @MainActor static func shared() throws -> Fixture {
        if let made { return made }
        let f = try Fixture()
        made = f
        return f
    }

    private init() throws {
        folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DEMOIT_FIXTURE"]!).appendingPathComponent("Recording").standardizedFileURL
        screen = folder.appendingPathComponent("Clip 01.mov"); camera = folder.appendingPathComponent("Clip 01 Camera.mov")
        // Made by an earlier run.
        let kept = folder.appendingPathComponent("truth.json")
        if let data = try? Data(contentsOf: kept), let words = try? JSONDecoder().decode([TranscriptWord].self, from: data), let t = SourceTranscript.load(for: screen) {
            truth = words.map { ($0.text, $0.start, $0.end) }
            transcript = t
            return
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script: [(String, Double)] = [("first", 0.5), ("half", 0.12), ("fish", 0.2), ("umm", 0.14), ("think", 0.16), ("this", 0.12), ("safe", 1.4),
                                          ("hat", 0.15), ("just", 0.14), ("umm", 0.2), ("left", 0.12), ("this", 1.1), ("first", 0.12), ("safe", 0.13), ("half", 0.9)]
        var sound: [Float] = [], truth: [(String, Double, Double)] = [], voices: [String: [Float]] = [:]
        var seed: UInt32 = 7
        for (word, gap) in script {
            if voices[word] == nil { voices[word] = try Self.say(word, in: folder) }
            sound += [Float](repeating: 0, count: Int(gap * Double(Self.rate)))
            let start = Double(sound.count) / Double(Self.rate)
            sound += voices[word]!
            truth.append((word, start, Double(sound.count) / Double(Self.rate)))
        }
        sound += [Float](repeating: 0, count: Self.rate)
        for i in sound.indices { seed = seed &* 1_664_525 &+ 1_013_904_223; sound[i] += (Float(seed >> 16) / 65536 - 0.5) * 0.0012 }
        self.truth = truth
        let wav = folder.appendingPathComponent("voice.caf")
        try Self.write(sound, to: wav)
        let length = String(Double(sound.count) / Double(Self.rate))
        try Self.run("/opt/homebrew/bin/ffmpeg", ["-v", "error", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=30", "-i", wav.path, "-t", length, "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-c:v", "h264_videotoolbox", "-b:v", "4M", "-c:a", "pcm_s16le", screen.path])
        try Self.run("/opt/homebrew/bin/ffmpeg", ["-v", "error", "-f", "lavfi", "-i", "testsrc=s=320x240:r=30", "-t", length, "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-c:v", "h264_videotoolbox", "-b:v", "2M", camera.path])
        func grid(_ t: Double) -> Double { (t / 0.06).rounded() * 0.06 }
        let words = truth.map { w -> TranscriptWord in
            let s = grid(w.1 + min(0.16, (w.2 - w.1) * 0.35)), e = max(s + 0.06, grid(w.2 - 0.1))
            return TranscriptWord(text: w.0, start: s, end: e, heardStart: s, heardEnd: e)
        }
        transcript = SourceTranscript(locale: "en-US", track: 0, duration: Double(sound.count) / Double(Self.rate), words: words)
        transcript.save(for: screen)
        try JSONEncoder().encode(truth.map { TranscriptWord(text: $0.0, start: $0.1, end: $0.2, heardStart: $0.1, heardEnd: $0.2) }).write(to: kept)
    }

    private static func run(_ path: String, _ arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = arguments
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 { throw NSError(domain: path, code: Int(p.terminationStatus)) }
    }

    private static func write(_ samples: [Float], to url: URL) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        buffer.floatChannelData![0].update(from: samples, count: samples.count)
        try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false).write(from: buffer)
    }

    /// One spoken word with the silence around it taken off.
    private static func say(_ word: String, in folder: URL) throws -> [Float] {
        let url = folder.appendingPathComponent("\(word).wav")
        try run("/usr/bin/say", ["-o", url.path, "--data-format=LEF32@\(rate)", word])
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let all = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        let peak = all.map(abs).max() ?? 1
        let first = all.firstIndex { abs($0) > peak * 0.012 } ?? 0, last = all.lastIndex { abs($0) > peak * 0.012 } ?? 0
        return all[first...last].map { $0 / peak * 0.35 }
    }

    /// A project of the whole recording, with the camera in a corner, linked to the screen.
    func edit() -> Edit {
        var e = Edit()
        let n = Int(transcript.duration * Double(frameRate))
        e.canvas = VideoShape(width: 1280, height: 720)
        e.name = "Test"
        e.clips = [Clip(file: screen, first: 0, end: n)]
        var cam = LayerClip(file: camera, first: 0, end: n, start: 0)
        cam.box = CGRect(x: 0.7, y: 0.7, width: 0.25, height: 0.25)
        cam.linkedClip = e.clips[0].id
        e.layers = [cam]
        return e
    }

    @MainActor func model() async throws -> EditorModel {
        let m = EditorModel()
        m.edit = edit()
        for _ in 0..<200 where m.transcripts.transcript(for: screen) == nil { try await Task.sleep(for: .milliseconds(20)) }
        await m.transcripts.measured()
        return m
    }

    /// Seconds of the kept words' own sound that a cut's edges took away: for each cut, how far it reaches into the
    /// words on each side of it.
    func lost(_ e: Edit) -> [Double] {
        e.madeCuts.flatMap { c -> [Double] in
            let a = Double(c.first) / Double(frameRate), b = Double(c.end) / Double(frameRate)
            return truth.filter { $0.text != "umm" }.compactMap { w in
                let shared = min(b, w.end) - max(a, w.start)
                // More than 60% gone is a word that was meant to go.
                return shared > 0.012 && shared < (w.end - w.start) * 0.6 ? shared : nil
            }
        }
    }
}
