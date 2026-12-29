@preconcurrency import AVFoundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import Vision

// MARK: - Model

/// One effect on a clip. Effects run top to bottom on the upright source picture, before it's framed,
/// so they look the same however the clip is zoomed or placed. The source file is never changed.
struct VideoEffect: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case adjust, look, blur, sharpen, vignette, redact, removeBackground
        var id: String { rawValue }
        var title: String {
            switch self {
            case .adjust: "Adjust"
            case .look: "Look"
            case .blur: "Blur"
            case .sharpen: "Sharpen"
            case .vignette: "Vignette"
            case .redact: "Blur Region"
            case .removeBackground: "Remove Background"
            }
        }
        var symbol: String {
            switch self {
            case .adjust: "slider.horizontal.3"
            case .look: "camera.filters"
            case .blur: "drop"
            case .sharpen: "triangle"
            case .vignette: "circle.dashed"
            case .redact: "eye.slash"
            case .removeBackground: "person.crop.rectangle"
            }
        }
    }

    enum Look: String, Codable, CaseIterable, Identifiable, Sendable {
        case mono, noir, vivid, warm, cool, fade
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    enum RegionStyle: String, Codable, CaseIterable, Identifiable, Sendable {
        case blur, pixelate
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    enum KeyMode: String, Codable, CaseIterable, Identifiable, Sendable {
        /// People, with Vision's person segmentation (made for video: steady from frame to frame).
        case person
        /// Whatever stands out from the background (people, pets, objects), with Vision's subject mask.
        case subject
        /// A solid colour: green or blue screen.
        case color
        var id: String { rawValue }
        var title: String {
            switch self {
            case .person: "Person"
            case .subject: "Subject"
            case .color: "Color Key"
            }
        }
    }

    var id = UUID()
    var kind: Kind
    var on = true
    // Adjust, −100…100 unless noted.
    /// Stops, −3…3.
    var exposure = 0.0
    var contrast = 0.0
    var saturation = 0.0
    var vibrance = 0.0
    var temperature = 0.0
    var tint = 0.0
    var highlights = 0.0
    var shadows = 0.0
    // Look.
    var look = Look.mono
    /// 0…100 %.
    var intensity = 100.0
    /// Blur radius in pixels, or sharpen and vignette strength, 0…100.
    var amount = 20.0
    // Blur region.
    /// Shares of the upright source picture, from the top left.
    var regions: [CGRect] = [CGRect(x: 0.3, y: 0.4, width: 0.4, height: 0.12)]
    var style = RegionStyle.blur
    /// 0…100.
    var strength = 60.0
    // Remove background.
    var mode = KeyMode.person
    var keyColor = "#00B140"
    /// 0…100.
    var tolerance = 30.0
    var softness = 10.0
    var spill = 50.0
    /// Edge softness in pixels, 0…20.
    var feather = 2.0
    /// Pulls the edge in, in pixels, 0…10.
    var shrink = 0.0

    init(kind: Kind) {
        self.kind = kind
        if kind == .blur { amount = 12 }
        if kind == .sharpen || kind == .vignette { amount = 40 }
    }

    /// Makes a transparent background, so what's under the clip shows through.
    var cutsOut: Bool { on && kind == .removeBackground }

    /// For VoiceOver and the timeline: "Look, Mono 100 %".
    var summary: String {
        switch kind {
        case .look: "\(look.title) \(Int(intensity)) %"
        case .removeBackground: mode.title
        case .redact: "\(regions.count) \(regions.count == 1 ? "region" : "regions"), \(style.title.lowercased())"
        case .blur, .sharpen, .vignette: "\(Int(amount))"
        case .adjust: "exposure \(String(format: "%.1f", exposure))"
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        kind = try c.decode(Kind.self, forKey: .kind)
        id = v(.id, UUID()); on = v(.on, true)
        exposure = v(.exposure, 0); contrast = v(.contrast, 0); saturation = v(.saturation, 0); vibrance = v(.vibrance, 0)
        temperature = v(.temperature, 0); tint = v(.tint, 0); highlights = v(.highlights, 0); shadows = v(.shadows, 0)
        look = v(.look, .mono); intensity = v(.intensity, 100); amount = v(.amount, 20)
        regions = v(.regions, []); style = v(.style, .blur); strength = v(.strength, 60)
        mode = v(.mode, .person); keyColor = v(.keyColor, "#00B140"); tolerance = v(.tolerance, 30)
        softness = v(.softness, 10); spill = v(.spill, 50); feather = v(.feather, 2); shrink = v(.shrink, 0)
    }
}

extension Array where Element == VideoEffect {
    var active: [VideoEffect] { filter(\.on) }
    var cutsOut: Bool { contains(where: \.cutsOut) }
}

// MARK: - Rendering

/// Draws a clip's effects with Core Image and Vision. The preview's compositor keeps one (balanced
/// segmentation, quick); the export makes its own (accurate segmentation). Not thread-safe: use it
/// from one queue at a time.
final class EffectEngine: @unchecked Sendable {
    enum Quality { case preview, export }
    let quality: Quality
    private var people: [String: (VNSequenceRequestHandler, VNGeneratePersonSegmentationRequest)] = [:]
    private var cubes: [String: CIFilter] = [:]

    init(quality: Quality) { self.quality = quality }

    /// The source picture turned upright, from a decoded frame: `upright` maps the buffer's pixels
    /// (top-left origin) to the upright picture's (top-left origin), as a track's preferred transform does.
    static func upright(_ buffer: CVPixelBuffer, upright: CGAffineTransform, size: CGSize) -> CIImage {
        let height = CGFloat(CVPixelBufferGetHeight(buffer))
        let flipIn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
        let flipOut = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
        return CIImage(cvPixelBuffer: buffer).transformed(by: flipIn.concatenating(upright).concatenating(flipOut))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Runs the effects, in order, on an upright picture whose extent starts at the origin.
    /// `key` names the source (its file), so video-made masks stay steady from frame to frame.
    func apply(_ effects: [VideoEffect], to input: CIImage, key: String) -> CIImage {
        let extent = input.extent
        var image = input
        for effect in effects where effect.on {
            switch effect.kind {
            case .adjust: image = adjust(image, effect)
            case .look: image = look(image, effect)
            case .blur:
                guard effect.amount > 0 else { continue }
                image = image.clampedToExtent().applyingGaussianBlur(sigma: effect.amount / 2).cropped(to: extent)
            case .sharpen:
                let f = CIFilter.sharpenLuminance()
                f.inputImage = image
                f.sharpness = Float(effect.amount / 50)
                f.radius = 2
                image = f.outputImage?.cropped(to: extent) ?? image
            case .vignette:
                let f = CIFilter.vignette()
                f.inputImage = image
                f.intensity = Float(effect.amount / 50)
                f.radius = 2
                image = f.outputImage?.cropped(to: extent) ?? image
            case .redact: image = redact(image, effect)
            case .removeBackground: image = cutOut(image, effect, key: key)
            }
        }
        return image.cropped(to: extent)
    }

    private func adjust(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        var image = input
        if e.exposure != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": e.exposure]) }
        if e.contrast != 0 || e.saturation != 0 {
            let f = CIFilter.colorControls()
            f.inputImage = image
            f.contrast = Float(1 + e.contrast / 200)
            f.saturation = Float(1 + e.saturation / 100)
            f.brightness = 0
            image = f.outputImage ?? image
        }
        if e.vibrance != 0 {
            let f = CIFilter.vibrance()
            f.inputImage = image
            f.amount = Float(e.vibrance / 100)
            image = f.outputImage ?? image
        }
        if e.temperature != 0 || e.tint != 0 { image = warm(image, by: e.temperature, tint: e.tint) }
        if e.highlights != 0 || e.shadows != 0 {
            let f = CIFilter.highlightShadowAdjust()
            f.inputImage = image
            f.highlightAmount = Float(1 + min(0, e.highlights) / 100)
            f.shadowAmount = Float(e.shadows / 100)
            image = f.outputImage ?? image
        }
        return image
    }

    /// Positive is warmer (more orange), negative cooler (more blue).
    private func warm(_ image: CIImage, by amount: Double, tint: Double = 0) -> CIImage {
        let f = CIFilter.temperatureAndTint()
        f.inputImage = image
        f.neutral = CIVector(x: 6500, y: 0)
        f.targetNeutral = CIVector(x: 6500 + amount * 30, y: tint * 0.5)
        return f.outputImage ?? image
    }

    private func look(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        let styled: CIImage
        switch e.look {
        case .mono: styled = input.applyingFilter("CIPhotoEffectMono")
        case .noir: styled = input.applyingFilter("CIPhotoEffectNoir")
        case .fade: styled = input.applyingFilter("CIPhotoEffectFade")
        case .vivid:
            styled = input.applyingFilter("CIVibrance", parameters: ["inputAmount": 0.6])
                .applyingFilter("CIColorControls", parameters: ["inputSaturation": 1.15, "inputContrast": 1.06, "inputBrightness": 0])
        case .warm: styled = warm(input, by: 45)
        case .cool: styled = warm(input, by: -45)
        }
        let k = max(0, min(1, e.intensity / 100))
        guard k < 1 else { return styled }
        let f = CIFilter.dissolveTransition()
        f.inputImage = input
        f.targetImage = styled
        f.time = Float(k)
        return f.outputImage ?? styled
    }

    private func redact(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        let extent = input.extent
        var image = input
        for share in e.regions {
            let rect = CGRect(x: share.minX * extent.width, y: (1 - share.maxY) * extent.height,
                              width: share.width * extent.width, height: share.height * extent.height).integral.intersection(extent)
            guard !rect.isEmpty else { continue }
            let hidden: CIImage
            switch e.style {
            case .blur:
                hidden = input.clampedToExtent().applyingGaussianBlur(sigma: 2 + e.strength / 100 * 38)
            case .pixelate:
                let f = CIFilter.pixellate()
                f.inputImage = input.clampedToExtent()
                f.scale = Float(4 + e.strength / 100 * 56)
                f.center = CGPoint(x: rect.minX, y: rect.minY)
                hidden = f.outputImage ?? input
            }
            image = hidden.cropped(to: rect).composited(over: image)
        }
        return image
    }

    // MARK: Background

    private func cutOut(_ input: CIImage, _ e: VideoEffect, key: String) -> CIImage {
        if e.mode == .color { return colorKey(input, e) }
        guard var mask = e.mode == .person ? personMask(input, key: key) : subjectMask(input) else { return input }
        let extent = input.extent
        if e.shrink > 0 {
            mask = mask.applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": e.shrink]).cropped(to: extent)
        }
        if e.feather > 0 {
            mask = mask.clampedToExtent().applyingGaussianBlur(sigma: e.feather).cropped(to: extent)
        }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = input
        blend.backgroundImage = CIImage.empty()
        blend.maskImage = mask
        return blend.outputImage?.cropped(to: extent) ?? input
    }

    /// Vision's person mask, stretched to the picture. One stateful request per source keeps it steady over time.
    private func personMask(_ image: CIImage, key: String) -> CIImage? {
        let pair = people[key] ?? {
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = quality == .export ? .accurate : .balanced
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            let made = (VNSequenceRequestHandler(), request)
            people[key] = made
            return made
        }()
        do { try pair.0.perform([pair.1], on: image) } catch {
            NSLog("demo it: person mask failed: %@", error.localizedDescription)
            return nil
        }
        guard let buffer = pair.1.results?.first?.pixelBuffer else { return nil }
        return Self.stretch(CIImage(cvPixelBuffer: buffer), to: image.extent)
    }

    /// Vision's subject mask: every foreground instance it finds.
    private func subjectMask(_ image: CIImage) -> CIImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(ciImage: image)
        do { try handler.perform([request]) } catch {
            NSLog("demo it: subject mask failed: %@", error.localizedDescription)
            return nil
        }
        guard let result = request.results?.first,
              let buffer = try? result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler) else { return nil }
        return Self.stretch(CIImage(cvPixelBuffer: buffer), to: image.extent)
    }

    private static func stretch(_ mask: CIImage, to extent: CGRect) -> CIImage {
        let sx = extent.width / max(1, mask.extent.width), sy = extent.height / max(1, mask.extent.height)
        return mask.transformed(by: CGAffineTransform(scaleX: sx, y: sy)).cropped(to: extent)
    }

    /// A colour cube that clears colours near the key (judged by colour, not brightness, so shadows on the
    /// screen go too) and pulls the key colour's cast off the edges (spill).
    private func colorKey(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        let id = "\(e.keyColor)|\(e.tolerance)|\(e.softness)|\(e.spill)"
        let filter = cubes[id] ?? {
            let made = Self.keyCube(color: e.keyColor, tolerance: e.tolerance, softness: e.softness, spill: e.spill)
            if cubes.count > 8 { cubes.removeAll() }
            cubes[id] = made
            return made
        }()
        filter.setValue(input, forKey: kCIInputImageKey)
        var image = filter.outputImage ?? input
        if e.feather > 0 || e.shrink > 0 {
            // Soften or pull in the edge: work on the alpha alone, then put the colour back under it.
            var alpha = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
            if e.shrink > 0 { alpha = alpha.applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": e.shrink]) }
            if e.feather > 0 { alpha = alpha.clampedToExtent().applyingGaussianBlur(sigma: e.feather) }
            let unpremultiplied = image.unpremultiplyingAlpha().settingAlphaOne(in: input.extent)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = unpremultiplied
            blend.backgroundImage = CIImage.empty()
            blend.maskImage = alpha.cropped(to: input.extent)
            image = blend.outputImage ?? image
        }
        return image.cropped(to: input.extent)
    }

    static func keyCube(color: String, tolerance: Double, softness: Double, spill: Double) -> CIFilter {
        let key = NSColor(Color(hex: color) ?? .green).usingColorSpace(.sRGB) ?? .green
        let kr = Double(key.redComponent), kg = Double(key.greenComponent), kb = Double(key.blueComponent)
        func chroma(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double) {
            (-0.168736 * r - 0.331264 * g + 0.5 * b, 0.5 * r - 0.418688 * g - 0.081312 * b)
        }
        let (kcb, kcr) = chroma(kr, kg, kb)
        // The key's strongest channel is the one that spills onto the subject's edges.
        let channel = kg >= kr && kg >= kb ? 1 : (kb >= kr ? 2 : 0)
        let t = tolerance / 100 * 0.35
        let s = softness / 100 * 0.25 + 0.002
        let size = 32
        var data = [Float](repeating: 0, count: size * size * size * 4)
        var i = 0
        for bi in 0..<size {
            for gi in 0..<size {
                for ri in 0..<size {
                    let r = Double(ri) / Double(size - 1), g = Double(gi) / Double(size - 1), b = Double(bi) / Double(size - 1)
                    let (cb, cr) = chroma(r, g, b)
                    let distance = hypot(cb - kcb, cr - kcr)
                    let alpha = max(0, min(1, (distance - t) / s))
                    var rgb = [r, g, b]
                    if spill > 0 {
                        let others = rgb.enumerated().filter { $0.offset != channel }.map(\.element)
                        let limit = others.max() ?? 0
                        if rgb[channel] > limit { rgb[channel] -= (rgb[channel] - limit) * spill / 100 }
                    }
                    data[i] = Float(rgb[0] * alpha); data[i + 1] = Float(rgb[1] * alpha)
                    data[i + 2] = Float(rgb[2] * alpha); data[i + 3] = Float(alpha)
                    i += 4
                }
            }
        }
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.cubeDimension = Float(size)
        filter.cubeData = data.withUnsafeBufferPointer { Data(buffer: $0) }
        filter.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        return filter
    }
}

// MARK: - Export

/// Makes an upright copy of part of a source with its effects drawn in (ProRes 4444, with alpha when the
/// background is removed), for FFmpeg to frame and place like any other source. The preview draws the
/// same effects live; only the segmentation quality differs.
enum EffectBake {
    static func render(file: URL, sourceStart: CMTime, frames: Int, upright: CGAffineTransform, size: CGSize,
                       effects: [VideoEffect], to url: URL, progress: (Double) throws -> Void = { _ in }) throws {
        let asset = AVURLAsset(url: file)
        let wait = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var found: AVAssetTrack?
        asset.loadTracks(withMediaType: .video) { tracks, _ in found = tracks?.first; wait.signal() }
        wait.wait()
        guard let track = found else { throw EditorError.invalidVideo(file) }
        let reader = try AVAssetReader(asset: asset)
        // A little extra so the last frame is there; the encoder takes exactly `frames`.
        reader.timeRange = CMTimeRange(start: sourceStart, duration: CMTime(value: CMTimeValue(frames + 2), timescale: CMTimeScale(frameRate)))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = true
        reader.add(output)
        let width = Int(size.width.rounded()) / 2 * 2, height = Int(size.height.rounded()) / 2 * 2
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes4444, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else {
            throw EditorError.exportFailed(reader.error?.localizedDescription ?? writer.error?.localizedDescription ?? "effects")
        }
        writer.startSession(atSourceTime: .zero)
        let engine = EffectEngine(quality: .export)
        let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
        let key = file.path
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        // Screen recordings only hold a frame when the screen changes, so the picture showing at the start
        // can come from before it: that one is written at time zero.
        var early: CVPixelBuffer?
        var wroteStart = false
        func put(_ buffer: CVPixelBuffer, at time: CMTime) {
            let image = engine.apply(effects, to: EffectEngine.upright(buffer, upright: upright, size: size), key: key)
            while !input.isReadyForMoreMediaData { usleep(2000) }
            guard let pool = adaptor.pixelBufferPool else { return }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let target = made else { return }
            // Clear first: where the background is removed, the copy stays transparent.
            context.render(CIImage(color: .clear).cropped(to: bounds), to: target)
            context.render(image.cropped(to: bounds), to: target, bounds: bounds, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            adaptor.append(target, withPresentationTime: time)
            wroteStart = true
        }
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample) - sourceStart
            if time < .zero { early = buffer; continue }
            if !wroteStart, time > .zero, let early { put(early, at: .zero) }
            put(buffer, at: time)
            // Also where it's stopped: the half-made file goes with the export's working folder.
            do { try progress(time.seconds * Double(frameRate) / Double(max(1, frames))) } catch {
                reader.cancelReading()
                writer.cancelWriting()
                throw error
            }
        }
        if !wroteStart, let early { put(early, at: .zero) }
        input.markAsFinished()
        writer.finishWriting { wait.signal() }
        wait.wait()
        if writer.status != .completed { throw EditorError.exportFailed(writer.error?.localizedDescription ?? "effects") }
    }
}

// MARK: - Inspector

/// The Effects section of a clip's or overlay's inspector: a stack of effects, top first, each with
/// its own on/off switch and settings, plus a bypass for comparing with and without.
struct EffectsSection: View {
    let effects: [VideoEffect]
    let bypassed: Bool
    /// Changes the list; `undoable` is false while a slider is being dragged (one undo step per drag).
    let change: (_ undoable: Bool, _ body: (inout [VideoEffect]) -> Void) -> Void
    let setBypassed: (Bool) -> Void
    var copy: () -> Void = {}
    var paste: (() -> Void)?

    var body: some View {
        InspectorSection("Effects") {
            HStack {
                Menu {
                    ForEach(VideoEffect.Kind.allCases) { kind in
                        Button { change(true) { $0.append(VideoEffect(kind: kind)) } } label: { Label(kind.title, systemImage: kind.symbol) }
                    }
                } label: { Label("Add Effect", systemImage: "plus") }
                    .fixedSize()
                    .help("Add a filter, a blurred region, or remove the background")
                Spacer()
                if !effects.isEmpty {
                    Toggle("Bypass", isOn: Binding(get: { bypassed }, set: setBypassed))
                        .toggleStyle(.checkbox)
                        .help("Show the clip without its effects, to compare. ⌥-click the fx badge on the timeline does the same.")
                }
                Menu {
                    Button("Copy Effects", action: copy).disabled(effects.isEmpty)
                    Button("Paste Effects") { paste?() }.disabled(paste == nil)
                    Divider()
                    Button("Remove All Effects") { change(true) { $0 = [] } }.disabled(effects.isEmpty)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.button).buttonStyle(.borderless).fixedSize()
                    .accessibilityLabel("More effect actions")
            }
            if effects.isEmpty {
                Text("Effects change how this clip looks. The source file stays as recorded.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(Array(effects.enumerated()), id: \.element.id) { index, effect in
                EffectCard(effect: effect, index: index, count: effects.count, dimmed: bypassed) { undoable, body in
                    change(undoable) { list in
                        guard let i = list.firstIndex(where: { $0.id == effect.id }) else { return }
                        body(&list[i])
                    }
                } move: { offset in
                    change(true) { list in
                        guard let i = list.firstIndex(where: { $0.id == effect.id }) else { return }
                        let j = max(0, min(list.count - 1, i + offset))
                        list.swapAt(i, j)
                    }
                } remove: {
                    change(true) { $0.removeAll { $0.id == effect.id } }
                }
            }
        }
    }
}

private struct EffectCard: View {
    let effect: VideoEffect
    let index: Int
    let count: Int
    let dimmed: Bool
    let change: (_ undoable: Bool, _ body: (inout VideoEffect) -> Void) -> Void
    let move: (Int) -> Void
    let remove: () -> Void
    @State private var open = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { effect.on }, set: { v in change(true) { $0.on = v } })) { EmptyView() }
                    .toggleStyle(.checkbox).labelsHidden()
                    .accessibilityLabel("\(effect.kind.title) on")
                Button { open.toggle() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                        Image(systemName: effect.kind.symbol)
                        Text(effect.kind.title).font(.system(size: 12, weight: .semibold))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(effect.kind.title)
                .accessibilityValue(open ? "expanded" : "collapsed")
                Spacer()
                Menu {
                    Button("Move Up") { move(-1) }.disabled(index == 0)
                    Button("Move Down") { move(1) }.disabled(index == count - 1)
                    Button("Reset") { change(true) { var fresh = VideoEffect(kind: effect.kind); fresh.id = effect.id; $0 = fresh } }
                    Divider()
                    Button("Remove", role: .destructive, action: remove)
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).buttonStyle(.borderless).fixedSize()
                    .accessibilityLabel("\(effect.kind.title) actions")
            }
            if open { settings.padding(.leading, 22).opacity(effect.on ? 1 : 0.5) }
        }
        .padding(8)
        .background(.primary.opacity(0.04), in: .rect(cornerRadius: 8))
        .opacity(dimmed ? 0.6 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(effect.kind.title), \(effect.on ? effect.summary : "off")")
    }

    private func slider(_ label: String, _ key: WritableKeyPath<VideoEffect, Double>, _ range: ClosedRange<Double>,
                        step: Double = 1, unit: String = "percent", decimals: Bool = false) -> some View {
        EffectSlider(label: label, value: effect[keyPath: key], range: range, step: step, unit: unit, decimals: decimals) { v, undoable in
            change(undoable) { $0[keyPath: key] = v }
        }
    }

    @ViewBuilder private var settings: some View {
        switch effect.kind {
        case .adjust:
            slider("Exposure", \.exposure, -3...3, step: 0.1, unit: "stops", decimals: true)
            slider("Contrast", \.contrast, -100...100)
            slider("Saturation", \.saturation, -100...100)
            slider("Vibrance", \.vibrance, -100...100)
            slider("Warmth", \.temperature, -100...100)
            slider("Tint", \.tint, -100...100)
            slider("Highlights", \.highlights, -100...0)
            slider("Shadows", \.shadows, -100...100)
        case .look:
            Picker("Look", selection: Binding(get: { effect.look }, set: { v in change(true) { $0.look = v } })) {
                ForEach(VideoEffect.Look.allCases) { Text($0.title).tag($0) }
            }
            slider("Intensity", \.intensity, 0...100)
        case .blur:
            slider("Radius", \.amount, 0...100, unit: "pixels")
        case .sharpen, .vignette:
            slider("Amount", \.amount, 0...100)
        case .redact:
            Picker("Style", selection: Binding(get: { effect.style }, set: { v in change(true) { $0.style = v } })) {
                ForEach(VideoEffect.RegionStyle.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            .accessibilityLabel("Region style")
            slider("Strength", \.strength, 0...100)
            ForEach(Array(effect.regions.enumerated()), id: \.offset) { i, region in
                RegionFields(number: i + 1, region: region) { r, undoable in
                    change(undoable) { if $0.regions.indices.contains(i) { $0.regions[i] = r } }
                } remove: {
                    change(true) { if $0.regions.indices.contains(i) { $0.regions.remove(at: i) } }
                }
            }
            Button { change(true) { $0.regions.append(CGRect(x: 0.35, y: 0.45, width: 0.3, height: 0.1)) } } label: {
                Label("Add Region", systemImage: "plus")
            }
            Text("Regions are shares of the clip's picture, from its top left.").font(.system(size: 11)).foregroundStyle(.secondary)
        case .removeBackground:
            Picker("Remove", selection: Binding(get: { effect.mode }, set: { v in change(true) { $0.mode = v } })) {
                ForEach(VideoEffect.KeyMode.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            .accessibilityLabel("Remove background by")
            .help("Person finds people and stays steady over time. Subject finds whatever stands out. Color Key removes a green or blue screen.")
            if effect.mode == .color {
                HStack(spacing: 6) {
                    Text("Key").font(.system(size: 11)).frame(width: 74, alignment: .leading)
                    ColorPicker("Key color", selection: Binding(get: { Color(hex: effect.keyColor) ?? .green }, set: { c in
                        change(true) { $0.keyColor = c.hex }
                    }), supportsOpacity: false).labelsHidden()
                    Group {
                        Button("Green") { change(true) { $0.keyColor = "#00B140" } }
                        Button("Blue") { change(true) { $0.keyColor = "#0047BB" } }
                        Button { pickFromScreen() } label: { Image(systemName: "eyedropper") }
                            .accessibilityLabel("Pick the key color from the screen")
                            .help("Pick the key color from anywhere on screen, such as the preview")
                    }
                    .controlSize(.small)
                }
                slider("Tolerance", \.tolerance, 0...100)
                slider("Softness", \.softness, 0...100)
                slider("Spill", \.spill, 0...100)
            } else {
                Text(effect.mode == .person ? "Keeps the people in the picture; everything else becomes see-through."
                                            : "Keeps whatever stands out from the background. Slower than Person.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            slider("Feather", \.feather, 0...20, unit: "pixels")
            slider("Shrink edge", \.shrink, 0...10, unit: "pixels")
            Text("What's under the clip shows through: put it on an overlay row above your screen recording.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func pickFromScreen() {
        NSColorSampler().show { color in
            guard let color, let srgb = color.usingColorSpace(.sRGB) else { return }
            let hex = String(format: "#%02X%02X%02X", Int(srgb.redComponent * 255), Int(srgb.greenComponent * 255), Int(srgb.blueComponent * 255))
            change(true) { $0.keyColor = hex }
        }
    }
}

/// A slider with the standard number field beside it. Arrow keys in the field step by one (⇧ ten).
private struct EffectSlider: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: String
    let decimals: Bool
    let commit: (_ value: Double, _ undoable: Bool) -> Void
    @State private var dragging = false

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11)).frame(width: 74, alignment: .leading).lineLimit(1)
            Slider(value: Binding(get: { value }, set: { v in
                let snapped = (v / step).rounded() * step
                commit(snapped, !dragging)
            }), in: range) { editing in
                if editing { commit(value, true) }   // one undo step for the whole drag
                dragging = editing
            }
            .controlSize(.small)
            .accessibilityLabel(label)
            NumberField(label: label, value: value, range: range, step: step, showsLabel: false, unit: unit,
                        format: { decimals ? String(format: "%.1f", $0) : String(Int($0.rounded())) }) { commit($0, true) }
                .frame(width: 52)
        }
    }
}

/// A blur region's place and size, in percent of the picture.
private struct RegionFields: View {
    let number: Int
    let region: CGRect
    let commit: (_ region: CGRect, _ undoable: Bool) -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Region \(number)").font(.system(size: 11, weight: .semibold))
                Spacer()
                Button(action: remove) { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    .accessibilityLabel("Remove region \(number)")
            }
            Grid(horizontalSpacing: 6, verticalSpacing: 4) {
                GridRow {
                    field("X", "left", region.minX) { var r = region; r.origin.x = $0; return r }
                    field("Y", "top", region.minY) { var r = region; r.origin.y = $0; return r }
                }
                GridRow {
                    field("W", "width", region.width) { var r = region; r.size.width = max(0.01, $0); return r }
                    field("H", "height", region.height) { var r = region; r.size.height = max(0.01, $0); return r }
                }
            }
        }
    }

    private func field(_ short: String, _ name: String, _ share: Double, _ make: @escaping (Double) -> CGRect) -> some View {
        HStack(spacing: 4) {
            Text(short).font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
            NumberField(label: "Region \(number) \(name)", value: share * 100, range: 0...100, showsLabel: false, unit: "percent") {
                commit(make($0 / 100), true)
            }
            Text("%").font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

/// The Effects section wired to the editor, for a main clip or an overlay.
struct EffectsEditor: View {
    @ObservedObject var model: EditorModel
    let item: EditorModel.Selection

    var body: some View {
        if let current = model.effects(of: item) {
            EffectsSection(effects: current.list, bypassed: current.bypassed,
                           change: { undoable, body in model.setEffects(item, undoable: undoable, body) },
                           setBypassed: { model.setEffectsBypassed(item, $0) },
                           copy: { model.copyEffects(item) },
                           paste: model.copiedEffects == nil ? nil : { model.pasteEffects(item) })
        }
    }
}

/// The "fx" mark on a timeline clip with effects. Click selects the clip; ⌥-click turns its effects
/// off and on to compare.
struct EffectsBadge: View {
    @ObservedObject var model: EditorModel
    let item: EditorModel.Selection
    let bypassed: Bool

    var body: some View {
        Text("fx")
            .font(.system(size: 10, weight: .bold).italic())
            .foregroundStyle(.white)
            .strikethrough(bypassed)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(bypassed ? Color.gray.opacity(0.8) : Color.purple.opacity(0.85), in: .capsule)
            .contentShape(.capsule)
            .onTapGesture {
                if NSEvent.modifierFlags.contains(.option) { model.setEffectsBypassed(item, !bypassed) } else { model.selection = item }
            }
            .help(bypassed ? "Effects bypassed. ⌥-click to turn them back on." : "This clip has effects. ⌥-click to bypass them.")
            .accessibilityLabel(bypassed ? "Effects, bypassed" : "Effects")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: bypassed ? "Turn effects on" : "Bypass effects") { model.setEffectsBypassed(item, !bypassed) }
    }
}
