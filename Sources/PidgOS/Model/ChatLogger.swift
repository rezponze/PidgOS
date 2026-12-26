import Foundation

/// Writes conversation logs exactly like Pidgin's HTML logger, into the same folder Pidgin uses:
/// ~/.purple/logs/jabber/<account>/<buddy or room.chat>/<YYYY-MM-DD.HHMMSS+ZZZZTZ>.html
/// so Pidgin's log viewer (and PidgOS) see one continuous history.
final class ChatLogger {
    static let shared = ChatLogger()

    private struct OpenLog {
        let url: URL
        let handle: FileHandle
    }

    private let queue = DispatchQueue(label: "pidgos.logger")
    private var open: [String: OpenLog] = [:]   // conversation id → current log file (main thread)

    static var logsRoot: URL {
        if let test = ProcessInfo.processInfo.environment["PIDGOS_LOG_ROOT"] { return URL(fileURLWithPath: test) }
        return PurpleImport.root.appendingPathComponent("logs/jabber")
    }

    private var account: JID? { ChatStore.shared.myJID }

    /// Pidgin escapes file names (purple_escape_filename): keep safe chars, %-encode the rest, lowercase hex.
    static func escapeFilename(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            let c = Character(UnicodeScalar(b))
            if c.isASCII && (c.isLetter || c.isNumber || "@-_.#".contains(c)) {
                out.append(c)
            } else {
                out += String(format: "%%%02x", b)
            }
        }
        return out
    }

    func shouldLog(_ conv: Conversation) -> Bool {
        let p = ChatPrefs.shared
        return conv.isGroup ? p.logChats : p.logIMs
    }

    func log(_ m: ChatMessage, in conv: Conversation) {
        guard shouldLog(conv), let account else { return }
        let line = Self.line(m)
        if open[conv.id] == nil {
            guard let started = start(conv, account: account) else { return }
            open[conv.id] = started
        }
        let handle = open[conv.id]!.handle
        queue.async { try? handle.write(contentsOf: Data(line.utf8)) }
    }

    /// Ends the current log for a conversation (writes Pidgin's footer). The next message starts a new file.
    func close(_ conv: Conversation) { close(id: conv.id) }

    func closeAll() {
        for id in Array(open.keys) { close(id: id) }
        queue.sync {}
    }

    private func close(id: String) {
        guard let log = open.removeValue(forKey: id) else { return }
        queue.async {
            try? log.handle.write(contentsOf: Data("</p>\n</body>\n</html>\n".utf8))
            try? log.handle.close()
        }
    }

    private func start(_ conv: Conversation, account: JID) -> OpenLog? {
        let other = conv.isGroup ? conv.id + ".chat" : conv.id
        let dir = Self.logsRoot
            .appendingPathComponent(Self.escapeFilename(account.bareString.lowercased()))
            .appendingPathComponent(Self.escapeFilename(other.lowercased()))
        let now = time(nil)
        var url = dir.appendingPathComponent(Self.strftime("%Y-%m-%d.%H%M%S%z%Z", now) + ".html")
        if FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(Self.strftime("%Y-%m-%d.%H%M%S%z%Z", now) + "-\(Int.random(in: 1...999)).html")
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let pidginAccount = "\(account.bareString)/"   // how Pidgin names the account
            let title = "Conversation with \(conv.id) at \(Self.strftime("%a %b %e %H:%M:%S %Y", now)) on \(pidginAccount) (jabber)"
            let header = "<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01//EN\" \"http://www.w3.org/TR/html4/strict.dtd\">"
                + "<html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=utf-8\">"
                + "<title>\(Self.escape(title))</title></head><body><h1>\(Self.escape(title))</h1><p>\n"
            guard FileManager.default.createFile(atPath: url.path, contents: Data(header.utf8)) else { return nil }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            return OpenLog(url: url, handle: handle)
        } catch {
            return nil
        }
    }

    // MARK: Formatting (matches libpurple's html_logger_write)

    private static func strftime(_ format: String, _ t: time_t) -> String {
        var t = t
        var tmv = tm()
        localtime_r(&t, &tmv)
        var buf = [Int8](repeating: 0, count: 128)
        let n = Darwin.strftime(&buf, buf.count, format, &tmv)
        return String(decoding: buf[0..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// "(HH:MM:SS)", or "(MM/DD/YY HH:MM:SS)" for messages that are older than 20 minutes (room history, offline).
    private static func timestamp(_ d: Date) -> String {
        let t = time_t(d.timeIntervalSince1970)
        let old = Date().timeIntervalSince(d) > 20 * 60
        return "(" + strftime(old ? "%m/%d/%y %H:%M:%S" : "%H:%M:%S", t) + ")"
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Message text as Pidgin logs it: escaped, links as <a>, newlines as <br/>.
    private static func bodyHTML(_ text: String) -> String {
        let ns = text as NSString
        var out = ""
        var pos = 0
        for m in linkDetector?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            guard let url = m.url, ["http", "https", "ftp", "mailto", "xmpp"].contains(url.scheme?.lowercased() ?? "") else { continue }
            out += escape(ns.substring(with: NSRange(location: pos, length: m.range.location - pos)))
            let shown = escape(ns.substring(with: m.range))
            out += "<a href=\"\(escape(url.absoluteString))\">\(shown)</a>"
            pos = m.range.location + m.range.length
        }
        out += escape(ns.substring(from: pos))
        return out.replacingOccurrences(of: "\r\n", with: "<br/>").replacingOccurrences(of: "\n", with: "<br/>")
    }

    static func line(_ m: ChatMessage) -> String {
        let ts = "<span style=\"font-size: smaller\">\(timestamp(m.date))</span>"
        let nick = escape(m.nick)
        switch m.kind {
        case .system:
            return "\(ts)<b> \(bodyHTML(m.body))</b><br>\n"
        case .error:
            return "<span style=\"color: #FF0000\">\(ts)<b> \(bodyHTML(m.body))</b></span><br>\n"
        case .incoming, .outgoing:
            if m.body.hasPrefix("/me ") {
                return "<span style=\"color: #062585\">\(ts) <b>***\(nick)</b></span> \(bodyHTML(String(m.body.dropFirst(4))))<br>\n"
            }
            let color = m.kind == .outgoing ? "#16569E" : "#A82F2F"
            return "<span style=\"color: \(color)\">\(ts) <b>\(nick):</b></span> \(bodyHTML(m.body))<br>\n"
        }
    }
}
