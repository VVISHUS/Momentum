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

    private var isEmpty: Bool { sections.allSatisfy { $0.tasks.isEmpty } }

    var body: some View {
        List(selection: $selection) {
            ForEach(sections.filter { !$0.tasks.isEmpty }) { section in
                Section {
                    ForEach(section.tasks) { task in
                        TaskRow(task: task).tag(task.id)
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
            }
        }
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
            if let id = selection { store.deleteTask(id); selection = nil }
        }
        .sheet(item: $emailRequest) { req in
            EmailComposerView(request: req).environmentObject(store)
        }
    }
}

struct TaskRow: View {
    @EnvironmentObject private var store: Store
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
    @State private var newNote = ""
    @State private var emailRequest: EmailRequest?

    var body: some View {
        if let task = store.binding(for: taskId) {
            form(task)
                .sheet(item: $emailRequest) { req in
                    EmailComposerView(request: req).environmentObject(store)
                }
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
                Button("Delete Task", role: .destructive) {
                    store.deleteTask(t.id)
                }
            }
        }
        .formStyle(.grouped)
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
