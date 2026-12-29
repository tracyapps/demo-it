import AVFoundation
import Speech
import SwiftUI

// MARK: - Model

/// One spoken word in a source file. Times are seconds from the start of the source, so cuts, moves and
/// reordering never touch the transcript: words are placed through the clips that show them.
struct TranscriptWord: Codable, Equatable, Sendable {
    var text: String
    /// Where the voice is: the transcriber's range trimmed to the sound above the room's noise.
    var start: Double
    var end: Double
    /// The range the transcriber reported. It often runs on through the silence after the word.
    var heardStart: Double
    var heardEnd: Double
    var confidence: Double?
    /// The transcriber gave no time for it, so it was spread between its neighbours.
    var estimated: Bool?
}

/// A source's transcript, kept beside it as `Clip 01.transcript.json` so it's made once.
struct SourceTranscript: Codable, Equatable, Sendable {
    static let currentVersion = 1
    var version = SourceTranscript.currentVersion
    /// BCP 47, such as "en-US".
    var locale: String
    var created = Date()
    /// The audio track transcribed, in the file's track order.
    var track: Int
    var duration: Double
    var words: [TranscriptWord]
    /// Voiced stretches, [start, end], that no word covers: often an "um" the transcriber left out, or a breath.
    var sounds: [[Double]] = []
    /// Results that came without a time range (they get spread between their neighbours).
    var untimed = 0

    static func sidecar(for file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("transcript.json")
    }

    /// Where it goes when the source's folder can't be written to.
    static func cached(for file: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("demo it/Transcripts", isDirectory: true)
        var hasher = Hasher()
        hasher.combine(file.standardizedFileURL.path)
        return caches.appendingPathComponent("\(file.deletingPathExtension().lastPathComponent)-\(UInt(bitPattern: hasher.finalize())).transcript.json")
    }

    static func load(for file: URL) -> SourceTranscript? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for url in [sidecar(for: file), cached(for: file)] {
            if let data = try? Data(contentsOf: url), let t = try? decoder.decode(SourceTranscript.self, from: data),
               t.version == currentVersion { return t }
        }
        return nil
    }

    func save(for file: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return }
        do { try data.write(to: Self.sidecar(for: file), options: .atomic) } catch {
            let url = Self.cached(for: file)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    static func remove(for file: URL) {
        try? FileManager.default.removeItem(at: sidecar(for: file))
        try? FileManager.default.removeItem(at: cached(for: file))
    }
}

/// Words people say while thinking. Kept as words, so the transcript shows them; "Remove Fillers" offers them.
enum Fillers {
    static let words: Set<String> = ["um", "umm", "ummm", "uh", "uhh", "uhm", "er", "erm", "ah", "ahh", "hmm", "hm", "mm", "mmm"]
    private static let around = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
    static func normalized(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: around)
    }
    static func isFiller(_ text: String) -> Bool { words.contains(normalized(text)) }
}

// MARK: - Voice level

/// The sound's level in 10 ms steps, and where voice is: above a threshold set between the room's
/// noise floor and the speech level, so it adapts to quiet and loud recordings alike.
struct Voicing: Sendable {
    static let step = 0.01
    let levels: [Float]
    let threshold: Float
    /// The quietest tenth of the recording: room tone, or silence.
    let floor: Float

    init(levels: [Float]) {
        self.levels = levels
        let sorted = levels.sorted()
        guard !sorted.isEmpty else { threshold = 0; floor = -100; return }
        let floor = sorted[Int(Double(sorted.count - 1) * 0.1)]
        let peak = sorted[Int(Double(sorted.count - 1) * 0.95)]
        self.floor = floor
        threshold = peak < -62 ? peak + 1 : floor + max(6, (peak - floor) * 0.25)
    }

    func voiced(_ i: Int) -> Bool { i >= 0 && i < levels.count && levels[i] >= threshold }

    /// The loudest 10 ms between two times.
    func peak(from start: Double, to end: Double) -> Float {
        let a = max(0, Int((start / Self.step).rounded(.down))), b = min(levels.count, Int((end / Self.step).rounded(.up)))
        return a < b ? levels[a..<b].max() ?? -100 : -100
    }

    /// Voiced stretches between two times, joining dropouts shorter than `bridge`. `above` replaces the
    /// recording's own threshold, for measuring against a word's own loudness.
    func runs(from start: Double, to end: Double, bridge: Double, above: Float? = nil) -> [(Double, Double)] {
        let a = max(0, Int((start / Self.step).rounded(.down))), b = min(levels.count, Int((end / Self.step).rounded(.up)))
        guard a < b else { return [] }
        let gap = Int((bridge / Self.step).rounded())
        let line = above ?? threshold
        var out: [(Int, Int)] = []
        for i in a..<b where levels[i] >= line {
            if let last = out.last, i - last.1 <= gap { out[out.count - 1].1 = i + 1 } else { out.append((i, i + 1)) }
        }
        return out.map { (Double($0.0) * Self.step, Double($0.1) * Self.step) }
    }
}

// MARK: - Transcribing

enum TranscribeError: LocalizedError {
    case unavailable, noAudio, unreadable(String), stalled, unsupported(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: "Speech transcription isn't available on this Mac."
        case .noAudio: "No sound to transcribe."
        case .unreadable(let detail): "Couldn't read the sound. \(detail)"
        case .stalled: "Transcription stopped responding."
        case .unsupported(let name): "\(name) can't be transcribed on this Mac."
        }
    }
}

/// On-device transcription with SpeechAnalyzer and SpeechTranscriber.
enum Transcriber {
    /// The language to use: a supported locale for `id`, or the system's when `id` is empty.
    static func locale(for id: String) async -> Locale? {
        let wanted = id.isEmpty ? Locale.current : Locale(identifier: id)
        return await SpeechTranscriber.supportedLocale(equivalentTo: wanted)
    }

    static func module(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                          attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    static func status(_ locale: Locale) async -> AssetInventory.Status {
        await AssetInventory.status(forModules: [module(locale)])
    }

    /// Downloads the language's speech model, reporting 0–1.
    static func install(_ locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module(locale)]) else { return }
        let watch = request.progress.observe(\.fractionCompleted, options: [.initial, .new]) { p, _ in progress(p.fractionCompleted) }
        defer { watch.invalidate() }
        try await request.downloadAndInstall()
    }

    /// Which audio track holds speech: the mic's, never the computer's sound unless `computerSound` is on.
    enum TrackChoice: Equatable, Sendable { case track(Int), computerSound, none }

    static func speechTrack(_ file: URL, computerSound: Bool) async -> TrackChoice {
        let tracks = (try? await AVURLAsset(url: file).loadTracks(withMediaType: .audio)) ?? []
        guard !tracks.isEmpty else { return .none }
        if file.lastPathComponent.hasPrefix("Computer Sound") { return computerSound ? .track(0) : .computerSound }
        if let sound = RecordedSound.load(for: file) {
            if sound.mic {
                guard sound.system, tracks.count > 1 else { return .track(0) }
                if let track = sound.track, tracks.indices.contains(track) { return .track(track) }
                let peaks = await Waveform.trackPeaks(file)
                return .track(sound.micTrack(in: peaks) ?? 0)
            }
            return sound.system && computerSound ? .track(0) : (sound.system ? .computerSound : .none)
        }
        return .track(0)
    }

    /// Transcribes one audio track of `file`.
    static func run(_ file: URL, track: Int, locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws -> SourceTranscript {
        let pcm = try await extract(file, track: track)
        defer { try? FileManager.default.removeItem(at: pcm.url) }
        let voicing = Voicing(levels: pcm.levels)
        let tag = locale.identifier(.bcp47)
        guard pcm.duration > 0.2 else {
            return SourceTranscript(locale: tag, track: track, duration: pcm.duration, words: [])
        }
        let transcriber = module(locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let audio: AVAudioFile
        do { audio = try AVAudioFile(forReading: pcm.url) } catch { throw TranscribeError.unreadable(error.localizedDescription) }
        let duration = pcm.duration
        let collect = Task { () throws -> (words: [TranscriptWord], untimed: Int) in
            var words: [TranscriptWord] = []
            var untimed = 0
            for try await result in transcriber.results where result.isFinal {
                for run in result.text.runs {
                    let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    let confidence = run.transcriptionConfidence
                    guard let range = run.audioTimeRange, range.start.seconds.isFinite, range.end.seconds.isFinite else {
                        untimed += 1
                        words.append(TranscriptWord(text: text, start: -1, end: -1, heardStart: -1, heardEnd: -1,
                                                    confidence: confidence, estimated: true))
                        continue
                    }
                    // A run with spaces in it is several words: share its time by length.
                    let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
                    let total = Double(parts.reduce(0) { $0 + $1.count })
                    var t = range.start.seconds
                    for part in parts {
                        let length = range.duration.seconds * Double(part.count) / max(1, total)
                        words.append(TranscriptWord(text: part, start: t, end: t + length, heardStart: t, heardEnd: t + length,
                                                    confidence: confidence))
                        t += length
                    }
                }
                if result.range.end.seconds.isFinite { progress(min(1, result.range.end.seconds / duration)) }
            }
            return (words, untimed)
        }
        // A file that never finishes (a damaged recording) is given up on, rather than holding the queue.
        let limit = max(90, duration * 2)
        let timedOut = Flag()
        let watchdog = Task {
            try await Task.sleep(for: .seconds(limit))
            timedOut.set()
            await analyzer.cancelAndFinishNow()
        }
        defer { watchdog.cancel() }
        do {
            if let last = try await analyzer.analyzeSequence(from: audio) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collect.cancel()
            if timedOut.value { throw TranscribeError.stalled }
            throw error
        }
        let raw: (words: [TranscriptWord], untimed: Int)
        do { raw = try await collect.value } catch {
            if timedOut.value { throw TranscribeError.stalled }
            throw error
        }
        let words = tidy(raw.words, voicing: voicing, duration: duration)
        return SourceTranscript(locale: tag, track: track, duration: duration, words: words,
                                sounds: unworded(words, voicing: voicing, duration: duration), untimed: raw.untimed)
    }

    /// A thread-safe one-way switch.
    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        func set() { lock.lock(); on = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return on }
    }

    /// Fills in missing times and trims each word to its voice. The transcriber's ranges run on through
    /// the silence after a word, so pauses only show once words end where the sound does.
    static func tidy(_ input: [TranscriptWord], voicing: Voicing, duration: Double) -> [TranscriptWord] {
        var words = input
        // Untimed words share the time between their timed neighbours.
        var i = 0
        while i < words.count {
            guard words[i].start < 0 else { i += 1; continue }
            var j = i
            while j < words.count, words[j].start < 0 { j += 1 }
            let from = i > 0 ? words[i - 1].heardEnd : 0
            let to = j < words.count ? words[j].heardStart : duration
            let each = max(0.05, (to - from) / Double(j - i))
            for k in i..<j {
                let s = from + Double(k - i) * each
                words[k].start = s; words[k].end = s + each; words[k].heardStart = s; words[k].heardEnd = s + each
            }
            i = j
        }
        for k in words.indices {
            let (start, heard) = (words[k].heardStart, words[k].heardEnd)
            words[k].start = start
            words[k].end = heard
            guard !voicing.levels.isEmpty else { continue }
            // Only a word that lasts much longer than its letters suggest is trimmed: the transcriber's
            // range then usually holds the silence (or room noise) before the next word.
            let letters = Double(words[k].text.filter { $0.isLetter || $0.isNumber }.count)
            let expect = 0.15 + 0.075 * letters
            guard heard - start > max(0.6, expect * 1.6) else { continue }
            // Measured against the word's own loudness, so quiet or distant speech is trimmed as well as loud.
            let limit = start + expect * 1.5
            let line = max(voicing.floor + 6, voicing.peak(from: start, to: limit) - 15)
            let runs = voicing.runs(from: start, to: heard, bridge: 0.25, above: line).filter { $0.0 < limit }
            var end = runs.last.map { max(start + expect * 0.6, $0.1 + 0.08) } ?? start + expect * 1.5
            // Steady noise after a word can read as voice: no word is held past 2.5 times its usual length.
            if end - start > expect * 2.5 { end = start + expect * 2 }
            words[k].end = max(start + 0.06, min(heard, end))
            if k > 0, words[k].start < words[k - 1].end { words[k].start = min(words[k].end - 0.02, words[k - 1].end) }
        }
        return words
    }

    /// Voiced stretches that no word covers, 0.1–1.5 s long.
    static func unworded(_ words: [TranscriptWord], voicing: Voicing, duration: Double) -> [[Double]] {
        guard !voicing.levels.isEmpty else { return [] }
        var out: [[Double]] = []
        let peaks = words.map { voicing.peak(from: $0.start, to: $0.end) }.sorted()
        let speech = peaks.isEmpty ? voicing.threshold + 10 : peaks[peaks.count / 2]
        var edges: [(Double, Double)] = [(0, 0)] + words.map { ($0.start, $0.end) } + [(duration, duration)]
        edges.sort { $0.0 < $1.0 }
        for k in 0..<(edges.count - 1) {
            let from = edges[k].1 + 0.05, to = edges[k + 1].0 - 0.05
            guard to - from > 0.1 else { continue }
            for run in voicing.runs(from: from, to: to, bridge: 0.08) where run.1 - run.0 >= 0.1 && run.1 - run.0 <= 1.5 {
                // Only as loud as speech: quieter sound between words is the room, a click or the computer.
                guard voicing.peak(from: run.0, to: run.1) >= speech - 10 else { continue }
                out.append([run.0, run.1])
            }
        }
        return out
    }

    // MARK: Reading the sound

    private struct PCM: Sendable {
        let url: URL
        let levels: [Float]
        let duration: Double
    }

    /// Reading decodes the whole track and blocks while it waits, so it runs on its own queue, never on
    /// Swift's shared task threads (see the waveform notes).
    nonisolated private static let queue = DispatchQueue(label: "demo it.transcripts", qos: .utility)

    private struct UncheckedTrack: @unchecked Sendable {
        let asset: AVURLAsset
        let track: AVAssetTrack
    }

    private static func extract(_ file: URL, track index: Int) async throws -> PCM {
        let asset = AVURLAsset(url: file)
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .audio) } catch { throw TranscribeError.unreadable(error.localizedDescription) }
        guard index < tracks.count else { throw TranscribeError.noAudio }
        let wrapped = UncheckedTrack(asset: asset, track: tracks[index])
        return try await withCheckedThrowingContinuation { done in
            queue.async {
                do { done.resume(returning: try read(wrapped)) } catch { done.resume(throwing: error) }
            }
        }
    }

    /// One track to 16 kHz mono floats in a temporary file, and its level every 10 ms. A watchdog
    /// cancels a read that delivers nothing for 15 s.
    nonisolated private static func read(_ source: UncheckedTrack) throws -> PCM {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("demo-it-speech-\(UUID().uuidString).caf")
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let window = Int(rate * Voicing.step)
        var levels: [Float] = []
        var sum: Float = 0
        var count = 0
        var samples = 0
        try decode(source) { floats, n in
            guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)), let channel = pcm.floatChannelData?[0] else { return }
            pcm.frameLength = AVAudioFrameCount(n)
            channel.update(from: floats, count: n)
            for i in 0..<n {
                sum += floats[i] * floats[i]
                count += 1
                if count == window {
                    levels.append(10 * log10(max(1e-10, sum / Float(window))))
                    sum = 0; count = 0
                }
            }
            try file.write(from: pcm)
            samples += n
        }
        return PCM(url: url, levels: levels, duration: Double(samples) / rate)
    }

    /// How loud a track is all through, for finding where words start and end.
    static func soundMap(_ file: URL, track index: Int) async throws -> SoundMap {
        let asset = AVURLAsset(url: file)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard index < tracks.count else { throw TranscribeError.noAudio }
        let wrapped = UncheckedTrack(asset: asset, track: tracks[index])
        return try await withCheckedThrowingContinuation { done in
            queue.async {
                let window = Int(rate * SoundMap.step)
                var plain: [Float] = [], lifted: [Float] = []
                var a: Float = 0, b: Float = 0, last: Float = 0, count = 0
                do {
                    try decode(wrapped) { floats, n in
                        for i in 0..<n {
                            let x = floats[i], high = x - 0.97 * last
                            last = x
                            a += x * x; b += high * high
                            count += 1
                            if count == window {
                                plain.append(a / Float(window)); lifted.append(b / Float(window))
                                a = 0; b = 0; count = 0
                            }
                        }
                    }
                    done.resume(returning: SoundMap(plain: plain, lifted: lifted))
                } catch { done.resume(throwing: error) }
            }
        }
    }

    nonisolated private static let rate = 16_000.0

    /// Decodes one track to 16 kHz mono floats, handing them over as they come.
    nonisolated private static func decode(_ source: UncheckedTrack, each: (UnsafePointer<Float>, Int) throws -> Void) throws {
        guard let reader = try? AVAssetReader(asset: source.asset) else { throw TranscribeError.unreadable("") }
        let output = AVAssetReaderTrackOutput(track: source.track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw TranscribeError.unreadable("") }
        reader.add(output)
        guard reader.startReading() else { throw TranscribeError.unreadable(reader.error?.localizedDescription ?? "") }
        let delivered = Counter()
        let watch = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        watch.schedule(deadline: .now() + 15, repeating: 15)
        watch.setEventHandler {
            if delivered.take() == 0 {
                NSLog("demo it: transcript read of %@ stalled; cancelled", source.asset.url.lastPathComponent)
                reader.cancelReading()
            }
        }
        watch.resume()
        defer { watch.cancel() }
        while let buffer = output.copyNextSampleBuffer() {
            delivered.add()
            guard let block = buffer.dataBuffer else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                              dataPointerOut: &pointer) == noErr, let pointer, length >= 4 else { continue }
            let n = length / 4
            try pointer.withMemoryRebound(to: Float.self, capacity: n) { try each($0, n) }
        }
        if reader.status != .completed { throw TranscribeError.unreadable(reader.error?.localizedDescription ?? "") }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.lock(); value += 1; lock.unlock() }
        func take() -> Int { lock.lock(); defer { value = 0; lock.unlock() }; return value }
    }
}

// MARK: - Store

/// Every source's transcript: loaded from its sidecar, or made on this Mac when the language's speech
/// model is installed. One file is transcribed at a time.
@MainActor
final class TranscriptStore: ObservableObject {
    enum SourceState: Equatable {
        case queued, working(Double), done, failed(String), noAudio, computerSound
    }
    enum ModelState: Equatable {
        case checking, ready, needed, downloading(Double), unavailable(String)
    }

    @Published private(set) var transcripts: [URL: SourceTranscript] = [:]
    @Published private(set) var states: [URL: SourceState] = [:]
    /// How loud each transcribed source is, measured each time the app runs. Cuts find word edges in it.
    @Published private(set) var maps: [URL: SoundMap] = [:]
    @Published private(set) var modelState: ModelState = .checking
    /// Goes up whenever a transcript arrives or goes, so views can tell the words changed.
    @Published private(set) var revision = 0
    /// The chosen language (a locale identifier), or "" for the system's.
    @Published var localeID: String = UserDefaults.standard.string(forKey: "transcript.locale") ?? "" {
        didSet {
            guard localeID != oldValue else { return }
            UserDefaults.standard.set(localeID, forKey: "transcript.locale")
            Task { await checkModel() }
        }
    }
    /// Off by default: the computer's sound (videos, alerts) isn't the presenter's voice.
    @Published var includeComputerSound: Bool = UserDefaults.standard.bool(forKey: "transcript.computerSound") {
        didSet {
            guard includeComputerSound != oldValue else { return }
            UserDefaults.standard.set(includeComputerSound, forKey: "transcript.computerSound")
            for (file, state) in states where state == .computerSound || (!includeComputerSound && isComputerSound(file)) {
                if !includeComputerSound { transcripts[file] = nil; states[file] = .computerSound; revision += 1 } else { enqueue(file) }
            }
            pump()
        }
    }
    @Published private(set) var locales: [Locale] = []
    /// The language in use, once known.
    @Published private(set) var locale: Locale?

    private var sources: [URL] = []
    private var queue: [URL] = []
    private var worker: Task<Void, Never>?
    private var started = false

    var localeName: String {
        guard let locale else { return "System language" }
        return Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    /// The edit's sources changed: load what's saved, queue the rest.
    func sync(_ files: [URL]) {
        if !started { started = true; Task { await checkModel(); self.locales = await SpeechTranscriber.supportedLocales } }
        let list = Array(Set(files.map(\.standardizedFileURL))).sorted { $0.path < $1.path }
        guard list != sources else { return }
        sources = list
        defer { measure() }
        for file in list where states[file] == nil {
            if let saved = SourceTranscript.load(for: file) {
                if isComputerSound(file) && !includeComputerSound { states[file] = .computerSound; continue }
                transcripts[file] = saved
                states[file] = .done
                revision += 1
            } else {
                enqueue(file)
            }
        }
        pump()
    }

    private var measuring: Task<Void, Never>?
    private var unmeasurable: Set<URL> = []

    private var toMeasure: URL? { sources.first { transcripts[$0] != nil && maps[$0] == nil && !unmeasurable.contains($0) } }
    /// Cuts made now would go by the reported times, because a source is still being measured.
    var isMeasuring: Bool { toMeasure != nil }

    /// Measures the sound of every transcribed source, one after the other.
    private func measure() {
        guard measuring == nil, toMeasure != nil else { return }
        measuring = Task {
            while let file = toMeasure, let track = transcripts[file]?.track {
                do { maps[file] = try await Transcriber.soundMap(file, track: track) } catch {
                    NSLog("demo it: couldn't measure %@: %@", file.lastPathComponent, String(describing: error))
                    unmeasurable.insert(file)
                }
            }
            measuring = nil
        }
    }

    /// Waits until every source's sound is known.
    func measured() async { measure(); await measuring?.value }

    func transcript(for file: URL) -> SourceTranscript? { transcripts[file.standardizedFileURL] }
    func state(for file: URL) -> SourceState? { states[file.standardizedFileURL] }

    /// Sources being or waiting to be transcribed.
    var pending: [URL] { sources.filter { if case .working = states[$0] { return true }; return states[$0] == .queued } }
    var failures: [(URL, String)] { sources.compactMap { if case .failed(let m) = states[$0] { return ($0, m) }; return nil } }
    var hasSources: Bool { sources.contains { states[$0] != .noAudio } }
    var doneCount: Int { sources.filter { states[$0] == .done }.count }

    /// Transcribes `files` again (all sources when nil), replacing their sidecars.
    func transcribeAgain(_ files: [URL]? = nil) {
        for file in files ?? sources {
            let f = file.standardizedFileURL
            SourceTranscript.remove(for: f)
            transcripts[f] = nil
            states[f] = nil
            enqueue(f)
        }
        revision += 1
        pump()
    }

    func retry(_ file: URL) { enqueue(file.standardizedFileURL); pump() }

    func downloadModel() {
        guard let locale, modelState == .needed else { return }
        modelState = .downloading(0)
        Task {
            do {
                try await Transcriber.install(locale) { fraction in
                    Task { @MainActor in if case .downloading = self.modelState { self.modelState = .downloading(fraction) } }
                }
                await checkModel()
            } catch {
                modelState = .unavailable(error.localizedDescription)
            }
        }
    }

    func checkModel() async {
        guard SpeechTranscriber.isAvailable else { modelState = .unavailable(TranscribeError.unavailable.localizedDescription); return }
        guard let found = await Transcriber.locale(for: localeID) else {
            locale = nil
            modelState = .unavailable("That language isn't available for transcription.")
            return
        }
        locale = found
        switch await Transcriber.status(found) {
        case .installed: modelState = .ready
        case .unsupported: modelState = .unavailable(TranscribeError.unsupported(localeName).localizedDescription)
        default: if case .downloading = modelState {} else { modelState = .needed }
        }
        pump()
    }

    private func isComputerSound(_ file: URL) -> Bool { file.lastPathComponent.hasPrefix("Computer Sound") }

    private func enqueue(_ file: URL) {
        let f = file.standardizedFileURL
        guard !queue.contains(f) else { return }
        if case .working = states[f] { return }
        states[f] = .queued
        queue.append(f)
    }

    /// Starts the next file when the model is ready and nothing is running.
    private func pump() {
        guard worker == nil, modelState == .ready, let locale else { return }
        guard let index = queue.firstIndex(where: { sources.contains($0) }) else { queue.removeAll(); return }
        let file = queue.remove(at: index)
        let computer = includeComputerSound
        states[file] = .working(0)
        worker = Task {
            let choice = await Transcriber.speechTrack(file, computerSound: computer)
            switch choice {
            case .none: self.states[file] = .noAudio
            case .computerSound: self.states[file] = .computerSound
            case .track(let track):
                do {
                    let made = try await Transcriber.run(file, track: track, locale: locale) { fraction in
                        Task { @MainActor in if case .working = self.states[file] { self.states[file] = .working(fraction) } }
                    }
                    made.save(for: file)
                    self.transcripts[file] = made
                    self.states[file] = .done
                    self.revision += 1
                    NSLog("demo it: transcribed %@ — %d words, %d untimed, %d unworded sounds", file.lastPathComponent,
                          made.words.count, made.untimed, made.sounds.count)
                } catch {
                    NSLog("demo it: transcription of %@ failed: %@", file.lastPathComponent, String(describing: error))
                    self.states[file] = .failed(error.localizedDescription)
                }
            }
            self.worker = nil
            self.measure()
            self.pump()
        }
    }
}

// MARK: - Words in edit time

/// A token in the transcript as it reads in the edit: a word, a pause, or a word that was cut.
struct WordToken: Identifiable, Equatable {
    enum Kind: Equatable { case word, pause, cut }
    let id: String
    let kind: Kind
    var text: String
    var file: URL?
    /// The word's place in its source transcript.
    var index = -1
    /// The key a spelling change is saved under.
    var key = ""
    var filler = false
    var confidence: Double?
    /// Edit time in seconds. A cut word sits where it would come back: `start` and `end` are that point.
    var start: Double
    var end: Double
    /// Which placement (clip or sound item) it reads in, for paragraph breaks.
    var paragraph: Int
    /// From a main-row clip: cut words from those can be restored.
    var main = false
    /// The word's source times, for restoring.
    var sourceStart = 0.0
    var sourceEnd = 0.0
}

enum TranscriptLayout {
    struct Placement {
        let file: URL
        let start: Int
        let first: Int
        let end: Int
        let main: Bool
        let label: String
    }

    /// Where each source's sound plays: main clips with their own sound, then sound items.
    static func placements(_ edit: Edit) -> [Placement] {
        var out: [Placement] = []
        var start = 0
        for (i, clip) in edit.clips.enumerated() {
            if !clip.audio.detached {
                out.append(Placement(file: clip.file.standardizedFileURL, start: start, first: clip.first, end: clip.end, main: true, label: "Clip \(i + 1)"))
            }
            start += clip.count
        }
        var narration = 0, sound = 0
        for item in edit.sounds.sorted(by: { $0.start < $1.start }) {
            if item.narration { narration += 1 } else { sound += 1 }
            out.append(Placement(file: item.file.standardizedFileURL, start: item.start, first: item.first, end: item.end, main: false,
                                 label: item.narration ? "Narration \(narration)" : "Sound \(sound)"))
        }
        return out.sorted { ($0.start, $0.main ? 0 : 1) < ($1.start, $1.main ? 0 : 1) }
    }

    static func key(_ file: URL, _ word: TranscriptWord) -> String { "\(file.path)@\(Int((word.heardStart * 1000).rounded()))" }

    /// The transcript in edit order. Pauses of at least `pause` seconds between words become tokens.
    static func tokens(edit: Edit, transcripts: [URL: SourceTranscript], pause: Double, cut showCut: Bool = true) -> [WordToken] {
        let fps = Double(frameRate)
        let places = placements(edit)
        var live: [(order: Double, token: WordToken)] = []
        var used: [URL: Set<Int>] = [:]
        for (p, place) in places.enumerated() {
            guard let transcript = transcripts[place.file] else { continue }
            for (i, word) in transcript.words.enumerated() {
                let mid = (word.start + word.end) / 2 * fps
                guard mid >= Double(place.first), mid < Double(place.end) else { continue }
                let s = max(Double(place.start), Double(place.start) + word.start * fps - Double(place.first)) / fps
                let e = min(Double(place.start + place.end - place.first), Double(place.start) + word.end * fps - Double(place.first)) / fps
                let k = key(place.file, word)
                if place.main { used[place.file, default: []].insert(i) }
                let token = WordToken(id: "\(place.file.path)#\(i)#\(p)", kind: .word, text: edit.wordText[k] ?? word.text,
                                      file: place.file, index: i, key: k, filler: Fillers.isFiller(word.text),
                                      confidence: word.confidence, start: s, end: max(s, e), paragraph: p, main: place.main,
                                      sourceStart: word.start, sourceEnd: word.end)
                live.append((s, token))
            }
        }
        live.sort { $0.order < $1.order }
        var all = live
        if showCut {
            // Words of a main-row source that no clip shows: placed before the clip that resumes after
            // them, or after the last one when they come at the end.
            var mainClips: [URL: [(start: Int, first: Int, end: Int, p: Int)]] = [:]
            for (p, place) in places.enumerated() where place.main {
                mainClips[place.file, default: []].append((place.start, place.first, place.end, p))
            }
            for (file, clips) in mainClips {
                guard let transcript = transcripts[file] else { continue }
                let shown = used[file] ?? []
                for (i, word) in transcript.words.enumerated() where !shown.contains(i) {
                    let mid = (word.start + word.end) / 2 * fps
                    let anchor: (Double, Int)
                    if let next = clips.filter({ Double($0.first) >= mid }).min(by: { $0.first < $1.first }) {
                        anchor = (Double(next.start) / fps - 0.001 + Double(i) * 1e-7, next.p)
                    } else if let prev = clips.filter({ Double($0.end) <= mid }).max(by: { $0.end < $1.end }) {
                        anchor = (Double(prev.start + prev.end - prev.first) / fps - 0.0005 + Double(i) * 1e-7, prev.p)
                    } else { continue }
                    let k = key(file, word)
                    let at = Double(Int((anchor.0 * fps).rounded())) / fps
                    let token = WordToken(id: "\(file.path)#\(i)#cut", kind: .cut, text: edit.wordText[k] ?? word.text, file: file,
                                          index: i, key: k, filler: Fillers.isFiller(word.text), confidence: word.confidence,
                                          start: at, end: at, paragraph: anchor.1, main: true,
                                          sourceStart: word.start, sourceEnd: word.end)
                    all.append((anchor.0, token))
                }
            }
            all.sort { $0.order < $1.order }
        }
        // Pauses go just before the word that ends them.
        var out: [WordToken] = []
        var lastEnd: Double?
        for item in all {
            if item.token.kind == .word {
                if let lastEnd, item.token.start - lastEnd >= pause {
                    let frame = Int((lastEnd * fps).rounded())
                    out.append(WordToken(id: "pause@\(frame)", kind: .pause, text: String(format: "%.1fs", item.token.start - lastEnd),
                                         start: lastEnd, end: item.token.start, paragraph: item.token.paragraph))
                }
                lastEnd = max(lastEnd ?? 0, item.token.end)
            }
            out.append(item.token)
        }
        return out
    }

    /// Edit frames to remove for a run of tokens, first to last: from the first word's start to the last's
    /// end, taking a short gap after it too so the next word follows on naturally.
    static func cutRange(_ run: [WordToken], in tokens: [WordToken]) -> (Int, Int)? {
        let fps = Double(frameRate)
        let live = run.filter { $0.kind != .cut }
        guard let first = live.first, let last = live.last,
              let lastIndex = tokens.firstIndex(where: { $0.id == last.id }),
              let firstIndex = tokens.firstIndex(where: { $0.id == first.id }) else { return nil }
        let next = tokens[(lastIndex + 1)...].first { $0.kind == .word }
        let previous = tokens[..<firstIndex].last { $0.kind == .word }
        var start = first.start
        var end = last.end
        if last.kind == .pause { end = last.end } else if let next {
            let gap = next.start - last.end
            end = gap <= 0.35 ? next.start : last.end + 0.12
        }
        if first.kind == .pause { start = first.start }
        var a = Int((start * fps).rounded(.down))
        var b = Int((end * fps).rounded(.up))
        if let previous { a = max(a, Int((previous.end * fps).rounded(.up))) }
        if let next { b = min(b, Int((next.start * fps).rounded(.down))) }
        if first.kind == .pause, last.kind == .pause, run.count == 1 {
            // Only a pause: shorten it to a breath rather than run the words together.
            let keep = Int((0.2 * fps).rounded())
            a = Int((first.start * fps).rounded(.up)) + keep / 2
            b = Int((first.end * fps).rounded(.down)) - keep / 2
        }
        return b > a ? (a, b) : nil
    }
}

// MARK: - Ripple

extension Edit {
    /// Removes edit frames `a..<b` from every track and closes the gap: main clips are cut, items after
    /// the gap move up, items across it get shorter, and overlay clips and sounds across it are cut in two
    /// so they stay in sync. Recorded input follows the clips on its own.
    mutating func rippleDelete(_ a: Int, _ b: Int) {
        let length = b - a
        guard length > 0, a >= 0 else { return }
        // Main row.
        var clips: [Clip] = []
        var continued: [UUID: UUID] = [:]   // a clip cut across → the piece after the cut
        var start = 0
        for clip in self.clips {
            let s = start, e = start + clip.count
            start = e
            if e <= a || s >= b { clips.append(clip); continue }
            var head: Clip?
            if s < a {
                var h = clip
                h.end = clip.first + (a - s)
                h.audio.fadeOut = 0
                head = h
                clips.append(h)
            }
            if e > b {
                var t = clip
                if head != nil { t.id = UUID() }
                t.first = clip.first + (b - s)
                t.audio.fadeIn = 0
                continued[clip.id] = t.id
                clips.append(t)
            }
        }
        self.clips = clips
        func squeeze(_ f: Int, _ e: Int) -> (Int, Int)? {
            let nf = f < a ? f : (f < b ? a : f - length)
            let ne = e <= a ? e : (e < b ? a : e - length)
            return ne > nf ? (nf, ne) : nil
        }
        var removed: Set<EditorModel.Selection> = []
        zooms = zooms.compactMap { z in
            guard let r = squeeze(z.first, z.end) else { removed.insert(.zoom(z.id)); return nil }
            var z = z; z.first = r.0; z.end = r.1; return z
        }
        texts = texts.compactMap { t in
            guard let r = squeeze(t.first, t.end) else { removed.insert(.text(t.id)); return nil }
            var t = t; t.first = r.0; t.end = r.1; return t
        }
        captions = captions.compactMap { c in
            guard let r = squeeze(c.first, c.end) else { removed.insert(.caption(c.id)); return nil }
            var c = c; c.first = r.0; c.end = r.1; return c
        }
        // When a whole step is cut away, the step after it lands on the same frame: the later one still has
        // its video, so it's the one that stays, with its words.
        let moved = chapters.sorted { $0.start < $1.start }.map { c -> Chapter in
            func at(_ f: Int) -> Int { f < a ? f : (f < b ? a : f - length) }
            var c = c
            let still = c.still.map { at(c.start + $0) }
            c.start = at(c.start)
            c.still = still.map { max(0, $0 - c.start) }
            return c
        }
        chapters = moved.enumerated().compactMap { i, c in
            if i + 1 < moved.count, moved[i + 1].start == c.start { removed.insert(.chapter(c.id)); return nil }
            return c
        }
        // Overlay clips: cut in two across the gap, the second piece linked to the clip that continues.
        var layerTail: [UUID: UUID] = [:]
        var layers: [LayerClip] = []
        for layer in self.layers {
            if layer.stop <= a { layers.append(layer); continue }
            if layer.start >= b { var l = layer; l.start -= length; layers.append(l); continue }
            var head = false
            if layer.start < a {
                var h = layer
                h.end = layer.first + (a - layer.start)
                h.audio.fadeOut = 0
                layers.append(h)
                head = true
            }
            if layer.stop > b {
                var t = layer
                if head { t.id = UUID(); layerTail[layer.id] = t.id }
                t.first = layer.first + (b - layer.start)
                t.start = a
                t.audio.fadeIn = 0
                if let linked = layer.linkedClip { t.linkedClip = continued[linked] ?? linked }
                layers.append(t)
            }
            if !head && layer.stop <= b { removed.insert(.layer(layer.id)) }
        }
        self.layers = layers
        var sounds: [SoundClip] = []
        for item in self.sounds {
            if item.stop <= a { sounds.append(item); continue }
            if item.start >= b { var s = item; s.start -= length; sounds.append(s); continue }
            var head = false
            if item.start < a {
                var h = item
                h.end = item.first + (a - item.start)
                h.audio.fadeOut = 0
                sounds.append(h)
                head = true
            }
            if item.stop > b {
                var t = item
                if head { t.id = UUID() }
                t.first = item.first + (b - item.start)
                t.start = a
                t.audio.fadeIn = 0
                if let linked = item.linkedLayer { t.linkedLayer = layerTail[linked] ?? linked }
                sounds.append(t)
            }
            if !head && item.stop <= b { removed.insert(.sound(item.id)) }
        }
        self.sounds = sounds
        let gone = Set(self.layers.map(\.id))
        for i in self.sounds.indices where self.sounds[i].linkedLayer.map({ !gone.contains($0) }) == true { self.sounds[i].linkedLayer = nil }
        groups = groups.map { $0.filter { !removed.contains($0) } }.filter { $0.count > 1 }
    }

    /// Opens `length` frames at edit frame `p` on every track but the main row, which the caller lengthens:
    /// items from `p` on move later, and zooms, text and captions across it get longer.
    mutating func rippleOpen(at p: Int, length: Int) {
        guard length > 0 else { return }
        func open(_ f: Int, _ e: Int) -> (Int, Int) { f >= p ? (f + length, e + length) : (e > p ? (f, e + length) : (f, e)) }
        for i in zooms.indices { (zooms[i].first, zooms[i].end) = open(zooms[i].first, zooms[i].end) }
        for i in texts.indices { (texts[i].first, texts[i].end) = open(texts[i].first, texts[i].end) }
        for i in captions.indices { (captions[i].first, captions[i].end) = open(captions[i].first, captions[i].end) }
        for i in chapters.indices {
            // The screenshot stays on the same picture when frames come back between it and the step's start.
            if let still = chapters[i].still {
                let shot = chapters[i].start + still
                if shot >= p && (chapters[i].start < p || chapters[i].start == 0) { chapters[i].still = still + length }
            }
            if chapters[i].start >= p && chapters[i].start > 0 { chapters[i].start += length }
        }
        for i in layers.indices where layers[i].start >= p { layers[i].start += length }
        for i in sounds.indices where sounds[i].start >= p { sounds[i].start += length }
    }

    /// Captions made from the transcript (not retyped) take the words that are still in their time.
    mutating func refreshCaptionText(_ tokens: [WordToken]) {
        let fps = Double(frameRate)
        captions = captions.compactMap { c in
            guard c.auto else { return c }
            let words = tokens.filter { $0.kind == .word && ($0.start + $0.end) / 2 * fps >= Double(c.first) && ($0.start + $0.end) / 2 * fps < Double(c.end) }
            guard !words.isEmpty else { return nil }
            var c = c
            c.text = words.map(\.text).joined(separator: " ")
            return c
        }
    }
}

// MARK: - Editing by words

extension EditorModel {
    /// The sources whose speech the transcript shows.
    var speechSources: [URL] {
        edit.clips.filter { !$0.audio.detached }.map(\.file) + edit.sounds.map(\.file)
    }

    func transcriptTokens(pause: Double, cut: Bool = true) -> [WordToken] {
        TranscriptLayout.tokens(edit: edit, transcripts: transcripts.transcripts, pause: pause, cut: cut)
    }

    /// Cuts edit ranges from every track in one undo step, then refreshes captions made from the words.
    /// - Parameter auto: removing pauses or fillers. The pieces it leaves then change together (see `changesTogether`).
    func rippleCut(_ ranges: [(Int, Int)], what: String, auto: Bool = false, note: String = "") {
        guard !locked.contains(.video) else { noteInactive(.video); status = "Unlock the Video track to cut."; return }
        let merged = Self.merge(ranges)
        guard !merged.isEmpty else { status = "Nothing to cut there."; return }
        let total = merged.reduce(0) { $0 + $1.1 - $1.0 }
        player.pause()
        let store = transcripts.transcripts
        change { edit in
            if auto { edit.autoCut = true } else if edit.autoCut == nil, edit.madeCuts.isEmpty { edit.autoCut = false }
            for (a, b) in merged.reversed() { edit.rippleDelete(a, b) }
            edit.refreshCaptionText(TranscriptLayout.tokens(edit: edit, transcripts: store, pause: .infinity, cut: false))
        }
        validateAfterRipple()
        seek(min(merged.first!.0, max(0, edit.count - 1)))
        let message = "Cut \(what) · \(String(format: "%.1f", Double(total) / Double(frameRate))) s" + note
        status = message
        AccessibilityNotification.Announcement(message).post()
    }

    /// What cutting these would take out, with the edges found in the sound.
    func plan(_ run: [WordToken], in tokens: [WordToken]) -> PlannedCut? {
        TranscriptLayout.plan(run, in: tokens, edit: edit, transcripts: transcripts.transcripts, maps: transcripts.maps)
    }

    static func merge(_ ranges: [(Int, Int)]) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        for r in ranges.filter({ $0.1 > $0.0 }).sorted(by: { $0.0 < $1.0 }) {
            if let last = out.last, r.0 <= last.1 { out[out.count - 1].1 = max(last.1, r.1) } else { out.append(r) }
        }
        return out
    }

    func validateAfterRipple() {
        let all = selectedSet.filter { item in
            switch item {
            case .clip(let id): edit.clips.contains { $0.id == id }
            case .zoom(let id): edit.zooms.contains { $0.id == id }
            case .text(let id): edit.texts.contains { $0.id == id }
            case .caption(let id): edit.captions.contains { $0.id == id }
            case .layer(let id): edit.layers.contains { $0.id == id }
            case .sound(let id): edit.sounds.contains { $0.id == id }
            case .chapter(let id): edit.chapters.contains { $0.id == id }
            case .input: true
            }
        }
        if all.count != selectedSet.count { setSelection(nil, extra: []) }
    }

    /// Cuts the words and pauses among `run` (cut words in it are skipped).
    func cutWords(_ run: [WordToken], in tokens: [WordToken]) {
        guard let cut = plan(run, in: tokens) else { status = "Nothing to cut there."; return }
        let words = run.filter { $0.kind == .word }.count
        let pauses = run.filter { $0.kind == .pause }.count
        let what = words > 0 ? "\(words) word\(words == 1 ? "" : "s")" : "\(pauses) pause\(pauses == 1 ? "" : "s")"
        rippleCut([cut.range], what: what, note: cut.joined ? ". The words run together there, so listen to the cut." : "")
    }

    /// Brings cut words back, by lengthening the clip beside them. Cut words not from a main clip can't
    /// come back this way; ⌘Z still undoes their cut.
    func restoreWords(_ run: [WordToken]) {
        let cut = run.filter { $0.kind == .cut && $0.main && $0.file != nil }
        guard !cut.isEmpty else { status = "Select a crossed-out word to bring it back."; return }
        guard !locked.contains(.video) else { noteInactive(.video); status = "Unlock the Video track to restore."; return }
        var next = edit
        // Last first: each restore moves what comes after it.
        for range in restoreRanges(cut).reversed() { next.restore(range.file, range.first, range.end) }
        checkpoint()
        edit = next
        let store = transcripts.transcripts
        edit.refreshCaptionText(TranscriptLayout.tokens(edit: edit, transcripts: store, pause: .infinity, cut: false))
        let stillCut = Set(TranscriptLayout.tokens(edit: edit, transcripts: store, pause: .infinity).filter { $0.kind == .cut }.map(\.key))
        let restored = cut.filter { !stillCut.contains($0.key) }.count
        let message = restored == 0 ? "Couldn't restore that word." : "Restored \(restored) word\(restored == 1 ? "" : "s")"
        status = message
        AccessibilityNotification.Announcement(message).post()
    }

    /// The source frames that bring these cut words back, a run of neighbours at a time. All that was cut comes back
    /// with the last of its words; otherwise only the words asked for, up to the quiet around them.
    private func restoreRanges(_ cut: [WordToken]) -> [(file: URL, first: Int, end: Int)] {
        let fps = Double(frameRate)
        var out: [(file: URL, first: Int, end: Int)] = []
        for (file, tokens) in Dictionary(grouping: cut, by: { $0.file! }) {
            guard let transcript = transcripts.transcript(for: file) else { continue }
            let words = transcript.words
            let map = transcripts.maps[file]
            let clips = edit.clips.filter { $0.file.standardizedFileURL == file && !$0.audio.detached }
            func shown(_ i: Int) -> Bool {
                let mid = (words[i].start + words[i].end) / 2 * fps
                return clips.contains { mid >= Double($0.first) && mid < Double($0.end) }
            }
            let length = clips.first.flatMap { sourceLengths[$0.file] } ?? Int((transcript.duration * fps).rounded(.down))
            var runs: [[Int]] = []
            for i in tokens.map(\.index).sorted() where words.indices.contains(i) {
                if let last = runs.last?.last, i == last + 1 { runs[runs.count - 1].append(i) } else { runs.append([i]) }
            }
            for run in runs {
                let a = run.first!, b = run.last!
                let mid = (words[a].start + words[a].end) / 2 * fps
                // What was cut here runs from the clip before to the clip after.
                let low = clips.map(\.end).filter { Double($0) <= mid }.max(), high = clips.map(\.first).filter { Double($0) >= mid }.min()
                var first: Int, end: Int
                if a == 0 || shown(a - 1), let low { first = low } else {
                    let e = map.map { CutPlanner(map: $0).edges(before: a > 0 ? words[a - 1] : nil, cut: [words[a]], after: nil) }
                    let quiet = e.map { a > 0 ? max($0.lastEnd, $0.cutFrom - 0.06) : $0.cutFrom - 0.06 } ?? words[a].start - 0.05
                    first = max(low ?? 0, Int((quiet * fps).rounded(.down)))
                }
                if b == words.count - 1 || shown(b + 1), let high { end = high } else {
                    let e = map.map { CutPlanner(map: $0).edges(before: nil, cut: [words[b]], after: b + 1 < words.count ? words[b + 1] : nil) }
                    let quiet = e.map { b + 1 < words.count ? min($0.nextStart, $0.cutTo + 0.06) : $0.cutTo + 0.06 } ?? words[b].end + 0.05
                    end = min(high ?? length, Int((quiet * fps).rounded(.up)))
                }
                first = max(0, first); end = min(end, max(length, first))
                if end > first { out.append((file, first, end)) }
            }
        }
        // In edit order, so the later ones can go first.
        func place(_ r: (file: URL, first: Int, end: Int)) -> Int {
            edit.clips.firstIndex { $0.file.standardizedFileURL == r.file && $0.first >= r.end } ?? edit.clips.count
        }
        return out.sorted { (place($0), $0.first) < (place($1), $1.first) }
    }
}

extension Edit {
    /// Brings source frames `first..<end` back beside the clip they were cut from, on every track that was cut there.
    mutating func restore(_ file: URL, _ first: Int, _ end: Int) {
        let same = clips.indices.filter { clips[$0].file.standardizedFileURL == file && !clips[$0].audio.detached }
        if let a = same.filter({ clips[$0].end <= first }).max(by: { clips[$0].end < clips[$1].end }) {
            let from = clips[a].end, id = clips[a].id
            let p = start(of: a + 1), next = a + 1 < clips.count ? clips[a + 1].id : nil
            openTail(a, end - from)
            // Joined back into one where nothing is missing any more.
            if a + 1 < clips.count, clips[a + 1].id == next { joinPieces(a) }
            // Words before these stay cut.
            if first - from > 0, clips.contains(where: { $0.id == id }) { rippleDelete(p, p + first - from) }
        } else if let b = same.filter({ clips[$0].first >= end }).min(by: { clips[$0].first < clips[$1].first }) {
            let to = clips[b].first, p = start(of: b)
            openHead(b, to - first)
            if to - end > 0 { rippleDelete(p + end - first, p + to - first) }
        }
    }
}
