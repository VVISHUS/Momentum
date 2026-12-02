import Foundation
import UserNotifications

/// Default working hours and lunch, in minutes after midnight. Editable in Plan My Day → Hours & Lunch.
enum PlanDefaults {
    static let dayStartKey = "planDayStart", dayEndKey = "planDayEnd"
    static let lunchStartKey = "planLunchStart", lunchEndKey = "planLunchEnd"
    static let notifyKey = "planNotifications"
    /// Used for tasks without a suggested time.
    static let fallbackMinutes = 30

    private static func int(_ key: String, _ fallback: Int) -> Int {
        UserDefaults.standard.object(forKey: key) as? Int ?? fallback
    }
    static var dayStart: Int { int(dayStartKey, 10 * 60) }
    static var dayEnd: Int { int(dayEndKey, 18 * 60) }
    static var lunchStart: Int { int(lunchStartKey, 14 * 60) }
    static var lunchEnd: Int { int(lunchEndKey, 15 * 60) }
    static var notify: Bool { UserDefaults.standard.object(forKey: notifyKey) as? Bool ?? true }

    static func save(from plan: DayPlan) {
        let d = UserDefaults.standard
        d.set(plan.dayStart, forKey: dayStartKey)
        d.set(plan.dayEnd, forKey: dayEndKey)
        d.set(plan.lunchStart, forKey: lunchStartKey)
        d.set(plan.lunchEnd, forKey: lunchEndKey)
    }
}

extension Store {
    // MARK: Lookup

    var todayId: String { DateFormat.ymd.string(from: Date()) }

    func plan(_ id: String) -> DayPlan? { data.plans.first { $0.id == id } }

    /// Creates today's plan if there isn't one yet (on launch, on wake and at midnight).
    func ensureTodayPlan(now: Date = Date()) {
        let id = DateFormat.ymd.string(from: now)
        guard plan(id) == nil else { return }
        var p = DayPlan(id: id)
        p.dayStart = PlanDefaults.dayStart
        p.dayEnd = PlanDefaults.dayEnd
        p.lunchStart = PlanDefaults.lunchStart
        p.lunchEnd = PlanDefaults.lunchEnd
        save(plan: schedule(p, now: now))
    }

    /// Applies a change to a plan and rebuilds it from the current time.
    func updatePlan(_ id: String, now: Date = Date(), _ change: (inout DayPlan) -> Void) {
        guard var p = plan(id) else { return }
        change(&p)
        save(plan: schedule(p, now: now))
    }

    func replan(_ id: String, now: Date = Date()) { updatePlan(id, now: now) { _ in } }

    /// Moves a task one place earlier or later in the plan.
    func movePlanTask(_ taskId: UUID, up: Bool, planId: String, now: Date = Date()) {
        guard let p = plan(planId) else { return }
        let nowMin = Self.minutesNow(for: p, now: now)
        var order: [UUID] = []
        for b in p.blocks where b.kind == .task && b.end > nowMin {
            if let id = b.taskId, !order.contains(id) { order.append(id) }
        }
        for id in p.overflow where !order.contains(id) { order.append(id) }
        guard let i = order.firstIndex(of: taskId) else { return }
        let j = up ? i - 1 : i + 1
        guard order.indices.contains(j) else { return }
        order.swapAt(i, j)
        updatePlan(planId, now: now) { $0.manualOrder = order }
    }

    private func save(plan p: DayPlan) {
        var d = data
        if let i = d.plans.firstIndex(where: { $0.id == p.id }) { d.plans[i] = p } else { d.plans.append(p) }
        // Keep two weeks of history.
        let cutoff = DateFormat.ymd.string(from: Calendar.current.date(byAdding: .day, value: -14, to: Date())!)
        d.plans.removeAll { $0.id < cutoff }
        d.plans.sort { $0.id < $1.id }
        data = d
        if p.id == todayId { PlanNotifier.reschedule(p, store: self) }
    }

    // MARK: Inputs

    static func minutesNow(for plan: DayPlan, now: Date) -> Int {
        let today = DateFormat.ymd.string(from: now)
        if plan.id < today { return 24 * 60 }
        if plan.id > today { return 0 }
        let c = Calendar.current.dateComponents([.hour, .minute], from: now)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    /// Open tasks from the most recent earlier plan that were scheduled but not finished.
    func carriedOverIds(before id: String) -> Set<UUID> {
        guard let prev = data.plans.filter({ $0.id < id }).max(by: { $0.id < $1.id }) else { return [] }
        let planned = Set(prev.blocks.compactMap { $0.kind == .task ? $0.taskId : nil })
        return Set(planned.filter { task($0)?.status.isOpen == true })
    }

    /// My open task that's blocked by someone else's open task: can't progress, so it becomes a follow-up.
    func isWaitingOnOthers(_ t: TrackedTask) -> Bool {
        openBlockers(of: t).contains { !isMine($0) }
    }

    /// Minutes still needed: suggested time minus time already worked (timer, or the part of a block that
    /// was running when the plan was rebuilt), at least 15 min (or the whole estimate if shorter), in 5-min steps.
    func remainingMinutes(_ t: TrackedTask, credited: Int = 0) -> Int {
        let est = t.estimateMinutes ?? PlanDefaults.fallbackMinutes
        let worked = max(Int(t.timeSpent / 60), credited)
        let left = max(min(est, 15), est - worked)
        return Int((Double(left) / 5).rounded(.up)) * 5
    }

    /// Tasks to schedule, in the order they'll be placed.
    func planCandidates(for p: DayPlan) -> [TrackedTask] {
        let carried = carriedOverIds(before: p.id)
        let today = p.date
        let tasks = data.tasks.filter {
            isMine($0) && $0.status.isOpen && !p.skipped.contains($0.id) && !isWaitingOnOthers($0)
        }
        func key(_ t: TrackedTask) -> [Int] {
            let manual = p.manualOrder.firstIndex(of: t.id) ?? Int.max
            let due = t.dueDate.map { Calendar.current.dateComponents([.day], from: today, to: $0).day ?? 0 } ?? 10_000
            return [
                manual,
                carried.contains(t.id) ? 0 : 1,                          // missed yesterday → first thing
                openDependents(of: t).contains { !isMine($0) } ? 0 : 1,  // someone is waiting on me
                due < 0 ? 0 : 1,                                         // overdue
                due == 0 ? 0 : 1,                                        // due today
                t.status == .inProgress ? 0 : 1,
                -t.priority.rank,
                due,
                t.number,
            ]
        }
        return tasks.sorted { key($0).lexicographicallyPrecedes(key($1)) }
    }

    /// People to check on: blockers of my tasks, and others' tasks that are overdue or due by tomorrow.
    func followUps(for p: DayPlan) -> [FollowUp] {
        var order: [UUID] = []
        var items: [UUID: [FollowUp.Item]] = [:]
        let meId = me?.id
        func add(_ t: TrackedTask, _ reason: String) {
            guard let pid = t.ownerIds.first(where: { $0 != meId }) else { return }
            if items[pid] == nil { order.append(pid); items[pid] = [] }
            if !items[pid]!.contains(where: { $0.taskId == t.id }) { items[pid]!.append(.init(taskId: t.id, reason: reason)) }
        }
        for mine in myOpen {
            for b in openBlockers(of: mine) where !isMine(b) { add(b, "You're waiting on it for \(mine.key)") }
        }
        let tomorrowEnd = Calendar.current.date(byAdding: .day, value: 2, to: p.date)!
        for t in othersOpen {
            guard let due = t.dueDate, due < tomorrowEnd else { continue }
            add(t, due < p.date ? "Overdue since \(DateFormat.friendly(due))" : "Due \(DateFormat.friendly(due).lowercased())")
        }
        return order.map { FollowUp(personId: $0, items: items[$0]!) }
    }

    // MARK: Scheduling

    /// Rebuilds a plan from `now`: anything before now is kept as history, then follow-ups and tasks are
    /// packed into the free time around lunch and meetings. Tasks are split across gaps when needed;
    /// whatever doesn't fit goes to `overflow` and is planned first thing next morning.
    func schedule(_ input: DayPlan, now: Date) -> DayPlan {
        var p = input
        let nowMin = Self.minutesNow(for: p, now: now)
        let startMin = min(p.dayEnd, max(p.dayStart, Int((Double(nowMin) / 5).rounded(.up)) * 5))

        // A block running right now counts as worked time for its task.
        for b in p.blocks where b.kind == .task && b.start < startMin && b.end > startMin {
            if let id = b.taskId { p.credited[id, default: 0] += startMin - b.start }
        }

        // What already happened stays as it was (cut at now).
        let history: [PlanBlock] = p.blocks.compactMap { b in
            guard b.kind == .task || b.kind == .followUp, b.start < startMin else { return nil }
            var h = b
            h.end = min(b.end, startMin)
            return h.end > h.start ? h : nil
        }

        var fixed: [PlanBlock] = []
        if p.lunchEnd > p.lunchStart {
            fixed.append(PlanBlock(kind: .lunch, start: p.lunchStart, end: p.lunchEnd, title: "Lunch"))
        }
        for m in p.meetings where m.end > m.start {
            fixed.append(PlanBlock(kind: .meeting, start: m.start, end: m.end, title: m.title, meetingId: m.id))
        }

        var busy = (fixed + history).map { (s: $0.start, e: $0.end) }
        func freeIntervals() -> [(s: Int, e: Int)] {
            var out: [(s: Int, e: Int)] = []
            var cursor = startMin
            for b in busy.sorted(by: { $0.s < $1.s }) {
                if b.e <= cursor { continue }
                if b.s > cursor { out.append((cursor, min(b.s, p.dayEnd))) }
                cursor = max(cursor, b.e)
                if cursor >= p.dayEnd { break }
            }
            if cursor < p.dayEnd { out.append((cursor, p.dayEnd)) }
            return out.filter { $0.e > $0.s }
        }

        var placed: [PlanBlock] = []

        // One follow-up block, preferably right after lunch.
        let fu = followUps(for: p)
        if !fu.isEmpty && !history.contains(where: { $0.kind == .followUp }) {
            let len = min(30, 5 + 5 * fu.count)
            let preferred = max(p.lunchEnd, startMin)
            let slots = freeIntervals()
            var start: Int?
            if let slot = slots.first(where: { max($0.s, preferred) + len <= $0.e }) {
                start = max(slot.s, preferred)
            } else if let slot = slots.last(where: { $0.e - $0.s >= len }) {
                start = slot.s
            }
            if let s = start {
                placed.append(PlanBlock(kind: .followUp, start: s, end: s + len, title: "Check on others' tasks", followUps: fu))
                busy.append((s, s + len))
            }
        }

        // Tasks, in priority order, packed into the remaining gaps.
        let carried = carriedOverIds(before: p.id)
        let gaps = freeIntervals()
        var gi = 0
        var pos = gaps.first?.s ?? p.dayEnd
        var overflow: [UUID] = []
        for t in planCandidates(for: p) {
            var need = remainingMinutes(t, credited: p.credited[t.id] ?? 0)
            var pieces: [PlanBlock] = [] // appended to `placed` below
            while need > 0 && gi < gaps.count {
                let chunk = min(need, gaps[gi].e - pos)
                if chunk < min(need, 15) { // don't leave crumbs: skip gaps too short to be useful
                    gi += 1
                    if gi < gaps.count { pos = gaps[gi].s }
                    continue
                }
                pieces.append(PlanBlock(kind: .task, start: pos, end: pos + chunk, title: t.title,
                                        taskId: t.id, carriedOver: carried.contains(t.id)))
                pos += chunk
                need -= chunk
                if pos >= gaps[gi].e {
                    gi += 1
                    if gi < gaps.count { pos = gaps[gi].s }
                }
            }
            if need > 0 { overflow.append(t.id) }
            placed += pieces
        }

        // Join back-to-back pieces of the same task (e.g. history cut at now + its continuation),
        // then number the parts of tasks that are split across the day.
        var blocks: [PlanBlock] = []
        for b in (history + fixed + placed).sorted(by: { $0.start < $1.start }) {
            if b.kind == .task, let last = blocks.last, last.kind == .task, last.taskId == b.taskId, last.end == b.start {
                blocks[blocks.count - 1].end = b.end
            } else {
                blocks.append(b)
            }
        }
        var partsByTask: [UUID: Int] = [:]
        for b in blocks where b.kind == .task { if let id = b.taskId { partsByTask[id, default: 0] += 1 } }
        var seenParts: [UUID: Int] = [:]
        for i in blocks.indices where blocks[i].kind == .task {
            guard let id = blocks[i].taskId, let n = partsByTask[id] else { continue }
            if n > 1 {
                seenParts[id, default: 0] += 1
                blocks[i].part = seenParts[id]
                blocks[i].parts = n
            } else {
                blocks[i].part = nil
                blocks[i].parts = nil
            }
        }

        // Show remaining gaps of 10+ minutes as free time.
        var free: [PlanBlock] = []
        var cursor = startMin
        for b in blocks where b.end > cursor {
            if b.start - cursor >= 10 && cursor < p.dayEnd {
                free.append(PlanBlock(kind: .free, start: cursor, end: min(b.start, p.dayEnd), title: "Free"))
            }
            cursor = max(cursor, b.end)
        }
        if p.dayEnd - cursor >= 10 { free.append(PlanBlock(kind: .free, start: cursor, end: p.dayEnd, title: "Free")) }
        blocks = (blocks + free).sorted { $0.start < $1.start }

        p.blocks = blocks
        p.overflow = overflow
        p.plannedAt = now
        return p
    }

    // MARK: Status

    /// My schedulable tasks that are neither in the plan nor in overflow (e.g. created after planning).
    func unplannedCount(_ p: DayPlan) -> Int {
        let inPlan = Set(p.blocks.compactMap(\.taskId)).union(p.overflow)
        return planCandidates(for: p).filter { !inPlan.contains($0.id) }.count
    }

    /// Past task blocks whose task is still open and has no later block today.
    func missedBlocks(_ p: DayPlan, now: Date) -> [PlanBlock] {
        let nowMin = Self.minutesNow(for: p, now: now)
        let later = Set(p.blocks.filter { $0.kind == .task && $0.end > nowMin }.compactMap(\.taskId))
        var seen = Set<UUID>()
        return p.blocks.filter { b in
            guard b.kind == .task, b.end <= nowMin, let id = b.taskId, !later.contains(id), !seen.contains(id),
                  task(id)?.status.isOpen == true else { return false }
            seen.insert(id)
            return true
        }
    }

    /// My open tasks I can't work on because someone else's task blocks them.
    var waitingTasks: [TrackedTask] { myOpen.filter(isWaitingOnOthers) }
}

// MARK: - Reminders

/// Schedules macOS notifications for today's upcoming blocks: each task, the follow-up check-in, lunch,
/// and 5 minutes before each meeting. Replaced every time the plan changes.
@MainActor
enum PlanNotifier {
    private static let idsKey = "planNotificationIds"

    static func reschedule(_ p: DayPlan, store: Store) {
        guard Bundle.main.bundleIdentifier != nil else { return } // only inside the .app
        let center = UNUserNotificationCenter.current()
        let old = UserDefaults.standard.stringArray(forKey: idsKey) ?? []
        center.removePendingNotificationRequests(withIdentifiers: old)
        UserDefaults.standard.set([String](), forKey: idsKey)
        guard PlanDefaults.notify else { return }

        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let now = Date()
        var ids: [String] = []
        for b in p.blocks {
            var title = "", body = "", at = b.start
            switch b.kind {
            case .task:
                guard let t = b.taskId.flatMap(store.task), t.status.isOpen else { continue }
                title = "Next up: \(t.key) · \(t.title)"
                body = "\(TimeText.minutes(b.minutes)) block until \(p.clock(b.end)). Start the timer in Momentum."
            case .followUp:
                title = "Check on others' tasks"
                body = b.followUps.map { f in
                    let keys = f.items.compactMap { store.task($0.taskId)?.key }.joined(separator: ", ")
                    return "\(store.person(f.personId)?.name ?? "?"): \(keys)"
                }.joined(separator: " · ")
            case .lunch:
                title = "Lunch break"
                body = "Back at \(p.clock(b.end))."
            case .meeting:
                title = "\(b.title) at \(p.clock(b.start))"
                body = "Starts in 5 minutes."
                at = b.start - 5
            case .free:
                continue
            }
            guard let fire = Calendar.current.date(byAdding: .minute, value: at, to: p.date), fire > now else { continue }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let id = "plan-\(b.id.uuidString)"
            center.add(UNNotificationRequest(identifier: id, content: content,
                                             trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
            ids.append(id)
        }
        UserDefaults.standard.set(ids, forKey: idsKey)
    }
}
