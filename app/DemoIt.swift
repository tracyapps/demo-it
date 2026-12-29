import AppKit
import AVFoundation
import AVKit
import SwiftUI
import UniformTypeIdentifiers

let frameRate: Int32 = 30

func time(_ frame: Int) -> CMTime {
    CMTime(value: Int64(frame), timescale: frameRate)
}

/// The saved-edit file type. To change the extension, change `ext` here and the matching
/// UTExportedTypeDeclarations entry in Info.plist (build.sh reads that same plist).
enum ProjectFile {
    static let ext = "demoit"
    static let typeID = "app.expdesign.demo-it.project"
    static var type: UTType { UTType(exportedAs: typeID, conformingTo: .json) }
    /// Types Open accepts: the project type, plus plain .json edits saved before it existed.
    static var openable: [UTType] { [type, .json] }
    static func isProject(_ url: URL) -> Bool { ["demoit", "json", ext].contains(url.pathExtension.lowercased()) }

    /// A file in `folder` that doesn't exist yet: "Tour.demoit", then "Tour 2.demoit".
    static func free(_ name: String, in folder: URL) -> URL {
        var base = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        // A leading dot would hide the file, and file names can't be longer than 255 bytes.
        while base.hasPrefix(".") { base.removeFirst() }
        while base.utf8.count > 200 { base.removeLast() }
        if base.isEmpty { base = "Untitled" }
        var url = folder.appendingPathComponent("\(base).\(ext)"), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).\(ext)"); n += 1
        }
        return url
    }

    /// Writes a new project file and returns where. Moving it into place fails rather than replacing a file, so one
    /// that appears in the meantime is kept too.
    static func create(_ data: Data, named name: String, in folder: URL) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = folder.appendingPathComponent(".\(UUID().uuidString).\(ext)")
        defer { try? files.removeItem(at: part) }
        try data.write(to: part)
        while true {
            let url = free(name, in: folder)
            do { try files.moveItem(at: part, to: url); return url } catch CocoaError.fileWriteFileExists {}
        }
    }
}

func stamp(_ frames: Int) -> String {
    String(format: "%.2f s", Double(frames) / Double(frameRate))
}

struct Clip: Codable, Identifiable, Equatable {
    var id = UUID()
    var file: URL
    var first: Int
    var end: Int
    /// Its sound in the edit: volume, mute, fades.
    var audio = ClipAudio()
    /// Filters and background removal, drawn on the upright source picture.
    var effects: [VideoEffect] = []
    /// Effects kept but not drawn, to compare.
    var effectsBypassed = false
    /// Its size and place on the video. Nil fills the video, centred.
    var placement: ClipPlacement?
    var count: Int { end - first }
    var drawnEffects: [VideoEffect] { effectsBypassed ? [] : effects.active }
    /// The recording carries on unbroken from the clip before, as after a split.
    func playsOn(from clip: Clip) -> Bool { file == clip.file && first == clip.end }
}

extension Clip {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        file = try c.decode(URL.self, forKey: .file)
        first = try c.decode(Int.self, forKey: .first)
        end = try c.decode(Int.self, forKey: .end)
        audio = try c.decodeIfPresent(ClipAudio.self, forKey: .audio) ?? ClipAudio()
        effects = try c.decodeIfPresent([VideoEffect].self, forKey: .effects) ?? []
        effectsBypassed = try c.decodeIfPresent(Bool.self, forKey: .effectsBypassed) ?? false
        placement = try c.decodeIfPresent(ClipPlacement.self, forKey: .placement).flatMap { $0.isValid ? $0 : nil }
    }
}

/// Sound on its own on the Audio track, placed anywhere in time: a clip's sound once detached, or a
/// narration recorded in the editor. `first`/`end` are source frames; `start` is the edit frame.
struct SoundClip: Codable, Identifiable, Equatable {
    var id = UUID()
    var file: URL
    var first: Int
    var end: Int
    var start: Int
    var narration = false
    var audio = ClipAudio()
    /// The source's whole length in frames, so trims can't run past it.
    var sourceFrames: Int
    /// The overlay this sound belongs with (a camera take's mic). Linked, moving either moves both.
    var linkedLayer: UUID?
    var count: Int { end - first }
    var stop: Int { start + count }
}

/// A clip on an overlay row of the Video track. It plays over the main sequence from `start`, full frame
/// (a cutaway) or in a smaller box (an inset), and doesn't move the main clips.
/// How recorded clicks and shortcuts are drawn in the video. Sizes are output pixels.
struct InputStyle: Codable, Equatable {
    enum Click: String, Codable, CaseIterable, Identifiable {
        case ripple, ring, dot
        var id: String { rawValue }
        var label: String { switch self { case .ripple: "Ripple"; case .ring: "Ring"; case .dot: "Dot" } }
    }
    enum KeyPlace: String, Codable, CaseIterable, Identifiable {
        case bottom, center, top
        var id: String { rawValue }
        var label: String { switch self { case .bottom: "Bottom"; case .center: "Centre"; case .top: "Top" } }
    }
    var click = Click.ripple
    var clickSize = 90.0
    var clickColor = "#FFFFFF"
    var clickOpacity = 0.9
    /// How long a click shows, in frames.
    var clickFrames = 18
    var keyPlace = KeyPlace.bottom
    var keySize = 80.0
    /// A dark badge with light keys, or the other way round.
    var keyDark = true
    var keyFrames = 36

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = InputStyle()
        click = try c.decodeIfPresent(Click.self, forKey: .click) ?? d.click
        clickSize = try c.decodeIfPresent(Double.self, forKey: .clickSize) ?? d.clickSize
        clickColor = try c.decodeIfPresent(String.self, forKey: .clickColor) ?? d.clickColor
        clickOpacity = try c.decodeIfPresent(Double.self, forKey: .clickOpacity) ?? d.clickOpacity
        clickFrames = try c.decodeIfPresent(Int.self, forKey: .clickFrames) ?? d.clickFrames
        keyPlace = try c.decodeIfPresent(KeyPlace.self, forKey: .keyPlace) ?? d.keyPlace
        keySize = try c.decodeIfPresent(Double.self, forKey: .keySize) ?? d.keySize
        keyDark = try c.decodeIfPresent(Bool.self, forKey: .keyDark) ?? d.keyDark
        keyFrames = try c.decodeIfPresent(Int.self, forKey: .keyFrames) ?? d.keyFrames
    }
}

/// A click or shortcut placed in the edit, as preview and export draw it.
struct InputMark: Identifiable, Sendable {
    var id: String { key }
    let key: String
    let first: Int
    /// Up to, not including. A shortcut ends early when the next one starts.
    let end: Int
    let click: Bool
    let keys: String?
    /// Clicks: where the clicked spot is on the video, in output pixels from the top left, and the edit frame it
    /// gets there. It moves when a zoom starts, changes or ends, or the recording is placed differently.
    var path: [Stop] = []
    let style: InputStyle
    /// Badges that show at the same time stack: 0 sits at the badge position, each next one further in.
    var row: Int = 0

    struct Stop: Equatable, Sendable {
        let frame: Int
        let point: CGPoint
    }

    /// Where a click is drawn on an edit frame.
    nonisolated func point(at frame: Int) -> CGPoint { (path.last { $0.frame <= frame } ?? path.first)?.point ?? .zero }

    /// FFmpeg's `x` or `y` for an overlay `side` pixels square centred on the click. It goes by time, half a frame
    /// early to be safe from rounding: FFmpeg has already counted the frame when it works these out, so `n` is one ahead.
    nonisolated func position(_ axis: KeyPath<CGPoint, CGFloat>, side: Int) -> String {
        let values = path.map { Int(($0.point[keyPath: axis] - CGFloat(side) / 2).rounded()) }
        guard var text = values.last.map(String.init) else { return "0" }
        for i in values.indices.dropLast().reversed() {
            let from = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), (Double(path[i + 1].frame) - 0.5) / Double(frameRate))
            text = "if(lt(t,\(from)),\(values[i]),\(text))"
        }
        return "'\(text)'"
    }
}

/// A click or shortcut moved or lengthened in the edit. The recording isn't changed.
struct InputTiming: Codable, Equatable, Sendable {
    /// Frames later (or earlier, when negative) than recorded.
    var shift = 0
    /// Frames on screen; nil keeps the length from the style (or how long the button was held).
    var length: Int?
}

/// The dimming behind an overlay clip: everything under it, while it plays.
struct Backdrop: Codable, Equatable, Sendable {
    var on = false
    var color = "#000000"
    var opacity = 0.5
    /// Blur of the video underneath, in output pixels. 0 is none.
    var blur = 0.0
    /// Seconds to fade in at the overlay's start and out at its end. 0 is a cut.
    var fade = 0.25

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Backdrop()
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? d.on
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? d.color
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity
        blur = try c.decodeIfPresent(Double.self, forKey: .blur) ?? d.blur
        fade = try c.decodeIfPresent(Double.self, forKey: .fade) ?? d.fade
    }

    /// How strongly it shows `t` seconds into an overlay `length` seconds long, 0 to 1.
    nonisolated func strength(at t: Double, length: Double) -> Double {
        guard fade > 0 else { return t >= 0 && t < length ? 1 : 0 }
        return max(0, min(1, t / fade, (length - t) / fade))
    }
}

/// A drop shadow, for overlay clips and text. Sizes are output pixels; y counts down.
struct ShadowStyle: Codable, Equatable {
    var on = false
    var color = "#000000"
    var opacity = 0.55
    var blur = 28.0
    var x = 0.0
    var y = 10.0

    /// What overlay clips used before shadows had settings.
    static let layer = ShadowStyle()
    /// What text used before shadows had settings.
    static let text = ShadowStyle(on: true, color: "#000000", opacity: 0.6, blur: 7.5, x: 0, y: 0)

    init(on: Bool = false, color: String = "#000000", opacity: Double = 0.55, blur: Double = 28, x: Double = 0, y: Double = 10) {
        self.on = on; self.color = color; self.opacity = opacity; self.blur = blur; self.x = x; self.y = y
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ShadowStyle()
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? d.on
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? d.color
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity
        blur = try c.decodeIfPresent(Double.self, forKey: .blur) ?? d.blur
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? d.x
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? d.y
    }

    /// Reads a shadow saved as settings, or as the plain on/off of older projects.
    static func decode<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K, fallback: ShadowStyle) -> ShadowStyle {
        if let style = try? c.decodeIfPresent(ShadowStyle.self, forKey: key) { return style }
        if let on = try? c.decodeIfPresent(Bool.self, forKey: key) { var s = fallback; s.on = on; return s }
        return fallback
    }
}

/// The shape an overlay clip is cut to. Its border and shadow follow it.
enum MaskShape: String, Codable, CaseIterable, Identifiable {
    case rectangle, roundedRectangle, ellipse, capsule
    var id: String { rawValue }
    var label: String {
        switch self { case .rectangle: "Rectangle"; case .roundedRectangle: "Rounded Rectangle"; case .ellipse: "Ellipse"; case .capsule: "Capsule" }
    }
    var symbol: String { switch self { case .rectangle: "rectangle"; case .roundedRectangle: "app"; case .ellipse: "oval"; case .capsule: "capsule" } }
}

/// Which part of the source shows inside an overlay's box: the source fills (or fits) the box,
/// then is scaled up and moved. The box itself doesn't change.
struct ContentCrop: Codable, Equatable {
    var fill = true
    /// 1 is the plain fill or fit; up to 4.
    var scale = 1.0
    /// How far the source is moved from centred, in output pixels.
    var x = 0.0
    var y = 0.0
    static let none = ContentCrop()
}

struct LayerClip: Codable, Identifiable {
    var id = UUID()
    var file: URL
    /// Source frames used, like `Clip`.
    var first: Int
    var end: Int
    /// The edit frame where it starts playing.
    var start: Int
    /// Where it's drawn, as shares of the output frame. The video fills the box and is cropped to fit.
    var box = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// In output pixels.
    var cornerRadius: Double = 0
    var borderWidth: Double = 0
    var borderColor = "#FFFFFF"
    var shadow = ShadowStyle.layer
    /// Dims (and can blur) everything under the overlay while it's on screen, like the backdrop behind a dialog.
    var backdrop = Backdrop()
    /// Degrees clockwise, around the box's centre.
    var rotation = 0.0
    var mask = MaskShape.rectangle
    /// A soft edge, in output pixels.
    var feather = 0.0
    var crop = ContentCrop.none
    /// Its sound, which plays over the main clips' sound.
    var audio = ClipAudio()
    /// The overlay row it asks for, 0 just above the main clips. If another overlay is already there
    /// at the same time, it goes up a row, as text does.
    var row = 0
    var effects: [VideoEffect] = []
    var effectsBypassed = false
    var drawnEffects: [VideoEffect] { effectsBypassed ? [] : effects.active }
    /// A camera take recorded with a main clip stays in step with it: it moves when that clip moves.
    var linkedClip: UUID?
    /// Frames from this file's first frame to the linked clip's source frame shown at the same moment.
    var linkOffset = 0

    var count: Int { end - first }
    var stop: Int { start + count }
    var isFullFrame: Bool { box == CGRect(x: 0, y: 0, width: 1, height: 1) }
    static let fullFrame = CGRect(x: 0, y: 0, width: 1, height: 1)

    init(file: URL, first: Int, end: Int, start: Int) {
        self.file = file
        self.first = first
        self.end = end
        self.start = start
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        file = try c.decode(URL.self, forKey: .file)
        first = try c.decode(Int.self, forKey: .first)
        end = try c.decode(Int.self, forKey: .end)
        start = try c.decode(Int.self, forKey: .start)
        box = try c.decodeIfPresent(CGRect.self, forKey: .box) ?? Self.fullFrame
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 0
        borderWidth = try c.decodeIfPresent(Double.self, forKey: .borderWidth) ?? 0
        borderColor = try c.decodeIfPresent(String.self, forKey: .borderColor) ?? "#FFFFFF"
        shadow = ShadowStyle.decode(c, .shadow, fallback: .layer)
        backdrop = try c.decodeIfPresent(Backdrop.self, forKey: .backdrop) ?? Backdrop()
        row = try c.decodeIfPresent(Int.self, forKey: .row) ?? 0
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        mask = try c.decodeIfPresent(MaskShape.self, forKey: .mask) ?? .rectangle
        // Before rounded rectangles had their own shape, a rectangle's corner radius rounded it.
        if mask == .rectangle && cornerRadius > 0 { mask = .roundedRectangle }
        feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? 0
        crop = try c.decodeIfPresent(ContentCrop.self, forKey: .crop) ?? .none
        audio = try c.decodeIfPresent(ClipAudio.self, forKey: .audio) ?? ClipAudio()
        effects = try c.decodeIfPresent([VideoEffect].self, forKey: .effects) ?? []
        effectsBypassed = try c.decodeIfPresent(Bool.self, forKey: .effectsBypassed) ?? false
        linkedClip = try c.decodeIfPresent(UUID.self, forKey: .linkedClip)
        linkOffset = try c.decodeIfPresent(Int.self, forKey: .linkOffset) ?? 0
    }

    /// Overlay rows: each clip's row (0 is the row just above the main clips) and how many rows.
    static func rows(_ layers: [LayerClip]) -> (row: [UUID: Int], count: Int) {
        // Each clip takes the row it asks for, or the first row above it that's free for its time.
        var taken: [Int: [ClosedRange<Int>]] = [:]
        var placed: [UUID: Int] = [:]
        for clip in layers.sorted(by: { ($0.row, $0.start, $0.stop) < ($1.row, $1.start, $1.stop) }) {
            let span = clip.start...max(clip.start, clip.stop - 1)
            var r = max(0, clip.row)
            while taken[r, default: []].contains(where: { $0.overlaps(span) }) { r += 1 }
            taken[r, default: []].append(span)
            placed[clip.id] = r
        }
        // Close up empty rows, keeping the order.
        let used = Set(placed.values).sorted()
        let index = Dictionary(uniqueKeysWithValues: used.enumerated().map { ($1, $0) })
        return (placed.mapValues { index[$0] ?? 0 }, used.count)
    }

    /// Bottom to top: higher rows draw over lower ones, and within a row later clips over earlier.
    static func drawOrder(_ layers: [LayerClip]) -> [LayerClip] {
        let rows = rows(layers).row
        return layers.sorted { (rows[$0.id] ?? 0, $0.start) < (rows[$1.id] ?? 0, $1.start) }
    }
}

struct Zoom: Codable, Identifiable {
    enum Transition: String, Codable, CaseIterable { case cut, ease }
    var id = UUID()
    var first: Int
    var end: Int
    var box: CGRect
    /// Ease is stored for the editor; render and export still cut.
    var transition: Transition = .cut

    /// The most a zoom magnifies. Smaller boxes would only enlarge recorded pixels into blur.
    static let maxScale: CGFloat = 4

    /// How much this zoom magnifies, 1× to 4×.
    var scale: CGFloat { min(Self.maxScale, 1 / max(0.0001, max(box.width, box.height))) }

    init(first: Int, end: Int, box: CGRect) {
        self.first = first
        self.end = end
        self.box = Self.fitted(box)
    }

    /// Grows a box around its centre so it never asks for more than 4×, and keeps it inside the frame.
    static func fitted(_ box: CGRect) -> CGRect {
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else {
            return CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        }
        let side = max(box.width, box.height)
        let grow = side < 1 / maxScale ? (1 / maxScale) / side : 1
        let w = min(1, box.width * grow), h = min(1, box.height * grow)
        let x = min(max(0, box.midX - w / 2), 1 - w), y = min(max(0, box.midY - h / 2), 1 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        first = try c.decode(Int.self, forKey: .first)
        end = try c.decode(Int.self, forKey: .end)
        box = Self.fitted(try c.decode(CGRect.self, forKey: .box))
        transition = try c.decodeIfPresent(Transition.self, forKey: .transition) ?? .cut
    }
}

/// A step: a titled section of the edit, starting at an edit frame and running to the next step. Called a
/// chapter in code and in saved projects; the app says "step" everywhere. It's also a section of the tutorial page.
struct Chapter: Codable, Identifiable {
    var id = UUID()
    var start: Int
    var title: String
    var color: Int
    /// What the viewer does in this step.
    var instruction = ""
    /// Describes the step's screenshot for people who can't see it.
    var alt = ""
    /// The alt text was drafted by the app and nobody has checked it yet.
    var altDraft = false
    /// The screenshot's frame, counted from the step's start. Nil picks the middle of the step.
    var still: Int?
    /// Draws the instruction into the video while the step plays.
    var showCaption = false
    var onPage = true

    init(start: Int, title: String, color: Int) {
        self.start = start; self.title = title; self.color = color
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try c.decode(Int.self, forKey: .start)
        title = try c.decode(String.self, forKey: .title)
        color = try c.decodeIfPresent(Int.self, forKey: .color) ?? 0
        instruction = try c.decodeIfPresent(String.self, forKey: .instruction) ?? ""
        alt = try c.decodeIfPresent(String.self, forKey: .alt) ?? ""
        altDraft = try c.decodeIfPresent(Bool.self, forKey: .altDraft) ?? false
        still = try c.decodeIfPresent(Int.self, forKey: .still)
        showCaption = try c.decodeIfPresent(Bool.self, forKey: .showCaption) ?? false
        onPage = try c.decodeIfPresent(Bool.self, forKey: .onPage) ?? true
    }
}

/// How a text item looks. Sizes are for a picture 1080 pixels on its short side (see `VideoShape.unit`), so the preview and
/// the export draw it the same way.
struct TextStyle: Codable, Equatable {
    enum Weight: String, Codable, CaseIterable, Identifiable {
        case regular, medium, semibold, bold, heavy, black
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var font: Font.Weight {
            switch self {
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            case .bold: .bold
            case .heavy: .heavy
            case .black: .black
            }
        }
        var ns: NSFont.Weight {
            switch self {
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            case .bold: .bold
            case .heavy: .heavy
            case .black: .black
            }
        }
        /// NSFontManager's 0–15 weight scale.
        var managerWeight: Int {
            switch self {
            case .regular: 5
            case .medium: 6
            case .semibold: 8
            case .bold: 9
            case .heavy: 11
            case .black: 12
            }
        }
    }
    enum Alignment: String, Codable, CaseIterable, Identifiable {
        case leading, center, trailing
        var id: String { rawValue }
        var title: String { switch self { case .leading: "Left"; case .center: "Center"; case .trailing: "Right" } }
        var symbol: String { switch self { case .leading: "text.alignleft"; case .center: "text.aligncenter"; case .trailing: "text.alignright" } }
        var text: TextAlignment { switch self { case .leading: .leading; case .center: .center; case .trailing: .trailing } }
        var horizontal: HorizontalAlignment { switch self { case .leading: .leading; case .center: .center; case .trailing: .trailing } }
    }

    /// Font family name, or "" for the system font.
    var family = ""
    var weight = Weight.bold
    var size: Double = 76
    var color = "#FFFFFF"
    var alignment = Alignment.center
    /// A rounded backing behind the text.
    var backing = false
    var backingColor = "#000000"
    var backingOpacity: Double = 0.6
    var shadow = ShadowStyle.text
    /// Distance between wrapped lines, as a multiple of the font's own line height.
    var lineHeight: Double = 1
    /// Extra space between letters, in output pixels.
    var letterSpacing: Double = 0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TextStyle()
        family = try c.decodeIfPresent(String.self, forKey: .family) ?? d.family
        weight = try c.decodeIfPresent(Weight.self, forKey: .weight) ?? d.weight
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? d.size
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? d.color
        alignment = try c.decodeIfPresent(Alignment.self, forKey: .alignment) ?? d.alignment
        backing = try c.decodeIfPresent(Bool.self, forKey: .backing) ?? d.backing
        backingColor = try c.decodeIfPresent(String.self, forKey: .backingColor) ?? d.backingColor
        backingOpacity = try c.decodeIfPresent(Double.self, forKey: .backingOpacity) ?? d.backingOpacity
        shadow = ShadowStyle.decode(c, .shadow, fallback: .text)
        lineHeight = try c.decodeIfPresent(Double.self, forKey: .lineHeight) ?? d.lineHeight
        letterSpacing = try c.decodeIfPresent(Double.self, forKey: .letterSpacing) ?? d.letterSpacing
    }

    /// The font at `scale` (preview points per output pixel).
    func font(scale: CGFloat) -> Font {
        let points = max(1, size * scale)
        if family.isEmpty { return .system(size: points, weight: weight.font) }
        if let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: weight.managerWeight, size: points) {
            return Font(font)
        }
        return .custom(family, size: points).weight(weight.font)
    }
}

/// On-screen text, placed in the output frame and drawn into the export.
struct TextItem: Codable, Identifiable {
    var id = UUID()
    var first: Int
    var end: Int
    var text: String
    /// Centre of the text: 0 at the left or top of the frame, 1 at the right or bottom.
    var x: Double = 0.5
    var y: Double = 0.82
    var style = TextStyle()
    /// The text box's width as a share of the frame width. Nil fits the text, up to 90% of the frame.
    var width: Double?
    /// The box's height as a share of the frame height. Nil fits the text; a set height crops what doesn't fit.
    var height: Double?
    /// Clockwise, in degrees, around the box's centre.
    var rotation: Double = 0

    init(first: Int, end: Int, text: String) {
        self.first = first
        self.end = end
        self.text = text
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        first = try c.decode(Int.self, forKey: .first)
        end = try c.decode(Int.self, forKey: .end)
        text = try c.decode(String.self, forKey: .text)
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0.5
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0.82
        style = try c.decodeIfPresent(TextStyle.self, forKey: .style) ?? TextStyle()
        width = try c.decodeIfPresent(Double.self, forKey: .width)
        height = try c.decodeIfPresent(Double.self, forKey: .height)
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
    }
}

/// One text item, styled, at `scale` preview points per output pixel, in its box. Not positioned or rotated.
struct TextLabel: View {
    let item: TextItem
    let canvas: VideoShape
    /// Points for one output pixel.
    let scale: CGFloat
    /// Called with the height the text needs, so the editor can tell when a set box height crops it.
    var measured: ((CGFloat) -> Void)? = nil

    var body: some View {
        let style = item.style
        let type = scale * canvas.unit
        let boxWidth = item.width.map { CGFloat($0) * canvas.size.width * scale }
        let boxHeight = item.height.map { CGFloat($0) * canvas.size.height * scale }
        let alignment = Alignment(horizontal: style.alignment.horizontal, vertical: .top)
        Text(item.text.isEmpty ? " " : item.text)
            .font(style.font(scale: type))
            .tracking(style.letterSpacing * type)
            .lineHeightMultiple(style.lineHeight)
            .foregroundStyle(Color(hex: style.color) ?? .white)
            .multilineTextAlignment(style.alignment.text)
            .padding(.horizontal, style.backing ? style.size * type * 0.4 : 0)
            .padding(.vertical, style.backing ? style.size * type * 0.18 : 0)
            .frame(width: boxWidth, alignment: alignment)
            .frame(maxWidth: boxWidth == nil ? canvas.size.width * scale * 0.9 : nil)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured?($0) }
            .frame(height: boxHeight, alignment: alignment)
            .background {
                if style.backing {
                    RoundedRectangle(cornerRadius: style.size * type * 0.3, style: .continuous)
                        .fill((Color(hex: style.backingColor) ?? .black).opacity(style.backingOpacity))
                }
            }
            // Only a box with a set height crops, and only top and bottom: glyphs that lean past the
            // sides (italics, heavy weights) still show.
            .mask {
                if boxHeight != nil { Rectangle().padding(.horizontal, -style.size * type) }
                else { Rectangle().padding(-style.size * type) }
            }
            .shadow(color: style.shadow.on ? (Color(hex: style.shadow.color) ?? .black).opacity(style.shadow.opacity) : .clear,
                    radius: style.shadow.blur * type, x: style.shadow.x * type, y: style.shadow.y * type)
    }
}

extension View {
    /// Line height as a multiple of the font's; 1 leaves the font's own spacing untouched.
    @ViewBuilder func lineHeightMultiple(_ factor: Double) -> some View {
        if abs(factor - 1) < 0.001 { self } else { self.lineHeight(.multiple(factor: factor)) }
    }
}

/// Draws one text item into a frame of `size`. The preview and the export both use `TextLabel`, so what
/// you see in the editor is what the export gets.
struct TextOverlay: View {
    let item: TextItem
    let canvas: VideoShape
    let size: CGSize

    var body: some View {
        TextLabel(item: item, canvas: canvas, scale: size.width / canvas.size.width)
            .rotationEffect(.degrees(item.rotation))
            .position(x: size.width * item.x, y: size.height * item.y)
            .frame(width: size.width, height: size.height)
    }
}

extension Color {
    /// "#RRGGBB" or "#RRGGBBAA" in sRGB.
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8, let value = UInt64(text, radix: 16) else { return nil }
        let r, g, b, a: Double
        if text.count == 8 {
            r = Double((value >> 24) & 0xFF) / 255; g = Double((value >> 16) & 0xFF) / 255
            b = Double((value >> 8) & 0xFF) / 255; a = Double(value & 0xFF) / 255
        } else {
            r = Double((value >> 16) & 0xFF) / 255; g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255; a = 1
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    /// "#RRGGBB" in sRGB. Opacity is kept separately where it matters.
    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}

struct Edit: Codable {
    /// The video's size. A new project takes it from its first recording; a file saved before this existed is 9:16.
    var canvas = VideoShape.vertical
    /// What shows where no clip covers the video. Nil is black.
    var background: CanvasBackground?
    /// The project's name. Nil until the first clips arrive.
    var name: String?
    var clips: [Clip] = []
    var zooms: [Zoom] = []
    var chapters: [Chapter] = []
    var texts: [TextItem] = []
    /// Clips on the Video track's overlay rows.
    var layers: [LayerClip] = []
    /// Recorded input events hidden from the Input track, as "file name@seconds".
    var hiddenEvents: Set<String> = []
    /// How clicks and shortcuts look in the video.
    var inputStyle = InputStyle()
    /// Clicks or shortcuts styled on their own, by the same key as `hiddenEvents`.
    var inputOverrides: [String: InputStyle] = [:]
    /// Clicks or shortcuts nudged in time, by the same key.
    var inputTiming: [String: InputTiming] = [:]
    /// The whole mix's level in decibels (the Audio track's volume).
    var audioVolume: Double = 0
    /// Sound on its own on the Audio track: detached from a clip, or recorded narration.
    var sounds: [SoundClip] = []
    /// Items that move together: each list is one group.
    var groups: [[EditorModel.Selection]] = []
    /// Blocks on the Captions track.
    var captions: [CaptionItem] = []
    /// How every caption looks.
    var captionStyle = CaptionStyle()
    /// Words respelled in the transcript, by "source path@milliseconds". Only the text changes.
    var wordText: [String: String] = [:]
    /// Caption keywords set by hand: true emphasizes a word, false keeps it from being picked. Keyed like `wordText`.
    var captionEmphasis: [String: Bool] = [:]
    /// Whether the pieces of a recording change together, by `pieceKey`. Without an entry it goes by how they were made.
    var together: [String: Bool] = [:]
    /// Pauses or fillers were removed here. Nil in projects from before this was kept.
    var autoCut: Bool?
    /// The tutorial page's own words, and its step order when it differs from the video's.
    var page = TutorialPage()
    /// The main row's length.
    // Asked for many times for each picture, so these go by index: going through the clips themselves copies each one.
    var mainCount: Int { clips.indices.reduce(0) { $0 + clips[$1].end - clips[$1].first } }
    /// The edit's length: the main row, or longer when an overlay plays past its end (over black).
    var count: Int {
        var n = mainCount
        for i in layers.indices { n = max(n, layers[i].start + layers[i].end - layers[i].first) }
        for i in sounds.indices { n = max(n, sounds[i].start + sounds[i].end - sounds[i].first) }
        return n
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        canvas = try c.decodeIfPresent(VideoShape.self, forKey: .canvas) ?? .vertical
        background = try c.decodeIfPresent(CanvasBackground.self, forKey: .background)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        clips = try c.decodeIfPresent([Clip].self, forKey: .clips) ?? []
        zooms = try c.decodeIfPresent([Zoom].self, forKey: .zooms) ?? []
        chapters = try c.decodeIfPresent([Chapter].self, forKey: .chapters) ?? []
        texts = try c.decodeIfPresent([TextItem].self, forKey: .texts) ?? []
        layers = try c.decodeIfPresent([LayerClip].self, forKey: .layers) ?? []
        hiddenEvents = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenEvents) ?? []
        inputStyle = try c.decodeIfPresent(InputStyle.self, forKey: .inputStyle) ?? InputStyle()
        inputOverrides = try c.decodeIfPresent([String: InputStyle].self, forKey: .inputOverrides) ?? [:]
        inputTiming = try c.decodeIfPresent([String: InputTiming].self, forKey: .inputTiming) ?? [:]
        audioVolume = try c.decodeIfPresent(Double.self, forKey: .audioVolume) ?? 0
        sounds = try c.decodeIfPresent([SoundClip].self, forKey: .sounds) ?? []
        groups = try c.decodeIfPresent([[EditorModel.Selection]].self, forKey: .groups) ?? []
        captions = try c.decodeIfPresent([CaptionItem].self, forKey: .captions) ?? []
        captionStyle = try c.decodeIfPresent(CaptionStyle.self, forKey: .captionStyle) ?? CaptionStyle()
        wordText = try c.decodeIfPresent([String: String].self, forKey: .wordText) ?? [:]
        captionEmphasis = try c.decodeIfPresent([String: Bool].self, forKey: .captionEmphasis) ?? [:]
        together = try c.decodeIfPresent([String: Bool].self, forKey: .together) ?? [:]
        autoCut = try c.decodeIfPresent(Bool.self, forKey: .autoCut)
        page = try c.decodeIfPresent(TutorialPage.self, forKey: .page) ?? TutorialPage()
    }

    /// The edit frame where clip `index` starts.
    func start(of index: Int) -> Int { clips.indices.prefix(index).reduce(0) { $0 + clips[$1].end - clips[$1].first } }
    /// Where every main clip starts, in order.
    var starts: [Int] {
        var at = 0
        return clips.map { clip in defer { at += clip.count }; return at }
    }

    /// Keeps linked camera takes in step with their main clips. A take the person moved or trimmed keeps
    /// its new place as its link; any other follows its clip when the main row changes.
    mutating func followLinks(from old: Edit) {
        followSoundLinks(from: old)
        guard layers.contains(where: { $0.linkedClip != nil }) else { return }
        var starts: [UUID: (start: Int, first: Int)] = [:]
        for (clip, start) in zip(clips, self.starts) { starts[clip.id] = (start, clip.first) }
        for i in layers.indices {
            guard let id = layers[i].linkedClip else { continue }
            guard let anchor = starts[id] else { layers[i].linkedClip = nil; continue }
            let before = old.layers.first { $0.id == layers[i].id }
            // The edit's frame where the clip's source frame 0 would be.
            let origin = anchor.start - anchor.first
            if let before, before.start != layers[i].start || before.first != layers[i].first || before.linkedClip == nil {
                layers[i].linkOffset = layers[i].start - origin - layers[i].first
                continue
            }
            var start = origin + layers[i].first + layers[i].linkOffset
            if start < 0, layers[i].first - start < layers[i].end {
                layers[i].first -= start
                start = 0
            }
            layers[i].start = max(0, start)
        }
    }
}

extension Edit {
    /// A sound linked to an overlay moves with it, and the other way round: whichever moved, the other
    /// moves by the same amount. A link to an overlay that's gone is dropped.
    mutating func followSoundLinks(from old: Edit) {
        guard sounds.contains(where: { $0.linkedLayer != nil }) else { return }
        for i in sounds.indices {
            guard let id = sounds[i].linkedLayer else { continue }
            guard let li = layers.firstIndex(where: { $0.id == id }) else { sounds[i].linkedLayer = nil; continue }
            guard let soundBefore = old.sounds.first(where: { $0.id == sounds[i].id }),
                  let layerBefore = old.layers.first(where: { $0.id == id }) else { continue }
            let layerMoved = layers[li].start - layerBefore.start
            let soundMoved = sounds[i].start - soundBefore.start
            let layerHead = layers[li].first - layerBefore.first, layerTail = layers[li].end - layerBefore.end
            let soundHead = sounds[i].first - soundBefore.first, soundTail = sounds[i].end - soundBefore.end
            if soundMoved == 0 && soundHead == 0 && soundTail == 0 {
                // The overlay changed: a head trim trims the sound's head too, a tail trim its tail.
                let head = max(-sounds[i].first, min(layerHead, sounds[i].count - 1))
                sounds[i].first += head
                sounds[i].start = max(0, sounds[i].start + layerMoved)
                sounds[i].end = max(sounds[i].first + 1, min(sounds[i].sourceFrames, sounds[i].end + layerTail))
            } else if layerMoved == 0 && layerHead == 0 && layerTail == 0 && soundMoved != soundHead {
                // The sound was moved (not just trimmed): the overlay goes with it.
                layers[li].start = max(0, layers[li].start + soundMoved - soundHead)
            }
        }
    }

    /// The sounds linked to an overlay.
    func linkedSounds(of layer: UUID) -> [UUID] { sounds.filter { $0.linkedLayer == layer }.map(\.id) }
}

enum EditorError: LocalizedError {
    case missing(URL), invalidVideo(URL), empty, exportUnavailable, exportFailed(String)
    var errorDescription: String? {
        switch self {
        case .missing(let url): "Can’t find \(url.lastPathComponent). It may have been moved, renamed or deleted."
        case .invalidVideo(let url): "Can’t read the video in \(url.lastPathComponent)."
        case .empty: "Add a video first."
        case .exportUnavailable: "demo it can’t find FFmpeg, which it uses to make videos. Reinstall demo it, or install FFmpeg with Homebrew (brew install ffmpeg)."
        case .exportFailed(let detail): "Export failed. \(detail)"
        }
    }
}

@MainActor
struct Render {
    /// A start time FFmpeg can seek to: at most the source picture's last frame. Past it, the export
    /// holds that frame (the sound can run longer than the picture, see `insertHolding`).
    nonisolated static func seekable(_ t: CMTime, in range: CMTimeRange) -> CMTime {
        min(t, max(range.start, range.end - time(1)))
    }

    /// How long the picture showing at `t` has been on screen. Recordings only hold a picture when the screen
    /// changes, so it can come from well before `t`. FFmpeg drops everything before the time it seeks to, and would
    /// start with the next change instead, ahead of the sound. So the export seeks to the picture itself.
    nonisolated static func age(at t: CMTime, in track: AVAssetTrack) async -> Double {
        // Samples are found by the media's own time, which an edit list can shift.
        guard (try? await track.load(.canProvideSampleCursors)) == true, let mapping = try? await track.loadSegment(forTrackTime: t)?.timeMapping,
              mapping.source.start.isNumeric, mapping.source.duration == mapping.target.duration else { return 0 }
        let wanted = mapping.source.start + (t - mapping.target.start)
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: wanted) else { return 0 }
        while cursor.presentationTimeStamp > wanted {
            guard cursor.stepInPresentationOrder(byCount: -1) == -1 else { return 0 }
        }
        return max(0, (wanted - max(cursor.presentationTimeStamp, mapping.source.start)).seconds)
    }

    /// FFmpeg's seek time and the start of its filter, for pictures from `start` on at 30 a second.
    nonisolated private static func seek(_ start: CMTime, age: Double) -> (seconds: String, filter: String) {
        let posix = Locale(identifier: "en_US_POSIX")
        // A hair early, so rounding can't drop the picture it's after.
        let back = min(start.seconds, age + 0.001)
        return (String(format: "%.9f", locale: posix, start.seconds - back),
                String(format: "setpts=PTS-%.9f/TB,fps=30:start_time=0", locale: posix, back))
    }

    /// Inserts `frames` of picture from `first`. ScreenCaptureKit writes a frame only when the screen
    /// changes, so a recording's sound often runs on past its last picture (seconds, when you finish by
    /// talking over a still screen). Whatever lies past the picture's end holds its last frame.
    nonisolated private static func insertHolding(_ target: AVMutableCompositionTrack, from source: AVAssetTrack, range: CMTimeRange,
                                           first: Int, frames: Int, at start: Int) throws {
        let wanted = CMTimeRange(start: range.start + time(first), duration: time(frames))
        let usable = wanted.intersection(range)
        var placed = CMTime.zero
        if !usable.isEmpty && usable.start == wanted.start {
            try target.insertTimeRange(usable, of: source, at: time(start))
            placed = usable.duration
        }
        let missing = wanted.duration - placed
        guard missing > .zero else { return }
        let last = CMTimeRange(start: max(range.start, range.end - time(1)), end: range.end)
        let at = time(start) + placed
        try target.insertTimeRange(last, of: source, at: at)
        target.scaleTimeRange(CMTimeRange(start: at, duration: last.duration), toDuration: missing)
    }

    struct Segment {
        let file: URL
        let sourceStart: CMTime
        let frameCount: Int
        let sourceSize: CGSize
        let zoom: Zoom?
        /// Nil when it fills the video.
        var placement: ClipPlacement?
        var effects: [VideoEffect] = []
        /// Buffer pixels to upright pixels (both from the top left), for drawing the effects.
        var upright: CGAffineTransform = .identity
        /// See `age(at:in:)`.
        var age = 0.0
    }

    /// An overlay clip as the export draws it.
    struct LayerSegment {
        let file: URL
        let sourceStart: CMTime
        let frameCount: Int
        /// The edit frame it starts at.
        let start: Int
        /// Output pixels from the top left, before rotation.
        let box: CGRect
        /// Degrees clockwise.
        let rotation: Double
        /// Where the source sits in the box, from `LayerArt.contentRect`.
        let content: CGRect
        let art: LayerArt.Drawn
        let backdrop: Backdrop
        var effects: [VideoEffect] = []
        var upright: CGAffineTransform = .identity
        var uprightSize: CGSize = .zero
        var age = 0.0
    }

    let asset: AVMutableComposition
    let video: AVVideoComposition
    let segments: [Segment]
    let layers: [LayerSegment]
    /// Each clip's level and fades, for the preview and the export alike. Nil when nothing makes a sound.
    let audioMix: AVAudioMix?
    /// The edit's length in frames.
    let frames: Int
    let canvas: VideoShape
    let background: CanvasBackground?

    /// - Parameter muted: the Audio track is hidden, so nothing plays.
    /// - Parameter silences: spans of each source, in seconds, to leave out of the sound (the mic was muted).
    /// - Parameter cutouts: keeps where overlays without their background are solid, for picking them in the preview.
    /// - Parameter live: keeps the frame on screen, so a clip can be moved without rebuilding the preview.
    init(edit: Edit, muted: Bool = false, silences: [URL: SourceSilence] = [:], cutouts: CutoutShapes? = nil, live: LiveFrame? = nil) async throws {
        let canvas = edit.canvas
        self.canvas = canvas
        background = edit.background
        let asset = AVMutableComposition()
        guard edit.count > 0, let track = asset.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw EditorError.empty }

        var start = 0
        var segments: [Segment] = []
        var spans: [(first: Int, end: Int, size: CGSize, orientation: CGAffineTransform, effects: [VideoEffect], file: URL, placement: ClipPlacement?)] = []
        // Sound: a recording can hold several audio tracks (microphone, system audio), each kept on its own
        // composition track so they mix rather than replace each other. Each is placed by the same source
        // time as the video, so picture and sound stay together through trims, moves and splits.
        let master: Float = muted ? 0 : Float(pow(10, edit.audioVolume / 20))
        var mainAudio: [AVMutableCompositionTrack] = []
        var mixParameters: [CMPersistentTrackID: AVMutableAudioMixInputParameters] = [:]
        // Where each track's sound is cut, for the short fades there.
        var joins: [CMPersistentTrackID: (outs: [Double], ins: [Double])] = [:]
        func place(_ file: AVURLAsset, sourceStart: CMTime, frames: Int, at editStart: Int, audio: ClipAudio,
                   cut: (before: Bool, after: Bool), into pool: inout [AVMutableCompositionTrack]) async throws {
            let tracks = (try? await file.loadTracks(withMediaType: .audio)) ?? []
            for (k, sourceAudio) in tracks.enumerated() {
                while pool.count <= k {
                    guard let made = asset.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return }
                    pool.append(made)
                }
                let target = pool[k]
                let wanted = CMTimeRange(start: sourceStart, duration: time(frames))
                let have = try await sourceAudio.load(.timeRange)
                let usable = wanted.intersection(have)
                guard !usable.isEmpty else { continue }
                // Leave out the spans where the mic was muted; what's left keeps its place, so the gaps are silent.
                var pieces = [usable]
                let silence = silences[file.url].flatMap { $0.track == nil || $0.track == k ? $0 : nil }
                for span in silence?.spans ?? [] {
                    let cut = CMTimeRange(start: CMTime(seconds: span.lowerBound, preferredTimescale: 48_000),
                                          end: CMTime(seconds: span.upperBound, preferredTimescale: 48_000))
                    pieces = pieces.flatMap { piece -> [CMTimeRange] in
                        let overlap = piece.intersection(cut)
                        guard !overlap.isEmpty else { return [piece] }
                        return [CMTimeRange(start: piece.start, end: overlap.start), CMTimeRange(start: overlap.end, end: piece.end)]
                            .filter { $0.duration > .zero }
                    }
                }
                for piece in pieces {
                    try target.insertTimeRange(piece, of: sourceAudio, at: time(editStart) + (piece.start - wanted.start))
                }
                let parameters = mixParameters[target.trackID] ?? AVMutableAudioMixInputParameters(track: target)
                addVolume(parameters, audio: audio, master: master, start: editStart, frames: frames)
                if cut.before { joins[target.trackID, default: ([], [])].ins.append(time(editStart).seconds) }
                if cut.after { joins[target.trackID, default: ([], [])].outs.append(time(editStart + frames).seconds) }
                mixParameters[target.trackID] = parameters
            }
        }
        for (index, clip) in edit.clips.enumerated() {
            let source = AVURLAsset(url: clip.file)
            guard let sourceTrack = try await source.loadTracks(withMediaType: .video).first else {
                throw EditorError.invalidVideo(clip.file)
            }
            let (size, orientation) = try await sourceTrack.load(.naturalSize, .preferredTransform)
            let sourceRange = try await sourceTrack.load(.timeRange)
            try Self.insertHolding(track, from: sourceTrack, range: sourceRange, first: clip.first, frames: clip.count, at: start)
            try await place(source, sourceStart: sourceRange.start + time(clip.first), frames: clip.count, at: start,
                            audio: clip.audio, cut: (index == 0 || !clip.playsOn(from: edit.clips[index - 1]),
                                                     index + 1 == edit.clips.count || !edit.clips[index + 1].playsOn(from: clip)),
                            into: &mainAudio)
            let end = start + clip.count
            let placement = clip.drawnPlacement(on: edit.background)
            let zoomEdges = edit.zooms.flatMap { [$0.first, $0.end] }
            let edges = ([start, end] + Set(zoomEdges.filter { $0 > start && $0 < end })).sorted()
            for (first, last) in zip(edges, edges.dropFirst()) {
                let zoom = edit.zooms.last { $0.first <= first && first < $0.end }
                let from = Self.seekable(sourceRange.start + time(clip.first + first - start), in: sourceRange)
                segments.append(Segment(file: clip.file, sourceStart: from,
                                        frameCount: last - first, sourceSize: CGRect(origin: .zero, size: size)
                                            .applying(orientation).size, zoom: zoom, placement: placement,
                                        effects: clip.drawnEffects, upright: Self.upright(size: size, orientation: orientation),
                                        age: await Self.age(at: from, in: sourceTrack)))
            }
            spans.append((start, end, size, orientation, clip.drawnEffects, clip.file, placement))
            start = end
        }

        // Overlay clips play on tracks of their own, at the same time as the main sequence. Those that don't overlap share
        // one: every track takes a video decoder, and a Mac has few. A track is filled in time order, since putting a clip
        // before others would push them along.
        let total = edit.count
        var overlayTracks: [(track: AVMutableCompositionTrack, end: Int)] = []
        var trackOf: [UUID: AVMutableCompositionTrack] = [:]
        for layer in edit.layers.sorted(by: { $0.start < $1.start }) {
            let frames = min(layer.count, total - layer.start)
            guard frames > 0 else { continue }
            // Kept here while its track is used: the track alone doesn't keep it.
            let source = AVURLAsset(url: layer.file)
            defer { withExtendedLifetime(source) {} }
            guard let sourceTrack = try await source.loadTracks(withMediaType: .video).first else {
                throw EditorError.invalidVideo(layer.file)
            }
            let i: Int
            if let free = overlayTracks.firstIndex(where: { $0.end <= layer.start }) { i = free } else {
                guard let made = asset.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw EditorError.invalidVideo(layer.file)
                }
                overlayTracks.append((made, 0))
                i = overlayTracks.count - 1
            }
            try Self.insertHolding(overlayTracks[i].track, from: sourceTrack, range: try await sourceTrack.load(.timeRange), first: layer.first,
                                   frames: frames, at: layer.start)
            overlayTracks[i].end = layer.start + frames
            trackOf[layer.id] = overlayTracks[i].track
        }
        var layerSpecs: [UUID: LayerSpec] = [:]
        var layerSegments: [LayerSegment] = []
        var drawn: [(look: LayerArt.Look, art: LayerArt.Drawn)] = []
        for layer in LayerClip.drawOrder(edit.layers) where layer.start < total {
            let frames = min(layer.count, total - layer.start)
            guard frames > 0 else { continue }
            let source = AVURLAsset(url: layer.file)
            guard let sourceTrack = try await source.loadTracks(withMediaType: .video).first, let overlay = trackOf[layer.id] else {
                throw EditorError.invalidVideo(layer.file)
            }
            let (size, orientation) = try await sourceTrack.load(.naturalSize, .preferredTransform)
            let sourceRange = try await sourceTrack.load(.timeRange)
            // An overlay's sound gets its own tracks, so it plays over the main clips' sound.
            var own: [AVMutableCompositionTrack] = []
            try await place(source, sourceStart: sourceRange.start + time(layer.first), frames: frames, at: layer.start,
                            audio: layer.audio, cut: (!edit.layers.contains { $0.stop == layer.start && $0.end == layer.first && $0.file == layer.file },
                                                      !edit.layers.contains { $0.start == layer.stop && $0.first == layer.end && $0.file == layer.file }),
                            into: &own)
            // The mask, border and shadow are drawn once here, for the preview and the export alike.
            let box = Self.pixelBox(layer.box, canvas: canvas)
            let bounds = CGRect(origin: .zero, size: size).applying(orientation)
            let content = LayerArt.contentRect(source: bounds.size, box: box.size, crop: layer.crop)
            let radius = CGFloat(layer.cornerRadius)
            // Pieces of one recording look the same, so they share it: a shadow is as big as the video.
            let look = LayerArt.Look(shape: layer.mask, box: box, radius: radius, feather: layer.feather, borderWidth: layer.borderWidth,
                                     borderColor: layer.borderColor, rotation: layer.rotation, shadow: layer.shadow, frame: canvas.size)
            let art = drawn.first { $0.look == look }?.art ?? LayerArt.Drawn(look)
            if !drawn.contains(where: { $0.look == look }) { drawn.append((look, art)) }
            let transform = orientation
                .concatenating(.init(translationX: -bounds.minX, y: -bounds.minY))
                .concatenating(.init(scaleX: content.width / bounds.width, y: content.height / bounds.height))
                .concatenating(.init(translationX: content.minX, y: content.minY))
            layerSpecs[layer.id] = LayerSpec(trackID: overlay.trackID, id: layer.id, transform: transform, box: box, rotation: layer.rotation,
                                             mask: art.mask.map { CIImage(cgImage: $0) }, border: art.border.map { CIImage(cgImage: $0) },
                                             shadow: art.shadow.map { CIImage(cgImage: $0) },
                                             backdrop: layer.backdrop.on ? layer.backdrop : nil,
                                             span: (Double(layer.start) / Double(frameRate), Double(frames) / Double(frameRate)),
                                             effects: layer.drawnEffects, upright: Self.upright(size: size, orientation: orientation),
                                             uprightSize: bounds.size, effectKey: layer.file.path)
            let from = Self.seekable(sourceRange.start + time(layer.first), in: sourceRange)
            layerSegments.append(LayerSegment(
                file: layer.file, sourceStart: from, frameCount: frames, start: layer.start,
                box: box, rotation: layer.rotation, content: content, art: art, backdrop: layer.backdrop,
                effects: layer.drawnEffects, upright: Self.upright(size: size, orientation: orientation), uprightSize: bounds.size,
                age: await Self.age(at: from, in: sourceTrack)))
        }

        // One instruction per stretch where nothing changes: split at clip, zoom and overlay edges.
        // The end of the last main clip counts too: an overlay or sound can play on after it.
        var cuts = Set([0, total] + spans.flatMap { [$0.first, $0.end] } + edit.zooms.flatMap { [$0.first, $0.end] }
                       + edit.layers.flatMap { [$0.start, $0.stop] })
        cuts = cuts.filter { $0 >= 0 && $0 <= total }
        let ordered = LayerClip.drawOrder(edit.layers)
        var instructions: [LayerInstruction] = []
        for (first, last) in zip(cuts.sorted(), cuts.sorted().dropFirst()) {
            var layers: [LayerSpec] = []
            if let span = spans.first(where: { $0.first <= first && first < $0.end }) {
                let zoom = edit.zooms.last { $0.first <= first && first < $0.end }
                layers.append(.main(trackID: track.trackID, file: span.file, effects: span.effects,
                                    frame: MainFrame(size: span.size, orientation: span.orientation, placement: span.placement,
                                                     zoom: zoom, canvas: canvas, background: edit.background)))
            }
            for layer in ordered where layer.start <= first && first < layer.stop {
                if let spec = layerSpecs[layer.id] { layers.append(spec) }
            }
            instructions.append(LayerInstruction(timeRange: CMTimeRange(start: time(first), end: time(last)), layers: layers,
                                                 background: edit.background, cutouts: cutouts, live: live))
        }
        self.asset = asset
        var configuration = try await AVVideoComposition.Configuration(for: asset, prototypeInstruction: nil)
        configuration.renderSize = canvas.size
        configuration.frameDuration = time(1)
        configuration.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        configuration.customVideoCompositorClass = LayerCompositor.self
        configuration.instructions = instructions
        self.video = AVVideoComposition(configuration: configuration)
        // Detached sound and narration: each on tracks of its own, so they play over everything else.
        for sound in edit.sounds {
            var own: [AVMutableCompositionTrack] = []
            try await place(AVURLAsset(url: sound.file), sourceStart: time(sound.first), frames: sound.count, at: sound.start,
                            audio: sound.audio, cut: (!edit.sounds.contains { $0.stop == sound.start && $0.end == sound.first && $0.file == sound.file },
                                                      !edit.sounds.contains { $0.start == sound.stop && $0.first == sound.end && $0.file == sound.file }),
                            into: &own)
        }
        self.segments = segments
        self.layers = layerSegments
        self.frames = edit.count
        if mixParameters.isEmpty {
            audioMix = nil
        } else {
            let mix = AVMutableAudioMix()
            for (track, at) in joins { mixParameters[track]?.audioTapProcessor = CutFades(outs: at.outs, ins: at.ins).tap() }
            mix.inputParameters = Array(mixParameters.values)
            audioMix = mix
        }
    }

    /// The track's own turn, moved so the upright picture starts at the origin.
    nonisolated static func upright(size: CGSize, orientation: CGAffineTransform) -> CGAffineTransform {
        let bounds = CGRect(origin: .zero, size: size).applying(orientation)
        return orientation.concatenating(.init(translationX: -bounds.minX, y: -bounds.minY))
    }

    /// An overlay's box in whole output pixels, even-sized for the encoder.
    nonisolated static func pixelBox(_ box: CGRect, canvas: VideoShape) -> CGRect {
        let renderSize = canvas.size
        let w = max(2, (box.width * renderSize.width / 2).rounded() * 2)
        let h = max(2, (box.height * renderSize.height / 2).rounded() * 2)
        return CGRect(x: (box.minX * renderSize.width).rounded(), y: (box.minY * renderSize.height).rounded(), width: w, height: h)
    }

    /// How a source picture is scaled and moved on the output, with the zoom on it. Without a placement it fills the output.
    nonisolated static func framing(size: CGSize, placement: ClipPlacement?, zoom: Zoom?, canvas: VideoShape) -> (scale: CGFloat, x: CGFloat, y: CGFloat) {
        let renderSize = canvas.size
        var fit = max(renderSize.width / size.width, renderSize.height / size.height)
        var fullX = (renderSize.width - size.width * fit) / 2
        var fullY = (renderSize.height - size.height * fit) / 2
        if let placement {
            let rect = placement.rect(source: size, canvas: canvas)
            fit *= placement.scale
            fullX = rect.minX
            fullY = rect.minY
        }
        guard let on = zoomFraming(zoom, canvas: canvas) else { return (fit, fullX, fullY) }
        return (fit * on.scale, fullX * on.scale + on.x, fullY * on.scale + on.y)
    }

    /// How a zoom scales and moves the whole picture, clips and background alike. Nil without one.
    nonisolated static func zoomFraming(_ zoom: Zoom?, canvas: VideoShape) -> (scale: CGFloat, x: CGFloat, y: CGFloat)? {
        guard let box = zoom?.box else { return nil }
        let renderSize = canvas.size
        let scale = min(Zoom.maxScale, 1 / max(box.width, box.height))
        let x = min(0, max(renderSize.width * (1 - scale), renderSize.width * (0.5 - box.midX * scale)))
        let y = min(0, max(renderSize.height * (1 - scale), renderSize.height * (0.5 - box.midY * scale)))
        return (scale, x, y)
    }

    /// Where a placed clip's whole picture lands, in whole output pixels, for the preview and the export alike.
    nonisolated static func placedRect(size: CGSize, placement: ClipPlacement, zoom: Zoom?, canvas: VideoShape) -> CGRect {
        let frame = framing(size: size, placement: placement, zoom: zoom, canvas: canvas)
        let x = frame.x.rounded(), y = frame.y.rounded()
        return CGRect(x: x, y: y, width: max(2, (frame.x + size.width * frame.scale).rounded() - x),
                      height: max(2, (frame.y + size.height * frame.scale).rounded() - y))
    }

    /// Where a point given as shares of the source picture lands in the output, with the zoom on it.
    nonisolated static func outputPoint(source size: CGSize, x: Double, y: Double, placement: ClipPlacement?, zoom: Zoom?, canvas: VideoShape) -> CGPoint {
        let frame = framing(size: size, placement: placement, zoom: zoom, canvas: canvas)
        return CGPoint(x: x * size.width * frame.scale + frame.x, y: y * size.height * frame.scale + frame.y)
    }

    nonisolated static func transform(size: CGSize, orientation: CGAffineTransform, placement: ClipPlacement?, zoom: Zoom?, canvas: VideoShape) -> CGAffineTransform {
        let bounds = CGRect(origin: .zero, size: size).applying(orientation)
        let scale: CGSize, origin: CGPoint
        if let placement {
            let rect = placedRect(size: bounds.size, placement: placement, zoom: zoom, canvas: canvas)
            scale = CGSize(width: rect.width / bounds.width, height: rect.height / bounds.height)
            origin = rect.origin
        } else {
            let frame = framing(size: bounds.size, placement: nil, zoom: zoom, canvas: canvas)
            scale = CGSize(width: frame.scale, height: frame.scale)
            origin = CGPoint(x: frame.x, y: frame.y)
        }
        return orientation
            .concatenating(.init(translationX: -bounds.minX, y: -bounds.minY))
            .concatenating(.init(scaleX: scale.width, y: scale.height))
            .concatenating(.init(translationX: origin.x, y: origin.y))
    }

    func item() -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = video
        item.audioMix = audioMix
        return item
    }

    /// A text item drawn into a transparent full-frame PNG, shown from `first` up to `end`.
    struct Overlay: Sendable {
        let png: Data
        let first: Int
        let end: Int
    }

    /// Draws each text item with the same view the preview uses, at the output size.
    static func overlays(for texts: [TextItem], canvas: VideoShape) -> [Overlay] {
        let size = canvas.size
        return texts.compactMap { item in
            guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let renderer = ImageRenderer(content: TextOverlay(item: item, canvas: canvas, size: size)
                .frame(width: size.width, height: size.height))
            renderer.scale = 1
            renderer.isOpaque = false
            guard let image = renderer.cgImage else { return nil }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return Overlay(png: data as Data, first: item.first, end: item.end)
        }
    }

    /// The export's pieces of work, each with about how long it takes (measured on an M4 Pro; only the shares matter).
    struct ExportPlan: Sendable {
        var sound: Int?
        var clips: [Int] = []
        var layers: [Int] = []
        var combine = 0
        var finish = 0
    }

    /// Lists the work before any of it starts, so progress is out of all of it.
    func plan(_ work: ExportWork, overlays: [Overlay] = [], captions: [Overlay] = [], inputs: [InputMark] = []) -> ExportPlan {
        var plan = ExportPlan()
        let size = canvas.size.width * canvas.size.height / 1_000_000
        if audioMix != nil { plan.sound = work.plan(.sound, cost: 0.2 + 0.0004 * Double(frames)) }
        plan.clips = segments.map { s in
            work.plan(.clips, cost: 0.3 + Double(s.frameCount) * 0.004 * size + (s.effects.isEmpty ? 0 : Double(s.frameCount) * 0.02))
        }
        plan.layers = layers.map { l in
            let area = l.box.width * l.box.height / 1_000_000
            return work.plan(.overlays, cost: 0.3 + Double(l.frameCount) * (0.004 + 0.01 * area) + (l.effects.isEmpty ? 0 : Double(l.frameCount) * 0.02))
        }
        let drawn = !(overlays.isEmpty && layers.isEmpty && inputs.isEmpty && captions.isEmpty)
        plan.combine = work.plan(.combine, cost: drawn ? 0.3 + Double(frames) * 0.004 * size : 0.2)
        plan.finish = work.plan(.finish, cost: 0.5)
        var extras: [String] = []
        if !layers.isEmpty { extras.append("overlays") }
        if !inputs.isEmpty { extras.append("clicks") }
        if !overlays.isEmpty { extras.append("text") }
        if !captions.isEmpty { extras.append("captions") }
        work.describe(extras: extras.isEmpty ? "Joining clips"
                      : "Adding " + (extras.count > 1 ? extras.dropLast().joined(separator: ", ") + " and " : "") + extras.last!)
        return plan
    }

    /// - Parameter work: told how far along it is, and can stop it. - Parameter plan: from `plan`, when it was made earlier.
    func export(to url: URL, overlays: [Overlay] = [], captions: [Overlay] = [], inputs: [InputMark] = [],
                work: ExportWork = ExportWork(), plan made: ExportPlan? = nil) async throws {
        let plan = made ?? plan(work, overlays: overlays, captions: captions, inputs: inputs)
        let slices = segments
        let layers = layers
        let total = frames
        let canvas = canvas, background = background
        // The sound is mixed by AVFoundation with the same volumes and fades the preview plays,
        // then laid under the picture FFmpeg makes.
        var sound: URL?
        defer { if let sound { try? FileManager.default.removeItem(at: sound) } }
        if let audioMix, let unit = plan.sound {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("demo-it-mix-\(getpid())-\(UUID().uuidString).m4a")
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                throw EditorError.exportFailed("Couldn't mix the sound.")
            }
            session.audioMix = audioMix
            session.timeRange = CMTimeRange(start: .zero, duration: asset.duration)
            sound = file
            nonisolated(unsafe) let mixing = session
            try await work.doing(unit) {
                // Cancelling its task is what ends an export for sure: `cancelExport` can leave this waiting for ever.
                let mix = Task { try await mixing.export(to: file, as: .m4a) }
                let stop = work.onStop { mix.cancel() }
                let watch = Task {
                    for await state in mixing.states(updateInterval: 0.25) {
                        if case .exporting(let progress) = state { work.set(unit, progress.fractionCompleted) }
                    }
                }
                defer { watch.cancel(); work.forget(stop) }
                try await mix.value
            }
        }
        try await Task.detached(priority: .userInitiated) {
            try Self.encode(slices, canvas: canvas, background: background, layers: layers, overlays: overlays, captions: captions, marks: inputs, sound: sound, total: total, to: url, work: work, plan: plan)
        }.value
    }

    nonisolated private static func encode(_ segments: [Segment], canvas: VideoShape, background: CanvasBackground?, layers: [LayerSegment], overlays: [Overlay], captions: [Overlay] = [],
                                           marks: [InputMark], sound: URL? = nil, total: Int = 0, to url: URL,
                                           work: ExportWork, plan: ExportPlan) throws {
        let manager = FileManager.default
        // The copy inside the app comes first. Homebrew's is only for builds made without it.
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ffmpeg").path
        guard let executable = [bundled, "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: {
            manager.isExecutableFile(atPath: $0)
        }) else {
            throw EditorError.exportUnavailable
        }
        let folder = url.deletingLastPathComponent().appendingPathComponent(".social-export-\(UUID().uuidString)")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }

        // Anything drawn over the clips means a second pass, so the first one is kept close to lossless.
        let plain = overlays.isEmpty && layers.isEmpty && marks.isEmpty && captions.isEmpty
        // What shows after the main clips end, under whatever plays on.
        let empty = background?.fill ?? "black"
        try all(segments.count) { index in
            let segment = segments[index], unit = plan.clips[index]
            let name = "segment-\(index).mp4"
            let frame = framing(size: segment.sourceSize, placement: nil, zoom: segment.zoom, canvas: canvas)
            let width = Int(ceil(segment.sourceSize.width * frame.scale / 2)) * 2
            let height = Int(ceil(segment.sourceSize.height * frame.scale / 2)) * 2
            let x = Int(max(0, -frame.x).rounded())
            let y = Int(max(0, -frame.y).rounded())
            // An effects copy starts with the right picture already.
            let (seconds, timing) = segment.effects.isEmpty ? seek(segment.sourceStart, age: segment.age) : seek(.zero, age: 0)
            // tpad holds the last picture when the sound runs on past the screen's last change.
            let hold = "\(timing),tpad=stop_mode=clone:stop=\(segment.frameCount)"
            let fill = "scale=\(width):\(height):flags=lanczos,crop=\(canvas.width):\(canvas.height):\(x):\(y)"
            let filter = segment.placement.map { Self.placedFilter(segment, $0, hold: hold, fill: fill, canvas: canvas, background: background) }
                ?? "\(hold),\(fill),setsar=1"
            var source = segment.file.path
            if !segment.effects.isEmpty {
                // Effects are drawn by Core Image into an upright copy of just this stretch, then framed as usual.
                let baked = folder.appendingPathComponent("fx-segment-\(index).mov")
                try EffectBake.render(file: segment.file, sourceStart: segment.sourceStart, frames: segment.frameCount,
                                      upright: segment.upright, size: segment.sourceSize, effects: segment.effects, to: baked,
                                      progress: { try work.check(); work.set(unit, 0.7 * $0) })
                source = baked.path
            }
            try ffmpeg(executable, directory: folder, arguments: [
                "-ss", seconds, "-i", source, "-map", "0:v:0", "-an",
                "-vf", filter, "-frames:v", String(segment.frameCount)
            ] + h264(plain ? .final : .working) + [name], work: work, unit: unit, frames: segment.frameCount, after: segment.effects.isEmpty ? 0 : 0.7)
        }
        let playlist = segments.indices.map { "file 'segment-\($0).mp4'\n" }.joined()
        try playlist.write(to: folder.appendingPathComponent("clips.txt"), atomically: true, encoding: .utf8)
        let joined = folder.appendingPathComponent(plain ? "export.mp4" : "joined.mp4")
        try ffmpeg(executable, directory: folder, arguments: [
            "-f", "concat", "-safe", "1", "-i", "clips.txt", "-c", "copy", "-movflags", "+faststart", joined.lastPathComponent
        ], work: work, unit: plain ? plan.combine : nil)
        var temporary = joined
        if !plain {
            // One more pass lays the overlay clips, then each text image, over the joined clips.
            // `n` is the output frame number at 30 fps.
            var inputs: [String] = ["-i", joined.lastPathComponent]
            var graph: [String] = []
            var last = "0:v"
            // An overlay that runs past the main clips plays over the background color.
            let mainFrames = segments.reduce(0) { $0 + $1.frameCount }
            let extra = (layers.map { $0.start + $0.frameCount }.max() ?? 0) - mainFrames
            if extra > 0 {
                graph.append("[0:v]tpad=stop_mode=add:stop=\(extra):color=\(empty)[base]")
                last = "base"
            }
            var input = 0
            // A stream moved to start on an output frame. Rounded to a whole tick: FFmpeg cuts off fractions, and a
            // stream that starts a tick early loses its last frame.
            func from(_ frame: Int) -> String { "setpts=PTS-STARTPTS+round(\(frame)/\(frameRate)/TB)" }
            func still(_ png: Data, _ name: String, first: Int, end: Int, at origin: CGPoint = .zero) throws {
                try png.write(to: folder.appendingPathComponent(name))
                input += 1
                inputs += ["-i", name]
                let out = "s\(input)"
                graph.append("[\(last)][\(input):v]overlay=\(Int(origin.x.rounded())):\(Int(origin.y.rounded())):eof_action=repeat:enable='between(n,\(first),\(max(first, end - 1)))'[\(out)]")
                last = out
            }
            try all(layers.count) { index in
                let layer = layers[index], unit = plan.layers[index]
                // The clip in its box: scaled and moved as the crop says, cut to its mask, with its border,
                // then turned. The mask, border and shadow are the same images the preview draws.
                let name = "layer-\(index).mov"
                let mask = "mask-\(index).png"
                try (layer.art.mask.map(LayerArt.png) ?? Data()).write(to: folder.appendingPathComponent(mask))
                var sourceInputs = ["-i", mask]
                let w = Int(layer.box.width), h = Int(layer.box.height)
                let c = layer.content
                let cx = max(0, -Int(c.minX)), cy = max(0, -Int(c.minY))
                let px = max(0, Int(c.minX)), py = max(0, Int(c.minY))
                let cw = max(2, min(Int(c.width) - cx, w - px)), ch = max(2, min(Int(c.height) - cy, h - py))
                // With the background removed, the copy has its own alpha: the box's mask multiplies it.
                let cutout = layer.effects.cutsOut
                let (seconds, timing) = layer.effects.isEmpty ? seek(layer.sourceStart, age: layer.age) : seek(.zero, age: 0)
                var filter = "[0:v]\(timing),tpad=stop_mode=clone:stop=\(layer.frameCount),scale=\(Int(c.width)):\(Int(c.height)):flags=lanczos,setsar=1,format=rgba,"
                    + "crop=\(cw):\(ch):\(cx):\(cy),pad=\(w):\(h):\(min(px, w - cw)):\(min(py, h - ch)):color=\(cutout ? "black@0" : "black")[v];"
                    + "[1:v]format=gray,scale=\(w):\(h)[m];"
                    + (cutout ? "[v]split[v1][v2];[v2]alphaextract[va];[va][m]blend=all_mode=multiply[am];[v1][am]alphamerge[a]"
                              : "[v][m]alphamerge[a]")
                var tail = "a"
                if let border = layer.art.border {
                    try LayerArt.png(border).write(to: folder.appendingPathComponent("border-\(index).png"))
                    sourceInputs += ["-i", "border-\(index).png"]
                    filter += ";[a][2:v]overlay=0:0[b]"
                    tail = "b"
                }
                if layer.rotation != 0 {
                    let angle = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), layer.rotation * .pi / 180)
                    filter += ";[\(tail)]rotate=\(angle):ow='ceil(rotw(\(angle))/2)*2':oh='ceil(roth(\(angle))/2)*2':c=none:bilinear=1[r]"
                    tail = "r"
                }
                var source = layer.file.path
                if !layer.effects.isEmpty {
                    let baked = folder.appendingPathComponent("fx-layer-\(index).mov")
                    try EffectBake.render(file: layer.file, sourceStart: layer.sourceStart, frames: layer.frameCount,
                                          upright: layer.upright, size: layer.uprightSize, effects: layer.effects, to: baked,
                                          progress: { try work.check(); work.set(unit, 0.7 * $0) })
                    source = baked.path
                }
                try ffmpeg(executable, directory: folder, arguments: ["-ss", seconds, "-i", source] + sourceInputs + [
                    "-filter_complex", filter,
                    "-map", "[\(tail)]", "-an", "-frames:v", String(layer.frameCount),
                    "-c:v", "prores_ks", "-profile:v", "4444", "-pix_fmt", "yuva444p10le", name
                ], work: work, unit: unit, frames: layer.frameCount, after: layer.effects.isEmpty ? 0 : 0.7)
            }
            for (index, layer) in layers.enumerated() {
                let end = layer.start + layer.frameCount
                if layer.backdrop.on {
                    // Dims (and blurs) everything drawn so far, fading in and out with the overlay.
                    let b = layer.backdrop
                    let fmt = { (v: Double) in String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), v) }
                    let start = Double(layer.start) / Double(frameRate), length = Double(layer.frameCount) / Double(frameRate)
                    let fade = min(b.fade, length / 2)
                    func fades(_ from: Double) -> String {
                        fade > 0 ? ",fade=in:st=\(fmt(from)):d=\(fmt(fade)):alpha=1,fade=out:st=\(fmt(from + length - fade)):d=\(fmt(fade)):alpha=1" : ""
                    }
                    if b.blur > 0 {
                        // A blurred copy shown only while the overlay plays.
                        graph.append("[\(last)]split[bk\(index)a][bk\(index)b]")
                        graph.append("[bk\(index)b]gblur=sigma=\(fmt(b.blur)),format=rgba,"
                                     + "trim=start_frame=\(layer.start):end_frame=\(end),\(from(layer.start))\(fades(start))[bk\(index)c]")
                        graph.append("[bk\(index)a][bk\(index)c]overlay=0:0:eof_action=pass[bk\(index)d]")
                        last = "bk\(index)d"
                    }
                    let hex = String(b.color.dropFirst()).prefix(6)
                    graph.append("color=c=0x\(hex):s=\(canvas.width)x\(canvas.height):r=\(frameRate):d=\(fmt(length)),"
                                 + "format=rgba,colorchannelmixer=aa=\(fmt(b.opacity))\(fades(0)),\(from(layer.start))[bk\(index)e]")
                    graph.append("[\(last)][bk\(index)e]overlay=0:0:eof_action=pass[bk\(index)f]")
                    last = "bk\(index)f"
                }
                if let shadow = layer.art.shadow { try still(LayerArt.png(shadow), "shadow-\(index).png", first: layer.start, end: end) }
                let name = "layer-\(index).mov"
                input += 1
                inputs += ["-i", name]
                graph.append("[\(input):v]\(from(layer.start))[l\(input)]")
                // Placed by its centre, which stays put however far it's turned.
                graph.append("[\(last)][l\(input)]overlay=x='\(layer.box.midX)-w/2':y='\(layer.box.midY)-h/2':eof_action=pass[v\(input)]")
                last = "v\(input)"
            }
            // Clicks and shortcuts: the same images the preview draws. A click is a short run of frames.
            for (index, mark) in marks.enumerated() {
                if mark.click {
                    let count = max(1, mark.end - mark.first)
                    var side = 0
                    for f in 0..<count {
                        guard let image = InputArt.click(mark.style, progress: CGFloat(f) / CGFloat(count)) else { continue }
                        side = image.width
                        try LayerArt.png(image).write(to: folder.appendingPathComponent(String(format: "click-%d-%03d.png", index, f)))
                    }
                    guard side > 0 else { continue }
                    input += 1
                    inputs += ["-framerate", String(frameRate), "-i", "click-\(index)-%03d.png"]
                    graph.append("[\(input):v]\(from(mark.first))[c\(input)]")
                    graph.append("[\(last)][c\(input)]overlay=x=\(mark.position(\.x, side: side)):y=\(mark.position(\.y, side: side)):eof_action=pass[v\(input)]")
                    last = "v\(input)"
                } else if let keys = mark.keys, let image = InputArt.keys(keys, style: mark.style) {
                    let centre = InputArt.keyCentre(mark.style, row: mark.row, canvas: canvas)
                    try still(LayerArt.png(image), "keys-\(index).png", first: mark.first, end: mark.end,
                              at: CGPoint(x: centre.x - CGFloat(image.width) / 2, y: centre.y - CGFloat(image.height) / 2))
                }
            }
            for (index, overlay) in overlays.enumerated() {
                try still(overlay.png, "text-\(index).png", first: overlay.first, end: overlay.end)
            }
            if !captions.isEmpty {
                // Captions are one stream of stills: each image held for its frames, a clear one between,
                // so a long transcript adds one input rather than hundreds.
                let fmt = { (frames: Int) in String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), Double(frames) / Double(frameRate)) }
                try CaptionText.clearFrame(canvas).write(to: folder.appendingPathComponent("caption-clear.png"))
                var list = "ffconcat version 1.0\n"
                var at = 0
                // A look that comes back (a word's state, a blink) reuses its file.
                var names: [Data: String] = [:]
                for caption in captions.sorted(by: { $0.first < $1.first }) {
                    let first = max(at, caption.first), end = max(first, caption.end)
                    guard end > first else { continue }
                    if first > at { list += "file 'caption-clear.png'\nduration \(fmt(first - at))\n" }
                    let name = names[caption.png] ?? "caption-\(names.count).png"
                    if names[caption.png] == nil {
                        names[caption.png] = name
                        try caption.png.write(to: folder.appendingPathComponent(name))
                    }
                    list += "file '\(name)'\nduration \(fmt(end - first))\n"
                    at = end
                }
                // The last entry is listed again so its duration counts, then the picture goes clear.
                list += "file 'caption-clear.png'\nduration \(fmt(1))\nfile 'caption-clear.png'\n"
                try list.write(to: folder.appendingPathComponent("captions.txt"), atomically: true, encoding: .utf8)
                input += 1
                inputs += ["-f", "concat", "-safe", "0", "-i", "captions.txt"]
                graph.append("[\(input):v]fps=\(frameRate),format=rgba,setpts=PTS-STARTPTS[cap]")
                graph.append("[\(last)][cap]overlay=0:0:eof_action=pass:repeatlast=0[captioned]")
                last = "captioned"
            }
            temporary = folder.appendingPathComponent("export.mp4")
            try ffmpeg(executable, directory: folder, arguments: inputs + [
                "-filter_complex", graph.joined(separator: ";"), "-map", "[\(last)]"
            ] + h264(.final) + [
                "-movflags", "+faststart", temporary.lastPathComponent
            ], work: work, unit: plan.combine, frames: mainFrames + max(0, extra))
        }
        if let sound {
            // Picture as made; sound as AAC at 48 kHz, padded with silence if the picture runs longer.
            let muxed = folder.appendingPathComponent("with-sound.mp4")
            // Sound that runs past the picture (narration over the end) plays over the background color.
            let pictureFrames = max(segments.reduce(0) { $0 + $1.frameCount }, layers.map { $0.start + $0.frameCount }.max() ?? 0)
            let pad = total - pictureFrames
            let video: [String] = pad > 0
                ? ["-vf", "tpad=stop_mode=add:stop=\(pad):color=\(empty)"] + h264(.final)
                : ["-c:v", "copy"]
            try ffmpeg(executable, directory: folder, arguments: [
                "-i", temporary.lastPathComponent, "-i", sound.path, "-map", "0:v:0", "-map", "1:a:0"] + video + [
                "-af", "apad", "-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-shortest",
                "-movflags", "+faststart", muxed.lastPathComponent
            ], work: work, unit: plan.finish, frames: total)
            temporary = muxed
        }
        // The last moment to stop: from here the file goes into place.
        try work.check()
        if manager.fileExists(atPath: url.path) {
            _ = try manager.replaceItemAt(url, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: url)
        }
    }

    /// A placed clip's own filter: its picture at its size, cut to the output, on the background.
    /// `hold` is the clip's frames, `fill` the framing that fills the output, for a blurred background.
    nonisolated private static func placedFilter(_ segment: Segment, _ placement: ClipPlacement, hold: String, fill: String,
                                                 canvas: VideoShape, background: CanvasBackground?) -> String {
        let size = segment.sourceSize
        let output = CGRect(origin: .zero, size: canvas.size)
        let rect = placedRect(size: size, placement: placement, zoom: segment.zoom, canvas: canvas)
        let shown = rect.intersection(output)
        let color = background?.fill ?? "black"
        let whole = "\(canvas.width):\(canvas.height)"
        let blurred = background?.kind == .blur
        let cutout = segment.effects.cutsOut
        // Every step keeps full color detail and exact pixels: the default rounds positions to even ones.
        let format = cutout ? "yuva444p" : "yuv444p"
        var picture: String?
        if shown.width >= 1, shown.height >= 1 {
            // Far zoomed in, only the part that shows is scaled, so the picture never gets too big to hold.
            var part = CGRect(origin: .zero, size: size), before = "", target = rect
            if rect.width * rect.height > 40_000_000 {
                let kx = rect.width / size.width, ky = rect.height / size.height
                let x0 = max(0, ((shown.minX - rect.minX) / kx / 2).rounded(.down) * 2 - 8), y0 = max(0, ((shown.minY - rect.minY) / ky / 2).rounded(.down) * 2 - 8)
                let x1 = min(size.width, ((shown.maxX - rect.minX) / kx).rounded(.up) + 8), y1 = min(size.height, ((shown.maxY - rect.minY) / ky).rounded(.up) + 8)
                part = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                before = "crop=\(Int(part.width)):\(Int(part.height)):\(Int(part.minX)):\(Int(part.minY)):exact=1,"
                let left = (rect.minX + part.minX * kx).rounded(), top = (rect.minY + part.minY * ky).rounded()
                target = CGRect(x: left, y: top, width: (rect.minX + part.maxX * kx).rounded() - left, height: (rect.minY + part.maxY * ky).rounded() - top)
            }
            picture = "\(before)scale=\(Int(target.width)):\(Int(target.height)):flags=lanczos,format=\(format),"
                + "crop=\(Int(shown.width)):\(Int(shown.height)):\(Int(shown.minX - target.minX)):\(Int(shown.minY - target.minY)):exact=1"
        }
        let at = "\(Int(shown.minX.isFinite ? shown.minX : 0)):\(Int(shown.minY.isFinite ? shown.minY : 0))"
        if !blurred, !cutout, let picture { return "\(hold),\(picture),pad=\(whole):\(at):color=\(color),setsar=1" }
        // The blurred copy isn't needed where the picture covers it.
        if !cutout, shown == output, let picture { return "\(hold),\(picture),setsar=1" }
        let back: String
        if let background, blurred {
            back = "\(fill),format=yuv444p,gblur=sigma=\(background.sigma(canvas))"
        } else {
            back = "scale=\(whole),format=yuv444p,drawbox=x=0:y=0:w=iw:h=ih:color=\(color):t=fill"
        }
        guard let picture else { return "\(hold),\(back),setsar=1" }
        return "\(hold),split[p0][p1];[p0]\(back)[back];[p1]\(picture)[front];[back][front]overlay=\(at):format=yuv444,setsar=1"
    }

    private enum Quality { case working, final }

    /// Apple's H.264 encoder, which FFmpeg can use without x264 and its GPL license.
    /// No B-frames, so the separate clips join without shifting a frame.
    nonisolated private static func h264(_ quality: Quality) -> [String] {
        #if arch(arm64)
        let amount = ["-q:v", quality == .final ? "75" : "90"]
        #else
        // Constant quality needs Apple silicon.
        let amount = ["-b:v", quality == .final ? "24M" : "60M"]
        #endif
        return ["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-profile:v", "high", "-bf", "0", "-g", "60"] + amount + ["-pix_fmt", "yuv420p"]
    }

    /// Runs FFmpeg to the end. Its own count of frames made moves `unit` on, from `after` to 1.
    nonisolated private static func ffmpeg(_ executable: String, directory: URL, arguments: [String], work: ExportWork,
                                           unit: Int?, frames: Int = 0, after: Double = 0) throws {
        func run() throws {
            let process = Process()
            let errors = Pipe(), progress = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.currentDirectoryURL = directory
            process.arguments = ["-nostdin", "-hide_banner", "-loglevel", "error", "-nostats", "-stats_period", "0.25", "-progress", "pipe:1"] + arguments
            process.standardError = errors
            process.standardOutput = progress
            progress.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; return }
                guard let unit, frames > 0 else { return }
                // Reports are short lines, "frame=123". A line split between two reads is only a missed report.
                let count = String(decoding: data, as: UTF8.self).split(separator: "\n").last { $0.hasPrefix("frame=") }
                if let n = count.flatMap({ Double($0.dropFirst(6).trimmingCharacters(in: .whitespaces)) }) {
                    work.set(unit, min(0.99, after + (1 - after) * n / Double(frames)))
                }
            }
            defer { progress.fileHandleForReading.readabilityHandler = nil }
            try work.start(process)
            defer { work.ended(process) }
            let detail = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try work.check()
            if process.terminationStatus != 0 {
                throw EditorError.exportFailed(String(decoding: detail, as: UTF8.self))
            }
        }
        if let unit { try work.doing(unit, run) } else { try work.check(); try run() }
    }

    /// How many clips are drawn at once.
    nonisolated static let together = 3

    /// Does `count` pieces of work, a few at a time. The first that fails ends the rest.
    nonisolated private static func all(_ count: Int, _ body: @escaping @Sendable (Int) throws -> Void) throws {
        let queue = OperationQueue(), lock = NSLock()
        queue.maxConcurrentOperationCount = together
        queue.qualityOfService = .userInitiated
        nonisolated(unsafe) var failed: Error?
        for i in 0..<count {
            queue.addOperation {
                lock.lock(); let over = failed != nil; lock.unlock()
                if over { return }
                do { try autoreleasepool { try body(i) } } catch { lock.lock(); if failed == nil { failed = error }; lock.unlock() }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        if let failed { throw failed }
    }
}

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// Finished recordings wait here until the editor window is open to take them.
@MainActor
final class PendingClips {
    static let shared = PendingClips()
    private var files: [URL] = []
    /// Something to tell the person about the recording, such as a clip that can't be read.
    private var note: String?
    func put(_ more: [URL], note: String? = nil) {
        files += more
        if let note { self.note = note }
    }
    var isWaiting: Bool { !files.isEmpty || note != nil }
    func take() -> (files: [URL], note: String?) {
        defer { files = []; note = nil }
        return (files, note)
    }
}

extension Notification.Name {
    /// Posted after finished recordings are queued in `PendingClips`.
    static let demoItClipsReady = Notification.Name("demoItClipsReady")
}

/// Lets AppKit code open SwiftUI windows. The menu commands fill it in at launch.
@MainActor
final class WindowOpener {
    static let shared = WindowOpener()
    var openEditor: () -> Void = {}
    var openWelcome: () -> Void = {}
    var closeWelcome: () -> Void = {}
    var openSettings: () -> Void = {}
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var observers: [NSObjectProtocol] = []

    // MARK: One copy at a time

    /// A copy of this app that was already open. Two would share the same settings and permissions, so this one
    /// hands over to it and closes.
    private var openAlready: NSRunningApplication?
    private var filesToHandOver: [URL] = []

    /// The copy that was opened first, or nil if this one was. Copies that are on their way out don't count.
    static func earlierCopy() -> NSRunningApplication? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        let me = NSRunningApplication.current
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).first { other in
            guard other.processIdentifier != me.processIdentifier, !other.isTerminated, kill(other.processIdentifier, 0) == 0 else { return false }
            let theirs = other.launchDate ?? .distantPast, mine = me.launchDate ?? Date()
            return theirs == mine ? other.processIdentifier < me.processIdentifier : theirs < mine
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        openAlready = Self.earlierCopy()
    }

    /// Brings the other copy forward, with any files this one was opened with, and closes without saving anything.
    private func handOver(to other: NSRunningApplication) {
        if !filesToHandOver.isEmpty, let app = other.bundleURL {
            let done = DispatchSemaphore(value: 0)
            NSWorkspace.shared.open(filesToHandOver, withApplicationAt: app, configuration: .init()) { _, _ in done.signal() }
            _ = done.wait(timeout: .now() + 5)
        }
        NSApp.yieldActivation(to: other)
        other.activate(from: .current)
        exit(0)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let openAlready {
            if !openAlready.isTerminated { handOver(to: openAlready) }
            // It quit in the meantime, so this copy carries on, with the files it was keeping.
            self.openAlready = nil
            if !filesToHandOver.isEmpty { application(NSApp, open: filesToHandOver) }
        }
        Updater.shared.start()
        _ = Permissions.screenAskedBefore
        if Permissions.granted(.screen) && Permissions.screenAsked { Permissions.screenAsked = false }
        // The app opens to the welcome window. The editor and the capture bar never open together on their own.
        NSLog("demo it: Screen Recording preflight %@", CGPreflightScreenCaptureAccess() ? "granted" : "not granted")
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .demoItCaptureFinished, object: nil, queue: .main) { note in
            let files = note.object as? [URL] ?? []
            Task { @MainActor in
                PendingClips.shared.put(files)
                if !EditorModel.shared.restoreEditor() { WindowOpener.shared.openEditor() }
                NotificationCenter.default.post(name: .demoItClipsReady, object: nil)
            }
        })
        // Closing the bar without recording goes back to where you were: the editor, or the welcome window.
        observers.append(center.addObserver(forName: .demoItCaptureClosed, object: nil, queue: .main) { _ in
            Task { @MainActor in
                if !EditorModel.shared.restoreEditor() {
                    if EditorModel.shared.edit.clips.isEmpty { WindowOpener.shared.openWelcome() } else { WindowOpener.shared.openEditor() }
                }
            }
        })
    }

    /// Files opened with demo it (Finder, the Dock icon, or `open -a`): projects open, movies become clips.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter { $0.isFileURL }
        guard !files.isEmpty else { return }
        if openAlready != nil { filesToHandOver += files; return }
        guard !CaptureCoordinator.shared.model.isCapturing else { return }
        CaptureCoordinator.shared.model.close(recorded: true)
        WindowOpener.shared.closeWelcome()
        // A project file (double-clicked in Finder) opens as the project; movies are added as clips.
        if let project = files.first(where: ProjectFile.isProject) {
            EditorModel.shared.newProject()
            EditorModel.shared.openEdit(project)
            WindowOpener.shared.openEditor()
            return
        }
        let movies = files
        PendingClips.shared.put(movies)
        WindowOpener.shared.openEditor()
        NotificationCenter.default.post(name: .demoItClipsReady, object: nil)
    }

    /// Closing the editor or the bar keeps demo it running in the Dock.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Quitting while recording

    private var quitTask: Task<Void, Never>?
    enum QuitAnswer { case whenSaved, stay }
    /// What the person last answered when asked about quitting during a recording.
    static var quitAnswer: QuitAnswer?

    /// Quitting during a recording, or while one is still being saved, can lose its end, so ask first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = CaptureCoordinator.shared.model
        // While it's starting, nothing has been recorded yet.
        guard model.isCapturing, model.phase != .starting else { return askAboutExport() }
        // Asked again: this answer replaces the last one.
        quitTask?.cancel()
        quitTask = nil
        let saving = model.phase == .finishing
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = saving ? "demo it is still saving your recording" : "demo it is still recording"
        alert.informativeText = "If you quit now, you could lose clips that aren’t saved yet."
        alert.addButton(withTitle: saving ? "Quit When Saved" : "Stop, Save and Quit")
        let stay = alert.addButton(withTitle: saving ? "Don’t Quit" : "Keep Recording")
        stay.keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Quit Now").hasDestructiveAction = true
        NSApp.activate()
        let answer = alert.runModal()
        switch answer {
        case .alertFirstButtonReturn:
            Self.quitAnswer = .whenSaved
            quitWhenSaved()
        case .alertThirdButtonReturn: return askAboutExport()
        default:
            Self.quitAnswer = .stay
            Relaunch.cancel()
        }
        return .terminateCancel
    }

    /// Quitting stops an export part way, so ask first. Either way nothing half made is left behind.
    private func askAboutExport() -> NSApplication.TerminateReply {
        let run = EditorModel.shared.exporting
        guard run.isRunning else { return .terminateNow }
        quitTask?.cancel()
        let alert = NSAlert()
        alert.messageText = "demo it is still exporting"
        alert.informativeText = "\(run.name) is \(run.percent)% done. If you stop it, you’ll need to export again."
        alert.addButton(withTitle: "Quit When Done")
        alert.addButton(withTitle: "Don’t Quit").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Stop Export and Quit").hasDestructiveAction = true
        NSApp.activate()
        let answer = alert.runModal()
        guard answer != .alertSecondButtonReturn else { Relaunch.cancel(); return .terminateCancel }
        quitTask = Task {
            if answer == .alertThirdButtonReturn { await run.cancelAndWait() } else { await run.wait() }
            guard !Task.isCancelled else { return }
            // It stays open to say what went wrong.
            if case .failed = run.phase { Relaunch.cancel(); return }
            NSApp.terminate(nil)
        }
        return .terminateCancel
    }

    /// Stops if it's still recording, waits for the clips to be saved and added to the project, then quits. If
    /// something went wrong with them, the editor stays open to say so.
    private func quitWhenSaved() {
        let model = CaptureCoordinator.shared.model
        model.stop()
        quitTask = Task {
            while model.isHandingOver, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .milliseconds(500))   // The editor window opens and takes the clips.
            let limit = Date().addingTimeInterval(60)
            while PendingClips.shared.isWaiting || EditorModel.shared.busy, Date() < limit, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard !Task.isCancelled else { return }
            guard !EditorModel.shared.statusIsError, !model.isCapturing else { Relaunch.cancel(); return }
            NSApp.terminate(nil)
        }
    }

    /// Clicking the Dock icon with nothing open brings back the welcome window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows && !CaptureCoordinator.shared.model.isOpen {
            if !EditorModel.shared.restoreEditor() { WindowOpener.shared.openWelcome() }
        }
        return true
    }
}

@main
struct DemoIt: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // Launch always starts at the welcome window. Without this, macOS reopens whatever was open at the last
        // quit, which brought back the full editor (and, before, the capture bar) on its own.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true, "NSQuitAlwaysKeepsWindows": false])
    }

    var body: some Scene {
        Window("Welcome to demo it", id: "welcome") { WelcomeView(model: .shared) }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentSize)
            .defaultPosition(.center)
            .defaultLaunchBehavior(.presented)
            .restorationBehavior(.disabled)
        Window("demo it", id: "editor") { EditorView(model: .shared) }
            .defaultSize(width: 1440, height: 900)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
            .commands { DemoItCommands() }
        Window("Feedback", id: "feedback") { FeedbackView(draft: .shared) }
            .windowResizability(.contentSize)
            .defaultPosition(.center)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
        Settings { SettingsView() }
    }
}
