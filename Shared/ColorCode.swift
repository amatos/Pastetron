import Foundation

/// A color that was copied as text, such as `#FF8800` or `rgb(255 136 0 / 50%)`.
nonisolated struct ColorCode: Equatable {
    var color: RGBColor
    /// From 0 to 1.
    var opacity = 1.0

    /// No color code is this long. It keeps long texts from being read whenever the list or a search runs.
    private static let maximumLength = 200

    /// Returns nil unless the whole text is one color code. Spaces around it and capital letters don't matter.
    init?(_ text: String) {
        guard text.utf8.count <= Self.maximumLength else { return nil }
        let code = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if code.hasPrefix("#") {
            self.init(hexDigits: code.dropFirst())
        } else if code.hasSuffix(")"), let bracket = code.firstIndex(of: "(") {
            self.init(function: code[..<bracket], arguments: code[code.index(after: bracket)...].dropLast())
        } else {
            return nil
        }
    }

    private init?(hexDigits digits: Substring) {
        guard digits.allSatisfy({ $0.isASCII && $0.isHexDigit }), let value = Int(digits, radix: 16) else { return nil }
        switch digits.count {
        case 3:
            // `#123` is more likely to be the number of an issue, but `#333` is a common gray.
            guard digits.contains(where: \.isLetter) || Set(digits).count == 1 else { return nil }
            // Each digit counts twice, so `#F80` is `#FF8800`.
            color = RGBColor(hex: ((value & 0xF00) << 8 | (value & 0xF0) << 4 | value & 0xF) * 0x11)
        case 6:
            color = RGBColor(hex: value)
        case 8:
            color = RGBColor(hex: value >> 8)
            opacity = Double(value & 0xFF) / 255
        default:
            return nil
        }
    }

    /// The CSS functions. Values out of range are moved to the nearest valid one, as in browsers.
    private init?(function: Substring, arguments: Substring) {
        guard let values = Self.split(arguments, allowsCommas: function != "oklch") else { return nil }
        func number(_ index: Int, percent: Double, plain: Double = 1) -> Double? {
            Self.number(values[index], percent: percent, plain: plain)
        }
        switch function {
        case "rgb", "rgba":
            guard let red = number(0, percent: 0.01, plain: 1 / 255),
                let green = number(1, percent: 0.01, plain: 1 / 255),
                let blue = number(2, percent: 0.01, plain: 1 / 255)
            else { return nil }
            color = RGBColor(red: red.clamped, green: green.clamped, blue: blue.clamped)
        case "hsl", "hsla":
            guard let hue = Self.degrees(values[0]), let saturation = number(1, percent: 0.01, plain: 0.01),
                let lightness = number(2, percent: 0.01, plain: 0.01)
            else { return nil }
            color = RGBColor(hue: hue, saturation: saturation.clamped, lightness: lightness.clamped)
        case "oklch":
            // 100% chroma is 0.4.
            guard let lightness = number(0, percent: 0.01), let chroma = number(1, percent: 0.004),
                let hue = Self.degrees(values[2])
            else { return nil }
            color = RGBColor(oklchLightness: lightness.clamped, chroma: max(chroma, 0), hue: hue)
        default:
            return nil
        }
        if values.count == 4 {
            guard let alpha = number(3, percent: 0.01) else { return nil }
            opacity = alpha.clamped
        }
    }

    /// Three values and maybe the opacity, as in `1, 2, 3, 4` or `1 2 3 / 4`.
    private static func split(_ arguments: Substring, allowsCommas: Bool) -> [String]? {
        var values: [String]
        if allowsCommas, arguments.contains(",") {
            values = arguments.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard values.count == 3 || values.count == 4 else { return nil }
        } else {
            let parts = arguments.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return nil }
            values = arguments.prefix { $0 != "/" }.split(whereSeparator: \.isWhitespace).map(String.init)
            guard values.count == 3 else { return nil }
            if parts.count == 2 { values.append(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        return values
    }

    /// Multiplies the number by `percent` if it ends with a percent sign, and by `plain` otherwise.
    private static func number(_ text: String, percent: Double, plain: Double) -> Double? {
        // CSS uses this for a part that doesn't matter, such as the hue of gray.
        if text == "none" { return 0 }
        let isPercentage = text.hasSuffix("%")
        let digits = isPercentage ? text.dropLast() : Substring(text)
        // `Double` also accepts words such as "nan", and hexadecimal numbers.
        guard digits.allSatisfy({ "0123456789.+-e".contains($0) }), let value = Double(digits), value.isFinite else {
            return nil
        }
        return value * (isPercentage ? percent : plain)
    }

    private static func degrees(_ text: String) -> Double? {
        // "grad" also ends with "rad", so it comes first.
        let units = [("deg", 1), ("grad", 0.9), ("rad", 180 / Double.pi), ("turn", 360)]
        let unit = units.first { text.hasSuffix($0.0) } ?? ("", 1)
        guard !text.hasSuffix("%"),
            let value = number(String(text.dropLast(unit.0.count)), percent: 1, plain: unit.1)
        else { return nil }
        let rest = value.truncatingRemainder(dividingBy: 360)
        return rest < 0 ? rest + 360 : rest
    }
}

nonisolated extension Double {
    fileprivate var clamped: Double { min(max(self, 0), 1) }
}

nonisolated extension RGBColor {
    /// The hue is in degrees.
    fileprivate init(hue: Double, saturation: Double, lightness: Double) {
        let amplitude = saturation * min(lightness, 1 - lightness)
        func component(_ offset: Double) -> Double {
            let position = (offset + hue / 30).truncatingRemainder(dividingBy: 12)
            return lightness - amplitude * max(-1, min(position - 3, 9 - position, 1))
        }
        self.init(red: component(0), green: component(8), blue: component(4))
    }

    /// The hue is in degrees. The numbers are from https://www.w3.org/TR/css-color-4/#color-conversion-code and
    /// https://bottosson.github.io/posts/oklab. Colors that sRGB doesn't have become similar ones.
    fileprivate init(oklchLightness lightness: Double, chroma: Double, hue: Double) {
        let a = chroma * cos(hue * .pi / 180)
        let b = chroma * sin(hue * .pi / 180)
        let long = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let medium = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let short = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        func component(_ linear: Double) -> Double {
            (linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055).clamped
        }
        self.init(
            red: component(4.0767416621 * long - 3.3077115913 * medium + 0.2309699292 * short),
            green: component(-1.2684380046 * long + 2.6097574011 * medium - 0.3413193965 * short),
            blue: component(-0.0041960863 * long - 0.7034186147 * medium + 1.7076147010 * short))
    }
}
