import Foundation
import Testing
@testable import DocxKit

@Suite struct XMLTests {
    @Test func spacesBetweenRunsAndPrivateUseCharactersSurvive() throws {
        let body = """
            <w:p><w:r><w:t>A</w:t></w:r><w:r><w:t xml:space="preserve">  </w:t></w:r>\
            <w:r><w:t>B&amp;C<![CDATA[ <> ]]>&#xF8F0;😀</w:t></w:r></w:p>
            """
        let document = try Made.read(Made.docx(body: body))
        #expect(Made.paragraphs(document.body).map(\.text) == ["A  B&C <> \u{F8F0}😀"])
    }

    @Test func aPrefixCanBeReboundForOneRun() throws {
        let body = """
            <w:p xmlns:x="http://schemas.openxmlformats.org/wordprocessingml/2006/main">\
            <x:r><x:rPr><x:sz x:val="20"/></x:rPr><x:t>A</x:t></x:r>\
            <w:r xmlns:x="urn:other"><w:rPr><w:sz x:val="99"/></w:rPr><x:t>skip</x:t><w:t>B</w:t></w:r>\
            <x:r><x:rPr><x:sz x:val="24"/></x:rPr><x:t>C</x:t></x:r></w:p>
            """
        let document = try Made.read(Made.docx(body: body))
        let paragraph = try #require(Made.paragraphs(document.body).first)
        #expect(paragraph.text == "ABC")
        #expect(paragraph.runs.map(\.properties.size) == [20, nil, 24])
    }

    @Test func utf16PartsKeepTheirEncodingForTheParser() throws {
        let xml = #"<?xml version="1.0" encoding="UTF-16"?><t>café 東京</t>"#
        let data = try #require(xml.data(using: .utf16))
        let root = try DocxReader.xml(data)
        #expect(root.text == "café 東京")
    }

    @Test func malformedPartDoesNotReturnAPartialBody() {
        #expect(throws: DocxError.self) { try Made.read(Made.docx(body: Made.p("first") + "<w:p>")) }
    }
}
