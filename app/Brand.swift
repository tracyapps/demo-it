import AppKit
import CoreText
import SwiftUI

// MARK: - Colors

/// demo it's colors, each with one job, so color can be read at a glance:
/// - `record` (hot pink-red) is the logo and recording. Nothing else is filled with it.
/// - `AccentColor` (violet, in the asset catalog) is for controls: buttons, switches, focus.
/// - `live` (electric green) is "this one, now": the selected item, the active tool, the word being spoken, input level.
/// - Each timeline track has a color of its own, always beside its icon and name, never on its own.
/// Every pair keeps 4.5:1 for text and 3:1 for lines and icons on the surfaces it's used on, in light and dark.
enum Brand {
    static func rgb(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    /// A color that follows light and dark, and Increase Contrast when a stronger pair is given.
    static func pair(_ light: UInt32, _ dark: UInt32, strong: (UInt32, UInt32)? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua: rgb(dark)
            case .accessibilityHighContrastDarkAqua: rgb(strong?.1 ?? dark)
            case .accessibilityHighContrastAqua: rgb(strong?.0 ?? light)
            default: rgb(light)
            }
        })
    }

    // The logo's own colors.
    static let pink = Color(nsColor: rgb(0xD90054))
    static let plumTop = Color(nsColor: rgb(0x221030))
    static let plumBottom = Color(nsColor: rgb(0x4B1252))
    static let plum = LinearGradient(colors: [plumTop, plumBottom], startPoint: UnitPoint(x: 0.41, y: 0.1), endPoint: UnitPoint(x: 0.64, y: 1))
    static let green = Color(nsColor: rgb(0x5AFF00))
    static let ink = Color(nsColor: rgb(0x0A0A0A))

    static let record = pink
    /// Pink for text and small icons, lifted on dark so it can be read there.
    static let recordText = pair(0xC1004B, 0xFF5C93, strong: (0x960039, 0xFF8FB4))
    static let live = pair(0x2B7A00, 0x5AFF00, strong: (0x1D5400, 0x8CFF4D))
    /// Text and icons on a `live` fill.
    static let onLive = pair(0xFFFFFF, 0x0A0A0A)
    /// Violet for text and icons; the accent itself is made to sit behind white text.
    static let accentText = pair(0x6D1BB5, 0xC38BFF, strong: (0x4E0F86, 0xDDBDFF))

    // Editor surfaces, from the back forward.
    /// Behind the video.
    static let well = pair(0xE4DEEA, 0x0A0A0A)
    /// Panels, attached edge to edge.
    static let panel = pair(0xF9F7FB, 0x1A1422)
    /// The tool row and track headers, one step up from the panels.
    static let raised = pair(0xF0ECF5, 0x231A2E)
    /// The timeline's lanes.
    static let lanes = pair(0xFFFFFF, 0x130E19)
    /// The line between attached panels.
    static let hairline = pair(0xD3CADD, 0x3A2D49, strong: (0x6B5C7C, 0x9C8BB0))
}

extension EditorModel.Track {
    var color: Color {
        switch self {
        case .zoom: Brand.pair(0x0B63C9, 0x4DB2FF)
        case .text: Brand.pair(0xA84B00, 0xFF9A3D)
        case .caption: Brand.pair(0x7A2BD0, 0xB98AFF)
        case .input: Brand.pair(0xB3127F, 0xFF6BD0)
        case .video: Brand.pair(0x00736B, 0x2FD9C8)
        case .audio: Brand.pair(0x7D5A00, 0xF5CF47)
        }
    }
    var symbol: String {
        switch self {
        case .zoom: "plus.magnifyingglass"
        case .text: "textformat"
        case .caption: "captions.bubble"
        case .input: "cursorarrow.click"
        case .video: "film"
        case .audio: "waveform"
        }
    }
}

// MARK: - Type

/// Days One, the logo's typeface (SIL Open Font License, bundled in Resources). For the logo and big display
/// titles only; everything else stays in the system font.
enum BrandFont {
    static let name = "DaysOne-Regular"

    /// Registers the bundled copy, so it works on a Mac that doesn't have the font installed.
    private static let ready: Bool = {
        if let url = Bundle.main.url(forResource: name, withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return NSFont(name: name, size: 12) != nil
    }()

    static func display(_ size: CGFloat) -> Font { ready ? .custom(name, size: size) : .system(size: size, weight: .black) }

    /// A line of text as an outline, its baseline starting at `origin`, in y-down coordinates.
    static func outline(_ text: String, size: CGFloat, at origin: CGPoint) -> Path {
        _ = ready
        let font = CTFontCreateWithName(name as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n), points = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &points)
            let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            for i in 0..<n {
                if let glyph = CTFontCreatePathForGlyph(used, glyphs[i], nil) {
                    path.addPath(glyph, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: origin.x + points[i].x, ty: origin.y))
                }
            }
        }
        return Path(path)
    }
}

// MARK: - Logo

/// The logo from `_design/logo-dark.svg`, drawn as vectors in the file's own coordinates.
/// The file's live text exports about 38 units too high; the baseline here matches the design, with the
/// record dot covering the dot of the i.
/// On a light background the letters outside the window are dark plum; inside it they stay white.
struct BrandLogo: View {
    var height: CGFloat = 60
    @Environment(\.colorScheme) private var scheme

    private static let box = CGRect(x: 8, y: 8, width: 1012, height: 346)

    var body: some View {
        Canvas { context, size in
            let k = size.height / Self.box.height
            context.scaleBy(x: k, y: k)
            context.translateBy(x: -Self.box.minX, y: -Self.box.minY)
            BrandArt.window(context, scale: k)
            var words = BrandFont.outline("demo", size: 200, at: CGPoint(x: 231.46, y: 253.4))
            words.addPath(BrandFont.outline("it", size: 200, at: CGPoint(x: 865.5, y: 253.4)))
            context.fill(words, with: .color(scheme == .dark ? .white : Brand.plumTop))
            if scheme != .dark {
                var inside = context
                inside.clip(to: Path(BrandArt.windowRect))
                inside.fill(words, with: .color(.white))
            }
            BrandArt.selection(context, CGRect(x: 74.93, y: 124.26, width: 810.62, height: 163.37), line: 4, gap: 9)
            BrandArt.dot(context, at: CGPoint(x: 894.56, y: 117.81), ring: scheme == .dark ? .white : Brand.plumTop)
            BrandArt.cursor(context)
        }
        .frame(width: height * Self.box.width / Self.box.height, height: height)
        .accessibilityElement()
        .accessibilityLabel("demo it")
        .accessibilityAddTraits(.isImage)
    }
}

/// The icon from `_design/demoit-icon.svg`, for small places such as the capture bar.
/// Below 60 points the dotted selection has fewer, larger dots, so it still reads as dotted.
/// The record dot is larger there too, and sits further left so its ring stays inside the frame.
struct BrandMark: View {
    var height: CGFloat = 28
    private static let box = CGRect(x: 8, y: 8, width: 338, height: 334)

    var body: some View {
        Canvas { context, size in
            let k = size.height / Self.box.height
            context.scaleBy(x: k, y: k)
            context.translateBy(x: -Self.box.minX, y: -Self.box.minY)
            let small = height < 60
            BrandArt.window(context, scale: k)
            BrandArt.selection(context, CGRect(x: 55.24, y: 87.66, width: small ? 238 : 252.05, height: 232.01), line: small ? 17 : 8, gap: small ? 36 : 18)
            BrandArt.dot(context, at: CGPoint(x: small ? 295 : 316.3, y: small ? 84 : 79.23), radius: small ? 34 : 23, ring: .white, line: small ? 9 : 2)
            BrandArt.cursor(context, outline: small ? 16 : 4)
        }
        .frame(width: height * Self.box.width / Self.box.height, height: height)
        .accessibilityHidden(true)
    }
}

/// The logo's parts, in the SVG files' coordinates.
enum BrandArt {
    static let windowRect = CGRect(x: 16.01, y: 16.2, width: 325.02, height: 289.43)

    static func window(_ context: GraphicsContext, scale: CGFloat) {
        let r = windowRect
        let shape = Path(roundedRect: r, cornerRadius: 15)
        context.fill(shape, with: .linearGradient(Gradient(colors: [Brand.plumTop, Brand.plumBottom]),
                                                  startPoint: CGPoint(x: r.minX + r.width * 0.41, y: r.minY + r.height * 0.19),
                                                  endPoint: CGPoint(x: r.minX + r.width * 0.64, y: r.minY + r.height * 1.1)))
        // An edge, so the window doesn't disappear into a dark background.
        context.stroke(shape, with: .color(.white.opacity(0.22)), lineWidth: max(1.5, 0.75 / scale))
        context.fill(Path(CGRect(x: r.minX, y: 45.5, width: r.width, height: max(1.2, 0.5 / scale))), with: .color(.black.opacity(0.45)))
        for x in [31.83, 55.31, 78.64] {
            context.fill(Path(ellipseIn: CGRect(x: x - 7.67, y: 30.94 - 7.67, width: 15.34, height: 15.34)), with: .color(.white.opacity(0.28)))
        }
    }

    static func selection(_ context: GraphicsContext, _ rect: CGRect, line: CGFloat, gap: CGFloat) {
        context.stroke(Path(rect), with: .color(Brand.pink), style: StrokeStyle(lineWidth: line, lineCap: .round, dash: [0.001, gap]))
    }

    static func dot(_ context: GraphicsContext, at p: CGPoint, radius: CGFloat = 23, ring: Color, line: CGFloat = 2) {
        let r = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: r), with: .color(Brand.pink))
        context.stroke(Path(ellipseIn: r.insetBy(dx: -line / 2, dy: -line / 2)), with: .color(ring), lineWidth: line)
    }

    /// The black pointer with its white outline and soft shadow.
    static func cursor(_ context: GraphicsContext, outline: CGFloat = 4) {
        let points = [(196.53, 137.93), (259.98, 283.78), (213.07, 276.04), (221.56, 333.72), (183.22, 335.13), (186.83, 276.99), (146.04, 286.33)]
        var path = Path()
        path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        path.closeSubpath()
        let turn = CGAffineTransform(translationX: 203.01, y: 236.53).rotated(by: 330.66 * .pi / 180).translatedBy(x: -203.01, y: -236.53)
        path = path.applying(turn)
        var shaded = context
        shaded.addFilter(.shadow(color: .black.opacity(0.7), radius: 13, x: -4, y: 5))
        shaded.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: outline * 2, lineJoin: .round))
        context.fill(path, with: .color(.black))
    }
}

/// The app icon's art: the logo's window filling the whole macOS icon tile, since the system clips anything
/// that hangs over the edge. Rendered to PNGs by `_design/render-icon.sh`.
struct BrandIconArt: View {
    /// The tile's size, 824 on a 1024 canvas.
    var size: CGFloat = 1024

    var body: some View {
        Canvas { context, canvas in
            let k = canvas.width / 1024
            context.scaleBy(x: k, y: k)
            let small = canvas.width <= 64
            let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
            let shape = Path(roundedRect: tile, cornerRadius: 185, style: .continuous)
            var lifted = context
            lifted.addFilter(.shadow(color: .black.opacity(0.35), radius: 14, y: 10))
            lifted.fill(shape, with: .color(Brand.plumTop))
            var inside = context
            inside.clip(to: shape)
            inside.fill(shape, with: .linearGradient(Gradient(colors: [Color(nsColor: Brand.rgb(0x2A1240)), Color(nsColor: Brand.rgb(0x6A1872))]),
                                                     startPoint: CGPoint(x: 430, y: 180), endPoint: CGPoint(x: 640, y: 960)))
            if !small {
                inside.fill(Path(CGRect(x: 100, y: 100, width: 824, height: 128)), with: .color(.white.opacity(0.07)))
                inside.fill(Path(CGRect(x: 100, y: 226, width: 824, height: 4)), with: .color(.black.opacity(0.45)))
                for x in [208.0, 268, 328] {
                    inside.fill(Path(ellipseIn: CGRect(x: x - 20, y: 146, width: 40, height: 40)), with: .color(.white.opacity(0.3)))
                }
            }
            inside.stroke(shape, with: .color(.white.opacity(0.25)), lineWidth: small ? 24 : 5)
            // Both sides are whole numbers of gaps, so a dot lands on each corner.
            let box = CGRect(x: 250, y: small ? 325 : 338, width: small ? 460 : 495, height: small ? 460 : 450)
            BrandArt.selection(context, box, line: small ? 52 : 26, gap: small ? 92 : 45)
            BrandArt.dot(context, at: CGPoint(x: box.maxX, y: box.minY), radius: small ? 110 : 74, ring: .white, line: small ? 28 : 9)
            var pointer = context
            pointer.translateBy(x: 505, y: 610)
            pointer.scaleBy(x: small ? 2.5 : 2.15, y: small ? 2.5 : 2.15)
            pointer.translateBy(x: -203, y: -236.5)
            BrandArt.cursor(pointer, outline: small ? 12 : 5)
        }
        .frame(width: size, height: size)
    }
}
