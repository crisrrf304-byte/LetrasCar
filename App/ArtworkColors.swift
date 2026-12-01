import CoreGraphics
import Foundation
import ImageIO

/// Saca los colores principales de la portada del disco.
enum ArtworkColors {
    struct Palette: Equatable {
        let hexes: [String]   // 2 o 3 colores, del más dominante al menos
        let darkText: Bool    // true si conviene texto oscuro
    }

    private static var cache: [String: Palette] = [:]

    static func palette(for urlString: String) async -> Palette? {
        if let cached = cache[urlString] { return cached }
        guard let url = URL(string: urlString),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let palette = extract(from: image) else { return nil }
        cache[urlString] = palette
        return palette
    }

    private struct RGB { var r: Double; var g: Double; var b: Double }

    private static func extract(from image: CGImage) -> Palette? {
        // 1) Reducir la portada a 32×32 píxeles.
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        // 2) Agrupar colores parecidos (cubos de 4×4×4 niveles).
        var buckets: [Int: (sum: RGB, count: Int)] = [:]
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let key = Int(r * 3.99) * 16 + Int(g * 3.99) * 4 + Int(b * 3.99)
            var entry = buckets[key] ?? (sum: RGB(r: 0, g: 0, b: 0), count: 0)
            entry.sum.r += r; entry.sum.g += g; entry.sum.b += b; entry.count += 1
            buckets[key] = entry
        }

        // 3) Ordenar por cantidad, premiando colores con más saturación.
        let candidates: [(color: RGB, score: Double)] = buckets.values.map { entry -> (color: RGB, score: Double) in
            let n = Double(entry.count)
            let c = RGB(r: entry.sum.r / n, g: entry.sum.g / n, b: entry.sum.b / n)
            return (color: c, score: n * (0.35 + saturation(c)))
        }.sorted { $0.score > $1.score }

        // 4) Elegir hasta 3 colores distintos entre sí.
        var chosen: [RGB] = []
        for candidate in candidates where chosen.count < 3 {
            if chosen.allSatisfy({ distance($0, candidate.color) > 0.28 }) {
                chosen.append(candidate.color)
            }
        }
        guard let first = chosen.first else { return nil }
        if chosen.count == 1 {
            chosen.append(RGB(r: first.r * 0.45, g: first.g * 0.45, b: first.b * 0.45))
        }

        let avgLuminance = chosen.map(luminance).reduce(0, +) / Double(chosen.count)
        return Palette(hexes: chosen.map(hex), darkText: avgLuminance > 0.62)
    }

    private static func saturation(_ c: RGB) -> Double {
        let maxV = max(c.r, c.g, c.b), minV = min(c.r, c.g, c.b)
        return maxV == 0 ? 0 : (maxV - minV) / maxV
    }

    private static func luminance(_ c: RGB) -> Double {
        0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
    }

    private static func distance(_ a: RGB, _ b: RGB) -> Double {
        ((a.r - b.r) * (a.r - b.r) + (a.g - b.g) * (a.g - b.g) + (a.b - b.b) * (a.b - b.b)).squareRoot()
    }

    private static func hex(_ c: RGB) -> String {
        String(format: "%02X%02X%02X", Int(c.r * 255), Int(c.g * 255), Int(c.b * 255))
    }
}
