import AVFoundation
import SwiftUI

/// The size of a project's video, saved with the project. Every place that draws or measures the picture
/// (preview, zooms, text, captions, clicks, overlays, export, tutorial page) takes it from the edit.
struct VideoShape: Codable, Hashable, Sendable {
    let width: Int
    let height: Int

    /// Even-sized, as the encoder needs, and never too small or too large to encode.
    nonisolated init(width: Int, height: Int) {
        func even(_ n: Int) -> Int { min(4096, max(16, n)) / 2 * 2 }
        self.width = even(width)
        self.height = even(height)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(width: try c.decode(Int.self, forKey: .width), height: try c.decode(Int.self, forKey: .height))
    }

    /// What every project was before projects had a shape, and what a file without one opens as.
    nonisolated static let vertical = VideoShape(width: 1080, height: 1920)
    static let presets: [(shape: VideoShape, ratio: String)] = [
        (.vertical, "9:16"),
        (VideoShape(width: 1920, height: 1080), "16:9"),
        (VideoShape(width: 1080, height: 1080), "1:1"),
        (VideoShape(width: 1080, height: 1350), "4:5"),
        (VideoShape(width: 1440, height: 1080), "4:3"),
    ]

    nonisolated var size: CGSize { CGSize(width: width, height: height) }
    nonisolated var aspect: CGFloat { CGFloat(width) / CGFloat(height) }
    /// Text, captions, clicks and shortcuts are sized for a picture 1080 pixels on its short side. This scales
    /// them to this one, so they look the same size on every shape. It is 1 for all the presets.
    nonisolated var unit: CGFloat { CGFloat(min(width, height)) / 1080 }
    /// Tall enough that social apps draw their own buttons over it.
    nonisolated var isSocial: Bool { aspect < 0.7 }

    var ratio: String? { Self.presets.first { $0.shape == self }?.ratio }
    var pixels: String { "\(width) × \(height)" }
    var name: ShapeName { ShapeName(size) }
    var spoken: String { name.spoken }

    /// A recording's own shape: its long side at most 2560 pixels, and at least 1280 so text drawn on it stays sharp.
    static func own(_ source: CGSize) -> VideoShape {
        guard source.width.isFinite, source.height.isFinite, source.width > 0, source.height > 0 else { return .vertical }
        // A very thin strip is cropped rather than made into a video nothing will play.
        let aspect = min(4, max(0.25, source.width / source.height))
        let long = min(2560, max(1280, max(source.width, source.height)))
        let w = aspect >= 1 ? long : long * aspect, h = aspect >= 1 ? long / aspect : long
        return VideoShape(width: Int((w / 2).rounded()) * 2, height: Int((h / 2).rounded()) * 2)
    }

    /// The shape a new project takes from its first recording: a preset's size when it has a preset's ratio
    /// (within 1%, for the rounding of a region to whole pixels), otherwise its own shape.
    static func fitting(_ source: CGSize) -> VideoShape {
        guard source.width > 0, source.height > 0 else { return .vertical }
        let aspect = source.width / source.height
        return presets.first { abs(aspect / $0.shape.aspect - 1) < 0.01 }?.shape ?? own(source)
    }
}

/// A shape in words, for a project or a recording: "Vertical 9:16", "Horizontal 16:9", "Square 1:1", or just the
/// word when it's near no common ratio. Every place that names a shape takes it from here.
struct ShapeName: Equatable {
    let word: String
    let ratio: String?
    /// "1920 × 1080"
    let pixels: String
    let aspect: CGFloat
    /// For VoiceOver: the words, then the exact size.
    let spoken: String

    private static let ratios: [(name: String, aspect: CGFloat)] = [
        ("16:9", 16 / 9), ("16:10", 1.6), ("3:2", 1.5), ("4:3", 4 / 3), ("5:4", 1.25), ("1:1", 1), ("21:9", 21 / 9),
    ]

    init(_ size: CGSize) {
        let w = max(1, size.width), h = max(1, size.height), long = max(w, h) / min(w, h)
        aspect = w / h
        // Sides within 3% of each other look square.
        word = long < 1.03 ? "Square" : w > h ? "Horizontal" : "Vertical"
        ratio = Self.ratios.first { abs(long / $0.aspect - 1) < 0.01 }.map {
            w >= h ? $0.name : $0.name.split(separator: ":").reversed().joined(separator: ":")
        }
        pixels = "\(Int(w.rounded())) × \(Int(h.rounded()))"
        spoken = word + (ratio.map { " " + $0.replacingOccurrences(of: ":", with: " by ") } ?? "")
            + ", \(Int(w.rounded())) by \(Int(h.rounded())) pixels"
    }

    var text: String { ratio.map { "\(word) \($0)" } ?? word }
}

/// How much of a recording shows when it fills a video of another shape: its middle, with the sides or the top and
/// bottom cut off. Or, for a clip placed by hand, the part that's on the video.
struct ShapeCrop: Equatable {
    /// The part that shows, as shares of the recording.
    let shown: CGRect

    init(source: CGFloat, video: CGFloat) {
        let width = min(1, video / source), height = min(1, source / video)
        shown = CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
    }

    init(source: CGSize, placement: ClipPlacement?, canvas: VideoShape) {
        if let placement { self.init(shown: placement.visible(source: source, canvas: canvas)) }
        else { self.init(source: source.width / source.height, video: canvas.aspect) }
    }

    private init(shown: CGRect) { self.shown = shown }

    /// Under 2% is rounding, not something anyone would see.
    var isVisible: Bool { min(shown.width, shown.height) < 0.98 }
    /// The edges cut off, in words: "sides", "left side and top".
    var edges: String {
        let left = shown.minX > 0.005, right = shown.maxX < 0.995, top = shown.minY > 0.005, bottom = shown.maxY < 0.995
        let across = left && right ? "sides" : left ? "left side" : right ? "right side" : nil
        let down = top && bottom ? "top and bottom" : top ? "top" : bottom ? "bottom" : nil
        if let across, let down { return "\(across)\(top && bottom ? ", " : " and ")\(down)" }
        return across ?? down ?? "edges"
    }
}

/// A shape's name with a small outline in that shape. The exact size is in the tooltip and for VoiceOver.
struct ShapeTag: View {
    let name: ShapeName
    init(_ size: CGSize) { name = ShapeName(size) }

    var body: some View {
        // The same area whatever the shape, inside a 14-point slot, so tags in a list line up.
        let a = min(2.4, max(1 / 2.4, name.aspect))
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1.5).strokeBorder(lineWidth: 1.25)
                .frame(width: 9 * a.squareRoot(), height: 9 / a.squareRoot())
                .frame(width: 14, height: 14)
            Text(name.text).font(.system(size: 11)).lineLimit(1).fixedSize()
        }
        // Darker than secondary, which falls under 4.5:1 on the light panels.
        .foregroundStyle(.primary.opacity(0.78))
        .help(name.pixels + " pixels")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name.spoken)
    }
}

/// Where text should stay. On tall video this is the part social apps don't cover with their own buttons and
/// captions (approximate: it varies by app and changes over time); on other shapes, an even margin.
enum SafeArea {
    nonisolated static func rect(_ shape: VideoShape) -> CGRect {
        shape.isSocial ? CGRect(x: 0.08, y: 0.09, width: 0.73, height: 0.68) : margin
    }
    nonisolated static let margin = CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
}

// MARK: - Changing shape

extension Edit {
    /// Nothing in the project yet, so its first recording may set the shape.
    var hasNoContent: Bool { clips.isEmpty && layers.isEmpty && texts.isEmpty && sounds.isEmpty }

    /// Changes the video's shape and moves what's on it to suit: zooms stay on the same part of the
    /// recording, clips placed by hand keep showing the same part of it, and overlays and text keep their size and
    /// stay on the picture. A camera take still where it landed, in a corner, goes where a new one would land in the new shape.
    @MainActor
    mutating func reshape(to new: VideoShape, sourceSize: (URL) -> CGSize?) {
        let old = canvas
        guard new != old else { return }
        canvas = new
        let grow = new.unit / old.unit

        for i in zooms.indices {
            // A zoom's box is in shares of the picture, which shows a different part of the source now.
            guard let clip = clip(at: zooms[i].first), let source = sourceSize(clip.file) else { continue }
            let box = zooms[i].box
            let a = Render.framing(size: source, placement: clip.placement, zoom: nil, canvas: old)
            let b = Render.framing(size: source, placement: clip.placement?.reshaped(source: source, from: old, to: new), zoom: nil, canvas: new)
            let x = ((box.midX * old.size.width - a.x) / a.scale * b.scale + b.x) / new.size.width
            let y = ((box.midY * old.size.height - a.y) / a.scale * b.scale + b.y) / new.size.height
            zooms[i].box = Zoom.fitted(CGRect(x: x - box.width / 2, y: y - box.height / 2, width: box.width, height: box.height))
        }

        // After the zooms, which follow both the old and the new placement.
        for i in clips.indices {
            guard let placement = clips[i].placement, let source = sourceSize(clips[i].file) else { continue }
            clips[i].placement = placement.reshaped(source: source, from: old, to: new)
        }

        let presenter = PresenterStyle.current
        for i in layers.indices {
            let camera = CameraTake.isTake(layers[i].file) ? sourceSize(layers[i].file) : nil
            let corner = camera.flatMap { presenter.corner(of: layers[i], source: $0, in: old) }
            layers[i].cornerRadius *= grow
            layers[i].borderWidth *= grow
            layers[i].feather *= grow
            layers[i].shadow.blur *= grow
            layers[i].shadow.x *= grow
            layers[i].shadow.y *= grow
            layers[i].crop.x = (layers[i].crop.x * grow).rounded()
            layers[i].crop.y = (layers[i].crop.y * grow).rounded()
            guard !layers[i].isFullFrame else { continue }
            let box = layers[i].box
            var w = box.width * old.size.width * grow, h = box.height * old.size.height * grow
            let shrink = min(1, new.size.width / w, new.size.height / h)
            w *= shrink; h *= shrink
            let x = Self.keep(from: box.minX * old.size.width, length: box.width * old.size.width, in: old.size.width,
                              grow: grow, newLength: w, newIn: new.size.width)
            let y = Self.keep(from: box.minY * old.size.height, length: box.height * old.size.height, in: old.size.height,
                              grow: grow, newLength: h, newIn: new.size.height)
            layers[i].box = CGRect(x: x / new.size.width, y: y / new.size.height, width: w / new.size.width, height: h / new.size.height)
            if let camera, let corner {
                var style = presenter
                style.corner = corner
                let place = style.box(for: layers[i], source: camera, in: new)
                layers[i].crop = LayerArt.crop(layers[i].crop, source: camera, from: Render.pixelBox(layers[i].box, canvas: new).size,
                                               to: Render.pixelBox(place, canvas: new).size)
                layers[i].box = place
            }
        }

        for i in texts.indices {
            if let w = texts[i].width { texts[i].width = min(0.95, w * old.size.width * grow / new.size.width) }
            if let h = texts[i].height { texts[i].height = min(0.95, h * old.size.height * grow / new.size.height) }
            // Measured as it will be drawn, so none of it ends up off the picture.
            var drawn = CGSize.zero
            ImageRenderer(content: TextLabel(item: texts[i], canvas: new, scale: 1)).render { size, _ in drawn = size }
            let turn = texts[i].rotation * .pi / 180
            let halfW = (abs(drawn.width * cos(turn)) + abs(drawn.height * sin(turn))) / 2 / new.size.width
            let halfH = (abs(drawn.width * sin(turn)) + abs(drawn.height * cos(turn))) / 2 / new.size.height
            texts[i].x = halfW >= 0.5 ? 0.5 : min(1 - halfW, max(halfW, texts[i].x))
            texts[i].y = halfH >= 0.5 ? 0.5 : min(1 - halfH, max(halfH, texts[i].y))
        }
    }

    private func clip(at frame: Int) -> Clip? {
        var start = 0
        for clip in clips {
            if frame < start + clip.count { return clip }
            start += clip.count
        }
        return clips.last
    }

    /// Where a box goes along one side of the new picture: as far from the nearer edge as it was, or still
    /// centred, and always on the picture.
    private static func keep(from: CGFloat, length: CGFloat, in total: CGFloat, grow: CGFloat, newLength: CGFloat, newIn: CGFloat) -> CGFloat {
        let before = from, after = total - from - length
        let place = abs(before - after) < 4 ? (newIn - newLength) / 2
            : before < after ? before * grow : newIn - newLength - after * grow
        return min(max(0, newIn - newLength), max(0, place))
    }
}

extension EditorModel {
    /// The project's video size in pixels.
    var canvas: CGSize { edit.canvas.size }

    /// The shapes to offer: the first recording's own, when it isn't one of the presets, then the presets.
    /// The project's shape is always among them.
    var shapeChoices: [(shape: VideoShape, title: String)] {
        var list = VideoShape.presets.map { (shape: $0.shape, title: "\($0.shape.name.text) · \($0.shape.pixels)") }
        if let first = edit.clips.first, let size = sourceSize(first.file) {
            let own = VideoShape.own(size)
            // A preset at a preset's ratio, unless the recording has more detail than the preset keeps.
            if VideoShape.fitting(size) == own || max(own.width, own.height) > 1920 {
                list.insert((own, "Same as Recording · \(own.pixels)"), at: 0)
            }
        }
        if !list.contains(where: { $0.shape == edit.canvas }) { list.insert((edit.canvas, "Custom · \(edit.canvas.pixels)"), at: 0) }
        return list
    }

    func setShape(_ shape: VideoShape) {
        guard shape != edit.canvas, !edit.hasNoContent else { return }
        change { $0.reshape(to: shape) { self.sourceSize($0) } }
        previewZoom = nil
        previewPan = .zero
        AccessibilityNotification.Announcement("Video shape, \(shape.spoken)").post()
    }
}

/// Chooses a video shape, in the project's inspector and for a new project from this one.
struct VideoShapePicker: View {
    @ObservedObject var model: EditorModel
    @Binding var selection: VideoShape

    var body: some View {
        Picker("Shape", selection: $selection) {
            ForEach(model.shapeChoices, id: \.shape) { Text($0.title).tag($0.shape) }
        }
        .accessibilityLabel("Video shape")
        .accessibilityValue(selection.spoken)
        .help("The shape and size of the finished video. Recordings fill it, so a different shape crops their edges. Select a clip to choose what shows.")
    }
}

/// The same choice in the menu bar, for the keyboard.
struct VideoShapeMenu: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        Picker("Video Shape", selection: Binding(get: { model.edit.canvas }, set: { model.setShape($0) })) {
            ForEach(model.shapeChoices, id: \.shape) { Text($0.title).tag($0.shape) }
        }
        .disabled(model.edit.hasNoContent)
    }
}

// MARK: - Reading shapes from files

/// Reads just enough of a file to name its shape, away from the main thread.
nonisolated enum ShapeReader {
    struct Movie: Sendable { let size: CGSize; let seconds: Double }

    private struct Peek: Decodable {
        struct Size: Decodable { let width: Int; let height: Int }
        struct Item: Decodable {}
        let clips: [Item]
        let canvas: Size?
    }

    /// A saved project's video size, without opening any of its recordings. Nil when it can't be read.
    static func project(_ url: URL) async -> CGSize? {
        // A file read can wait a long time on a slow disk, so it stays off Swift's shared threads.
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                guard !needsDownload(url), let data = try? Data(contentsOf: url),
                      let peek = try? JSONDecoder().decode(Peek.self, from: data) else { done.resume(returning: nil); return }
                // Projects from before they had a shape are all vertical.
                let shape = peek.canvas.map { VideoShape(width: $0.width, height: $0.height) } ?? .vertical
                done.resume(returning: shape.size)
            }
        }
    }

    /// A movie's upright size and its length, from its header.
    static func movie(_ url: URL) async -> Movie? {
        guard !needsDownload(url) else { return nil }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (size, turn) = try? await track.load(.naturalSize, .preferredTransform),
              let length = try? await asset.load(.duration), length.seconds.isFinite else { return nil }
        let upright = CGRect(origin: .zero, size: size).applying(turn).size
        return upright.width > 0 && upright.height > 0 ? Movie(size: upright, seconds: length.seconds) : nil
    }

    /// Still only in iCloud. Looking at it would download it.
    static func needsDownload(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isUbiquitousItem == true else { return false }
        return values.ubiquitousItemDownloadingStatus == .notDownloaded
    }
}

// MARK: - The import window

/// What's selected in the system's file window, shown in the area it leaves for the app: a movie's shape, size and
/// length, or a count of the shapes, and whether any will be cropped.
@MainActor
final class ImportDetails: NSObject, ObservableObject, NSOpenSavePanelDelegate {
    struct Entry { var size: CGSize; var seconds: Double?; var bytes: Int? }
    @Published private(set) var single: Entry?
    @Published private(set) var line = ImportDetails.empty
    @Published private(set) var note = ""
    /// The open project's shape, or nil when the first movie will set it.
    private let project: VideoShape?
    private var known: [URL: Entry] = [:]
    private var task: Task<Void, Never>?
    private static let empty = "Select a movie to see its shape and length."

    init(project: VideoShape?) { self.project = project }

    func attach(to panel: NSOpenPanel) {
        let view = NSHostingView(rootView: ImportDetailsView(details: self))
        view.frame = CGRect(x: 0, y: 0, width: 520, height: 58)
        panel.accessoryView = view
        panel.isAccessoryViewDisclosed = true
        // The panel holds this weakly; the view above keeps it for as long as the panel is open.
        panel.delegate = self
    }

    nonisolated func panelSelectionDidChange(_ sender: Any?) {
        MainActor.assumeIsolated { show((sender as? NSOpenPanel)?.urls ?? []) }
    }

    func show(_ selected: [URL]) {
        task?.cancel()
        // As `EditorModel.add` does: a camera take comes in with its screen clip.
        let files = selected.filter { f in
            (try? f.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true && !selected.contains { CameraTake.camera(for: $0).standardizedFileURL == f.standardizedFileURL }
        }
        guard !files.isEmpty else { single = nil; line = Self.empty; note = ""; return }
        task = Task {
            for file in files where known[file] == nil {
                let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                if ProjectFile.isProject(file) {
                    if let size = await ShapeReader.project(file) { known[file] = Entry(size: size, seconds: nil, bytes: bytes) }
                } else if let movie = await ShapeReader.movie(file) {
                    known[file] = Entry(size: movie.size, seconds: movie.seconds, bytes: bytes)
                }
                if Task.isCancelled { return }
            }
            summarize(files)
        }
    }

    private func summarize(_ files: [URL]) {
        let entries = files.compactMap { known[$0] }
        single = files.count == 1 ? entries.first : nil
        if files.count == 1 {
            guard let entry = entries.first else {
                line = ShapeReader.needsDownload(files[0]) ? "In iCloud, not downloaded yet." : "Its shape can't be read."
                note = ""
                return
            }
            line = [ShapeName(entry.size).pixels, entry.seconds.map { shortClock(frames: Int(($0 * Double(frameRate)).rounded())) },
                    entry.bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }]
                .compactMap { $0 }.joined(separator: " · ")
        } else {
            let words = entries.map { ShapeName($0.size).word.lowercased() }
            var parts = ["horizontal", "vertical", "square"].compactMap { word in
                let n = words.count { $0 == word }
                return n == 0 ? nil : "\(n) \(word)"
            }
            if entries.count < files.count { parts.append("\(files.count - entries.count) can't be read") }
            line = "\(files.count) \(files.contains(where: ProjectFile.isProject) ? "files" : "clips"): " + parts.joined(separator: ", ")
        }
        note = cropNote(files)
    }

    /// Projects open on their own, so only movies can be cropped.
    private func cropNote(_ files: [URL]) -> String {
        guard !files.contains(where: ProjectFile.isProject) else { return "" }
        let sizes = files.compactMap { known[$0]?.size }
        guard let first = sizes.first else { return "" }
        let video = project ?? VideoShape.fitting(first)
        let crops = sizes.map { ShapeCrop(source: $0.width / $0.height, video: video.aspect) }.filter(\.isVisible)
        guard let crop = crops.first else { return "" }
        guard project != nil else {
            return "The first clip sets the video's shape, \(video.name.text). \(crops.count) of these will be cropped to fit."
        }
        return "This project is \(video.name.text), so " + (files.count == 1 ? "the clip's \(crop.edges) will be cropped to fit."
            : crops.count == files.count ? "all of these will be cropped to fit." : "\(crops.count) of these will be cropped to fit.")
    }
}

struct ImportDetailsView: View {
    @ObservedObject var details: ImportDetails

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let entry = details.single { ShapeTag(entry.size) }
                Text(details.line).font(.system(size: 12)).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            if !details.note.isEmpty {
                Label(details.note, systemImage: "crop").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.78))
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
    }
}
