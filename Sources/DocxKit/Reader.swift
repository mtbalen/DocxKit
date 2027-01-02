import Foundation

public enum DocxError: Error, LocalizedError, Equatable {
    /// Not a Word document (no main part), or one that can't be read; the reason in plain words.
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let why): "This Word document can't be read: \(why)."
        }
    }
}

/// Reads a .docx into a `DocxDocument`: the main part and the parts it refers to (styles, numbering, notes, comments,
/// settings, theme). Elements it doesn't know are passed over here; they stay in the file, which isn't changed by
/// reading.
public struct DocxReader {
    static let wordNamespaces: Set<String> = ["http://schemas.openxmlformats.org/wordprocessingml/2006/main",
                                              "http://purl.oclc.org/ooxml/wordprocessingml/main"]
    static let w14 = "http://schemas.microsoft.com/office/word/2010/wordml"
    static let w15 = "http://schemas.microsoft.com/office/word/2012/wordml"
    static let w16se = "http://schemas.microsoft.com/office/word/2015/wordml/symex"
    static let mathNamespaces = ["http://schemas.openxmlformats.org/officeDocument/2006/math",
                                 "http://purl.oclc.org/ooxml/officeDocument/math"]
    static let relationshipNamespaces = ["http://schemas.openxmlformats.org/officeDocument/2006/relationships",
                                         "http://purl.oclc.org/ooxml/officeDocument/relationships"]

    public let zip: ZipFile
    /// The main part's name ("word/document.xml") and its relationships by id.
    public let mainPart: String
    var relationships: [String: Relationship]
    /// What this reading of the file may still unpack (`ZipFile.read(_:budget:)`).
    var budget = ZipFile.maxArchiveBytes

    struct Relationship {
        let type: String
        let target: String
        let external: Bool
    }

    /// Fields being read through, outermost first: each one's instruction so far, and whether its result has been
    /// reached (only results are shown).
    private var fields: [OpenField] = []

    struct OpenField {
        var instruction = ""
        var inResult = false
    }

    /// Whether reading is in a field's instruction, where nothing is shown.
    private var inInstruction: Bool { fields.contains { !$0.inResult } }

    /// The most grid columns a table is taken to have, and so the most a cell may span or a row skip. Word allows 63;
    /// a file claiming millions would have the grid made that wide.
    static let maxColumns = 1000
    /// The atom being read in the paragraph being read, and the body's paragraphs so far (nil while reading notes).
    private var atom = 0
    private var ordinal: Int?
    private var hyperlinks: [String: String] = [:]
    /// The equations in the paragraph being read that start or end with a fraction, by their place in its runs.
    private var fractions: [Int: EquationText] = [:]
    /// How many tables deep reading is. Past `maxTableDepth`, a table's paragraphs are read as the paragraphs of the
    /// cell it's in, without recursion: a hostile file nests tables thousands deep, which overflowed the stack of a
    /// thread that isn't the main one. Their order, and so their ordinals, are Walk's still.
    private var tableDepth = 0
    static let maxTableDepth = 32

    public static func read(_ url: URL) throws -> DocxDocument {
        let zip: ZipFile
        do { zip = try ZipFile(url: url) } catch let failure as ZipFile.Failure {
            throw DocxError.unreadable(Self.describe(failure))
        }
        return try read(zip)
    }

    public static func read(_ zip: ZipFile) throws -> DocxDocument {
        var reader = try DocxReader(zip)
        do { return try reader.read() } catch let failure as ZipFile.Failure {
            throw DocxError.unreadable(Self.describe(failure))
        }
    }

    static func describe(_ failure: ZipFile.Failure) -> String {
        switch failure {
        case .notZip: "it isn't a Word file (.docx) inside"
        case .unsupported: "it's packed in a way Word doesn't use (encrypted, or over 4 GB)"
        case .corrupt: "the file is damaged"
        case .tooBig: "it's far bigger unpacked than any document should be"
        case .badName(let name): "it holds a part with a name that isn't allowed (\(name))"
        }
    }

    public init(_ zip: ZipFile) throws {
        self.zip = zip
        do {
            let packageRelations = try Self.relationships(in: zip, for: "", budget: &budget)
            let main = packageRelations.values.first { $0.type.hasSuffix("/officeDocument") && !$0.external }?.target
            guard let main, zip.contains(main) else { throw DocxError.unreadable("it has no document inside") }
            mainPart = main
            relationships = try Self.relationships(in: zip, for: main, budget: &budget)
        } catch let failure as ZipFile.Failure {
            throw DocxError.unreadable(Self.describe(failure))
        }
    }

    /// A part's relationships (`_rels/x.xml.rels` beside it; the package's own for ""), targets made part names.
    static func relationships(in zip: ZipFile, for part: String, budget: inout Int) throws -> [String: Relationship] {
        guard let data = try zip.read(relationshipsPart(for: part), budget: &budget) else { return [:] }
        return try relationships(from: data, for: part)
    }

    /// The part holding a part's relationships: `_rels/x.xml.rels` beside it (the package's own for "").
    static func relationshipsPart(for part: String) -> String {
        let folder = (part as NSString).deletingLastPathComponent
        let file = (part as NSString).lastPathComponent
        return folder.isEmpty ? "_rels/\(file).rels" : "\(folder)/_rels/\(file).rels"
    }

    static func relationships(from data: Data, for part: String) throws -> [String: Relationship] {
        let folder = (part as NSString).deletingLastPathComponent
        let root = try xml(data)
        var out: [String: Relationship] = [:]
        for element in root.elements where element.localName == "Relationship" {
            guard let id = element.attribute(forName: "Id")?.stringValue,
                  let type = element.attribute(forName: "Type")?.stringValue,
                  let target = element.attribute(forName: "Target")?.stringValue else { continue }
            let external = element.attribute(forName: "TargetMode")?.stringValue == "External"
            out[id] = Relationship(type: type, target: external ? target : resolve(target, from: folder),
                                   external: external)
        }
        return out
    }

    /// A relationship's target as a part name: from the package's root when it starts with "/", else from the folder
    /// of the part it's for, with ".." taken up a level (never above the root).
    static func resolve(_ target: String, from folder: String) -> String {
        var parts = target.hasPrefix("/") ? [] : folder.split(separator: "/").map(String.init)
        for piece in target.split(separator: "/") {
            if piece == ".." { _ = parts.popLast() } else if piece != "." { parts.append(String(piece)) }
        }
        return parts.joined(separator: "/")
    }

    /// Parsed with no DTD: Word never writes one, so a document carrying one (entities, external or not) is refused.
    static func xml(_ data: Data) throws -> XMLElement {
        guard data.range(of: Data("<!DOCTYPE".utf8)) == nil else {
            throw DocxError.unreadable("a part declares a DTD, which Word documents never do")
        }
        guard nesting(of: data) <= maxNesting else {
            throw DocxError.unreadable("its parts are nested far deeper than any document's")
        }
        let document: XMLDocument
        do {
            document = try XMLDocument(data: XMLText.protect(data),
                                       options: [.nodePreserveWhitespace, .nodeLoadExternalEntitiesNever])
        } catch {
            throw DocxError.unreadable("a part isn't well-formed XML")
        }
        guard let root = document.rootElement() else { throw DocxError.unreadable("a part is empty") }
        return root
    }

    /// How deep a part's elements may nest. Foundation's XML tree builds and frees itself by recursion, so a hostile
    /// part nested thousands deep overflows the stack of any thread but the main one (a fuzzed file of Apache POI's
    /// nests tables 5,000 deep). Real documents stay far below this: libxml2's own default limit is 256.
    static let maxNesting = 512

    /// The deepest an element nests in a part, counted from its tags without parsing it. Comments, processing
    /// instructions and CDATA aren't elements; tags that close themselves don't nest.
    static func nesting(of data: Data) -> Int {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int in
            var depth = 0, deepest = 0, at = 0
            let count = bytes.count
            while at < count {
                guard bytes[at] == UInt8(ascii: "<"), at + 1 < count else { at += 1; continue }
                let next = bytes[at + 1]
                // The tag's end, skipping quoted attribute values (which may hold ">").
                var end = at + 1
                var quote: UInt8 = 0
                while end < count {
                    let byte = bytes[end]
                    if quote != 0 { if byte == quote { quote = 0 } } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                        quote = byte
                    } else if byte == UInt8(ascii: ">") { break }
                    end += 1
                }
                if next == UInt8(ascii: "/") {
                    depth -= 1
                } else if next != UInt8(ascii: "?") && next != UInt8(ascii: "!") {
                    if end > 0, end < count, bytes[end - 1] != UInt8(ascii: "/") {
                        depth += 1
                        deepest = max(deepest, depth)
                    }
                }
                at = end + 1
            }
            return deepest
        }
    }

    mutating func data(_ part: String) throws -> Data? {
        try zip.read(part, budget: &budget)
    }

    /// The part a relationship of this type points at (styles, numbering, comments…), by name.
    func partName(ofType suffix: String) -> String? {
        relationships.values.first(where: { $0.type.hasSuffix(suffix) && !$0.external })?.target
    }

    mutating func part(ofType suffix: String) throws -> XMLElement? {
        guard let target = partName(ofType: suffix), let data = try data(target) else { return nil }
        return try Self.xml(data)
    }

    // MARK: The document

    mutating func read() throws -> DocxDocument {
        var document = DocxDocument()
        hyperlinks = relationships.compactMapValues { $0.type.hasSuffix("/hyperlink") ? $0.target : nil }
        if let theme = try part(ofType: "/theme") {
            document.majorFont = theme.descendants("majorFont").first?.descendants("latin").first?
                .attribute(forName: "typeface")?.stringValue
            document.minorFont = theme.descendants("minorFont").first?.descendants("latin").first?
                .attribute(forName: "typeface")?.stringValue
        }
        if let styles = try part(ofType: "/styles") { document.styles = readStyles(styles) }
        if let numbering = try part(ofType: "/numbering") {
            document.numbering = readNumbering(numbering, styles: document.styles)
        }
        if let settings = try part(ofType: "/settings") {
            if let tab = settings.w("defaultTabStop")?.int() { document.defaultTab = max(tab, 36) }
            document.tracksChanges = settings.w("trackRevisions").map(Self.on) ?? false
        }
        guard let data = try data(mainPart) else { throw DocxError.unreadable("it has no document inside") }
        let root = try Self.xml(data)
        guard let body = root.w("body") else { throw DocxError.unreadable("its document has no body") }
        var page: Page?
        ordinal = 0
        document.body = blocks(in: body, page: &page)
        ordinal = nil
        document.page = page ?? Page()
        for (kind, suffix) in [("footnote", "/footnotes"), ("endnote", "/endnotes")] {
            guard let notes = try part(ofType: suffix) else { continue }
            var found: [String: [Block]] = [:]
            for note in notes.ws(kind) {
                guard let id = note.attr("id"), !["separator", "continuationSeparator", "continuationNotice"]
                        .contains(note.attr("type") ?? "") else { continue }
                var unused: Page?
                found[id] = blocks(in: note, page: &unused)
            }
            if kind == "footnote" { document.footnotes = found } else { document.endnotes = found }
        }
        if let comments = try part(ofType: "/comments") {
            document.comments = readComments(comments, extended: try part(ofType: "/commentsExtended"))
        }
        return document
    }

    mutating func blocks(in container: XMLElement, page: inout Page?) -> [Block] {
        var out: [Block] = []
        // Walk's order, which the scan of the file follows to find each paragraph's bytes.
        for element in Walk.blocks(in: container) {
            switch element.localName {
            case "p":
                if page == nil, let section = element.w("pPr")?.w("sectPr") { page = Self.page(section) }
                out.append(.paragraph(paragraph(element)))
            case "tbl":
                if tableDepth < Self.maxTableDepth {
                    tableDepth += 1
                    out.append(.table(table(element)))
                    tableDepth -= 1
                } else {
                    out += flattened(element)
                }
            case "sectPr": if page == nil { page = Self.page(element) }
            default: break
            }
        }
        return out
    }

    /// The paragraphs of a table and of every table inside it, in reading order, read without recursion.
    mutating func flattened(_ table: XMLElement) -> [Block] {
        var out: [Block] = []
        var pending: [XMLElement] = Walk.tableBlocks(table).reversed()
        while let element = pending.popLast() {
            switch element.localName {
            case "p": out.append(.paragraph(paragraph(element)))
            case "tbl": pending += Walk.tableBlocks(element).reversed()
            default: break
            }
        }
        return out
    }

    static func page(_ section: XMLElement) -> Page {
        var page = Page()
        if let size = section.w("pgSz") {
            page.width = size.int("w") ?? page.width
            page.height = size.int("h") ?? page.height
        }
        if let margins = section.w("pgMar") {
            page.top = abs(margins.int("top") ?? page.top)
            page.bottom = abs(margins.int("bottom") ?? page.bottom)
            page.left = margins.int("left") ?? margins.int("start") ?? page.left
            page.right = margins.int("right") ?? margins.int("end") ?? page.right
        }
        // A page that can't hold text is a broken file: lay it out on A4 rather than on nothing.
        if page.width - page.left - page.right < 720 { page = Page() }
        return page
    }

    mutating func paragraph(_ element: XMLElement) -> Paragraph {
        var paragraph = Paragraph()
        paragraph.ordinal = ordinal
        if let at = ordinal { ordinal = at + 1 }
        if let properties = element.w("pPr") {
            paragraph.style = properties.w("pStyle")?.attr("val")
            paragraph.properties = Self.paragraphProperties(properties)
            if let mark = properties.w("rPr") {
                paragraph.markProperties = Self.runProperties(mark)
                if let inserted = mark.w("ins") { paragraph.markChange = Self.change(.insertion, inserted) }
                if let deleted = mark.w("del") { paragraph.markChange = Self.change(.deletion, deleted) }
                if let moved = mark.w("moveFrom") { paragraph.markChange = Self.change(.moveFrom, moved) }
                if let moved = mark.w("moveTo") { paragraph.markChange = Self.change(.moveTo, moved) }
            }
        }
        atom = 0
        // A field left open at the end of the last paragraph (one that runs over paragraphs) is read through here too.
        fractions = [:]
        inlines(in: element, change: nil, link: nil, into: &paragraph.runs)
        setFractionsApart(in: &paragraph.runs)
        return paragraph
    }

    /// Puts a space between a fraction at either end of an equation and a number typed beside it, as 2 and then ½ would
    /// be 21/2. What's beside it is what shows there once every change is accepted.
    private func setFractionsApart(in runs: inout [Run]) {
        guard !fractions.isEmpty else { return }
        let shown = runs.indices.filter { !runs[$0].kind.isMarker && runs[$0].change?.survivesAccepting != false }
        for (left, right) in Swift.zip(shown, shown.dropFirst()) {
            guard case .text(let before) = runs[left].kind, case .text(let after) = runs[right].kind,
                  before.last?.isNumber == true, after.first?.isNumber == true else { continue }
            if fractions[left]?.endsWithFraction ?? false { runs[left].kind = .text(before + " ") }
            else if fractions[right]?.startsWithFraction ?? false { runs[right].kind = .text(" " + after) }
        }
    }

    /// One paragraph read again after an edit, as `ordinal` of the body.
    mutating func paragraph(_ element: XMLElement, ordinal: Int) -> Paragraph {
        self.ordinal = ordinal
        defer { self.ordinal = nil }
        fields = []
        return paragraph(element)
    }

    /// The runs in a paragraph or in what holds runs inside one (a change, a hyperlink, a content control, a field).
    mutating func inlines(in container: XMLElement, change: Change?, link: String?, into runs: inout [Run]) {
        for element in container.elements {
            guard element.isWord else {
                // Equations: their text, plainly, with a fraction's line as a slash.
                if element.localName == "oMath" || element.localName == "oMathPara" {
                    let equation = EquationText(element)
                    guard !equation.text.isEmpty else { continue }
                    if equation.startsWithFraction || equation.endsWithFraction { fractions[runs.count] = equation }
                    runs.append(Run(.text(equation.text), change: change, link: link))
                }
                continue
            }
            // The same containers as Walk.runs, in the same order, so atoms are counted alike.
            switch element.localName {
            case "r": run(element, change: change, link: link, into: &runs)
            case "ins": inlines(in: element, change: Self.change(.insertion, element), link: link, into: &runs)
            case "del": inlines(in: element, change: Self.change(.deletion, element), link: link, into: &runs)
            case "moveFrom": inlines(in: element, change: Self.change(.moveFrom, element), link: link, into: &runs)
            case "moveTo": inlines(in: element, change: Self.change(.moveTo, element), link: link, into: &runs)
            case "hyperlink":
                let address = element.attr("id", namespaces: Self.relationshipNamespaces).flatMap { hyperlinks[$0] }
                inlines(in: element, change: change, link: address ?? link, into: &runs)
            case "smartTag", "customXml", "dir", "bdo": inlines(in: element, change: change, link: link, into: &runs)
            case "fldSimple":
                // Its instruction is an attribute and its runs are its result: the same marks as a field in runs.
                let shown = !inInstruction
                if shown { runs.append(Run(.fieldStart(element.attr("instr") ?? ""), change: change, link: link)) }
                inlines(in: element, change: change, link: link, into: &runs)
                if shown { runs.append(Run(.fieldEnd, change: change, link: link)) }
            case "sdt":
                if let content = element.w("sdtContent") { inlines(in: content, change: change, link: link, into: &runs) }
            case "commentRangeStart": if let id = element.attr("id") { runs.append(Run(.commentStart(id))) }
            case "commentRangeEnd": if let id = element.attr("id") { runs.append(Run(.commentEnd(id))) }
            case "bookmarkStart":
                if let id = element.attr("id"), let name = element.attr("name") {
                    runs.append(Run(.bookmarkStart(id: id, name: name)))
                }
            case "bookmarkEnd": if let id = element.attr("id") { runs.append(Run(.bookmarkEnd(id))) }
            default: break
            }
        }
    }

    mutating func run(_ element: XMLElement, change: Change?, link: String?, into runs: inout [Run]) {
        let properties = element.w("rPr").map(Self.runProperties) ?? RunProperties()
        var at = 0
        func add(_ kind: Run.Kind, isSymbol: Bool = false, isInsideAtom: Bool = false, own: RunProperties? = nil) {
            // Text in a field's instructions (between its start and its result) isn't shown.
            if inInstruction, kind != .noteMark { return }
            var made = Run(kind, properties: own?.over(properties) ?? properties, change: change, link: link)
            made.atom = at
            made.isSymbol = isSymbol
            made.isInsideAtom = isInsideAtom
            runs.append(made)
        }
        for child in Walk.contents(of: element) {
            at = atom
            atom += 1
            guard child.isWord else {
                if let symbol = child.extendedSymbol { add(.text(symbol), isSymbol: true, isInsideAtom: true) }
                else if child.localName == "AlternateContent" { add(.picture) }
                continue
            }
            switch child.localName {
            case "t", "delText": add(.text(XMLText.restore(child.stringValue ?? "")))
            case "tab", "ptab": add(.tab)
            case "br": add(child.attr("type") == "page" ? .pageBreak : .lineBreak)
            case "cr": add(.lineBreak)
            case "noBreakHyphen": add(.text("\u{2011}"))
            case "sym":
                if let code = child.attr("char").flatMap({ UInt32($0, radix: 16) }),
                   let scalar = UnicodeScalar(code < 0x100 ? code + 0xF000 : code) {
                    add(.text(Self.symbol(scalar, font: child.attr("font"))), isSymbol: true)
                }
            case "ruby":
                // Text with its reading written over it (furigana, say): the text, without the reading. It's one atom
                // whatever runs it's in, so it takes the formatting of the first. Deleted text is only for a deletion.
                let base = child.w("rubyBase").map { Walk.runs(in: $0) } ?? []
                let names: Set = change?.survivesAccepting == false ? ["t", "delText"] : ["t"]
                let pieces = base.flatMap(\.elements).filter { $0.isWord && names.contains($0.localName ?? "") }
                let text = XMLText.restore(pieces.compactMap(\.stringValue).joined())
                if !text.isEmpty {
                    add(.text(text), isInsideAtom: true, own: base.first?.w("rPr").map(Self.runProperties))
                }
            case "footnoteReference": if let id = child.attr("id") { add(.footnote(id)) }
            case "endnoteReference": if let id = child.attr("id") { add(.endnote(id)) }
            case "footnoteRef", "endnoteRef": add(.noteMark)
            case "drawing", "pict", "object": add(.picture)
            case "instrText":
                if let last = fields.indices.last, !fields[last].inResult {
                    fields[last].instruction += XMLText.restore(child.stringValue ?? "")
                }
            case "fldChar":
                switch child.attr("fldCharType") {
                case "begin": fields.append(OpenField())
                case "separate":
                    guard let last = fields.indices.last, !fields[last].inResult else { break }
                    fields[last].inResult = true
                    add(.fieldStart(fields[last].instruction))
                case "end":
                    guard let field = fields.popLast() else { break }
                    // A field with no result (an index entry, say) still marks where it was.
                    if !field.inResult { add(.fieldStart(field.instruction)) }
                    add(.fieldEnd)
                default: break
                }
            default: break
            }
        }
    }

    /// What an inserted symbol shows: the character its font has for a code of its own (F000 to F0FF), or `scalar` itself.
    static func symbol(_ scalar: UnicodeScalar, font: String?) -> String {
        let known = font?.lowercased() == "symbol" ? SymbolFont.character(scalar.value) : nil
        return known ?? Numbering.bullet(String(scalar))
    }

    static func change(_ kind: Change.Kind, _ element: XMLElement) -> Change {
        Change(kind, author: element.attr("author") ?? "Unknown", date: element.attr("date"))
    }

    mutating func table(_ element: XMLElement) -> Table {
        var table = Table()
        if let properties = element.w("tblPr") {
            table.style = properties.w("tblStyle")?.attr("val")
            table.borders = properties.w("tblBorders").flatMap(Self.borders)
            table.indent = properties.w("tblInd")?.int("w") ?? 0
        }
        table.grid = element.w("tblGrid")?.ws("gridCol").prefix(Self.maxColumns).map { max(0, $0.int("w") ?? 0) } ?? []
        for row in Walk.gather("tr", in: element) {
            var made = TableRow()
            made.skipped = min(max(0, row.w("trPr")?.w("gridBefore")?.int() ?? 0), Self.maxColumns)
            let cells = Walk.gather("tc", in: row)
            for cell in cells {
                var made_ = TableCell()
                if let properties = cell.w("tcPr") {
                    made_.span = min(max(1, properties.w("gridSpan")?.int() ?? 1), Self.maxColumns)
                    if let merge = properties.w("vMerge") {
                        made_.merge = merge.attr("val") == "restart" ? .starts : .continues
                    }
                    if let fill = properties.w("shd")?.attr("fill"), fill != "auto" { made_.shading = fill }
                }
                var unused: Page?
                made_.blocks = blocks(in: cell, page: &unused)
                made.cells.append(made_)
            }
            table.rows.append(made)
        }
        // A table with no grid (some generators leave it out) gets even columns, as many as its widest row (each
        // row counted no further than the most columns there can be, so a row of many wide cells can't overflow).
        let widest = table.rows.map { row in
            row.cells.reduce(row.skipped) { min($0 + $1.span, Self.maxColumns) }
        }.max() ?? 0
        if table.grid.count < widest { table.grid += Array(repeating: 0, count: widest - table.grid.count) }
        return table
    }

    /// Whether borders say there are lines (any edge drawn), or nil when they say nothing.
    static func borders(_ element: XMLElement) -> Bool? {
        let edges = element.elements.filter(\.isWord)
        guard !edges.isEmpty else { return nil }
        return edges.contains { !["nil", "none"].contains($0.attr("val") ?? "nil") }
    }

    // MARK: Formatting

    static func paragraphProperties(_ element: XMLElement) -> ParagraphProperties {
        var out = ParagraphProperties()
        if let value = element.w("jc")?.attr("val") {
            out.alignment = switch value {
            case "center": .center
            case "right", "end": .right
            case "both", "distribute", "lowKashida", "mediumKashida", "highKashida", "thaiDistribute": .justified
            default: .left
            }
        }
        if let indent = element.w("ind") {
            out.left = indent.int("left") ?? indent.int("start")
            out.right = indent.int("right") ?? indent.int("end")
            if let hanging = indent.int("hanging") { out.firstLine = -hanging }
            else if let first = indent.int("firstLine") { out.firstLine = first }
        }
        if let spacing = element.w("spacing") {
            out.before = spacing.int("before")
            out.after = spacing.int("after")
            if let line = spacing.int("line") {
                out.line = line
                out.lineRule = spacing.attr("lineRule") ?? "auto"
            }
        }
        if let numbering = element.w("numPr") {
            out.numbering = NumberingReference(id: numbering.w("numId")?.attr("val") ?? "0",
                                               level: numbering.w("ilvl")?.int() ?? 0)
        }
        if let tabs = element.w("tabs") {
            out.tabs = tabs.ws("tab").compactMap { tab in
                guard let position = tab.int("pos") else { return nil }
                let kind: TabStop.Kind = switch tab.attr("val") {
                case "center": .center
                case "right", "end": .right
                case "decimal": .decimal
                case "clear": .clear
                case "bar": .bar
                default: .left
                }
                return TabStop(kind, at: position)
            }
        }
        if let element = element.w("contextualSpacing") { out.contextualSpacing = on(element) }
        if let element = element.w("keepNext") { out.keepNext = on(element) }
        if let element = element.w("widowControl") { out.widowControl = on(element) }
        return out
    }

    static func runProperties(_ element: XMLElement) -> RunProperties {
        var out = RunProperties()
        out.style = element.w("rStyle")?.attr("val")
        out.bold = element.w("b").map(on)
        out.italic = element.w("i").map(on)
        out.underline = element.w("u").map { $0.attr("val") ?? "single" }
        out.strike = element.w("strike").map(on)
        out.doubleStrike = element.w("dstrike").map(on)
        out.verticalAlign = element.w("vertAlign")?.attr("val")
        out.size = element.w("sz")?.int()
        if let fonts = element.w("rFonts") {
            out.font = fonts.attr("ascii") ?? fonts.attr("hAnsi")
            if out.font == nil { out.themeFont = fonts.attr("asciiTheme") ?? fonts.attr("hAnsiTheme") }
        }
        out.color = element.w("color")?.attr("val")
        out.highlight = element.w("highlight")?.attr("val")
        if let fill = element.w("shd")?.attr("fill"), fill != "auto" { out.shading = fill }
        out.caps = element.w("caps").map(on)
        out.smallCaps = element.w("smallCaps").map(on)
        out.hidden = element.w("vanish").map(on)
        return out
    }

    /// An on/off property: there with no value, or "1", "true", "on", is on.
    static func on(_ element: XMLElement) -> Bool {
        !["0", "false", "off"].contains(element.attr("val") ?? "1")
    }

    // MARK: Styles, numbering, comments

    func readStyles(_ root: XMLElement) -> Styles {
        var styles = Styles()
        if let defaults = root.w("docDefaults") {
            if let run = defaults.w("rPrDefault")?.w("rPr") { styles.runDefaults = Self.runProperties(run) }
            if let paragraph = defaults.w("pPrDefault")?.w("pPr") {
                styles.paragraphDefaults = Self.paragraphProperties(paragraph)
            }
        }
        for element in root.ws("style") {
            guard let id = element.attr("styleId"), let kind = Style.Kind(rawValue: element.attr("type") ?? "paragraph")
            else { continue }
            var style = Style(id: id, kind: kind)
            style.name = element.w("name")?.attr("val")
            style.basedOn = element.w("basedOn")?.attr("val")
            style.isDefault = element.attr("default").map { ["1", "true", "on"].contains($0) } ?? false
            if let paragraph = element.w("pPr") { style.paragraph = Self.paragraphProperties(paragraph) }
            if let run = element.w("rPr") { style.run = Self.runProperties(run) }
            style.tableBorders = element.w("tblPr")?.w("tblBorders").flatMap(Self.borders)
            style.quick = element.w("qFormat").map(Self.on) ?? false
            style.hidden = element.w("semiHidden").map(Self.on) ?? false
            style.priority = element.w("uiPriority")?.int()
            styles.byID[id] = style
        }
        return styles
    }

    func readNumbering(_ root: XMLElement, styles: Styles) -> Numbering {
        var numbering = Numbering()
        var links: [String: String] = [:]
        for abstract in root.ws("abstractNum") {
            guard let id = abstract.attr("abstractNumId") else { continue }
            var levels: [Int: Numbering.Level] = [:]
            for element in abstract.ws("lvl") {
                guard let at = element.int("ilvl") else { continue }
                levels[at] = Self.level(element)
            }
            numbering.abstracts[id] = levels
            if let link = abstract.w("numStyleLink")?.attr("val") { links[id] = link }
        }
        for element in root.ws("num") {
            guard let id = element.attr("numId"), let abstract = element.w("abstractNumId")?.attr("val") else { continue }
            var instance = Numbering.Instance(abstract: abstract)
            for override in element.ws("lvlOverride") {
                guard let at = override.int("ilvl") else { continue }
                if let start = override.w("startOverride")?.int() { instance.starts[at] = min(max(0, start), 32767) }
                if let level = override.w("lvl") { instance.levels[at] = Self.level(level) }
            }
            numbering.instances[id] = instance
        }
        // A list that takes its levels from a numbering style: the levels of the list that style numbers with.
        for (abstract, style) in links {
            guard let reference = styles.paragraph(style).numbering ?? styles.byID[style]?.paragraph.numbering,
                  let target = numbering.instances[reference.id]?.abstract,
                  let levels = numbering.abstracts[target] else { continue }
            if numbering.abstracts[abstract]?.isEmpty ?? true { numbering.abstracts[abstract] = levels }
        }
        return numbering
    }

    static func level(_ element: XMLElement) -> Numbering.Level {
        var level = Numbering.Level()
        // Word takes 0 to 32,767; a letter format writes a number past 26 as a letter repeated (AA…), so a start
        // in the billions would make every label as long.
        level.start = min(max(0, element.w("start")?.int() ?? 1), 32767)
        level.format = element.w("numFmt")?.attr("val") ?? "decimal"
        level.text = element.w("lvlText")?.attr("val") ?? ""
        level.suffix = element.w("suff")?.attr("val") ?? "tab"
        level.restartAfter = element.w("lvlRestart")?.int()
        level.legal = element.w("isLgl").map(on) ?? false
        if let paragraph = element.w("pPr") { level.paragraph = paragraphProperties(paragraph) }
        if let run = element.w("rPr") { level.run = runProperties(run) }
        return level
    }

    func readComments(_ root: XMLElement, extended: XMLElement?) -> [Comment] {
        var comments: [Comment] = []
        for element in root.ws("comment") {
            guard let id = element.attr("id") else { continue }
            let paragraphs = element.elements.filter { $0.isWord && $0.localName == "p" }
            let text = paragraphs.map { paragraph in
                XMLText.restore(paragraph.descendants("t").filter(\.isWord).compactMap(\.stringValue).joined())
            }.joined(separator: "\n")
            var comment = Comment(id: id, author: element.attr("author") ?? "Unknown",
                                  text: text.trimmingCharacters(in: .whitespacesAndNewlines))
            comment.initials = element.attr("initials")
            comment.date = element.attr("date")
            comment.paragraphID = paragraphs.last?.attribute(forLocalName: "paraId", uri: Self.w14)?.stringValue
            comments.append(comment)
        }
        guard let extended else { return comments }
        var byParagraph: [String: Int] = [:]
        for (at, comment) in comments.enumerated() {
            if let paragraph = comment.paragraphID { byParagraph[paragraph] = at }
        }
        for element in extended.elements where element.localName == "commentEx" {
            guard let paragraph = element.attribute(forLocalName: "paraId", uri: Self.w15)?.stringValue,
                  let at = byParagraph[paragraph] else { continue }
            if let parent = element.attribute(forLocalName: "paraIdParent", uri: Self.w15)?.stringValue,
               let parentAt = byParagraph[parent] {
                comments[at].parent = comments[parentAt].id
            }
            comments[at].done = ["1", "true"].contains(element.attribute(forLocalName: "done", uri: Self.w15)?.stringValue ?? "")
        }
        return comments
    }
}

// MARK: XML

extension XMLElement {
    var elements: [XMLElement] { children?.compactMap { $0 as? XMLElement } ?? [] }

    var isWord: Bool { uri.map(DocxReader.wordNamespaces.contains) ?? false }

    /// The first child in Word's namespace with this name.
    func w(_ name: String) -> XMLElement? {
        children?.first { ($0 as? XMLElement)?.isWord == true && $0.localName == name } as? XMLElement
    }

    func ws(_ name: String) -> [XMLElement] {
        elements.filter { $0.isWord && $0.localName == name }
    }

    /// Every element below with this name, in any namespace.
    func descendants(_ name: String) -> [XMLElement] {
        var out: [XMLElement] = []
        for child in elements {
            if child.localName == name { out.append(child) }
            out += child.descendants(name)
        }
        return out
    }

    /// What a symbol written the newer way shows (w16se:symEx, whose code can be past FFFF: an emoji's), or nil when this
    /// isn't one. Word puts it in alternate content, with the character as text for readers that don't know it. Its code
    /// is a character's (00A9 is ©), unless it's one of a symbol font's own.
    var extendedSymbol: String? {
        if localName == "AlternateContent" {
            guard let choice = elements.first(where: { $0.localName == "Choice" }), choice.elements.count == 1,
                  choice.elements[0].localName == "symEx" else { return nil }
            return choice.elements[0].extendedSymbol
        }
        guard localName == "symEx", uri == DocxReader.w16se,
              let code = attr("char", namespaces: [DocxReader.w16se]).flatMap({ UInt32($0, radix: 16) }), code >= 0x20,
              let scalar = UnicodeScalar(code) else { return nil }
        return DocxReader.symbol(scalar, font: attr("font", namespaces: [DocxReader.w16se]))
    }

    /// A Word attribute (w:val, …), or one with no namespace by that name.
    func attr(_ name: String, namespaces: [String]? = nil) -> String? {
        for namespace in namespaces ?? Array(DocxReader.wordNamespaces) {
            if let value = attribute(forLocalName: name, uri: namespace)?.stringValue { return value }
        }
        return attribute(forName: name)?.stringValue
    }

    /// An attribute as a whole number, or nil when it isn't one or is beyond `XMLElement.largestInt` either way (no
    /// length, size or count in a real document comes near it; one that does would overflow what's worked out from it).
    func int(_ name: String = "val") -> Int? {
        guard let text = attr(name) else { return nil }
        if let value = Int(text) { return abs(value) <= Self.largestInt ? value : nil }
        // Lengths may come with units in strict files ("12pt", "1in"); take the number in twips.
        let number = text.prefix { $0.isNumber || $0 == "-" || $0 == "." }
        guard let value = Double(number) else { return nil }
        let twips: Double = switch text.dropFirst(number.count) {
        case "pt": value * 20
        case "in": value * 1440
        case "cm": value * 567
        case "mm": value * 56.7
        default: value
        }
        guard twips.isFinite, abs(twips) <= Double(Self.largestInt) else { return nil }
        return Int(twips)
    }

    /// The largest number taken from an attribute: 2³¹ − 1, as Word's own fields hold.
    static let largestInt = Int(Int32.max)
}
