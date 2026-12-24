import AppKit
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// One source drawn into a composed frame: the main sequence, or an overlay clip.
struct LayerSpec: @unchecked Sendable {
    let trackID: CMPersistentTrackID
    /// The overlay clip it draws. Nil for the main row.
    var id: UUID?
    /// Source pixels (top-left origin) to output pixels for the main row, or to the box's own pixels
    /// (top-left origin) for an overlay.
    let transform: CGAffineTransform
    /// An overlay's box in output pixels from the top left, before rotation. Nil for the main row.
    var box: CGRect?
    /// Degrees clockwise.
    var rotation: CGFloat = 0
    /// White where the video shows, box-sized.
    var mask: CIImage?
    /// Box-sized, drawn over the video.
    var border: CIImage?
    /// Full-frame, drawn under the box.
    var shadow: CIImage?
    /// Dims and blurs what's under the overlay.
    var backdrop: Backdrop?
    /// The overlay's start and length in edit seconds, for the backdrop's fades.
    var span: (start: Double, length: Double) = (0, 0)
    /// Drawn on the upright source picture before it's framed.
    var effects: [VideoEffect] = []
    /// Buffer pixels to upright pixels (from the top left), and the upright picture's size.
    var upright: CGAffineTransform = .identity
    var uprightSize: CGSize = .zero
    /// The source file, so segmentation stays steady across its frames.
    var effectKey = ""
}

/// The layers to draw, bottom first, for one stretch of the edit.
final class LayerInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = false
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let layers: [LayerSpec]
    /// Where to keep the cut-outs' shapes, for picking overlays in the preview. Nil when nobody will.
    let cutouts: CutoutShapes?

    init(timeRange: CMTimeRange, layers: [LayerSpec], cutouts: CutoutShapes? = nil) {
        self.timeRange = timeRange
        self.layers = layers
        self.cutouts = cutouts
        requiredSourceTrackIDs = layers.isEmpty ? nil : Array(Set(layers.map(\.trackID))).map { NSNumber(value: $0) }
    }
}

/// Draws the main sequence and any overlay clips with Core Image, for the preview. Overlays are cropped
/// to their box, with rounded corners, a border and a shadow; export draws the same with FFmpeg.
final class LayerCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private static let pixelFormat = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    let sourcePixelBufferAttributes: [String: any Sendable]? = LayerCompositor.pixelFormat
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = LayerCompositor.pixelFormat
    private let queue = DispatchQueue(label: "demo-it.compositor")
    /// Blends in gamma-encoded sRGB, as FFmpeg and SwiftUI do, so soft edges and shadows match the export.
    private let context = CIContext(options: [.cacheIntermediates: false,
                                              .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    /// Bumped when AVFoundation cancels pending requests (as it does when the edit is rebuilt),
    /// so requests already queued finish as cancelled rather than rendering stale frames.
    private let generation = Generation()
    private let effects = EffectEngine(quality: .preview)

    private final class Generation: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func read() -> Int { lock.withLock { value } }
        func bump() { lock.withLock { value += 1 } }
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let started = generation.read()
        queue.async { [context, generation, effects] in
            if generation.read() != started { request.finishCancelledRequest(); return }
            guard let output = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(domain: "demo-it.compositor", code: 1))
                return
            }
            let size = request.renderContext.size
            // Any other instruction (there shouldn't be one) draws black rather than failing the frame.
            let instruction = request.videoCompositionInstruction as? LayerInstruction
            let layers = instruction?.layers ?? []
            let time = request.compositionTime.seconds
            var cut: [(id: UUID, picture: CIImage, size: CGSize)] = []
            let image = Self.compose(layers, size: size, time: time, engine: effects, cutout: { layer, picture in
                if instruction?.cutouts != nil, let id = layer.id { cut.append((id, picture, layer.uprightSize)) }
            }) { request.sourceFrame(byTrackID: $0) }
            context.render(image, to: output, bounds: CGRect(origin: .zero, size: size),
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            request.finish(withComposedVideoFrame: output)
            // The frame is already on its way; this only reads where its cut-outs are solid.
            if !cut.isEmpty {
                var shapes: [UUID: CutoutShapes.Shape] = [:]
                for item in cut { shapes[item.id] = CutoutShapes.read(item.picture, size: item.size, context: context) }
                instruction?.cutouts?.put(shapes, frame: Int((time * Double(frameRate)).rounded()))
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() { generation.bump() }

    /// A source frame placed by `transform` (buffer pixels from the top left to target pixels from the top
    /// left), with its effects drawn first on the upright picture. Returned in Core Image's bottom-up space
    /// for a target `height` pixels tall.
    static func source(_ buffer: CVPixelBuffer, layer: LayerSpec, height: CGFloat, engine: EffectEngine?,
                       cutout: ((LayerSpec, CIImage) -> Void)? = nil) -> CIImage {
        let flipOut = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
        guard !layer.effects.isEmpty, let engine, layer.uprightSize.width > 0 else {
            let flipIn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(CVPixelBufferGetHeight(buffer)))
            return CIImage(cvPixelBuffer: buffer).transformed(by: flipIn.concatenating(layer.transform).concatenating(flipOut))
        }
        let upright = engine.apply(layer.effects, to: EffectEngine.upright(buffer, upright: layer.upright, size: layer.uprightSize),
                                   key: layer.effectKey)
        if layer.effects.cutsOut { cutout?(layer, upright) }
        // What's left of the placement once the picture is upright.
        let rest = layer.upright.inverted().concatenating(layer.transform)
        let flipUp = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: layer.uprightSize.height)
        return upright.transformed(by: flipUp.concatenating(rest).concatenating(flipOut))
    }

    static func compose(_ layers: [LayerSpec], size: CGSize, time: Double = 0, engine: EffectEngine? = nil,
                        cutout: ((LayerSpec, CIImage) -> Void)? = nil, frame: (CMPersistentTrackID) -> CVPixelBuffer?) -> CIImage {
        let full = CGRect(origin: .zero, size: size)
        var image = CIImage(color: .black).cropped(to: full)
        for layer in layers {
            guard let buffer = frame(layer.trackID) else { continue }
            // Core Image counts y up from the bottom; the transforms count down from the top.
            guard let box = layer.box else {
                image = source(buffer, layer: layer, height: size.height, engine: engine)
                    .cropped(to: full).composited(over: image)
                continue
            }
            // Build the overlay in its own box, then turn it and put it in place. With the background
            // removed, the box stays see-through where the picture is.
            let local = CGRect(origin: .zero, size: box.size)
            var tile = source(buffer, layer: layer, height: box.height, engine: engine, cutout: cutout).cropped(to: local)
            if !layer.effects.cutsOut { tile = tile.composited(over: CIImage(color: .black).cropped(to: local)) }
            if let mask = layer.mask {
                let blend = CIFilter.blendWithMask()
                blend.inputImage = tile
                blend.backgroundImage = CIImage.empty()
                blend.maskImage = mask
                tile = blend.outputImage?.cropped(to: local) ?? tile
            }
            if let border = layer.border { tile = border.composited(over: tile) }
            if let backdrop = layer.backdrop {
                let k = backdrop.strength(at: time - layer.span.start, length: layer.span.length)
                if k > 0 {
                    if backdrop.blur > 0 {
                        let blurred = image.clampedToExtent().applyingGaussianBlur(sigma: backdrop.blur).cropped(to: full)
                        image = blurred.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: k)])
                            .composited(over: image)
                    }
                    let c = NSColor(Color(hex: backdrop.color) ?? .black).usingColorSpace(.sRGB) ?? .black
                    let a = backdrop.opacity * k
                    image = CIImage(color: CIColor(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: a))
                        .cropped(to: full).composited(over: image)
                }
            }
            if let shadow = layer.shadow { image = shadow.composited(over: image) }
            let place = CGAffineTransform(translationX: -box.width / 2, y: -box.height / 2)
                .concatenating(CGAffineTransform(rotationAngle: -layer.rotation * .pi / 180))
                .concatenating(CGAffineTransform(translationX: box.midX, y: size.height - box.midY))
            image = tile.transformed(by: place).composited(over: image)
        }
        return image.cropped(to: full)
    }
}

/// The pieces of an overlay clip that don't change from frame to frame: where the source sits in the box,
/// and its mask, border and shadow. The preview and the export both draw from these, so they match.
enum LayerArt {
    /// Where the source sits in the box (top-left origin), in whole pixels, after fill or fit, scale and offset.
    nonisolated static func contentRect(source: CGSize, box: CGSize, crop: ContentCrop) -> CGRect {
        guard source.width > 0, source.height > 0 else { return CGRect(origin: .zero, size: box) }
        let base = crop.fill ? max(box.width / source.width, box.height / source.height)
                             : min(box.width / source.width, box.height / source.height)
        let k = base * min(4, max(0.25, crop.scale))
        let w = max(2, (source.width * k / 2).rounded() * 2), h = max(2, (source.height * k / 2).rounded() * 2)
        return CGRect(x: ((box.width - w) / 2 + crop.x).rounded(), y: ((box.height - h) / 2 + crop.y).rounded(), width: w, height: h)
    }

    nonisolated static func path(_ shape: MaskShape, in rect: CGRect, radius: CGFloat) -> CGPath {
        switch shape {
        case .rectangle:
            return CGPath(rect: rect, transform: nil)
        case .roundedRectangle:
            let r = max(0, min(radius, min(rect.width, rect.height) / 2))
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        case .ellipse:
            return CGPath(ellipseIn: rect, transform: nil)
        case .capsule:
            let r = min(rect.width, rect.height) / 2
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        }
    }

    /// White where the video shows, black elsewhere, with a soft edge `feather` pixels wide inside the shape.
    nonisolated static func mask(_ shape: MaskShape, size: CGSize, radius: CGFloat, feather: CGFloat) -> CGImage? {
        let f = max(0, feather)
        guard let hard = draw(size: size, { context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: min(f / 2, size.width / 4), dy: min(f / 2, size.height / 4))
            context.addPath(path(shape, in: rect, radius: max(0, radius - f / 2)))
            context.fillPath()
        }) else { return nil }
        guard f > 0 else { return hard }
        let soft = CIImage(cgImage: hard).clampedToExtent().applyingGaussianBlur(sigma: Double(f) / 3)
            .cropped(to: CGRect(origin: .zero, size: size))
        return context.createCGImage(soft, from: CGRect(origin: .zero, size: size))
    }

    nonisolated static func border(_ shape: MaskShape, size: CGSize, radius: CGFloat, width: CGFloat, color: CGColor) -> CGImage? {
        guard width > 0 else { return nil }
        return draw(size: size) { context in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: width / 2, dy: width / 2)
            context.setStrokeColor(color)
            context.setLineWidth(width)
            context.addPath(path(shape, in: rect, radius: max(0, radius - width / 2)))
            context.strokePath()
        }
    }

    /// The shadow under a box (output pixels from the top left), turned with it, on a frame of `frame` size.
    nonisolated static func shadow(_ shape: MaskShape, box: CGRect, radius: CGFloat, rotation: CGFloat,
                                   style: ShadowStyle, color: CGColor, frame: CGSize) -> CGImage? {
        guard style.on, style.opacity > 0 else { return nil }
        return draw(size: frame) { context in
            // Draw the shape far off the frame and throw only its shadow back on, so the shape itself
            // never shows through a soft or rounded edge. Core Graphics counts y up.
            let away = frame.width * 4
            let c = CGPoint(x: box.midX, y: frame.height - box.midY)
            context.translateBy(x: c.x + away, y: c.y)
            context.rotate(by: -rotation * .pi / 180)
            context.setShadow(offset: CGSize(width: style.x - away, height: -style.y), blur: style.blur,
                              color: color.copy(alpha: color.alpha * style.opacity))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(path(shape, in: CGRect(x: -box.width / 2, y: -box.height / 2, width: box.width, height: box.height), radius: radius))
            context.fillPath()
        }
    }

    nonisolated static func png(_ image: CGImage) -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }

    nonisolated private static let context = CIContext(options: [.useSoftwareRenderer: false])

    nonisolated private static func draw(size: CGSize, _ body: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: max(1, Int(size.width)), height: max(1, Int(size.height)), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        body(context)
        return context.makeImage()
    }
}

/// Clicks and shortcuts as drawn in the video. The preview shows these same images, so it matches the export.
enum InputArt {
    /// A click at `progress` (0 when it happens, 1 when it's gone). The image is square and centred on the click.
    nonisolated static func click(_ style: InputStyle, progress p: CGFloat) -> CGImage? {
        let side = max(8, CGFloat(style.clickSize) * 2)
        let color = NSColor(Color(hex: style.clickColor) ?? .white).cgColor
        let base = CGFloat(style.clickOpacity)
        let ease = 1 - pow(1 - min(1, max(0, p)), 3)
        let r0 = CGFloat(style.clickSize) / 2
        return draw(CGSize(width: side, height: side)) { context in
            let c = CGPoint(x: side / 2, y: side / 2)
            func ring(_ radius: CGFloat, _ alpha: CGFloat, _ width: CGFloat) {
                guard alpha > 0, radius > 0 else { return }
                context.setStrokeColor(color.copy(alpha: alpha) ?? color)
                context.setLineWidth(width)
                context.strokeEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
            }
            // A dark outline under the light mark keeps it visible on light screens.
            context.setShadow(offset: .zero, blur: 6, color: CGColor(gray: 0, alpha: 0.45 * (1 - ease)))
            switch style.click {
            case .ripple:
                let fill = r0 * 0.45 * (1 - ease * 0.4)
                context.setFillColor(color.copy(alpha: base * 0.55 * (1 - ease)) ?? color)
                context.fillEllipse(in: CGRect(x: c.x - fill, y: c.y - fill, width: fill * 2, height: fill * 2))
                ring(r0 * (0.5 + ease * 1.3), base * (1 - ease), max(2, r0 * 0.1))
                ring(r0 * (0.3 + ease * 0.8), base * 0.6 * (1 - ease), max(1.5, r0 * 0.06))
            case .ring:
                ring(r0 * (0.8 + ease * 0.3), base * (1 - ease * ease), max(3, r0 * 0.12))
            case .dot:
                let r = r0 * 0.5 * (1 + ease * 0.2)
                context.setFillColor(color.copy(alpha: base * (1 - ease * ease)) ?? color)
                context.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
        }
    }

    /// A shortcut as a badge of keycaps, e.g. ⌘ ⇧ 4.
    nonisolated static func keys(_ text: String, style: InputStyle) -> CGImage? {
        let size = CGFloat(style.keySize)
        let font = NSFont.systemFont(ofSize: size * 0.5, weight: .semibold)
        let ink = style.keyDark ? NSColor.white : NSColor.black
        let caps = splitKeys(text)
        let pad = size * 0.22, gap = size * 0.14
        let widths: [CGFloat] = caps.map { cap in
            let measured: CGFloat = (cap as NSString).size(withAttributes: [.font: font]).width
            return max(size * 0.9, measured + size * 0.5)
        }
        let width = widths.reduce(0, +) + gap * CGFloat(max(0, caps.count - 1)) + pad * 2
        let height = size + pad * 2
        return draw(CGSize(width: width + 24, height: height + 24)) { context in
            let plate = CGRect(x: 12, y: 12, width: width, height: height)
            context.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: CGColor(gray: 0, alpha: 0.4))
            context.setFillColor(style.keyDark ? CGColor(gray: 0.08, alpha: 0.88) : CGColor(gray: 0.98, alpha: 0.94))
            context.addPath(CGPath(roundedRect: plate, cornerWidth: size * 0.32, cornerHeight: size * 0.32, transform: nil))
            context.fillPath()
            context.setShadow(offset: .zero, blur: 0, color: nil)
            let ns = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ns
            var x = plate.minX + pad
            for (cap, w) in zip(caps, widths) {
                let key = CGRect(x: x, y: plate.minY + pad, width: w, height: size)
                context.setFillColor(style.keyDark ? CGColor(gray: 1, alpha: 0.12) : CGColor(gray: 0, alpha: 0.07))
                context.setStrokeColor(style.keyDark ? CGColor(gray: 1, alpha: 0.25) : CGColor(gray: 0, alpha: 0.18))
                context.setLineWidth(1.5)
                context.addPath(CGPath(roundedRect: key, cornerWidth: size * 0.18, cornerHeight: size * 0.18, transform: nil))
                context.drawPath(using: .fillStroke)
                let label = NSAttributedString(string: cap, attributes: [.font: font, .foregroundColor: ink])
                let s = label.size()
                label.draw(at: CGPoint(x: key.midX - s.width / 2, y: key.midY - s.height / 2))
                x += w + gap
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// "⌘⇧4" → ["⌘", "⇧", "4"]; a named key such as "TAB" stays whole.
    nonisolated static func splitKeys(_ text: String) -> [String] {
        let modifiers: Set<Character> = ["⌘", "⇧", "⌥", "⌃"]
        var caps: [String] = []
        var rest = ""
        for ch in text { if modifiers.contains(ch) { caps.append(String(ch)) } else { rest.append(ch) } }
        let word = rest.trimmingCharacters(in: .whitespaces)
        if !word.isEmpty { caps.append(word) }
        return caps.isEmpty ? [text] : caps
    }

    /// Where a shortcut badge sits, centred on this point in output pixels.
    /// Badges showing at once stack: row 0 at the place, later rows up from the bottom, or down from the top and centre.
    nonisolated static func keyCentre(_ style: InputStyle, row: Int = 0, canvas: VideoShape) -> CGPoint {
        let renderSize = canvas.size
        let step = CGFloat(style.keySize) * 1.6 * CGFloat(row)
        switch style.keyPlace {
        case .bottom: return CGPoint(x: renderSize.width / 2, y: renderSize.height * 0.8 - step)
        case .center: return CGPoint(x: renderSize.width / 2, y: renderSize.height / 2 + step)
        case .top: return CGPoint(x: renderSize.width / 2, y: renderSize.height * 0.16 + step)
        }
    }

    nonisolated private static func draw(_ size: CGSize, _ body: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: max(1, Int(size.width.rounded(.up))), height: max(1, Int(size.height.rounded(.up))),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        body(context)
        return context.makeImage()
    }
}
