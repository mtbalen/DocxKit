#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Testing
@testable import DocxKit

/// A numbered clause with a tracked change to its mark: deleted (`del`), inserted (`ins`), or none; its runs deleted
/// too when `deleted`.
private func clause(_ text: String, mark: String? = nil, deleted: Bool = false) -> String {
    let change = mark.map { "<w:rPr><w:\($0) w:id=\"9\" w:author=\"Alice\" w:date=\"2026-11-17T09:13:00Z\"/></w:rPr>" } ?? ""
    let run = deleted
        ? "<w:del w:id=\"8\" w:author=\"Alice\"><w:r><w:delText>\(text)</w:delText></w:r></w:del>"
        : "<w:r><w:t>\(text)</w:t></w:r>"
    return "<w:p><w:pPr><w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"1\"/></w:numPr>\(change)</w:pPr>\(run)</w:p>"
}

#if canImport(AppKit)
@MainActor private func lines(_ document: DocxDocument, _ markup: MarkupMode) -> [String] {
    DocxLayout(document, markup: markup).text.string.split(separator: "\n", omittingEmptySubsequences: false)
        .dropLast().map(String.init)
}
#endif

@Suite struct TrackedParagraphMarkTests {
    /// The commonest case in a contract: a clause deleted whole, its mark with it. Word's No Markup shows it gone and
    /// numbers the clauses after it one lower.
    @Test @MainActor func aClauseDeletedWholeIsGoneAndTheNextAreNumberedOn() throws {
        let body = clause("One") + clause("Two", mark: "del", deleted: true) + clause("Three") + clause("Four")
        let document = try Made.read(Made.docx(body: body, numbering: NumberingTests.definitions))
        #if canImport(AppKit)
        #expect(lines(document, .accepted) == ["1.\tOne", "2.\tThree", "3.\tFour"])
        #expect(lines(document, .all) == ["1.\tOne", "2.\tTwo", "3.\tThree", "4.\tFour"])
        #expect(lines(document, .original) == ["1.\tOne", "2.\tTwo", "3.\tThree", "4.\tFour"])
        #endif
        let joined = Made.paragraphs(document.body.joined(.accepted))
        #expect(joined.map(\.ordinal) == [0, 2, 3])
    }

    /// A mark deleted alone joins its paragraph's text to the next's, which keeps its own number and formatting.
    @Test @MainActor func aDeletedMarkJoinsTwoClauses() throws {
        let body = clause("Alpha ", mark: "del") + clause("beta.") + clause("Gamma.")
        let document = try Made.read(Made.docx(body: body, numbering: NumberingTests.definitions))
        #expect(Made.paragraphs(document.body.joined(.accepted)).map(\.text) == ["Alpha beta.", "Gamma."])
        #if canImport(AppKit)
        #expect(lines(document, .accepted) == ["1.\tAlpha beta.", "2.\tGamma."])
        #expect(lines(document, .all) == ["1.\tAlpha ", "2.\tbeta.", "3.\tGamma."])
        #endif
    }

    /// An inserted mark split one paragraph in two: before the change (Original) it's one again.
    @Test @MainActor func anInsertedMarkIsJoinedInTheOriginal() throws {
        let body = clause("First half, ", mark: "ins") + clause("second half.") + clause("Next.")
        let document = try Made.read(Made.docx(body: body, numbering: NumberingTests.definitions))
        #expect(Made.paragraphs(document.body.joined(.original)).map(\.text) == ["First half, second half.", "Next."])
        #if canImport(AppKit)
        #expect(lines(document, .original) == ["1.\tFirst half, second half.", "2.\tNext."])
        #expect(lines(document, .accepted) == ["1.\tFirst half, ", "2.\tsecond half.", "3.\tNext."])
        #endif
    }

    #if canImport(AppKit)
    /// Joined paragraphs are still each a laid-out paragraph of their own, so a place in the text maps back to the
    /// paragraph it came from; the first has the number.
    @Test @MainActor func joinedParagraphsKeepTheirOwnPlaces() throws {
        let body = clause("Alpha ", mark: "del") + clause("beta.")
        let document = try Made.read(Made.docx(body: body, numbering: NumberingTests.definitions))
        let layout = DocxLayout(document, markup: .accepted)
        #expect(layout.paragraphs.map(\.ordinal) == [0, 1])
        let string = layout.text.string as NSString
        #expect(string.substring(with: layout.paragraphs[0].range) == "1.\tAlpha ")
        #expect(layout.paragraphs[0].labelLength == 3)
        #expect(string.substring(with: layout.paragraphs[1].range) == "beta.\n")
        #expect(layout.paragraphs[1].labelLength == 0)
        // Laid out again after an edit, the first still runs on with no line end.
        let paragraphs = Made.paragraphs(document.body)
        let (again, _, _) = DocxLayout.relay(paragraphs[0], in: document, markup: .accepted,
                                             replacing: layout.paragraphs[0], of: layout.text,
                                             noteNumbers: layout.noteNumbers, authors: layout.authors)
        #expect(again.string == "1.\tAlpha ")
    }
    #endif

    /// A paragraph doesn't join across a table, nor past the end: it stays, unless nothing in it shows, when it goes
    /// (as Word, accepting, takes out a clause deleted whole before a table, or last in a cell).
    @Test @MainActor func aMarkBeforeATableOrAtTheEndJoinsNothing() throws {
        let cell = clause("In cell") + clause("Gone from cell", mark: "del", deleted: true)
        let table = "<w:tbl><w:tblGrid><w:gridCol w:w=\"2000\"/></w:tblGrid><w:tr><w:tc>\(cell)</w:tc></w:tr></w:tbl>"
        let body = clause("Before ", mark: "del") + clause("Gone", mark: "del", deleted: true) + table
            + clause("Last", mark: "del")
        let document = try Made.read(Made.docx(body: body, numbering: NumberingTests.definitions))
        #expect(document.body.shown(.accepted).count == 4)       // a paragraph, the gone one, the table, a paragraph
        #if canImport(AppKit)
        #expect(lines(document, .accepted) == ["1.\tBefore ", "2.\tIn cell", "3.\tLast"])
        #expect(lines(document, .all).count == 5)
        #endif
    }

    #if canImport(AppKit)
    /// Editors find a paragraph's place by its ordinal (`paragraphs[ordinal]`): in every view there's one for each,
    /// in order, those that are gone empty, and a clause deleted whole and run on into the next has none of the number.
    @Test @MainActor func everyParagraphKeepsItsPlaceInEveryView() throws {
        let cell = clause("In cell") + clause("Gone from cell", mark: "del", deleted: true)
        let table = "<w:tbl><w:tblGrid><w:gridCol w:w=\"2000\"/></w:tblGrid><w:tr><w:tc>\(cell)</w:tc></w:tr></w:tbl>"
        let body = clause("One") + clause("Two", mark: "del", deleted: true) + clause("Three") + clause("Gone", mark: "del", deleted: true)
            + table + clause("Split ", mark: "ins") + clause("here.")
        let document = try Made.read(Made.docx(body: body, numbering: NumberingTests.definitions))
        for markup in MarkupMode.allCases {
            let layout = DocxLayout(document, markup: markup)
            #expect(layout.paragraphs.map(\.ordinal) == Array(0..<8), "\(markup)")
        }
        let layout = DocxLayout(document, markup: .accepted)
        let string = layout.text.string as NSString
        #expect(layout.paragraphs[1].range.length == 0)
        #expect(string.substring(with: layout.paragraphs[2].range) == "2.\tThree\n")
        #expect(layout.paragraphs[2].labelLength == 3)
        #expect(layout.paragraphs[3].range.length == 0)
        #expect(layout.paragraphs[5].range.length == 0)
        #expect(lines(document, .accepted) == ["1.\tOne", "2.\tThree", "3.\tIn cell", "4.\tSplit ", "5.\there."])
        #expect(lines(document, .original).last == "7.\tSplit here.")
    }
    #endif

    @Test func joiningKeepsTheLastsFormattingAndTheFirstsOrdinal() {
        var first = Paragraph(), second = Paragraph()
        first.ordinal = 4; first.style = "Heading1"; first.runs = [Run(.text("a"))]
        second.ordinal = 5; second.style = "Body"; second.runs = [Run(.text("b"))]
        let joined = Paragraph(joining: [first, second])
        #expect(joined.ordinal == 4 && joined.style == "Body" && joined.text == "ab")
    }
}

@Suite struct FieldAndBookmarkTests {
    @Test @MainActor func aFieldKeepsItsInstructionAndResult() throws {
        let body = """
            <w:p><w:bookmarkStart w:id="0" w:name="_Ref1"/><w:r><w:t>Payment.</w:t></w:r><w:bookmarkEnd w:id="0"/></w:p>\
            <w:p><w:r><w:t xml:space="preserve">See clause </w:t></w:r><w:r><w:fldChar w:fldCharType="begin"/></w:r>\
            <w:r><w:instrText xml:space="preserve"> REF _Ref1 </w:instrText></w:r><w:r><w:instrText>\\r \\h </w:instrText></w:r>\
            <w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>7.2</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r>\
            <w:r><w:t>.</w:t></w:r></w:p>
            """
        let document = try Made.read(Made.docx(body: body))
        let paragraphs = Made.paragraphs(document.body)
        #expect(paragraphs[0].runs.map(\.kind) == [.bookmarkStart(id: "0", name: "_Ref1"), .text("Payment."),
                                                   .bookmarkEnd("0")])
        #expect(paragraphs[1].runs.map(\.kind) == [.text("See clause "), .fieldStart(" REF _Ref1 \\r \\h "),
                                                   .text("7.2"), .fieldEnd, .text(".")])
        #expect(paragraphs[1].text == "See clause 7.2.")
        #if canImport(AppKit)
        // Marks show nothing.
        #expect(lines(document, .all) == ["Payment.", "See clause 7.2."])
        #endif
    }

    @Test func simpleNestedAndResultlessFields() throws {
        let body = """
            <w:p><w:fldSimple w:instr=" PAGE "><w:r><w:t>3</w:t></w:r></w:fldSimple>\
            <w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> IF </w:instrText></w:r>\
            <w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText> REF x </w:instrText></w:r>\
            <w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>hidden</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r>\
            <w:r><w:instrText xml:space="preserve"> = 1 "yes" </w:instrText></w:r>\
            <w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>yes</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r>\
            <w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText> XE "Payment" </w:instrText></w:r>\
            <w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>
            """
        let document = try Made.read(Made.docx(body: body))
        let kinds = Made.paragraphs(document.body)[0].runs.map(\.kind)
        #expect(kinds == [.fieldStart(" PAGE "), .text("3"), .fieldEnd,
                          .fieldStart(" IF  = 1 \"yes\" "), .text("yes"), .fieldEnd,
                          .fieldStart(" XE \"Payment\" "), .fieldEnd])
    }
}

@Suite struct HostileNumberTests {
    /// Spans, skipped columns and widths a hostile file makes huge, negative, or too big for an Int: read and laid
    /// out within bounds, not trapped on or allocated for.
    @Test @MainActor func tableDimensionsAreBounded() throws {
        let body = """
            <w:tbl><w:tr><w:trPr><w:gridBefore w:val="-5"/></w:trPr>\
            <w:tc><w:tcPr><w:gridSpan w:val="99999999999999999999"/></w:tcPr>\(Made.p("A"))</w:tc>\
            <w:tc><w:tcPr><w:gridSpan w:val="2000000000"/></w:tcPr>\(Made.p("B"))</w:tc>\
            <w:tc><w:tcPr><w:gridSpan w:val="2000000000"/></w:tcPr>\(Made.p("C"))</w:tc></w:tr>\
            <w:tr><w:trPr><w:gridBefore w:val="2000000000"/></w:trPr><w:tc>\(Made.p("D"))</w:tc></w:tr></w:tbl>\
            <w:tbl><w:tblGrid><w:gridCol w:w="99999999999999999999"/><w:gridCol w:w="-400"/></w:tblGrid>\
            <w:tr><w:tc>\(Made.p("E"))</w:tc><w:tc>\(Made.p("F"))</w:tc></w:tr></w:tbl><w:p/>
            """
        let document = try Made.read(Made.docx(body: body))
        guard case .table(let table) = document.body[0], case .table(let second) = document.body[1] else {
            Issue.record("no tables"); return
        }
        #expect(table.rows[0].skipped == 0)
        #expect(table.rows[0].cells.map(\.span) == [1, DocxReader.maxColumns, DocxReader.maxColumns])
        #expect(table.rows[1].skipped == DocxReader.maxColumns)
        #expect(table.grid.count == DocxReader.maxColumns)
        #expect(second.grid == [0, 0])
        #if canImport(AppKit)
        #expect(DocxLayout(document).text.string.contains("A\n"))
        #endif
    }

    @Test func numbersBeyondAnIntAreNotTaken() throws {
        let element = try DocxReader.xml(Data("<x a=\"99999999999999999999\" b=\"99999999999999999999pt\" c=\"-2147483648\" d=\"12pt\" e=\"7\"/>".utf8))
        #expect(element.int("a") == nil)
        #expect(element.int("b") == nil)
        #expect(element.int("c") == nil)
        #expect(element.int("d") == 240)
        #expect(element.int("e") == 7)
    }

    @Test @MainActor func aHugeListStartIsCappedAsWordCapsIt() throws {
        let definitions = """
            <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="2000000000"/>\
            <w:numFmt w:val="upperLetter"/><w:lvlText w:val="%1."/></w:lvl></w:abstractNum>\
            <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
            """
        let document = try Made.read(Made.docx(body: Made.p("x", numbering: ("1", 0)), numbering: definitions))
        let reference = try #require(Made.paragraphs(document.body).first?.properties.numbering)
        var counter = NumberingCounter(document.numbering)
        let next = counter.next(reference)
        let number = try #require(next)
        #expect(number.label.count < 2000)
        #if canImport(AppKit)
        let label = DocxLayout(document).text.string.split(separator: "\t").first ?? ""
        #expect(label.count < 2000)
        #endif
    }
}

@Suite struct ZipBudgetTests {
    /// The budget is the reader's: one reading runs out, the archive itself doesn't, and another reading starts
    /// afresh.
    @Test func eachReadingHasItsOwnBudget() throws {
        // Long enough to be deflated (a stored member claiming another size is refused before it's counted).
        let text = Data(String(repeating: "words ", count: 100).utf8)
        var data = ZipFile.make([("a.xml", text), ("b.xml", text), ("c.xml", text)])
        // Each claims 200 MB unpacked: under the limit for a member, over it for the three together.
        var from = data.startIndex
        while let found = data.range(of: Data([0x50, 0x4B, 0x01, 0x02]), in: from ..< data.endIndex) {
            data.replaceSubrange(found.lowerBound + 24 ..< found.lowerBound + 28, with: [0, 0, 0x80, 0x0C])
            from = found.upperBound
        }
        let zip = try ZipFile(data: data)
        var budget = ZipFile.maxArchiveBytes
        // The first two are taken off the budget (and found damaged, as they don't unpack to what they claim).
        #expect(throws: ZipFile.Failure.corrupt) { try zip.read("a.xml", budget: &budget) }
        #expect(throws: ZipFile.Failure.corrupt) { try zip.read("b.xml", budget: &budget) }
        #expect(throws: ZipFile.Failure.tooBig) { try zip.read("c.xml", budget: &budget) }
        // A copy, or another reading, isn't charged for what this one read.
        let copy = zip
        #expect(throws: ZipFile.Failure.corrupt) { try copy.read("c.xml") }
    }

    @Test func readingTheSameDocumentAgainIsNotRefused() throws {
        let zip = try ZipFile(data: Made.docx(body: Made.p("Again")))
        for _ in 0..<3 { #expect(Made.paragraphs(try DocxReader.read(zip).body).first?.text == "Again") }
    }
}
