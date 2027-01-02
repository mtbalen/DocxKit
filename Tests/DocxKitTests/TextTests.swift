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
