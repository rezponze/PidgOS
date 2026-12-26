import SwiftUI

struct AccountSettingsView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    var isSheet = false

    @State private var config = AccountConfig()
    @State private var password = ""
    @State private var portText = "5222"
    @State private var pidginAccountName: String?
    @State private var note: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("XMPP Account") {
                    TextField("Address", text: $config.jid, prompt: Text("user@example.com"))
                    SecureField("Password", text: $password, prompt: Text("Stored in your Keychain"))
                    TextField("Resource", text: $config.resource, prompt: Text("PidgOS"))
                    Toggle("Connect automatically at launch", isOn: $config.autoLogin)
                }
                Section("Connection") {
                    TextField("Connect server", text: $config.server, prompt: Text("Automatic (DNS SRV)"))
                    TextField("Port", text: $portText)
                    Text("TLS is always required.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Smileys") {
                    Picker("Theme", selection: $config.smileyTheme) {
                        Text("None").tag("")
                        ForEach(PurpleImport.smileyThemes(), id: \.name) { t in
                            Text(t.title).tag(t.name)
                        }
                    }
                    Stepper("Maximum size: \(config.smileyMaxSize) px", value: $config.smileyMaxSize, in: 16...256, step: 8)
                    Text("Themes are loaded from ~/.purple/smileys").font(.caption).foregroundStyle(.secondary)
                }
                if let note {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            HStack {
                Button("Import from Pidgin") { importFromPidgin() }
                    .disabled(PurpleImport.jabberAccounts().isEmpty)
                Spacer()
                if isSheet { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                Button("Save & Connect") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(JID(config.jid)?.node == nil)
            }
            .padding()
        }
        .frame(minHeight: 520)
        .onAppear(perform: load)
    }

    private func load() {
        config = store.account
        portText = String(config.port)
        if let bare = JID(config.jid)?.bareString { password = Keychain.password(for: bare) ?? "" }
        if config.jid.isEmpty { importFromPidgin() }
    }

    private func importFromPidgin() {
        guard let acct = PurpleImport.jabberAccounts().first else {
            note = "No XMPP account found in ~/.purple/accounts.xml."
            return
        }
        config.jid = acct.jid
        if !acct.resource.isEmpty { config.resource = acct.resource }
        config.server = acct.connectServer ?? ""
        config.port = acct.port
        portText = String(acct.port)
        if let pw = acct.password, !pw.isEmpty { password = pw }
        if config.smileyTheme.isEmpty { config.smileyTheme = PurpleImport.preferredSmileyTheme() ?? "" }
        pidginAccountName = acct.name
        let rooms = PurpleImport.chats(forAccountName: acct.name).count
        note = "Imported \(acct.jid) from Pidgin" + (rooms > 0 ? " with \(rooms) saved chats." : ".")
            + (acct.password == nil ? " Pidgin didn't store a password; enter it above." : "")
    }

    private func save() {
        config.port = Int(portText) ?? 5222
        store.saveAccount(config, password: password, pidginAccountName: pidginAccountName)
        if isSheet { dismiss() }
    }
}

struct NewIMSheet: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var jid = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Instant Message").font(.headline)
            TextField("Buddy address", text: $jid, prompt: Text("friend@\(store.myJID?.domain ?? "example.com")"))
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open") {
                    var target = jid.trimmingCharacters(in: .whitespaces)
                    if !target.contains("@"), let d = store.myJID?.domain { target += "@\(d)" }
                    store.openChat(with: target)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(jid.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
    }
}

struct JoinChatSheet: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var room = ""
    @State private var server = ""
    @State private var nick = ""
    @State private var alias = ""
    @State private var save = true
    @State private var autojoin = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Join a Chat").font(.headline)
            Form {
                TextField("Room", text: $room)
                TextField("Server", text: $server)
                TextField("Handle", text: $nick)
                Toggle("Add to buddy list", isOn: $save)
                if save {
                    TextField("Alias", text: $alias, prompt: Text(room))
                    Toggle("Auto-join on connect", isOn: $autojoin)
                }
            }
            .frame(width: 340)
            HStack {
                Button("Room List…") { dismiss(); openWindow(id: "roomlist") }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Join") { join() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(room.isEmpty || server.isEmpty || nick.isEmpty)
            }
        }
        .padding(20)
        .onAppear {
            server = "conference.\(store.myJID?.domain ?? "")"
            nick = store.myNick
        }
    }

    private func join() {
        let jid = "\(room.trimmingCharacters(in: .whitespaces))@\(server.trimmingCharacters(in: .whitespaces))".lowercased()
        let title = alias.isEmpty ? room : alias
        if save { store.addBookmark(RoomBookmark(jid: jid, alias: title, nick: nick, autojoin: autojoin)) }
        store.joinRoom(jid: jid, nick: nick, title: title)
        dismiss()
    }
}

struct AddBuddySheet: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var jid = ""
    @State private var alias = ""
    @State private var group = "Buddies"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Buddy").font(.headline)
            Form {
                TextField("Address", text: $jid, prompt: Text("friend@\(store.myJID?.domain ?? "example.com")"))
                TextField("Alias", text: $alias, prompt: Text("Optional"))
                TextField("Group", text: $group)
            }
            .frame(width: 340)
            Text("They'll be asked to authorize you.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    var target = jid.trimmingCharacters(in: .whitespaces)
                    if !target.contains("@"), let d = store.myJID?.domain { target += "@\(d)" }
                    store.addBuddy(target, alias: alias, group: group)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(jid.isEmpty || store.connection != .online)
            }
        }
        .padding(20)
    }
}
