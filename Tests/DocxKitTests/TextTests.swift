import AppKit
import Foundation
import Testing
@testable import DocxKit

/// The first paragraph of a document whose body is one paragraph holding `inner`.
private func paragraph(_ inner: String) throws -> Paragraph {
    try Made.paragraphs(Made.read(Made.docx(body: "<w:p>\(inner)</w:p>")).body)[0]
}

private func run(_ text: String) -> String { "<w:r><w:t xml:space=\"preserve\">\(text)</w:t></w:r>" }

@Suite struct SymbolTests {
    private func symbol(_ code: String, _ font: String) throws -> String {
        try paragraph("<w:r><w:sym w:font=\"\(font)\" w:char=\"\(code)\"/></w:r>").text
    }

    @Test func aSymbolIsTheCharacterItsFontShows() throws {
        #expect(try paragraph(run("5 ") + "<w:r><w:sym w:font=\"Symbol\" w:char=\"F06D\"/></w:r>" + run("m")).text == "5 µm")
        // ≥, ±, → and α; a code may leave out the F000, and a font's name is the same in any case.
        for (code, shown) in [("F0B3", "≥"), ("F0B1", "±"), ("F0AE", "→"), ("F061", "α"), ("61", "α"), ("F0B7", "•")] {
            #expect(try symbol(code, "Symbol") == shown)
            #expect(try symbol(code, "symbol") == shown)
        }
    }

    @Test func oneCodeDiffersFromFontToFont() throws {
        #expect(try symbol("F0D8", "Symbol") == "¬")
        #expect(try symbol("F0D8", "Wingdings") == "➢")
        #expect(try symbol("F0FC", "Wingdings") == "✓")
    }

    @Test func aSymbolWithNoKnownCharacterIsStillABullet() throws {
        #expect(try symbol("F080", "Symbol") == "•")
        #expect(try symbol("F04A", "Wingdings") == "•")
        #expect(try symbol("F06D", "Some Other Font") == "•")
        // A code that isn't a symbol font's own is the character itself.
        #expect(try symbol("2265", "Symbol") == "≥")
    }

    @Test func capitalsLeaveASymbolAsItIs() throws {
        let caps = "<w:rPr><w:caps/></w:rPr>"
        let body = "<w:p><w:r>\(caps)<w:sym w:font=\"Symbol\" w:char=\"F06D\"/></w:r><w:r>\(caps)<w:t>g</w:t></w:r></w:p>"
        #expect(DocxLayout(try Made.read(Made.docx(body: body)), markup: .all).text.string == "µG\n")
    }

    /// A character no font here has would be drawn as a box, which is worse than a bullet.
    @Test func thisMacCanDrawThemAll() throws {
        let font = try #require(NSFont(name: "Times New Roman", size: 12))
        for code in UInt32(0xF020)...0xF0FF {
            guard let shown = SymbolFont.character(code) else { continue }
            let used = CTFontCreateForString(font, shown as CFString, CFRange(location: 0, length: shown.utf16.count))
            #expect(CTFontCopyPostScriptName(used) as String != "LastResort", "\(String(code, radix: 16)): \(shown)")
        }
    }
}

@Suite struct EquationTests {
    private func equation(_ inner: String) -> String {
        "<m:oMath xmlns:m=\"http://schemas.openxmlformats.org/officeDocument/2006/math\">\(inner)</m:oMath>"
    }

    private func m(_ text: String) -> String { "<m:r><m:t xml:space=\"preserve\">\(text)</m:t></m:r>" }

    private func fraction(_ over: String, _ under: String, type: String? = nil) -> String {
        "<m:f><m:fPr>\(type.map { "<m:type m:val=\"\($0)\"/>" } ?? "")</m:fPr><m:num>\(over)</m:num><m:den>\(under)</m:den></m:f>"
    }

    @Test func aHalfIsNotTwelve() throws {
        let half = fraction(m("1"), m("2"))
        #expect(try paragraph(run("Use ") + equation(half) + run(" cup")).text == "Use 1/2 cup")
        #expect(try paragraph(equation(fraction(m("1"), m("2"), type: "skw"))).text == "1/2")
        // In a display equation too.
        let display = "<m:oMathPara xmlns:m=\"http://schemas.openxmlformats.org/officeDocument/2006/math\">\(equation(half))</m:oMathPara>"
        #expect(try paragraph(display).text == "1/2")
    }

    @Test func aFractionStandsApartFromANumberBeside() throws {
        let half = fraction(m("1"), m("2"))
        #expect(try paragraph(equation(m("2") + half)).text == "2 1/2")
        #expect(try paragraph(equation(half + m("x"))).text == "1/2 x")
        #expect(try paragraph(equation(half + half)).text == "1/2 1/2")
        #expect(try paragraph(equation(m("y=") + half + m("+1"))).text == "y=1/2+1")
        // Inside something else of the equation's too: a box, or a power of it.
        #expect(try paragraph(equation(m("2") + "<m:box><m:e>\(half)</m:e></m:box>")).text == "2 1/2")
        #expect(try paragraph(equation("<m:sSup><m:e>\(half)</m:e><m:sup>\(m("2"))</m:sup></m:sSup>")).text == "1/2 2")
    }

    /// Numbers typed beside the equation, in runs of their own.
    @Test func aFractionStandsApartFromANumberTypedBesideIt() throws {
        let half = equation(fraction(m("1"), m("2")))
        #expect(try paragraph(run("2") + half + run(" cups")).text == "2 1/2 cups")
        #expect(try paragraph(half + run("5 ml")).text == "1/2 5 ml")
        #expect(try paragraph(half + half).text == "1/2 1/2")
        #expect(try paragraph(run("2") + "<w:bookmarkEnd w:id=\"0\"/>" + half).text == "2 1/2")
        #expect(try paragraph(run("Use ") + half + run(", then 3")).text == "Use 1/2, then 3")
        // A number that's been deleted isn't beside it.
        let deleted = "<w:del w:id=\"1\" w:author=\"Alice\"><w:r><w:delText>2</w:delText></w:r></w:del>"
        let document = try Made.read(Made.docx(body: "<w:p>\(deleted)\(half)</w:p>"))
        #expect(DocxLayout(document, markup: .accepted).text.string == "1/2\n")
    }

    @Test func aPowerWithAFractionInItIsMarked() throws {
        let half = fraction(m("1"), m("2"))
        #expect(try paragraph(equation("<m:sSup><m:e>\(m("10"))</m:e><m:sup>\(half)</m:sup></m:sSup>")).text == "10^(1/2)")
        #expect(try paragraph(equation("<m:sSub><m:e>\(m("a"))</m:e><m:sub>\(half)</m:sub></m:sSub>")).text == "a_(1/2)")
    }

    /// As deep as a part may nest, on a thread with a small stack.
    @Test func aFractionNestedDeepIsRead() async throws {
        let deep = 250
        let inner = String(repeating: "<m:f><m:num>", count: deep) + m("1")
            + String(repeating: "</m:num><m:den>\(m("2"))</m:den></m:f>", count: deep)
        let body = "<w:p>\(equation(inner))</w:p>"
        let text = try await withCheckedThrowingContinuation { (done: CheckedContinuation<String, any Error>) in
            let thread = Thread { done.resume(with: Result { Made.paragraphs(try Made.read(Made.docx(body: body)).body)[0].text }) }
            thread.stackSize = 512 << 10
            thread.start()
        }
        // Past the depth fractions are read to, the characters are still all there.
        #expect(text.hasSuffix("/2)/2)/2"))
        #expect(text.filter(\.isNumber) == "1" + String(repeating: "2", count: deep))
    }

    @Test func aPartOfSeveralTermsIsBracketed() throws {
        #expect(try paragraph(equation(fraction(m("a+b"), m("2c")))).text == "(a+b)/2c")
        #expect(try paragraph(equation(fraction(m("1"), fraction(m("3"), m("4"))))).text == "1/(3/4)")
        #expect(try paragraph(equation(fraction(m("1.5"), m("1,000")))).text == "1.5/1,000")
    }

    @Test func aFractionWithNoLineOrAnEmptyPart() throws {
        #expect(try paragraph(equation(fraction(m("5"), m("2"), type: "noBar"))).text == "5 2")
        #expect(try paragraph(equation(fraction(m("5"), ""))).text == "5")
    }

    @Test func otherEquationsReadAsBefore() throws {
        #expect(try paragraph(equation(m("a = ") + m("b") + m(" ") + m("c"))).text == "a = b c")
        #expect(try paragraph(equation("<m:sSup><m:e>\(m("x"))</m:e><m:sup>\(m("2"))</m:sup></m:sSup>")).text == "x2")
        #expect(try paragraph(run("Q1") + equation(m("2+2=4")) + run("5")).text == "Q12+2=45")
    }
}

@Suite struct ExtendedSymbolTests {
    private func alternates(_ choice: String, _ fallback: String) -> String {
        """
        <w:r><mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006">\
        <mc:Choice Requires="w16se" xmlns:w16se="http://schemas.microsoft.com/office/word/2015/wordml/symex">\(choice)</mc:Choice>\
        <mc:Fallback>\(fallback)</mc:Fallback></mc:AlternateContent></w:r>
        """
    }

    @Test func anEmojiIsItsCharacter() throws {
        let smile = alternates("<w16se:symEx w16se:font=\"Segoe UI Emoji\" w16se:char=\"1F60A\"/>", "<w:t>😊</w:t>")
        let document = try Made.read(Made.docx(body: "<w:p>\(run("Hi "))\(smile)\(run("!"))</w:p>"))
        let paragraph = Made.paragraphs(document.body)[0]
        #expect(paragraph.runs.map(\.kind) == [.text("Hi "), .text("😊"), .text("!")])
        #expect(paragraph.runs.map(\.atom) == [0, 1, 2])
        // Its place is known, but it isn't text that can be edited a character at a time.
        let laid = DocxLayout(document, markup: .all)
        #expect(laid.text.string == "Hi 😊!\n")
        #expect(laid.paragraphs[0].segments.map(\.isText) == [true, false, true])
    }

    /// Word writes some with no alternative, and some in a symbol font.
    @Test func aCodeAloneIsReadToo() throws {
        func symbol(_ code: String, _ font: String) -> String {
            "<w:r><w16se:symEx xmlns:w16se=\"http://schemas.microsoft.com/office/word/2015/wordml/symex\" w16se:font=\"\(font)\" w16se:char=\"\(code)\"/></w:r>"
        }
        #expect(try paragraph(run("x = ") + symbol("0001D7D8", "Cambria Math")).text == "x = 𝟘")
        #expect(try paragraph(symbol("0000F0B3", "Symbol")).text == "≥")
        #expect(try paragraph(symbol("000000A9", "Segoe UI Emoji")).text == "©")
        #expect(try paragraph(symbol("00110000", "Symbol") + symbol("", "Symbol") + symbol("00000000", "Symbol")).text == "")
    }

    @Test func otherAlternateContentIsStillAPicture() throws {
        #expect(try paragraph(alternates("<w:drawing/>", "<w:pict/>")).runs.map(\.kind) == [.picture])
        #expect(try paragraph(alternates("<w16se:symEx w16se:char=\"D800\"/>", "")).runs.map(\.kind) == [.picture])
    }
}

@Suite struct RubyTests {
    private func ruby(_ reading: String, _ base: String) -> String {
        "<w:r><w:ruby><w:rubyPr><w:lid w:val=\"ja-JP\"/></w:rubyPr><w:rt>\(run(reading))</w:rt><w:rubyBase>\(base)</w:rubyBase></w:ruby></w:r>"
    }

    @Test func textWithAReadingOverItIsTheText() throws {
        let document = try Made.read(Made.docx(body: "<w:p>\(ruby("とう", run("東")))\(ruby("きょう", run("京")))\(run("に行く"))</w:p>"))
        let paragraph = Made.paragraphs(document.body)[0]
        #expect(paragraph.text == "東京に行く")
        #expect(paragraph.runs.map(\.atom) == [0, 1, 2])
        // As with an emoji, its place is known, but it can't be edited a character at a time.
        let laid = DocxLayout(document, markup: .all)
        #expect(laid.text.string == "東京に行く\n")
        #expect(laid.paragraphs[0].segments.map(\.isText) == [false, false, true])
    }

    @Test func itsRunsAreOneWithTheFirstsFormatting() throws {
        let bold = "<w:r><w:rPr><w:b/></w:rPr><w:t>東</w:t></w:r>"
        let runs = try paragraph(ruby("とうきょう", bold + run("京"))).runs
        #expect(runs.map(\.kind) == [.text("東京")])
        #expect(runs.first?.properties.bold == true)
        #expect(try paragraph(ruby("とう", "")).runs.isEmpty)
    }

    @Test func deletedItShowsWhereDeletionsDo() throws {
        let deleted = ruby("とう", "<w:r><w:delText>東</w:delText></w:r>")
        let document = try Made.read(Made.docx(body: "<w:p><w:del w:id=\"1\" w:author=\"Alice\">\(deleted)</w:del>\(run("京"))</w:p>"))
        #expect(DocxLayout(document, markup: .all).text.string == "東京\n")
        #expect(DocxLayout(document, markup: .accepted).text.string == "京\n")
        // Text deleted from inside one that's still there stays out.
        #expect(try paragraph(ruby("とう", "<w:del w:id=\"1\"><w:r><w:delText>西</w:delText></w:r></w:del>" + run("東"))).text == "東")
    }
}
