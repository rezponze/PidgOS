import AppKit
import SwiftUI

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--probe"), i + 1 < args.count {
            Probe.run(domain: args[i + 1])
        } else if let i = args.firstIndex(of: "--smileys"), i + 1 < args.count {
            Probe.smileys(text: args[i + 1])
        } else if args.contains("--rooms") {
            Probe.rooms()
        } else if args.contains("--logtest") {
            // Writes a sample room and IM log (set PIDGOS_LOG_ROOT to a scratch folder).
            let room = Conversation(id: "testroom@conference.example.com", isGroup: true, title: "testroom")
            room.append(ChatMessage(date: Date().addingTimeInterval(-86400), nick: "alice", body: "old history <b>& stuff</b>", kind: .incoming, history: true))
            room.system("bob entered the room.")
            room.append(ChatMessage(date: Date(), nick: "bob", body: "see https://example.com/a?b=1&c=2\nsecond line", kind: .incoming))
            room.append(ChatMessage(date: Date(), nick: "bob", body: "/me waves", kind: .incoming))
            room.append(ChatMessage(date: Date(), nick: "me", body: "hi :smug:", kind: .outgoing))
            room.system("Could not deliver", error: true)
            let im = Conversation(id: "friend@example.com/x", isGroup: false, title: "friend")
            im.append(ChatMessage(date: Date(), nick: "friend", body: "hello", kind: .incoming))
            ChatLogger.shared.closeAll()
            exit(0)
        } else if args.contains("--colors") {
            print("joinpart:", PurpleImport.joinPartPrefs())
            print(NickColors.light.joined(separator: " "))
            print(NickColors.dark.joined(separator: " "))
            exit(0)
        } else if args.contains("--sounds") {
            let p = PurpleImport.soundPrefs()
            print(p.map { "method=\($0.method) cmd=\($0.command) focus=\($0.playWhenFocused) while=\($0.whenStatus) vol=\($0.volume) mute=\($0.mute)\non: " + SoundEvent.allCases.filter($0.isEnabled).map(\.rawValue).joined(separator: ", ") } ?? "none")
            exit(0)
        } else {
            PidgOSApp.main()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        AppAppearance.apply()
        NSApp.activate(ignoringOtherApps: true)
        ChatStore.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        ChatStore.shared.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidBecomeActive(_ notification: Notification) {
        ChatStore.shared.markSelectedRead()
    }
}

struct PidgOSApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var store = ChatStore.shared

    var body: some Scene {
        Window("Buddy List", id: "buddylist") {
            BuddyListView().environmentObject(store)
        }
        .defaultSize(width: 300, height: 640)
        .commands { AppCommands(store: store) }

        Window("Conversations", id: "conversations") {
            ConversationsWindow().environmentObject(store).tileableWindow()
        }
        .defaultSize(width: 860, height: 600)

        Window("Room List", id: "roomlist") {
            RoomListView().environmentObject(store).tileableWindow()
        }
        .defaultSize(width: 640, height: 560)

        Settings {
            TabView {
                GeneralSettingsView()
                    .tabItem { Label("General", systemImage: "gearshape") }
                AccountSettingsView().environmentObject(store)
                    .tabItem { Label("Account", systemImage: "person.crop.circle") }
                SoundSettingsView()
                    .tabItem { Label("Sounds", systemImage: "speaker.wave.2") }
            }
            .frame(width: 520)
        }
    }
}

struct AppCommands: Commands {
    @ObservedObject var store: ChatStore
    @Environment(\.openWindow) private var openWindow
    @AppStorage("showOffline") private var showOffline = false
    @ObservedObject private var sounds = SoundPlayer.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Instant Message…") { focusBuddyList(); store.activeSheet = .newIM }
                .keyboardShortcut("n")
            Button("Join a Chat…") { focusBuddyList(); store.activeSheet = .joinChat }
                .keyboardShortcut("j")
            Button("Room List…") { openWindow(id: "roomlist") }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Add Buddy…") { focusBuddyList(); store.activeSheet = .addBuddy }
                .keyboardShortcut("b", modifiers: [.command, .shift])
        }
        CommandMenu("Buddies") {
            Toggle("Show Offline Buddies", isOn: $showOffline)
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("Close Conversation") {
                if let c = store.selectedConversation { store.close(c) }
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(store.selectedConversation == nil)
            Button("Next Conversation") { store.selectAdjacent(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Conversation") { store.selectAdjacent(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Toggle("Mute Sounds", isOn: $sounds.prefs.mute)
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Divider()
            Button("Reconnect") { store.reconnectNow() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
        }
        CommandGroup(before: .windowList) {
            Button("Buddy List") { openWindow(id: "buddylist") }
                .keyboardShortcut("1")
            Button("Conversations") { openWindow(id: "conversations") }
                .keyboardShortcut("2")
            Divider()
        }
    }

    private func focusBuddyList() { openWindow(id: "buddylist") }
}

/// Command-line diagnostics (no credentials involved).
enum Probe {
    /// Connects, negotiates STARTTLS and reports the server's SASL mechanisms, without logging in.
    static func run(domain: String) {
        guard let jid = JID("probe@\(domain)") else { return }
        let client = XMPPClient(jid: jid, password: "", resource: "probe", server: nil, port: 5222)
        client.probeOnly = true
        if ProcessInfo.processInfo.environment["PIDGOS_DEBUG"] != nil { client.log = { print($0) } }
        var finished = false
        client.onState = { st in
            print("state:", st)
            if case .error = st { finished = true }
        }
        client.connect()
        let deadline = Date().addingTimeInterval(20)
        while !finished && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
        exit(finished ? 0 : 1)
    }

    /// Logs in as the saved account (resource "probe", no presence sent) and lists chat services and rooms.
    static func rooms() {
        let store = ChatStore.shared
        guard let jid = store.myJID, let pw = Keychain.password(for: jid.bareString) else { print("no account"); exit(1) }
        let client = XMPPClient(jid: jid, password: pw, resource: "probe-\(Int.random(in: 1000...9999))",
                                server: store.account.server, port: store.account.port)
        var finished = false
        func q(_ to: String, _ ns: String, _ done: @escaping (XElement) -> Void) {
            client.sendIQ(XElement("iq", ["type": "get", "to": to], [XElement("query", ["xmlns": ns])]), handler: done)
        }
        client.onState = { st in
            print("state:", st)
            switch st {
            case .online:
                q(jid.domain, NS.discoItems) { res in
                    let items = res.child("query", ns: NS.discoItems)?.children("item").compactMap { $0.attrs["jid"] } ?? []
                    print("server items:", items)
                    let svc = items.first { $0.hasPrefix("conference.") } ?? "conference.\(jid.domain)"
                    q(svc, NS.discoItems) { r in
                        let rooms = r.child("query", ns: NS.discoItems)?.children("item") ?? []
                        print("type=\(r.attrs["type"] ?? "") rooms on \(svc): \(rooms.count)")
                        for i in rooms.prefix(8) { print("  ", i.attrs["jid"] ?? "", "|", i.attrs["name"] ?? "") }
                        if let set = r.child("query", ns: NS.discoItems)?.child("set", ns: NS.rsm) { print("rsm:", set.elements.map { "\($0.localName)=\($0.text)" }) }
                        finished = true
                    }
                }
            case .error: finished = true
            default: break
            }
        }
        client.connect()
        let deadline = Date().addingTimeInterval(40)
        while !finished && Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
        client.disconnect()
        exit(finished ? 0 : 1)
    }

    static func smileys(text: String) {
        let name = PurpleImport.preferredSmileyTheme() ?? PurpleImport.smileyThemes().first?.name ?? ""
        guard let theme = SmileyTheme(directory: PurpleImport.smileysDirectory.appendingPathComponent(name)) else {
            print("no theme")
            exit(1)
        }
        print("theme \(theme.title): \(theme.smileys.count) smileys, \(theme.allShortcuts.count) shortcuts")
        print(MessageRenderer.body(text, theme: theme))
        exit(0)
    }
}
