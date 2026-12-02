import Foundation

/// An element of a Word part. Foundation's XML tree is the one kind today; the rules in `Walk` are written against
/// this, so another way of reading the XML (a scan of the bytes, say, to find where each paragraph lies) can follow
/// them too.
protocol WordNode {
    associatedtype Node: WordNode where Node.Node == Node
    var localName: String? { get }
    /// In Word's main namespace.
    var isWord: Bool { get }
    var elements: [Node] { get }
}

extension XMLElement: WordNode {
    typealias Node = XMLElement
}

/// The one set of rules for what's a paragraph of the body and what's a run of a paragraph, and in what order, so that
/// anything that walks a document the same way agrees on what paragraph n and atom n are.
enum Walk {
    /// What a paragraph's runs can sit in (a change, a hyperlink, a field, custom XML…); content controls too, by way of
    /// their content.
    static let inlineContainers: Set<String> = ["ins", "del", "moveFrom", "moveTo", "hyperlink", "smartTag", "customXml",
                                                "fldSimple", "dir", "bdo"]
    /// What a body's (or a cell's) paragraphs and tables can sit in.
    static let blockContainers: Set<String> = ["customXml", "ins", "moveTo", "smartTag"]

    /// A block container's children as the reader reads them: paragraphs, tables, and what's inside content controls
    /// and the containers above.
    static func blocks<N: WordNode>(in container: N) -> [N] where N.Node == N {
        var out: [N] = []
        for element in container.elements where element.isWord {
            switch element.localName {
            case "p", "tbl", "sectPr": out.append(element)
            case "sdt": if let content = element.elements.first(where: { $0.isWord && $0.localName == "sdtContent" }) {
                out += blocks(in: content)
            }
            case let name? where blockContainers.contains(name): out += blocks(in: element)
            default: break
            }
        }
        return out
    }

    /// A table's rows, or a row's cells: directly in it, or in content controls or custom XML.
    static func gather<N: WordNode>(_ name: String, in container: N) -> [N] where N.Node == N {
        var out: [N] = []
        for child in container.elements where child.isWord {
            switch child.localName {
            case name: out.append(child)
            case "sdt": if let content = child.elements.first(where: { $0.isWord && $0.localName == "sdtContent" }) {
                out += gather(name, in: content)
            }
            case "customXml": out += gather(name, in: child)
            default: break
            }
        }
        return out
    }

    /// Every paragraph of the body, tables' included, in the order they're read. Without recursion: a table's blocks
    /// take its place in the list still to read, so tables nested thousands deep (a hostile file) can't overflow the
    /// stack of a thread that isn't the main one.
    static func paragraphs<N: WordNode>(in body: N) -> [N] where N.Node == N {
        var out: [N] = []
        var pending: [N] = blocks(in: body).reversed()
        while let block = pending.popLast() {
            switch block.localName {
            case "p": out.append(block)
            case "tbl": pending += tableBlocks(block).reversed()
            default: break
            }
        }
        return out
    }

    /// A table's blocks, cell by cell in reading order (a table inside a cell is one block).
    static func tableBlocks<N: WordNode>(_ table: N) -> [N] where N.Node == N {
        gather("tr", in: table).flatMap { row in gather("tc", in: row).flatMap { blocks(in: $0) } }
    }

    /// A paragraph's runs, in order, through the containers runs sit in.
    static func runs<N: WordNode>(in container: N) -> [N] where N.Node == N {
        var out: [N] = []
        for element in container.elements where element.isWord {
            switch element.localName {
            case "r": out.append(element)
            case "sdt": if let content = element.elements.first(where: { $0.isWord && $0.localName == "sdtContent" }) {
                out += runs(in: content)
            }
            case let name? where inlineContainers.contains(name): out += runs(in: element)
            default: break
            }
        }
        return out
    }

    /// A paragraph's atoms: every element inside each of its runs but their formatting (text, a tab, a break, a note's
    /// reference, a field's mark…), in order. A place in a paragraph is an atom and an offset in it.
    static func atoms<N: WordNode>(in paragraph: N) -> [N] where N.Node == N {
        runs(in: paragraph).flatMap(contents)
    }

    /// What a run holds, its formatting left out.
    static func contents<N: WordNode>(of run: N) -> [N] where N.Node == N {
        run.elements.filter { !($0.isWord && $0.localName == "rPr") }
    }
}
