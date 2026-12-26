import Foundation
import Security

struct PurpleAccount {
    var name: String          // as Pidgin stores it, e.g. "user@example.com/"
    var jid: String           // bare
    var resource: String
    var password: String?
    var port: Int
    var connectServer: String?
}

struct ThemeInfo: Hashable {
    let name: String
    let title: String
}

/// Reads the user's existing Pidgin (libpurple) configuration in ~/.purple.
enum PurpleImport {
    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".purple")
    }

    static var smileysDirectory: URL { root.appendingPathComponent("smileys") }

    private static func document(_ file: String) -> XMLDocument? {
        try? XMLDocument(contentsOf: root.appendingPathComponent(file), options: [])
    }

    static func jabberAccounts() -> [PurpleAccount] {
        guard let doc = document("accounts.xml"),
              let nodes = try? doc.nodes(forXPath: "/account/account") else { return [] }
        return nodes.compactMap { node -> PurpleAccount? in
            guard let el = node as? XMLElement,
                  el.elements(forName: "protocol").first?.stringValue == "prpl-jabber",
                  let name = el.elements(forName: "name").first?.stringValue,
                  let jid = JID(name), jid.node != nil
            else { return nil }
            var port = 5222
            var server: String?
            for settings in el.elements(forName: "settings") where settings.attribute(forName: "ui") == nil {
                for s in settings.elements(forName: "setting") {
                    switch s.attribute(forName: "name")?.stringValue {
                    case "port": port = Int(s.stringValue ?? "") ?? 5222
                    case "connect_server": server = s.stringValue
                    default: break
                    }
                }
            }
            return PurpleAccount(
                name: name,
                jid: jid.bareString,
                resource: jid.resource ?? "",
                password: el.elements(forName: "password").first?.stringValue,
                port: port,
                connectServer: server?.isEmpty == true ? nil : server
            )
        }
    }

    /// Group chats saved in Pidgin's buddy list for the given account.
    static func chats(forAccountName name: String) -> [RoomBookmark] {
        guard let doc = document("blist.xml"),
              let nodes = try? doc.nodes(forXPath: "//chat[@proto='prpl-jabber']") else { return [] }
        let wantedBare = JID(name)?.bareString
        return nodes.compactMap { node -> RoomBookmark? in
            guard let el = node as? XMLElement,
                  let acct = el.attribute(forName: "account")?.stringValue,
                  JID(acct)?.bareString == wantedBare
            else { return nil }
            var comps: [String: String] = [:]
            for c in el.elements(forName: "component") {
                if let k = c.attribute(forName: "name")?.stringValue { comps[k] = c.stringValue ?? "" }
            }
            var autojoin = false
            for s in el.elements(forName: "setting") where s.attribute(forName: "name")?.stringValue == "gtk-autojoin" {
                autojoin = s.stringValue == "1"
            }
            guard let room = comps["room"], let server = comps["server"], !room.isEmpty else { return nil }
            let alias = el.elements(forName: "alias").first?.stringValue
            return RoomBookmark(
                jid: "\(room)@\(server)".lowercased(),
                alias: alias?.isEmpty == false ? alias! : room,
                nick: comps["handle"] ?? JID(name)?.node ?? "me",
                autojoin: autojoin
            )
        }
    }

    static func smileyThemes() -> [ThemeInfo] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: smileysDirectory, includingPropertiesForKeys: nil) else { return [] }
        return dirs.compactMap { dir in
            let theme = dir.appendingPathComponent("theme")
            guard let text = try? String(contentsOf: theme, encoding: .utf8) else { return nil }
            let title = text.components(separatedBy: .newlines)
                .first { $0.hasPrefix("Name=") }
                .map { String($0.dropFirst(5)) } ?? dir.lastPathComponent
            return ThemeInfo(name: dir.lastPathComponent, title: title)
        }.sorted { $0.title < $1.title }
    }

    /// Directory name of the smiley theme selected in Pidgin's preferences
    /// (Pidgin stores the theme's `Name=`, not its folder).
    static func preferredSmileyTheme() -> String? {
        guard let doc = document("prefs.xml"),
              let nodes = try? doc.nodes(forXPath: "//pref[@name='smileys']/pref[@name='theme']/@value"),
              let value = nodes.first?.stringValue
        else { return nil }
        let themes = smileyThemes()
        return themes.first { $0.title == value || $0.name == value }?.name
    }
}

enum Keychain {
    private static let service = "PidgOS XMPP"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func password(for account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func setPassword(_ password: String, for account: String) {
        SecItemDelete(query(account) as CFDictionary)
        guard !password.isEmpty else { return }
        var q = query(account)
        q[kSecValueData as String] = Data(password.utf8)
        q[kSecAttrLabel as String] = "PidgOS (\(account))"
        SecItemAdd(q as CFDictionary, nil)
    }
}
