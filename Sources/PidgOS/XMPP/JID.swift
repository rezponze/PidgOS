import Foundation

struct JID: Hashable, CustomStringConvertible {
    var node: String?
    var domain: String
    var resource: String?

    init(node: String?, domain: String, resource: String? = nil) {
        self.node = node
        self.domain = domain
        self.resource = resource
    }

    init?(_ string: String) {
        var rest = Substring(string.trimmingCharacters(in: .whitespacesAndNewlines))
        var res: String?
        if let slash = rest.firstIndex(of: "/") {
            let r = String(rest[rest.index(after: slash)...])
            res = r.isEmpty ? nil : r
            rest = rest[..<slash]
        }
        if let at = rest.firstIndex(of: "@") {
            let n = String(rest[..<at]).lowercased()
            node = n.isEmpty ? nil : n
            domain = String(rest[rest.index(after: at)...]).lowercased()
        } else {
            node = nil
            domain = rest.lowercased()
        }
        guard !domain.isEmpty else { return nil }
        resource = res
    }

    var bare: JID { JID(node: node, domain: domain) }

    var bareString: String { node.map { "\($0)@\(domain)" } ?? domain }

    var description: String {
        resource.map { "\(bareString)/\($0)" } ?? bareString
    }
}
