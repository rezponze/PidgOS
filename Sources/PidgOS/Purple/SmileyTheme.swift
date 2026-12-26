import Foundation

struct Smiley: Identifiable, Hashable {
    var id: String { file }
    let file: String
    let url: URL
    var shortcuts: [String]
    var hidden: Bool
}

/// A Pidgin smiley theme: a directory with a `theme` file such as
///
///     Name=gsf emote pack
///     Icon=emot-smug.gif
///     [default]
///     emot-beer.gif :beer:
///     ! hidden.gif :secret:
final class SmileyTheme {
    let name: String
    let directory: URL
    private(set) var title = ""
    private(set) var author = ""
    private(set) var details = ""
    private(set) var iconFile: String?
    private(set) var smileys: [Smiley] = []

    private var byShortcut: [String: Smiley] = [:]
    private var lengths: [Int] = []
    private var firstChars: Set<Character> = []
    /// Every (shortcut, smiley) pair, sorted by shortcut, for autocompletion.
    private(set) var allShortcuts: [(String, Smiley)] = []

    enum Segment {
        case text(String)
        case smiley(Smiley, String)
    }

    init?(directory: URL) {
        let themeFile = directory.appendingPathComponent("theme")
        guard let data = try? Data(contentsOf: themeFile) else { return nil }
        let contents = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        self.directory = directory
        self.name = directory.lastPathComponent
        parse(contents)
        if smileys.isEmpty { return nil }
    }

    var iconURL: URL? { iconFile.map { directory.appendingPathComponent($0) } }

    private func parse(_ contents: String) {
        let fm = FileManager.default
        var section: String?
        var order: [String] = []
        var map: [String: Smiley] = [:]
        var sectionsSeen: Set<String> = []
        let wanted: Set<String> = ["default", "xmpp", "jabber"]

        for rawLine in contents.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                section = String(line.dropFirst().dropLast()).lowercased()
                sectionsSeen.insert(section!)
                continue
            }
            guard let sec = section else {
                if let eq = line.firstIndex(of: "=") {
                    let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                    let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                    switch key {
                    case "name": title = value
                    case "author": author = value
                    case "description": details = value
                    case "icon": iconFile = value
                    default: break
                    }
                }
                continue
            }
            guard wanted.contains(sec) else { continue }
            var hidden = false
            if line.hasPrefix("!") {
                hidden = true
                line = line.dropFirst().trimmingCharacters(in: .whitespaces)
            }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2 else { continue }
            let file = parts[0]
            let shortcuts = parts.dropFirst().map { XMLText.decode($0) }
            if var existing = map[file] {
                existing.shortcuts.append(contentsOf: shortcuts.filter { !existing.shortcuts.contains($0) })
                existing.hidden = existing.hidden && hidden
                map[file] = existing
            } else {
                let url = directory.appendingPathComponent(file)
                guard fm.fileExists(atPath: url.path) else { continue }
                map[file] = Smiley(file: file, url: url, shortcuts: shortcuts, hidden: hidden)
                order.append(file)
            }
        }
        if title.isEmpty { title = name }
        smileys = order.compactMap { map[$0] }

        var lens = Set<Int>()
        for s in smileys {
            for sc in s.shortcuts where byShortcut[sc] == nil {
                byShortcut[sc] = s
                lens.insert(sc.count)
                if let f = sc.first { firstChars.insert(f) }
            }
        }
        lengths = lens.sorted(by: >)
        allShortcuts = byShortcut.map { ($0.key, $0.value) }.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    /// Splits text into plain runs and smileys, preferring the longest shortcut at each position (like Pidgin).
    func segments(_ text: String) -> [Segment] {
        let chars = Array(text)
        var out: [Segment] = []
        var buffer = ""
        var i = 0
        while i < chars.count {
            var matched = false
            if firstChars.contains(chars[i]) {
                for len in lengths where i + len <= chars.count {
                    let candidate = String(chars[i..<(i + len)])
                    if let s = byShortcut[candidate] {
                        if !buffer.isEmpty {
                            out.append(.text(buffer))
                            buffer = ""
                        }
                        out.append(.smiley(s, candidate))
                        i += len
                        matched = true
                        break
                    }
                }
            }
            if !matched {
                buffer.append(chars[i])
                i += 1
            }
        }
        if !buffer.isEmpty { out.append(.text(buffer)) }
        return out
    }

    func completions(for prefix: String, limit: Int = 30) -> [(String, Smiley)] {
        guard !prefix.isEmpty else { return [] }
        let p = prefix.lowercased()
        var result: [(String, Smiley)] = []
        var seen = Set<String>()
        for (sc, s) in allShortcuts where sc.lowercased().hasPrefix(p) && !s.hidden && !seen.contains(s.file) {
            result.append((sc, s))
            seen.insert(s.file)
            if result.count >= limit { break }
        }
        return result
    }
}
