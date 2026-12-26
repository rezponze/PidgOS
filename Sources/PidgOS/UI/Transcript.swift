import AppKit
import SwiftUI
import WebKit

/// Renders chat messages to HTML, Pidgin-style: "(12:34:56) nick: message", smileys inline.
enum MessageRenderer {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)


    static func html(_ m: ChatMessage, theme: SmileyTheme?) -> String {
        let ts = Calendar.current.isDateInToday(m.date) ? timeFormatter.string(from: m.date) : dateTimeFormatter.string(from: m.date)
        let tsHTML = "<span class='ts'>(\(ts))</span> "
        switch m.kind {
        case .system:
            return "<div class='msg sys'>\(tsHTML)\(body(m.body, theme: theme))</div>"
        case .error:
            return "<div class='msg err'>\(tsHTML)\(body(m.body, theme: theme))</div>"
        case .incoming, .outgoing:
            var classes = ["msg", m.kind == .outgoing ? "out" : "in"]
            if m.history { classes.append("hist") }
            if m.mention { classes.append("mention") }
            let color = m.colorizeNick ? " class='nick nc\(m.nickSlot ?? NickColors.preferred(m.nick))'" : " class='nick'"
            let nick = XMLText.escape(m.nick)
            if m.body.hasPrefix("/me ") {
                classes.append("action")
                let text = body(String(m.body.dropFirst(4)), theme: theme)
                return "<div class='\(classes.joined(separator: " "))'>\(tsHTML)<span\(color)>***\(nick)</span> \(text)</div>"
            }
            return "<div class='\(classes.joined(separator: " "))'>\(tsHTML)<span\(color)>\(nick):</span> <span class='body'>\(body(m.body, theme: theme))</span></div>"
        }
    }

    /// Linkifies URLs and substitutes smileys everywhere else.
    static func body(_ text: String, theme: SmileyTheme?) -> String {
        let ns = text as NSString
        var out = ""
        var cursor = 0
        let matches = linkDetector?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []
        for match in matches {
            guard let url = match.url, ["http", "https", "ftp", "mailto", "xmpp"].contains(url.scheme?.lowercased() ?? "") else { continue }
            if match.range.location > cursor {
                out += plain(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), theme: theme)
            }
            let shown = ns.substring(with: match.range)
            out += "<a href='\(XMLText.escapeAttr(url.absoluteString))'>\(XMLText.escape(shown))</a>"
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length { out += plain(ns.substring(from: cursor), theme: theme) }
        return out
    }

    private static func plain(_ text: String, theme: SmileyTheme?) -> String {
        guard let theme else { return escapeLines(text) }
        return theme.segments(text).map { seg in
            switch seg {
            case .text(let t): return escapeLines(t)
            case .smiley(let s, let shortcut):
                let alt = XMLText.escapeAttr(shortcut)
                return "<img class='smiley' src='\(smileyURL(s))' alt='\(alt)' title='\(alt)' onload='stick()'>"
            }
        }.joined()
    }

    static func smileyURL(_ s: Smiley) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return "smiley://theme/" + (s.file.addingPercentEncoding(withAllowedCharacters: allowed) ?? s.file)
    }

    private static func escapeLines(_ t: String) -> String {
        XMLText.escape(t).replacingOccurrences(of: "\n", with: "<br>")
    }

    static func page(maxSmiley: Int, content: String) -> String {
        """
        <!DOCTYPE html><html><head><meta charset='utf-8'><style>
        :root { color-scheme: light dark; --in: #a82f2f; --out: #16569e; }
        @media (prefers-color-scheme: dark) { :root { --in: #e57373; --out: #6fa8ff; } }
        \(NickColors.css)
        body { font: 13px -apple-system, 'Helvetica Neue', sans-serif; margin: 6px 8px; word-wrap: break-word; overflow-wrap: anywhere; }
        .msg { margin: 1px 0; line-height: 1.4; }
        .ts { color: #8a8a8a; font-size: 11px; }
        .nick { font-weight: 600; }
        .in .nick { color: var(--in); }
        .out .nick { color: var(--out); }
        .sys { color: #888; font-size: 12px; }
        .err { color: #d0302f; font-weight: 500; }
        .hist { opacity: .6; }
        .mention { background: rgba(255, 196, 0, .22); border-radius: 3px; }
        .action .nick { font-weight: 600; }
        .action { font-style: italic; }
        img.smiley { vertical-align: middle; max-height: \(maxSmiley)px; max-width: \(maxSmiley * 3)px; }
        a { color: #2a6fdb; }
        </style><script>
        var pinned = true;
        window.addEventListener('scroll', function () {
          pinned = (window.innerHeight + window.scrollY) >= document.body.scrollHeight - 40;
        });
        function stick() { if (pinned) window.scrollTo(0, document.body.scrollHeight); }
        function add(h) {
          var p = pinned;
          document.getElementById('log').insertAdjacentHTML('beforeend', h);
          if (p) { pinned = true; stick(); }
        }
        </script></head><body><div id='log'>\(content)</div><script>stick();</script></body></html>
        """
    }
}

/// Serves smiley images to the transcript web view from the active theme directory.
final class SmileySchemeHandler: NSObject, WKURLSchemeHandler {
    var directory: URL?

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let dir = directory else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let name = url.lastPathComponent
        let file = dir.appendingPathComponent(name).standardizedFileURL
        guard !name.contains("/"), file.path.hasPrefix(dir.standardizedFileURL.path),
              let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mime: String
        switch file.pathExtension.lowercased() {
        case "gif": mime = "image/gif"
        case "png": mime = "image/png"
        case "jpg", "jpeg": mime = "image/jpeg"
        case "webp": mime = "image/webp"
        case "svg": mime = "image/svg+xml"
        case "bmp": mime = "image/bmp"
        default: mime = "application/octet-stream"
        }
        task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// WKWebView transcript (so animated GIF smileys animate). Appends incrementally.
struct TranscriptView: NSViewRepresentable {
    @ObservedObject var conversation: Conversation
    let theme: SmileyTheme?
    let maxSmiley: Int

    final class Coordinator: NSObject, WKNavigationDelegate {
        let scheme = SmileySchemeHandler()
        var key = ""
        var rendered = 0
        var loaded = false
        weak var conversation: Conversation?
        var theme: SmileyTheme?

        func flush(_ webView: WKWebView) {
            guard loaded, let conv = conversation else { return }
            let pending = conv.totalAppended - rendered
            guard pending > 0 else { return }
            let new = conv.messages.suffix(min(pending, conv.messages.count))
            rendered = conv.totalAppended
            let html = new.map { MessageRenderer.html($0, theme: theme) }.joined()
            guard let data = try? JSONEncoder().encode(html), let js = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("add(\(js))")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            flush(webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(context.coordinator.scheme, forURLScheme: "smiley")
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = context.coordinator
        wv.allowsMagnification = true
        return wv
    }

    func updateNSView(_ wv: WKWebView, context: Context) {
        let c = context.coordinator
        c.scheme.directory = theme?.directory
        c.conversation = conversation
        c.theme = theme
        let key = "\(conversation.id)|\(theme?.name ?? "-")|\(maxSmiley)|\(conversation.clearGeneration)"
        if key != c.key {
            c.key = key
            c.loaded = false
            c.rendered = conversation.totalAppended
            let content = conversation.messages.map { MessageRenderer.html($0, theme: theme) }.joined()
            wv.loadHTMLString(MessageRenderer.page(maxSmiley: maxSmiley, content: content), baseURL: nil)
        } else {
            c.flush(wv)
        }
    }
}
