import AppKit
import SwiftUI

/// Tabbed conversation window, like Pidgin's.
struct ConversationsWindow: View {
    @EnvironmentObject var store: ChatStore

    var body: some View {
        VStack(spacing: 0) {
            if store.conversations.count > 0 {
                TabStrip()
                Divider()
            }
            if let conv = store.selectedConversation {
                ConversationView(conv: conv)
                    .id(conv.id)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.bubble.right").font(.largeTitle).foregroundStyle(.tertiary)
                    Text("No open conversations").foregroundStyle(.secondary)
                    Text("Double-click a buddy or chat in the Buddy List.").font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 480, minHeight: 320)
        .navigationTitle(store.selectedConversation?.title ?? "Conversations")
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            store.markSelectedRead()
        }
    }
}

struct TabStrip: View {
    @EnvironmentObject var store: ChatStore
    @State private var widths: [String: CGFloat] = [:]
    @State private var drag: TabDrag?
    /// Resets by itself if the system cancels the gesture.
    @GestureState private var dragging = false

    private static let spacing: CGFloat = 3
    private static let space = "tabStrip"

    private struct TabDrag {
        let id: String
        var translation: CGFloat
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Self.spacing) {
                    ForEach(store.conversations) { c in
                        let lifted = drag?.id == c.id
                        TabButton(conv: c, selected: c.id == store.selectedConversationID, lifted: lifted)
                            .background(GeometryReader { g in
                                Color.clear.preference(key: TabWidths.self, value: [c.id: g.size.width])
                            })
                            .offset(x: lifted ? drag?.translation ?? 0 : shift(for: c.id))
                            .animation(lifted ? nil : .easeOut(duration: 0.15), value: dropIndex)
                            .zIndex(lifted ? 1 : 0)
                            .gesture(reorderGesture(c.id))
                            .id(c.id)
                    }
                }
                .coordinateSpace(name: Self.space)
                .onPreferenceChange(TabWidths.self) { widths = $0 }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
            }
            .onChange(of: store.selectedConversationID) { _, id in
                if let id { withAnimation { proxy.scrollTo(id) } }
            }
            .onChange(of: dropIndex) { _, index in
                // Bring hidden tabs into view while dragging past the edge.
                if let index, store.conversations.indices.contains(index) {
                    withAnimation { proxy.scrollTo(store.conversations[index].id) }
                }
            }
            .onChange(of: dragging) { _, active in
                if !active { drag = nil }
            }
        }
        .background(.bar)
    }

    private var draggedIndex: Int? {
        drag.flatMap { d in store.conversations.firstIndex { $0.id == d.id } }
    }

    private var dropIndex: Int? {
        guard let drag, let from = draggedIndex else { return nil }
        return TabReorder.target(widths: store.conversations.map { widths[$0.id] ?? 0 }, spacing: Self.spacing,
                                 dragged: from, translation: drag.translation)
    }

    /// How far a tab slides aside to open a gap for the dragged one.
    private func shift(for id: String) -> CGFloat {
        guard let drag, let from = draggedIndex, let to = dropIndex,
              let i = store.conversations.firstIndex(where: { $0.id == id }) else { return 0 }
        let gap = (widths[drag.id] ?? 0) + Self.spacing
        if from < i && i <= to { return -gap }
        if to <= i && i < from { return gap }
        return 0
    }

    private func reorderGesture(_ id: String) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.space))
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { drag = TabDrag(id: id, translation: $0.translation.width) }
            .onEnded { value in
                drag = TabDrag(id: id, translation: value.translation.width)
                let index = dropIndex
                withAnimation(.easeOut(duration: 0.15)) {
                    if let index { store.moveConversation(id, to: index) }
                    drag = nil
                }
            }
    }
}

private struct TabWidths: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

struct TabButton: View {
    @EnvironmentObject var store: ChatStore
    @ObservedObject var conv: Conversation
    let selected: Bool
    var lifted = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            if conv.isGroup {
                Image(systemName: "number").font(.caption2.bold()).foregroundStyle(conv.joined ? Color.accentColor : .secondary)
            } else {
                StatusDot(show: store.show(for: JID(conv.id)?.bareString ?? conv.id), size: 8)
            }
            Text(conv.title)
                .lineLimit(1)
                .fontWeight(conv.unread > 0 ? .semibold : .regular)
                .foregroundStyle(conv.mentions > 0 || (!conv.isGroup && conv.unread > 0) ? Color.red
                                 : conv.unread > 0 ? Color.blue : Color.primary)
            if conv.typing { Image(systemName: "ellipsis.bubble").font(.caption2).foregroundStyle(.secondary) }
            if conv.unread > 0 { Text("(\(conv.unread))").font(.caption).foregroundStyle(.secondary) }
            Button { store.close(conv) } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.borderless)
            .opacity(hovering || selected ? 1 : 0.3)
            .help(conv.isGroup ? "Leave room" : "Close conversation")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(selected ? Color.accentColor.opacity(0.2) : hovering ? Color.secondary.opacity(0.1) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .background {
            if lifted {
                RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)).shadow(radius: 3, y: 1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { store.selectedConversationID = conv.id }
        .onHover { hovering = $0 }
    }
}

struct ConversationView: View {
    @EnvironmentObject var store: ChatStore
    @ObservedObject var conv: Conversation
    @State private var showPicker = false
    @State private var nickCycle: NickCycle?
    @FocusState private var inputFocused: Bool

    /// The `:partial` word being typed at the end of the draft, if any.
    private var completionToken: String? {
        guard let last = conv.draft.split(whereSeparator: { $0 == " " || $0 == "\n" }).last,
              !conv.draft.hasSuffix(" "), !conv.draft.hasSuffix("\n"),
              last.count >= 2, last.first == ":" || last.first == ";" else { return nil }
        return String(last)
    }

    private var suggestions: [(String, Smiley)] {
        guard let token = completionToken, let theme = store.theme else { return [] }
        return theme.completions(for: token, limit: 40)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if conv.isGroup {
                HSplitView {
                    transcript.frame(minWidth: 260)
                    OccupantList(conv: conv).frame(minWidth: 130, idealWidth: 170, maxWidth: 280)
                }
            } else {
                transcript
            }
            if conv.typing {
                Text("\(conv.title) is typing…")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 2)
            }
            Divider()
            if !suggestions.isEmpty {
                SmileySuggestions(matches: suggestions) { complete(with: $0) }
                Divider()
            }
            inputBar
        }
        .onAppear {
            inputFocused = true
            store.markSelectedRead()
        }
    }

    private var transcript: some View {
        TranscriptView(conversation: conv, theme: store.theme, maxSmiley: store.account.smileyMaxSize)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if conv.isGroup {
                Image(systemName: "bubble.left.and.bubble.right.fill").foregroundStyle(conv.joined ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(conv.title).font(.headline)
                        Text(conv.id).font(.caption).foregroundStyle(.secondary)
                        if !conv.joined {
                            Button("Rejoin") { store.joinRoom(jid: conv.id, nick: conv.myNick, title: conv.title) }
                                .controlSize(.small)
                                .disabled(store.connection != .online)
                        }
                    }
                    if !conv.subject.isEmpty {
                        Text(conv.subject).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                    }
                }
            } else {
                let bare = JID(conv.id)?.bareString ?? conv.id
                let p = store.bestPresence(bare)
                StatusDot(show: p?.show ?? .offline, size: 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text(conv.title).font(.headline)
                    Text([p?.show.label ?? "Offline", p?.status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(conv.isGroup ? "Message \(conv.title)" : "Message", text: $conv.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($inputFocused)
                .onSubmit(send)
                .onKeyPress(.tab) {
                    if let first = suggestions.first {
                        complete(with: first.0)
                        return .handled
                    }
                    guard conv.isGroup else { return .ignored }
                    completeNick()
                    return .handled
                }
                .padding(.vertical, 6)
            if let theme = store.theme {
                Button { showPicker.toggle() } label: {
                    if let icon = theme.iconURL {
                        AnimatedImage(url: icon).frame(width: 20, height: 20)
                    } else {
                        Image(systemName: "face.smiling")
                    }
                }
                .buttonStyle(.borderless)
                .help("Insert smiley")
                .popover(isPresented: $showPicker, arrowEdge: .top) {
                    SmileyPicker(theme: theme) { shortcut in
                        insert(shortcut)
                        showPicker = false
                    }
                }
                .padding(.bottom, 5)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
    }

    private func send() {
        let text = conv.draft
        conv.draft = ""
        store.send(text, in: conv)
        inputFocused = true
    }

    private func insert(_ shortcut: String) {
        if !conv.draft.isEmpty && !conv.draft.hasSuffix(" ") { conv.draft += " " }
        conv.draft += shortcut + " "
        inputFocused = true
    }

    private func complete(with shortcut: String) {
        guard let token = completionToken else { return insert(shortcut) }
        conv.draft = String(conv.draft.dropLast(token.count)) + shortcut + " "
        inputFocused = true
    }

    /// IRC-style nick completion: Tab completes the word being typed to a room member's nick;
    /// pressing Tab again cycles through the other matches. At the start of a line it adds ": ".
    private func completeNick() {
        if let cycle = nickCycle, conv.draft == cycle.result, cycle.matches.count > 1 {
            let next = (cycle.index + 1) % cycle.matches.count
            applyNick(base: cycle.base, matches: cycle.matches, index: next)
            return
        }
        nickCycle = nil
        let draft = conv.draft
        let wordStart = draft.lastIndex(where: { $0 == " " || $0 == "\n" }).map { draft.index(after: $0) } ?? draft.startIndex
        var word = String(draft[wordStart...])
        var base = String(draft[..<wordStart])
        if word.hasPrefix("@") {
            base += "@"
            word.removeFirst()
        }
        guard !word.isEmpty else { return }
        let prefix = word.lowercased()
        let candidates = conv.occupants.keys.filter { $0 != conv.myNick && $0.lowercased().hasPrefix(prefix) }
        guard !candidates.isEmpty else { return NSSound.beep() }

        // Most recent speakers first, then alphabetical.
        var recency: [String: Int] = [:]
        for (i, m) in conv.messages.reversed().enumerated() where m.kind == .incoming && recency[m.nick] == nil {
            recency[m.nick] = i
        }
        let matches = candidates.sorted {
            let a = recency[$0] ?? .max, b = recency[$1] ?? .max
            return a != b ? a < b : $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        applyNick(base: base, matches: matches, index: 0)
    }

    private func applyNick(base: String, matches: [String], index: Int) {
        let atLineStart = base.isEmpty || base == "@"
        let result = base + matches[index] + (atLineStart ? ": " : " ")
        conv.draft = result
        nickCycle = NickCycle(base: base, matches: matches, index: index, result: result)
        inputFocused = true
    }
}

private struct NickCycle {
    let base: String
    let matches: [String]
    let index: Int
    let result: String
}

struct OccupantList: View {
    @EnvironmentObject var store: ChatStore
    @ObservedObject var conv: Conversation

    var body: some View {
        VStack(spacing: 0) {
            Text("\(conv.occupants.count) in room")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 4)
            List(conv.sortedOccupants) { o in
                HStack(spacing: 6) {
                    StatusDot(show: o.show, size: 7)
                    Text(roleMarker(o) + o.nick)
                        .foregroundStyle(o.nick == conv.myNick ? Color.primary : Color(nsColor: NickColors.nsColor(conv.colorSlot(for: o.nick))))
                        .fontWeight(o.nick == conv.myNick ? .semibold : .regular)
                        .lineLimit(1)
                }
                .help([o.realJID, o.status, o.role, o.affiliation].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    if o.nick != conv.myNick { store.openPrivateChat(room: conv, nick: o.nick) }
                }
                .contextMenu {
                    Button("Send Private Message") { store.openPrivateChat(room: conv, nick: o.nick) }
                    Button("Insert Nick") { conv.draft += (conv.draft.isEmpty ? "\(o.nick): " : o.nick) }
                }
            }
            .listStyle(.plain)
        }
    }

    private func roleMarker(_ o: Occupant) -> String {
        switch (o.affiliation, o.role) {
        case ("owner", _): "~"
        case ("admin", _): "&"
        case (_, "moderator"): "@"
        case (_, "visitor"): "-"
        default: ""
        }
    }
}

extension NSColor {
    convenience init(hex: String) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                  blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}
