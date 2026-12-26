import SwiftUI

struct RoomListing: Identifiable, Hashable {
    let jid: String
    let name: String
    let users: Int?
    var id: String { jid }
    var node: String { JID(jid)?.node ?? jid }
    var usersSort: Int { users ?? -1 }
}

struct RoomInfo {
    var description = ""
    var subject = ""
    var occupants: Int?
    var features: [String] = []
}

extension ChatStore {
    /// Sends an IQ to `to` and calls back on the main queue with the reply, or nil after `timeout`.
    func query(_ to: String, _ payload: XElement, timeout: TimeInterval = 20, _ done: @escaping (XElement?) -> Void) {
        guard isOnline else { return done(nil) }
        var finished = false
        let iq = XElement("iq", ["type": "get", "to": to], [payload])
        sendIQRaw(iq) { res in
            guard !finished else { return }
            finished = true
            done(res)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            guard !finished else { return }
            finished = true
            done(nil)
        }
    }

    static func errorText(_ iq: XElement?) -> String? {
        guard let iq else { return "The server did not answer." }
        guard iq.attrs["type"] == "error" else { return nil }
        let err = iq.child("error")
        if let t = err?.child("text")?.text, !t.isEmpty { return t }
        return err?.elements.first?.localName.replacingOccurrences(of: "-", with: " ") ?? "error"
    }

    /// Finds the server's multi-user chat services (XEP-0045 §6.1).
    func discoverChatServices(_ done: @escaping ([String]) -> Void) {
        guard let domain = myJID?.domain else { return done([]) }
        query(domain, XElement("query", ["xmlns": NS.discoItems])) { [weak self] res in
            guard let self else { return }
            let items = res?.child("query", ns: NS.discoItems)?.children("item").compactMap { $0.attrs["jid"] } ?? []
            guard !items.isEmpty else { return done([]) }
            var found: [String] = []
            var pending = items.count
            for jid in items {
                self.query(jid, XElement("query", ["xmlns": NS.discoInfo]), timeout: 8) { info in
                    let q = info?.child("query", ns: NS.discoInfo)
                    let isMUC = q?.children("identity").contains { $0.attrs["category"] == "conference" && $0.attrs["type"] == "text" } == true
                        || q?.children("feature").contains { $0.attrs["var"] == NS.muc } == true
                    if isMUC { found.append(jid) }
                    pending -= 1
                    if pending == 0 { done(found.sorted()) }
                }
            }
        }
    }

    /// Lists the rooms on a chat service, following result-set paging (XEP-0059).
    func listRooms(on service: String, progress: @escaping ([RoomListing]) -> Void, done: @escaping (String?) -> Void) {
        var all: [RoomListing] = []
        func page(after: String?) {
            let q = XElement("query", ["xmlns": NS.discoItems])
            let set = XElement("set", ["xmlns": NS.rsm], [XElement("max", text: "500")])
            if let after { set.add(XElement("after", text: after)) }
            q.add(set)
            query(service, q, timeout: 30) { res in
                if let err = Self.errorText(res) {
                    // Some servers reject paging requests: retry once without it.
                    if after == nil, res != nil, all.isEmpty {
                        self.query(service, XElement("query", ["xmlns": NS.discoItems]), timeout: 30) { plain in
                            if let err2 = Self.errorText(plain) { return done(err2) }
                            all = Self.parseRooms(plain)
                            progress(all)
                            done(nil)
                        }
                        return
                    }
                    return done(err)
                }
                let rooms = Self.parseRooms(res)
                all += rooms
                progress(all)
                let rsm = res?.child("query", ns: NS.discoItems)?.child("set", ns: NS.rsm)
                if let last = rsm?.child("last")?.text, !last.isEmpty, !rooms.isEmpty, last != after,
                   all.count < (Int(rsm?.child("count")?.text ?? "") ?? Int.max) {
                    page(after: last)
                } else {
                    done(nil)
                }
            }
        }
        page(after: nil)
    }

    private static let usersSuffix = try! NSRegularExpression(pattern: #"\s*\((\d+)(?:/\d+)?\)\s*$"#)

    private static func parseRooms(_ res: XElement?) -> [RoomListing] {
        (res?.child("query", ns: NS.discoItems)?.children("item") ?? []).compactMap { item in
            guard let jid = item.attrs["jid"]?.lowercased() else { return nil }
            var name = item.attrs["name"] ?? ""
            var users: Int?
            // ejabberd/Prosody commonly append the occupant count: "Room name (12)".
            let ns = name as NSString
            if let m = usersSuffix.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)) {
                users = Int(ns.substring(with: m.range(at: 1)))
                name = ns.replacingCharacters(in: m.range, with: "")
            }
            if name.isEmpty { name = JID(jid)?.node ?? jid }
            return RoomListing(jid: jid, name: name, users: users)
        }
    }

    /// Room details from disco#info with the muc#roominfo form.
    func roomInfo(_ jid: String, _ done: @escaping (RoomInfo?) -> Void) {
        query(jid, XElement("query", ["xmlns": NS.discoInfo]), timeout: 10) { res in
            guard let q = res?.child("query", ns: NS.discoInfo) else { return done(nil) }
            var info = RoomInfo()
            info.features = q.children("feature").compactMap { $0.attrs["var"] }
            for field in q.child("x", ns: "jabber:x:data")?.children("field") ?? [] {
                let v = field.child("value")?.text ?? ""
                switch field.attrs["var"] {
                case "muc#roominfo_description": info.description = v
                case "muc#roominfo_subject": info.subject = v
                case "muc#roominfo_occupants": info.occupants = Int(v)
                default: break
                }
            }
            done(info)
        }
    }
}

final class RoomListModel: ObservableObject {
    @Published var service = ""
    @Published var services: [String] = []
    @Published var rooms: [RoomListing] = []
    @Published var loading = false
    @Published var error: String?
    @Published var info: [String: RoomInfo] = [:]
    private var generation = 0

    func discover(_ store: ChatStore) {
        if service.isEmpty, let d = store.myJID?.domain { service = "conference.\(d)" }
        store.discoverChatServices { [weak self] found in
            guard let self else { return }
            self.services = found
            if let first = found.first, !found.contains(self.service) {
                self.service = first
                if self.rooms.isEmpty && !self.loading { self.fetch(store) }
            }
        }
    }

    func fetch(_ store: ChatStore) {
        let svc = service.trimmingCharacters(in: .whitespaces).lowercased()
        guard !svc.isEmpty else { return }
        generation += 1
        let gen = generation
        rooms = []
        info = [:]
        error = nil
        loading = true
        store.listRooms(on: svc, progress: { [weak self] r in
            guard let self, self.generation == gen else { return }
            self.rooms = r
        }, done: { [weak self] err in
            guard let self, self.generation == gen else { return }
            self.loading = false
            self.error = err
        })
    }

    func loadInfo(_ jid: String, _ store: ChatStore) {
        guard info[jid] == nil else { return }
        info[jid] = RoomInfo()
        store.roomInfo(jid) { [weak self] i in
            if let i { self?.info[jid] = i }
        }
    }
}

/// Pidgin's "Room List": browse, search and join the rooms on a chat service.
struct RoomListView: View {
    @EnvironmentObject var store: ChatStore
    @StateObject private var model = RoomListModel()
    @State private var search = ""
    @State private var selection: RoomListing.ID?
    @State private var sortOrder = [KeyPathComparator(\RoomListing.usersSort, order: .reverse)]
    @State private var nick = ""
    @State private var addToList = false

    private var filtered: [RoomListing] {
        let s = search.trimmingCharacters(in: .whitespaces)
        let rows = s.isEmpty ? model.rooms : model.rooms.filter {
            $0.name.localizedCaseInsensitiveContains(s) || $0.jid.localizedCaseInsensitiveContains(s)
                || (model.info[$0.jid]?.description.localizedCaseInsensitiveContains(s) ?? false)
        }
        return rows.sorted(using: sortOrder)
    }

    private var selectedRoom: RoomListing? { model.rooms.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Server")
                TextField("conference.example.com", text: $model.service)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.fetch(store) }
                if !model.services.isEmpty {
                    Menu {
                        ForEach(model.services, id: \.self) { s in
                            Button(s) { model.service = s; model.fetch(store) }
                        }
                    } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Chat services on your server")
                }
                Button(model.loading ? "Loading…" : "Get List") { model.fetch(store) }
                    .disabled(model.loading || !store.isOnline)
            }
            .padding(10)

            Table(filtered, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.name) { r in
                    HStack(spacing: 4) {
                        if store.isInRoom(r.jid) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("You are in this room")
                        }
                        Text(r.name)
                    }
                }
                TableColumn("Room", value: \.node)
                TableColumn("Users", value: \.usersSort) { r in
                    Text(r.users.map(String.init) ?? (model.info[r.jid]?.occupants.map(String.init) ?? "")).monospacedDigit()
                }
                .width(50)
            }
            .contextMenu(forSelectionType: RoomListing.ID.self) { ids in
                if let id = ids.first {
                    Button("Join") { join(id) }
                    Button("Add to Buddy List") { bookmark(id) }
                    Button("Copy Address") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(id, forType: .string)
                    }
                }
            } primaryAction: { ids in
                if let id = ids.first { join(id) }
            }
            .overlay {
                if !store.isOnline {
                    ContentUnavailableView("Not connected", systemImage: "wifi.slash")
                } else if let e = model.error {
                    ContentUnavailableView("Couldn't get the room list", systemImage: "exclamationmark.triangle", description: Text(e))
                } else if model.loading && model.rooms.isEmpty {
                    ProgressView()
                } else if !model.loading && filtered.isEmpty {
                    ContentUnavailableView(model.rooms.isEmpty ? "No rooms" : "No matches", systemImage: "bubble.left.and.bubble.right")
                }
            }

            Divider()
            details.padding(10)
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Find rooms")
        .navigationTitle("Room List")
        .navigationSubtitle(model.loading ? "Loading… \(model.rooms.count) rooms" : "\(filtered.count) of \(model.rooms.count) rooms")
        .frame(minWidth: 520, minHeight: 420)
        .onAppear {
            if nick.isEmpty { nick = store.myNick }
            if model.services.isEmpty { model.discover(store) }
            if model.rooms.isEmpty && !model.loading { model.fetch(store) }
        }
        .onChange(of: selection) { _, id in
            if let id { model.loadInfo(id, store) }
        }
        .onChange(of: store.isOnline) { _, online in
            if online && model.rooms.isEmpty { model.discover(store); model.fetch(store) }
        }
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let r = selectedRoom {
                Text(r.name).font(.headline)
                Text(r.jid).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                let i = model.info[r.jid]
                if let d = i?.description, !d.isEmpty { Text(d).lineLimit(3) }
                if let s = i?.subject, !s.isEmpty { Text("Topic: \(s)").lineLimit(2).foregroundStyle(.secondary) }
                if let f = i?.features {
                    let tags = [("muc_passwordprotected", "Password protected"), ("muc_membersonly", "Members only"),
                                ("muc_moderated", "Moderated")].filter { f.contains($0.0) }.map(\.1)
                    if !tags.isEmpty { Text(tags.joined(separator: " · ")).font(.caption).foregroundStyle(.orange) }
                }
            } else {
                Text("Select a room to see its details. Double-click to join.").foregroundStyle(.secondary)
            }
            HStack {
                Text("Handle")
                TextField("Nickname", text: $nick).textFieldStyle(.roundedBorder).frame(width: 160)
                Toggle("Add to buddy list", isOn: $addToList)
                Spacer()
                Button("Join") { if let id = selection { join(id) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil || nick.trimmingCharacters(in: .whitespaces).isEmpty || !store.isOnline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(_ id: String) -> String {
        model.rooms.first { $0.jid == id }?.name ?? JID(id)?.node ?? id
    }

    private func bookmark(_ id: String) {
        store.addBookmark(RoomBookmark(jid: id, alias: title(id), nick: nick.isEmpty ? store.myNick : nick, autojoin: true))
    }

    private func join(_ id: String) {
        let n = nick.trimmingCharacters(in: .whitespaces)
        if addToList { bookmark(id) }
        store.joinRoom(jid: id, nick: n.isEmpty ? store.myNick : n, title: title(id))
    }
}
