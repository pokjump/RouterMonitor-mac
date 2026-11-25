import Foundation
import CLibXML2

/// Lightweight, safe wrapper around libxml2's HTML parser + XPath engine.
/// Matches the XPath and entity-decoding semantics of HtmlAgilityPack used in the original app.
public final class HTMLDocument {
    private let doc: htmlDocPtr

    public init?(html: String) {
        let utf8 = Array(html.utf8)
        let options = Int32(HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue)
        guard let parsed = utf8.withUnsafeBufferPointer({ buf -> htmlDocPtr? in
            let ptr = buf.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }
            return htmlReadMemory(ptr, Int32(buf.count), nil, "UTF-8", options)
        }) else {
            return nil
        }
        self.doc = parsed
    }

    deinit {
        xmlFreeDoc(doc)
    }

    public var rootNode: HTMLNode? {
        guard let root = xmlDocGetRootElement(doc) else { return nil }
        return HTMLNode(node: root, document: self)
    }

    public func selectNodes(_ xpath: String, from contextNode: HTMLNode? = nil) -> [HTMLNode] {
        guard let ctx = xmlXPathNewContext(doc) else { return [] }
        defer { xmlXPathFreeContext(ctx) }

        if let contextNode {
            ctx.pointee.node = contextNode.rawNode
        } else if let root = xmlDocGetRootElement(doc) {
            ctx.pointee.node = root
        }

        let resultObj: xmlXPathObjectPtr? = xpath.withCString { cstr in
            cstr.withMemoryRebound(to: xmlChar.self, capacity: xpath.utf8.count + 1) { xstr in
                xmlXPathEvalExpression(xstr, ctx)
            }
        }
        guard let obj = resultObj else { return [] }
        defer { xmlXPathFreeObject(obj) }

        guard let nodeSet = obj.pointee.nodesetval, nodeSet.pointee.nodeNr > 0, let tab = nodeSet.pointee.nodeTab else {
            return []
        }

        var nodes: [HTMLNode] = []
        nodes.reserveCapacity(Int(nodeSet.pointee.nodeNr))
        for i in 0..<Int(nodeSet.pointee.nodeNr) {
            if let ptr = tab[i] {
                nodes.append(HTMLNode(node: ptr, document: self))
            }
        }
        return nodes
    }

    public func selectSingleNode(_ xpath: String, from contextNode: HTMLNode? = nil) -> HTMLNode? {
        selectNodes(xpath, from: contextNode).first
    }
}

public final class HTMLNode {
    let rawNode: xmlNodePtr
    // Keep document alive as long as any node wrapper exists.
    private let document: HTMLDocument

    init(node: xmlNodePtr, document: HTMLDocument) {
        self.rawNode = node
        self.document = document
    }

    public var name: String {
        guard let cName = rawNode.pointee.name else { return "" }
        return String(cString: cName).lowercased()
    }

    public var innerText: String {
        guard let content = xmlNodeGetContent(rawNode) else { return "" }
        defer { rm_xmlFree(content) }
        return String(cString: content)
    }

    public func attribute(_ attrName: String) -> String? {
        let valuePtr: UnsafeMutablePointer<xmlChar>? = attrName.withCString { cstr in
            cstr.withMemoryRebound(to: xmlChar.self, capacity: attrName.utf8.count + 1) { xstr in
                xmlGetProp(rawNode, xstr)
            }
        }
        guard let valuePtr else { return nil }
        defer { rm_xmlFree(valuePtr) }
        return String(cString: valuePtr)
    }

    public func hasAttribute(_ attrName: String) -> Bool {
        let has: xmlAttrPtr? = attrName.withCString { cstr in
            cstr.withMemoryRebound(to: xmlChar.self, capacity: attrName.utf8.count + 1) { xstr in
                xmlHasProp(rawNode, xstr)
            }
        }
        return has != nil
    }

    public func selectNodes(_ xpath: String) -> [HTMLNode] {
        document.selectNodes(xpath, from: self)
    }

    public func selectSingleNode(_ xpath: String) -> HTMLNode? {
        document.selectSingleNode(xpath, from: self)
    }

    public func childElements(named tagName: String) -> [HTMLNode] {
        var result: [HTMLNode] = []
        let target = tagName.lowercased()
        var cur = rawNode.pointee.children
        while let node = cur {
            if node.pointee.type == XML_ELEMENT_NODE,
               let cName = node.pointee.name,
               String(cString: cName).lowercased() == target {
                result.append(HTMLNode(node: node, document: document))
            }
            cur = node.pointee.next
        }
        return result
    }

    public func nextElementSibling(named tagName: String) -> HTMLNode? {
        let target = tagName.lowercased()
        var cur = rawNode.pointee.next
        while let node = cur {
            if node.pointee.type == XML_ELEMENT_NODE,
               let cName = node.pointee.name,
               String(cString: cName).lowercased() == target {
                return HTMLNode(node: node, document: document)
            }
            cur = node.pointee.next
        }
        return nil
    }
}
