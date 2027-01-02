import AppKit

/// A body paragraph as laid out: where its text is, how much of it is its number, and where each piece of the rest
/// came from (an atom of the paragraph), so a place in the text can be turned into a place in the document and back.
public struct LaidParagraph: Sendable, Equatable {
    public struct Segment: Sendable, Equatable {
        /// From the paragraph's start.
        public var range: NSRange
        public var atom: Int
        /// Text, whose characters are the atom's one for one (a tab, a break, a note's number aren't).
        public var isText: Bool
    }

    public var ordinal: Int
    public var range: NSRange
    public var labelLength: Int
    public var segments: [Segment]
    /// The comments open where it starts (a comment can run over paragraphs).
    public var openComments: [String]
}

/// A document laid out as text for AppKit's text system: Word's formatting as fonts and paragraph styles, numbers
/// written in, tables as text tables, footnotes and endnotes after the body, tracked changes and comments marked.
/// Lengths go from twips to points (÷20); colours are fixed sRGB, so the page reads the same in dark mode.
public struct DocxLayout {
    /// The comments a stretch of text is under (their ids, as [String]).
    public static let commentKey = NSAttributedString.Key("DocxKitComment")
    /// The author of the tracked change a stretch is part of.
    public static let changeKey = NSAttributedString.Key("DocxKitChange")
    /// Which change a stretch is part of ("insertion|author|date"), to count changes again after an edit.
    public static let changeIdentityKey = NSAttributedString.Key("DocxKitChangeIdentity")
    /// On a paragraph to be kept on the same page as the next (headings): `true`.
    public static let keepWithNextKey = NSAttributedString.Key("DocxKitKeepWithNext")
    /// On a paragraph whose first or last line may be alone on a page (widow control turned off): `true`.
    public static let linesAloneKey = NSAttributedString.Key("DocxKitLinesAlone")
    /// The note a footnote or endnote reference stands for.
    public static let noteKey = NSAttributedString.Key("DocxKitNote")

    public let text: NSAttributedString
    /// Each comment's words (an empty range where a comment marks a point), by id.
    public let commentRanges: [String: NSRange]
    /// Tracked changes shown (a run of one author's insertion or deletion counts once).
    public let changeCount: Int
    /// The authors of the changes, in the order they first appear, each with its colour.
    public let authors: [String]
    /// The body's paragraphs, by ordinal.
    public let paragraphs: [LaidParagraph]
    /// The numbers notes are shown with ("f2" → "1"), for laying a paragraph out again.
    public let noteNumbers: [String: String]
    /// How much of `text` is the body (the notes follow it, after a rule).
    public let bodyLength: Int
    /// Each note laid out on its own ("f2", "e1"), for pages to show at their foot.
    public let notes: [String: NSAttributedString]
    /// Each note's paragraphs as laid out, their ranges from the note's start and their ordinals their place in the
    /// note (from 0): to turn a place in a note's text into a place in the note.
    public let noteParagraphs: [String: [LaidParagraph]]

    /// `authors`: those whose colours are already given (an edited document laid out again keeps them).
    public init(_ document: DocxDocument, markup: MarkupMode = .all, authors known: [String] = []) {
        var builder = Builder(document, markup: markup)
        builder.authors = known
        builder.build()
        text = builder.out
        commentRanges = builder.commentRanges
        changeCount = builder.changeCount
        authors = builder.authors
        paragraphs = builder.paragraphs
        noteNumbers = builder.noteNumbers
        bodyLength = builder.bodyLength
        notes = builder.noteRanges.mapValues { builder.out.attributedSubstring(from: $0) }
        var laidNotes: [String: [LaidParagraph]] = [:]
        for (key, paragraphs) in builder.noteLaid {
            let start = builder.noteRanges[key]?.location ?? 0
            laidNotes[key] = paragraphs.enumerated().map { index, laid in
                var moved = laid
                moved.ordinal = index
                moved.range.location -= start
                return moved
            }
        }
        noteParagraphs = laidNotes
    }

    /// One paragraph laid out again after an edit to its text: its number and paragraph formatting taken from how
    /// `text` shows it now (an edit to a paragraph's text changes neither), its runs made afresh. Returns the new text
    /// for the paragraph's range, where it now lies, and the authors with any new one added (for its colour).
    public static func relay(_ paragraph: Paragraph, in document: DocxDocument, markup: MarkupMode,
                             replacing old: LaidParagraph, of text: NSAttributedString, noteNumbers: [String: String],
                             authors: [String]) -> (NSAttributedString, LaidParagraph, [String]) {
        var builder = Builder(document, markup: markup)
        builder.noteNumbers = noteNumbers
        builder.authors = authors
        builder.openComments = old.openComments
        let label = NSRange(location: old.range.location, length: old.labelLength)
        builder.out.append(text.attributedSubstring(from: label))
        builder.segments = []
        builder.paragraphStart = 0
        let style = paragraph.style ?? document.styles.defaultParagraph
        for run in paragraph.runs { builder.run(run, paragraphStyle: style) }
        // A paragraph that runs on into the next (its mark gone in this view) has no line end of its own.
        let ended = old.range.length > 0
            && (text.string as NSString).character(at: old.range.upperBound - 1) == 0x0A
        if ended {
            let markRun = paragraph.markProperties.over(document.styles.run(paragraphStyle: style, runStyle: nil))
            builder.out.append(NSAttributedString(string: "\n",
                                                  attributes: builder.attributes(markRun, change: nil, link: nil)))
        }
        let whole = NSRange(location: 0, length: builder.out.length)
        if let shape = text.attribute(.paragraphStyle, at: old.range.location, effectiveRange: nil) {
            builder.out.addAttribute(.paragraphStyle, value: shape, range: whole)
        }
        // How the pages may break round it, as before (an edit to its text changes neither).
        for key in [DocxLayout.keepWithNextKey, DocxLayout.linesAloneKey] {
            if let value = text.attribute(key, at: old.range.location, effectiveRange: nil) {
                builder.out.addAttribute(key, value: value, range: whole)
            }
        }
        let laid = LaidParagraph(ordinal: paragraph.ordinal ?? old.ordinal,
                                 range: NSRange(location: old.range.location, length: builder.out.length),
                                 labelLength: old.labelLength, segments: builder.segments, openComments: old.openComments)
        return (builder.out, laid, builder.authors)
    }

    /// The colour an author's changes are marked in: Word's way, one each, in turn.
    public static func color(forAuthorAt index: Int) -> NSColor {
        let palette: [(CGFloat, CGFloat, CGFloat)] = [(0.75, 0.10, 0.20), (0.10, 0.40, 0.80), (0.15, 0.50, 0.20),
                                                      (0.55, 0.20, 0.65), (0.85, 0.45, 0.05), (0.00, 0.50, 0.55)]
        let (red, green, blue) = palette[index % palette.count]
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    /// The marked-words colour of a comment's text, and of the one chosen.
    public static let commentFill = NSColor(srgbRed: 1, green: 0.93, blue: 0.62, alpha: 1)
    public static let chosenCommentFill = NSColor(srgbRed: 1, green: 0.80, blue: 0.30, alpha: 1)

    /// The width text runs to: the page less its margins, in points.
    public static func textWidth(_ page: Page) -> CGFloat { CGFloat(page.width - page.left - page.right) / 20 }

    struct Builder {
        let document: DocxDocument
        let markup: MarkupMode
        let out = NSMutableAttributedString()
        var counter: NumberingCounter
        var commentRanges: [String: NSRange] = [:]
        var commentStarts: [String: Int] = [:]
        var openComments: [String] = []
        var noteNumbers: [String: String] = [:]
        var footnotesInOrder: [String] = []
        var endnotesInOrder: [String] = []
        /// The note being laid out (its number is what a note mark shows).
        var currentNote: String?
        var changeCount = 0
        var authors: [String] = []
        var lastChange: Change?
        /// The paragraph before, for contextual spacing (no space between paragraphs of one style that ask so).
        var previous: (style: String?, range: NSRange, contextual: Bool)?
        var fonts: [String: NSFont] = [:]
        var paragraphs: [LaidParagraph] = []
        var bodyLength = 0
        /// The note being laid out ("f2"), and each note's paragraphs as laid out.
        var currentNoteKey: String?
        var noteLaid: [String: [LaidParagraph]] = [:]
        /// Whether a note's number needs a space after it (the note's text doesn't start with one).
        var spaceAfterMark = true

        static func startsWithSpace(_ run: Run?) -> Bool {
            guard let run else { return false }
            switch run.kind {
            case .text(let text): return text.first?.isWhitespace == true
            case .tab: return true
            default: return false
            }
        }
        var noteRanges: [String: NSRange] = [:]
        /// The paragraph being laid out: where it starts, and its segments so far.
        var paragraphStart = 0
        var segments: [LaidParagraph.Segment] = []

        init(_ document: DocxDocument, markup: MarkupMode) {
            self.document = document
            self.markup = markup
            counter = NumberingCounter(document.numbering)
        }

        mutating func build() {
            blocks(document.body, in: [])
            bodyLength = out.length
            if !footnotesInOrder.isEmpty || !endnotesInOrder.isEmpty { separator() }
            for (prefix, ids) in [("f", footnotesInOrder), ("e", endnotesInOrder)] {
                for id in ids {
                    currentNote = noteNumbers[prefix + id]
                    currentNoteKey = prefix + id
                    let start = out.length
                    blocks((prefix == "f" ? document.footnotes : document.endnotes)[id] ?? [], in: [])
                    noteRanges[prefix + id] = NSRange(location: start, length: out.length - start)
                }
            }
            currentNote = nil
            // A comment whose end never came runs to the end.
            for id in openComments { close(id) }
        }

        mutating func blocks(_ blocks: [Block], in textBlocks: [NSTextBlock]) {
            for block in blocks.shown(markup) {
                switch block {
                case .paragraphs(let paragraphs): self.paragraph(paragraphs, in: textBlocks)
                case .table(let table): self.table(table, in: textBlocks)
                case .gone(let paragraphs): gone(paragraphs)
                }
            }
        }

        // MARK: Paragraphs

        /// Paragraphs gone in this view: nothing shown, no number counted, but each still a `LaidParagraph`, empty,
        /// so `paragraphs` keeps one for every ordinal. Their runs are gone through for the comments they open.
        mutating func gone(_ gone: [Paragraph]) {
            for paragraph in gone {
                let openAtStart = openComments
                let start = out.length
                paragraphStart = start
                segments = []
                for run in paragraph.runs { self.run(run, paragraphStyle: paragraph.style ?? document.styles.defaultParagraph) }
                let laid = LaidParagraph(ordinal: paragraph.ordinal ?? 0, range: NSRange(location: start, length: 0),
                                         labelLength: 0, segments: [], openComments: openAtStart)
                if paragraph.ordinal != nil { paragraphs.append(laid) }
                else if let key = currentNoteKey { noteLaid[key, default: []].append(laid) }
            }
        }

        /// Paragraphs laid out as one: those whose marks are gone in this view running on into the last, whose
        /// formatting and number the whole takes (`Paragraph(joining:)`). Each is still a `LaidParagraph` of its own;
        /// the number is the first's in which anything shows, and any before it, showing nothing, are empty there.
        mutating func paragraph(_ joined: [Paragraph], in textBlocks: [NSTextBlock]) {
            guard let paragraph = joined.last else { return }
            let styles = document.styles
            let style = paragraph.style ?? styles.defaultParagraph
            let fromStyle = styles.paragraph(style)
            let reference = paragraph.properties.numbering ?? fromStyle.numbering
            let numbered = reference.flatMap { counter.next($0) }
            let properties = paragraph.properties.over((numbered?.level.paragraph ?? ParagraphProperties()).over(fromStyle))
            let markRun = paragraph.markProperties.over(styles.run(paragraphStyle: style, runStyle: nil))
            let paragraphStyle = self.paragraphStyle(properties, in: textBlocks)
            let start = out.length

            if let numbered, !(markRun.hidden ?? false) {
                let labelRun = numbered.level.run.over(markRun)
                var label = numbered.label
                switch numbered.level.suffix {
                case "space": label += " "
                case "nothing": break
                default: label += "\t"
                }
                out.append(NSAttributedString(string: label, attributes: attributes(labelRun, change: nil, link: nil)))
            }
            let labelLength = out.length - start
            let owner = joined.firstShowing(markup)
            var partStart = start
            for (at, part) in joined.enumerated() {
                let openAtStart = openComments
                // Those before the number's owner show nothing: they're laid out (for their comments) as empty at
                // the start, and the owner's range takes in the number.
                if at > owner { partStart = out.length }
                paragraphStart = at < owner ? out.length : partStart
                segments = []
                for (index, run) in part.runs.enumerated() {
                    let following = part.runs.dropFirst(index + 1).first ?? joined.dropFirst(at + 1).first?.runs.first
                    spaceAfterMark = !Self.startsWithSpace(following)
                    self.run(run, paragraphStyle: style)
                }
                if at == joined.count - 1 {
                    // An empty paragraph still has its line, as tall as its mark's type.
                    out.append(NSAttributedString(string: "\n", attributes: attributes(markRun, change: nil, link: nil)))
                }
                let range = at < owner ? NSRange(location: start, length: 0)
                    : NSRange(location: partStart, length: out.length - partStart)
                let label = at == owner ? labelLength : 0
                if let ordinal = part.ordinal {
                    paragraphs.append(LaidParagraph(ordinal: ordinal, range: range, labelLength: label,
                                                    segments: segments, openComments: openAtStart))
                } else if let key = currentNoteKey {
                    noteLaid[key, default: []].append(LaidParagraph(ordinal: 0, range: range, labelLength: label,
                                                                    segments: segments, openComments: openAtStart))
                }
            }
            let range = NSRange(location: start, length: out.length - start)
            out.addAttribute(.paragraphStyle, value: paragraphStyle, range: range)
            // How the pages may break round it (Word's keep-with-next; widow control, on unless turned off).
            if properties.keepNext == true { out.addAttribute(DocxLayout.keepWithNextKey, value: true, range: range) }
            if properties.widowControl == false { out.addAttribute(DocxLayout.linesAloneKey, value: true, range: range) }

            let contextual = properties.contextualSpacing ?? false
            // Word's rule: a paragraph that asks for it drops its own spacing next to one of the same style.
            if let before = previous, before.style == style {
                if contextual {
                    paragraphStyle.paragraphSpacingBefore = 0
                    out.addAttribute(.paragraphStyle, value: paragraphStyle, range: range)
                }
                if before.contextual, let earlier = out.attribute(.paragraphStyle, at: before.range.location,
                                                                  effectiveRange: nil) as? NSParagraphStyle {
                    let changed = earlier.mutableCopy() as! NSMutableParagraphStyle
                    changed.paragraphSpacing = 0
                    out.addAttribute(.paragraphStyle, value: changed, range: before.range)
                }
            }
            previous = (style, range, contextual)
        }

        func paragraphStyle(_ properties: ParagraphProperties, in textBlocks: [NSTextBlock]) -> NSMutableParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.alignment = switch properties.alignment ?? .left {
            case .left: .left
            case .center: .center
            case .right: .right
            case .justified: .justified
            }
            let left = CGFloat(properties.left ?? 0) / 20
            let first = CGFloat(properties.firstLine ?? 0) / 20
            style.headIndent = max(0, left)
            style.firstLineHeadIndent = max(0, left + first)
            style.tailIndent = -max(0, CGFloat(properties.right ?? 0) / 20)
            style.paragraphSpacingBefore = CGFloat(properties.before ?? 0) / 20
            style.paragraphSpacing = CGFloat(properties.after ?? 0) / 20
            if let line = properties.line, line > 0 {
                switch properties.lineRule ?? "auto" {
                case "exact":
                    style.minimumLineHeight = CGFloat(line) / 20
                    style.maximumLineHeight = CGFloat(line) / 20
                case "atLeast": style.minimumLineHeight = CGFloat(line) / 20
                default: style.lineHeightMultiple = CGFloat(line) / 240
                }
            }
            var stops = (properties.tabs ?? []).compactMap { stop -> NSTextTab? in
                let at = CGFloat(stop.position) / 20
                switch stop.kind {
                case .left: return NSTextTab(textAlignment: .left, location: at)
                case .center: return NSTextTab(textAlignment: .center, location: at)
                case .right: return NSTextTab(textAlignment: .right, location: at)
                case .decimal:
                    return NSTextTab(textAlignment: .right, location: at,
                                     options: [.columnTerminators: NSTextTab.columnTerminators(for: .current)])
                case .clear, .bar: return nil
                }
            }
            // A hanging first line (a number) tabs to where the rest of the paragraph starts, as Word does.
            if style.firstLineHeadIndent < style.headIndent,
               !stops.contains(where: { $0.location > style.firstLineHeadIndent && $0.location <= style.headIndent }) {
                stops.append(NSTextTab(textAlignment: .left, location: style.headIndent))
            }
            style.tabStops = stops.sorted { $0.location < $1.location }
            style.defaultTabInterval = CGFloat(document.defaultTab) / 20
            style.textBlocks = textBlocks
            return style
        }

        mutating func run(_ run: Run, paragraphStyle: String?) {
            if let change = run.change {
                switch markup {
                case .accepted: if !change.survivesAccepting { return }
                case .original: if change.survivesAccepting { return }
                case .all: break
                }
            }
            let properties = run.properties.over(document.styles.run(paragraphStyle: paragraphStyle,
                                                                     runStyle: run.properties.style))
            if properties.hidden ?? false { return }
            let change = markup == .all ? run.change : nil
            if !run.kind.isMarker {
                if let change {
                    if change != lastChange { changeCount += 1 }
                    if !authors.contains(change.author) { authors.append(change.author) }
                }
                lastChange = change
            }
            var attributes = attributes(properties, change: change, link: run.link)
            let before = out.length
            var isText = false
            defer {
                // Where it came from, so a place in it can be found in the document again.
                if let atom = run.atom, out.length > before {
                    segments.append(LaidParagraph.Segment(range: NSRange(location: before - paragraphStart,
                                                                         length: out.length - before),
                                                          atom: atom, isText: isText))
                }
            }
            switch run.kind {
            case .text(let text):
                let capitals = properties.caps ?? false || properties.smallCaps ?? false
                let shown = capitals && !run.isSymbol ? text.uppercased() : text
                isText = !run.isInsideAtom && shown.utf16.count == text.utf16.count
                out.append(NSAttributedString(string: shown, attributes: attributes))
            case .tab: out.append(NSAttributedString(string: "\t", attributes: attributes))
            case .lineBreak: out.append(NSAttributedString(string: "\u{2028}", attributes: attributes))
            // A form feed: the text system takes what follows to the next page.
            case .pageBreak: out.append(NSAttributedString(string: "\u{000C}", attributes: attributes))
            case .footnote(let id), .endnote(let id):
                let isFoot = run.kind == .footnote(id)
                let key = (isFoot ? "f" : "e") + id
                if noteNumbers[key] == nil {
                    if isFoot {
                        footnotesInOrder.append(id)
                        noteNumbers[key] = String(footnotesInOrder.count)
                    } else {
                        endnotesInOrder.append(id)
                        noteNumbers[key] = Numbering.format(endnotesInOrder.count, "lowerRoman")
                    }
                }
                attributes[DocxLayout.noteKey] = key
                out.append(NSAttributedString(string: noteNumbers[key] ?? "", attributes: superscript(attributes)))
            case .noteMark:
                out.append(NSAttributedString(string: currentNote ?? "", attributes: superscript(attributes)))
                // Word's notes have their own space after the number; one that hasn't is given one to read.
                if spaceAfterMark { out.append(NSAttributedString(string: " ", attributes: attributes)) }
            case .picture:
                attributes[.foregroundColor] = NSColor(srgbRed: 0.45, green: 0.45, blue: 0.45, alpha: 1)
                out.append(NSAttributedString(string: "[Picture]", attributes: attributes))
            case .commentStart(let id):
                if !openComments.contains(id) {
                    openComments.append(id)
                    commentStarts[id] = out.length
                }
            case .commentEnd(let id): close(id)
            case .fieldStart, .fieldEnd, .bookmarkStart, .bookmarkEnd: break
            }
        }

        mutating func close(_ id: String) {
            guard let start = commentStarts[id] else { return }
            openComments.removeAll { $0 == id }
            commentStarts[id] = nil
            let range = NSRange(location: start, length: out.length - start)
            // The runs were marked as they were laid out, with every comment open over them.
            commentRanges[id] = range
        }

        /// A note's number raised and made smaller, unless its style has done so already.
        func superscript(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            if attributes[.baselineOffset] as? CGFloat ?? 0 > 0 { return attributes }
            var raised = attributes
            let font = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: 12)
            raised[.font] = NSFontManager.shared.convert(font, toSize: font.pointSize * 0.65)
            raised[.baselineOffset] = font.pointSize * 0.35
            return raised
        }

        // MARK: Runs' attributes

        mutating func attributes(_ properties: RunProperties, change: Change?,
                                 link: String?) -> [NSAttributedString.Key: Any] {
            var attributes: [NSAttributedString.Key: Any] = [:]
            var size = CGFloat(properties.size ?? 20) / 2
            if size <= 0 { size = 10 }
            let small = properties.smallCaps ?? false && !(properties.caps ?? false)
            let raised = properties.verticalAlign == "superscript" || properties.verticalAlign == "subscript"
            let font = font(properties, size: size * (raised ? 2.0 / 3 : 1) * (small ? 0.8 : 1))
            attributes[.font] = font
            if properties.verticalAlign == "superscript" { attributes[.baselineOffset] = size / 3 }
            if properties.verticalAlign == "subscript" { attributes[.baselineOffset] = -size / 6 }
            attributes[.foregroundColor] = Self.color(properties.color) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
            if let underline = properties.underline, underline != "none" {
                attributes[.underlineStyle] = (underline == "double" ? NSUnderlineStyle.double :
                    underline.hasPrefix("thick") ? .thick : .single).rawValue
            }
            if properties.strike ?? false { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if properties.doubleStrike ?? false { attributes[.strikethroughStyle] = NSUnderlineStyle.double.rawValue }
            if let fill = properties.highlight.flatMap(Self.highlight) ?? Self.color(properties.shading) {
                attributes[.backgroundColor] = fill
            }
            if let link, let url = URL(string: link) { attributes[.link] = url }
            if let change {
                let index = authors.firstIndex(of: change.author) ?? 0
                let color = DocxLayout.color(forAuthorAt: index)
                attributes[.foregroundColor] = color
                attributes[DocxLayout.changeKey] = change.author
                attributes[DocxLayout.changeIdentityKey] = "\(change.kind)|\(change.author)|\(change.date ?? "")"
                switch change.kind {
                case .insertion:
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    attributes[.underlineColor] = color
                case .moveTo:
                    attributes[.underlineStyle] = NSUnderlineStyle.double.rawValue
                    attributes[.underlineColor] = color
                case .deletion:
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attributes[.strikethroughColor] = color
                case .moveFrom:
                    attributes[.strikethroughStyle] = NSUnderlineStyle.double.rawValue
                    attributes[.strikethroughColor] = color
                }
            }
            if !openComments.isEmpty {
                attributes[DocxLayout.commentKey] = openComments
                if attributes[.backgroundColor] == nil { attributes[.backgroundColor] = DocxLayout.commentFill }
            }
            return attributes
        }

        mutating func font(_ properties: RunProperties, size: CGFloat) -> NSFont {
            var name = properties.font
            if name == nil, let theme = properties.themeFont {
                name = theme.hasPrefix("major") ? document.majorFont : document.minorFont
            }
            let family = name ?? document.minorFont ?? "Times New Roman"
            let bold = properties.bold ?? false, italic = properties.italic ?? false
            let key = "\(family)|\(bold)|\(italic)|\(size)"
            if let font = fonts[key] { return font }
            let made = Self.font(family: family, bold: bold, italic: italic, size: size)
            fonts[key] = made
            return made
        }

        /// The document's font if this Mac has it, else the nearest that it has (Word's own fonts aren't on a Mac
        /// without Office).
        static func font(family: String, bold: Bool, italic: Bool, size: CGFloat) -> NSFont {
            let manager = NSFontManager.shared
            let stand: [String: String] = ["Calibri": "Helvetica Neue", "Calibri Light": "Helvetica Neue",
                                           "Aptos": "Helvetica Neue", "Aptos Display": "Helvetica Neue",
                                           "Segoe UI": "Helvetica Neue", "Tahoma": "Verdana",
                                           "Cambria": "Georgia", "Book Antiqua": "Palatino",
                                           "Palatino Linotype": "Palatino", "Garamond": "Baskerville",
                                           "Century Gothic": "Futura", "Century Schoolbook": "Georgia",
                                           "Bookman Old Style": "Georgia", "Constantia": "Georgia",
                                           "Franklin Gothic Book": "Helvetica Neue", "Symbol": "Times New Roman"]
            var traits: NSFontTraitMask = []
            if bold { traits.insert(.boldFontMask) }
            if italic { traits.insert(.italicFontMask) }
            for candidate in [family, stand[family], "Times New Roman"].compactMap({ $0 }) {
                guard let base = manager.font(withFamily: candidate, traits: [], weight: 5, size: size)
                        ?? NSFont(name: candidate, size: size) else { continue }
                var font = base
                if bold { font = manager.convert(font, toHaveTrait: .boldFontMask) }
                if italic { font = manager.convert(font, toHaveTrait: .italicFontMask) }
                return font
            }
            return NSFont.systemFont(ofSize: size)
        }

        static func color(_ hex: String?) -> NSColor? {
            guard let hex, hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
            return NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        }

        static func highlight(_ name: String) -> NSColor? {
            let named: [String: String] = ["yellow": "FFFF00", "green": "00FF00", "cyan": "00FFFF",
                                           "magenta": "FF00FF", "blue": "0000FF", "red": "FF0000",
                                           "darkBlue": "000080", "darkCyan": "008080", "darkGreen": "008000",
                                           "darkMagenta": "800080", "darkRed": "800000", "darkYellow": "808000",
                                           "darkGray": "808080", "lightGray": "C0C0C0", "black": "000000",
                                           "white": "FFFFFF"]
            return color(named[name])
        }

        // MARK: Tables and the notes' rule

        mutating func table(_ table: Table, in outer: [NSTextBlock]) {
            let text = NSTextTable()
            let columns = max(1, table.grid.count)
            text.numberOfColumns = columns
            text.collapsesBorders = true
            text.hidesEmptyCells = false
            let available = DocxLayout.textWidth(document.page)
            let total = CGFloat(table.grid.reduce(0, +)) / 20
            // Columns as the grid has them; a grid with no widths shares the page.
            let widths: [CGFloat] = total > 0 ? table.grid.map { CGFloat($0) / 20 }
                : Array(repeating: available / CGFloat(columns), count: columns)
            let borders = table.borders ?? document.styles.tableBorders(table.style)
                ?? (table.style == "TableGrid")
            // Where each row's cells sit in the grid, for merged cells' heights.
            var placed: [[(column: Int, cell: TableCell)]] = []
            for row in table.rows {
                var column = row.skipped
                var cells: [(Int, TableCell)] = []
                for cell in row.cells {
                    cells.append((column, cell))
                    column += cell.span
                }
                placed.append(cells)
            }
            for (rowIndex, row) in placed.enumerated() {
                for (column, cell) in row where column < columns {
                    if cell.merge == .continues { continue }
                    var rows = 1
                    if cell.merge == .starts {
                        while rowIndex + rows < placed.count,
                              placed[rowIndex + rows].contains(where: { $0.column == column && $0.cell.merge == .continues }) {
                            rows += 1
                        }
                    }
                    let span = min(cell.span, columns - column)
                    let block = NSTextTableBlock(table: text, startingRow: rowIndex, rowSpan: rows,
                                                 startingColumn: column, columnSpan: span)
                    let width = widths[column ..< column + span].reduce(0, +)
                    block.setWidth(5.4, type: .absoluteValueType, for: .padding, edge: .minX)
                    block.setWidth(5.4, type: .absoluteValueType, for: .padding, edge: .maxX)
                    block.setWidth(1, type: .absoluteValueType, for: .padding, edge: .minY)
                    block.setWidth(1, type: .absoluteValueType, for: .padding, edge: .maxY)
                    block.setContentWidth(max(12, width - 10.8), type: .absoluteValueType)
                    if borders {
                        block.setWidth(0.5, type: .absoluteValueType, for: .border)
                        block.setBorderColor(NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
                    }
                    if let fill = Self.color(cell.shading) { block.backgroundColor = fill }
                    let start = out.length
                    previous = nil
                    blocks(cell.blocks, in: outer + [block])
                    if out.length == start {
                        var empty = Paragraph()
                        empty.style = nil
                        paragraph([empty], in: outer + [block])
                    }
                }
            }
            previous = nil
        }

        /// The short rule above the notes, as Word draws above footnotes.
        mutating func separator() {
            let block = NSTextBlock()
            block.setContentWidth(144, type: .absoluteValueType)
            block.setWidth(0.75, type: .absoluteValueType, for: .border, edge: .minY)
            block.setBorderColor(NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), for: .minY)
            block.setWidth(18, type: .absoluteValueType, for: .margin, edge: .minY)
            let style = NSMutableParagraphStyle()
            style.textBlocks = [block]
            style.maximumLineHeight = 4
            out.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: style,
                                                                     .font: NSFont.systemFont(ofSize: 2)]))
            previous = nil
        }
    }
}
