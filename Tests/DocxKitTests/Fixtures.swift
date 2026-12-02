import Foundation
@testable import DocxKit

/// Word documents made for the tests: the parts a .docx has, written as Word writes them, round a body given.
enum Made {
    static let ns = """
        xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
        xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml" \
        xmlns:w15="http://schemas.microsoft.com/office/word/2012/wordml"
        """

    static func docx(body: String, styles: String? = nil, numbering: String? = nil, footnotes: String? = nil,
                     comments: String? = nil, commentsExtended: String? = nil, settings: String? = nil,
                     links: [String: String] = [:]) -> Data {
        var parts: [(String, String, String)] = []   // part, relationship type, XML
        func add(_ name: String, _ type: String, _ root: String, _ inner: String?) {
            guard let inner else { return }
            parts.append((name, type, "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<w:\(root) \(ns)>\(inner)</w:\(root)>"))
        }
        let base = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
        add("styles.xml", base + "styles", "styles", styles)
        add("numbering.xml", base + "numbering", "numbering", numbering)
        add("footnotes.xml", base + "footnotes", "footnotes", footnotes)
        add("comments.xml", base + "comments", "comments", comments)
        add("commentsExtended.xml", "http://schemas.microsoft.com/office/2011/relationships/commentsExtended",
            "commentsEx", commentsExtended)
        add("settings.xml", base + "settings", "settings", settings)
        var relationships = parts.enumerated().map { at, part in
            "<Relationship Id=\"rId\(at + 1)\" Type=\"\(part.1)\" Target=\"\(part.0)\"/>"
        }
        for (id, target) in links {
            relationships.append("<Relationship Id=\"\(id)\" Type=\"\(base)hyperlink\" Target=\"\(target)\" TargetMode=\"External\"/>")
        }
        let document = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<w:document \(ns)><w:body>\(body)</w:body></w:document>"
        var members: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data("<?xml version=\"1.0\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"xml\" ContentType=\"application/xml\"/></Types>".utf8)),
            ("_rels/.rels", Data("<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"\(base)officeDocument\" Target=\"word/document.xml\"/></Relationships>".utf8)),
            ("word/document.xml", Data(document.utf8)),
            ("word/_rels/document.xml.rels", Data("<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(relationships.joined())</Relationships>".utf8)),
        ]
        for part in parts { members.append(("word/" + part.0, Data(part.2.utf8))) }
        return ZipFile.make(members)
    }

    static func read(_ data: Data) throws -> DocxDocument {
        try DocxReader.read(ZipFile(data: data))
    }

    static func p(_ text: String, style: String? = nil, numbering: (String, Int)? = nil) -> String {
        var properties = ""
        if let style { properties += "<w:pStyle w:val=\"\(style)\"/>" }
        if let (id, level) = numbering {
            properties += "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(id)\"/></w:numPr>"
        }
        return "<w:p>\(properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>")<w:r><w:t xml:space=\"preserve\">\(text)</w:t></w:r></w:p>"
    }

    /// Real Word files kept with the tests, for reading and round trips: `Sample.docx` was written by macOS's own
    /// converter (`textutil`) from a short HTML page.
    static var realFiles: [URL] {
        let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        return ["Sample.docx"].map { here.appendingPathComponent($0) }
    }

    static func paragraphs(_ blocks: [Block]) -> [Paragraph] {
        blocks.flatMap { block -> [Paragraph] in
            switch block {
            case .paragraph(let paragraph): [paragraph]
            case .table(let table): table.rows.flatMap { $0.cells.flatMap { paragraphs($0.blocks) } }
            }
        }
    }
}
