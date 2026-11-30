import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import SwiftUI

/// Color adjustments. Every value is 0 = unchanged; most go from -1 to +1.
struct ColorAdjust: Codable, Equatable, Hashable {
    var exposure: Double = 0        // in stops (-1 … +1)
    var temperature: Double = 0     // - cool / + warm
    var tint: Double = 0            // - green / + magenta
    var contrast: Double = 0
    var highlights: Double = 0      // - recover bright parts / + brighten them
    var shadows: Double = 0         // + lift dark parts / - deepen them
    var saturation: Double = 0
    var vibrance: Double = 0        // boosts dull colors more than strong ones (skin-friendly)
    var fade: Double = 0            // film fade (lifted blacks, soft whites) — used by looks
    var splitShadow: Double = 0     // teal shadows — used by looks
    var splitHighlight: Double = 0  // warm highlights — used by looks

    init() {}
    init(exposure: Double = 0, temperature: Double = 0, tint: Double = 0, contrast: Double = 0,
         highlights: Double = 0, shadows: Double = 0, saturation: Double = 0, vibrance: Double = 0,
         fade: Double = 0, splitShadow: Double = 0, splitHighlight: Double = 0) {
        self.exposure = exposure; self.temperature = temperature; self.tint = tint; self.contrast = contrast
        self.highlights = highlights; self.shadows = shadows; self.saturation = saturation; self.vibrance = vibrance
        self.fade = fade; self.splitShadow = splitShadow; self.splitHighlight = splitHighlight
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exposure = (try? c.decode(Double.self, forKey: .exposure)) ?? 0
        temperature = (try? c.decode(Double.self, forKey: .temperature)) ?? 0
        tint = (try? c.decode(Double.self, forKey: .tint)) ?? 0
        contrast = (try? c.decode(Double.self, forKey: .contrast)) ?? 0
        highlights = (try? c.decode(Double.self, forKey: .highlights)) ?? 0
        shadows = (try? c.decode(Double.self, forKey: .shadows)) ?? 0
        saturation = (try? c.decode(Double.self, forKey: .saturation)) ?? 0
        vibrance = (try? c.decode(Double.self, forKey: .vibrance)) ?? 0
        fade = (try? c.decode(Double.self, forKey: .fade)) ?? 0
        splitShadow = (try? c.decode(Double.self, forKey: .splitShadow)) ?? 0
        splitHighlight = (try? c.decode(Double.self, forKey: .splitHighlight)) ?? 0
    }

    var isNeutral: Bool { self == ColorAdjust() }

    func scaled(_ k: Double) -> ColorAdjust {
        ColorAdjust(exposure: exposure * k, temperature: temperature * k, tint: tint * k, contrast: contrast * k,
                    highlights: highlights * k, shadows: shadows * k, saturation: saturation * k,
                    vibrance: vibrance * k, fade: fade * k, splitShadow: splitShadow * k,
                    splitHighlight: splitHighlight * k)
    }
}

/// Designed looks (like phone/LUT filters, but tuned to keep skin natural and screens readable).
enum ColorLook: String, Codable, CaseIterable, Identifiable {
    case natural, clean, airy, warmFilm, cinematic, moody, vivid, portrait, mono
    var id: String { rawValue }

    var label: String {
        switch self {
        case .natural: return "Natural"
        case .clean: return "Clean"
        case .airy: return "Bright & Airy"
        case .warmFilm: return "Warm Film"
        case .cinematic: return "Cinematic"
        case .moody: return "Moody"
        case .vivid: return "Vivid"
        case .portrait: return "Portrait"
        case .mono: return "B&W"
        }
    }

    var adjust: ColorAdjust {
        switch self {
        case .natural: return ColorAdjust()
        case .clean: return ColorAdjust(contrast: 0.12, highlights: -0.25, shadows: 0.2, vibrance: 0.18)
        case .airy: return ColorAdjust(exposure: 0.3, temperature: -0.15, contrast: -0.25, highlights: -0.2,
                                       shadows: 0.45, saturation: -0.05, fade: 0.3)
        case .warmFilm: return ColorAdjust(temperature: 0.65, tint: 0.08, contrast: 0.18, highlights: -0.2,
                                           saturation: -0.02, vibrance: 0.1, fade: 0.55)
        case .cinematic: return ColorAdjust(contrast: 0.3, highlights: -0.25, shadows: -0.05, saturation: -0.1,
                                            splitShadow: 1.0, splitHighlight: 0.9)
        case .moody: return ColorAdjust(exposure: -0.2, temperature: -0.2, contrast: 0.35, highlights: -0.4,
                                        saturation: -0.3, fade: 0.5)
        case .vivid: return ColorAdjust(contrast: 0.2, shadows: 0.1, saturation: 0.08, vibrance: 0.55)
        case .portrait: return ColorAdjust(temperature: 0.18, contrast: -0.05, highlights: -0.25, shadows: 0.25,
                                           saturation: -0.04, vibrance: 0.12)
        case .mono: return ColorAdjust(contrast: 0.3, highlights: -0.1, saturation: -1)
        }
    }
}

/// The full grade for the screen or the camera: a look (with intensity) + your own adjustments on top.
struct ColorGrade: Codable, Equatable, Hashable {
    var look: ColorLook = .natural
    var amount: Double = 1          // look intensity 0…1
    var adjust = ColorAdjust()

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        look = (try? c.decode(ColorLook.self, forKey: .look)) ?? .natural
        amount = (try? c.decode(Double.self, forKey: .amount)) ?? 1
        adjust = (try? c.decode(ColorAdjust.self, forKey: .adjust)) ?? ColorAdjust()
    }

    var isNeutral: Bool { (look == .natural || amount < 0.001) && adjust.isNeutral }
}

/// Turns a grade into a 3D color lookup table (Core Image color cube) — fast on the GPU and identical in
/// preview and export. Tables are cached, so moving a slider only rebuilds one small table.
enum ColorCube {
    private static let size = 32          // Core Image color cubes must be a power of 2 (33 made the filter do nothing)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [ColorGrade: Data] = [:]
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func apply(_ grade: ColorGrade, to image: CIImage) -> CIImage {
        guard !grade.isNeutral else { return image }
        let f = CIFilter.colorCubeWithColorSpace()
        f.inputImage = image
        f.cubeDimension = Float(size)
        f.cubeData = data(for: grade)
        f.colorSpace = space
        guard let out = f.outputImage else {
            // Backup: the same table through the plain color cube filter.
            let backup = CIFilter.colorCube()
            backup.inputImage = image
            backup.cubeDimension = Float(size)
            backup.cubeData = data(for: grade)
            if let out2 = backup.outputImage { return out2.cropped(to: image.extent) }
            reportFailureOnce()
            return image
        }
        return out.cropped(to: image.extent)
    }

    nonisolated(unsafe) private static var reported = false
    private static func reportFailureOnce() {
        lock.lock(); defer { lock.unlock() }
        guard !reported else { return }
        reported = true
        ErrorLog.shared.note("Color grading: Core Image refused the color table")
    }

    private static func data(for grade: ColorGrade) -> Data {
        lock.lock()
        if let d = cache[grade] { lock.unlock(); return d }
        lock.unlock()
        let lookAdjust = grade.look.adjust.scaled(grade.amount)
        var floats = [Float](repeating: 0, count: size * size * size * 4)
        var i = 0
        let n = Double(size - 1)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    var c = SIMD3(Double(r) / n, Double(g) / n, Double(b) / n)
                    c = process(c, lookAdjust)
                    c = process(c, grade.adjust)
                    floats[i] = Float(c.x); floats[i + 1] = Float(c.y); floats[i + 2] = Float(c.z); floats[i + 3] = 1
                    i += 4
                }
            }
        }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock()
        if cache.count > 64 { cache.removeAll() }
        cache[grade] = data
        lock.unlock()
        return data
    }

    /// A few sample colors (skin, sky, purple, gray) graded with a look — for the little previews on the buttons.
    static func previewColors(_ look: ColorLook) -> [Color] {
        let samples: [SIMD3<Double>] = [SIMD3(0.87, 0.67, 0.53), SIMD3(0.35, 0.6, 0.9), SIMD3(0.49, 0.36, 0.98), SIMD3(0.5, 0.5, 0.5)]
        return samples.map {
            let c = process($0, look.adjust)
            return Color(red: c.x, green: c.y, blue: c.z)
        }
    }

    // MARK: The color math (sRGB in, sRGB out)

    private static func toLinear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
    private static func toSRGB(_ x: Double) -> Double {
        let v = max(0, x)
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }
    private static func smooth(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = min(max((x - e0) / (e1 - e0), 0), 1)
        return t * t * (3 - 2 * t)
    }
    private static func luma(_ c: SIMD3<Double>) -> Double { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
    private static func sigmoid(_ x: Double) -> Double { 1 / (1 + exp(-(x - 0.5) * 7)) }

    static func process(_ input: SIMD3<Double>, _ p: ColorAdjust) -> SIMD3<Double> {
        if p.isNeutral { return input }
        // 1. Exposure + white balance in linear light (like a camera)
        let gain = pow(2, p.exposure)
        var lin = SIMD3(toLinear(input.x), toLinear(input.y), toLinear(input.z)) * gain
        lin *= SIMD3(1 + 0.10 * p.temperature, 1 - 0.06 * p.tint, 1 - 0.12 * p.temperature)
        var c = SIMD3(toSRGB(lin.x), toSRGB(lin.y), toSRGB(lin.z))

        // 2. Contrast: a smooth S-curve (never harsh), or flatten for negative values
        if p.contrast > 0 {
            let a = sigmoid(0), b = sigmoid(1)
            let s = SIMD3((sigmoid(c.x) - a) / (b - a), (sigmoid(c.y) - a) / (b - a), (sigmoid(c.z) - a) / (b - a))
            c += (s - c) * p.contrast
        } else if p.contrast < 0 {
            c = SIMD3(repeating: 0.5) + (c - SIMD3(repeating: 0.5)) * (1 + 0.5 * p.contrast)
        }

        // 3. Highlights / shadows on brightness only (keeps colors), with soft masks
        var L = luma(c)
        let ms = 1 - smooth(0, 0.55, L), mh = smooth(0.45, 1, L)
        let L2 = L + p.shadows * 0.22 * ms + p.highlights * 0.22 * mh
        if L > 0.0001 { c *= L2 / L } else { c = SIMD3(repeating: L2) }

        // 4. Split toning (looks): teal shadows, warm highlights
        c += p.splitShadow * ms * SIMD3(-0.035, 0.01, 0.045)
        c += p.splitHighlight * mh * SIMD3(0.045, 0.015, -0.035)

        // 5. Saturation, then vibrance (gentle on colors that are already strong, e.g. skin)
        L = luma(c)
        c = SIMD3(repeating: L) + (c - SIMD3(repeating: L)) * (1 + p.saturation)
        let chroma = max(c.x, c.y, c.z) - min(c.x, c.y, c.z)
        L = luma(c)
        c = SIMD3(repeating: L) + (c - SIMD3(repeating: L)) * (1 + p.vibrance * (1 - min(max(chroma * 1.6, 0), 1)))

        // 6. Film fade
        c = SIMD3(repeating: p.fade * 0.06) + c * (1 - p.fade * 0.09)
        return SIMD3(min(max(c.x, 0), 1), min(max(c.y, 0), 1), min(max(c.z, 0), 1))
    }
}
