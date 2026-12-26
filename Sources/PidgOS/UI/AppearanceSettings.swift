import AppKit
import SwiftUI

/// App-wide light/dark override, independent of the macOS setting.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    static let key = "appearance"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "Use System Setting"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    static var current: AppAppearance {
        AppAppearance(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
    }

    /// Applies to every window, including the web-based transcripts (via prefers-color-scheme).
    static func apply(_ a: AppAppearance = current) {
        NSApp.appearance = a.nsAppearance
    }
}

struct GeneralSettingsView: View {
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system
    @ObservedObject private var chat = ChatPrefs.shared

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                Text("Overrides the macOS light/dark setting for PidgOS only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Logging") {
                Toggle("Log all instant messages", isOn: $chat.logIMs)
                Toggle("Log all chats", isOn: $chat.logChats)
                HStack {
                    Text("Saved in Pidgin's format, in ~/.purple/logs, so Pidgin sees the same history.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Show Logs") {
                        let dir = ChatLogger.logsRoot
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(dir)
                    }
                }
            }
            Section("Join/Part Messages in Chat Rooms") {
                Picker("Join/leave messages", selection: $chat.joinPart) {
                    ForEach(ChatPrefs.JoinPart.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                if chat.joinPart == .inactive {
                    Stepper("User inactivity timeout: \(chat.inactivityMinutes) min",
                            value: $chat.inactivityMinutes, in: 1...240)
                    Stepper("Minimum room size: \(chat.minRoomSize)", value: $chat.minRoomSize, in: 0...1000)
                    Toggle("Apply hiding rules to buddies", isOn: $chat.applyToBuddies)
                }
                Text("Like Pidgin's Join/Part Hiding plugin. Hidden notices also don't play the join/leave sounds.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: appearance) { _, a in AppAppearance.apply(a) }
    }
}

/// Chat room preferences (Pidgin's Join/Part Hiding plugin).
final class ChatPrefs: ObservableObject {
    static let shared = ChatPrefs()

    enum JoinPart: String, CaseIterable, Identifiable {
        case show, inactive, hideAll
        var id: String { rawValue }
        var label: String {
            switch self {
            case .show: "Show all"
            case .inactive: "Hide for people who haven't spoken recently"
            case .hideAll: "Hide all"
            }
        }
    }

    private static let d = UserDefaults.standard
    @Published var joinPart: JoinPart { didSet { Self.d.set(joinPart.rawValue, forKey: "joinPart") } }
    @Published var inactivityMinutes: Int { didSet { Self.d.set(inactivityMinutes, forKey: "joinPartDelay") } }
    @Published var minRoomSize: Int { didSet { Self.d.set(minRoomSize, forKey: "joinPartThreshold") } }
    @Published var applyToBuddies: Bool { didSet { Self.d.set(applyToBuddies, forKey: "joinPartBuddies") } }
    @Published var logIMs: Bool { didSet { Self.d.set(logIMs, forKey: "logIMs") } }
    @Published var logChats: Bool { didSet { Self.d.set(logChats, forKey: "logChats") } }

    private init() {
        // Logging: Pidgin's /purple/logging settings until changed here.
        let pidginLog = PurpleImport.loggingPrefs()
        logIMs = Self.d.object(forKey: "logIMs") as? Bool ?? pidginLog.ims
        logChats = Self.d.object(forKey: "logChats") as? Bool ?? pidginLog.chats
        if let saved = Self.d.string(forKey: "joinPart").flatMap(JoinPart.init(rawValue:)) {
            joinPart = saved
            inactivityMinutes = Self.d.integer(forKey: "joinPartDelay")
            minRoomSize = Self.d.integer(forKey: "joinPartThreshold")
            applyToBuddies = Self.d.bool(forKey: "joinPartBuddies")
        } else {
            let p = PurpleImport.joinPartPrefs()
            joinPart = p.enabled ? .inactive : .show
            inactivityMinutes = p.delay
            minRoomSize = p.threshold
            applyToBuddies = p.hideBuddies
            Self.d.set(joinPart.rawValue, forKey: "joinPart")
            Self.d.set(inactivityMinutes, forKey: "joinPartDelay")
            Self.d.set(minRoomSize, forKey: "joinPartThreshold")
            Self.d.set(applyToBuddies, forKey: "joinPartBuddies")
        }
    }
}

extension PurpleImport {
    /// Pidgin's Preferences → Logging (Pidgin defaults to logging both).
    static func loggingPrefs() -> (ims: Bool, chats: Bool) {
        guard let doc = try? XMLDocument(contentsOf: root.appendingPathComponent("prefs.xml"), options: []) else { return (true, true) }
        func flag(_ name: String) -> Bool {
            let v = (try? doc.nodes(forXPath: "/pref/pref[@name='purple']/pref[@name='logging']/pref[@name='\(name)']/@value"))?.first?.stringValue
            return v.map { $0 == "1" } ?? true
        }
        return (flag("log_ims"), flag("log_chats"))
    }

    /// Pidgin's Join/Part Hiding plugin: whether it's loaded, and its settings (Pidgin's defaults otherwise).
    static func joinPartPrefs() -> (enabled: Bool, delay: Int, threshold: Int, hideBuddies: Bool) {
        var r = (enabled: false, delay: 10, threshold: 20, hideBuddies: false)
        guard let doc = try? XMLDocument(contentsOf: root.appendingPathComponent("prefs.xml"), options: []) else { return r }
        let loaded = (try? doc.nodes(forXPath: "/pref/pref[@name='pidgin']/pref[@name='plugins']/pref[@name='loaded']/item/@value")) ?? []
        r.enabled = loaded.contains { ($0.stringValue ?? "").hasSuffix("joinpart.so") }
        for node in (try? doc.nodes(forXPath: "//pref[@name='plugins']/pref[@name='core']/pref[@name='joinpart']/pref")) ?? [] {
            guard let el = node as? XMLElement, let v = el.attribute(forName: "value")?.stringValue else { continue }
            switch el.attribute(forName: "name")?.stringValue {
            case "delay": r.delay = Int(v) ?? r.delay
            case "threshold": r.threshold = Int(v) ?? r.threshold
            case "hide_buddies": r.hideBuddies = v == "1"
            default: break
            }
        }
        return r
    }
}
