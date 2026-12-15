import AppKit

/// A clipboard color is represented in sRGB with eight bits per component.
/// Clip out-of-gamut channels only after converting from the source color space.
struct MediaColor: Equatable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    let alpha: UInt8

    private init(_ r: Double, _ g: Double, _ b: Double, _ a: Double) {
        func byte(_ value: Double) -> UInt8 { UInt8((min(1, max(0, value)) * 255).rounded()) }
        red = byte(r)
        green = byte(g)
        blue = byte(b)
        alpha = byte(a)
    }

    init?(_ color: NSColor) {
        guard let value = color.usingColorSpace(.sRGB) else { return nil }
        self.init(value.redComponent, value.greenComponent, value.blueComponent, value.alphaComponent)
    }

    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255,
                blue: CGFloat(blue) / 255, alpha: CGFloat(alpha) / 255)
    }

    init?(_ text: String) {
        // Clipboard classification may call this with entire documents.
        guard text.utf8.count <= 256 else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("#") {
            var digits = String(value.dropFirst())
            guard [3, 4, 6, 8].contains(digits.count), digits.allSatisfy(\.isHexDigit) else { return nil }
            if digits.count <= 4 { digits = digits.map { "\($0)\($0)" }.joined() }
            if digits.count == 6 { digits += "ff" }
            guard let bits = UInt32(digits, radix: 16) else { return nil }
            self.init(Double(bits >> 24) / 255, Double(bits >> 16 & 255) / 255,
                      Double(bits >> 8 & 255) / 255, Double(bits & 255) / 255)
            return
        }

        guard let open = value.firstIndex(of: "("), value.last == ")" else { return nil }
        let name = value[..<open]
        let contents = value[value.index(after: open)...].dropLast()
        let components: [String]
        if contents.contains(",") {
            guard !contents.contains("/"), !name.hasPrefix("ok") else { return nil }
            components = contents.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        } else {
            let parts = contents.components(separatedBy: "/")
            let channels = parts[0].split(whereSeparator: \.isWhitespace).map(String.init)
            guard channels.count == 3, parts.count <= 2 else { return nil }
            components = channels + parts.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
        }
        guard components.count == 3 || components.count == 4 else { return nil }
        func number(_ text: String) -> Double? {
            guard let n = Double(text), n.isFinite, abs(n) < 1e9 else { return nil }
            return n
        }
        func fraction(_ text: String, scale: Double = 1) -> Double? {
            if text.hasSuffix("%") { return number(String(text.dropLast())).map { $0 / 100 } }
            return number(text).map { $0 / scale }
        }
        func degrees(_ text: String) -> Double? {
            number(text.hasSuffix("deg") ? String(text.dropLast(3)) : text)
        }
        guard let a = components.count == 4 ? fraction(components[3]) : 1, (0...1).contains(a) else { return nil }
        switch name {
        case "rgb", "rgba":
            guard let r = fraction(components[0], scale: 255), let g = fraction(components[1], scale: 255),
                  let b = fraction(components[2], scale: 255), [r, g, b].allSatisfy({ (0...1).contains($0) }) else { return nil }
            self.init(r, g, b, a)
        case "hsl", "hsla":
            guard let angle = degrees(components[0]), components[1].hasSuffix("%"), components[2].hasSuffix("%"),
                  let s = fraction(components[1]), let l = fraction(components[2]),
                  (0...1).contains(s), (0...1).contains(l) else { return nil }
            let hue = Self.normalized(angle) / 30
            func channel(_ offset: Double) -> Double {
                let k = (hue + offset).truncatingRemainder(dividingBy: 12)
                return l - s * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1))
            }
            self.init(channel(0), channel(8), channel(4), a)
        case "oklch", "oklab":
            func axis(_ text: String) -> Double? {
                text.hasSuffix("%") ? fraction(text).map { $0 * 0.4 } : number(text)
            }
            guard let l = fraction(components[0]), (0...1).contains(l), let x = axis(components[1]) else { return nil }
            if name == "oklch" {
                guard x >= 0, let h = degrees(components[2]) else { return nil }
                let radians = h * .pi / 180
                self.init(lightness: l, a: x * cos(radians), b: x * sin(radians), alpha: a)
            } else {
                guard let y = axis(components[2]) else { return nil }
                self.init(lightness: l, a: x, b: y, alpha: a)
            }
        default:
            return nil
        }
    }

    private static func normalized(_ angle: Double) -> Double {
        let degrees = angle.truncatingRemainder(dividingBy: 360)
        return degrees < 0 ? degrees + 360 : degrees
    }

    var hex: String {
        String(format: "#%02X%02X%02X", red, green, blue) + (alpha == 255 ? "" : String(format: "%02X", alpha))
    }

    private var opacity: String { alpha == 255 ? "" : String(format: " / %.3f", Double(alpha) / 255) }
    var rgb: String { "rgb(\(red) \(green) \(blue)\(opacity))" }

    var hsl: String {
        let r = Double(red) / 255, g = Double(green) / 255, b = Double(blue) / 255
        let high = max(r, g, b), low = min(r, g, b), delta = high - low
        let lightness = (high + low) / 2
        let saturation = delta == 0 ? 0 : delta / (1 - abs(2 * lightness - 1))
        let angle: Double
        if delta == 0 { angle = 0 }
        else if high == r { angle = (g - b) / delta }
        else if high == g { angle = (b - r) / delta + 2 }
        else { angle = (r - g) / delta + 4 }
        return String(format: "hsl(%.2f %.2f%% %.2f%%", Self.normalized(angle * 60), saturation * 100, lightness * 100) + opacity + ")"
    }

    // Oklab matrices from Björn Ottosson, https://bottosson.github.io/posts/oklab/
    var oklch: String {
        func linear(_ byte: UInt8) -> Double {
            let x = Double(byte) / 255
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let r = linear(red), g = linear(green), b = linear(blue)
        let l = cbrt(0.4122214708*r + 0.5363325363*g + 0.0514459929*b)
        let m = cbrt(0.2119034982*r + 0.6806995451*g + 0.1073969566*b)
        let s = cbrt(0.0883024619*r + 0.2817188376*g + 0.6299787005*b)
        let lightness = 0.2104542553*l + 0.7936177850*m - 0.0040720468*s
        let x = 1.9779984951*l - 2.4285922050*m + 0.4505937099*s
        let y = 0.0259040371*l + 0.7827717662*m - 0.8086757660*s
        let chroma = hypot(x, y)
        let hue = chroma < 1e-6 ? 0 : Self.normalized(atan2(y, x) * 180 / .pi)
        return String(format: "oklch(%.3f%% %.5f %.2f", lightness * 100, chroma, hue) + opacity + ")"
    }

    private init(lightness: Double, a: Double, b: Double, alpha: Double) {
        func cube(_ x: Double) -> Double { x * x * x }
        func gamma(_ x: Double) -> Double {
            x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
        }
        let l = cube(lightness + 0.3963377774*a + 0.2158037573*b)
        let m = cube(lightness - 0.1055613458*a - 0.0638541728*b)
        let s = cube(lightness - 0.0894841775*a - 1.2914855480*b)
        self.init(gamma(4.0767416621*l - 3.3077115913*m + 0.2309699292*s),
                  gamma(-1.2684380046*l + 2.6097574011*m - 0.3413193965*s),
                  gamma(-0.0041960863*l - 0.7034186147*m + 1.7076147010*s), alpha)
    }
}

@MainActor
func sampleScreenColor(_ completion: @escaping (String) -> Void) {
    NSColorSampler().show { selection in
        guard let selection, let color = MediaColor(selection) else { return }
        completion(color.hex)
    }
}
