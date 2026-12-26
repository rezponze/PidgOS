import Foundation

/// Minimal mutable XML element tree used for XMPP stanzas.
final class XElement {
    enum Node {
        case element(XElement)
        case text(String)
    }

    var name: String
    var attrs: [String: String]
    var nodes: [Node] = []

    init(_ name: String, _ attrs: [String: String] = [:], _ kids: [XElement] = [], text: String? = nil) {
        self.name = name
        self.attrs = attrs
        self.nodes = kids.map { .element($0) }
        if let text { nodes.append(.text(text)) }
    }

    /// Element name without namespace prefix (`stream:features` -> `features`).
    var localName: String {
        if let idx = name.lastIndex(of: ":") { return String(name[name.index(after: idx)...]) }
        return name
    }

    var xmlns: String? { attrs["xmlns"] }

    var elements: [XElement] {
        nodes.compactMap { if case .element(let e) = $0 { return e } else { return nil } }
    }

    func child(_ name: String, ns: String? = nil) -> XElement? {
        elements.first { ($0.localName == name || $0.name == name) && (ns == nil || $0.xmlns == ns) }
    }

    func children(_ name: String, ns: String? = nil) -> [XElement] {
        elements.filter { ($0.localName == name || $0.name == name) && (ns == nil || $0.xmlns == ns) }
    }

    func child(ns: String) -> XElement? { elements.first { $0.xmlns == ns } }

    var text: String {
        nodes.map { if case .text(let t) = $0 { return t } else { return "" } }.joined()
    }

    @discardableResult
    func add(_ e: XElement) -> XElement {
        nodes.append(.element(e))
        return e
    }

    var xml: String {
        var s = "<" + name
        for (k, v) in attrs.sorted(by: { $0.key < $1.key }) {
            s += " \(k)='\(XMLText.escapeAttr(v))'"
        }
        if nodes.isEmpty { return s + "/>" }
        s += ">"
        for n in nodes {
            switch n {
            case .element(let e): s += e.xml
            case .text(let t): s += XMLText.escape(t)
            }
        }
        return s + "</\(name)>"
    }
}

enum XMLText {
    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.append(c)
            }
        }
        return out
    }

    static func escapeAttr(_ s: String) -> String {
        escape(s).replacingOccurrences(of: "'", with: "&apos;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "&", let semi = s[i...].firstIndex(of: ";"), s.distance(from: i, to: semi) <= 10 {
                let ent = s[s.index(after: i)..<semi]
                var rep: String?
                switch ent {
                case "lt": rep = "<"
                case "gt": rep = ">"
                case "amp": rep = "&"
                case "quot": rep = "\""
                case "apos": rep = "'"
                default:
                    if ent.hasPrefix("#x") || ent.hasPrefix("#X"), let v = UInt32(ent.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) {
                        rep = String(Character(u))
                    } else if ent.hasPrefix("#"), let v = UInt32(ent.dropFirst()), let u = Unicode.Scalar(v) {
                        rep = String(Character(u))
                    }
                }
                if let rep {
                    out += rep
                    i = s.index(after: semi)
                    continue
                }
            }
            out.append(c)
            i = s.index(after: i)
        }
        return out
    }
}

/// Incremental XML tokenizer for an XMPP stream. Emits the stream header,
/// each complete top-level stanza, and the stream close.
final class XMLStreamParser {
    enum Event {
        case streamOpen([String: String])
        case stanza(XElement)
        case streamClose
    }

    struct ParseError: Error, CustomStringConvertible {
        let description: String
    }

    private var buf: [UInt8] = []
    private var stack: [XElement] = []

    func reset() {
        buf.removeAll()
        stack.removeAll()
    }

    func feed(_ data: Data) throws -> [Event] {
        buf.append(contentsOf: data)
        var events: [Event] = []
        var i = 0
        let n = buf.count
        let lt = UInt8(ascii: "<")

        parse: while i < n {
            if buf[i] != lt {
                guard let next = index(of: lt, from: i) else { break parse }
                if let top = stack.last {
                    let raw = String(decoding: buf[i..<next], as: UTF8.self)
                    top.nodes.append(.text(XMLText.decode(raw)))
                }
                i = next
                continue
            }
            guard i + 1 < n else { break parse }
            let c1 = buf[i + 1]
            if c1 == UInt8(ascii: "?") {
                guard let end = index(of: Array("?>".utf8), from: i + 2) else { break parse }
                i = end + 2
                continue
            }
            if c1 == UInt8(ascii: "!") {
                if hasPrefix("<!--", at: i) {
                    guard let end = index(of: Array("-->".utf8), from: i + 4) else { break parse }
                    i = end + 3
                    continue
                }
                if hasPrefix("<![CDATA[", at: i) {
                    guard let end = index(of: Array("]]>".utf8), from: i + 9) else { break parse }
                    if let top = stack.last {
                        top.nodes.append(.text(String(decoding: buf[(i + 9)..<end], as: UTF8.self)))
                    }
                    i = end + 3
                    continue
                }
                if n - i < 9 { break parse }
                throw ParseError(description: "unsupported markup declaration")
            }
            guard let gt = tagEnd(from: i + 1) else { break parse }
            let raw = String(decoding: buf[(i + 1)..<gt], as: UTF8.self)
            i = gt + 1

            if raw.hasPrefix("/") {
                let name = raw.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
                if stack.isEmpty {
                    if name == "stream" || name.hasSuffix(":stream") { events.append(.streamClose) }
                    continue
                }
                let el = stack.removeLast()
                if stack.isEmpty { events.append(.stanza(el)) }
                continue
            }

            var body = Substring(raw)
            var selfClosing = false
            if body.hasSuffix("/") {
                selfClosing = true
                body = body.dropLast()
            }
            let (name, attrs) = Self.parseTag(body)
            if stack.isEmpty && !selfClosing && (name == "stream" || name.hasSuffix(":stream")) {
                events.append(.streamOpen(attrs))
                continue
            }
            let el = XElement(name, attrs)
            if let parent = stack.last { parent.nodes.append(.element(el)) }
            if selfClosing {
                if stack.isEmpty { events.append(.stanza(el)) }
            } else {
                stack.append(el)
            }
        }
        buf.removeFirst(i)
        return events
    }

    private func index(of byte: UInt8, from: Int) -> Int? {
        var j = from
        while j < buf.count {
            if buf[j] == byte { return j }
            j += 1
        }
        return nil
    }

    private func index(of seq: [UInt8], from: Int) -> Int? {
        guard !seq.isEmpty, buf.count >= seq.count else { return nil }
        var j = from
        while j + seq.count <= buf.count {
            if buf[j] == seq[0] {
                var ok = true
                for k in 1..<seq.count where buf[j + k] != seq[k] {
                    ok = false
                    break
                }
                if ok { return j }
            }
            j += 1
        }
        return nil
    }

    private func hasPrefix(_ s: String, at i: Int) -> Bool {
        let p = Array(s.utf8)
        guard i + p.count <= buf.count else { return false }
        for k in 0..<p.count where buf[i + k] != p[k] { return false }
        return true
    }

    /// Finds the `>` that ends a tag, ignoring any inside quoted attribute values.
    private func tagEnd(from: Int) -> Int? {
        var quote: UInt8 = 0
        var j = from
        while j < buf.count {
            let b = buf[j]
            if quote != 0 {
                if b == quote { quote = 0 }
            } else if b == UInt8(ascii: "\"") || b == UInt8(ascii: "'") {
                quote = b
            } else if b == UInt8(ascii: ">") {
                return j
            }
            j += 1
        }
        return nil
    }

    static func parseTag(_ s: Substring) -> (String, [String: String]) {
        let c = Array(s)
        var i = 0
        while i < c.count && !c[i].isWhitespace { i += 1 }
        let name = String(c[0..<i])
        var attrs: [String: String] = [:]
        while i < c.count {
            while i < c.count && c[i].isWhitespace { i += 1 }
            let ks = i
            while i < c.count && c[i] != "=" && !c[i].isWhitespace { i += 1 }
            let key = String(c[ks..<i])
            if key.isEmpty { break }
            while i < c.count && c[i] != "=" { i += 1 }
            i += 1
            while i < c.count && c[i].isWhitespace { i += 1 }
            guard i < c.count, c[i] == "\"" || c[i] == "'" else { break }
            let q = c[i]
            i += 1
            let vs = i
            while i < c.count && c[i] != q { i += 1 }
            attrs[key] = XMLText.decode(String(c[vs..<min(i, c.count)]))
            i += 1
        }
        return (name, attrs)
    }
}
