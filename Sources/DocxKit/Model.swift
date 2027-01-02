import Foundation

/// A Word document as read: what it says and how it's laid out, in Word's own measures (twentieths of a
/// point, "twips", for lengths; half-points for type sizes), with the styles and numbering it refers to. Values only:
/// read off the main thread, laid out on it.
public struct DocxDocument: Sendable {
    public var body: [Block] = []
    /// Footnotes and endnotes by their ids (Word's separators left out).
    public var footnotes: [String: [Block]] = [:]
    public var endnotes: [String: [Block]] = [:]
    /// In the order comments.xml lists them, replies with their threads' ids.
    public var comments: [Comment] = []
    public var styles = Styles()
    public var numbering = Numbering()
    public var page = Page()
    /// The gap between default tab stops (settings.xml), half an inch unless it says otherwise.
    public var defaultTab = 720
    /// Whether Track Changes is on in the document's own settings.
    public var tracksChanges = false
    /// The theme's fonts, for runs that name them ("minorHAnsi"): headings' and body's.
    public var majorFont: String?
    public var minorFont: String?

    public init() {}
}

/// The first section's page: its size and margins (the rest of a document's sections are laid out on it too, for now).
public struct Page: Sendable, Equatable {
    public var width = 11906          // A4
    public var height = 16838
    public var top = 1440
    public var bottom = 1440
    public var left = 1440
    public var right = 1440
}

public enum Block: Sendable {
    case paragraph(Paragraph)
    case table(Table)
}

/// How tracked changes show: every change marked (as Word's All Markup), the text as it reads with them all accepted,
/// or as it read before them.
public enum MarkupMode: String, CaseIterable, Sendable {
    case all, accepted, original

    public var title: String {
        switch self {
        case .all: "All Markup"
        case .accepted: "No Markup"
        case .original: "Original"
        }
    }
}

/// Blocks as they read in a view of the tracked changes: a paragraph whose mark is gone in it (deleted, and changes
/// accepted; inserted, and rejected) runs on into the paragraph after it, as Word joins them. The paragraphs of each
/// joined one are given in order, the one whose mark is kept last.
public enum ShownBlock: Sendable {
    case paragraphs([Paragraph])
    case table(Table)
    /// Paragraphs that are gone in this view: their marks are gone and nothing in them shows, with no paragraph
    /// after them to join (before a table, or last). Word takes them out; they're given so that whatever keeps a
    /// place for every paragraph (a layout's, by ordinal) can keep theirs, empty.
    case gone([Paragraph])
}

extension Array where Element == Block {
    /// These blocks as they read with `markup`, paragraphs that join kept apart (for laying each out where it was).
    /// A paragraph joins only the paragraph right after it. One whose mark is gone with nothing after it to join (it
    /// comes before a table, or last) is gone when nothing in it shows either (`.gone`), and otherwise stays as it
    /// is: as Word does.
    public func shown(_ markup: MarkupMode) -> [ShownBlock] {
        var out: [ShownBlock] = []
        var joining: [Paragraph] = []
        for (index, block) in enumerated() {
            switch block {
            case .table(let table):
                out.append(.table(table))
            case .paragraph(let paragraph):
                joining.append(paragraph)
                let nextIsParagraph = if index + 1 < count, case .paragraph = self[index + 1] { true } else { false }
                guard paragraph.joinsNext(markup) else {
                    out.append(.paragraphs(joining))
                    joining = []
                    continue
                }
                if nextIsParagraph { continue }
                var gone: [Paragraph] = []
                while let last = joining.last, last.joinsNext(markup), last.showsNothing(markup) {
                    gone.insert(joining.removeLast(), at: 0)
                }
                if !joining.isEmpty { out.append(.paragraphs(joining)) }
                if !gone.isEmpty { out.append(.gone(gone)) }
                joining = []
            }
        }
        return out
    }

    /// These blocks as they read with `markup`, each set of paragraphs that join made one (`Paragraph(joining:)`),
    /// its ordinal the first's that shows anything (a clause deleted whole, run on into the next, isn't where it is).
    /// Paragraphs that are gone are left out.
    public func joined(_ markup: MarkupMode) -> [Block] {
        shown(markup).compactMap { shown in
            switch shown {
            case .paragraphs(let paragraphs):
                var joined = Paragraph(joining: paragraphs)
                joined.ordinal = paragraphs[paragraphs.firstShowing(markup)].ordinal
                return .paragraph(joined)
            case .table(let table): return .table(table)
            case .gone: return nil
            }
        }
    }
}

extension Array where Element == Paragraph {
    /// Which of paragraphs joined is where the joined one starts: the first in which anything shows (a clause deleted
    /// whole, run on into the next, isn't), or the first when none does.
    public func firstShowing(_ markup: MarkupMode) -> Int {
        firstIndex { !$0.showsNothing(markup) } ?? 0
    }
}

public struct Paragraph: Sendable {
    /// Its place among the body's paragraphs (tables' included), counted from 0; nil for a note's.
    public var ordinal: Int?
    public var style: String?
    public var properties = ParagraphProperties()
    /// The paragraph mark's own formatting (which the number takes, when the paragraph is numbered).
    public var markProperties = RunProperties()
    public var runs: [Run] = []
    /// A tracked change to the paragraph mark itself: a new paragraph made (inserted), or two joined (deleted).
    public var markChange: Change?

    public init() {}

    /// Paragraphs joined into one, as Word joins them when the marks between them go: their runs in order, with the
    /// formatting, style and number of the last, whose mark is the one kept. The ordinal is the first's, where the
    /// joined paragraph starts.
    public init(joining paragraphs: [Paragraph]) {
        self = paragraphs.last ?? Paragraph()
        ordinal = paragraphs.first?.ordinal
        runs = paragraphs.flatMap(\.runs)
    }

    /// Whether nothing in it shows with `markup`: all it holds is changes that are gone, or marks.
    public func showsNothing(_ markup: MarkupMode) -> Bool {
        runs.allSatisfy { run in run.kind.isMarker || (run.change.map { !$0.isShown(markup) } ?? false) }
    }

    /// Whether its mark is gone with `markup`, so it runs on into the next paragraph.
    public func joinsNext(_ markup: MarkupMode) -> Bool {
        markChange.map { !$0.isShown(markup) } ?? false
    }

    /// Its text as written (tracked deletions included, insertions too), for tests and quotations.
    public var text: String {
        runs.map { run in
            switch run.kind {
            case .text(let text): text
            case .tab: "\t"
            case .lineBreak, .pageBreak: "\n"
            default: ""
            }
        }.joined()
    }
}

/// A piece of a paragraph with one set of formatting: text, or a tab, a break, a note's reference, a comment's start
/// or end, a picture.
public struct Run: Sendable {
    public enum Kind: Sendable, Equatable {
        case text(String)
        case tab
        case lineBreak
        case pageBreak
        case footnote(String)
        case endnote(String)
        /// The note's own number, at the start of a footnote or endnote.
        case noteMark
        case commentStart(String)
        case commentEnd(String)
        case picture
        /// Where a field's result starts, with the field's instruction (" REF _Ref1 \h "), and where it ends. Its
        /// result is the runs between (the text Word last showed for it). A field can run over paragraphs.
        case fieldStart(String)
        case fieldEnd
        /// Where a bookmark starts, by its id and name ("_Ref1"), and where it ends, by its id.
        case bookmarkStart(id: String, name: String)
        case bookmarkEnd(String)

        /// A mark of where something starts or ends, with no text of its own.
        public var isMarker: Bool {
            switch self {
            case .commentStart, .commentEnd, .fieldStart, .fieldEnd, .bookmarkStart, .bookmarkEnd: true
            default: false
            }
        }
    }

    public var kind: Kind
    public var properties = RunProperties()
    public var change: Change?
    /// Where it comes from in its paragraph: the atom it is (`Walk.atoms`), for what's edited to be found again.
    public var atom: Int?
    /// Whether it's an inserted symbol, which capitals leave as it is (µ isn't the capital Μ).
    var isSymbol = false
    /// Whether its text is that of something inside its atom (an emoji's code, or the text under a ruby's
    /// reading), and not the atom's own.
    var isInsideAtom = false
    /// The address of a hyperlink it's in.
    public var link: String?

    public init(_ kind: Kind, properties: RunProperties = RunProperties(), change: Change? = nil, link: String? = nil) {
        self.kind = kind
        self.properties = properties
        self.change = change
        self.link = link
    }
}

/// A tracked change a run is part of.
public struct Change: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case insertion, deletion, moveFrom, moveTo }
    public var kind: Kind
    public var author: String
    public var date: String?

    public init(_ kind: Kind, author: String, date: String? = nil) {
        self.kind = kind
        self.author = author
        self.date = date
    }

    /// Whether the run is in the text once every change is accepted.
    public var survivesAccepting: Bool { kind == .insertion || kind == .moveTo }

    /// Whether what it changed is there with `markup`: always with every change marked, else as accepting or
    /// rejecting leaves it.
    public func isShown(_ markup: MarkupMode) -> Bool {
        switch markup {
        case .all: true
        case .accepted: survivesAccepting
        case .original: !survivesAccepting
        }
    }
}

public struct Table: Sendable {
    /// The widths of the grid's columns.
    public var grid: [Int] = []
    public var rows: [TableRow] = []
    public var style: String?
    /// Whether its cells have lines round them (its own borders, or its style's).
    public var borders: Bool?
    public var indent = 0
    public init() {}
}

public struct TableRow: Sendable {
    /// Grid columns left empty before its first cell.
    public var skipped = 0
    public var cells: [TableCell] = []
    public init() {}
}

public struct TableCell: Sendable {
    public enum Merge: Sendable, Equatable { case none, starts, continues }
    public var blocks: [Block] = []
    public var span = 1
    public var merge = Merge.none
    /// Its fill, as "RRGGBB".
    public var shading: String?
    public init() {}
}

public struct Comment: Sendable, Equatable {
    public var id: String
    public var author: String
    public var initials: String?
    public var date: String?
    /// Its paragraphs' text, joined by new lines.
    public var text: String
    /// The id Word gives its last paragraph (w14:paraId), by which replies point at it.
    public var paragraphID: String?
    /// The comment it replies to, if it's a reply.
    public var parent: String?
    /// Resolved.
    public var done = false

    public init(id: String, author: String, text: String) {
        self.id = id
        self.author = author
        self.text = text
    }
}

// MARK: Formatting

/// A paragraph's formatting where it's given: nil is "not said here", so a paragraph's own formatting can be laid
/// over its style's, and its style's over the document's defaults.
public struct ParagraphProperties: Sendable, Equatable {
    public enum Alignment: String, Sendable { case left, center, right, justified }
    public var alignment: Alignment?
    public var left: Int?
    public var right: Int?
    /// Positive: the first line further in; negative: hanging.
    public var firstLine: Int?
    public var before: Int?
    public var after: Int?
    /// With `lineRule` "auto", 240ths of a line (240 is single); otherwise twips.
    public var line: Int?
    public var lineRule: String?
    public var contextualSpacing: Bool?
    public var numbering: NumberingReference?
    public var tabs: [TabStop]?
    public var keepNext: Bool?
    /// Word's widow and orphan control: no first or last line of the paragraph alone on a page.
    public var widowControl: Bool?

    public init() {}

    /// These, with `under`'s where these say nothing.
    public func over(_ under: ParagraphProperties) -> ParagraphProperties {
        var merged = self
        merged.alignment = alignment ?? under.alignment
        merged.left = left ?? under.left
        merged.right = right ?? under.right
        merged.firstLine = firstLine ?? under.firstLine
        merged.before = before ?? under.before
        merged.after = after ?? under.after
        merged.line = line ?? under.line
        merged.lineRule = line != nil ? lineRule : under.lineRule
        merged.contextualSpacing = contextualSpacing ?? under.contextualSpacing
        merged.numbering = numbering ?? under.numbering
        // Tab stops add up through the styles (a "clear" stop takes one away).
        if let tabs, let theirs = under.tabs {
            let cleared = Set(tabs.filter { $0.kind == .clear }.map(\.position))
            let mine = Set(tabs.map(\.position))
            merged.tabs = (theirs.filter { !cleared.contains($0.position) && !mine.contains($0.position) }
                + tabs.filter { $0.kind != .clear }).sorted { $0.position < $1.position }
        } else {
            merged.tabs = (tabs ?? under.tabs)?.filter { $0.kind != .clear }
        }
        merged.keepNext = keepNext ?? under.keepNext
        merged.widowControl = widowControl ?? under.widowControl
        return merged
    }
}

public struct NumberingReference: Sendable, Equatable {
    public var id: String
    public var level: Int
    public init(id: String, level: Int) {
        self.id = id
        self.level = level
    }
}

public struct TabStop: Sendable, Equatable {
    public enum Kind: String, Sendable { case left, center, right, decimal, clear, bar }
    public var kind: Kind
    public var position: Int
    public init(_ kind: Kind, at position: Int) {
        self.kind = kind
        self.position = position
    }
}

public struct RunProperties: Sendable, Equatable {
    public var style: String?
    public var bold: Bool?
    public var italic: Bool?
    public var underline: String?
    public var strike: Bool?
    public var doubleStrike: Bool?
    /// "superscript" or "subscript".
    public var verticalAlign: String?
    /// Half-points.
    public var size: Int?
    /// A font's name, or the theme's ("minorHAnsi") as `themeFont`.
    public var font: String?
    public var themeFont: String?
    /// "RRGGBB", or "auto".
    public var color: String?
    public var highlight: String?
    public var shading: String?
    public var caps: Bool?
    public var smallCaps: Bool?
    public var hidden: Bool?

    public init() {}

    public func over(_ under: RunProperties) -> RunProperties {
        var merged = self
        merged.style = style ?? under.style
        merged.bold = bold ?? under.bold
        merged.italic = italic ?? under.italic
        merged.underline = underline ?? under.underline
        merged.strike = strike ?? under.strike
        merged.doubleStrike = doubleStrike ?? under.doubleStrike
        merged.verticalAlign = verticalAlign ?? under.verticalAlign
        merged.size = size ?? under.size
        // A font named here wins over a theme font further down, and the other way about.
        if font == nil, themeFont == nil {
            merged.font = under.font
            merged.themeFont = under.themeFont
        }
        merged.color = color ?? under.color
        merged.highlight = highlight ?? under.highlight
        merged.shading = shading ?? under.shading
        merged.caps = caps ?? under.caps
        merged.smallCaps = smallCaps ?? under.smallCaps
        merged.hidden = hidden ?? under.hidden
        return merged
    }
}

// MARK: Styles

public struct Style: Sendable {
    public enum Kind: String, Sendable { case paragraph, character, table, numbering }
    public var id: String
    public var kind: Kind
    public var name: String?
    public var basedOn: String?
    public var paragraph = ParagraphProperties()
    public var run = RunProperties()
    public var isDefault = false
    /// A table style's borders, if it says.
    public var tableBorders: Bool?
    /// Shown in Word's style gallery (qFormat); hidden from lists (semiHidden); Word's order for lists (uiPriority).
    public var quick = false
    public var hidden = false
    public var priority: Int?

    public init(id: String, kind: Kind) {
        self.id = id
        self.kind = kind
    }
}

public struct Styles: Sendable {
    public var paragraphDefaults = ParagraphProperties()
    public var runDefaults = RunProperties()
    public var byID: [String: Style] = [:]

    public init() {}

    /// The paragraph style a paragraph has when it names none (Normal).
    public var defaultParagraph: String? {
        byID.values.first { $0.kind == .paragraph && $0.isDefault }?.id
    }

    /// A style's chain, itself first, then what it's based on (a loop in a broken file is cut short).
    func chain(_ id: String?) -> [Style] {
        var out: [Style] = []
        var seen: Set<String> = []
        var next = id
        while let current = next, !seen.contains(current), let style = byID[current] {
            out.append(style)
            seen.insert(current)
            next = style.basedOn
        }
        return out
    }

    /// A paragraph style's formatting, with what it's based on and the document's defaults under it.
    public func paragraph(_ id: String?) -> ParagraphProperties {
        chain(id ?? defaultParagraph).reversed().reduce(paragraphDefaults) { $1.paragraph.over($0) }
    }

    /// A run's formatting from the styles: the defaults, the paragraph's style, then the run's character style.
    public func run(paragraphStyle: String?, runStyle: String?) -> RunProperties {
        let fromParagraph = chain(paragraphStyle ?? defaultParagraph).reversed().reduce(runDefaults) { $1.run.over($0) }
        return chain(runStyle).reversed().reduce(fromParagraph) { $1.run.over($0) }
    }

    public func tableBorders(_ id: String?) -> Bool? {
        chain(id).lazy.compactMap(\.tableBorders).first
    }
}
