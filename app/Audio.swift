@preconcurrency import AVFoundation
import AppKit
import SwiftUI

// MARK: - Model

/// How a clip's sound plays in the edit. The recording isn't changed.
struct ClipAudio: Codable, Equatable, Sendable {
    /// Decibels, −60 to +12. 0 plays it as recorded.
    var volume: Double = 0
    var muted = false
    /// Seconds.
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    /// The sound was detached into its own item on the Audio track; the clip itself plays silent.
    var detached = false

    static let range: ClosedRange<Double> = -60...12

    /// The linear gain AVFoundation wants.
    var gain: Float { muted || detached ? 0 : Float(pow(10, volume / 20)) }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 0
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        fadeIn = try c.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0
        fadeOut = try c.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0
        detached = try c.decodeIfPresent(Bool.self, forKey: .detached) ?? false
    }

    /// "−6 dB, fade in 0.5 s", for VoiceOver and tooltips.
    var spoken: String {
        if detached { return "detached" }
        if muted { return "muted" }
        var parts = [volume == 0 ? "0 dB" : String(format: "%@%.0f dB", volume > 0 ? "+" : "−", abs(volume))]
        if fadeIn > 0 { parts.append(String(format: "fade in %.1f s", fadeIn)) }
        if fadeOut > 0 { parts.append(String(format: "fade out %.1f s", fadeOut)) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Mix

/// Volume ramps for one span of a composition audio track: the clip's level, with its fades.
/// The whole span is covered by ramps (a flat one in the middle): a bare `setVolume` point glides
/// towards the next ramp's start value instead of holding. Ramps can't overlap, so a fade longer than
/// half the clip is shortened.
func addVolume(_ parameters: AVMutableAudioMixInputParameters, audio: ClipAudio, master: Float, start: Int, frames: Int) {
    let gain = audio.gain * master
    let length = Double(frames) / Double(frameRate)
    let fadeIn = min(audio.fadeIn, length / 2), fadeOut = min(audio.fadeOut, length / 2)
    let begin = time(start)
    let finish = time(start + frames)
    let held = begin + CMTime(seconds: fadeIn, preferredTimescale: 6000)
    let release = finish - CMTime(seconds: fadeOut, preferredTimescale: 6000)
    if fadeIn > 0 {
        parameters.setVolumeRamp(fromStartVolume: 0, toEndVolume: gain, timeRange: CMTimeRange(start: begin, end: held))
    }
    if release > held {
        parameters.setVolumeRamp(fromStartVolume: gain, toEndVolume: gain, timeRange: CMTimeRange(start: held, end: release))
    }
    if fadeOut > 0 {
        parameters.setVolumeRamp(fromStartVolume: gain, toEndVolume: 0, timeRange: CMTimeRange(start: release, end: finish))
    }
}

// MARK: - Levels

enum AudioLevel {
    /// The loudest sample in an engine buffer (always float).
    nonisolated static func peak(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData else { return 0 }
        let stride = buffer.stride, frames = Int(buffer.frameLength)
        var top: Float = 0
        let lists = buffer.format.isInterleaved ? 1 : Int(buffer.format.channelCount)
        for c in 0..<lists {
            let p = channels[c]
            for i in 0..<(frames * (buffer.format.isInterleaved ? stride : 1)) { top = max(top, abs(p[i])) }
        }
        return min(1, top)
    }

    /// The loudest sample in a buffer of PCM audio, 0–1.
    /// Reads the samples in place in whatever PCM layout the device uses (float or integer,
    /// interleaved or one buffer per channel), since microphones deliver their own native format.
    nonisolated static func peak(_ sample: CMSampleBuffer) -> Float {
        guard let description = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM else { return 0 }
        var listSize = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: &listSize, bufferListOut: nil,
                                                                bufferListSize: 0, blockBufferAllocator: nil,
                                                                blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
        guard listSize > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sample, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: listSize, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &block) == noErr else { return 0 }
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let bits = Int(asbd.mBitsPerChannel)
        var top: Float = 0
        for buffer in UnsafeMutableAudioBufferListPointer(list) {
            guard let data = buffer.mData else { continue }
            let bytes = Int(buffer.mDataByteSize)
            switch (isFloat, bits) {
            case (true, 32):
                let p = data.bindMemory(to: Float.self, capacity: bytes / 4)
                for i in 0..<(bytes / 4) { top = max(top, abs(p[i])) }
            case (true, 64):
                let p = data.bindMemory(to: Double.self, capacity: bytes / 8)
                for i in 0..<(bytes / 8) { top = max(top, Float(abs(p[i]))) }
            case (false, 16):
                let p = data.bindMemory(to: Int16.self, capacity: bytes / 2)
                for i in 0..<(bytes / 2) { top = max(top, abs(Float(p[i])) / 32768) }
            case (false, 32):
                let p = data.bindMemory(to: Int32.self, capacity: bytes / 4)
                for i in 0..<(bytes / 4) { top = max(top, abs(Float(p[i])) / 2_147_483_648) }
            case (false, 24):
                let p = data.bindMemory(to: UInt8.self, capacity: bytes)
                var i = 0
                while i + 2 < bytes {
                    let v = Int32(bitPattern: UInt32(p[i]) << 8 | UInt32(p[i + 1]) << 16 | UInt32(p[i + 2]) << 24) >> 8
                    top = max(top, abs(Float(v)) / 8_388_608)
                    i += 3
                }
            default:
                continue
            }
        }
        return min(1, top)
    }
}

/// Listens to the chosen microphone while the capture bar is open, for the level meter. While recording,
/// ScreenCaptureKit's own microphone samples feed it instead (`take`), so the device isn't opened twice.
///
/// Uses an AVAudioEngine input tap on the chosen Core Audio device, in the device's own format (the
/// engine hands the tap 32-bit float whatever the hardware sends), so no format conversion can fail.
@MainActor
final class MicMeter: NSObject, ObservableObject {
    /// 0–1, decaying.
    @Published private(set) var level: Float = 0
    private var engine: AVAudioEngine?
    private var lastPublish = Date.distantPast

    func start(deviceID: String) {
        stop()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let engine = AudioDevices.inputEngine(uid: deviceID) else { return }
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        NSLog("demo it: mic meter on %@: %@", deviceID, format.description)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            let peak = AudioLevel.peak(buffer)
            Task { @MainActor in self?.take(peak) }
        }
        do {
            engine.prepare()
            try engine.start()
            self.engine = engine
        } catch {
            input.removeTap(onBus: 0)
            NSLog("demo it: mic meter couldn't start: %@", error.localizedDescription)
        }
    }

    func stop() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        level = 0
    }

    private var loudest: Float = 0
    private var fullScale = 0
    private var held: Float = 0

    func take(_ peak: Float) {
        loudest = max(loudest, peak)
        if peak >= 0.99 { fullScale += 1 }
        // Rise at once, fall gently; publish about 20 times a second.
        held = max(peak, held * 0.85)
        let now = Date()
        if now.timeIntervalSince(lastPublish) >= 0.05 {
            lastPublish = now
            level = held
        }
    }

    /// The loudest sample, and how many buffers hit full scale, since the last read.
    func read() -> (peak: Float, clips: Int) {
        defer { loudest = 0; fullScale = 0 }
        return (loudest, fullScale)
    }
}

enum AudioDevices {
    /// An audio engine whose input is the given microphone, or nil when it can't be opened.
    @MainActor static func inputEngine(uid: String) -> AVAudioEngine? {
        guard !uid.isEmpty, let device = coreAudioID(uid: uid) else { return nil }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        guard let unit = input.audioUnit else { return nil }
        var id = device
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { NSLog("demo it: couldn't select microphone %@ (%d)", uid, status); return nil }
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return nil }
        return engine
    }

    /// The Core Audio device for an AVCaptureDevice unique ID (they're the same UID string).
    static func coreAudioID(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), pointer, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    static var microphones: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }
}

/// A small horizontal level meter. With Reduce Motion it doesn't animate, it just shows the level.
struct LevelMeter: View {
    let level: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Show it in decibels-ish so quiet speech still moves the bar.
        let db = 20 * log10(max(0.0001, Double(level)))
        let fill = max(0, min(1, (db + 50) / 50))
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.12))
                Capsule().fill(fill > 0.9 ? Brand.recordText : fill > 0.7 ? Color.yellow : Brand.live)
                    .frame(width: max(0, g.size.width * fill))
            }
        }
        .frame(width: 44, height: 5)
        .animation(reduceMotion ? nil : .linear(duration: 0.08), value: fill)
        .accessibilityElement()
        .accessibilityLabel("Microphone level")
        .accessibilityValue(fill < 0.05 ? "silent" : "\(Int(fill * 100)) percent")
    }
}

// MARK: - Waveforms

enum Waveform {
    /// The loudest sample in each 1/30 s of the file, all audio tracks mixed, 0–1. Empty when it has no sound.
    nonisolated static func peaks(_ url: URL) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else { return [] }
        let wrapped = UncheckedTracks(asset: asset, tracks: tracks)
        return await onReader { read(wrapped.asset, wrapped.tracks) }
    }

    /// Reading decodes the whole file and blocks while it waits for samples, so it runs on its own
    /// queue, one file at a time. On Swift's shared task threads, a project with many files filled every
    /// thread with waiting reads and nothing else could run: no picture, thumbnails or playback.
    nonisolated private static let readerQueue = DispatchQueue(label: "demo it.waveforms", qos: .utility)

    nonisolated private static func onReader<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in readerQueue.async { done.resume(returning: work()) } }
    }

    /// The same, one list per audio track, in the file's track order.
    nonisolated static func trackPeaks(_ url: URL) async -> [[Float]] {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return [] }
        let wrapped = UncheckedTracks(asset: asset, tracks: tracks)
        return await onReader { wrapped.tracks.map { read(wrapped.asset, [$0]) } }
    }

    /// Several tracks are read one by one and their peaks merged.
    nonisolated private static func read(_ asset: AVURLAsset, _ tracks: [AVAssetTrack]) -> [Float] {
        let each = tracks.map { readTrack(asset, $0) }
        let length = each.map(\.count).max() ?? 0
        return (0..<length).map { i in each.map { i < $0.count ? $0[i] : 0 }.max() ?? 0 }
    }

    /// One track decoded straight to mono floats. This uses a track output, not an audio-mix output:
    /// the mix output renders through an offline audio queue, and when that queue can't start (the
    /// console shows "AudioQueueObject … _Start: Error (-4)") it waits forever for samples.
    /// A watchdog cancels a read that delivers nothing for 15 s, so a stuck file gives a flat line.
    nonisolated private static func readTrack(_ asset: AVURLAsset, _ track: AVAssetTrack) -> [Float] {
        guard let reader = try? AVAssetReader(asset: asset) else { return [] }
        let rate = 48_000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        let progress = ReadProgress()
        let watch = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        watch.schedule(deadline: .now() + 15, repeating: 15)
        watch.setEventHandler {
            if progress.take() == 0 {
                NSLog("demo it: waveform read of %@ stalled; cancelled", asset.url.lastPathComponent)
                reader.cancelReading()
            }
        }
        watch.resume()
        defer { watch.cancel() }
        let perFrame = Int(rate) / Int(frameRate)
        var peaks: [Float] = []
        var current: Float = 0
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            progress.add()
            guard let block = sample.dataBuffer else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                              dataPointerOut: &pointer) == noErr, let pointer else { continue }
            pointer.withMemoryRebound(to: Float.self, capacity: length / 4) { floats in
                for i in 0..<(length / 4) {
                    current = max(current, abs(floats[i]))
                    count += 1
                    if count == perFrame { peaks.append(min(1, current)); current = 0; count = 0 }
                }
            }
        }
        if count > 0 { peaks.append(min(1, current)) }
        return peaks
    }
}

/// Samples delivered since the watchdog last looked.
private final class ReadProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.lock(); count += 1; lock.unlock() }
    func take() -> Int { lock.lock(); defer { count = 0; lock.unlock() }; return count }
}

/// An asset and its tracks handed to the reader queue; only that queue touches them afterwards.
private struct UncheckedTracks: @unchecked Sendable {
    let asset: AVURLAsset
    let tracks: [AVAssetTrack]
}

// MARK: - Recorded sound sidecar

/// Written beside each clip as `Clip 01.audio.json`: which sound sources were recorded, when the mic
/// was muted, and which of the file's sound tracks is the mic, so a mute never silences system audio.
struct RecordedSound: Codable {
    var mic: Bool
    var system: Bool
    /// [start, end] in seconds from the clip's start.
    var mutes: [[Double]]
    /// [seconds, loudest sample 0–1] four times a second. Older recordings only.
    var micLevels: [[Double]]
    /// Which of the file's sound tracks is the mic. Nil in older recordings, where the levels tell.
    var track: Int?

    /// Reads the sidecar, or the older `Clip 01.mute.json` (spans only).
    static func load(for clip: URL) -> RecordedSound? {
        let url = clip.deletingPathExtension().appendingPathExtension("audio.json")
        if let data = try? Data(contentsOf: url), let sound = try? JSONDecoder().decode(RecordedSound.self, from: data) { return sound }
        let old = clip.deletingPathExtension().appendingPathExtension("mute.json")
        if let data = try? Data(contentsOf: old), let spans = try? JSONDecoder().decode([[Double]].self, from: data) {
            return RecordedSound(mic: true, system: false, mutes: spans, micLevels: [])
        }
        return nil
    }

    var spans: [ClosedRange<Double>] { mutes.compactMap { $0.count == 2 && $0[1] > $0[0] ? $0[0]...$0[1] : nil } }

    /// Which audio track is the mic, from per-track peaks (30 per second). Nil means every track is.
    func micTrack(in tracks: [[Float]]) -> Int? {
        guard mic, system, tracks.count > 1 else { return nil }
        if let track, tracks.indices.contains(track) { return track }
        guard micLevels.count >= 8 else { return 0 }
        func db(_ v: Double) -> Double { 20 * log10(max(0.0001, v)) }
        let logged = micLevels.map { db($0[1]) }
        var best = 0, bestScore = -Double.infinity
        for (k, peaks) in tracks.enumerated() {
            // The track's loudest sample in each quarter second the mic level was logged for.
            let theirs = micLevels.map { point -> Double in
                let end = Int(point[0] * Double(frameRate)), start = max(0, end - Int(frameRate) / 4)
                guard start < min(end, peaks.count) else { return db(0) }
                return db(Double(peaks[start..<min(end, peaks.count)].max() ?? 0))
            }
            let score = correlation(logged, theirs)
            if score > bestScore { bestScore = score; best = k }
        }
        return best
    }

    private func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let n = Double(a.count)
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var num = 0.0, da = 0.0, db = 0.0
        for i in a.indices { num += (a[i] - ma) * (b[i] - mb); da += (a[i] - ma) * (a[i] - ma); db += (b[i] - mb) * (b[i] - mb) }
        return da > 0 && db > 0 ? num / (da * db).squareRoot() : -1
    }
}

/// The spans to leave silent in one source, and on which audio track (nil: all of them).
struct SourceSilence: Equatable {
    var spans: [ClosedRange<Double>]
    var track: Int?
}

// MARK: - Timeline

/// The Audio track: each main clip's sound under its video, as a waveform. Click selects the clip;
/// the small handles at the top corners drag its fade in and fade out.
struct AudioLane: View {
    @ObservedObject var model: EditorModel
    let look: BlockLook

    var body: some View {
        let starts = model.edit.starts
        ZStack(alignment: .topLeading) {
            // A clip whose sound was unlinked draws nothing here: its sound is now the item in its place.
            ForEach(Array(model.edit.clips.enumerated()).filter { look.shows(.clip($1.id), starts[$0], starts[$0] + $1.count) }, id: \.element.id) { index, clip in
                if !clip.audio.detached {
                    AudioBlock(model: model, look: look, index: index, clip: clip, start: starts[index], peaks: model.waveform(clip.file)).equatable()
                }
            }
            let lanes = model.soundLanes.row
            ForEach(model.edit.sounds.filter { look.shows(.sound($0.id), $0.start, $0.stop) }) { item in
                let row = lanes[item.id] ?? 0
                let name = item.narration ? "Narration" : "Sound"
                RangeBlock(model: model, look: look, selection: .sound(item.id), track: .audio,
                           first: item.start, end: item.stop, title: name, detail: item.audio.muted ? "muted" : "",
                           trailing: item.file.deletingPathExtension().lastPathComponent, style: .raised,
                           symbol: item.narration ? "mic.fill" : "waveform",
                           spoken: "\(name), \(item.audio.spoken)",
                           wave: SoundWave(peaks: model.waveform(item.file), first: item.first, count: item.count, audio: item.audio),
                           linked: item.linkedLayer != nil).equatable()
                    .offset(y: CGFloat(row + 1) * TimelinePanel.row + 4)
            }
        }
        .opacity(model.hidden.contains(.audio) ? 0.35 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Audio track")
    }
}

/// A sound item's waveform, on the same decibel scale as the clip sound row.
struct SoundWave: View, Equatable {
    let peaks: [Float]?
    let first: Int
    let count: Int
    let audio: ClipAudio

    var body: some View {
        Canvas { context, size in
            guard let peaks, !peaks.isEmpty, count > 0 else { return }
            let gain = Double(min(2, audio.gain))
            let seconds = Double(count) / Double(frameRate)
            let mid = size.height / 2
            var path = Path()
            var px: CGFloat = 0
            while px < size.width {
                let f = first + Int(px / size.width * CGFloat(count))
                let t = Double(px / size.width) * seconds
                var envelope = 1.0
                if audio.fadeIn > 0 { envelope = min(envelope, t / audio.fadeIn) }
                if audio.fadeOut > 0 { envelope = min(envelope, (seconds - t) / audio.fadeOut) }
                let v = f < peaks.count ? Double(peaks[f]) * gain * max(0, envelope) : 0
                let level = max(0, min(1, (20 * log10(max(0.00001, v)) + 50) / 50))
                let h = max(0.5, CGFloat(level) * mid)
                path.addRect(CGRect(x: px, y: mid - h, width: 1, height: h * 2))
                px += 2
            }
            context.fill(path, with: .color(EditorModel.Track.audio.color.opacity(0.6)))
        }
        .allowsHitTesting(false)
    }
}

/// Like `RangeBlock`, it's given what it draws.
struct AudioBlock: View, @MainActor Equatable {
    let model: EditorModel
    let index: Int
    let clip: Clip
    let start: Int
    let peaks: [Float]?
    private let x: CGFloat, width: CGFloat
    private let selected: Bool, locked: Bool
    @State private var fadeStart: Double?
    @Environment(\.colorSchemeContrast) private var contrast

    init(model: EditorModel, look: BlockLook, index: Int, clip: Clip, start: Int, peaks: [Float]?) {
        self.model = model
        self.index = index
        self.clip = clip
        self.start = start
        self.peaks = peaks
        x = look.map.x(start)
        width = max(8, look.map.x(start + clip.count) - x)
        selected = model.selection == .clip(clip.id)
        locked = model.locked.contains(.audio)
    }

    static func == (a: AudioBlock, b: AudioBlock) -> Bool {
        a.model === b.model && a.index == b.index && a.clip == b.clip && a.start == b.start && a.x == b.x && a.width == b.width
            && a.selected == b.selected && a.locked == b.locked && a.peaks == b.peaks
    }

    var body: some View {
        let audio = clip.audio
        let seconds = Double(clip.count) / Double(frameRate)
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                guard let peaks, !peaks.isEmpty else { return }
                let gain = CGFloat(min(2, audio.gain))
                let mid = size.height / 2
                var path = Path()
                let step: CGFloat = 2
                var px: CGFloat = 0
                while px < size.width {
                    let f = clip.first + Int(px / size.width * CGFloat(clip.count))
                    let t = Double(px / size.width) * seconds
                    var envelope = 1.0
                    if audio.fadeIn > 0 { envelope = min(envelope, t / audio.fadeIn) }
                    if audio.fadeOut > 0 { envelope = min(envelope, (seconds - t) / audio.fadeOut) }
                    // Drawn on a decibel scale (−50 dB to 0), so quiet speech still shows.
                    let v = f < peaks.count ? Double(peaks[f]) * Double(gain) * max(0, envelope) : 0
                    let level = max(0, min(1, (20 * log10(max(0.00001, v)) + 50) / 50))
                    let h = max(0.5, CGFloat(level) * mid)
                    path.addRect(CGRect(x: px, y: mid - h, width: 1, height: h * 2))
                    px += step
                }
                context.fill(path, with: .color(EditorModel.Track.audio.color.opacity(audio.muted ? 0.3 : 0.85)))
                // The fade shape, as lines from silence up to the clip's level.
                var fades = Path()
                if audio.fadeIn > 0 {
                    let w = min(size.width / 2, CGFloat(audio.fadeIn / seconds) * size.width)
                    fades.move(to: CGPoint(x: 0, y: size.height)); fades.addLine(to: CGPoint(x: w, y: 1))
                }
                if audio.fadeOut > 0 {
                    let w = min(size.width / 2, CGFloat(audio.fadeOut / seconds) * size.width)
                    fades.move(to: CGPoint(x: size.width - w, y: 1)); fades.addLine(to: CGPoint(x: size.width, y: size.height))
                }
                context.stroke(fades, with: .color(.primary.opacity(0.7)), lineWidth: 1)
            }
            if peaks == nil {
                Text("Reading audio…").font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 8).padding(.top, 6)
            } else if peaks?.isEmpty == true {
                Text("No sound").font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 8).padding(.top, 6)
            }
            HStack(spacing: 4) {
                // Linked to its clip: moves, trims and deletes with it. Unlink Audio takes the mark away.
                Image(systemName: "link").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                if audio.muted { Image(systemName: "speaker.slash.fill").font(.system(size: 10)) }
            }
            .padding(5)
            .accessibilityHidden(true)
        }
        .frame(width: width, height: 26)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(contrast == .increased ? 0.4 : 0.15)))
        .clipShape(.rect(cornerRadius: 7))
        .selectionRing(selected)
        .overlay(alignment: .topLeading) { handle(fadeIn: true, width: width, seconds: seconds) }
        .overlay(alignment: .topTrailing) { handle(fadeIn: false, width: width, seconds: seconds) }
        .contentShape(Rectangle())
        .onTapGesture {
            if model.tool == .blade { return }
            model.selection = .clip(clip.id)
        }
        .contextMenu { AudioMenu(model: model, clip: clip) }
        .offset(x: x, y: 4)
        .help("Clip \(index + 1) audio: \(audio.spoken). Drag the corner handles to fade.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Clip \(index + 1) audio, linked")
        .accessibilityValue(peaks?.isEmpty == true ? "no sound" : audio.spoken)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.selection = .clip(clip.id) }
        .accessibilityAction(named: audio.muted ? "Unmute" : "Mute") { model.setClipAudio(clip.id) { $0.muted.toggle() } }
        .accessibilityAdjustableAction { direction in
            model.setClipAudio(clip.id) { $0.volume = min(ClipAudio.range.upperBound, max(ClipAudio.range.lowerBound, $0.volume + (direction == .increment ? 1 : -1))) }
        }
    }

    /// A small square at the top corner, inset by the fade's length; drag it sideways.
    private func handle(fadeIn: Bool, width: CGFloat, seconds: Double) -> some View {
        let value = fadeIn ? clip.audio.fadeIn : clip.audio.fadeOut
        let inset = min(width / 2, CGFloat(value / max(0.01, seconds)) * width)
        return RoundedRectangle(cornerRadius: 2)
            .fill(Color.white)
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.black.opacity(0.5)))
            .frame(width: 8, height: 8)
            .padding(4)
            .contentShape(Rectangle())
            .offset(x: fadeIn ? inset - 4 : -inset + 4)
            .opacity(locked ? 0 : 1)
            .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
                guard !model.locked.contains(.audio) else { return }
                if fadeStart == nil { fadeStart = value; model.checkpoint() }
                let perPoint = seconds / Double(max(1, width))
                let delta = Double(drag.translation.width) * perPoint * (fadeIn ? 1 : -1)
                let next = max(0, min(seconds / 2, (fadeStart ?? 0) + delta))
                let rounded = (next * 10).rounded() / 10
                model.setClipAudio(clip.id, undoable: false) { if fadeIn { $0.fadeIn = rounded } else { $0.fadeOut = rounded } }
            }.onEnded { _ in fadeStart = nil })
            .pointerStyle(.frameResize(position: fadeIn ? .leading : .trailing))
            .help(fadeIn ? "Fade in" : "Fade out")
            .accessibilityHidden(true)
    }
}

struct AudioMenu: View {
    @ObservedObject var model: EditorModel
    let clip: Clip

    var body: some View {
        Button(clip.audio.muted ? "Unmute Clip Audio" : "Mute Clip Audio") { model.setClipAudio(clip.id) { $0.muted.toggle() } }
            .disabled(clip.audio.detached)
        Button("Unlink Audio") { model.detachAudio(.clip(clip.id)) }.disabled(clip.audio.detached)
        Button("Reset Audio") { model.setClipAudio(clip.id) { let d = $0.detached; $0 = ClipAudio(); $0.detached = d } }.disabled(clip.audio == ClipAudio())
        Divider()
        Button("Select Clip") { model.selection = .clip(clip.id) }
        Divider()
        Button("Delete Audio", role: .destructive) { model.deleteClipAudio(clip.id) }.disabled(clip.audio.detached)
    }
}

// MARK: - Narration

/// Records narration from one microphone into a file per take, in the editor (no screen capture).
/// The engine runs for the whole session; `begin` and `end` open and close each take's file, so a
/// pause or a new take never restarts the device. Every buffer also feeds the level meter.
final class NarrationRecorder: @unchecked Sendable {
    private var engine: AVAudioEngine?
    private let lock = NSLock()
    private var file: AVAudioFile?
    var format: AVAudioFormat?

    /// Opens the mic and starts listening. `level` gets each buffer's peak, on the main actor.
    @MainActor func start(deviceID: String, level: @escaping @MainActor (Float) -> Void) throws {
        guard let engine = AudioDevices.inputEngine(uid: deviceID) else { throw NarrationError.noMicrophone }
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        self.format = format
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.write(buffer)
            let peak = AudioLevel.peak(buffer)
            Task { @MainActor in level(peak) }
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    nonisolated func write(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard let file else { return }
        do { try file.write(from: buffer) } catch { NSLog("demo it: narration write failed: %@", error.localizedDescription) }
    }

    /// Starts a take. AAC in an .m4a for mono and stereo mics; CAF (as recorded) for interfaces with more channels.
    func begin(_ url: URL) throws -> URL {
        guard let format else { throw NarrationError.noMicrophone }
        let made: AVAudioFile
        let target: URL
        if format.channelCount <= 2 {
            target = url.appendingPathExtension("m4a")
            made = try AVAudioFile(forWriting: target, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        } else {
            target = url.appendingPathExtension("caf")
            made = try AVAudioFile(forWriting: target, settings: format.settings, commonFormat: format.commonFormat,
                                   interleaved: format.isInterleaved)
        }
        lock.lock(); file = made; lock.unlock()
        return target
    }

    /// Ends the take; the file is complete once this returns.
    func end() {
        lock.lock(); file = nil; lock.unlock()
    }

    @MainActor func stop() {
        end()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }
}

enum NarrationError: LocalizedError {
    case noMicrophone
    var errorDescription: String? { "Choose a microphone to record narration." }
}

// MARK: - Inspector

/// Volume, mute and fades, for a main clip or an overlay.
struct AudioControls: View {
    let audio: ClipAudio
    let hasSound: Bool?
    let change: ((inout ClipAudio) -> Void) -> Void

    var body: some View {
        InspectorSection("Audio") {
            if hasSound == false {
                Text("This clip has no sound.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if audio.detached {
                Text("The sound is a separate item on the Audio track.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Toggle("Mute", isOn: Binding(get: { audio.muted }, set: { v in change { $0.muted = v } }))
            NumberField(label: "Volume", value: audio.volume, range: ClipAudio.range, unit: "decibels") { v in change { $0.volume = v } }
            HStack(spacing: 8) {
                NumberField(label: "Fade in", value: audio.fadeIn, range: 0...30, step: 0.1, unit: "seconds", format: { String(format: "%.1f", $0) }) { v in change { $0.fadeIn = v } }
                NumberField(label: "Fade out", value: audio.fadeOut, range: 0...30, step: 0.1, unit: "seconds", format: { String(format: "%.1f", $0) }) { v in change { $0.fadeOut = v } }
            }
            Button("Reset Audio") { change { let d = $0.detached; $0 = ClipAudio(); $0.detached = d } }.disabled(audio == ClipAudio())
        }
    }
}

// MARK: - Cuts

/// Short fades where the sound is cut, so joins don't click. AVFoundation's own volume ramps can't do this: it takes
/// about 25 ms to go from full to silent however short the ramp, which would eat into the words beside a cut. This
/// changes the samples as they play, in the one mix the preview and the export share.
final class CutFades: Sendable {
    /// Enough not to click, too short to hear.
    static let seconds = 0.005

    /// Edit times where a track's sound breaks off, and where it comes in again.
    private let outs: [Double], ins: [Double]

    init(outs: [Double], ins: [Double]) { self.outs = outs.sorted(); self.ins = ins.sorted() }

    func gain(at t: Double) -> Float {
        var g = 1.0
        // The first break at or after this moment, and the last start at or before it.
        let o = Self.count(outs, below: t)
        if o < outs.count, outs[o] - t < Self.seconds { g = (outs[o] - t) / Self.seconds }
        let i = Self.count(ins, below: t + 1e-9) - 1
        if i >= 0, t - ins[i] < Self.seconds { g = min(g, (t - ins[i]) / Self.seconds) }
        return Float(max(0, g))
    }

    /// Whether a stretch has anything to fade.
    private func touches(_ a: Double, _ b: Double) -> Bool {
        let o = Self.count(outs, below: a), i = Self.count(ins, below: a - Self.seconds)
        return (o < outs.count && outs[o] - Self.seconds < b) || (i < ins.count && ins[i] < b)
    }

    private static func count(_ list: [Double], below t: Double) -> Int {
        var lo = 0, hi = list.count
        while lo < hi { let m = (lo + hi) / 2; if list[m] < t { lo = m + 1 } else { hi = m } }
        return lo
    }

    /// A tap that applies the fades to one track.
    func tap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(Playing(self)).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in Unmanaged<Playing>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in
                Unmanaged<Playing>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().format = format.pointee
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                var range = CMTimeRange.zero
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, &range, framesOut) == noErr, range.start.isNumeric else { return }
                let me = Unmanaged<Playing>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let format = me.format, start = range.start.seconds, step = 1 / format.mSampleRate, n = framesOut.pointee
                guard format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32,
                      me.fades.touches(start, start + Double(n) * step) else { return }
                for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
                    guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let channels = Int(buffer.mNumberChannels)
                    for i in 0..<min(n, Int(buffer.mDataByteSize) / 4 / max(1, channels)) {
                        let g = me.fades.gain(at: start + Double(i) * step)
                        if g < 1 { for c in 0..<channels { samples[i * channels + c] *= g } }
                    }
                }
            })
        var made: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &made)
        if status != noErr { Unmanaged<Playing>.fromOpaque(callbacks.clientInfo!).release() }
        return made
    }

    /// One playing track's state.
    private final class Playing {
        let fades: CutFades
        var format = AudioStreamBasicDescription()
        init(_ fades: CutFades) { self.fades = fades }
    }
}
