import AppKit
import SwiftUI

// MARK: - Meetings

struct MeetingsView: View {
    @EnvironmentObject private var store: Store
    @State private var selection: UUID?

    var body: some View {
        HSplitView {
            List(selection: $selection) {
                ForEach(store.data.meetings) { m in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(m.title).fontWeight(.medium).lineLimit(1)
                        Text("\(m.date.formatted(date: .abbreviated, time: .omitted)) · \(m.changeCount) change\(m.changeCount == 1 ? "" : "s")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .tag(m.id)
                    .contextMenu {
                        Button("Delete Meeting Record", role: .destructive) {
                            store.deleteMeeting(m.id)
                        }
                    }
                }
            }
            .frame(minWidth: 240, idealWidth: 280, maxWidth: 360)
            .overlay {
                if store.data.meetings.isEmpty {
                    ContentUnavailableView("No meetings yet", systemImage: "text.bubble",
                                           description: Text("Processed notes are kept here for reference."))
                }
            }

            Group {
                if let m = store.data.meetings.first(where: { $0.id == selection }) {
                    meetingDetail(m)
                } else {
                    ContentUnavailableView("Select a meeting", systemImage: "text.bubble")
                }
            }
            .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Meetings")
    }

    private func meetingDetail(_ m: Meeting) -> some View {
        let related = store.tasks.filter { $0.meetingIds.contains(m.id) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(m.title).font(.title2.bold())
                Text(m.date.formatted(date: .complete, time: .omitted)).foregroundStyle(.secondary)
                if !m.summary.isEmpty {
                    GroupBox("Agent summary") {
                        Text(m.summary).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                }
                if !related.isEmpty {
                    GroupBox("Tasks touched (\(related.count))") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(related) { t in
                                HStack {
                                    Image(systemName: t.status.symbol)
                                    Text("\(t.key) · \(t.title)")
                                    Spacer()
                                    Text(store.ownerName(t)).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !m.attachments.isEmpty {
                    GroupBox("Images (\(m.attachments.count))") {
                        ScrollView(.horizontal) {
                            HStack(spacing: 10) {
                                ForEach(m.attachments, id: \.self) { name in
                                    let url = store.attachmentURL(meetingId: m.id, name: name)
                                    Button {
                                        NSWorkspace.shared.open(url)
                                    } label: {
                                        if let img = NSImage(contentsOf: url) {
                                            Image(nsImage: img)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 160, height: 110)
                                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                        } else {
                                            Label(name, systemImage: "photo").frame(width: 160, height: 110)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .help("Open \(name)")
                                }
                            }
                        }
                    }
                }
                GroupBox("Notes") {
                    Text(m.text.isEmpty ? "(images only)" : m.text)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            }
            .padding()
        }
    }
}

// MARK: - People

struct PeopleView: View {
    @EnvironmentObject private var store: Store
    @State private var emailRequest: EmailRequest?

    var body: some View {
        Form {
            Section {
                ForEach($store.data.people) { $person in
                    HStack(spacing: 12) {
                        Image(systemName: person.isMe ? "person.crop.circle.fill" : "person.crop.circle")
                            .font(.title2)
                            .foregroundStyle(person.isMe ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("Name", text: $person.name)
                                .textFieldStyle(.plain)
                                .fontWeight(.medium)
                            TextField("Aliases / nicknames, comma separated", text: Binding(
                                get: { person.aliases.joined(separator: ", ") },
                                set: { person.aliases = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                            ))
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            if !person.isMe {
                                TextField("Email (saved when you first email them)", text: $person.email)
                                    .textFieldStyle(.plain)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        let open = store.openTasks(of: person.id).count
                        Text("\(open) open").font(.caption).foregroundStyle(.secondary)
                        if person.isMe {
                            Text("Me").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        } else {
                            Button {
                                emailRequest = EmailRequest(personId: person.id)
                            } label: {
                                Image(systemName: "envelope")
                            }
                            .buttonStyle(.borderless)
                            .disabled(open == 0)
                            .help(open == 0 ? "No open tasks to send" : "Email \(person.name)'s open tasks…")
                            Menu {
                                Button("Email tasks…") { emailRequest = EmailRequest(personId: person.id) }
                                    .disabled(open == 0)
                                Button("This is me") { store.setMe(person.id) }
                                Button("Delete", role: .destructive) { store.deletePerson(person.id) }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                    }
                    .padding(.vertical, 4)
                }
            } footer: {
                Text("Aliases help the agent match names from transcripts (e.g. “VS”, “Vaibhav bhai”, common misspellings).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("People")
        .sheet(item: $emailRequest) { req in
            EmailComposerView(request: req).environmentObject(store)
        }
        .toolbar {
            Button {
                store.data.people.append(Person(name: "New person"))
            } label: {
                Label("Add Person", systemImage: "person.badge.plus")
            }
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @AppStorage("geminiModel") private var model = ""
    @State private var apiKey = ""
    @State private var hasKey = Keychain.load() != nil
    @State private var models: [String] = []
    @State private var status: String?
    @State private var busy = false

    var body: some View {
        Form {
            Section("Gemini") {
                if hasKey {
                    LabeledContent("API key") {
                        HStack {
                            Text("Saved in Keychain").foregroundStyle(.secondary)
                            Button("Remove") { Keychain.delete(); hasKey = false; models = [] }
                        }
                    }
                } else {
                    SecureField("API key", text: $apiKey)
                    Button("Save Key") {
                        let k = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !k.isEmpty else { return }
                        hasKey = Keychain.save(k)
                        apiKey = ""
                        if hasKey { Task { await loadModels() } } else { status = "Couldn't save the key to Keychain." }
                    }
                    .disabled(apiKey.isEmpty)
                }

                HStack {
                    TextField("Model", text: $model, prompt: Text("auto (newest Flash)"))
                    if !models.isEmpty {
                        Menu("Choose") {
                            ForEach(models, id: \.self) { m in Button(m) { model = m } }
                        }
                        .fixedSize()
                    }
                    Button(busy ? "Checking…" : "Test & Load Models") { Task { await loadModels() } }
                        .disabled(!hasKey || busy)
                }
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("You") {
                if let me = store.me, let i = store.data.people.firstIndex(where: { $0.id == me.id }) {
                    TextField("Your name", text: $store.data.people[i].name)
                    TextField("Aliases (comma separated)", text: Binding(
                        get: { store.data.people[i].aliases.joined(separator: ", ") },
                        set: { store.data.people[i].aliases = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                    ))
                }
            }

            Section("Data") {
                LabeledContent("Stored at") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.fileURL]) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func loadModels() async {
        guard let key = Keychain.load() else { return }
        busy = true
        defer { busy = false }
        do {
            models = try await GeminiClient.listModels(apiKey: key)
            if model.isEmpty, let pick = GeminiClient.pickDefault(from: models) { model = pick }
            status = "Key works — \(models.count) models available."
        } catch {
            status = error.localizedDescription
        }
    }
}
