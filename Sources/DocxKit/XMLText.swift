import Foundation

/// Text that is only spaces, kept through Foundation's XML parser, which drops a text node of nothing but white space
/// whatever it's asked (`.nodePreserveWhitespace` included). Word writes such runs often (`<w:t xml:space="preserve">
/// </w:t>` between a bold word and the next), so before parsing, the spaces inside a text element become private-use
/// stand-ins, one for one (so every length and offset is the same); the reader turns them back.
enum XMLText {
    static let stand: [Character: Character] = [" ": "\u{F8F0}", "\t": "\u{F8F1}", "\n": "\u{F8F2}", "\r": "\u{F8F3}"]
    static let back: [Character: Character] = Dictionary(uniqueKeysWithValues: stand.map { ($1, $0) })
    /// A text element's start tag (any prefix; not one that closes itself) and its content of only white space.
    static let pattern = try! NSRegularExpression(
        pattern: #"(<(?:[A-Za-z_][\w.\-]*:)?(?:t|delText|instrText|delInstrText)(?:\s[^>]*)?(?<!/)>)([ \t\r\n]+)(?=</)"#)

    static func protect(_ data: Data) -> Data {
        // Quick look first: no white space directly before an end tag, nothing to do.
        guard data.range(of: Data(" </".utf8)) != nil || data.range(of: Data("\n</".utf8)) != nil
                || data.range(of: Data("\t</".utf8)) != nil else { return data }
        return Data(protect(String(decoding: data, as: UTF8.self)).utf8)
    }

    static func protect(_ text: String) -> String {
        let ns = text as NSString
        let matches = pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        let out = NSMutableString(string: ns)
        for match in matches.reversed() {
            let range = match.range(at: 2)
            let spaces = String(ns.substring(with: range).map { stand[$0] ?? $0 })
            out.replaceCharacters(in: range, with: spaces)
        }
        return out as String
    }

    /// The stand-ins turned back into the white space they stand for.
    static func restore(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0xF8F0...0xF8F3).contains($0.value) }) else { return text }
        return String(text.map { back[$0] ?? $0 })
    }
}
