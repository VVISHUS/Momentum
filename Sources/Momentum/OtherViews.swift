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
                if !m.model.isEmpty {
                    Label("\(m.model) · \(m.geminiCalls) Gemini call\(m.geminiCalls == 1 ? "" : "s")", systemImage: "sparkles")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !m.summary.isEmpty {
                    GroupBox("Agent summary") {
                        Text(m.summary).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                }
                if !m.reasoning.isEmpty {
                    GroupBox {
                        DisclosureGroup("Show Gemini's reasoning") {
                            Text(m.reasoning).font(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                    } label: {
                        Text("Gemini's reasoning")
                    }
                }
                if !related.isEmpty {
                    GroupBox("Tasks touched (\(related.count))") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(related) { t in
                                HStack {
                                    Image(systemName: t.status.symbol)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(t.key) · \(t.title)")
                                        if let info = t.estimateInfo {
                                            Text("~\(TimeText.minutes(info.minutes))" + (info.reason.isEmpty ? "" : " — \(info.reason)"))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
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

            GeminiQuotaSection()
            GeminiUsageSection()

            Section("Data") {
                LabeledContent("Stored at") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.fileURL]) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 720)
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

// MARK: - Recently Deleted

struct DeletedTasksView: View {
    @EnvironmentObject private var store: Store
    @State private var selection = Set<UUID>()
    @State private var deletePrompt: DeletePrompt?

    var body: some View {
        let tasks = store.deletedTasks
        List(selection: $selection) {
            ForEach(tasks) { t in
                row(t).tag(t.id)
                    .contextMenu {
                        Button("Restore") { store.restoreTask(t.id) }
                        Button("Delete Permanently…", role: .destructive) { askPurge([t]) }
                    }
            }
        }
        .overlay {
            if tasks.isEmpty {
                ContentUnavailableView("No deleted tasks", systemImage: "trash",
                                       description: Text("Tasks you delete stay here until you delete them permanently."))
            }
        }
        .navigationTitle("Recently Deleted")
        .toolbar {
            ToolbarItemGroup {
                Button {
                    selection.forEach(store.restoreTask)
                    selection.removeAll()
                } label: {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                }
                .disabled(selection.isEmpty)
                .help("Restore selected tasks")

                Button {
                    askPurge(tasks.filter { selection.contains($0.id) })
                } label: {
                    Label("Delete Permanently", systemImage: "trash.slash")
                }
                .disabled(selection.isEmpty)
                .help("Permanently delete selected tasks")

                Button("Empty", role: .destructive) { askPurge(tasks) }
                    .disabled(tasks.isEmpty)
                    .help("Permanently delete everything here")
            }
        }
        .doubleConfirm($deletePrompt)
    }

    private func row(_ t: TrackedTask) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "trash").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(t.key).font(.caption.monospaced()).foregroundStyle(.tertiary)
                    Text(t.title).lineLimit(2)
                }
                HStack(spacing: 10) {
                    if let at = t.deletedAt {
                        Label("Deleted \(at.formatted(date: .abbreviated, time: .shortened))", systemImage: "calendar.badge.minus")
                            .help(at.formatted(.relative(presentation: .named)))
                    }
                    Label(store.ownerName(t), systemImage: "person")
                    Text(t.status.label)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Restore") { store.restoreTask(t.id) }
                .buttonStyle(.borderless)
        }
        .padding(.vertical, 3)
    }

    private func askPurge(_ tasks: [TrackedTask]) {
        guard !tasks.isEmpty else { return }
        let ids = Set(tasks.map(\.id))
        deletePrompt = .permanently(tasks) {
            store.purgeTasks(ids)
            selection.subtract(ids)
        }
    }
}

// MARK: - Gemini usage

struct GeminiUsageSection: View {
    @State private var calls = GeminiUsage.shared.all
    @State private var confirmReset = false

    var body: some View {
        let today = calls.filter { Calendar.current.isDateInToday($0.date) }
        Section {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("Where").bold()
                    Text("Today").bold().gridColumnAlignment(.trailing)
                    Text("All").bold().gridColumnAlignment(.trailing)
                    Text("Tokens (in / out)").bold().gridColumnAlignment(.trailing)
                }
                ForEach(GeminiUsage.Feature.allCases, id: \.self) { f in
                    let all = calls.filter { $0.feature == f }
                    GridRow {
                        Text(f.label)
                        Text("\(today.filter { $0.feature == f }.count)").monospacedDigit()
                        Text("\(all.count)").monospacedDigit()
                        Text("\(all.reduce(0) { $0 + $1.promptTokens }.formatted()) / \(all.reduce(0) { $0 + $1.outputTokens + $1.thoughtTokens }.formatted())")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            .font(.callout)
            let failed = calls.filter { !$0.ok }.count
            if failed > 0 {
                Text("\(failed) call\(failed == 1 ? "" : "s") failed (rate limits, outages or network errors).")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let last = calls.last {
                Text("Last call: \(last.feature.label) · \(last.model) · \(last.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Reset Counts…") { confirmReset = true }
                .disabled(calls.isEmpty)
                .confirmationDialog("Reset the Gemini usage log?", isPresented: $confirmReset) {
                    Button("Reset", role: .destructive) { GeminiUsage.shared.reset() }
                }
        } header: {
            Text("Gemini usage")
        } footer: {
            Text("Counted since this log was added (last 2,000 calls). Retries after rate limits count as separate calls.")
                .font(.caption)
        }
        .onReceive(NotificationCenter.default.publisher(for: .geminiUsageChanged)) { _ in
            calls = GeminiUsage.shared.all
        }
    }
}

// MARK: - Gemini quota (today)

/// Today's Gemini use against your free-tier limits. Google's API doesn't report remaining quota,
/// so usage is counted from this app's own log and the limits are entered from Google's rate-limits page.
struct GeminiQuotaSection: View {
    @AppStorage("geminiModel") private var model = ""
    @State private var calls = GeminiUsage.shared.all
    @State private var rpdText = ""
    @State private var tpmText = ""

    static let rateLimitsURL = URL(string: "https://ai.google.dev/gemini-api/docs/rate-limits")!
    private static let pacific = TimeZone(identifier: "America/Los_Angeles")!

    /// Free-tier daily quotas reset at midnight Pacific time.
    private var quotaDayStart: Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.pacific
        return cal.startOfDay(for: Date())
    }
    private var nextReset: Date { quotaDayStart.addingTimeInterval(24 * 3600) }

    private var modelKey: String { model.isEmpty ? "auto" : model }

    var body: some View {
        let generate = calls.filter { $0.feature != .listModels && $0.status != 0 }
        let today = generate.filter { $0.date >= quotaDayStart }
        let todayModel = today.filter { $0.model == model }
        let lastMinute = generate.filter { $0.date > Date().addingTimeInterval(-60) && $0.model == model }
        let tokensIn = today.reduce(0) { $0 + $1.promptTokens }
        let tokensOut = today.reduce(0) { $0 + $1.outputTokens + $1.thoughtTokens }
        let limited = today.filter { $0.status == 429 }.count
        let rpd = Int(rpdText) ?? 0
        let tpm = Int(tpmText) ?? 0

        Section {
            LabeledContent("Tokens used today") {
                Text("\((tokensIn + tokensOut).formatted())  (\(tokensIn.formatted()) in · \(tokensOut.formatted()) out)")
                    .monospacedDigit()
            }
            LabeledContent("Requests today") {
                Text("\(today.count) total · \(todayModel.count) on \(model.isEmpty ? "auto model" : model)").monospacedDigit()
            }
            if limited > 0 {
                Label("Hit the rate limit \(limited) time\(limited == 1 ? "" : "s") today (HTTP 429).", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }

            HStack {
                Text("Free requests per day")
                Spacer()
                TextField("e.g. 1000", text: $rpdText).frame(width: 90).multilineTextAlignment(.trailing)
                    .onChange(of: rpdText) { _, v in save(v.filter(\.isNumber), "quotaRPD") }
            }
            if rpd > 0 {
                let left = max(0, rpd - todayModel.count)
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: Double(min(rpd, todayModel.count)), total: Double(rpd))
                        .tint(left == 0 ? .red : left < rpd / 10 ? .orange : .accentColor)
                    Text("\(left.formatted()) of \(rpd.formatted()) requests left today")
                        .font(.callout.weight(.semibold)).foregroundStyle(left == 0 ? .red : .primary)
                }
            }
            HStack {
                Text("Free tokens per minute")
                Spacer()
                TextField("optional", text: $tpmText).frame(width: 90).multilineTextAlignment(.trailing)
                    .onChange(of: tpmText) { _, v in save(v.filter(\.isNumber), "quotaTPM") }
            }
            let minuteTokens = lastMinute.reduce(0) { $0 + $1.promptTokens + $1.outputTokens + $1.thoughtTokens }
            Text("Last minute: \(lastMinute.count) request\(lastMinute.count == 1 ? "" : "s"), \(minuteTokens.formatted()) tokens"
                 + (tpm > 0 ? " of \(tpm.formatted()) per minute" : ""))
                .font(.caption).foregroundStyle(.secondary)
            Text("Daily quota resets at midnight Pacific time: \(nextReset.formatted(date: .omitted, time: .shortened)) your time.")
                .font(.caption).foregroundStyle(.secondary)
            Link("Check your model's free limits on Google's rate-limits page ↗", destination: Self.rateLimitsURL)
                .font(.caption)
        } header: {
            Text("Gemini quota today")
        } footer: {
            Text("Google doesn't report your remaining quota to apps, so Momentum counts its own calls on this Mac and compares them with the limits you enter (saved per model). Use of the same key elsewhere isn't included.")
                .font(.caption)
        }
        .onAppear(perform: load)
        .onChange(of: model) { _, _ in load() }
        .onReceive(NotificationCenter.default.publisher(for: .geminiUsageChanged)) { _ in
            calls = GeminiUsage.shared.all
        }
    }

    private func load() {
        let d = UserDefaults.standard
        rpdText = (d.object(forKey: "quotaRPD.\(modelKey)") as? Int).map(String.init) ?? ""
        tpmText = (d.object(forKey: "quotaTPM.\(modelKey)") as? Int).map(String.init) ?? ""
    }

    private func save(_ digits: String, _ prefix: String) {
        let key = "\(prefix).\(modelKey)"
        if let n = Int(digits), n > 0 { UserDefaults.standard.set(n, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }
}
