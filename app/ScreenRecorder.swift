@preconcurrency import AVFoundation
import ScreenCaptureKit

// MARK: - Screen recorder

/// Receives everything a capture stream sends and writes it to one movie per clip. The stream runs for the whole
/// recording; clips start and end within it, each at an exact moment on the stream's clock.
///
/// demo it writes the files itself, rather than with `SCRecordingOutput`, because that marks every window with
/// macOS's sharing icon, takes many seconds to save, mixes the mic and the Mac's sound into one track, and
/// crashes macOS's recording service when several clips save at once.
final class ScreenRecorder: NSObject, SCStreamOutput, @unchecked Sendable {
    /// Samples arrive here and are written from here, so nothing on it may wait.
    let queue = DispatchQueue(label: "demo it screen recorder", qos: .userInitiated)
    /// The microphone's loudest sample in each buffer, for the level meter. Set before the stream starts.
    nonisolated(unsafe) var level: (Float) -> Void = { _ in }
    /// Called on the main actor when the file being recorded breaks. The stream carries on.
    nonisolated(unsafe) var failed: (@MainActor (ClipWriter, Error?) -> Void)?

    // The rest is only touched on `queue`.
    private var clock = CMClockGetHostTimeClock()
    /// The clip being recorded, and ended ones waiting for their last samples or their file.
    private var clips: [ClipWriter] = []
    /// The last picture the stream sent. A still screen sends no more, so the next clip starts with this one.
    private var latest: CMSampleBuffer?
    private var timer: DispatchSourceTimer?

    /// Forgets the last stream's picture. Call before a new stream starts and when one has stopped.
    func reset() { queue.sync { latest = nil } }

    /// Call once a stream has started: its samples are stamped with this clock.
    func follow(_ stream: SCStream) {
        let clock = stream.synchronizationClock ?? CMClockGetHostTimeClock()
        queue.sync { self.clock = clock }
    }

    /// Ends the clip being recorded, if any, and starts `next`, if any, at one moment, which it returns (on the
    /// host's clock). `saved` is called for `next` once its file is finished or has failed.
    @discardableResult
    func cut(to next: ClipWriter?, saved: (@MainActor (ClipWriter) -> Void)? = nil) -> CMTime {
        // Nothing is being written while this runs, so no sample can fall between the two clips.
        queue.sync {
            let now = CMClockGetTime(clock)
            for clip in clips where !clip.hasEnd { clip.end(at: now) }
            if let next {
                next.begin(at: now, opener: latest)
                next.settled = { [weak self, weak next] error in
                    self?.queue.async {
                        guard let self, let next else { return }
                        let wasCurrent = !next.hasEnd
                        next.release()
                        self.clips.removeAll { $0 === next }
                        let failed = self.failed
                        Task { @MainActor in
                            if wasCurrent { failed?(next, error) }
                            saved?(next)
                        }
                    }
                }
                clips.append(next)
            }
            startTimer()
            return CMSyncConvertTime(now, from: clock, to: CMClockGetHostTimeClock())
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        take(sample, type)
    }

    private func take(_ sample: CMSampleBuffer, _ type: SCStreamOutputType) {
        guard sample.isValid, sample.presentationTimeStamp.isNumeric else { return }
        switch type {
        case .screen:
            guard Self.isComplete(sample) else { return }
            // Out of order: a newer picture is already in.
            if let latest, sample.presentationTimeStamp <= latest.presentationTimeStamp { return }
            for clip in clips { clip.picture(sample) }
            latest = sample
        case .microphone:
            level(AudioLevel.peak(sample))
            for clip in clips { clip.sound(sample, mic: true) }
        case .audio:
            for clip in clips { clip.sound(sample, mic: false) }
        @unknown default:
            return
        }
        clips.forEach { $0.closeIfDone(now: CMClockGetTime(clock)) }
    }

    /// Idle, blank and suspended samples have no new picture.
    private static func isComplete(_ sample: CMSampleBuffer) -> Bool {
        guard sample.imageBuffer != nil,
              let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = list.first?[.status] as? Int else { return false }
        return SCFrameStatus(rawValue: raw) == .complete
    }

    /// Keeps files going when nothing arrives: a still screen, a mic that stopped, or a stream that ended.
    private func startTimer() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = CMClockGetTime(self.clock)
            self.clips.forEach { $0.tick(now: now) }
            if self.clips.isEmpty { self.timer?.cancel(); self.timer = nil }
        }
        self.timer = timer
        timer.resume()
    }
}

// MARK: - One clip's file

/// Writes one clip: its picture, and the mic and the Mac's sound as separate tracks, the mic first. The file covers
/// exactly the clip's time: it opens with the picture already on screen, holds the last one to its end, and
/// gaps in a sound are silent, so everything in it is where it happened.
///
/// Made on the main actor before the clip starts, because starting an encoder takes a moment. After that,
/// everything runs on the recorder's queue.
final class ClipWriter: @unchecked Sendable {
    let url: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput?
    private let mic: SoundTrack?
    private let system: SoundTrack?
    private var start = CMTime.invalid
    private var end = CMTime.invalid
    var hasEnd: Bool { end.isValid }
    /// Called once, from any queue, when the file is finished (nil) or has failed.
    var settled: ((Error?) -> Void)?

    private enum State { case ready, writing, closing, closed }
    private var state = State.ready
    /// The picture on screen when the clip started, until it's written.
    private var opener: CMSampleBuffer?
    private var opened = false
    private var last: CMSampleBuffer?
    private var lastTime = CMTime.invalid
    /// A picture the encoder had no room for yet. A newer one replaces it.
    private var waiting: CMSampleBuffer?
    private var sawPictureAfterEnd = false
    private var pictures = 0, held = 0, dropped = 0, late = 0

    /// A still screen is written again this often, so the file keeps growing and a crash loses little.
    private static let hold = 0.5
    /// Pictures and sound arrive this much after they happened, at most.
    private static let delay = 0.3
    /// A picture is written again this long before the clip's end, so the end can be sought to.
    private static let lastFrame = CMTime(value: 1, timescale: 60)

    /// - Parameter size: the picture's size in pixels, or nil for sound alone.
    init(url: URL, size: (width: Int, height: Int)?, mic: Bool, system: Bool) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Written in pieces, so a crash or a power cut leaves a file that plays up to its last piece.
        writer.movieFragmentInterval = CMTime(value: 2, timescale: 1)
        writer.initialMovieFragmentInterval = CMTime(value: 1, timescale: 1)
        self.mic = mic ? SoundTrack(name: "mic", bitRate: 160_000) : nil
        self.system = system ? SoundTrack(name: "computer sound", bitRate: 192_000) : nil
        if let size {
            video = AVAssetWriterInput(mediaType: .video, outputSettings: Self.videoSettings(width: size.width, height: size.height, for: writer))
            video?.expectsMediaDataInRealTime = true
        } else {
            video = nil
        }
        // The mic is always the first sound track; `RecordedSound.micTrack` says so beside the clip.
        for input in [self.mic?.input, self.system?.input, video].compactMap({ $0 }) {
            guard writer.canAdd(input) else { throw CaptureError.cantWrite }
            writer.add(input)
        }
        guard writer.startWriting() else { throw writer.error ?? CaptureError.cantWrite }
    }

    /// Removes the file of a clip that never started.
    func discard() { if state == .ready { state = .closed; writer.cancelWriting() } }

    /// The largest size the H.264 hardware encoder takes. Past it, encoding falls to 35 pictures a second or fewer.
    static func fitting(width: Int, height: Int) -> (width: Int, height: Int) {
        let scale = min(1, 4096 / Double(max(width, height)))
        return (max(2, Int(Double(width) * scale) / 2 * 2), max(2, Int(Double(height) * scale) / 2 * 2))
    }

    /// Constant quality: it spends little on a still screen and what small text needs on a busy one. Encoders that
    /// can't do that (Intel Macs, very large pictures) get a bit rate instead. Asking one for it raises an exception.
    private static func videoSettings(width: Int, height: Int, for writer: AVAssetWriter) -> [String: Any] {
        func settings(_ rate: [String: Any]) -> [String: Any] {
            [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
             AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                         AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                         AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
             AVVideoCompressionPropertiesKey: rate.merging([
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: 60, AVVideoMaxKeyFrameIntervalDurationKey: 2,
                // Reordering keeps several of the stream's few picture buffers waiting in the encoder.
                AVVideoAllowFrameReorderingKey: false,
             ]) { a, _ in a }]
        }
        let quality = settings([AVVideoQualityKey: 0.85])
        return writer.canApply(outputSettings: quality, forMediaType: .video) ? quality
            : settings([AVVideoAverageBitRateKey: max(6_000_000, width * height * 4)])
    }

    // MARK: Time

    fileprivate func begin(at time: CMTime, opener: CMSampleBuffer?) {
        start = time
        if video != nil { self.opener = opener }
        mic?.next = time
        system?.next = time
        state = .writing
        writer.startSession(atSourceTime: time)
    }

    fileprivate func end(at time: CMTime) { end = time }

    /// Called about 20 times a second.
    fileprivate func tick(now: CMTime) {
        guard state == .writing || state == .closing else { return }
        writeWaiting()
        // Nothing new has come, so what was on screen before is what the clip starts with.
        if (now - start).seconds > Self.delay { open() }
        if state == .writing, !hasEnd {
            if let last, opened, (now - lastTime).seconds > Self.hold + Self.delay {
                held += 1
                put(last, at: now - CMTime(seconds: Self.delay, preferredTimescale: 600))
            }
            mic?.keepUp(to: now)
            system?.keepUp(to: now)
        }
        mic?.flush()
        system?.flush()
        guard checkWriter() else { return }
        closeIfDone(now: now)
    }

    // MARK: Picture

    fileprivate func picture(_ sample: CMSampleBuffer) {
        guard state == .writing, video != nil else { return }
        let time = sample.presentationTimeStamp
        if time < start {
            if !opened { opener = sample }
            return
        }
        if !opened, opener == nil { opener = sample }
        open()
        if hasEnd, time >= end { sawPictureAfterEnd = true; return }
        put(sample, at: time)
        _ = checkWriter()
    }

    private func open() {
        guard !opened, let first = opener else { return }
        opened = true
        opener = nil
        put(first, at: start)
    }

    private func put(_ sample: CMSampleBuffer, at time: CMTime) {
        guard !lastTime.isValid || time > lastTime else {
            // The opening picture is often the clip's first one too.
            if time != lastTime { late += 1 }
            return
        }
        guard let stamped = time == sample.presentationTimeStamp ? sample : sample.restamped(time) else { return }
        writeWaiting()
        if waiting != nil { dropped += 1 }
        waiting = stamped
        last = sample
        lastTime = time
        writeWaiting()
    }

    private func writeWaiting() {
        guard let sample = waiting, let video, video.isReadyForMoreMediaData, writer.status == .writing else { return }
        waiting = nil
        if video.append(sample) { pictures += 1 }
    }

    // MARK: Sound

    fileprivate func sound(_ sample: CMSampleBuffer, mic isMic: Bool) {
        guard state == .writing else { return }
        (isMic ? mic : system)?.take(sample, from: start, to: end)
        _ = checkWriter()
    }

    // MARK: Closing

    /// Closes the file once everything up to its end is in, or can't be coming any more.
    fileprivate func closeIfDone(now: CMTime) {
        guard hasEnd, state == .writing || state == .closing else { return }
        if state == .writing {
            let allIn = (video == nil || sawPictureAfterEnd) && (mic?.reaches(end) ?? true) && (system?.reaches(end) ?? true)
            guard allIn || (now - end).seconds > Self.delay else { return }
            state = .closing
            open()
            if let last, end - lastTime > Self.lastFrame + Self.lastFrame {
                held += 1
                put(last, at: end - Self.lastFrame)
            }
            mic?.finish(at: end)
            system?.finish(at: end)
        }
        writeWaiting()
        mic?.flush()
        system?.flush()
        guard checkWriter() else { return }
        // The encoder is behind: try again shortly, for up to 10 seconds.
        let emptied = waiting == nil && (mic?.isFlushed ?? true) && (system?.isFlushed ?? true)
        guard emptied || (now - end).seconds > 10 else { return }
        state = .closed
        [video, mic?.input, system?.input].forEach { $0?.markAsFinished() }
        writer.endSession(atSourceTime: end)
        let began = CMClockGetTime(CMClockGetHostTimeClock())
        writer.finishWriting { [self] in
            let took = (CMClockGetTime(CMClockGetHostTimeClock()) - began).seconds
            let error = writer.status == .completed ? nil : writer.error ?? CaptureError.cantWrite
            log(took: took, error: error)
            settle(error)
        }
    }

    /// False once the file has broken. Says so once.
    private func checkWriter() -> Bool {
        guard writer.status == .failed else { return true }
        guard state != .closed else { return false }
        state = .closed
        log(took: 0, error: writer.error)
        settle(writer.error)
        return false
    }

    private func settle(_ error: Error?) {
        settled?(error)
        settled = nil
    }

    /// Gives the stream its picture buffers back.
    fileprivate func release() {
        opener = nil
        last = nil
        waiting = nil
    }

    private func log(took: Double, error: Error?) {
        let length = end.isValid && start.isValid ? (end - start).seconds : 0
        let sounds = [mic, system].compactMap { $0?.summary }.joined()
        NSLog("demo it: %@: %.2f s, %d pictures (%d held), %d dropped, %d late%@, finished in %.2f s%@", url.lastPathComponent, length,
              pictures, held, dropped, late, sounds, took,
              error.map { " — failed: \($0.localizedDescription) (\(($0 as NSError).domain) \(($0 as NSError).code))" } ?? "")
    }
}

// MARK: - One sound in a clip

/// One sound source's track. Every buffer becomes 32-bit float stereo, cut to the clip's exact start and end, and
/// time with no sound is filled with silence. Readers can then count samples from the start of the track.
private final class SoundTrack {
    let input: AVAssetWriterInput
    private let name: String
    /// Where the sound written so far ends.
    var next = CMTime.invalid
    /// The device's rate, from its first buffer. The encoder converts it to 48 kHz, but can't follow a change.
    private var rate = 0.0
    private var format: CMAudioFormatDescription?
    private var pending: [CMSampleBuffer] = []
    private var lastStamp = CMTime.invalid
    private var filled = 0.0, lost = 0.0

    /// A step in time smaller than this is a device's normal jitter.
    private static let jitter = 0.02
    /// Sound this late isn't coming.
    private static let patience = 1.0

    init(name: String, bitRate: Int) {
        self.name = name
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: bitRate,
        ])
        input.expectsMediaDataInRealTime = true
    }

    func reaches(_ end: CMTime) -> Bool { next >= end - CMTime(value: 1, timescale: 1000) }
    var isFlushed: Bool { pending.isEmpty }
    var summary: String { String(format: ", %@ %.2f s silent-filled, %.2f s lost", name, filled, lost) }

    func take(_ sample: CMSampleBuffer, from start: CMTime, to end: CMTime) {
        let stamp = sample.presentationTimeStamp
        guard !lastStamp.isValid || stamp > lastStamp, !end.isValid || stamp < end,
              let source = PCM(sample), source.count > 0 else { return }
        if rate == 0 { setRate(source.rate) }
        let sound = source.rate == rate ? source : source.resampled(to: rate)
        guard sound.count > 0 else { return }
        // Leave out what's before the clip or already written, and what's after its end.
        var from = max(stamp, start)
        if (next - from).seconds > Self.jitter { from = next }
        let skip = max(0, Int(((from - stamp).seconds * rate).rounded()))
        let keep = end.isValid ? min(sound.count, Int(((end - stamp).seconds * rate).rounded())) : sound.count
        lastStamp = stamp
        guard skip < keep else { return }
        let begins = skip == 0 ? stamp : from
        if (begins - next).seconds > Self.jitter { fill(to: begins) }
        add(sound.samples[(skip * 2)..<(keep * 2)], at: begins)
    }

    /// Fills in for a source that has stopped sending, so the other tracks aren't held up waiting for it.
    func keepUp(to now: CMTime) {
        let due = now - CMTime(seconds: Self.patience, preferredTimescale: 48_000)
        guard (due - next).seconds > 0.5 else { return }
        if rate == 0 { setRate(48_000) }
        fill(to: due)
    }

    func finish(at end: CMTime) {
        if rate == 0 { setRate(48_000) }
        if (end - next).seconds > 0.0005 { fill(to: end) }
    }

    func flush() {
        while !pending.isEmpty, input.isReadyForMoreMediaData {
            if !input.append(pending.removeFirst()) { pending = []; return }
        }
    }

    private func fill(to time: CMTime) {
        filled += (time - next).seconds
        while (time - next).seconds * rate >= 1 {
            let count = min(Int(rate), Int(((time - next).seconds * rate).rounded()))
            add(ArraySlice(repeating: 0, count: count * 2), at: next)
        }
    }

    private func add(_ samples: ArraySlice<Float>, at time: CMTime) {
        let count = samples.count / 2
        next = time + CMTime(value: CMTimeValue(count), timescale: CMTimeScale(rate))
        // Ten seconds or more behind means the disk or the encoder has stalled for good.
        guard pending.count < 1000, let buffer = PCM.buffer(samples, format: format, at: time) else {
            lost += Double(count) / rate
            return
        }
        pending.append(buffer)
        flush()
    }

    private func setRate(_ new: Double) {
        rate = new
        format = PCM.stereo(rate: new)
    }
}

/// Sound as interleaved stereo floats.
private struct PCM {
    let rate: Double
    var samples: [Float]
    var count: Int { samples.count / 2 }

    /// Reads whatever layout the device uses. Mono goes to both sides; more than two inputs are added together,
    /// since a voice is usually on only one of them.
    init?(_ sample: CMSampleBuffer) {
        guard let format = sample.formatDescription, let layout = format.audioStreamBasicDescription,
              layout.mFormatID == kAudioFormatLinearPCM, layout.mSampleRate > 0 else { return nil }
        let frames = sample.numSamples, channels = Int(layout.mChannelsPerFrame)
        let isFloat = layout.mFormatFlags & kAudioFormatFlagIsFloat != 0, bits = Int(layout.mBitsPerChannel)
        guard frames > 0, channels > 0 else { return nil }
        var wide = [[Float]](repeating: [], count: 0)
        try? sample.withAudioBufferList { list, _ in
            for buffer in list {
                guard let data = buffer.mData else { continue }
                let inside = max(1, Int(buffer.mNumberChannels))
                let width = Int(buffer.mDataByteSize) / max(1, frames * inside)
                guard width > 0 else { continue }
                for channel in 0..<inside {
                    var one = [Float](repeating: 0, count: frames)
                    for i in 0..<frames {
                        let p = data + (i * inside + channel) * width
                        switch (isFloat, bits) {
                        case (true, 32): one[i] = p.loadUnaligned(as: Float.self)
                        case (true, 64): one[i] = Float(p.loadUnaligned(as: Double.self))
                        case (false, 16): one[i] = Float(p.loadUnaligned(as: Int16.self)) / 32_768
                        case (false, 24) where width == 3:
                            let b = p.assumingMemoryBound(to: UInt8.self)
                            one[i] = Float(Int32(bitPattern: UInt32(b[0]) << 8 | UInt32(b[1]) << 16 | UInt32(b[2]) << 24) >> 8) / 8_388_608
                        case (false, 24), (false, 32): one[i] = Float(p.loadUnaligned(as: Int32.self)) / 2_147_483_648
                        default: break
                        }
                    }
                    wide.append(one)
                }
            }
        }
        guard !wide.isEmpty else { return nil }
        rate = layout.mSampleRate
        samples = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            if wide.count == 2 {
                samples[2 * i] = wide[0][i]
                samples[2 * i + 1] = wide[1][i]
            } else {
                let sum = max(-1, min(1, wide.reduce(Float(0)) { $0 + $1[i] }))
                samples[2 * i] = sum
                samples[2 * i + 1] = sum
            }
        }
    }

    private init(rate: Double, samples: [Float]) { self.rate = rate; self.samples = samples }

    /// Straight lines between samples. Only for a device that changes its rate partway through a clip.
    func resampled(to new: Double) -> PCM {
        let length = Int((Double(count) * new / rate).rounded())
        var out = [Float](repeating: 0, count: length * 2)
        for i in 0..<length {
            let at = Double(i) * rate / new
            let a = min(count - 1, Int(at)), b = min(count - 1, a + 1), part = Float(at - Double(a))
            for side in 0..<2 { out[2 * i + side] = samples[2 * a + side] * (1 - part) + samples[2 * b + side] * part }
        }
        return PCM(rate: new, samples: out)
    }

    static func stereo(rate: Double) -> CMAudioFormatDescription? {
        let layout = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        return try? CMAudioFormatDescription(audioStreamBasicDescription: layout)
    }

    static func buffer(_ samples: ArraySlice<Float>, format: CMAudioFormatDescription?, at time: CMTime) -> CMSampleBuffer? {
        guard let format, !samples.isEmpty else { return nil }
        let bytes = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        let copied = samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        }
        guard copied == noErr else { return nil }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: samples.count / 2,
                                                             presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &buffer)
        return buffer
    }
}

private extension CMSampleBuffer {
    /// The same picture at another time. The picture itself isn't copied.
    func restamped(_ time: CMTime) -> CMSampleBuffer? {
        try? CMSampleBuffer(copying: self, withNewTiming: [CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)])
    }
}
