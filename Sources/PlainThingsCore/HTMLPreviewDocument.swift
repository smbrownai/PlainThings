import Foundation
import libxml2

/// Prepare a display copy. WebKit separately enforces script, navigation, and resource policy.
public enum HTMLPreviewDocument {
    public static func render(_ source: String) throws -> String {
        try Task.checkCancellation()
        guard !source.isEmpty else { return "" }
        let options = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NOERROR.rawValue |
            HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_NONET.rawValue | HTML_PARSE_NODEFDTD.rawValue
        let document = source.utf8CString.withUnsafeBufferPointer { input in
            htmlReadMemory(input.baseAddress, Int32(input.count - 1), nil, "UTF-8", Int32(options))
        }
        guard let document else { throw PlainError("Unable to render this HTML.") }
        defer { xmlFreeDoc(document) }

        func makePassive(_ first: xmlNodePtr?) throws {
            var current = first
            while let node = current {
                try Task.checkCancellation()
                current = node.pointee.next
                guard node.pointee.type == XML_ELEMENT_NODE else { continue }
                switch String(cString: node.pointee.name).lowercased() {
                case "script", "iframe", "frame", "object", "embed", "link", "base", "meta":
                    xmlUnlinkNode(node)
                    xmlFreeNode(node)
                    continue
                case "input", "textarea", "select", "button", "fieldset":
                    xmlSetProp(node, "disabled", "disabled")
                case "a", "area":
                    xmlUnsetProp(node, "href")
                default: break
                }
                xmlUnsetProp(node, "contenteditable")
                xmlUnsetProp(node, "autofocus")
                try makePassive(node.pointee.children)
            }
        }
        let root = xmlDocGetRootElement(document)
        try makePassive(root)
        guard let buffer = xmlBufferCreate() else { throw PlainError("Unable to render this HTML.") }
        defer { xmlBufferFree(buffer) }
        // Preserve the document type and any top-level siblings.
        var node = document.pointee.children
        while let current = node {
            guard htmlNodeDump(buffer, document, current) >= 0 else { throw PlainError("Unable to render this HTML.") }
            node = current.pointee.next
        }
        return String(decoding: UnsafeBufferPointer(start: xmlBufferContent(buffer), count: Int(xmlBufferLength(buffer))), as: UTF8.self)
    }
}
