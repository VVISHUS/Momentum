import SwiftUI

enum SidebarItem: String, Hashable, CaseIterable {
    case plan, focus, mine, waitingOnYou, waitingOnOthers, team, allOpen, closed, deleted, meetings, people

    var title: String {
        switch self {
        case .plan: return "Plan My Day"
        case .focus: return "Focus"
        case .mine: return "My Tasks"
        case .waitingOnYou: return "Waiting on You"
        case .waitingOnOthers: return "You're Waiting On"
        case .team: return "Others' Tasks"
        case .allOpen: return "All Open"
        case .closed: return "Done & Cancelled"
        case .deleted: return "Recently Deleted"
        case .meetings: return "Meetings"
        case .people: return "People"
        }
    }

    var symbol: String {
        switch self {
        case .plan: return "calendar.day.timeline.left"
        case .focus: return "scope"
        case .mine: return "person.crop.circle"
        case .waitingOnYou: return "hourglass.badge.plus"
        case .waitingOnOthers: return "hourglass"
        case .team: return "person.2"
        case .allOpen: return "tray.full"
        case .closed: return "checkmark.circle"
        case .deleted: return "trash"
        case .meetings: return "text.bubble"
        case .people: return "person.3"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var timer: FocusTimer
    @State private var selection: SidebarItem = .plan
    @State private var showIngest = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    row(.plan, count: nil)
                    row(.focus, count: nil)
                    row(.mine, count: store.myOpen.count)
                    row(.waitingOnYou, count: store.blockingOthers.count, alert: true)
                    row(.waitingOnOthers, count: store.waitingOnOthers.count)
                }
                Section("Tracker") {
                    row(.team, count: store.othersOpen.count)
                    row(.allOpen, count: store.allOpen.count)
                    row(.closed, count: nil)
                    row(.deleted, count: store.data.deletedTasks.isEmpty ? nil : store.data.deletedTasks.count)
                }
                Section("Sources") {
                    row(.meetings, count: store.data.meetings.count)
                    row(.people, count: store.people.count)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    TimerBanner()
                    Button {
                        showIngest = true
                    } label: {
                        Label("Process Meeting Notes", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .help("Turn meeting notes, transcripts or images into tasks (⇧⌘N)")
                    .padding([.horizontal, .top], 12)

                    SettingsLink {
                        Label("Settings", systemImage: "gearshape")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Gemini key, model, usage and quota (⌘,)")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        } detail: {
            detail
                .id(selection)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openProcessNotes)) { _ in showIngest = true }
        // New day: build today's plan, carrying over unfinished tasks to the morning.
        .onAppear { store.ensureTodayPlan() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            store.ensureTodayPlan()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.ensureTodayPlan()
        }
        .sheet(isPresented: $showIngest) {
            IngestView()
                .environmentObject(store)
        }
        .alert("Time's up", isPresented: Binding(
            get: { timer.finished != nil }, set: { if !$0 { timer.finished = nil } }
        )) {
            if let f = timer.finished, let t = store.task(f.taskId) {
                if t.status.isOpen {
                    Button("Mark Done") { store.toggleDone(t.id); timer.finished = nil }
                }
                Button("Another 15 min") { timer.start(taskId: t.id, minutes: 15) }
            }
            Button("OK", role: .cancel) { timer.finished = nil }
        } message: {
            if let f = timer.finished, let t = store.task(f.taskId) {
                Text("You spent \(TimeText.spent(f.seconds)) on \(t.key) “\(t.title)”. Total so far: \(TimeText.spent(t.timeSpent)).")
            }
        }
        .alert("Couldn't save", isPresented: .constant(store.saveError != nil)) {
            Button("OK") { store.saveError = nil }
        } message: {
            Text(store.saveError ?? "")
        }
    }

    private func row(_ item: SidebarItem, count: Int?, alert: Bool = false) -> some View {
        Label(item.title, systemImage: item.symbol)
            .badge(count.map { Text("\($0)").foregroundStyle(alert && $0 > 0 ? .orange : .secondary) })
            .tag(item)
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .plan:
            PlanView()
        case .focus:
            TaskBoardView(title: "Focus", sections: focusSections,
                          emptyTitle: "Nothing on your plate",
                          emptyMessage: "Process some meeting notes to fill your tracker.")
        case .mine:
            TaskBoardView(title: "My Tasks", sections: [TaskSection(id: "mine", title: nil, tasks: store.myOpen)],
                          emptyTitle: "No open tasks", emptyMessage: "Tasks owned by you show up here.")
        case .waitingOnYou:
            TaskBoardView(title: "Waiting on You",
                          sections: [TaskSection(id: "wy", title: "Someone is blocked until you finish these", tasks: store.blockingOthers)],
                          emptyTitle: "Nobody is waiting on you", emptyMessage: "Nice.")
        case .waitingOnOthers:
            TaskBoardView(title: "You're Waiting On",
                          sections: [TaskSection(id: "wo", title: "Your tasks that are blocked by someone else", tasks: store.waitingOnOthers)],
                          emptyTitle: "You're not blocked", emptyMessage: "None of your tasks are waiting on others.")
        case .team:
            TaskBoardView(title: "Others' Tasks", sections: teamSections,
                          emptyTitle: "No tasks for others", emptyMessage: "Tasks owned by teammates show up here.",
                          sectionPersonIds: Dictionary(uniqueKeysWithValues: store.people.map { ($0.id.uuidString, $0.id) }))
        case .allOpen:
            TaskBoardView(title: "All Open", sections: [TaskSection(id: "all", title: nil, tasks: store.allOpen)],
                          emptyTitle: "No open tasks", emptyMessage: "")
        case .closed:
            TaskBoardView(title: "Done & Cancelled", sections: [TaskSection(id: "closed", title: nil, tasks: store.closed)],
                          emptyTitle: "Nothing closed yet", emptyMessage: "")
        case .deleted:
            DeletedTasksView()
        case .meetings:
            MeetingsView()
        case .people:
            PeopleView()
        }
    }

    private var focusSections: [TaskSection] {
        var seen = Set<UUID>()
        func take(_ tasks: [TrackedTask]) -> [TrackedTask] {
            let out = tasks.filter { !seen.contains($0.id) }
            out.forEach { seen.insert($0.id) }
            return out
        }
        let weekAhead = Calendar.current.date(byAdding: .day, value: 7, to: Date())!
        return [
            TaskSection(id: "blocking", title: "People are waiting on you", tasks: take(store.blockingOthers)),
            TaskSection(id: "due", title: "Overdue & due this week",
                        tasks: take(store.myOpen.filter { ($0.dueDate ?? .distantFuture) <= weekAhead })),
            TaskSection(id: "progress", title: "In progress", tasks: take(store.myOpen.filter { $0.status == .inProgress })),
            TaskSection(id: "waiting", title: "Waiting on others", tasks: take(store.waitingOnOthers)),
            TaskSection(id: "rest", title: "Up next", tasks: take(store.myOpen)),
        ]
    }

    /// Grouped by primary owner (first owner that isn't me). Section ids are person ids so headers can offer email.
    private var teamSections: [TaskSection] {
        let meId = store.me?.id
        let grouped = Dictionary(grouping: store.othersOpen) { t in
            t.ownerIds.first { $0 != meId }?.uuidString ?? "unassigned"
        }
        return grouped.keys
            .map { key -> TaskSection in
                let name = UUID(uuidString: key).flatMap { store.person($0)?.name } ?? "Unassigned"
                return TaskSection(id: key, title: name, tasks: grouped[key] ?? [])
            }
            .sorted { ($0.title ?? "") < ($1.title ?? "") }
    }
}

extension Notification.Name {
    /// Sent by the File menu's "Process Meeting Notes…" command.
    static let openProcessNotes = Notification.Name("openProcessNotes")
}
