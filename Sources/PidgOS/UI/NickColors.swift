import AppKit

/// Nickname colors: 24 hues spaced evenly in OKLCH (a perceptually even color space), alternating two
/// lightness levels so neighbours differ in brightness too. Rooms hand out colors so that people who
/// are present at the same time get colors as far apart as possible.
enum NickColors {
    static let count = 24

    /// Hue in degrees for slot `i`; odd slots are slightly darker/lighter than even ones.
    private static func hue(_ i: Int) -> Double { Double(i) * 360 / Double(count) + 20 }

    static let light: [String] = (0..<count).map { i in
        hex(oklch(L: i.isMultiple(of: 2) ? 0.52 : 0.42, C: 0.16, h: hue(i)))
    }
    static let dark: [String] = (0..<count).map { i in
        hex(oklch(L: i.isMultiple(of: 2) ? 0.80 : 0.70, C: 0.14, h: hue(i)))
    }

    /// Stable default slot for a nick (used when nobody else is competing for it).
    static func preferred(_ nick: String) -> Int {
        var h: UInt32 = 5381
        for b in nick.lowercased().utf8 { h = (h &* 33) &+ UInt32(b) }
        return Int(h % UInt32(count))
    }

    /// How different two slots look: hue distance around the wheel, plus a bonus for differing lightness.
    static func distance(_ a: Int, _ b: Int) -> Double {
        let d = abs(a - b) % count
        let hueSteps = Double(min(d, count - d))
        return hueSteps + (a % 2 != b % 2 ? 1.5 : 0)
    }

    /// Picks a slot for `nick` given the slots already in use by other people present.
    static func pick(for nick: String, avoiding used: Set<Int>) -> Int {
        let pref = preferred(nick)
        func gap(_ s: Int) -> Double { used.map { distance(s, $0) }.min() ?? .infinity }
        // Keep the nick's own color only when it's clearly distinct from everyone else's.
        if !used.contains(pref) && gap(pref) >= 4 { return pref }
        let free = (0..<count).filter { !used.contains($0) }
        guard !free.isEmpty else { return pref }
        // Farthest from every color in use; ties go to the slot closest to the nick's own default.
        return free.max { a, b in
            let da = gap(a), db = gap(b)
            return da != db ? da < db : distance(a, pref) > distance(b, pref)
        }!
    }

    static func nsColor(_ slot: Int) -> NSColor {
        let i = ((slot % count) + count) % count
        return NSColor(name: nil) { a in
            NSColor(hex: a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark[i] : light[i])
        }
    }

    static var css: String {
        let l = light.enumerated().map { ".msg .nick.nc\($0.offset) { color: \($0.element); }" }.joined(separator: " ")
        let d = dark.enumerated().map { ".msg .nick.nc\($0.offset) { color: \($0.element); }" }.joined(separator: " ")
        return "\(l)\n@media (prefers-color-scheme: dark) { \(d) }"
    }

    // MARK: OKLCH → sRGB

    private static func oklch(L: Double, C: Double, h: Double) -> (Double, Double, Double) {
        // Reduce chroma until the color fits in sRGB.
        var c = C
        while true {
            let rad = h * .pi / 180
            let a = c * cos(rad), b = c * sin(rad)
            let l_ = L + 0.3963377774 * a + 0.2158037573 * b
            let m_ = L - 0.1055613458 * a - 0.0638541728 * b
            let s_ = L - 0.0894841775 * a - 1.2914855480 * b
            let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
            let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
            let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
            let bl = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
            if (r >= 0 && r <= 1 && g >= 0 && g <= 1 && bl >= 0 && bl <= 1) || c <= 0.01 {
                return (r, g, bl)
            }
            c -= 0.005
        }
    }

    private static func hex(_ rgb: (Double, Double, Double)) -> String {
        func enc(_ x: Double) -> Int {
            let v = max(0, min(1, x))
            let s = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
            return Int((s * 255).rounded())
        }
        return String(format: "#%02x%02x%02x", enc(rgb.0), enc(rgb.1), enc(rgb.2))
    }
}

extension Conversation {
    /// The color slot for `nick` in this room: kept stable while it doesn't clash with someone present.
    func colorSlot(for nick: String) -> Int {
        // Who counts as "here": recent talkers, plus everyone when the room is small enough to color uniquely.
        var present = Set(recentSpeakers(within: 30 * 60))
        if occupants.count <= NickColors.count { present.formUnion(occupants.keys) }
        let used = Set(nickColors.compactMap { $0.key != nick && present.contains($0.key) ? $0.value : nil })
        if let s = nickColors[nick], !used.contains(s) || used.count >= NickColors.count { return s }
        let s = NickColors.pick(for: nick, avoiding: used)
        nickColors[nick] = s
        return s
    }

    func recentSpeakers(within seconds: TimeInterval) -> [String] {
        let cutoff = Date().addingTimeInterval(-seconds)
        return lastSpoke.compactMap { $0.value >= cutoff ? $0.key : nil }
    }
}
