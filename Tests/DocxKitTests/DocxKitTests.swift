#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Testing
@testable import DocxKit

@Suite struct ZipTests {
    @Test func madeZipReadsBack() throws {
        let long = Data(String(repeating: "Garden report ", count: 400).utf8)
        let data = ZipFile.make([("a.xml", Data("<a/>".utf8)), ("word/long.xml", long), ("ü/naïve.xml", long)])
        let zip = try ZipFile(data: data)
        #expect(zip.members.map(\.name) == ["a.xml", "word/long.xml", "ü/naïve.xml"])
        #expect(try zip.read("a.xml") == Data("<a/>".utf8))
        #expect(try zip.read("word/long.xml") == long)
        #expect(try zip.read("ü/naïve.xml") == long)
        #expect(try zip.read("missing") == nil)
        // Packed: the repeated text is deflated, not stored.
        #expect(data.count < long.count)
    }

    @Test func rewrittenWithNothingChangedIsTheSameFile() throws {
        let data = ZipFile.make([("a.xml", Data("<a/>".utf8)), ("b.xml", Data(String(repeating: "b", count: 999).utf8))])
        #expect(try ZipFile(data: data).rewritten(replacing: []) == data)
    }

    @Test func replacingOnePartLeavesTheOthersPackedAsTheyWere() throws {
        let data = ZipFile.make([("a.xml", Data("<a/>".utf8)), ("b.xml", Data(String(repeating: "b", count: 999).utf8)),
                                 ("c.xml", Data("<c/>".utf8))])
        let zip = try ZipFile(data: data)
        let again = try ZipFile(data: zip.rewritten(replacing: [("b.xml", Data("<b/>".utf8)), ("d.xml", Data("<d/>".utf8))]))
        #expect(again.members.map(\.name) == ["a.xml", "b.xml", "c.xml", "d.xml"])
        #expect(try again.read("b.xml") == Data("<b/>".utf8))
        #expect(try again.read("d.xml") == Data("<d/>".utf8))
        for name in ["a.xml", "c.xml"] {
            let before = zip.members.first { $0.name == name }!, after = again.members.first { $0.name == name }!
            #expect(zip.data[before.localRange] == again.data[after.localRange])
        }
    }

    @Test func namesThatLeaveThePackageAreRefused() throws {
        for name in ["../evil.xml", "/etc/evil", "word/../../evil", "a\\b"] {
            #expect(throws: ZipFile.Failure.badName(name)) { try ZipFile(data: ZipFile.make([(name, Data("x".utf8))])) }
        }
        #expect(throws: ZipFile.Failure.badName("a.xml")) {
            try ZipFile(data: ZipFile.make([("a.xml", Data("x".utf8)), ("a.xml", Data("y".utf8))]))
        }
        #expect(throws: ZipFile.Failure.notZip) { try ZipFile(data: Data("not a zip at all, just words".utf8)) }
    }

    @Test func aMemberClaimingToBeHugeIsNotUnpacked() throws {
        var data = ZipFile.make([("bomb.xml", Data(String(repeating: "0", count: 5000).utf8))])
        // The central directory's "unpacked size" made 1 GB.
        let central = data.range(of: Data([0x50, 0x4B, 0x01, 0x02]))!.lowerBound
        data.replaceSubrange(central + 24 ..< central + 28, with: [0x00, 0x00, 0x00, 0x40])
        let zip = try ZipFile(data: data)
        #expect(throws: ZipFile.Failure.tooBig) { try zip.read("bomb.xml") }
    }

    @Test func aDamagedMemberIsCaughtByItsChecksum() throws {
        var data = ZipFile.make([("a.xml", Data("<stored/>".utf8))])
        let at = data.range(of: Data("<stored/>".utf8))!.lowerBound
        data[at + 1] = UInt8(ascii: "S")
        #expect(throws: ZipFile.Failure.corrupt) { try ZipFile(data: data).read("a.xml") }
    }

    /// The heart of saving in place: every real Word file here comes back from a rewrite member for member, byte for
    /// byte, and reads the same.
    @Test func realWordFilesRoundTrip() throws {
        for url in Made.realFiles {
            let zip = try ZipFile(url: url)
            let again = try ZipFile(data: zip.rewritten(replacing: []))
            #expect(again.members.map(\.name) == zip.members.map(\.name), "\(url.lastPathComponent)")
            for (before, after) in zip.zip(again.members) {
                #expect(zip.data[before.localRange] == again.data[after.localRange], "\(before.name)")
                #expect(try zip.read(before.name) == again.read(after.name))
            }
        }
    }
}

private extension ZipFile {
    func zip(_ others: [Member]) -> Zip2Sequence<[Member], [Member]> { Swift.zip(members, others) }
}

@Suite struct ReaderTests {
    @Test func realWordFilesRead() throws {
        let sample = try DocxReader.read(Made.realFiles[0])
        let text = Made.paragraphs(sample.body).map(\.text)
        #expect(text.first == "Annual Garden Report")
        // textutil writes a list's bullet as text, and a table as plain paragraphs.
        #expect(text.contains("\t•\tTomatoes did well."))
        #expect(text.contains("Potatoes"))
        #expect(text.contains("Next year: more shade for the lettuces."))
        let runs = Made.paragraphs(sample.body).flatMap(\.runs)
        #expect(runs.contains { $0.kind == .text("good") && $0.properties.bold == true })
    }

    @Test func stylesInheritAndDirectFormattingWins() throws {
        let styles = """
            <w:docDefaults><w:rPrDefault><w:rPr><w:sz w:val="22"/></w:rPr></w:rPrDefault>\
            <w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="259" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>\
            <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/>\
            <w:rPr><w:rFonts w:ascii="Times New Roman" w:hAnsi="Times New Roman"/><w:sz w:val="24"/></w:rPr></w:style>\
            <w:style w:type="paragraph" w:styleId="Heading1"><w:basedOn w:val="Normal"/><w:pPr><w:keepNext/>\
            <w:spacing w:before="240"/></w:pPr><w:rPr><w:b/><w:sz w:val="32"/></w:rPr></w:style>\
            <w:style w:type="character" w:styleId="Emphasis"><w:rPr><w:i/></w:rPr></w:style>
            """
        let body = """
            <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Title</w:t></w:r></w:p>\
            <w:p><w:r><w:rPr><w:rStyle w:val="Emphasis"/><w:b w:val="0"/></w:rPr><w:t>words</w:t></w:r></w:p>
            """
        let document = try Made.read(Made.docx(body: body, styles: styles))
        let heading = document.styles.paragraph("Heading1")
        #expect(heading.before == 240)
        #expect(heading.after == 160)                   // from the defaults
        #expect(heading.keepNext == true)
        let headingRun = document.styles.run(paragraphStyle: "Heading1", runStyle: nil)
        #expect(headingRun.size == 32 && headingRun.bold == true && headingRun.font == "Times New Roman")
        #expect(document.styles.defaultParagraph == "Normal")
        let second = Made.paragraphs(document.body)[1].runs[0]
        let effective = second.properties.over(document.styles.run(paragraphStyle: nil, runStyle: second.properties.style))
        #expect(effective.italic == true && effective.bold == false && effective.size == 24)
    }

    @Test func fieldsShowTheirResultsAndHyperlinksTheirAddress() throws {
        let body = """
            <w:p><w:r><w:t xml:space="preserve">See </w:t></w:r><w:r><w:fldChar w:fldCharType="begin"/></w:r>\
            <w:r><w:instrText> REF _Ref1 \\h </w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r>\
            <w:r><w:t>paragraph 12</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r>\
            <w:r><w:t xml:space="preserve"> and </w:t></w:r><w:hyperlink r:id="rId9"><w:r><w:t>the Act</w:t></w:r></w:hyperlink></w:p>
            """
        let document = try Made.read(Made.docx(body: body, links: ["rId9": "https://www.legislation.gov.uk/"]))
        let paragraph = Made.paragraphs(document.body)[0]
        #expect(paragraph.text == "See paragraph 12 and the Act")
        #expect(paragraph.runs.last?.link == "https://www.legislation.gov.uk/")
    }

    @Test @MainActor func tablesKeepTheirGridSpansAndMerges() throws {
        let body = """
            <w:tbl><w:tblPr><w:tblStyle w:val="TableGrid"/><w:tblBorders><w:top w:val="single"/></w:tblBorders></w:tblPr>\
            <w:tblGrid><w:gridCol w:w="2000"/><w:gridCol w:w="3000"/><w:gridCol w:w="4000"/></w:tblGrid>\
            <w:tr><w:tc><w:tcPr><w:vMerge w:val="restart"/></w:tcPr>\(Made.p("A"))</w:tc>\
            <w:tc><w:tcPr><w:gridSpan w:val="2"/><w:shd w:fill="D9D9D9"/></w:tcPr>\(Made.p("B"))</w:tc></w:tr>\
            <w:tr><w:tc><w:tcPr><w:vMerge/></w:tcPr><w:p/></w:tc><w:tc>\(Made.p("C"))</w:tc><w:tc>\(Made.p("D"))</w:tc></w:tr>\
            </w:tbl><w:p/>
            """
        let document = try Made.read(Made.docx(body: body))
        guard case .table(let table) = document.body[0] else { Issue.record("no table"); return }
        #expect(table.grid == [2000, 3000, 4000])
        #expect(table.borders == true)
        #expect(table.rows[0].cells.map(\.span) == [1, 2])
        #expect(table.rows[0].cells[0].merge == .starts && table.rows[1].cells[0].merge == .continues)
        #expect(table.rows[0].cells[1].shading == "D9D9D9")
        #if canImport(AppKit)
        let layout = DocxLayout(document)
        #expect(layout.text.string.contains("A\nB\n"))
        let style = layout.text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        let block = style?.textBlocks.first as? NSTextTableBlock
        #expect(block?.rowSpan == 2)
        #endif
    }

    @Test @MainActor func commentsThreadAndResolve() throws {
        let comments = """
            <w:comment w:id="1" w:author="Philip Cerles" w:initials="PC" w:date="2026-11-17T09:13:00Z">\
            <w:p w14:paraId="0A000001"><w:r><w:t>Can you explain each section?</w:t></w:r></w:p></w:comment>\
            <w:comment w:id="2" w:author="Alice" w:date="2026-11-17T09:14:00Z">\
            <w:p w14:paraId="0A000002"><w:r><w:t>Yes:</w:t></w:r></w:p>\
            <w:p w14:paraId="0A000003"><w:r><w:t>(a) is the first sale.</w:t></w:r></w:p></w:comment>
            """
        let extended = """
            <w15:commentEx w15:paraId="0A000001" w15:done="1"/><w15:commentEx w15:paraId="0A000003" w15:paraIdParent="0A000001" w15:done="0"/>
            """
        let body = """
            <w:p><w:commentRangeStart w:id="1"/><w:r><w:t>Closing; Delivery.</w:t></w:r><w:commentRangeEnd w:id="1"/>\
            <w:r><w:commentReference w:id="1"/></w:r><w:r><w:t xml:space="preserve"> After.</w:t></w:r></w:p>
            """
        let document = try Made.read(Made.docx(body: body, comments: comments, commentsExtended: extended))
        #expect(document.comments.count == 2)
        #expect(document.comments[0].done)
        #expect(document.comments[1].parent == "1")
        #expect(document.comments[1].text == "Yes:\n(a) is the first sale.")
        #expect(document.comments[1].paragraphID == "0A000003")
        #if canImport(AppKit)
        let layout = DocxLayout(document)
        let range = try #require(layout.commentRanges["1"])
        #expect((layout.text.string as NSString).substring(with: range) == "Closing; Delivery.")
        #expect(layout.text.attribute(DocxLayout.commentKey, at: range.location, effectiveRange: nil) as? [String] == ["1"])
        #expect(layout.text.attribute(DocxLayout.commentKey, at: range.upperBound + 2, effectiveRange: nil) == nil)
        #endif
    }

    /// Tables nested thousands deep (a fuzzed file of Apache POI's nests 5,000) once overflowed the stack of any
    /// thread but the main one, a test's included: such a part is now refused before it's parsed.
    @Test func aPartNestedThousandsDeepIsRefused() throws {
        var body = ""
        for level in 0..<3000 { body += "<w:tbl><w:tr><w:tc>" + Made.p("Level \(level)") }
        for _ in 0..<3000 { body += "<w:p/></w:tc></w:tr></w:tbl>" }
        #expect(throws: DocxError.unreadable("its parts are nested far deeper than any document's")) {
            try Made.read(Made.docx(body: body))
        }
    }

    /// Past 32 tables deep, a table's paragraphs are read as its cell's, without recursion, in the same order and
    /// with the same ordinals as Walk gives.
    @Test @MainActor func tablesNestedDeepAreReadAsParagraphs() throws {
        let depth = 100
        var body = ""
        for level in 0..<depth { body += "<w:tbl><w:tr><w:tc>" + Made.p("Level \(level)") }
        for _ in 0..<depth { body += "<w:p/></w:tc></w:tr></w:tbl>" }
        let document = try Made.read(Made.docx(body: body))
        let paragraphs = Made.paragraphs(document.body).filter { !$0.text.isEmpty }
        #expect(paragraphs.map(\.text) == (0..<depth).map { "Level \($0)" })
        let all = Made.paragraphs(document.body)
        #expect(all.compactMap(\.ordinal) == Array(0..<all.count))
        let root = try DocxReader.xml(Data("<w:document \(Made.ns)><w:body>\(body)</w:body></w:document>".utf8))
        #expect(Walk.paragraphs(in: try #require(root.w("body"))).count == all.count)
        #if canImport(AppKit)
        #expect(DocxLayout(document).text.length > 0)
        #endif
    }

    @Test func nestingIsCountedFromTheTags() {
        #expect(DocxReader.nesting(of: Data(#"<a><b x="1>2"><c/><!-- <d> --></b><?pi?></a>"#.utf8)) == 2)
    }

    @Test func aDoctypeIsRefused() throws {
        let data = ZipFile.make([
            ("_rels/.rels", Data("<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>".utf8)),
            ("word/document.xml", Data("<?xml version=\"1.0\"?><!DOCTYPE d [<!ENTITY x SYSTEM \"file:///etc/passwd\">]><w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body><w:p><w:r><w:t>&x;</w:t></w:r></w:p></w:body></w:document>".utf8)),
        ])
        #expect(throws: DocxError.self) { try Made.read(data) }
    }

    @Test func aZipWithNoDocumentIsNotWord() throws {
        #expect(throws: DocxError.unreadable("it has no document inside")) {
            try Made.read(ZipFile.make([("hello.txt", Data("hi".utf8))]))
        }
    }

    @Test @MainActor func pageSizeAndMarginsComeFromTheSection() throws {
        let body = Made.p("x") + "<w:sectPr><w:pgSz w:w=\"12240\" w:h=\"15840\"/><w:pgMar w:top=\"1440\" w:right=\"1800\" w:bottom=\"1440\" w:left=\"1800\"/></w:sectPr>"
        let document = try Made.read(Made.docx(body: body))
        #expect(document.page == Page(width: 12240, height: 15840, top: 1440, bottom: 1440, left: 1800, right: 1800))
        #if canImport(AppKit)
        #expect(DocxLayout.textWidth(document.page) == 432)
        #endif
    }
}

@Suite struct NumberingTests {
    static let definitions = """
        <w:abstractNum w:abstractNumId="0">\
        <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/>\
        <w:pPr><w:ind w:left="720" w:hanging="720"/></w:pPr></w:lvl>\
        <w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1.%2"/></w:lvl>\
        <w:lvl w:ilvl="2"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="(%3)"/></w:lvl>\
        <w:lvl w:ilvl="3"><w:start w:val="1"/><w:numFmt w:val="lowerRoman"/><w:lvlText w:val="(%4)"/></w:lvl>\
        </w:abstractNum>\
        <w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/><w:lvlText w:val="\u{F0B7}"/>\
        <w:rPr><w:rFonts w:ascii="Symbol" w:hAnsi="Symbol"/></w:rPr></w:lvl></w:abstractNum>\
        <w:abstractNum w:abstractNumId="2"><w:lvl w:ilvl="0"><w:numFmt w:val="upperRoman"/><w:lvlText w:val="%1"/></w:lvl>\
        <w:lvl w:ilvl="1"><w:isLgl/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1.%2"/></w:lvl></w:abstractNum>\
        <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>\
        <w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>\
        <w:num w:numId="3"><w:abstractNumId w:val="0"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="5"/></w:lvlOverride></w:num>\
        <w:num w:numId="4"><w:abstractNumId w:val="2"/></w:num>
        """

    @Test @MainActor func labelsCountAsWordCounts() throws {
        let body = [Made.p("Intro", numbering: ("1", 0)), Made.p("Sub", numbering: ("1", 1)),
                    Made.p("Item", numbering: ("1", 2)), Made.p("Item", numbering: ("1", 2)),
                    Made.p("Deeper", numbering: ("1", 3)), Made.p("Item", numbering: ("1", 2)),
                    Made.p("Next", numbering: ("1", 0)), Made.p("Sub", numbering: ("1", 1)),
                    Made.p("Bullet", numbering: ("2", 0)), Made.p("Restarted", numbering: ("3", 0)),
                    Made.p("Legal", numbering: ("4", 0)), Made.p("Legal", numbering: ("4", 1)),
                    Made.p("None", numbering: ("0", 0))].joined()
        let document = try Made.read(Made.docx(body: body, numbering: Self.definitions))
        var counter = NumberingCounter(document.numbering)
        let labels = Made.paragraphs(document.body).compactMap { $0.properties.numbering.flatMap { counter.next($0)?.label } }
        #expect(labels == ["1.", "1.1", "(a)", "(b)", "(i)", "(c)", "2.", "2.1", "•", "5.", "I", "1.1"])
        #if canImport(AppKit)
        let lines = DocxLayout(document).text.string.split(separator: "\n").map(String.init)
        #expect(lines == ["1.\tIntro", "1.1\tSub", "(a)\tItem", "(b)\tItem", "(i)\tDeeper", "(c)\tItem",
                          "2.\tNext", "2.1\tSub", "•\tBullet", "5.\tRestarted", "I\tLegal", "1.1\tLegal", "None"])
        #endif
    }

    /// Lists made from one definition count on together even when one gives a level its own look; only a
    /// startOverride starts one again (Apache POI's NumberingWOverrides.docx, whose texts are the numbers Word shows).
    @Test func aFormatOverrideCountsOnWithItsDefinition() throws {
        let definitions = """
            <w:abstractNum w:abstractNumId="9"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/>\
            <w:lvlText w:val="%1"/></w:lvl></w:abstractNum>\
            <w:num w:numId="19"><w:abstractNumId w:val="9"/></w:num>\
            <w:num w:numId="22"><w:abstractNumId w:val="9"/><w:lvlOverride w:ilvl="0"><w:lvl w:ilvl="0">\
            <w:start w:val="1"/><w:numFmt w:val="upperLetter"/><w:lvlText w:val="%1"/></w:lvl></w:lvlOverride></w:num>\
            <w:num w:numId="23"><w:abstractNumId w:val="9"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="7"/>\
            </w:lvlOverride></w:num>
            """
        let body = [Made.p("one", numbering: ("19", 0)), Made.p("two", numbering: ("22", 0)),
                    Made.p("three", numbering: ("22", 0)), Made.p("four", numbering: ("19", 0)),
                    Made.p("seven", numbering: ("23", 0))].joined()
        let document = try Made.read(Made.docx(body: body, numbering: definitions))
        var counter = NumberingCounter(document.numbering)
        let labels = Made.paragraphs(document.body).compactMap { $0.properties.numbering.flatMap { counter.next($0)?.label } }
        #expect(labels == ["1", "B", "C", "4", "7"])
    }

    #if canImport(AppKit)
    @Test @MainActor func hangingNumbersTabToTheText() throws {
        let document = try Made.read(Made.docx(body: Made.p("Intro", numbering: ("1", 0)), numbering: Self.definitions))
        let style = try #require(DocxLayout(document).text.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
            as? NSParagraphStyle)
        #expect(style.headIndent == 36 && style.firstLineHeadIndent == 0)
        #expect(style.tabStops.first?.location == 36)
    }
    #endif

    @Test func formats() {
        #expect(Numbering.format(4, "upperRoman") == "IV")
        #expect(Numbering.format(1999, "lowerRoman") == "mcmxcix")
        #expect(Numbering.format(27, "lowerLetter") == "aa")
        #expect(Numbering.format(28, "upperLetter") == "BB")
        #expect(Numbering.format(3, "decimalZero") == "03")
        #expect(Numbering.format(12, "ordinal") == "12th")
        #expect(Numbering.format(22, "ordinal") == "22nd")
    }
}

#if canImport(AppKit)
@Suite @MainActor struct LayoutTests {
    static let body = """
        <w:p><w:r><w:t xml:space="preserve">The shares [up to </w:t></w:r>\
        <w:del w:id="1" w:author="Alice" w:date="2026-11-17T09:13:00Z"><w:r><w:delText>______</w:delText></w:r></w:del>\
        <w:ins w:id="2" w:author="Alice" w:date="2026-11-17T09:13:00Z"><w:r><w:t>50000</w:t></w:r></w:ins>\
        <w:r><w:t xml:space="preserve"> additional</w:t></w:r><w:ins w:id="3" w:author="Philip"><w:r><w:t>!</w:t></w:r></w:ins>\
        <w:r><w:rPr><w:vanish/></w:rPr><w:t>hidden</w:t></w:r><w:r><w:footnoteReference w:id="2"/></w:r></w:p>
        """
    static let footnotes = """
        <w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>\
        <w:footnote w:id="2"><w:p><w:r><w:footnoteRef/></w:r><w:r><w:t>New October 2025.</w:t></w:r></w:p></w:footnote>
        """

    @Test func markupModesShowChangesAsWordDoes() throws {
        let document = try Made.read(Made.docx(body: Self.body, footnotes: Self.footnotes))
        let all = DocxLayout(document, markup: .all)
        #expect(all.text.string.hasPrefix("The shares [up to ______50000 additional!1\n"))
        #expect(all.changeCount == 3)
        #expect(all.authors == ["Alice", "Philip"])
        let deleted = (all.text.string as NSString).range(of: "______")
        #expect(all.text.attribute(.strikethroughStyle, at: deleted.location, effectiveRange: nil) as? Int == 1)
        #expect(all.text.attribute(DocxLayout.changeKey, at: deleted.location, effectiveRange: nil) as? String == "Alice")
        #expect(DocxLayout(document, markup: .accepted).text.string.hasPrefix("The shares [up to 50000 additional!1\n"))
        #expect(DocxLayout(document, markup: .original).text.string.hasPrefix("The shares [up to ______ additional1\n"))
        #expect(DocxLayout(document, markup: .accepted).changeCount == 0)
    }

    @Test func footnotesFollowTheBodyNumberedInOrder() throws {
        let document = try Made.read(Made.docx(body: Self.body, footnotes: Self.footnotes))
        let text = DocxLayout(document).text.string
        #expect(text.hasSuffix("1 New October 2025.\n"))
        #expect(!text.contains("hidden"))
    }

    @Test func fontsFallBackToOnesThisMacHas() {
        let font = DocxLayout.Builder.font(family: "Calibri", bold: true, italic: false, size: 11)
        #expect(font.pointSize == 11)
        #expect(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
        let missing = DocxLayout.Builder.font(family: "No Such Font Anywhere", bold: false, italic: true, size: 12)
        #expect(missing.familyName == "Times New Roman")
    }

    @Test func realWordFilesLayOut() throws {
        for url in Made.realFiles {
            let layout = DocxLayout(try DocxReader.read(url))
            #expect(layout.text.length > 0, "\(url.lastPathComponent)")
        }
    }
}

@Suite @MainActor struct NotesApartTests {
    @Test func theBodyAndEachNoteAreToHandSeparately() throws {
        let document = try Made.read(Made.docx(body: LayoutTests.body, footnotes: LayoutTests.footnotes))
        let layout = DocxLayout(document)
        #expect((layout.text.string as NSString).substring(to: layout.bodyLength).hasSuffix("additional!1\n"))
        #expect(layout.notes["f2"]?.string == "1 New October 2025.\n")
    }
}
#endif
