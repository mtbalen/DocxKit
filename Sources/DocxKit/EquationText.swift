import Foundation

/// An equation's text in reading order, plainly. A fraction is written on one line, as 1/2, and stands apart from a
/// letter or number beside it (2 1/2, not 21/2); a part of it that is more than a number or a name goes in brackets.
/// One with no line (a binomial's) has a space there instead. Other layout is left out (x² is x2), but a power or an
/// index with a fraction in it is marked, as 10 1/2 would be ten and a half.
struct EquationText {
    private(set) var text = ""
    private(set) var startsWithFraction = false
    private(set) var endsWithFraction = false
    private var hasFraction = false
    /// How many elements deep an equation is read this way. Past that it's the characters alone: a hostile file nests
    /// fractions hundreds deep, which would overflow the stack of a thread that isn't the main one.
    static let maxDepth = 100

    init(_ element: XMLElement) { self.init(element, depth: 0) }

    private init(_ element: XMLElement, depth: Int) {
        for child in element.elements { gather(child, depth: depth + 1) }
    }

    private mutating func gather(_ element: XMLElement, depth: Int) {
        guard depth < Self.maxDepth || element.localName == "t" else {
            return add(XMLText.restore(element.descendants("t").compactMap(\.stringValue).joined()))
        }
        switch element.localName {
        case "t": add(XMLText.restore(element.stringValue ?? ""))
        case "f": add(Self.fraction(element, depth: depth), isFraction: true)
        case "sup", "sub":
            let script = EquationText(element, depth: depth)
            add(script.hasFraction ? (element.localName == "sup" ? "^(" : "_(") + script.text + ")" : script.text)
        default: for child in element.elements { gather(child, depth: depth + 1) }
        }
    }

    private mutating func add(_ piece: String, isFraction: Bool = false) {
        guard let first = piece.first else { return }
        if text.isEmpty { startsWithFraction = isFraction }
        if isFraction || endsWithFraction, let last = text.last, last.isLetter || last.isNumber,
           first.isLetter || first.isNumber || first == "(" { text += " " }
        text += piece
        endsWithFraction = isFraction
        hasFraction = hasFraction || isFraction
    }

    private static func fraction(_ element: XMLElement, depth: Int) -> String {
        func part(_ name: String) -> String {
            element.elements.first { $0.localName == name }.map { EquationText($0, depth: depth + 1).text } ?? ""
        }
        let over = part("num"), under = part("den")
        guard !over.isEmpty, !under.isEmpty else { return over + under }
        let type = element.elements.first { $0.localName == "fPr" }?.elements.first { $0.localName == "type" }
        if type?.attr("val", namespaces: DocxReader.mathNamespaces) == "noBar" { return over + " " + under }
        func bracketed(_ text: String) -> String {
            text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "," } ? text : "(" + text + ")"
        }
        return bracketed(over) + "/" + bracketed(under)
    }
}
