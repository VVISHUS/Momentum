import SwiftUI

/// "Plan My Day": today's schedule on one page, rebuilt automatically when meetings, lunch or tasks change.
struct PlanView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var timer: FocusTimer
    @AppStorage(PlanDefaults.notifyKey) private var notify = true

    @State private var selectedTask: UUID?
    @State private var showInspector = false
    @State private var editingMeeting: PlanMeeting?
    @State private var showHours = false
    @State private var emailRequest: EmailRequest?
    @State private var estimating = false
    @State private var estimateError: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            if let plan = store.plan(store.todayId) {
                content(plan, now: ctx.date)
            } else {
                ProgressView().onAppear { store.ensureTodayPlan() }
            }
        }
        .navigationTitle("Plan My Day")
        .navigationSubtitle(Date().formatted(date: .complete, time: .omitted))
        .toolbar { toolbar }
        .inspector(isPresented: $showInspector) {
            Group {
                if let id = selectedTask, store.task(id) != nil {
                    TaskDetailView(taskId: id).id(id)
                } else {
                    ContentUnavailableView("No task selected", systemImage: "sidebar.right")
                }
            }
            .inspectorColumnWidth(min: 340, ideal: 400, max: 560)
        }
        .sheet(item: $editingMeeting) { m in
            MeetingEditor(meeting: m, planId: store.todayId).environmentObject(store)
        }
        .sheet(item: $emailRequest) { req in
            EmailComposerView(request: req).environmentObject(store)
        }
        .onAppear { store.ensureTodayPlan() }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                editingMeeting = newMeeting()
            } label: {
                Label("Add Meeting", systemImage: "person.2.badge.plus")
            }
            .help("Add a meeting; the rest of the day re-plans around it")

            Button {
                showHours = true
            } label: {
                Label("Hours & Lunch", systemImage: "fork.knife")
            }
            .help("Change working hours or lunch time")
            .popover(isPresented: $showHours) {
                HoursEditor(planId: store.todayId).environmentObject(store)
            }

            Button {
                store.replan(store.todayId)
            } label: {
                Label("Re-plan from Now", systemImage: "arrow.triangle.2.circlepath")
            }
            .keyboardShortcut("r", modifiers: .command)
            .help("Re-plan the rest of the day with your open tasks (⌘R)")

            Toggle(isOn: Binding(get: { notify }, set: {
                notify = $0
                store.replan(store.todayId) // reschedules (or clears) reminders
            })) {
                Label("Reminders", systemImage: notify ? "bell.fill" : "bell.slash")
            }
            .help("Notify me when each block starts and 5 min before meetings")

            Button {
                showInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.right")
            }
        }
    }

    // MARK: Page

    private func content(_ plan: DayPlan, now: Date) -> some View {
        let nowMin = Store.minutesNow(for: plan, now: now)
        let missed = store.missedBlocks(plan, now: now)
        let unplanned = store.unplannedCount(plan)
        let noEstimate = plannedTasks(plan).filter { $0.estimateMinutes == nil }

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summary(plan, nowMin: nowMin)

                if nowMin >= plan.dayEnd {
                    banner("moon.stars", .indigo,
                           "Your day is over. Anything still open will be planned first thing tomorrow morning.")
                }
                if !missed.isEmpty && nowMin < plan.dayEnd {
                    banner("exclamationmark.arrow.circlepath", .orange,
                           "\(missed.count) task\(missed.count == 1 ? "" : "s") missed \(missed.count == 1 ? "its" : "their") slot. Re-plan to fit \(missed.count == 1 ? "it" : "them") in later today; whatever is still open at midnight moves to tomorrow morning.",
                           action: ("Re-plan from Now", { store.replan(plan.id) }))
                }
                if unplanned > 0 {
                    banner("plus.circle", .blue,
                           "\(unplanned) task\(unplanned == 1 ? " isn't" : "s aren't") in today's plan yet.",
                           action: ("Re-plan from Now", { store.replan(plan.id) }))
                }
                if !noEstimate.isEmpty {
                    banner("timer", .secondary,
                           "\(noEstimate.count) task\(noEstimate.count == 1 ? " has" : "s have") no suggested time, so \(PlanDefaults.fallbackMinutes) min is assumed.",
                           action: (estimating ? "Estimating…" : "Estimate with Gemini", { estimate(noEstimate) }))
                }
                if let estimateError {
                    Text(estimateError).font(.caption).foregroundStyle(.red)
                }

                VStack(spacing: 6) {
                    ForEach(plan.blocks) { b in
                        row(b, plan: plan, nowMin: nowMin)
                    }
                }

                overflowSection(plan)
                waitingSection()
            }
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func plannedTasks(_ plan: DayPlan) -> [TrackedTask] {
        var seen = Set<UUID>()
        return (plan.blocks.compactMap(\.taskId) + plan.overflow).compactMap { id in
            guard !seen.contains(id) else { return nil }
            seen.insert(id)
            return store.task(id)
        }
    }

    private func summary(_ plan: DayPlan, nowMin: Int) -> some View {
        let work = plan.blocks.filter { $0.kind == .task }.reduce(0) { $0 + $1.minutes }
        let left = plan.blocks.filter { $0.kind == .task && $0.end > nowMin }
            .reduce(0) { $0 + $1.end - max($1.start, nowMin) }
        let free = plan.blocks.filter { $0.kind == .free }.reduce(0) { $0 + $1.minutes }
        let taskCount = Set(plan.blocks.compactMap(\.taskId)).count
        let lastTask = plan.blocks.last { $0.kind == .task }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) {
                stat("\(plan.clock(plan.dayStart)) – \(plan.clock(plan.dayEnd))", "Working hours")
                stat(TimeText.minutes(work), "\(taskCount) task\(taskCount == 1 ? "" : "s") planned")
                stat(TimeText.minutes(left), "Work left")
                stat("\(plan.meetings.count)", plan.meetings.count == 1 ? "Meeting" : "Meetings")
                stat(TimeText.minutes(free), "Free")
                if let lastTask { stat(plan.clock(lastTask.end), "Done by") }
            }
            Text("Lunch \(plan.clock(plan.lunchStart))–\(plan.clock(plan.lunchEnd)) · Planned \(plan.plannedAt.formatted(date: .omitted, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func banner(_ icon: String, _ color: Color, _ text: String, action: (String, () -> Void)? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.callout)
            Spacer()
            if let action {
                Button(action.0, action: action.1).disabled(estimating && action.0 == "Estimating…")
            }
        }
        .padding(10)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Timeline rows

    private func row(_ b: PlanBlock, plan: DayPlan, nowMin: Int) -> some View {
        let isNow = b.start <= nowMin && nowMin < b.end
        let isPast = b.end <= nowMin
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(plan.clock(b.start)).font(.callout.monospacedDigit().weight(.medium))
                Text(plan.clock(b.end)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(width: 78, alignment: .trailing)

            card(b, plan: plan, isNow: isNow, isPast: isPast)
        }
        .opacity(isPast && b.kind != .task ? 0.5 : 1)
    }

    @ViewBuilder
    private func card(_ b: PlanBlock, plan: DayPlan, isNow: Bool, isPast: Bool) -> some View {
        let tint = color(b.kind)
        VStack(alignment: .leading, spacing: 6) {
            switch b.kind {
            case .task: taskCard(b, plan: plan, isNow: isNow, isPast: isPast)
            case .followUp: followUpCard(b)
            case .meeting: meetingCard(b, plan: plan)
            case .lunch: simpleCard("fork.knife", "Lunch", b, editable: true)
            case .free: simpleCard("cup.and.saucer", "Free time", b, editable: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, b.kind == .free ? 6 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(b.kind == .free ? 0.04 : 0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 4).padding(.vertical, 6)
        }
        .overlay {
            if isNow {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2)
            } else if b.kind == .free {
                RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func color(_ kind: PlanBlockKind) -> Color {
        switch kind {
        case .task: return .accentColor
        case .followUp: return .teal
        case .meeting: return .purple
        case .lunch: return .green
        case .free: return .gray
        }
    }

    @ViewBuilder
    private func taskCard(_ b: PlanBlock, plan: DayPlan, isNow: Bool, isPast: Bool) -> some View {
        if let id = b.taskId, let t = store.task(id) {
            let done = !t.status.isOpen
            HStack(alignment: .top, spacing: 10) {
                Button {
                    store.toggleDone(id)
                    store.replan(plan.id) // finishing early frees time for the rest
                } label: {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(done ? .green : .secondary)
                        .imageScale(.large)
                }
                .buttonStyle(.plain)
                .help(done ? "Mark as to do" : "Mark done and re-plan")

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(t.key).font(.caption.monospaced()).foregroundStyle(.tertiary)
                        Text(t.title).strikethrough(done).lineLimit(2)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { selectedTask = id; showInspector = true }

                    HStack(spacing: 8) {
                        Label(TimeText.minutes(b.minutes), systemImage: "clock")
                        if let part = b.part, let parts = b.parts { tag("Part \(part) of \(parts)", .secondary) }
                        if b.carriedOver { tag("Carried over", .orange) }
                        if isPast && !done { tag("Missed", .orange) }
                        if isNow && !done { tag("Now", .accentColor) }
                        if t.estimateMinutes == nil { tag("~\(PlanDefaults.fallbackMinutes)m assumed", .secondary) }
                        if store.openDependents(of: t).contains(where: { !store.isMine($0) }) { tag("Someone's waiting", .orange) }
                        if t.isOverdue { tag("Overdue", .red) }
                        if t.priority.rank >= Priority.high.rank { tag(t.priority.label, t.priority == .urgent ? .red : .orange) }
                        if t.timeSpent > 0 { Text("· \(TimeText.spent(t.timeSpent)) spent") }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if !done && !isPast { taskActions(b, task: t, plan: plan) }
            }
        }
    }

    @ViewBuilder
    private func taskActions(_ b: PlanBlock, task t: TrackedTask, plan: DayPlan) -> some View {
        HStack(spacing: 4) {
            if timer.isActive(t.id) {
                Text(TimeText.clock(timer.remaining))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(timer.isPaused ? Color.orange : Color.accentColor)
            } else {
                Button {
                    timer.start(taskId: t.id, minutes: b.minutes)
                } label: {
                    Image(systemName: "play.circle.fill").imageScale(.large)
                }
                .help("Start a \(TimeText.minutes(b.minutes)) timer")
            }
            Menu {
                Button("Move Earlier") { store.movePlanTask(t.id, up: true, planId: plan.id) }
                Button("Move Later") { store.movePlanTask(t.id, up: false, planId: plan.id) }
                Divider()
                Button("Open Details") { selectedTask = t.id; showInspector = true }
                Button("Not Today") {
                    store.updatePlan(plan.id) { $0.skipped.append(t.id) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .buttonStyle(.borderless)
    }

    private func followUpCard(_ b: PlanBlock) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Check on others' tasks", systemImage: "person.2.wave.2")
                    .font(.body.weight(.medium))
                Spacer()
                Text(TimeText.minutes(b.minutes)).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(b.followUps, id: \.personId) { f in
                let items = f.items.filter { store.task($0.taskId)?.status.isOpen == true }
                if !items.isEmpty {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.person(f.personId)?.name ?? "Unknown").font(.callout.weight(.semibold))
                            ForEach(items, id: \.taskId) { item in
                                if let t = store.task(item.taskId) {
                                    Text("\(t.key) · \(t.title) — \(item.reason)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .onTapGesture { selectedTask = t.id; showInspector = true }
                                }
                            }
                        }
                        Spacer()
                        Button {
                            emailRequest = EmailRequest(personId: f.personId, taskIds: items.map(\.taskId))
                        } label: {
                            Image(systemName: "envelope")
                        }
                        .buttonStyle(.borderless)
                        .help("Draft an email about these tasks")
                    }
                }
            }
        }
    }

    private func meetingCard(_ b: PlanBlock, plan: DayPlan) -> some View {
        HStack {
            Label(b.title, systemImage: "person.2.fill").font(.body.weight(.medium))
            Text(TimeText.minutes(b.minutes)).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button {
                editingMeeting = plan.meetings.first { $0.id == b.meetingId }
            } label: {
                Image(systemName: "pencil")
            }
            .help("Edit meeting")
            Button {
                store.updatePlan(plan.id) { p in p.meetings.removeAll { $0.id == b.meetingId } }
            } label: {
                Image(systemName: "xmark.circle")
            }
            .help("Remove meeting and re-plan")
        }
        .buttonStyle(.borderless)
    }

    private func simpleCard(_ icon: String, _ title: String, _ b: PlanBlock, editable: Bool) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Text(TimeText.minutes(b.minutes)).font(.caption).foregroundStyle(.secondary)
            Spacer()
            if editable {
                Button("Change…") { showHours = true }.buttonStyle(.borderless).font(.caption)
            }
        }
        .foregroundStyle(b.kind == .free ? .secondary : .primary)
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    // MARK: Lists below the timeline

    @ViewBuilder
    private func overflowSection(_ plan: DayPlan) -> some View {
        let tasks = plan.overflow.compactMap(store.task).filter { $0.status.isOpen }
        if !tasks.isEmpty {
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(tasks) { t in
                        HStack {
                            Text(t.key).font(.caption.monospaced()).foregroundStyle(.tertiary)
                            Text(t.title).lineLimit(1)
                            Spacer()
                            Text("~\(TimeText.minutes(store.remainingMinutes(t, credited: plan.credited[t.id] ?? 0)))").font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { selectedTask = t.id; showInspector = true }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label("Doesn't fit today: moves to tomorrow morning", systemImage: "arrow.turn.down.right")
            }
        }
        let skipped = plan.skipped.compactMap(store.task).filter { $0.status.isOpen }
        if !skipped.isEmpty {
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(skipped) { t in
                        HStack {
                            Text("\(t.key) · \(t.title)").lineLimit(1)
                            Spacer()
                            Button("Add Back") { store.updatePlan(plan.id) { $0.skipped.removeAll { $0 == t.id } } }
                                .buttonStyle(.borderless)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label("Not today", systemImage: "moon.zzz")
            }
        }
    }

    @ViewBuilder
    private func waitingSection() -> some View {
        let waiting = store.waitingTasks
        if !waiting.isEmpty {
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(waiting) { t in
                        let blockers = store.openBlockers(of: t).filter { !store.isMine($0) }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(t.key) · \(t.title)").lineLimit(1)
                            Text("Waiting on " + blockers.map { "\($0.key) (\(store.ownerName($0)))" }.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.purple)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { selectedTask = t.id; showInspector = true }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label("Blocked: not scheduled until unblocked", systemImage: "hourglass")
            }
        }
    }

    // MARK: Actions

    private func newMeeting() -> PlanMeeting {
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let now = (c.hour ?? 10) * 60 + (c.minute ?? 0)
        let start = min(23 * 60, Int((Double(now) / 30).rounded(.up)) * 30)
        return PlanMeeting(title: "", start: start, end: start + 30)
    }

    private func estimate(_ tasks: [TrackedTask]) {
        guard !estimating else { return }
        estimating = true
        estimateError = nil
        Task {
            for t in tasks {
                do {
                    let r = try await TimeEstimator.suggest(for: t, owners: store.ownersDetail(t))
                    if let b = store.binding(for: t.id) {
                        b.wrappedValue.estimateMinutes = r.minutes
                        b.wrappedValue.estimateInfo = r
                    }
                } catch {
                    estimateError = error.localizedDescription
                    break
                }
            }
            estimating = false
            store.replan(store.todayId)
        }
    }
}

// MARK: - Editors

private func minutesToDate(_ m: Int, on day: Date) -> Date {
    Calendar.current.date(byAdding: .minute, value: m, to: day)!
}

private func dateToMinutes(_ d: Date) -> Int {
    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
    return (c.hour ?? 0) * 60 + (c.minute ?? 0)
}

struct MeetingEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var meeting: PlanMeeting
    let planId: String

    private var isNew: Bool { store.plan(planId)?.meetings.contains { $0.id == meeting.id } != true }
    private var day: Date { store.plan(planId)?.date ?? Calendar.current.startOfDay(for: Date()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "Add Meeting" : "Edit Meeting").font(.title2.weight(.semibold))
            Form {
                TextField("Title", text: $meeting.title, prompt: Text("e.g. Standup, 1:1 with Rahul"))
                DatePicker("Starts", selection: Binding(
                    get: { minutesToDate(meeting.start, on: day) },
                    set: {
                        let len = meeting.end - meeting.start
                        meeting.start = dateToMinutes($0)
                        meeting.end = min(24 * 60, meeting.start + max(5, len))
                    }), displayedComponents: .hourAndMinute)
                DatePicker("Ends", selection: Binding(
                    get: { minutesToDate(meeting.end, on: day) },
                    set: { meeting.end = dateToMinutes($0) }), displayedComponents: .hourAndMinute)
                HStack {
                    Text("Length")
                    Spacer()
                    ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                        Button(TimeText.minutes(m)) { meeting.end = min(24 * 60, meeting.start + m) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
            .formStyle(.grouped)
            if meeting.end <= meeting.start {
                Text("The meeting must end after it starts.").font(.caption).foregroundStyle(.red)
            }
            Text("Your tasks will be re-planned around this meeting.").font(.caption).foregroundStyle(.secondary)
            HStack {
                if !isNew {
                    Button("Remove Meeting", role: .destructive) {
                        store.updatePlan(planId) { p in p.meetings.removeAll { $0.id == meeting.id } }
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add & Re-plan" : "Save & Re-plan") {
                    var m = meeting
                    m.title = m.title.trimmingCharacters(in: .whitespaces).isEmpty ? "Meeting" : m.title
                    store.updatePlan(planId) { p in
                        if let i = p.meetings.firstIndex(where: { $0.id == m.id }) { p.meetings[i] = m } else { p.meetings.append(m) }
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(meeting.end <= meeting.start)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

struct HoursEditor: View {
    @EnvironmentObject private var store: Store
    let planId: String
    @State private var savedDefault = false

    var body: some View {
        if let plan = store.plan(planId) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Today's hours").font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("Work")
                        picker(plan, \.dayStart)
                        Text("to")
                        picker(plan, \.dayEnd)
                    }
                    GridRow {
                        Text("Lunch")
                        picker(plan, \.lunchStart)
                        Text("to")
                        picker(plan, \.lunchEnd)
                    }
                }
                if plan.dayEnd <= plan.dayStart {
                    Text("Work must end after it starts.").font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Button("No Lunch Today") {
                        store.updatePlan(planId) { $0.lunchEnd = $0.lunchStart }
                    }
                    Spacer()
                    Button(savedDefault ? "Saved ✓" : "Use as Default") {
                        PlanDefaults.save(from: plan)
                        savedDefault = true
                    }
                    .help("Use these hours for every new day")
                }
                .controlSize(.small)
                Text("Changes re-plan the rest of today.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(width: 340)
        }
    }

    private func picker(_ plan: DayPlan, _ key: WritableKeyPath<DayPlan, Int>) -> some View {
        DatePicker("", selection: Binding(
            get: { minutesToDate(plan[keyPath: key], on: plan.date) },
            set: { d in
                savedDefault = false
                store.updatePlan(planId) { p in
                    p[keyPath: key] = dateToMinutes(d)
                    // Moving lunch's start keeps its length.
                    if key == \DayPlan.lunchStart { p.lunchEnd = p.lunchStart + max(0, plan.lunchEnd - plan.lunchStart) }
                }
            }), displayedComponents: .hourAndMinute)
            .labelsHidden()
    }
}
