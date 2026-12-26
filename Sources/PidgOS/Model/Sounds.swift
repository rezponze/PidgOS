import AppKit
import SwiftUI

/// Pidgin's sound events, keyed by the names Pidgin uses in prefs.xml (`/pidgin/sound/enabled/<key>`).
enum SoundEvent: String, CaseIterable, Codable, Identifiable {
    case login, logout, im_recv, first_im_recv, send_im, join_chat, left_chat
    case send_chat_msg, chat_msg_recv, nick_said, sent_attention, got_attention

    var id: String { rawValue }

    /// Labels as shown in Pidgin's Preferences → Sounds.
    var label: String {
        switch self {
        case .login: "Buddy logs in"
        case .logout: "Buddy logs out"
        case .im_recv: "Message received"
        case .first_im_recv: "Message received begins conversation"
        case .send_im: "Message sent"
        case .join_chat: "Person enters chat"
        case .left_chat: "Person leaves chat"
        case .send_chat_msg: "You talk in chat"
        case .chat_msg_recv: "Others talk in chat"
        case .nick_said: "Someone says your username in chat"
        case .sent_attention: "Attention sent"
        case .got_attention: "Attention received"
        }
    }

    /// Pidgin's stock sound for each event.
    var defaultFile: String {
        switch self {
        case .login, .join_chat: "login.wav"
        case .logout, .left_chat: "logout.wav"
        case .im_recv, .chat_msg_recv: "receive.wav"
        case .send_im, .send_chat_msg: "send.wav"
        case .first_im_recv, .nick_said, .sent_attention, .got_attention: "alert.wav"
        }
    }

    /// Pidgin's out-of-the-box enabled state.
    var enabledByDefault: Bool {
        switch self {
        case .login, .logout, .im_recv, .first_im_recv, .send_im, .nick_said, .sent_attention, .got_attention: true
        default: false
        }
    }
}

/// Mirrors Pidgin's Preferences → Sounds page.
struct SoundPrefs: Codable, Equatable {
    enum Method: String, Codable, CaseIterable { case automatic, custom, nosound }
    /// Pidgin's `/purple/sound/while_status`.
    enum WhenStatus: Int, Codable, CaseIterable {
        case available = 1, away = 2, always = 3
        var label: String {
            switch self {
            case .available: "Only when available"
            case .away: "Only when not available"
            case .always: "Always"
            }
        }
    }

    var method: Method = .automatic
    var command = ""
    var playWhenFocused = true
    var whenStatus: WhenStatus = .always
    var volume = 50
    var mute = false
    var enabled: [SoundEvent: Bool] = Dictionary(uniqueKeysWithValues: SoundEvent.allCases.map { ($0, $0.enabledByDefault) })
    /// Custom sound file per event; missing or empty means Pidgin's stock sound.
    var files: [SoundEvent: String] = [:]

    func isEnabled(_ e: SoundEvent) -> Bool { enabled[e] ?? e.enabledByDefault }
}

extension PurpleImport {
    /// Reads `/pidgin/sound` and `/purple/sound` from ~/.purple/prefs.xml.
    static func soundPrefs() -> SoundPrefs? {
        guard let doc = try? XMLDocument(contentsOf: root.appendingPathComponent("prefs.xml"), options: []),
              let pidgin = (try? doc.nodes(forXPath: "/pref/pref[@name='pidgin']/pref[@name='sound']"))?.first as? XMLElement
        else { return nil }

        func value(_ el: XMLElement?, _ name: String) -> String? {
            el?.elements(forName: "pref").first { $0.attribute(forName: "name")?.stringValue == name }?
                .attribute(forName: "value")?.stringValue
        }
        func group(_ name: String) -> XMLElement? {
            pidgin.elements(forName: "pref").first { $0.attribute(forName: "name")?.stringValue == name }
        }

        var p = SoundPrefs()
        p.method = SoundPrefs.Method(rawValue: value(pidgin, "method") ?? "") ?? .automatic
        p.command = value(pidgin, "command") ?? ""
        p.playWhenFocused = value(pidgin, "conv_focus") != "0"
        p.mute = value(pidgin, "mute") == "1"
        p.volume = Int(value(pidgin, "volume") ?? "") ?? 50
        let enabled = group("enabled"), files = group("file")
        for e in SoundEvent.allCases {
            if let v = value(enabled, e.rawValue) { p.enabled[e] = v == "1" }
            if let f = value(files, e.rawValue), !f.isEmpty { p.files[e] = f }
        }
        if let purple = (try? doc.nodes(forXPath: "/pref/pref[@name='purple']/pref[@name='sound']"))?.first as? XMLElement,
           let s = Int(value(purple, "while_status") ?? ""), let w = SoundPrefs.WhenStatus(rawValue: s) {
            p.whenStatus = w
        }
        return p
    }
}

/// Plays Pidgin sound events according to `SoundPrefs`.
final class SoundPlayer: ObservableObject {
    static let shared = SoundPlayer()

    @Published var prefs: SoundPrefs {
        didSet { if let d = try? JSONEncoder().encode(prefs) { UserDefaults.standard.set(d, forKey: "soundPrefs") } }
    }

    /// Like Pidgin, buddy sign-on/off sounds are muted briefly after connecting (initial presence flood).
    private var quietUntil = Date.distantPast
    private var playing: [NSSound] = []

    private init() {
        if let d = UserDefaults.standard.data(forKey: "soundPrefs"), let p = try? JSONDecoder().decode(SoundPrefs.self, from: d) {
            prefs = p
        } else {
            prefs = PurpleImport.soundPrefs() ?? SoundPrefs()
        }
    }

    func importFromPidgin() {
        if let p = PurpleImport.soundPrefs() { prefs = p }
    }

    func didConnect() { quietUntil = Date().addingTimeInterval(10) }

    /// Locations searched for Pidgin's stock sounds.
    static var stockDirectories: [URL] {
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r.appendingPathComponent("sounds")) }
        dirs.append(URL(fileURLWithPath: "/opt/homebrew/share/sounds/purple"))
        dirs.append(URL(fileURLWithPath: "/usr/local/share/sounds/purple"))
        return dirs
    }

    func fileURL(for e: SoundEvent) -> URL? {
        if let custom = prefs.files[e], !custom.isEmpty {
            let url = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return Self.stockDirectories.map { $0.appendingPathComponent(e.defaultFile) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// - Parameters:
    ///   - focused: whether the conversation the event belongs to currently has focus.
    ///   - available: whether our own status counts as available.
    func play(_ e: SoundEvent, focused: Bool = false, available: Bool = true) {
        guard !prefs.mute, prefs.method != .nosound, prefs.isEnabled(e) else { return }
        if focused && !prefs.playWhenFocused { return }
        switch prefs.whenStatus {
        case .available where !available, .away where available: return
        default: break
        }
        if (e == .login || e == .logout) && Date() < quietUntil { return }
        preview(e)
    }

    /// Plays the sound for an event regardless of the enable/mute settings (the "Test" button).
    func preview(_ e: SoundEvent) {
        guard let url = fileURL(for: e) else { return }
        if prefs.method == .custom, !prefs.command.trimmingCharacters(in: .whitespaces).isEmpty {
            runCommand(url)
        } else {
            guard let s = NSSound(contentsOf: url, byReference: true) else { return }
            s.volume = Float(max(0, min(100, prefs.volume))) / 100
            playing.append(s)
            playing.removeAll { !$0.isPlaying && $0 !== s }
            s.play()
        }
    }

    /// Pidgin's "Command" method: `%s` is replaced by the file, otherwise the file is appended.
    private func runCommand(_ url: URL) {
        let quoted = "'" + url.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let cmd = prefs.command.contains("%s")
            ? prefs.command.replacingOccurrences(of: "%s", with: quoted)
            : prefs.command + " " + quoted
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", cmd]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "")
        p.environment = env
        try? p.run()
    }
}

// MARK: - Preferences UI

struct SoundSettingsView: View {
    @ObservedObject var player = SoundPlayer.shared
    @State private var selectedID: SoundEvent.ID? = SoundEvent.im_recv.id
    private var selected: SoundEvent? { selectedID.flatMap(SoundEvent.init(rawValue:)) }

    var body: some View {
        Form {
            Section("Sound Method") {
                Picker("Method", selection: $player.prefs.method) {
                    Text("Automatic").tag(SoundPrefs.Method.automatic)
                    Text("Command").tag(SoundPrefs.Method.custom)
                    Text("No sounds").tag(SoundPrefs.Method.nosound)
                }
                if player.prefs.method == .custom {
                    TextField("Sound command", text: $player.prefs.command, prompt: Text("afplay %s"))
                    Text("%s for filename").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Sound Options") {
                Toggle("Sounds when conversation has focus", isOn: $player.prefs.playWhenFocused)
                Picker("Enable sounds", selection: $player.prefs.whenStatus) {
                    ForEach(SoundPrefs.WhenStatus.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                HStack {
                    Text("Volume")
                    Slider(value: Binding(get: { Double(player.prefs.volume) },
                                          set: { player.prefs.volume = Int($0) }), in: 0...100)
                    Text("\(player.prefs.volume)").monospacedDigit().frame(width: 30, alignment: .trailing)
                }
                .disabled(player.prefs.method != .automatic)
                Toggle("Mute sounds", isOn: $player.prefs.mute)
            }
            Section("Sound Events") {
                Table(SoundEvent.allCases, selection: $selectedID) {
                    TableColumn("Play") { e in
                        Toggle("", isOn: Binding(get: { player.prefs.isEnabled(e) },
                                                 set: { player.prefs.enabled[e] = $0 }))
                            .labelsHidden()
                    }
                    .width(36)
                    TableColumn("Event") { e in Text(e.label) }
                }
                .frame(height: 260)
                if let e = selected {
                    HStack {
                        Text(fileLabel(e)).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Spacer()
                        Button("Browse…") { browse(e) }
                        Button("Test") { player.preview(e) }
                        Button("Reset") { player.prefs.files[e] = nil }
                            .disabled(player.prefs.files[e] == nil)
                    }
                }
            }
            Section {
                Button("Import Sound Settings from Pidgin") { player.importFromPidgin() }
            }
        }
        .formStyle(.grouped)
    }

    private func fileLabel(_ e: SoundEvent) -> String {
        if let f = player.prefs.files[e], !f.isEmpty { return f }
        return "(default) \(e.defaultFile)"
    }

    private func browse(_ e: SoundEvent) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { player.prefs.files[e] = url.path }
    }
}
