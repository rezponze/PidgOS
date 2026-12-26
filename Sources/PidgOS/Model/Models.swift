import SwiftUI

enum PresenceShow: String, CaseIterable, Codable, Identifiable {
    case available, chat, away, xa, dnd, offline

    var id: String { rawValue }

    var label: String {
        switch self {
        case .available: "Available"
        case .chat: "Chatty"
        case .away: "Away"
        case .xa: "Extended Away"
        case .dnd: "Do Not Disturb"
        case .offline: "Offline"
        }
    }

    var color: Color {
        switch self {
        case .available: .green
        case .chat: .mint
        case .away: .yellow
        case .xa: .orange
        case .dnd: .red
        case .offline: .gray
        }
    }

    var rank: Int {
        switch self {
        case .chat: 0
        case .available: 1
        case .away: 2
        case .dnd: 3
        case .xa: 4
        case .offline: 5
        }
    }

    static func from(_ p: XElement) -> PresenceShow {
        if p.attrs["type"] == "unavailable" { return .offline }
        switch p.child("show")?.text.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "away": return .away
        case "xa": return .xa
        case "dnd": return .dnd
        case "chat": return .chat
        default: return .available
        }
    }
}

struct ResourcePresence {
    var show: PresenceShow
    var status: String?
    var priority: Int
}

struct RosterItem: Identifiable, Hashable {
    var id: String { jid }
    let jid: String
    var name: String?
    var groups: [String]
    var subscription: String
    var ask: String?
}

struct RosterGroup: Identifiable {
    let id: String
    let items: [RosterItem]
    let online: Int
    let total: Int
}

struct RoomBookmark: Codable, Identifiable, Hashable {
    var id: String { jid }
    var jid: String
    var alias: String
    var nick: String
    var autojoin: Bool
}

struct AccountConfig: Codable, Equatable {
    var jid = ""
    var resource = "PidgOS"
    var server = ""
    var port = 5222
    var autoLogin = true
    var smileyTheme = ""
    var smileyMaxSize = 96
    var importedFromPidgin = false
}

struct ChatMessage: Identifiable {
    enum Kind { case incoming, outgoing, system, error }
    let id = UUID()
    var date: Date
    var nick: String
    var body: String
    var kind: Kind
    var history = false
    var mention = false
    var colorizeNick = false
    /// Color slot chosen by the room (see NickColors); nil falls back to the nick's default.
    var nickSlot: Int?
}

struct Occupant: Identifiable {
    var id: String { nick }
    var nick: String
    var show: PresenceShow
    var status: String?
    var role: String
    var affiliation: String
    var realJID: String?

    var roleRank: Int {
        switch role {
        case "moderator": 0
        case "participant": 1
        case "visitor": 2
        default: 3
        }
    }
}

final class Conversation: ObservableObject, Identifiable {
    let id: String
    let isGroup: Bool
    @Published var title: String
    @Published private(set) var messages: [ChatMessage] = []
    /// Monotonic count of appended messages (survives trimming); drives incremental rendering.
    @Published private(set) var totalAppended = 0
    @Published private(set) var clearGeneration = 0
    @Published var unread = 0
    @Published var mentions = 0
    @Published var occupants: [String: Occupant] = [:]
    @Published var subject = ""
    @Published var joined = false
    @Published var myNick = ""
    @Published var typing = false
    @Published var draft = ""
    var lastResource: String?
    var joinAttempts = 0
    /// Room nick → color slot, and when each nick last said something (used for colors and join/part hiding).
    var nickColors: [String: Int] = [:]
    var lastSpoke: [String: Date] = [:]

    init(id: String, isGroup: Bool, title: String) {
        self.id = id
        self.isGroup = isGroup
        self.title = title
    }

    func append(_ m: ChatMessage) {
        ChatLogger.shared.log(m, in: self)
        messages.append(m)
        totalAppended += 1
        if messages.count > 1500 { messages.removeFirst(messages.count - 1000) }
    }

    func system(_ text: String, error: Bool = false) {
        append(ChatMessage(date: Date(), nick: "", body: text, kind: error ? .error : .system))
    }

    func clear() {
        messages.removeAll()
        clearGeneration += 1
    }

    var sortedOccupants: [Occupant] {
        occupants.values.sorted {
            $0.roleRank != $1.roleRank ? $0.roleRank < $1.roleRank
                : $0.nick.localizedCaseInsensitiveCompare($1.nick) == .orderedAscending
        }
    }
}

enum SheetKind: String, Identifiable {
    case account, newIM, joinChat, addBuddy
    var id: String { rawValue }
}
