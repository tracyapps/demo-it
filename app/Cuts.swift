import AVFoundation
import SwiftUI

// Where to cut speech. The transcriber's word times are on a 60 ms grid, usually report a word's start late and its
// end early, so a cut made from them alone takes sound off the words around it. Here the edges are looked for in the
// sound itself. The saved word times are left as they are: projects and captions are keyed by them.

// MARK: - The sound

/// How loud a source is every 5 ms, in decibels over its own room noise. It takes the louder of the plain level and
/// one with the high end lifted, so soft consonants (s, f, t, h) count as sound too.
struct SoundMap: Sendable {
    static let step = 0.005
    let over: [Float]
    /// Anything under this is the room.
    let quiet: Float

    init(over: [Float], quiet: Float) { self.over = over; self.quiet = quiet }

    /// From energy per 5 ms, plain and with the high end lifted.
    init(plain: [Float], lifted: [Float]) {
        func levels(_ e: [Float]) -> [Float] {
            e.indices.map { i in 10 * log10(max(1e-10, (e[i] + (i + 1 < e.count ? e[i + 1] : e[i])) / 2)) }
        }
        func rank(_ v: [Float], _ f: Double) -> Float { v.isEmpty ? 0 : v.sorted()[Int(Double(v.count - 1) * f)] }
        let bands = [levels(plain), levels(lifted)].map { band -> [Float] in
            let speech = rank(band, 0.95)
            // Digital silence isn't a room: what's 46 dB under the speech counts as quiet enough.
            let floor = max(rank(band, 0.1), speech - 46)
            return band.map { max(0, $0 - floor) }
        }
        over = zip(bands[0], bands[1]).map { max($0, $1) }
        quiet = min(12, max(6, rank(over, 0.95) * 0.25))
    }

    var duration: Double { Double(over.count) * Self.step }

    func level(_ t: Double) -> Float {
        let i = Int((t / Self.step - 1).rounded())
        return over.indices.contains(i) ? over[i] : 0
    }
    func loud(_ t: Double) -> Bool { level(t) >= quiet }
    /// Over 25 ms, so a dip is a real one.
    func smooth(_ t: Double) -> Float { (-2...2).reduce(0) { $0 + level(t + Double($1) * Self.step) } / 5 }
    func peak(_ a: Double, _ b: Double) -> Float {
        stride(from: a, through: max(a, b), by: Self.step).map(smooth).max() ?? 0
    }
    /// Whether a moment is a break people hear as one: the room, or well under the sound on both sides.
    func breaks(at t: Double) -> Bool {
        !loud(t) || smooth(t) <= min(peak(t - 0.15, t), peak(t, t + 0.15)) - 10
    }
    /// The quietest moment between two times, pulled gently towards `near`.
    func dip(from a: Double, to b: Double, near: Double) -> Double {
        guard b > a else { return a }
        return stride(from: a, through: b, by: Self.step).min {
            Double(smooth($0)) + 40 * abs($0 - near) < Double(smooth($1)) + 40 * abs($1 - near)
        } ?? a
    }
}

// MARK: - Word edges

/// The silence on both sides of what's cut, in source seconds: the kept word before ends at `lastEnd`, what's cut
/// sounds from `cutFrom` to `cutTo`, and the kept word after starts at `nextStart`. For a pause on its own, `cutFrom` and
/// `cutTo` leave a breath beside each word.
struct CutEdges: Equatable, Sendable {
    var lastEnd: Double, cutFrom: Double, cutTo: Double, nextStart: Double
    /// No clear break between the kept word and what's cut, so some of one stays with the other.
    var joinedBefore = false, joinedAfter = false
    var joined: Bool { joinedBefore || joinedAfter }
}

struct CutPlanner: Sendable {
    let map: SoundMap
    private var step: Double { SoundMap.step }

    /// Breath left beside a kept word when a pause is shortened.
    static let breath = 0.1
    /// The least silence left between two kept words, where there is that much.
    static let least = 0.12

    /// Where a kept word's sound ends when nothing with a word follows it before `limit`.
    func end(of word: TranscriptWord, limit: Double) -> (at: Double, joined: Bool) {
        var last = max(word.start + (word.end - word.start) * 0.3, word.end - 0.12)
        while last > word.start, !map.loud(last) { last -= step }
        if last <= word.start { return (min(word.end, limit), false) }
        var t = last
        while t < limit {
            t += step
            if map.loud(t) {
                // After a short hold, only a burst is still this word (the "t" of "but"). A longer sound is another one.
                if t - last > 0.045 {
                    var stop = t
                    while map.loud(stop), stop - t <= 0.11 { stop += step }
                    if stop - t > 0.1 { break }
                }
                last = t
            } else if t - last > 0.1 { break }
        }
        let end = last + step
        guard end > word.end + 0.35 || last >= limit - step else { return (end, false) }
        let at = map.dip(from: max(word.start, word.end - 0.06), to: max(word.end, min(word.end + 0.35, limit)), near: word.end + 0.05)
        // With no break to be found, all of the sound stays: better a bit of "um" than half a word.
        return map.breaks(at: at) ? (at, false) : (end, true)
    }

    /// Where a kept word's sound starts when nothing with a word comes before it after `limit`.
    func start(of word: TranscriptWord, limit: Double) -> (at: Double, joined: Bool) {
        var first = min(word.end, word.start + 0.1)
        while first < word.end, !map.loud(first) { first += step }
        if first >= word.end { return (max(word.start, limit), false) }
        var t = first
        while t > limit {
            t -= step
            if map.loud(t) { first = t } else if first - t > 0.07 { break }
        }
        let start = first - step
        guard start < word.start - 0.4 || first <= limit + step else { return (start, false) }
        let at = map.dip(from: min(word.start, max(word.start - 0.4, limit)), to: word.start + 0.05, near: word.start - 0.1)
        return map.breaks(at: at) ? (at, false) : (start, true)
    }

    /// The loudest steady part of a word, which is surely its own.
    func core(_ word: TranscriptWord) -> Double {
        let from = max(0, word.start - 0.1), to = max(word.start + 0.05, word.end - 0.15)
        return stride(from: from, through: to, by: step).max { map.smooth($0) < map.smooth($1) } ?? (word.start + word.end) / 2
    }

    /// The silence between two words that follow on from each other, or the quietest moment when there's none.
    private func between(_ a: TranscriptWord, _ b: TranscriptWord, from lower: Double, to upper: Double, exact: Bool) -> (Double, Double, Bool) {
        if b.start - a.end > 0.3 {
            let e = end(of: a, limit: b.start), s = start(of: b, limit: e.at)
            return (e.at, max(e.at, s.at), e.joined || s.joined)
        }
        let low = max(lower, b.start - (exact ? 0.12 : 0.33)), high = max(low, min(upper, b.start + (exact ? 0.05 : 0.12)))
        let at = map.dip(from: low, to: high, near: b.start - (exact ? 0.01 : 0.06))
        guard !map.loud(at) else {
            return (at, at, !map.breaks(at: at))
        }
        var from = at, to = at
        while from > lower, !map.loud(from - step) { from -= step }
        while to < upper, !map.loud(to + step) { to += step }
        // A burst right after a hold still belongs to the word before: "bu·t".
        var stop = to + step
        while stop < upper, map.loud(stop), stop - to <= 0.06 { stop += step }
        if !map.loud(stop), stop - to <= 0.055, !map.loud(stop + 0.02), stop + 0.02 < upper {
            from = stop; to = stop
            while to < upper, !map.loud(to + step) { to += step }
        }
        return (from, to, false)
    }

    /// The edges for cutting `cut` (nothing for a pause) from between two words. A side with no word there is nil.
    /// - Parameter exact: what's cut was measured in the sound, not reported by the transcriber.
    func edges(before: TranscriptWord?, cut: [TranscriptWord], after: TranscriptWord?, exact: Bool = false) -> CutEdges {
        guard let first = cut.first, let last = cut.last else {
            let e = before.map { end(of: $0, limit: after?.start ?? map.duration) } ?? (0, false)
            let s = after.map { start(of: $0, limit: e.0) } ?? (map.duration, false)
            // The breath left beside each word is only as long as it's quiet there.
            var from = e.0 + Self.breath, to = s.0 - Self.breath
            if let t = stride(from: e.0 + 2 * step, to: from, by: step).first(where: map.loud) { from = t - step }
            if let t = stride(from: s.0 - 2 * step, to: to, by: -step).first(where: map.loud) { to = t + step }
            return CutEdges(lastEnd: e.0, cutFrom: from, cutTo: to, nextStart: max(e.0, s.0), joinedBefore: e.1, joinedAfter: s.1)
        }
        let head = exact ? first.start + min(0.05, (first.end - first.start) / 2) : core(first)
        let tail = exact ? last.end - min(0.05, (last.end - last.start) / 2) : max(core(last), head)
        var out = CutEdges(lastEnd: 0, cutFrom: 0, cutTo: 0, nextStart: 0)
        if let before {
            let r = between(before, first, from: (before.start + before.end) / 2, to: head, exact: exact)
            (out.lastEnd, out.cutFrom, out.joinedBefore) = r
        } else {
            out.cutFrom = exact ? first.start : start(of: first, limit: 0).at
        }
        if let after {
            // Measured sounds end where they end; the word after starts late, so look back from it.
            let r = between(last, after, from: tail, to: (after.start + after.end) / 2, exact: false)
            (out.cutTo, out.nextStart, out.joinedAfter) = r
        } else {
            out.cutTo = exact ? last.end : end(of: last, limit: map.duration).at
            out.nextStart = map.duration
        }
        return out
    }

    /// Source frames to take out, from the edges. Kept words come first: what's left over from rounding to frames is
    /// silence, or a sliver of what was cut.
    static func frames(_ e: CutEdges, pause: Bool, hasBefore: Bool, hasAfter: Bool) -> (Int, Int) {
        let fps = Double(frameRate)
        func up(_ t: Double) -> Int { Int((t * fps - 0.001).rounded(.up)) }
        func down(_ t: Double) -> Int { Int((t * fps + 0.001).rounded(.down)) }
        if pause { return (max(up(e.lastEnd), up(e.cutFrom)), min(down(e.nextStart), down(e.cutTo))) }
        let gapBefore = e.cutFrom - e.lastEnd, gapAfter = e.nextStart - e.cutTo
        var a = down(e.cutFrom), b = up(e.cutTo)
        // The longer of the two silences stays, as the pause between the words it joins. The other goes, but for a breath.
        if hasBefore, hasAfter {
            if gapBefore >= gapAfter { b = max(b, down(e.nextStart - max(0.03, least - gapBefore))) }
            else { a = min(a, up(e.lastEnd + max(0.03, least - gapAfter))) }
        } else if hasBefore { b = up(e.cutTo + 0.12) }
        if hasBefore { a = max(a, up(e.lastEnd)) }
        if hasAfter { b = min(b, down(e.nextStart)) }
        return (a, b)
    }
}

// MARK: - Cuts in edit time

/// What a cut takes out of the edit, and whether it runs into a word beside it.
struct PlannedCut: Equatable {
    var first: Int, end: Int
    var joined = false
    var range: (Int, Int) { (first, end) }
}

extension TranscriptLayout {
    /// Edit frames to remove for a run of tokens, with the edges found in the sound. Falls back on the reported word
    /// times for a source that hasn't been measured.
    static func plan(_ run: [WordToken], in tokens: [WordToken], edit: Edit, transcripts: [URL: SourceTranscript],
                     maps: [URL: SoundMap]) -> PlannedCut? {
        let live = run.filter { $0.kind != .cut }
        guard let first = live.first, let last = live.last,
              let i = tokens.firstIndex(where: { $0.id == first.id }), let j = tokens.firstIndex(where: { $0.id == last.id }) else { return nil }
        let reported = cutRange(run, in: tokens).map { PlannedCut(first: $0.0, end: $0.1) }
        let words = live.filter { $0.kind == .word }
        let places = placements(edit)
        let previous = tokens[..<i].last { $0.kind == .word }, next = tokens[(j + 1)...].first { $0.kind == .word }
        func word(_ t: WordToken) -> TranscriptWord? {
            t.file.flatMap { transcripts[$0] }.flatMap { $0.words.indices.contains(t.index) ? $0.words[t.index] : nil }
        }
        // Each side is measured in the clip its words are in: they can be different clips, or different recordings.
        let headToken = words.first ?? previous ?? next, tailToken = words.last ?? next ?? previous
        guard let headToken, let tailToken, places.indices.contains(headToken.paragraph), places.indices.contains(tailToken.paragraph) else { return reported }
        let head = places[headToken.paragraph], tail = places[tailToken.paragraph]
        guard let headMap = maps[head.file], let tailMap = maps[tail.file] else { return reported }
        let before = previous.flatMap { $0.paragraph == headToken.paragraph ? word($0) : nil }
        let after = next.flatMap { $0.paragraph == tailToken.paragraph ? word($0) : nil }
        var a: Int, b: Int, joined = false
        if words.isEmpty {
            // A pause on its own.
            if headToken.paragraph == tailToken.paragraph {
                let e = CutPlanner(map: headMap).edges(before: before, cut: [], after: after)
                (a, b) = CutPlanner.frames(e, pause: true, hasBefore: true, hasAfter: true)
            } else {
                guard let before, let after else { return reported }
                a = Int(((CutPlanner(map: headMap).end(of: before, limit: Double(head.end) / Double(frameRate)).at + CutPlanner.breath) * Double(frameRate)).rounded(.up))
                b = Int(((CutPlanner(map: tailMap).start(of: after, limit: Double(tail.first) / Double(frameRate)).at - CutPlanner.breath) * Double(frameRate)).rounded(.down))
            }
            if before == nil { a = head.first }
            if after == nil { b = tail.end }
        } else {
            let cut = words.compactMap(word)
            guard cut.count == words.count, let one = cut.first, let end = cut.last else { return reported }
            if headToken.paragraph == tailToken.paragraph {
                let e = CutPlanner(map: headMap).edges(before: before, cut: [one, end], after: after)
                (a, b) = CutPlanner.frames(e, pause: false, hasBefore: before != nil, hasAfter: after != nil)
                joined = e.joined
            } else {
                let h = CutPlanner(map: headMap).edges(before: before, cut: [one], after: nil)
                let t = CutPlanner(map: tailMap).edges(before: nil, cut: [end], after: after)
                a = CutPlanner.frames(h, pause: false, hasBefore: before != nil, hasAfter: false).0
                b = CutPlanner.frames(t, pause: false, hasBefore: false, hasAfter: after != nil).1
                joined = h.joinedBefore || t.joinedAfter
            }
            // A pause picked along with the words goes too, down to a breath.
            let breath = Int(CutPlanner.breath * Double(frameRate))
            if first.kind == .pause, let previous, previous.paragraph == headToken.paragraph, let before {
                a = min(a, Int((CutPlanner(map: headMap).end(of: before, limit: one.start).at * Double(frameRate)).rounded(.up)) + breath)
            }
            if last.kind == .pause, let next, next.paragraph == tailToken.paragraph, let after {
                b = max(b, Int((CutPlanner(map: tailMap).start(of: after, limit: end.end).at * Double(frameRate)).rounded(.down)) - breath)
            }
        }
        // At a clip's own start or end, a bit of silence too short to be a pause goes with the words.
        let scrap = Int(0.35 * Double(frameRate))
        if before == nil, a - head.first < scrap { a = head.first }
        if after == nil, tail.end - b < scrap { b = tail.end }
        a = max(head.first, min(a, head.end)); b = max(tail.first, min(b, tail.end))
        let from = head.start + a - head.first, to = tail.start + b - tail.first
        guard to - from >= (words.isEmpty ? 3 : 1) else { return nil }
        return PlannedCut(first: from, end: to, joined: joined)
    }

    /// Edit frames to remove for a sound without a word: `sound` is its own start and end in the source.
    static func plan(sound: (Double, Double), in place: Placement, words: [TranscriptWord], map: SoundMap) -> PlannedCut? {
        let fps = Double(frameRate), mid = (sound.0 + sound.1) / 2
        func shown(_ w: TranscriptWord) -> Bool { let m = (w.start + w.end) / 2 * fps; return m >= Double(place.first) && m < Double(place.end) }
        let before = words.last { ($0.start + $0.end) / 2 < mid && shown($0) }, after = words.first { ($0.start + $0.end) / 2 >= mid && shown($0) }
        let it = TranscriptWord(text: "", start: sound.0, end: sound.1, heardStart: sound.0, heardEnd: sound.1)
        let e = CutPlanner(map: map).edges(before: before, cut: [it], after: after, exact: true)
        var (a, b) = CutPlanner.frames(e, pause: false, hasBefore: before != nil, hasAfter: after != nil)
        a = max(place.first, a); b = min(place.end, b)
        guard b > a else { return nil }
        return PlannedCut(first: place.start + a - place.first, end: place.start + b - place.first, joined: e.joined)
    }
}

// MARK: - Cuts already made

/// A place on the main row where two pieces of one recording meet with something cut from between them.
struct MadeCut: Identifiable, Equatable {
    /// The piece before the cut and the one after it.
    let id: UUID
    let next: UUID
    /// The edit frame where they meet.
    let at: Int
    /// The source frames that were cut.
    let first: Int, end: Int
    var removed: Int { end - first }
}

extension Edit {
    var madeCuts: [MadeCut] {
        var out: [MadeCut] = [], start = 0
        for (a, b) in zip(clips, clips.dropFirst()) {
            start += a.count
            if a.file == b.file, b.first > a.end { out.append(MadeCut(id: a.id, next: b.id, at: start, first: a.end, end: b.first)) }
        }
        return out
    }

    /// Moves a cut's two edges: `tail` more frames of the piece before it, `head` more of the piece after it, or fewer
    /// when they're negative. Every other track keeps its place: overlays and sounds cut there change with it.
    mutating func adjustCut(after id: UUID, tail: Int, head: Int) {
        guard let i = clips.firstIndex(where: { $0.id == id }), i + 1 < clips.count, clips[i].file == clips[i + 1].file else { return }
        let gap = clips[i + 1].first - clips[i].end
        let tail = max(1 - clips[i].count, min(tail, gap)), head = max(1 - clips[i + 1].count, min(head, gap - max(0, tail)))
        let next = clips[i + 1].id
        if head < 0 { let p = start(of: i + 1); rippleDelete(p, p - head) }
        if tail < 0 { let p = start(of: i + 1); rippleDelete(p + tail, p) }
        if tail > 0 { openTail(i, tail) }
        if head > 0 { openHead(i + 1, head) }
        if i + 1 < clips.count, clips[i + 1].id == next { joinPieces(i) }
    }

    /// Gives a main clip `n` more frames at its end, on every track.
    mutating func openTail(_ i: Int, _ n: Int) {
        let p = start(of: i + 1), id = clips[i].id
        // What was cut here with the clip: another piece of the same source starts where this one stops.
        let layerEnds = layers.indices.filter { a in
            layers[a].stop == p && (layers[a].linkedClip == id || layers.contains { $0.start == p && $0.file == layers[a].file && $0.first > layers[a].end })
        }
        let soundEnds = sounds.indices.filter { a in
            sounds[a].stop == p && sounds.contains { $0.start == p && $0.file == sounds[a].file && $0.first > sounds[a].end }
        }
        let captionEnds = captions.indices.filter { a in captions[a].end == p && captions.contains { $0.first == p } }
        // An item running across keeps its end with the rest of the edit, as text and zooms do.
        let across = sounds.indices.filter { sounds[$0].start < p && sounds[$0].stop > p }
        rippleOpen(at: p, length: n)
        clips[i].end += n
        for a in layerEnds {
            let limit = layers.filter { $0.start == p + n && $0.file == layers[a].file && $0.first >= layers[a].end }.map(\.first).min() ?? .max
            layers[a].end = min(layers[a].end + n, limit)
        }
        for a in soundEnds {
            let limit = sounds.filter { $0.start == p + n && $0.file == sounds[a].file && $0.first >= sounds[a].end }.map(\.first).min() ?? .max
            sounds[a].end = min(sounds[a].end + n, limit, sounds[a].sourceFrames)
        }
        for a in captionEnds { captions[a].end += n }
        for a in across { sounds[a].end = min(sounds[a].end + n, sounds[a].sourceFrames) }
    }

    /// Gives a main clip `n` more frames at its start, on every track.
    mutating func openHead(_ i: Int, _ n: Int) {
        let p = start(of: i), id = clips[i].id
        let n = min(n, clips[i].first)
        guard n > 0 else { return }
        let layerStarts = layers.indices.filter { a in
            layers[a].start == p && (layers[a].linkedClip == id || layers.contains { $0.stop == p && $0.file == layers[a].file && $0.end < layers[a].first })
        }
        let soundStarts = sounds.indices.filter { a in
            sounds[a].start == p && sounds.contains { $0.stop == p && $0.file == sounds[a].file && $0.end < sounds[a].first }
        }
        let captionStarts = captions.indices.filter { a in captions[a].first == p && captions.contains { $0.end == p } }
        let steps = chapters.indices.filter { chapters[$0].start == p && p > 0 }
        let across = sounds.indices.filter { sounds[$0].start < p && sounds[$0].stop > p }
        rippleOpen(at: p, length: n)
        clips[i].first -= n
        for a in layerStarts { let k = min(n, layers[a].first); layers[a].first -= k; layers[a].start -= k }
        for a in soundStarts { let k = min(n, sounds[a].first); sounds[a].first -= k; sounds[a].start -= k }
        for a in captionStarts { captions[a].first -= n }
        for a in steps { chapters[a].start -= n; chapters[a].still = chapters[a].still.map { $0 + n } }
        for a in across { sounds[a].end = min(sounds[a].end + n, sounds[a].sourceFrames) }
    }

    /// Makes two pieces of one recording one clip again when nothing is missing between them and nobody has made them
    /// look or sound different, and the overlays and sounds that were cut there too.
    mutating func joinPieces(_ i: Int) {
        guard i + 1 < clips.count, clips[i].file == clips[i + 1].file, clips[i].end == clips[i + 1].first else { return }
        let p = start(of: i + 1), a = clips[i], b = clips[i + 1]
        var renamed: [EditorModel.Selection: EditorModel.Selection] = [:]
        func same(_ x: ClipAudio, _ y: ClipAudio) -> Bool {
            x.volume == y.volume && x.muted == y.muted && x.detached == y.detached && x.fadeOut == 0 && y.fadeIn == 0
        }
        for tail in layers where tail.start == p {
            guard let h = layers.firstIndex(where: { $0.stop == p && $0.file == tail.file && $0.end == tail.first && $0.looksLike(tail) && same($0.audio, tail.audio) }),
                  layers[h].linkedClip == a.id && tail.linkedClip == b.id || layers[h].linkedClip == tail.linkedClip,
                  !sounds.contains(where: { $0.linkedLayer == tail.id && $0.start != p }) else { continue }
            layers[h].end = tail.end
            layers[h].audio.fadeOut = tail.audio.fadeOut
            renamed[.layer(tail.id)] = .layer(layers[h].id)
            for s in sounds.indices where sounds[s].linkedLayer == tail.id { sounds[s].linkedLayer = layers[h].id }
            layers.removeAll { $0.id == tail.id }
        }
        for tail in sounds where tail.start == p {
            guard let h = sounds.firstIndex(where: { $0.stop == p && $0.file == tail.file && $0.end == tail.first && $0.linkedLayer == tail.linkedLayer && same($0.audio, tail.audio) }) else { continue }
            sounds[h].end = tail.end
            sounds[h].audio.fadeOut = tail.audio.fadeOut
            renamed[.sound(tail.id)] = .sound(sounds[h].id)
            sounds.removeAll { $0.id == tail.id }
        }
        if a.placement == b.placement, a.effects == b.effects, a.effectsBypassed == b.effectsBypassed, same(a.audio, b.audio) {
            clips[i].end = b.end
            clips[i].audio.fadeOut = b.audio.fadeOut
            clips.remove(at: i + 1)
            renamed[.clip(b.id)] = .clip(a.id)
            for l in layers.indices where layers[l].linkedClip == b.id { layers[l].linkedClip = a.id }
        }
        guard !renamed.isEmpty else { return }
        groups = groups.map { g in g.reduce(into: []) { out, s in let n = renamed[s] ?? s; if !out.contains(n) { out.append(n) } } }.filter { $0.count > 1 }
    }
}

// MARK: - Finding and fixing clipped words

/// A cut that took sound off a word beside it, and what gives it back.
struct ClippedCut: Identifiable, Equatable {
    let cut: MadeCut
    /// Frames to give back to the piece before, and to the one after.
    let tail: Int, head: Int
    let before: String, after: String
    /// The sound that's missing may be the "um" the cut was for, run into the word: only listening can tell.
    var unsure = false
    var id: UUID { cut.id }
}

extension EditorModel {
    /// The words kept on each side of a cut, and those cut.
    func words(around cut: MadeCut) -> (before: TranscriptWord?, cut: [TranscriptWord], after: TranscriptWord?) {
        guard let i = edit.clips.firstIndex(where: { $0.id == cut.id }), i + 1 < edit.clips.count,
              let t = transcripts.transcript(for: edit.clips[i].file) else { return (nil, [], nil) }
        let fps = Double(frameRate), a = edit.clips[i], b = edit.clips[i + 1]
        func mid(_ w: TranscriptWord) -> Double { (w.start + w.end) / 2 * fps }
        return (t.words.last { mid($0) >= Double(a.first) && mid($0) < Double(a.end) },
                t.words.filter { mid($0) >= Double(cut.first) && mid($0) < Double(cut.end) },
                t.words.first { mid($0) >= Double(b.first) && mid($0) < Double(b.end) })
    }

    /// The cuts that took sound off a word beside them.
    func clippedCuts() -> [ClippedCut] {
        let fps = Double(frameRate)
        return edit.madeCuts.compactMap { cut in
            guard let clip = edit.clips.first(where: { $0.id == cut.id }), !clip.audio.detached,
                  let map = transcripts.maps[clip.file.standardizedFileURL] else { return nil }
            let w = words(around: cut)
            guard w.before != nil || w.after != nil else { return nil }
            // An "um" the transcript has no word for, cut on purpose, isn't part of the word beside it.
            let sounds = w.cut.isEmpty ? (transcripts.transcript(for: clip.file)?.sounds ?? []).filter {
                let mid = ($0[0] + $0[1]) / 2 * fps
                return mid >= Double(cut.first) && mid < Double(cut.end)
            }.map { TranscriptWord(text: "", start: $0[0], end: $0[1], heardStart: $0[0], heardEnd: $0[1]) } : []
            let gone = w.cut.isEmpty ? sounds : w.cut
            let planner = CutPlanner(map: map), ends = gone.isEmpty ? [] : [gone.first!, gone.last!]
            let found = clipped(cut, planner.edges(before: w.before, cut: ends, after: w.after, exact: !sounds.isEmpty), w, map)
            if found != nil || sounds.isEmpty { return found }
            guard !map.breaks(at: Double(cut.first) / fps) || !map.breaks(at: Double(cut.end) / fps) else { return nil }
            var maybe = clipped(cut, planner.edges(before: w.before, cut: [], after: w.after), w, map)
            maybe?.unsure = true
            return maybe
        }
    }

    private func clipped(_ cut: MadeCut, _ e: CutEdges, _ w: (before: TranscriptWord?, cut: [TranscriptWord], after: TranscriptWord?), _ map: SoundMap) -> ClippedCut? {
        let fps = Double(frameRate)
        var tail = 0, head = 0
        // Sound has to be missing: a word that only fades into the room isn't clipped.
        func missing(_ a: Double, _ b: Double) -> Bool { b - a > 0.015 && map.peak(a, b) >= map.quiet + 3 }
        if w.before != nil, missing(Double(cut.first) / fps, e.lastEnd) {
            tail = Int((min(e.lastEnd + 0.04, max(e.lastEnd, e.cutFrom)) * fps - 0.001).rounded(.up)) - cut.first
        }
        if w.after != nil, missing(e.nextStart, Double(cut.end) / fps) {
            head = cut.end - Int((max(e.nextStart - 0.04, min(e.nextStart, e.cutTo)) * fps + 0.001).rounded(.down))
        }
        tail = max(0, min(tail, cut.removed)); head = max(0, min(head, cut.removed - tail))
        // All sound, with a break at each end: something taken out whole, not part of a word.
        if tail + head >= cut.removed, w.cut.isEmpty, map.breaks(at: Double(cut.first) / fps), map.breaks(at: Double(cut.end) / fps) { return nil }
        // So little left of the cut that it's better closed.
        if tail + head > 0, cut.removed - tail - head < 5 { tail = cut.removed - head }
        guard tail + head > 0 else { return nil }
        return ClippedCut(cut: cut, tail: tail, head: head, before: w.before?.text ?? "Start", after: w.after?.text ?? "end")
    }

    /// Gives clipped words their sound back, in one undo step.
    func fixCuts(_ list: [ClippedCut]) {
        guard !list.isEmpty else { return }
        guard !locked.contains(.video) else { noteInactive(.video); status = "Unlock the Video track to change cuts."; return }
        player.pause()
        let words = transcripts.transcripts
        change { edit in
            for c in list.reversed() { edit.adjustCut(after: c.id, tail: c.tail, head: c.head) }
            edit.refreshCaptionText(TranscriptLayout.tokens(edit: edit, transcripts: words, pause: .infinity, cut: false))
        }
        validateAfterRipple()
        let back = list.reduce(0) { $0 + $1.tail + $1.head }
        status = "Fixed \(list.count) cut\(list.count == 1 ? "" : "s") · \(String(format: "%.1f", Double(back) / Double(frameRate))) s back"
    }

    /// Moves one edge of a cut by frames: earlier is negative. Each press is its own undo step.
    func nudgeCut(_ cut: MadeCut, start: Int = 0, end: Int = 0) {
        guard !locked.contains(.video) else { noteInactive(.video); status = "Unlock the Video track to change cuts."; return }
        guard cut.removed + end - start >= 0, let i = edit.clips.firstIndex(where: { $0.id == cut.id }), i + 1 < edit.clips.count,
              edit.clips[i].count + start >= 1, edit.clips[i + 1].count - end >= 1 else { NSSound.beep(); return }
        player.pause()
        let words = transcripts.transcripts
        change { edit in
            edit.adjustCut(after: cut.id, tail: start, head: -end)
            edit.refreshCaptionText(TranscriptLayout.tokens(edit: edit, transcripts: words, pause: .infinity, cut: false))
        }
        validateAfterRipple()
        seek(cut.at + start)
    }

    /// Plays a second either side of an edit frame, then stops there.
    func listen(around first: Int, _ end: Int? = nil) {
        let from = max(0, first - Int(frameRate)), to = min(edit.count, (end ?? first) + Int(frameRate))
        listening?.cancel()
        listening = Task { [weak self] in
            // A change just made is still being built into the preview.
            await self?.renderTask?.value
            guard let self, !Task.isCancelled else { return }
            player.pause()
            seek(from)
            player.play()
            while !Task.isCancelled, frame < to {
                try? await Task.sleep(for: .milliseconds(15))
                // Stopped by hand, or gone somewhere else.
                if frame > from + 3, player.rate == 0 || frame < from { return }
            }
            guard !Task.isCancelled else { return }
            player.pause()
            seek(first)
        }
    }
}
