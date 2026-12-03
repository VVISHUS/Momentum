import SwiftUI

struct TaskSection: Identifiable {
    let id: String
    let title: String?
    let tasks: [TrackedTask]
}

struct TaskBoardView: View {
    @EnvironmentObject private var store: Store
    let title: String
    let sections: [TaskSection]
    let emptyTitle: String
    let emptyMessage: String
    /// Lets section headers offer "Email tasks…" for a person (used in Others' Tasks).
    var sectionPersonIds: [String: UUID] = [:]

    @State private var selection: UUID?
    @State private var showInspector = true
    @State private var emailRequest: EmailRequest?
    @State private var deletePrompt: DeletePrompt?
    @EnvironmentObject private var timer: FocusTimer

    // Search, filters (reset per page) and sort (remembered).
    @State private var query = ""
    @State private var priorities: Set<Priority> = []
    @State private var created: CreatedFilter = .any
    @State private var duration: DurationFilter = .any
    @AppStorage("taskSort") private var sort: TaskSort = .standard

    private var isEmpty: Bool { sections.allSatisfy { $0.tasks.isEmpty } }

    private var filtersActive: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty || !priorities.isEmpty || created != .any || duration != .any
    }

    /// Sections after search, filters and sort.
    private var shown: [TaskSection] {
        sections.map { TaskSection(id: $0.id, title: $0.title, tasks: sort.apply(filter($0.tasks))) }
    }

    private func filter(_ tasks: [TrackedTask]) -> [TrackedTask] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return tasks.filter { t in
            if !priorities.isEmpty && !priorities.contains(t.priority) { return false }
            if !created.matches(t.createdAt) { return false }
            if !duration.matches(t.estimateMinutes) { return false }
            if !words.isEmpty {
                // Matches title, key, details and owner names ("rahul", "t-12", "gpu").
                let haystack = ([t.title, t.key, t.details] + t.ownerIds.compactMap { store.person($0)?.name })
                    .joined(separator: " ").lowercased()
                if !words.allSatisfy(haystack.contains) { return false }
            }
            return true
        }
    }

    private func clearFilters() {
        query = ""
        priorities = []
        created = .any
        duration = .any
    }

    var body: some View {
        let shown = shown
        let total = sections.reduce(0) { $0 + $1.tasks.count }
        let visible = shown.reduce(0) { $0 + $1.tasks.count }
        List(selection: $selection) {
            ForEach(shown.filter { !$0.tasks.isEmpty }) { section in
                Section {
                    ForEach(section.tasks) { task in
                        TaskRow(task: task).tag(task.id)
                            .contextMenu {
                                if let m = task.estimateMinutes, task.status.isOpen, !timer.isActive(task.id) {
                                    Button("Start \(TimeText.minutes(m)) Timer") { timer.start(taskId: task.id, minutes: m) }
                                }
                                Button("Delete…", role: .destructive) { askDelete(task) }
                            }
                    }
                } header: {
                    if let t = section.title {
                        HStack {
                            Text(t)
                            Spacer()
                            if let pid = sectionPersonIds[section.id] {
                                Button {
                                    emailRequest = EmailRequest(personId: pid)
                                } label: {
                                    Label("Email tasks…", systemImage: "envelope")
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: "checklist", description: Text(emptyMessage))
            } else if visible == 0 {
                ContentUnavailableView {
                    Label("No matching tasks", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("Nothing here matches your search or filters.")
                } actions: {
                    Button("Clear Filters", action: clearFilters)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            filterBar(visible: visible, total: total)
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search tasks or people")
        .navigationTitle(title)
        .inspector(isPresented: $showInspector) {
            Group {
                if let id = selection, store.task(id) != nil {
                    TaskDetailView(taskId: id)
                        .id(id)
                } else {
                    ContentUnavailableView("No task selected", systemImage: "sidebar.right")
                }
            }
            .inspectorColumnWidth(min: 340, ideal: 400, max: 560)
        }
        .toolbar {
            ToolbarItem {
                Button {
                    let t = store.addTask(title: "New task", ownerId: store.me?.id)
                    selection = t.id
                    showInspector = true
                } label: {
                    Label("New Task", systemImage: "plus")
                }
                .keyboardShortcut("n", modifiers: .command)
                .help("New task (⌘N)")
            }
            ToolbarItem {
                Button {
                    showInspector.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
            }
        }
        .onDeleteCommand {
            if let id = selection, let t = store.task(id) { askDelete(t) }
        }
        .doubleConfirm($deletePrompt)
        .sheet(item: $emailRequest) { req in
            EmailComposerView(request: req).environmentObject(store)
        }
    }
}

extension TaskBoardView {
    fileprivate func filterBar(visible: Int, total: Int) -> some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(Priority.allCases.reversed()) { p in
                    Toggle(p.label, isOn: Binding(
                        get: { priorities.contains(p) },
                        set: { if $0 { priorities.insert(p) } else { priorities.remove(p) } }))
                }
                if !priorities.isEmpty {
                    Divider()
                    Button("Any Priority") { priorities = [] }
                }
            } label: {
                chip("flag", priorities.isEmpty ? "Priority" : Priority.allCases.reversed().filter(priorities.contains).map(\.label).joined(separator: ", "),
                     active: !priorities.isEmpty)
            }

            Menu {
                Picker("Created", selection: $created) {
                    ForEach(CreatedFilter.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                chip("calendar.badge.plus", created == .any ? "Created" : created.label, active: created != .any)
            }

            Menu {
                Picker("Suggested time", selection: $duration) {
                    ForEach(DurationFilter.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                chip("timer", duration == .any ? "Time" : duration.label, active: duration != .any)
            }

            if filtersActive {
                Button("Clear", action: clearFilters)
                    .buttonStyle(.borderless)
                    .font(.caption)
            }

            Spacer()

            if filtersActive {
                Text("\(visible) of \(total)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }

            Menu {
                Picker("Sort by", selection: $sort) {
                    ForEach(TaskSort.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                chip("arrow.up.arrow.down", "Sort: \(sort.shortLabel)", active: sort != .standard)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private func chip(_ icon: String, _ text: String, active: Bool) -> some View {
        Label(text, systemImage: icon)
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(active ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1), in: Capsule())
            .foregroundStyle(active ? Color.accentColor : Color.primary)
    }

    fileprivate func askDelete(_ task: TrackedTask) {
        deletePrompt = .moveToDeleted(task) {
            if selection == task.id { selection = nil }
            store.deleteTask(task.id)
        }
    }
}

struct TaskRow: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var timer: FocusTimer
    let task: TrackedTask

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button {
                store.toggleDone(task.id)
            } label: {
                Image(systemName: task.status.symbol)
                    .foregroundStyle(task.status == .done ? .green : task.status == .inProgress ? .blue : .secondary)
                    .imageScale(.large)
            }
            .buttonStyle(.plain)
            .help(task.status == .done ? "Mark as to do" : "Mark as done")

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(task.key)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                    Text(task.title)
                        .strikethrough(!task.status.isOpen)
                        .foregroundStyle(task.status.isOpen ? .primary : .secondary)
                        .lineLimit(2)
                }
                meta
            }
        }
        .padding(.vertical, 3)
    }

    private var ownersText: String {
        guard !task.owners.isEmpty else { return "Unassigned" }
        return task.owners.compactMap { o -> String? in
            guard let p = store.person(o.personId) else { return nil }
            let name = p.isMe ? "You" : p.name
            return o.share.map { "\(name) \($0)%" } ?? name
        }.joined(separator: ", ")
    }

    private var meta: some View {
        let blockers = store.openBlockers(of: task)
        let dependents = store.openDependents(of: task)
        return HStack(spacing: 10) {
            Label(ownersText, systemImage: task.owners.count > 1 ? "person.2.fill" : store.isMine(task) ? "person.fill" : "person")
            if let due = task.dueDate {
                Label(DateFormat.friendly(due), systemImage: "calendar")
                    .foregroundStyle(task.isOverdue ? .red : .secondary)
            }
            if timer.isActive(task.id) {
                Label(TimeText.clock(timer.remaining), systemImage: timer.isPaused ? "pause.circle.fill" : "timer")
                    .monospacedDigit()
                    .foregroundStyle(timer.isPaused ? Color.orange : Color.accentColor)
            } else if let m = task.estimateMinutes, task.status.isOpen {
                Label("~\(TimeText.minutes(m))", systemImage: "timer")
            }
            if task.priority.rank >= Priority.high.rank {
                Label(task.priority.label, systemImage: "flag.fill")
                    .foregroundStyle(task.priority == .urgent ? .red : .orange)
            }
            if !blockers.isEmpty {
                Label("Waiting on \(names(blockers))", systemImage: "hourglass")
                    .foregroundStyle(.purple)
            }
            if !dependents.isEmpty {
                Label("Blocking \(names(dependents))", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
    }

    private func names(_ tasks: [TrackedTask]) -> String {
        var seen: [String] = []
        for t in tasks {
            for pid in t.ownerIds {
                let n = pid == store.me?.id ? "you" : (store.person(pid)?.name ?? "?")
                if !seen.contains(n) { seen.append(n) }
            }
            if t.owners.isEmpty && !seen.contains("unassigned") { seen.append("unassigned") }
        }
        return seen.joined(separator: ", ")
    }
}

struct TaskDetailView: View {
    @EnvironmentObject private var store: Store
    let taskId: UUID
    @EnvironmentObject private var timer: FocusTimer
    @State private var newNote = ""
    @State private var emailRequest: EmailRequest?
    @State private var deletePrompt: DeletePrompt?
    @State private var suggesting = false
    @State private var suggestion: String?

    var body: some View {
        if let task = store.binding(for: taskId) {
            form(task)
                .sheet(item: $emailRequest) { req in
                    EmailComposerView(request: req).environmentObject(store)
                }
                .doubleConfirm($deletePrompt)
        }
    }

    private func form(_ task: Binding<TrackedTask>) -> some View {
        let t = task.wrappedValue
        let blockers = t.blockedBy.compactMap { store.task($0) }
        let dependents = store.tasks.filter { $0.blockedBy.contains(t.id) }
        let candidates = store.allOpen.filter { $0.id != t.id && !t.blockedBy.contains($0.id) }

        return Form {
            Section {
                TextField("Title", text: task.title, axis: .vertical)
                    .font(.title3.weight(.semibold))
                    .textFieldStyle(.plain)
                LabeledContent("Key", value: t.key)
            }

            ownersSection(task)

            Section {
                Picker("Status", selection: task.status) {
                    ForEach(TaskStatus.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                }
                Picker("Priority", selection: task.priority) {
                    ForEach(Priority.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Due date", isOn: Binding(
                    get: { task.wrappedValue.dueDate != nil },
                    set: { task.wrappedValue.dueDate = $0 ? Calendar.current.startOfDay(for: Date()) : nil }
                ))
                if t.dueDate != nil {
                    DatePicker("Due", selection: Binding(
                        get: { task.wrappedValue.dueDate ?? Date() },
                        set: { task.wrappedValue.dueDate = $0 }
                    ), displayedComponents: .date)
                }
            }

            timeSection(task)

            Section("Details") {
                TextEditor(text: task.details)
                    .frame(minHeight: 80)
                    .font(.body)
            }

            Section("Blocked by") {
                if blockers.isEmpty {
                    Text("Not blocked").foregroundStyle(.secondary)
                }
                ForEach(blockers) { b in
                    HStack {
                        dependencyLabel(b)
                        Spacer()
                        Button {
                            task.wrappedValue.blockedBy.removeAll { $0 == b.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove dependency")
                    }
                }
                Menu("Add blocker…") {
                    ForEach(candidates) { c in
                        Button("\(c.key) · \(c.title) (\(store.ownerName(c)))") {
                            task.wrappedValue.blockedBy.append(c.id)
                        }
                    }
                }
                .disabled(candidates.isEmpty)
            }

            if !dependents.isEmpty {
                Section("Blocking") {
                    ForEach(dependents) { dependencyLabel($0) }
                }
            }

            Section("History") {
                HStack {
                    TextField("Add a note", text: $newNote)
                        .onSubmit(addNote)
                    Button("Add", action: addNote)
                        .disabled(newNote.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ForEach(t.notes.reversed()) { note in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.text).textSelection(.enabled)
                        Text(note.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                let sources = store.data.meetings.filter { t.meetingIds.contains($0.id) }
                if !sources.isEmpty {
                    LabeledContent("From meetings", value: sources.map(\.title).joined(separator: ", "))
                }
                LabeledContent("Created", value: t.createdAt.formatted(date: .abbreviated, time: .shortened))
            }

            Section {
                Button("Delete Task…", role: .destructive) {
                    let id = t.id
                    deletePrompt = .moveToDeleted(t) { store.deleteTask(id) }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Time

    private static let presets = [15, 30, 45, 60, 90, 120, 180, 240]

    @ViewBuilder
    private func timeSection(_ task: Binding<TrackedTask>) -> some View {
        let t = task.wrappedValue
        Section {
            HStack {
                Text("Suggested time")
                Spacer()
                TextField("min", text: Binding(
                    get: { t.estimateMinutes.map(String.init) ?? "" },
                    set: { raw in
                        let digits = raw.filter(\.isNumber)
                        task.wrappedValue.estimateMinutes = digits.isEmpty ? nil : min(2400, max(1, Int(digits) ?? 1))
                    }
                ))
                .frame(width: 52)
                .multilineTextAlignment(.trailing)
                Text("min").foregroundStyle(.secondary)
                Menu {
                    ForEach(Self.presets, id: \.self) { m in
                        Button(TimeText.minutes(m)) { task.wrappedValue.estimateMinutes = m }
                    }
                } label: {
                    Image(systemName: "clock")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Pick a duration")
                Button {
                    suggestTime(task)
                } label: {
                    if suggesting { ProgressView().controlSize(.small) } else { Image(systemName: "sparkles") }
                }
                .buttonStyle(.borderless)
                .disabled(suggesting)
                .help("Ask Gemini to suggest a time")
            }
            if let suggestion {
                Text(suggestion).font(.caption).foregroundStyle(.red)
            }
            if let info = t.estimateInfo {
                EstimateInfoView(info: info, current: t.estimateMinutes)
            }

            if timer.isActive(t.id) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(TimeText.clock(timer.remaining))
                            .font(.system(size: 34, weight: .semibold).monospacedDigit())
                            .foregroundStyle(timer.isPaused ? Color.orange : Color.primary)
                        if timer.isPaused { Text("Paused").foregroundStyle(.orange) }
                        Spacer()
                    }
                    ProgressView(value: timer.progress)
                    HStack {
                        TimerControls()
                        Spacer()
                        Button("Done") {
                            timer.stop()
                            task.wrappedValue.status = .done
                        }
                        .buttonStyle(.borderedProminent)
                        .help("Stop the timer, log the time and mark the task done")
                    }
                }
                .padding(.vertical, 4)
            } else if t.status.isOpen {
                Button {
                    if let m = t.estimateMinutes { timer.start(taskId: t.id, minutes: m) }
                } label: {
                    Label(t.estimateMinutes.map { "Start \(TimeText.minutes($0)) Timer" } ?? "Set a suggested time to start the timer",
                          systemImage: "play.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(t.estimateMinutes == nil)
                if let s = timer.session, s.taskId != t.id, let other = store.task(s.taskId) {
                    Text("Starting will stop the timer on \(other.key) and log its time.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if t.timeSpent > 0 {
                LabeledContent("Time spent", value: TimeText.spent(t.timeSpent)
                    + (t.estimateMinutes.map { " of ~\(TimeText.minutes($0))" } ?? ""))
            }
        } header: {
            Text("Time")
        }
    }

    private func suggestTime(_ task: Binding<TrackedTask>) {
        let t = task.wrappedValue
        let owners = store.ownersDetail(t)
        suggesting = true
        suggestion = nil
        Task {
            do {
                let r = try await TimeEstimator.suggest(for: t, owners: owners)
                task.wrappedValue.estimateMinutes = r.minutes
                task.wrappedValue.estimateInfo = r
            } catch {
                suggestion = error.localizedDescription
            }
            suggesting = false
        }
    }

    // MARK: Owners

    @ViewBuilder
    private func ownersSection(_ task: Binding<TrackedTask>) -> some View {
        let t = task.wrappedValue
        let available = store.people.filter { p in !t.owners.contains { $0.personId == p.id } }
        let shares = t.owners.compactMap(\.share)
        let total = shares.reduce(0, +)

        Section {
            if t.owners.isEmpty {
                Text("Unassigned").foregroundStyle(.secondary)
            }
            ForEach(task.owners) { $owner in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Picker("", selection: $owner.personId) {
                            ForEach(store.people.filter { p in p.id == owner.personId || !t.owners.contains { $0.personId == p.id } }) { p in
                                Text(p.isMe ? "\(p.name) (me)" : p.name).tag(p.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 180)

                        TextField("%", text: Binding(
                            get: { owner.share.map(String.init) ?? "" },
                            set: { raw in
                                let digits = raw.filter(\.isNumber)
                                owner.share = digits.isEmpty ? nil : min(100, Int(digits) ?? 0)
                            }
                        ))
                        .frame(width: 44)
                        .multilineTextAlignment(.trailing)
                        Text("%").foregroundStyle(.secondary)

                        Spacer()
                        if store.person(owner.personId)?.isMe != true {
                            Button {
                                emailRequest = EmailRequest(personId: owner.personId, taskIds: [t.id])
                            } label: {
                                Image(systemName: "envelope")
                            }
                            .buttonStyle(.borderless)
                            .help("Email this task to \(store.person(owner.personId)?.name ?? "them")")
                        }
                        Button {
                            let id = owner.id
                            task.wrappedValue.owners.removeAll { $0.id == id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove owner")
                    }
                    TextField("Responsibility (e.g. backend API, review)", text: $owner.responsibility)
                        .font(.callout)
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.vertical, 2)
            }
            HStack {
                Menu("Add owner…") {
                    ForEach(available) { p in
                        Button(p.isMe ? "\(p.name) (me)" : p.name) {
                            task.wrappedValue.owners.append(Ownership(personId: p.id))
                        }
                    }
                }
                .disabled(available.isEmpty)
                if t.owners.count > 1 {
                    Button("Split evenly") {
                        let n = task.wrappedValue.owners.count
                        for i in task.wrappedValue.owners.indices {
                            // Give any remainder to the first owners so the total is exactly 100.
                            task.wrappedValue.owners[i].share = 100 / n + (i < 100 % n ? 1 : 0)
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
        } header: {
            Text(t.owners.count > 1 ? "Owners" : "Owner")
        } footer: {
            if !shares.isEmpty && total != 100 {
                Text("Shares add up to \(total)%.")
                    .font(.caption)
                    .foregroundStyle(total > 100 ? .red : .orange)
            }
        }
    }

    private func dependencyLabel(_ other: TrackedTask) -> some View {
        HStack(spacing: 6) {
            Image(systemName: other.status.symbol)
                .foregroundStyle(other.status.isOpen ? .secondary : Color.green)
            VStack(alignment: .leading) {
                Text("\(other.key) · \(other.title)").lineLimit(2)
                Text(store.ownerName(other)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func addNote() {
        let text = newNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let b = store.binding(for: taskId) else { return }
        b.wrappedValue.notes.append(TaskNote(text: text))
        newNote = ""
    }
}

/// Shows why Gemini suggested a task's time, and its thought summary when there is one.
struct EstimateInfoView: View {
    let info: EstimateInfo
    let current: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(.purple)
                Text("Gemini suggested ~\(TimeText.minutes(info.minutes))" + (current != nil && current != info.minutes ? " (you changed it)" : ""))
                    .font(.caption.weight(.semibold))
            }
            if !info.reason.isEmpty {
                Text(info.reason).font(.caption).textSelection(.enabled)
            }
            if !info.thoughts.isEmpty {
                DisclosureGroup("Gemini's reasoning") {
                    Text(info.thoughts).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption)
            }
            Text(provenance).font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.purple.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    private var provenance: String {
        let from = info.source == .meetingAgent ? "From meeting notes" + (info.meetingTitle.map { " “\($0)”" } ?? "") : "Asked from the task"
        return "\(from) · \(info.model) · \(info.date.formatted(date: .abbreviated, time: .shortened))"
    }
}

// MARK: - Filter and sort options

enum CreatedFilter: String, CaseIterable, Identifiable {
    case any, today, week, month, older
    var id: String { rawValue }
    var label: String {
        switch self {
        case .any: return "Any time"
        case .today: return "Created today"
        case .week: return "Last 7 days"
        case .month: return "Last 30 days"
        case .older: return "Older than 30 days"
        }
    }
    func matches(_ date: Date) -> Bool {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: Date())).day ?? 0
        switch self {
        case .any: return true
        case .today: return days == 0
        case .week: return days < 7
        case .month: return days < 30
        case .older: return days >= 30
        }
    }
}

enum DurationFilter: String, CaseIterable, Identifiable {
    case any, quick, short, long, none
    var id: String { rawValue }
    var label: String {
        switch self {
        case .any: return "Any length"
        case .quick: return "Up to 30 min"
        case .short: return "30 min – 2 h"
        case .long: return "Over 2 h"
        case .none: return "No suggested time"
        }
    }
    func matches(_ minutes: Int?) -> Bool {
        switch self {
        case .any: return true
        case .none: return minutes == nil
        case .quick: return minutes.map { $0 <= 30 } ?? false
        case .short: return minutes.map { $0 > 30 && $0 <= 120 } ?? false
        case .long: return minutes.map { $0 > 120 } ?? false
        }
    }
}

enum TaskSort: String, CaseIterable, Identifiable {
    case standard, priority, due, newest, oldest, shortest, longest, title
    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: return "Default (page order)"
        case .priority: return "Priority (urgent first)"
        case .due: return "Due date (soonest first)"
        case .newest: return "Created (newest first)"
        case .oldest: return "Created (oldest first)"
        case .shortest: return "Suggested time (shortest first)"
        case .longest: return "Suggested time (longest first)"
        case .title: return "Name (A–Z)"
        }
    }
    var shortLabel: String {
        switch self {
        case .standard: return "Default"
        case .priority: return "Priority"
        case .due: return "Due date"
        case .newest: return "Newest"
        case .oldest: return "Oldest"
        case .shortest: return "Shortest"
        case .longest: return "Longest"
        case .title: return "Name"
        }
    }

    func apply(_ tasks: [TrackedTask]) -> [TrackedTask] {
        switch self {
        case .standard:
            return tasks
        case .priority:
            return tasks.sorted { ($0.priority.rank, -$0.number) > ($1.priority.rank, -$1.number) }
        case .due:
            return tasks.sorted { ($0.dueDate ?? .distantFuture, $0.number) < ($1.dueDate ?? .distantFuture, $1.number) }
        case .newest:
            return tasks.sorted { $0.createdAt > $1.createdAt }
        case .oldest:
            return tasks.sorted { $0.createdAt < $1.createdAt }
        case .shortest:
            return tasks.sorted { ($0.estimateMinutes ?? Int.max, $0.number) < ($1.estimateMinutes ?? Int.max, $1.number) }
        case .longest:
            return tasks.sorted { ($0.estimateMinutes ?? -1, -$0.number) > ($1.estimateMinutes ?? -1, -$1.number) }
        case .title:
            return tasks.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
    }
}
