import SwiftUI

struct StatusDot: View {
    let show: PresenceShow
    var size: CGFloat = 9

    var body: some View {
        Circle()
            .fill(show.color.gradient)
            .overlay(Circle().strokeBorder(.black.opacity(0.18), lineWidth: 0.5))
            .frame(width: size, height: size)
    }
}

struct BuddyListView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.openWindow) private var openWindow
    @AppStorage("showOffline") private var showOffline = false
    @AppStorage("collapsedGroups") private var collapsedRaw = ""
    @State private var statusDraft = ""

    private var collapsed: Set<String> {
        Set(collapsedRaw.split(separator: "\n").map(String.init))
    }

    private func expansion(_ group: String) -> Binding<Bool> {
        Binding(
            get: { !collapsed.contains(group) },
            set: { open in
                var s = collapsed
                if open { s.remove(group) } else { s.insert(group) }
                collapsedRaw = s.sorted().joined(separator: "\n")
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                if !store.bookmarks.isEmpty {
                    Section(isExpanded: expansion("\u{1}Chats")) {
                        ForEach(store.bookmarks) { b in
                            RoomRow(bookmark: b)
                        }
                    } header: {
                        Text("Chats")
                    }
                }
                ForEach(store.rosterGroups(showOffline: showOffline)) { group in
                    Section(isExpanded: expansion(group.id)) {
                        ForEach(group.items) { item in
                            BuddyRow(item: item)
                        }
                    } header: {
                        Text("\(group.id) (\(group.online)/\(group.total))")
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if store.roster.isEmpty && store.bookmarks.isEmpty {
                    Text(store.connection == .online ? "No buddies yet" : "Offline")
                        .foregroundStyle(.secondary)
                }
            }

            Divider()
            statusArea
        }
        .frame(minWidth: 220, minHeight: 320)
        .toolbar {
            ToolbarItemGroup {
                Button { store.activeSheet = .newIM } label: { Label("New IM", systemImage: "square.and.pencil") }
                    .help("New Instant Message")
                Button { store.activeSheet = .joinChat } label: { Label("Join Chat", systemImage: "person.3") }
                    .help("Join a Chat")
                Button { openWindow(id: "roomlist") } label: { Label("Room List", systemImage: "list.bullet.rectangle") }
                    .help("Room List: find and join chat rooms")
                Button { store.activeSheet = .addBuddy } label: { Label("Add Buddy", systemImage: "person.badge.plus") }
                    .help("Add Buddy")
            }
        }
        .sheet(item: $store.activeSheet) { kind in
            switch kind {
            case .account: AccountSettingsView(isSheet: true).frame(width: 480)
            case .newIM: NewIMSheet()
            case .joinChat: JoinChatSheet()
            case .addBuddy: AddBuddySheet()
            }
        }
        .alert(
            "Authorization request",
            isPresented: Binding(get: { !store.pendingSubscriptions.isEmpty && store.activeSheet == nil }, set: { _ in }),
            presenting: store.pendingSubscriptions.first
        ) { jid in
            Button("Authorize") { store.answerSubscription(jid, allow: true) }
            Button("Deny", role: .cancel) { store.answerSubscription(jid, allow: false) }
        } message: { jid in
            Text("\(jid) wants to add you to their buddy list.")
        }
        .onAppear {
            store.openConversationsWindow = { openWindow(id: "conversations") }
            statusDraft = store.myStatusText
        }
    }

    private var statusArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch store.connection {
            case .connecting(let msg):
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(msg).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            case .error(let msg):
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(msg).font(.caption).lineLimit(3)
                    Spacer(minLength: 0)
                    Button("Reconnect") { store.reconnectNow() }.controlSize(.small)
                }
            default:
                EmptyView()
            }
            HStack(spacing: 6) {
                StatusDot(show: store.connection == .online ? store.myShow : .offline)
                Picker("", selection: Binding(get: { store.myShow }, set: { store.setStatus($0) })) {
                    ForEach(PresenceShow.allCases) { s in
                        Text(s.label).tag(s)
                    }
                }
                .labelsHidden()
            }
            TextField("Status message", text: $statusDraft)
                .textFieldStyle(.roundedBorder)
                .font(.callout)
                .onSubmit { store.updateStatusMessage(statusDraft) }
        }
        .padding(8)
    }
}

struct BuddyRow: View {
    @EnvironmentObject var store: ChatStore
    let item: RosterItem

    var body: some View {
        let presence = store.bestPresence(item.jid)
        let show = presence?.show ?? .offline
        let unread = store.conversations.first { $0.id == item.jid }?.unread ?? 0
        HStack(spacing: 7) {
            StatusDot(show: show)
            VStack(alignment: .leading, spacing: 1) {
                Text(store.displayName(item.jid))
                    .fontWeight(show == .offline ? .regular : .medium)
                    .foregroundStyle(show == .offline ? .secondary : .primary)
                if let status = presence?.status, !status.isEmpty {
                    Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if item.subscription == "none" || item.subscription == "from" {
                    Text(item.ask == "subscribe" ? "Awaiting authorization" : "Not authorized")
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
            if unread > 0 {
                Text("\(unread)").font(.caption2.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(.red, in: Capsule())
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { store.openChat(with: item.jid) }
        .help(item.jid)
        .contextMenu {
            Button("Send IM") { store.openChat(with: item.jid) }
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.jid, forType: .string)
            }
            Divider()
            Button("Remove Buddy", role: .destructive) { store.removeBuddy(item.jid) }
        }
    }
}

struct RoomRow: View {
    @EnvironmentObject var store: ChatStore
    let bookmark: RoomBookmark

    var body: some View {
        let inRoom = store.isInRoom(bookmark.jid)
        let conv = store.conversations.first { $0.id == bookmark.jid }
        HStack(spacing: 7) {
            Image(systemName: inRoom ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
                .font(.caption)
                .foregroundStyle(inRoom ? Color.accentColor : .secondary)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(bookmark.alias).fontWeight(inRoom ? .medium : .regular)
                Text(bookmark.jid).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let conv, conv.mentions > 0 {
                Text("\(conv.mentions)").font(.caption2.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(.red, in: Capsule())
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { store.joinRoom(jid: bookmark.jid, nick: bookmark.nick, title: bookmark.alias) }
        .contextMenu {
            Button(inRoom ? "Open" : "Join") { store.joinRoom(jid: bookmark.jid, nick: bookmark.nick, title: bookmark.alias) }
            if let conv, inRoom { Button("Leave") { store.close(conv) } }
            Toggle("Auto-join on connect", isOn: Binding(get: { bookmark.autojoin }, set: { _ in store.toggleAutojoin(bookmark.jid) }))
            Divider()
            Button("Remove Chat", role: .destructive) { store.removeBookmark(bookmark.jid) }
        }
    }
}
