import Foundation

/// numbering.xml: the lists' definitions ("abstract" numberings, a level each for 1., (a), (i)…) and the numberings
/// paragraphs refer to, each an abstract one with perhaps its own starting numbers.
public struct Numbering: Sendable {
    public struct Level: Sendable {
        public var start = 1
        /// Word's format: decimal, lowerLetter, upperRoman, bullet, none…
        public var format = "decimal"
        /// What's shown, with %1…%9 for the levels' numbers ("%1.%2", "(%3)").
        public var text = "%1."
        /// What comes between the number and the text: "tab", "space" or "nothing".
        public var suffix = "tab"
        /// The level whose numbering restarts this one (lvlRestart, 1-based), when it isn't the one above.
        public var restartAfter: Int?
        /// Every level's number shown in arabic (lvlLegal: "1.1" under a level that's "I").
        public var legal = false
        public var paragraph = ParagraphProperties()
        public var run = RunProperties()
        public init() {}
    }

    public struct Instance: Sendable {
        public var abstract: String
        /// Levels whose numbers start again here, and levels it defines itself.
        public var starts: [Int: Int] = [:]
        public var levels: [Int: Level] = [:]
        public init(abstract: String) { self.abstract = abstract }
    }

    public var abstracts: [String: [Int: Level]] = [:]
    public var instances: [String: Instance] = [:]

    public init() {}

    public func level(_ reference: NumberingReference) -> Level? {
        guard let instance = instances[reference.id] else { return nil }
        var level = instance.levels[reference.level] ?? abstracts[instance.abstract]?[reference.level]
        if let start = instance.starts[reference.level] { level?.start = start }
        return level
    }

    /// The number a value shows as in a level's format.
    public static func format(_ value: Int, _ format: String) -> String {
        switch format {
        case "decimal", "decimalEnclosedFullstop", "decimalEnclosedParen": return String(value)
        case "decimalZero": return value < 10 ? "0\(value)" : String(value)
        case "lowerLetter": return letters(value).lowercased()
        case "upperLetter": return letters(value)
        case "lowerRoman": return roman(value).lowercased()
        case "upperRoman": return roman(value)
        case "ordinal": return ordinal(value)
        case "none": return ""
        default: return String(value)
        }
    }

    /// A, B … Z, AA, BB … as Word counts.
    static func letters(_ value: Int) -> String {
        guard value > 0 else { return "" }
        let letter = Character(UnicodeScalar(UInt8(65 + (value - 1) % 26)))
        return String(repeating: letter, count: (value - 1) / 26 + 1)
    }

    static func roman(_ value: Int) -> String {
        guard value > 0, value < 4000 else { return String(value) }
        let table: [(Int, String)] = [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
                                      (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var left = value
        var out = ""
        for (amount, numeral) in table {
            while left >= amount { out += numeral; left -= amount }
        }
        return out
    }

    static func ordinal(_ value: Int) -> String {
        let tens = value % 100
        let suffix = (11...13).contains(tens) ? "th" : [1: "st", 2: "nd", 3: "rd"][value % 10] ?? "th"
        return "\(value)\(suffix)"
    }

    /// A bullet in a symbol font's private range (Symbol's, Wingdings') as the character it looks like.
    static func bullet(_ text: String) -> String {
        let map: [UInt32: String] = [0xF0B7: "•", 0xF0A7: "▪", 0xF0D8: "➢", 0xF0FC: "✓", 0xF076: "❖", 0xF06E: "■",
                                     0xF0A8: "◆", 0xF071: "❑", 0xF0E0: "➢", 0xF02D: "–", 0xF0B0: "°"]
        return String(text.unicodeScalars.map { scalar -> String in
            if let mapped = map[scalar.value] { return mapped }
            return (0xF000...0xF0FF).contains(scalar.value) ? "•" : String(scalar)
        }.joined())
    }
}

/// The numbers as the document is read from the top: each list's count at each level, as Word keeps it.
public struct NumberingCounter: Sendable {
    private var counts: [String: [Int?]] = [:]
    private let numbering: Numbering

    public init(_ numbering: Numbering) { self.numbering = numbering }

    /// The label of the next paragraph numbered so ("3.", "(b)", "•"), or nil when it shows none.
    public mutating func next(_ reference: NumberingReference) -> (label: String, level: Numbering.Level)? {
        guard reference.id != "0", let instance = numbering.instances[reference.id],
              let level = numbering.level(reference) else { return nil }
        let at = max(0, min(8, reference.level))
        // Lists made from one definition count on together, even one that gives a level its own look (a level of
        // its own in lvlOverride: "A" where the others show "1"); only one that starts its numbers again
        // (startOverride) counts on its own. As Word does: 1, then B and C in the lettered list, then 4.
        let key = instance.starts.isEmpty ? "a:" + instance.abstract : "n:" + reference.id
        var count = counts[key] ?? Array(repeating: nil, count: 9)
        count[at] = (count[at] ?? level.start - 1) + 1
        for deeper in (at + 1)..<9 {
            let restart = numbering.level(NumberingReference(id: reference.id, level: deeper))?.restartAfter
            // lvlRestart 0 means never restart; otherwise a level restarts after any level at or above its own.
            if restart == 0 { continue }
            if let restart, at >= restart { continue }
            count[deeper] = nil
        }
        counts[key] = count
        if level.format == "bullet" { return (Numbering.bullet(level.text), level) }
        var label = level.text
        for n in stride(from: 9, through: 1, by: -1) where label.contains("%\(n)") {
            let other = numbering.level(NumberingReference(id: reference.id, level: n - 1))
            let value = count[n - 1] ?? other?.start ?? 1
            let format = level.legal && n - 1 != at ? "decimal" : (other?.format ?? "decimal")
            label = label.replacingOccurrences(of: "%\(n)", with: Numbering.format(value, format))
        }
        return (label, level)
    }
}
