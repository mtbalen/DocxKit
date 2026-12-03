# DocxKit

Word documents (.docx) read in Swift and laid out for AppKit's text system, with no outside libraries: the zip, the
XML, Word's styles and numbering, and the text as Word shows it.

- **Reads** the body, tables (grid spans and merged cells), footnotes and endnotes, comments and their threads,
  tracked insertions and deletions with their authors and dates (paragraph marks' too: paragraphs whose marks go are
  joined as Word joins them), fields (their results, marked with their instructions), bookmarks, hyperlinks, sections' page
  size and margins, styles with their inheritance, and list numbering (decimal, letters, Roman, ordinals, legal
  numbering such as 1.2.3).
- **Lays out** a document as an `NSAttributedString` ready for an `NSTextView`: fonts (falling back to ones the Mac
  has), paragraph spacing and indents, numbers written in, tables as text tables, notes after the body, and tracked
  changes shown as Word's All Markup, No Markup or Original. Each paragraph laid out knows where its text came from,
  so a place in the text can be found in the document again.
- **Keeps the file as it was.** Reading changes nothing. The zip can be written again with some parts replaced and
  every other part copied byte for byte, so a tool that edits one part leaves the rest exactly as Word wrote it.

![A sample document laid out by DocxKit: numbered paragraphs, tracked changes by two authors, a comment, a table and a footnote](docs/screenshot.png)

*`docs/Example.docx` laid out by `DocxLayout` with All Markup and drawn in an `NSTextView`: numbering, tracked
changes in each author's colour, a comment's text shaded, a table and a footnote. Table borders are drawn in black
whatever colour the document gives them.*

macOS 14 or later: it reads XML with Foundation's `XMLDocument` and lays out with AppKit.

## Using it

```swift
// Package.swift
.package(url: "https://github.com/mtbalen/DocxKit", from: "0.2.1")
```

```swift
import AppKit
import DocxKit

let document = try DocxReader.read(url)

// What it says: each paragraph's text, with its style.
for case .paragraph(let paragraph) in document.body {
    print(paragraph.style ?? "-", paragraph.text)
}

// Laid out for an NSTextView, with tracked changes accepted.
let layout = DocxLayout(document, markup: .accepted)
textView.textStorage?.setAttributedString(layout.text)
```

Lengths in `DocxDocument` are Word's own: twentieths of a point ("twips"), and half-points for type sizes. A file
that isn't a Word document, or is damaged, throws `DocxError.unreadable` with the reason in plain words.

## Safety

A .docx comes from anywhere, so the zip and XML are read with care: names that would leave the package are refused,
a member claiming to be huge isn't unpacked, each member's checksum is checked, XML with a DOCTYPE is refused
(no entities, so no entity expansion), and a part nested far deeper than any document's (over 512 levels) is refused
before it's parsed, as Foundation's XML tree builds and frees itself by recursion. Tables more than 32 deep are read
as their cells' paragraphs, without recursion. So reading is safe off the main thread, in a `Task`, too.

## Notes on Word's XML

- Foundation's XML parser drops a text node of nothing but white space, whatever it's asked. Word writes such runs
  often (a space between a bold word and the next), so the spaces inside text elements are swapped for private-use
  stand-ins, one for one, before parsing and swapped back after (`XMLText`).
- What counts as a paragraph of the body, and in what order, is one set of rules (`Walk`), so that anything else
  walking the document the same way agrees on what paragraph *n* is.

## Tests

```sh
swift test
```

The tests make their Word documents in code (`Tests/DocxKitTests/Fixtures.swift`), plus one real file written by
macOS's converter. Swift Testing, not XCTest.

## Licence

MIT: see `LICENSE`.
