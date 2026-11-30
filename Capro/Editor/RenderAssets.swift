import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO

/// One wallpaper choice. `id` is "asset:<name>" (built into Capro) or "file:<path>" (macOS wallpapers).
struct Wallpaper: Identifiable, Hashable {
    let id: String
    let name: String

    var isAsset: Bool { id.hasPrefix("asset:") }
    var path: String { String(id.drop(while: { $0 != ":" }).dropFirst()) }
}

/// Built-in gradient presets (dark, purple-forward).
struct GradientPreset: Identifiable {
    let id: Int
    let name: String
    let colors: [NSColor]
}

enum WallpaperLibrary {
    /// Capro's own wallpapers (in Assets.xcassets).
    static let capro: [Wallpaper] = [
        Wallpaper(id: "asset:Wallpaper", name: "Purple Streak"),
        Wallpaper(id: "asset:WP-Aurora", name: "Aurora"),
        Wallpaper(id: "asset:WP-Nebula", name: "Nebula"),
        Wallpaper(id: "asset:WP-Midnight", name: "Midnight"),
        Wallpaper(id: "asset:WP-Orchid", name: "Orchid"),
        Wallpaper(id: "asset:WP-Ocean", name: "Deep Ocean"),
        Wallpaper(id: "asset:WP-Ember", name: "Ember"),
        Wallpaper(id: "asset:WP-Glass", name: "Violet Glass"),
    ]

    /// The real wallpapers that come with macOS (/System/Library/Desktop Pictures).
    static func macOS() -> [Wallpaper] {
        let folders = ["/System/Library/Desktop Pictures", "/Library/Desktop Pictures"]
        let exts: Set<String> = ["heic", "jpg", "jpeg", "png"]
        var result: [Wallpaper] = []
        for folder in folders {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            for name in names.sorted() where exts.contains((name as NSString).pathExtension.lowercased()) {
                let path = (folder as NSString).appendingPathComponent(name)
                result.append(Wallpaper(id: "file:" + path, name: (name as NSString).deletingPathExtension))
            }
        }
        return result
    }

    static let gradients: [GradientPreset] = [
        GradientPreset(id: 0, name: "Violet Night", colors: [NSColor(hex: "#0B0716"), NSColor(hex: "#3B1C8C"), NSColor(hex: "#A855F7")]),
        GradientPreset(id: 1, name: "Indigo", colors: [NSColor(hex: "#050309"), NSColor(hex: "#312E81"), NSColor(hex: "#6366F1")]),
        GradientPreset(id: 2, name: "Magenta Dusk", colors: [NSColor(hex: "#12051F"), NSColor(hex: "#701A75"), NSColor(hex: "#EC4899")]),
        GradientPreset(id: 3, name: "Blue Hour", colors: [NSColor(hex: "#020617"), NSColor(hex: "#1E3A8A"), NSColor(hex: "#38BDF8")]),
        GradientPreset(id: 4, name: "Plum", colors: [NSColor(hex: "#0A0612"), NSColor(hex: "#2B1257"), NSColor(hex: "#6D28D9")]),
        GradientPreset(id: 5, name: "Sunset", colors: [NSColor(hex: "#1A0B2E"), NSColor(hex: "#9D174D"), NSColor(hex: "#F97316")]),
        GradientPreset(id: 6, name: "Mint", colors: [NSColor(hex: "#03130F"), NSColor(hex: "#065F46"), NSColor(hex: "#34D399")]),
        GradientPreset(id: 7, name: "Graphite", colors: [NSColor(hex: "#050505"), NSColor(hex: "#1F1F23"), NSColor(hex: "#52525B")]),
    ]

    /// Small preview image for the wallpaper grid.
    static func thumbnail(for wallpaper: Wallpaper, maxPixels: Int = 240) -> NSImage? {
        if wallpaper.isAsset { return NSImage(named: wallpaper.path) }
        guard let cg = downsampled(url: URL(fileURLWithPath: wallpaper.path), maxPixels: maxPixels) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Full-size background image (max ~4K) for rendering.
    static func ciImage(for wallpaper: Wallpaper) -> CIImage? {
        if wallpaper.isAsset {
            guard let image = NSImage(named: wallpaper.path),
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            return CIImage(cgImage: cg)
        }
        guard let cg = downsampled(url: URL(fileURLWithPath: wallpaper.path), maxPixels: 3840) else { return nil }
        return CIImage(cgImage: cg)
    }

    static func ciImage(fileAt path: String) -> CIImage? {
        guard let cg = downsampled(url: URL(fileURLWithPath: path), maxPixels: 3840) else { return nil }
        return CIImage(cgImage: cg)
    }

    static func downsampled(url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A gradient image (diagonal, 3 colours) of the given size.
    static func gradientImage(_ preset: GradientPreset, size: CGSize) -> CIImage {
        let colors = preset.colors.map { CIColor(color: $0) ?? CIColor.black }
        let rect = CGRect(origin: .zero, size: size)
        let first = CIFilter.linearGradient()
        first.point0 = CGPoint(x: 0, y: size.height)
        first.point1 = CGPoint(x: size.width * 0.55, y: size.height * 0.45)
        first.color0 = colors[0]
        first.color1 = colors[1]
        let second = CIFilter.linearGradient()
        second.point0 = CGPoint(x: size.width * 0.45, y: size.height * 0.55)
        second.point1 = CGPoint(x: size.width, y: 0)
        second.color0 = colors[1].withAlpha(0)
        second.color1 = colors[2]
        let base = first.outputImage ?? CIImage(color: colors[0])
        let top = second.outputImage ?? CIImage.empty()
        return top.composited(over: base).cropped(to: rect)
    }
}

extension CIColor {
    func withAlpha(_ a: CGFloat) -> CIColor { CIColor(red: red, green: green, blue: blue, alpha: a) }
}

extension NSColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r = CGFloat((v >> 16) & 0xFF) / 255, g = CGFloat((v >> 8) & 0xFF) / 255, b = CGFloat(v & 0xFF) / 255
        self.init(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

/// The drawn cursors as Core Image images (64×64 px art). Hotspot = the point that sits on the mouse position,
/// in Core Image coordinates (bottom-left origin).
enum CursorArt {
    struct Art { let image: CIImage; let hotspot: CGPoint }
    static let size: CGFloat = 64

    static func art(for style: CursorStyle) -> Art {
        switch style {
        case .mac: return mac
        case .windows: return windows
        case .touch: return touch
        }
    }

    // Kept for older code paths
    static var image: CIImage { mac.image }
    static var hotspot: CGPoint { mac.hotspot }

    private static let arrow: [CGPoint] = [CGPoint(x: 8, y: 8), CGPoint(x: 8, y: 44), CGPoint(x: 17, y: 35.5),
                                           CGPoint(x: 23, y: 49), CGPoint(x: 29.5, y: 46), CGPoint(x: 23.5, y: 33),
                                           CGPoint(x: 35, y: 33)]

    /// macOS: black arrow, white outline
    static let mac = Art(image: drawArrow(fill: .black, outline: .white), hotspot: CGPoint(x: 8, y: 56))
    /// Windows: white arrow, black outline
    static let windows = Art(image: drawArrow(fill: .white, outline: .black), hotspot: CGPoint(x: 8, y: 56))
    /// Touch: soft grey dot (for tutorials that should look like a finger tap)
    static let touch: Art = {
        let image = draw { ctx in
            let rect = CGRect(x: 14, y: 14, width: 36, height: 36)
            ctx.setFillColor(NSColor(white: 0.55, alpha: 0.55).cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(NSColor(white: 1, alpha: 0.85).cgColor)
            ctx.setLineWidth(2.5)
            ctx.strokeEllipse(in: rect.insetBy(dx: 1.25, dy: 1.25))
        }
        return Art(image: image, hotspot: CGPoint(x: 32, y: 32))
    }()

    private static func drawArrow(fill: NSColor, outline: NSColor) -> CIImage {
        draw { ctx in
            let path = CGMutablePath()
            path.addLines(between: arrow.map { CGPoint(x: $0.x, y: size - $0.y) })
            path.closeSubpath()
            ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 3, color: NSColor.black.withAlphaComponent(0.35).cgColor)
            ctx.addPath(path)
            ctx.setFillColor(outline.cgColor)
            ctx.setStrokeColor(outline.cgColor)
            ctx.setLineJoin(.round)
            ctx.setLineWidth(5)
            ctx.drawPath(using: .fillStroke)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.addPath(path)
            ctx.setFillColor(fill.cgColor)
            ctx.fillPath()
        }
    }

    private static func draw(_ body: (CGContext) -> Void) -> CIImage {
        let s = Int(size)
        guard let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return CIImage.empty() }
        body(ctx)
        guard let cg = ctx.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: cg)
    }
}
