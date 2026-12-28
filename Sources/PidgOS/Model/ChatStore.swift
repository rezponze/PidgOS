import AppKit
import SwiftUI

/// App state: account, roster, presence, rooms and conversations. Main-thread only.
final class ChatStore: ObservableObject {
    static let shared = ChatStore()

    @Published var account: AccountConfig {
        didSet { Self.save(account, key: "account") }
    }
    @Published private(set) var connection: XMPPClient.State = .offline
    @Published private(set) var myShow: PresenceShow = .offline
    @Published var myStatusText = ""
    @Published private(set) var roster: [String: RosterItem] = [:]
    @Published private(set) var presences: [String: [String: ResourcePresence]] = [:]
    @Published var bookmarks: [RoomBookmark] {
        didSet { Self.save(bookmarks, key: "bookmarks") }
    }
    @Published private(set) var conversations: [Conversation] = []
    @Published var selectedConversationID: String? {
        didSet { markSelectedRead() }
    }
    @Published var pendingSubscriptions: [String] = []
    @Published private(set) var theme: SmileyTheme?
    @Published var activeSheet: SheetKind?

    /// Set by a view with access to `openWindow`.
    var openConversationsWindow: (() -> Void)?

    /// Conversation ids in the order the user dragged their tabs into.
    private var tabOrder: [String] {
        didSet { Self.save(tabOrder, key: "tabOrder") }
    }

    private var client: XMPPClient?
    private var wantOnline = false
    private var reconnectDelay: TimeInterval = 5
    private var reconnectWork: DispatchWorkItem?

    private init() {
        account = Self.load(AccountConfig.self, key: "account") ?? AccountConfig()
        bookmarks = Self.load([RoomBookmark].self, key: "bookmarks") ?? []
        tabOrder = Self.load([String].self, key: "tabOrder") ?? []
    }

    // MARK: Persistence

    private static func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    // MARK: Startup / account

    var myJID: JID? { JID(account.jid) }
    var myNick: String { myJID?.node ?? "me" }

    func start() {
        reloadTheme()
        if account.jid.isEmpty || Keychain.password(for: myJID?.bareString ?? "") == nil {
            activeSheet = .account
            return
        }
        if account.autoLogin { setStatus(.available) }
    }

    func reloadTheme() {
        var name = account.smileyTheme
        if name.isEmpty, !account.importedFromPidgin {
            name = PurpleImport.preferredSmileyTheme() ?? PurpleImport.smileyThemes().first?.name ?? ""
        }
        theme = name.isEmpty ? nil : SmileyTheme(directory: PurpleImport.smileysDirectory.appendingPathComponent(name))
    }

    /// Saves account settings (password goes to the Keychain) and reconnects.
    func saveAccount(_ config: AccountConfig, password: String, pidginAccountName: String?) {
        let oldJID = account.jid
        var config = config
        if let jid = JID(config.jid) { config.jid = jid.bareString }
        if let name = pidginAccountName, bookmarks.isEmpty {
            bookmarks = PurpleImport.chats(forAccountName: name)
        }
        if pidginAccountName != nil { config.importedFromPidgin = true }
        account = config
        if let bare = myJID?.bareString, !password.isEmpty {
            Keychain.setPassword(password, for: bare)
        }
        reloadTheme()
        if oldJID != config.jid {
            client?.disconnect()
            client = nil
            roster = [:]
            presences = [:]
        }
        setStatus(myShow == .offline ? .available : myShow, force: true)
    }

    // MARK: Connection

    func setStatus(_ show: PresenceShow, force: Bool = false) {
        myShow = show
        if show == .offline {
            wantOnline = false
            reconnectWork?.cancel()
            client?.disconnect()
            client = nil
            connection = .offline
            wentOffline()
            return
        }
        wantOnline = true
        if connection == .online && !force {
            broadcastPresence()
        } else {
            connect()
        }
    }

    func updateStatusMessage(_ text: String) {
        myStatusText = text
        if connection == .online { broadcastPresence() }
    }

    func reconnectNow() {
        if myShow == .offline { myShow = .available }
        wantOnline = true
        connect()
    }

    private func connect() {
        reconnectWork?.cancel()
        guard let jid = myJID, jid.node != nil else {
            connection = .error("Set up your XMPP account first.")
            activeSheet = .account
            return
        }
        guard let password = Keychain.password(for: jid.bareString), !password.isEmpty else {
            connection = .error("No password saved for \(jid.bareString).")
            activeSheet = .account
            return
        }
        client?.disconnect()
        let c = XMPPClient(
            jid: jid, password: password,
            resource: account.resource.isEmpty ? "PidgOS" : account.resource,
            server: account.server, port: account.port
        )
        if ProcessInfo.processInfo.environment["PIDGOS_DEBUG"] != nil { c.log = { print($0) } }
        c.onState = { [weak self, weak c] st in
            guard let self, let c, c === self.client else { return }
            self.clientStateChanged(st, client: c)
        }
        c.onMessage = { [weak self] in self?.handleMessage($0) }
        c.onPresence = { [weak self] in self?.handlePresence($0) }
        c.onRosterPush = { [weak self] q in q.children("item").forEach { self?.updateRosterItem($0) } }
        client = c
        c.connect()
    }

    private func clientStateChanged(_ st: XMPPClient.State, client c: XMPPClient) {
        connection = st
        switch st {
        case .online:
            reconnectDelay = 5
            SoundPlayer.shared.didConnect()
            requestRoster()
            broadcastPresence()
            joinRoomsAfterConnect()
        case .error(let msg):
            wentOffline()
            if wantOnline && !c.authFailed {
                let delay = reconnectDelay
                reconnectDelay = min(reconnectDelay * 2, 120)
                connection = .error("\(msg) Reconnecting in \(Int(delay))s…")
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.wantOnline else { return }
                    self.connect()
                }
                reconnectWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            } else if c.authFailed {
                wantOnline = false
                myShow = .offline
            }
        case .offline:
            wentOffline()
        case .connecting:
            break
        }
    }

    private func wentOffline() {
        presences = [:]
        for c in conversations where c.isGroup {
            if c.joined { c.system("You have been disconnected.") }
            c.joined = false
            c.occupants = [:]
        }
    }

    func shutdown() {
        wantOnline = false
        ChatLogger.shared.closeAll()
        client?.disconnect()
    }

    // MARK: Presence

    private func presenceElement(to: String? = nil) -> XElement {
        let p = XElement("presence")
        if let to { p.attrs["to"] = to }
        switch myShow {
        case .away, .xa, .dnd, .chat: p.add(XElement("show", text: myShow.rawValue))
        default: break
        }
        if !myStatusText.isEmpty { p.add(XElement("status", text: myStatusText)) }
        p.add(XElement("priority", text: "1"))
        return p
    }

    private func broadcastPresence() {
        guard let client, client.isOnline else { return }
        client.send(presenceElement())
        for c in conversations where c.isGroup && c.joined {
            client.send(presenceElement(to: "\(c.id)/\(c.myNick)"))
        }
    }

    func bestPresence(_ bare: String) -> ResourcePresence? {
        presences[bare]?.values.max {
            $0.priority != $1.priority ? $0.priority < $1.priority : $0.show.rank > $1.show.rank
        }
    }

    func show(for bare: String) -> PresenceShow { bestPresence(bare)?.show ?? .offline }

    private func handlePresence(_ p: XElement) {
        guard let fromString = p.attrs["from"], let from = JID(fromString) else { return }
        let bare = from.bareString
        let type = p.attrs["type"] ?? "available"

        if let conv = groupConversation(bare), conv.isGroup || p.child("x", ns: NS.mucUser) != nil {
            handleRoomPresence(p, from: from, conv: conv, type: type)
            return
        }

        let wasOnline = presences[bare]?.isEmpty == false
        defer {
            let isOnline = presences[bare]?.isEmpty == false
            if roster[bare] != nil && wasOnline != isOnline { sound(isOnline ? .login : .logout) }
        }

        switch type {
        case "subscribe":
            if !pendingSubscriptions.contains(bare) { pendingSubscriptions.append(bare) }
        case "unavailable":
            if let r = from.resource {
                presences[bare]?[r] = nil
            } else {
                presences[bare] = nil
            }
        case "available":
            let status = p.child("status")?.text
            let prio = Int(p.child("priority")?.text.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
            presences[bare, default: [:]][from.resource ?? ""] = ResourcePresence(
                show: PresenceShow.from(p), status: status?.isEmpty == true ? nil : status, priority: prio
            )
        default:
            break
        }
    }

    private func handleRoomPresence(_ p: XElement, from: JID, conv: Conversation, type: String) {
        let nick = from.resource ?? ""
        let x = p.child("x", ns: NS.mucUser)
        let item = x?.child("item")
        let codes = Set(x?.children("status").compactMap { $0.attrs["code"] } ?? [])
        let isSelf = codes.contains("110") || (nick == conv.myNick && !nick.isEmpty)

        if type == "error" {
            let cond = p.child("error")?.elements.first { $0.localName != "text" }?.localName ?? "error"
            if !conv.joined && cond == "conflict" && conv.joinAttempts < 3 {
                conv.joinAttempts += 1
                conv.myNick += "_"
                sendJoin(conv)
            } else if !conv.joined {
                conv.system("Could not join \(conv.id): \(cond)", error: true)
            }
            return
        }

        if type == "unavailable" {
            if codes.contains("303"), let newNick = item?.attrs["nick"], var occ = conv.occupants.removeValue(forKey: nick) {
                occ.nick = newNick
                conv.occupants[newNick] = occ
                conv.lastSpoke[newNick] = conv.lastSpoke.removeValue(forKey: nick)
                conv.nickColors[newNick] = conv.nickColors.removeValue(forKey: nick)
                if isSelf { conv.myNick = newNick }
                conv.system("\(nick) is now known as \(newNick)")
                return
            }
            let leaving = conv.occupants.removeValue(forKey: nick)
            if isSelf {
                conv.joined = false
                conv.occupants = [:]
                if codes.contains("307") { conv.system("You have been kicked from the room.", error: true) }
                else if codes.contains("301") { conv.system("You have been banned from the room.", error: true) }
            } else if conv.joined && !hideJoinPart(nick, leaving, in: conv) {
                let status = p.child("status")?.text
                conv.system("\(nick) left the room" + (status.map { $0.isEmpty ? "." : " (\($0))." } ?? "."))
                sound(.left_chat, conv)
            }
            return
        }

        let existed = conv.occupants[nick] != nil
        conv.occupants[nick] = Occupant(
            nick: nick, show: PresenceShow.from(p), status: p.child("status")?.text,
            role: item?.attrs["role"] ?? "participant", affiliation: item?.attrs["affiliation"] ?? "none",
            realJID: item?.attrs["jid"]
        )
        if isSelf {
            if !conv.joined {
                ChatLogger.shared.close(conv)   // like Pidgin, each time you join a room starts a new log
                conv.joined = true
                conv.myNick = nick
                conv.joinAttempts = 0
            }
        } else if conv.joined && !existed {
            _ = conv.colorSlot(for: nick)
            if !hideJoinPart(nick, conv.occupants[nick], in: conv) {
                conv.system("\(nick) entered the room.")
                sound(.join_chat, conv)
            }
        }
    }

    /// Pidgin's Join/Part Hiding plugin rules.
    private func hideJoinPart(_ nick: String, _ occupant: Occupant?, in conv: Conversation) -> Bool {
        let p = ChatPrefs.shared
        switch p.joinPart {
        case .show: return false
        case .hideAll: return true
        case .inactive:
            if conv.occupants.count + 1 < p.minRoomSize { return false }
            if !p.applyToBuddies, let real = occupant?.realJID.flatMap(JID.init)?.bareString, roster[real] != nil { return false }
            guard let last = conv.lastSpoke[nick] else { return true }
            return last < Date().addingTimeInterval(-Double(p.inactivityMinutes) * 60)
        }
    }

    // MARK: Roster

    private func requestRoster() {
        let iq = XElement("iq", ["type": "get"], [XElement("query", ["xmlns": NS.roster])])
        client?.sendIQ(iq) { [weak self] res in
            guard let self, let q = res.child("query", ns: NS.roster) else { return }
            var fresh: [String: RosterItem] = [:]
            for item in q.children("item") {
                if let r = Self.rosterItem(item) { fresh[r.jid] = r }
            }
            self.roster = fresh
        }
    }

    private static func rosterItem(_ item: XElement) -> RosterItem? {
        guard let j = item.attrs["jid"], let jid = JID(j) else { return nil }
        let groups = item.children("group").map { $0.text }.filter { !$0.isEmpty }
        return RosterItem(jid: jid.bareString, name: item.attrs["name"], groups: groups,
                          subscription: item.attrs["subscription"] ?? "none", ask: item.attrs["ask"])
    }

    private func updateRosterItem(_ item: XElement) {
        guard let r = Self.rosterItem(item) else { return }
        if r.subscription == "remove" {
            roster[r.jid] = nil
        } else {
            roster[r.jid] = r
        }
    }

    func displayName(_ bare: String) -> String {
        if let n = roster[bare]?.name, !n.isEmpty { return n }
        return JID(bare)?.node ?? bare
    }

    func rosterGroups(showOffline: Bool) -> [RosterGroup] {
        var map: [String: [RosterItem]] = [:]
        for item in roster.values {
            for g in item.groups.isEmpty ? ["Buddies"] : item.groups {
                map[g, default: []].append(item)
            }
        }
        return map.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.compactMap { g in
            let items = map[g]!.sorted { a, b in
                let oa = show(for: a.jid) != .offline, ob = show(for: b.jid) != .offline
                if oa != ob { return oa }
                return displayName(a.jid).localizedCaseInsensitiveCompare(displayName(b.jid)) == .orderedAscending
            }
            let online = items.filter { show(for: $0.jid) != .offline }
            let visible = showOffline ? items : online
            if visible.isEmpty && !showOffline { return nil }
            return RosterGroup(id: g, items: visible, online: online.count, total: items.count)
        }
    }

    func addBuddy(_ jidString: String, alias: String, group: String) {
        guard let client, let jid = JID(jidString) else { return }
        let item = XElement("item", ["jid": jid.bareString])
        if !alias.isEmpty { item.attrs["name"] = alias }
        if !group.isEmpty { item.add(XElement("group", text: group)) }
        client.sendIQ(XElement("iq", ["type": "set"], [XElement("query", ["xmlns": NS.roster], [item])]))
        client.send(XElement("presence", ["to": jid.bareString, "type": "subscribe"]))
    }

    func removeBuddy(_ bare: String) {
        let item = XElement("item", ["jid": bare, "subscription": "remove"])
        client?.sendIQ(XElement("iq", ["type": "set"], [XElement("query", ["xmlns": NS.roster], [item])]))
    }

    func answerSubscription(_ bare: String, allow: Bool) {
        pendingSubscriptions.removeAll { $0 == bare }
        guard let client else { return }
        client.send(XElement("presence", ["to": bare, "type": allow ? "subscribed" : "unsubscribed"]))
        if allow, !["to", "both"].contains(roster[bare]?.subscription ?? "") {
            client.send(XElement("presence", ["to": bare, "type": "subscribe"]))
        }
    }

    // MARK: Conversations

    var selectedConversation: Conversation? {
        conversations.first { $0.id == selectedConversationID }
    }

    private func groupConversation(_ bare: String) -> Conversation? {
        conversations.first { $0.isGroup && $0.id == bare }
    }

    @discardableResult
    private func conversation(id: String, isGroup: Bool, title: String) -> Conversation {
        if let c = conversations.first(where: { $0.id == id }) { return c }
        let c = Conversation(id: id, isGroup: isGroup, title: title)
        conversations.insert(c, at: TabReorder.insertionIndex(for: id, open: conversations.map(\.id), saved: tabOrder))
        if selectedConversationID == nil { selectedConversationID = id }
        return c
    }

    func openChat(with jidString: String) {
        guard let jid = JID(jidString) else { return }
        let c = conversation(id: jid.bareString, isGroup: false, title: displayName(jid.bareString))
        selectedConversationID = c.id
        openConversationsWindow?()
    }

    func openPrivateChat(room: Conversation, nick: String) {
        let c = conversation(id: "\(room.id)/\(nick)", isGroup: false, title: "\(nick) (\(room.title))")
        selectedConversationID = c.id
        openConversationsWindow?()
    }

    func joinRoom(jid: String, nick: String, title: String? = nil, select: Bool = true) {
        guard let room = JID(jid) else { return }
        let id = room.bareString
        let c = conversation(id: id, isGroup: true, title: title ?? bookmarks.first { $0.jid == id }?.alias ?? room.node ?? id)
        if !c.joined {
            c.myNick = nick.isEmpty ? myNick : nick
            c.joinAttempts = 0
            sendJoin(c)
        }
        if select {
            selectedConversationID = c.id
            openConversationsWindow?()
        }
    }

    private func sendJoin(_ conv: Conversation) {
        guard let client, client.isOnline else { return }
        let history = XElement("history")
        if let last = conv.messages.last(where: { $0.kind == .incoming || $0.kind == .outgoing })?.date {
            history.attrs["since"] = ISO8601DateFormatter().string(from: last.addingTimeInterval(1))
        } else {
            history.attrs["maxstanzas"] = "30"
        }
        let p = presenceElement(to: "\(conv.id)/\(conv.myNick)")
        p.add(XElement("x", ["xmlns": NS.muc], [history]))
        client.send(p)
    }

    private func joinRoomsAfterConnect() {
        var joined = Set<String>()
        for c in conversations where c.isGroup {
            c.joinAttempts = 0
            sendJoin(c)
            joined.insert(c.id)
        }
        for b in bookmarks where b.autojoin && !joined.contains(b.jid) {
            joinRoom(jid: b.jid, nick: b.nick, title: b.alias, select: false)
        }
    }

    func leaveRoom(_ conv: Conversation) {
        if conv.joined, let client {
            client.send(XElement("presence", ["to": "\(conv.id)/\(conv.myNick)", "type": "unavailable"]))
        }
        conv.joined = false
        conv.occupants = [:]
        ChatLogger.shared.close(conv)
    }

    func close(_ conv: Conversation) {
        if conv.isGroup { leaveRoom(conv) }
        ChatLogger.shared.close(conv)
        guard let idx = conversations.firstIndex(where: { $0 === conv }) else { return }
        conversations.remove(at: idx)
        if selectedConversationID == conv.id {
            selectedConversationID = conversations.isEmpty ? nil : conversations[min(idx, conversations.count - 1)].id
        }
        updateBadge()
    }

    /// Moves a tab to `index` and remembers the arrangement for the next launch.
    func moveConversation(_ id: String, to index: Int) {
        guard let from = conversations.firstIndex(where: { $0.id == id }),
              conversations.indices.contains(index), from != index else { return }
        var list = conversations
        list.insert(list.remove(at: from), at: index)
        conversations = list
        tabOrder = TabReorder.merge(saved: tabOrder, open: list.map(\.id))
    }

    func selectAdjacent(_ delta: Int) {
        guard !conversations.isEmpty else { return }
        let idx = conversations.firstIndex { $0.id == selectedConversationID } ?? 0
        let next = (idx + delta + conversations.count) % conversations.count
        selectedConversationID = conversations[next].id
    }

    func markSelectedRead() {
        guard let c = selectedConversation, NSApp?.isActive ?? false else { return }
        if c.unread > 0 || c.mentions > 0 {
            c.unread = 0
            c.mentions = 0
        }
        updateBadge()
    }

    private var conversationsWindowIsKey: Bool {
        NSApp.keyWindow?.identifier?.rawValue.hasPrefix("conversations") == true
    }

    private func notify(_ conv: Conversation, mention: Bool) {
        let visible = conv.id == selectedConversationID && NSApp.isActive && conversationsWindowIsKey
        if !visible {
            conv.unread += 1
            if mention { conv.mentions += 1 }
            updateBadge()
        }
        if !NSApp.isActive && (mention || !conv.isGroup) {
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    // MARK: Sounds

    private func hasFocus(_ conv: Conversation) -> Bool {
        conv.id == selectedConversationID && NSApp.isActive && conversationsWindowIsKey
    }

    private func sound(_ e: SoundEvent, _ conv: Conversation? = nil) {
        SoundPlayer.shared.play(e, focused: conv.map(hasFocus) ?? false, available: myShow == .available || myShow == .chat)
    }

    private func updateBadge() {
        let count = conversations.reduce(0) { $0 + ($1.isGroup ? $1.mentions : $1.unread) }
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    // MARK: Messages

    private static let isoParser: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func delayDate(_ m: XElement) -> Date? {
        if let stamp = m.child("delay", ns: NS.delay)?.attrs["stamp"] {
            return isoParser.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp)
        }
        if let stamp = m.child("x", ns: NS.legacyDelay)?.attrs["stamp"] {
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd'T'HH:mm:ss"
            f.timeZone = TimeZone(identifier: "UTC")
            return f.date(from: stamp)
        }
        return nil
    }

    private func handleMessage(_ m: XElement) {
        let type = m.attrs["type"] ?? "normal"
        let from = m.attrs["from"].flatMap(JID.init) ?? JID(node: nil, domain: myJID?.domain ?? "")
        let body = m.child("body")?.text
        let delay = Self.delayDate(m)

        if type == "error" {
            let cond = m.child("error")?.elements.first { $0.localName != "text" }?.localName ?? "error"
            let target = conversations.first { $0.id == from.bareString || $0.id == from.description }
            target?.system("Message could not be delivered: \(cond)", error: true)
            return
        }

        if type == "groupchat" {
            guard let conv = groupConversation(from.bareString) else { return }
            if let subject = m.child("subject"), body == nil {
                conv.subject = subject.text
                if let nick = from.resource, !nick.isEmpty, delay == nil {
                    conv.system("\(nick) has set the topic to: \(subject.text)")
                } else if !subject.text.isEmpty {
                    conv.system("Topic: \(subject.text)")
                }
                return
            }
            guard let body, !body.isEmpty else { return }
            let nick = from.resource ?? ""
            if nick.isEmpty {
                conv.system(body)
                return
            }
            let outgoing = nick == conv.myNick
            let mention = !outgoing && !conv.myNick.isEmpty && body.range(of: conv.myNick, options: .caseInsensitive) != nil
            let date = delay ?? Date()
            if conv.lastSpoke[nick].map({ $0 < date }) ?? true { conv.lastSpoke[nick] = date }
            conv.append(ChatMessage(date: date, nick: nick, body: body, kind: outgoing ? .outgoing : .incoming,
                                    history: delay != nil, mention: mention, colorizeNick: !outgoing,
                                    nickSlot: outgoing ? nil : conv.colorSlot(for: nick)))
            if !outgoing && delay == nil {
                sound(mention ? .nick_said : .chat_msg_recv, conv)
                notify(conv, mention: mention)
            }
            return
        }

        // Group chat invitations
        if let invite = m.child("x", ns: NS.conference), let room = invite.attrs["jid"] {
            let reason = invite.attrs["reason"].map { " (\($0))" } ?? ""
            let c = conversation(id: from.bareString, isGroup: false, title: displayName(from.bareString))
            c.system("\(displayName(from.bareString)) invited you to \(room)\(reason). Type /join \(room) to accept.")
            notify(c, mention: true)
            return
        }

        // One-to-one chat. A message from our own bare JID with a foreign `to` is a sent carbon.
        let myBare = myJID?.bareString ?? ""
        if from.bareString == myBare, let to = m.attrs["to"].flatMap(JID.init), to.bareString != myBare {
            guard let body, !body.isEmpty else { return }
            let key = groupConversation(to.bareString) != nil ? to.description : to.bareString
            let c = conversation(id: key, isGroup: false, title: displayName(to.bareString))
            c.append(ChatMessage(date: delay ?? Date(), nick: myNick, body: body, kind: .outgoing, history: delay != nil))
            return
        }

        let isRoomPM = groupConversation(from.bareString) != nil
        let key = isRoomPM ? from.description : from.bareString
        let nick = isRoomPM ? (from.resource ?? "") : displayName(from.bareString)

        if m.child(ns: NS.chatStates) != nil, let c = conversations.first(where: { $0.id == key }) {
            c.typing = m.child("composing", ns: NS.chatStates) != nil
        }
        if m.child("attention", ns: NS.attention) != nil, delay == nil {
            let c = conversation(id: key, isGroup: false, title: isRoomPM ? "\(nick) (\(groupConversation(from.bareString)?.title ?? from.bareString))" : nick)
            c.system("\(nick) has buzzed you!")
            sound(.got_attention, c)
            notify(c, mention: true)
            openConversationsWindow?()
        }
        guard let body, !body.isEmpty else { return }
        let isNew = !conversations.contains { $0.id == key }
        let title = isRoomPM ? "\(nick) (\(groupConversation(from.bareString)?.title ?? from.bareString))" : nick
        let c = conversation(id: key, isGroup: false, title: title)
        c.lastResource = from.resource
        c.typing = false
        if let subject = m.child("subject")?.text, !subject.isEmpty { c.system("Subject: \(subject)") }
        c.append(ChatMessage(date: delay ?? Date(), nick: nick, body: body, kind: .incoming, history: delay != nil))
        if isNew {
            if selectedConversation == nil || !(NSApp.isActive) { selectedConversationID = c.id }
            openConversationsWindow?()
        }
        if delay == nil {
            sound(isNew && SoundPlayer.shared.prefs.isEnabled(.first_im_recv) ? .first_im_recv : .im_recv, c)
        }
        notify(c, mention: false)
    }

    func send(_ raw: String, in conv: Conversation) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if text.hasPrefix("/") && !text.hasPrefix("/me ") && !text.hasPrefix("//") {
            runCommand(text, in: conv)
            return
        }
        let body = text.hasPrefix("//") ? String(text.dropFirst()) : text
        guard let client, client.isOnline else {
            conv.system("Not connected — message not sent.", error: true)
            return
        }
        if conv.isGroup && !conv.joined {
            conv.system("You are not in this room — message not sent.", error: true)
            return
        }
        let msg = XElement("message", ["to": conv.id, "type": conv.isGroup ? "groupchat" : "chat", "id": client.nextID()])
        msg.add(XElement("body", text: body))
        if !conv.isGroup {
            msg.add(XElement("active", ["xmlns": NS.chatStates]))
            conv.append(ChatMessage(date: Date(), nick: myNick, body: body, kind: .outgoing))
        }
        client.send(msg)
        sound(conv.isGroup ? .send_chat_msg : .send_im, conv)
    }

    private func runCommand(_ text: String, in conv: Conversation) {
        let parts = text.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
        let cmd = parts.first?.lowercased() ?? ""
        let arg = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        switch cmd {
        case "clear":
            conv.clear()
        case "join":
            guard !arg.isEmpty else { return conv.system("Usage: /join room[@server] [nick]", error: true) }
            let bits = arg.split(separator: " ").map(String.init)
            var room = bits[0]
            if !room.contains("@") {
                let server = conv.isGroup ? (JID(conv.id)?.domain ?? "") : "conference.\(myJID?.domain ?? "")"
                room += "@\(server)"
            }
            joinRoom(jid: room, nick: bits.count > 1 ? bits[1] : myNick)
        case "part", "leave":
            if conv.isGroup { close(conv) }
        case "nick":
            guard conv.isGroup, !arg.isEmpty, let client else { return conv.system("Usage: /nick newnick", error: true) }
            client.send(presenceElement(to: "\(conv.id)/\(arg)"))
        case "topic":
            guard conv.isGroup else { return }
            if arg.isEmpty {
                conv.system("Topic: \(conv.subject)")
            } else {
                client?.send(XElement("message", ["to": conv.id, "type": "groupchat"], [XElement("subject", text: arg)]))
            }
        case "msg":
            let bits = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard bits.count == 2, conv.isGroup else { return conv.system("Usage: /msg nick message", error: true) }
            openPrivateChat(room: conv, nick: bits[0])
            if let pm = selectedConversation { send(bits[1], in: pm) }
        case "buzz", "attention":
            guard !conv.isGroup, let client, client.isOnline else { return conv.system("You can only buzz someone in a one-to-one conversation.", error: true) }
            let to = conv.lastResource.map { "\(conv.id)/\($0)" } ?? conv.id
            client.send(XElement("message", ["to": conv.id.contains("/") ? conv.id : to, "type": "headline"],
                                 [XElement("attention", ["xmlns": NS.attention])]))
            conv.system("You have buzzed \(conv.title)!")
            sound(.sent_attention, conv)
        case "help":
            conv.system("Commands: /me action, /buzz, /join room[@server] [nick], /part, /nick name, /topic [text], /msg nick text, /clear. Start with // to send a literal slash.")
        default:
            conv.system("Unknown command /\(cmd). Type /help, or start with // to send it as text.", error: true)
        }
    }

    // MARK: Bookmarks

    func addBookmark(_ b: RoomBookmark) {
        bookmarks.removeAll { $0.jid == b.jid }
        bookmarks.append(b)
        bookmarks.sort { $0.alias.localizedCaseInsensitiveCompare($1.alias) == .orderedAscending }
    }

    func removeBookmark(_ jid: String) {
        bookmarks.removeAll { $0.jid == jid }
    }

    func toggleAutojoin(_ jid: String) {
        guard let i = bookmarks.firstIndex(where: { $0.jid == jid }) else { return }
        bookmarks[i].autojoin.toggle()
    }

    var isOnline: Bool { client?.isOnline ?? false }

    func sendIQRaw(_ iq: XElement, handler: @escaping (XElement) -> Void) {
        client?.sendIQ(iq, handler: handler)
    }

    func isInRoom(_ jid: String) -> Bool { groupConversation(jid)?.joined ?? false }
}
