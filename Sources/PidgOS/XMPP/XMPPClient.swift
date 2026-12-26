import Foundation

enum NS {
    static let tls = "urn:ietf:params:xml:ns:xmpp-tls"
    static let sasl = "urn:ietf:params:xml:ns:xmpp-sasl"
    static let bind = "urn:ietf:params:xml:ns:xmpp-bind"
    static let session = "urn:ietf:params:xml:ns:xmpp-session"
    static let stanzas = "urn:ietf:params:xml:ns:xmpp-stanzas"
    static let roster = "jabber:iq:roster"
    static let ping = "urn:xmpp:ping"
    static let discoInfo = "http://jabber.org/protocol/disco#info"
    static let version = "jabber:iq:version"
    static let carbons = "urn:xmpp:carbons:2"
    static let forward = "urn:xmpp:forward:0"
    static let delay = "urn:xmpp:delay"
    static let legacyDelay = "jabber:x:delay"
    static let muc = "http://jabber.org/protocol/muc"
    static let mucUser = "http://jabber.org/protocol/muc#user"
    static let chatStates = "http://jabber.org/protocol/chatstates"
    static let conference = "jabber:x:conference"
    static let attention = "urn:xmpp:attention:0"
    static let discoItems = "http://jabber.org/protocol/disco#items"
    static let rsm = "http://jabber.org/protocol/rsm"
}

/// Core XMPP (RFC 6120/6121) client connection: STARTTLS, SASL, bind, IQ plumbing.
/// Everything runs on the main queue.
final class XMPPClient {
    enum State: Equatable {
        case offline
        case connecting(String)
        case online
        case error(String)
    }

    let jid: JID
    let resource: String
    private let password: String
    var serverOverride: String?
    var port: Int
    var probeOnly = false

    private(set) var state: State = .offline {
        didSet { if state != oldValue { onState?(state) } }
    }
    private(set) var boundJID: JID?
    private(set) var authFailed = false

    var onState: ((State) -> Void)?
    var onMessage: ((XElement) -> Void)?
    var onPresence: ((XElement) -> Void)?
    var onRosterPush: ((XElement) -> Void)?
    var log: ((String) -> Void)?

    private var transport: StreamTransport?
    private let parser = XMLStreamParser()
    private var tlsActive = false
    private var authenticated = false
    private var scram: SCRAM?
    private var iqHandlers: [String: (XElement) -> Void] = [:]
    private var keepalive: Timer?
    private var counter = 0
    private var generation = 0

    init(jid: JID, password: String, resource: String, server: String?, port: Int) {
        self.jid = jid
        self.password = password
        self.resource = resource
        self.serverOverride = server
        self.port = port
    }

    var isOnline: Bool { state == .online }

    // MARK: Connection lifecycle

    func connect() {
        if case .connecting = state { return }
        if state == .online { return }
        generation += 1
        let gen = generation
        authFailed = false
        tlsActive = false
        authenticated = false
        parser.reset()
        if let s = serverOverride?.trimmingCharacters(in: .whitespaces), !s.isEmpty {
            open(host: s, port: port)
            return
        }
        state = .connecting("Looking up \(jid.domain)…")
        let domain = jid.domain
        let fallbackPort = port
        DispatchQueue.global(qos: .userInitiated).async {
            let records = SRVResolver.resolve("_xmpp-client._tcp.\(domain)")
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.generation else { return }
                if let r = records.first(where: { !$0.target.isEmpty && $0.target != "." }) {
                    self.open(host: r.target, port: Int(r.port))
                } else {
                    self.open(host: domain, port: fallbackPort)
                }
            }
        }
    }

    func disconnect() {
        generation += 1
        if let t = transport {
            if state == .online { t.write("<presence type='unavailable'/>") }
            t.write("</stream:stream>")
        }
        cleanup()
        state = .offline
    }

    private func open(host: String, port: Int) {
        state = .connecting("Connecting to \(host):\(port)…")
        let t = StreamTransport(host: host, port: port, domain: jid.domain)
        t.onData = { [weak self, weak t] data in
            guard let self, let t, t === self.transport else { return }
            self.receive(data)
        }
        t.onClose = { [weak self, weak t] error in
            guard let self, let t, t === self.transport else { return }
            self.fail(error?.localizedDescription ?? "The server closed the connection.")
        }
        transport = t
        t.open()
        sendStreamHeader()
    }

    private func sendStreamHeader() {
        send("<?xml version='1.0'?><stream:stream to='\(XMLText.escapeAttr(jid.domain))' version='1.0' xml:lang='en' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>")
    }

    private func fail(_ message: String) {
        cleanup()
        state = .error(message)
    }

    private func cleanup() {
        keepalive?.invalidate()
        keepalive = nil
        transport?.close()
        transport = nil
        iqHandlers.removeAll()
        boundJID = nil
    }

    // MARK: Sending

    func send(_ raw: String) {
        if let log {
            let masked = raw.hasPrefix("<auth") || raw.hasPrefix("<response") ? "<sasl payload hidden>" : raw
            log("SEND: \(masked)")
        }
        transport?.write(raw)
    }

    func send(_ el: XElement) { send(el.xml) }

    func nextID() -> String {
        counter += 1
        return "pidgos\(counter)"
    }

    func sendIQ(_ iq: XElement, handler: ((XElement) -> Void)? = nil) {
        let id = iq.attrs["id"] ?? nextID()
        iq.attrs["id"] = id
        if let handler { iqHandlers[id] = handler }
        send(iq)
    }

    // MARK: Receiving

    private func receive(_ data: Data) {
        if let log { log("RECV: \(String(decoding: data, as: UTF8.self))") }
        let events: [XMLStreamParser.Event]
        do {
            events = try parser.feed(data)
        } catch {
            fail("XML error: \(error)")
            return
        }
        for ev in events {
            guard transport != nil else { return }
            switch ev {
            case .streamOpen: break
            case .streamClose: fail("The server closed the stream.")
            case .stanza(let el): handle(el)
            }
        }
    }

    private func handle(_ el: XElement) {
        switch el.localName {
        case "features":
            handleFeatures(el)
        case "proceed":
            tlsActive = true
            state = .connecting("Securing connection…")
            transport?.startTLS()
            parser.reset()
            sendStreamHeader()
        case "failure":
            if el.xmlns == NS.sasl {
                authFailed = true
                let cond = el.elements.first { $0.localName != "text" }?.localName ?? "failure"
                let text = el.child("text")?.text
                fail("Authentication failed: \(text?.isEmpty == false ? text! : cond)")
            } else {
                fail("TLS negotiation failed.")
            }
        case "challenge":
            guard var s = scram,
                  let decoded = Data(base64Encoded: el.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let challenge = String(data: decoded, encoding: .utf8)
            else {
                fail("Unexpected SASL challenge.")
                return
            }
            do {
                let response = try s.finalMessage(serverFirst: challenge)
                scram = s
                send("<response xmlns='\(NS.sasl)'>\(Data(response.utf8).base64EncodedString())</response>")
            } catch {
                fail("Authentication failed: \(error)")
            }
        case "success":
            if let s = scram {
                let payload = el.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let d = Data(base64Encoded: payload), let final = String(data: d, encoding: .utf8), !final.isEmpty,
                   !s.verify(serverFinal: final) {
                    fail("Server failed SCRAM verification; connection aborted.")
                    return
                }
            }
            authenticated = true
            scram = nil
            state = .connecting("Authenticated, starting session…")
            parser.reset()
            sendStreamHeader()
        case "error":
            let cond = el.elements.first { $0.localName != "text" }?.localName ?? "unknown"
            let text = el.child("text")?.text
            fail("Stream error: \(text?.isEmpty == false ? text! : cond)")
        case "iq":
            handleIQ(el)
        case "message":
            handleMessage(el)
        case "presence":
            onPresence?(el)
        default:
            break
        }
    }

    private func handleFeatures(_ features: XElement) {
        if !tlsActive {
            if features.child("starttls", ns: NS.tls) != nil {
                state = .connecting("Negotiating TLS…")
                send("<starttls xmlns='\(NS.tls)'/>")
            } else {
                fail("Server does not offer TLS; refusing to log in unencrypted.")
            }
            return
        }
        if !authenticated {
            let mechs = features.child("mechanisms", ns: NS.sasl)?.children("mechanism").map { $0.text } ?? []
            if probeOnly {
                state = .error("Probe OK — TLS up, SASL mechanisms: \(mechs.joined(separator: ", "))")
                cleanup()
                return
            }
            state = .connecting("Logging in…")
            let user = jid.node ?? ""
            if mechs.contains("SCRAM-SHA-256") || mechs.contains("SCRAM-SHA-1") {
                let s = SCRAM(algorithm: mechs.contains("SCRAM-SHA-256") ? .sha256 : .sha1, username: user, password: password)
                scram = s
                send("<auth xmlns='\(NS.sasl)' mechanism='\(s.algorithm.mechanism)'>\(Data(s.initialMessage.utf8).base64EncodedString())</auth>")
            } else if mechs.contains("PLAIN") {
                let payload = Data("\0\(user)\0\(password)".utf8).base64EncodedString()
                send("<auth xmlns='\(NS.sasl)' mechanism='PLAIN'>\(payload)</auth>")
            } else {
                authFailed = true
                fail("No supported login mechanism (server offers: \(mechs.joined(separator: ", "))).")
            }
            return
        }
        // Resource binding
        let bind = XElement("bind", ["xmlns": NS.bind], [XElement("resource", text: resource)])
        sendIQ(XElement("iq", ["type": "set"], [bind])) { [weak self] res in
            guard let self else { return }
            guard res.attrs["type"] == "result",
                  let j = res.child("bind")?.child("jid")?.text, let full = JID(j)
            else {
                self.fail("Resource binding failed.")
                return
            }
            self.boundJID = full
            if let sess = features.child("session", ns: NS.session), sess.child("optional") == nil {
                self.sendIQ(XElement("iq", ["type": "set"], [XElement("session", ["xmlns": NS.session])])) { [weak self] _ in
                    self?.becameOnline()
                }
            } else {
                self.becameOnline()
            }
        }
    }

    private func becameOnline() {
        state = .online
        keepalive?.invalidate()
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.transport?.write(" ") }
        RunLoop.main.add(t, forMode: .common)
        keepalive = t
        sendIQ(XElement("iq", ["type": "set"], [XElement("enable", ["xmlns": NS.carbons])]), handler: { _ in })
    }

    private func handleIQ(_ iq: XElement) {
        let type = iq.attrs["type"] ?? ""
        let id = iq.attrs["id"] ?? ""
        if type == "result" || type == "error" {
            iqHandlers.removeValue(forKey: id)?(iq)
            return
        }
        guard type == "get" || type == "set", let q = iq.elements.first else { return }
        let from = iq.attrs["from"]

        func reply(_ kids: [XElement], type: String = "result") {
            var a = ["type": type, "id": id]
            if let from { a["to"] = from }
            send(XElement("iq", a, kids))
        }

        switch (type, q.xmlns ?? "") {
        case ("get", NS.ping):
            reply([])
        case ("get", NS.discoInfo):
            var attrs = ["xmlns": NS.discoInfo]
            if let node = q.attrs["node"] { attrs["node"] = node }
            let query = XElement("query", attrs, [XElement("identity", ["category": "client", "type": "pc", "name": "PidgOS"])])
            for f in [NS.discoInfo, NS.ping, NS.version, NS.muc, NS.chatStates, NS.carbons, NS.conference, NS.attention] {
                query.add(XElement("feature", ["var": f]))
            }
            reply([query])
        case ("get", NS.version):
            let os = ProcessInfo.processInfo.operatingSystemVersionString
            reply([XElement("query", ["xmlns": NS.version], [
                XElement("name", text: "PidgOS"), XElement("version", text: "1.0"), XElement("os", text: "macOS \(os)"),
            ])])
        case ("set", NS.roster):
            if let from, JID(from)?.bareString != jid.bareString { return }
            onRosterPush?(q)
            reply([])
        default:
            let err = XElement("error", ["type": "cancel"], [XElement("service-unavailable", ["xmlns": NS.stanzas])])
            reply([q, err], type: "error")
        }
    }

    private func handleMessage(_ el: XElement) {
        if let wrap = el.elements.first(where: { ($0.localName == "received" || $0.localName == "sent") && $0.xmlns == NS.carbons }) {
            // Only accept carbons from our own account (anti-spoofing, XEP-0280 §11).
            if let from = el.attrs["from"], JID(from)?.bareString != jid.bareString { return }
            if let inner = wrap.child("forwarded")?.child("message") { onMessage?(inner) }
            return
        }
        onMessage?(el)
    }
}
