import SwiftUI

enum SidebarItem: String, Hashable, CaseIterable {
    case focus, mine, waitingOnYou, waitingOnOthers, team, allOpen, closed, meetings, people

    var title: String {
        switch self {
        case .focus: return "Focus"
        case .mine: return "My Tasks"
        case .waitingOnYou: return "Waiting on You"
        case .waitingOnOthers: return "You're Waiting On"
        case .team: return "Others' Tasks"
        case .allOpen: return "All Open"
        case .closed: return "Done & Cancelled"
        case .meetings: return "Meetings"
        case .people: return "People"
        }
    }

    var symbol: String {
        switch self {
        case .focus: return "scope"
        case .mine: return "person.crop.circle"
        case .waitingOnYou: return "hourglass.badge.plus"
        case .waitingOnOthers: return "hourglass"
        case .team: return "person.2"
        case .allOpen: return "tray.full"
        case .closed: return "checkmark.circle"
        case .meetings: return "text.bubble"
        case .people: return "person.3"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @State private var selection: SidebarItem = .focus
    @State private var showIngest = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    row(.focus, count: nil)
                    row(.mine, count: store.myOpen.count)
                    row(.waitingOnYou, count: store.blockingOthers.count, alert: true)
                    row(.waitingOnOthers, count: store.waitingOnOthers.count)
                }
                Section("Tracker") {
                    row(.team, count: store.othersOpen.count)
                    row(.allOpen, count: store.allOpen.count)
                    row(.closed, count: nil)
                }
                Section("Sources") {
                    row(.meetings, count: store.data.meetings.count)
                    row(.people, count: store.people.count)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .bottom) {
                Button {
                    showIngest = true
                } label: {
                    Label("Process Meeting Notes", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .padding(12)
            }
        } detail: {
            detail
                .id(selection)
        }
        .sheet(isPresented: $showIngest) {
            IngestView()
                .environmentObject(store)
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
