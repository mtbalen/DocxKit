import Foundation

/// The part of an XML tree the reader uses. Word's text, including a run of nothing but
/// spaces, is in leaf elements. XMLParser can deliver one run in several pieces.
final class WordElement: WordNode {
    let localName: String?
    let uri: String?
    fileprivate(set) var elements: [WordElement] = []
    fileprivate(set) var text = ""

    fileprivate struct Attribute: Hashable {
        let name: String
        let uri: String?
    }
    fileprivate var attributes: [Attribute: String] = [:]

    fileprivate init(_ name: String, uri: String?) {
        localName = name
        self.uri = uri
    }

    func attribute(_ name: String, uri: String? = nil) -> String? {
        attributes[Attribute(name: name, uri: uri)]
    }

    static func read(_ data: Data) throws -> WordElement {
        let tree = PartTree()
        let parser = XMLParser(data: data)
        parser.delegate = tree
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), parser.parserError == nil, tree.stack.isEmpty else {
            throw DocxError.unreadable("a part isn't well-formed XML")
        }
        guard let root = tree.root else { throw DocxError.unreadable("a part is empty") }
        return root
    }
}

private final class PartTree: NSObject, XMLParserDelegate {
    var root: WordElement?
    var stack: [WordElement] = []

    // XMLParser resolves element names, but gives attributes by qualified name. A nested
    // element may temporarily give the same prefix another meaning.
    private var namespaces: [String: [String]] = [:]

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI uri: String) {
        namespaces[prefix, default: []].append(uri)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = namespaces[prefix]?.popLast()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI uri: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard stack.count < DocxReader.maxNesting else { parser.abortParsing(); return }
        let element = WordElement(name, uri: uri)
        for (key, value) in attributes {
            let parts = key.split(separator: ":", maxSplits: 1)
            if parts.count == 2 {
                guard let namespace = namespaces[String(parts[0])]?.last else { continue }
                element.attributes[.init(name: String(parts[1]), uri: namespace)] = value
            } else {
                // The default namespace never applies to an unprefixed attribute.
                element.attributes[.init(name: key, uri: nil)] = value
            }
        }
        if let parent = stack.last { parent.elements.append(element) } else { root = element }
        stack.append(element)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        stack.last?.text.append(String(decoding: data, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
    }
}
