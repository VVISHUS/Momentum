import Foundation
import SwiftUI

@MainActor
final class Store: ObservableObject {
    @Published var data: StoreData {
        didSet { save() }
    }
    @Published var saveError: String?

    let folder: URL
    let fileURL: URL
    var attachmentsURL: URL { folder.appendingPathComponent("attachments", isDirectory: true) }

    init() {
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Momentum", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // V2 keeps its own file so that V1 (which can't read the V2 format) never overwrites it.
        fileURL = folder.appendingPathComponent("tracker-v2.json")
        let v1URL = folder.appendingPathComponent("tracker.json")

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var loaded = StoreData()
        var needsSave = false
        if let raw = try? Data(contentsOf: fileURL) {
            do {
                loaded = try decoder.decode(StoreData.self, from: raw)
            } catch {
                // Never overwrite a file we failed to read: keep a copy before starting fresh.
                let backup = folder.appendingPathComponent("tracker-v2.unreadable-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.copyItem(at: fileURL, to: backup)
            }
        } else if let raw = try? Data(contentsOf: v1URL), let v1 = try? decoder.decode(StoreData.self, from: raw) {
            loaded = v1 // one-time import of V1 data
            needsSave = true
        }
        data = loaded
        if !data.people.contains(where: { $0.isMe }) {
            let fullName = NSFullUserName()
            data.people.insert(Person(name: fullName.isEmpty ? "Me" : fullName, isMe: true), at: 0)
            needsSave = true
        }
        // Property observers don't fire during init, so persist explicitly.
        if needsSave { save() }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(data).write(to: fileURL, options: .atomic)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    // MARK: - Lookups

    var people: [Person] { data.people }
    var tasks: [TrackedTask] { data.tasks }
    var me: Person? { data.people.first { $0.isMe } }

    func person(_ id: UUID?) -> Person? {
        guard let id else { return nil }
        return data.people.first { $0.id == id }
    }

    func task(_ id: UUID) -> TrackedTask? { data.tasks.first { $0.id == id } }

    func task(key: String) -> TrackedTask? {
        let k = key.uppercased().trimmingCharacters(in: .whitespaces)
        return data.tasks.first { $0.key == k }
    }

    /// Finds a person by name, alias or first name (case-insensitive).
    func findPerson(named raw: String) -> Person? {
        let q = raw.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return nil }
        if ["me", "i", "myself", "user", "the user"].contains(q) { return me }
        if let exact = data.people.first(where: { $0.name.lowercased() == q || $0.aliases.map { $0.lowercased() }.contains(q) }) {
            return exact
        }
        return data.people.first { $0.matchKeys.contains(q) }
    }

    /// Owner names, e.g. "Vaibhav, Rahul".
    func ownerName(_ task: TrackedTask) -> String {
        let names = task.ownerIds.compactMap { person($0)?.name }
        return names.isEmpty ? "Unassigned" : names.joined(separator: ", ")
    }

    /// Owners with shares, e.g. "Vaibhav 60% (backend), Rahul 40%".
    func ownersDetail(_ task: TrackedTask) -> String {
        guard !task.owners.isEmpty else { return "Unassigned" }
        return task.owners.compactMap { o -> String? in
            guard let p = person(o.personId) else { return nil }
            var s = p.name
            if let share = o.share { s += " \(share)%" }
            if !o.responsibility.isEmpty { s += " (\(o.responsibility))" }
            return s
        }.joined(separator: ", ")
    }

    func primaryOwnerName(_ task: TrackedTask) -> String { person(task.owners.first?.personId)?.name ?? "Unassigned" }

    func isMine(_ task: TrackedTask) -> Bool { task.isOwned(by: me?.id) }

    /// Open tasks that this task is waiting on.
    func openBlockers(of task: TrackedTask) -> [TrackedTask] {
        task.blockedBy.compactMap { self.task($0) }.filter { $0.status.isOpen }
    }

    /// Open tasks waiting on this task.
    func openDependents(of task: TrackedTask) -> [TrackedTask] {
        data.tasks.filter { $0.status.isOpen && $0.blockedBy.contains(task.id) }
    }

    func openTasks(of personId: UUID) -> [TrackedTask] {
        Self.sorted(data.tasks.filter { $0.status.isOpen && $0.isOwned(by: personId) })
    }

    // MARK: - Views

    static func sorted(_ tasks: [TrackedTask]) -> [TrackedTask] {
        tasks.sorted { a, b in
            if a.priority.rank != b.priority.rank { return a.priority.rank > b.priority.rank }
            switch (a.dueDate, b.dueDate) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.number > b.number
            }
        }
    }

    var myOpen: [TrackedTask] { Self.sorted(data.tasks.filter { isMine($0) && $0.status.isOpen }) }

    /// My open tasks that someone else is waiting on.
    var blockingOthers: [TrackedTask] {
        myOpen.filter { t in openDependents(of: t).contains { !isMine($0) } }
    }

    /// My open tasks that are waiting on someone else.
    var waitingOnOthers: [TrackedTask] {
        myOpen.filter { t in openBlockers(of: t).contains { !isMine($0) } }
    }

    var othersOpen: [TrackedTask] { Self.sorted(data.tasks.filter { !isMine($0) && $0.status.isOpen }) }
    var allOpen: [TrackedTask] { Self.sorted(data.tasks.filter { $0.status.isOpen }) }
    var closed: [TrackedTask] {
        data.tasks.filter { !$0.status.isOpen }.sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - Mutations

    func binding(for id: UUID) -> Binding<TrackedTask>? {
        guard let current = task(id) else { return nil }
        return Binding(
            get: { [weak self] in self?.task(id) ?? current },
            set: { [weak self] newValue in
                guard let self, let i = self.data.tasks.firstIndex(where: { $0.id == id }) else { return }
                var t = newValue
                t.updatedAt = Date()
                self.data.tasks[i] = t
            }
        )
    }

    @discardableResult
    func addTask(title: String, ownerId: UUID?) -> TrackedTask {
        let t = TrackedTask(number: data.nextNumber, title: title, ownerId: ownerId)
        data.nextNumber += 1
        data.tasks.append(t)
        return t
    }

    func toggleDone(_ id: UUID) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        data.tasks[i].status = data.tasks[i].status == .done ? .todo : .done
        data.tasks[i].updatedAt = Date()
    }

    // MARK: Recently Deleted

    var deletedTasks: [TrackedTask] {
        data.deletedTasks.sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    /// Moves a task to Recently Deleted. Dependency links are kept so a restore brings them back;
    /// while deleted, lookups (`task(_:)`) don't find it, so it never shows up as a blocker.
    func deleteTask(_ id: UUID) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        var d = data
        var t = d.tasks.remove(at: i)
        t.deletedAt = Date()
        d.deletedTasks.append(t)
        data = d
    }

    func restoreTask(_ id: UUID) {
        guard let i = data.deletedTasks.firstIndex(where: { $0.id == id }) else { return }
        var d = data
        var t = d.deletedTasks.remove(at: i)
        t.deletedAt = nil
        t.notes.append(TaskNote(text: "Restored from Recently Deleted"))
        t.updatedAt = Date()
        d.tasks.append(t)
        data = d
    }

    /// Permanently removes deleted tasks and every link to them.
    func purgeTasks(_ ids: Set<UUID>) {
        var d = data
        d.deletedTasks.removeAll { ids.contains($0.id) }
        for i in d.tasks.indices { d.tasks[i].blockedBy.removeAll { ids.contains($0) } }
        for i in d.deletedTasks.indices { d.deletedTasks[i].blockedBy.removeAll { ids.contains($0) } }
        data = d
    }

    // MARK: Timer

    /// Adds focused time from the timer to a task's total and history.
    func logTime(_ seconds: TimeInterval, to id: UUID, finished: Bool) {
        guard seconds >= 1, let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        var d = data
        d.tasks[i].timeSpent += seconds
        d.tasks[i].notes.append(TaskNote(text: "\(finished ? "Finished" : "Stopped") timer after \(TimeText.spent(seconds)) of focus"))
        d.tasks[i].updatedAt = Date()
        data = d
    }

    func deletePerson(_ id: UUID) {
        var d = data
        d.people.removeAll { $0.id == id }
        for i in d.tasks.indices { d.tasks[i].owners.removeAll { $0.personId == id } }
        data = d
    }

    func setMe(_ id: UUID) {
        for i in data.people.indices { data.people[i].isMe = data.people[i].id == id }
    }

    /// Remembers the address and notes the share on each task. Called only when the user sends manually.
    func recordEmailShare(personId: UUID, email: String, taskIds: [UUID]) {
        var d = data
        if let i = d.people.firstIndex(where: { $0.id == personId }) { d.people[i].email = email }
        for i in d.tasks.indices where taskIds.contains(d.tasks[i].id) {
            d.tasks[i].notes.append(TaskNote(text: "Emailed to \(email)"))
        }
        data = d
    }

    // MARK: - Attachments

    func attachmentURL(meetingId: UUID, name: String) -> URL {
        attachmentsURL.appendingPathComponent(meetingId.uuidString, isDirectory: true).appendingPathComponent(name)
    }

    private func saveAttachments(_ images: [ImageAttachment], meetingId: UUID) -> [String] {
        guard !images.isEmpty else { return [] }
        let dir = attachmentsURL.appendingPathComponent(meetingId.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var names: [String] = []
        for (i, img) in images.enumerated() {
            let base = (img.name as NSString).deletingPathExtension
            let safe = base.replacingOccurrences(of: "/", with: "-").prefix(60)
            let name = "\(i + 1)-\(safe.isEmpty ? "image" : String(safe)).jpg"
            if (try? img.jpeg.write(to: dir.appendingPathComponent(name))) != nil { names.append(name) }
        }
        return names
    }

    func deleteMeeting(_ id: UUID) {
        data.meetings.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: attachmentsURL.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    // MARK: - Applying agent proposals

    /// Applies the accepted proposals in a single write. Returns the number of changes applied.
    @discardableResult
    func apply(_ changes: [ProposedChange], meetingTitle: String, meetingDate: Date, text: String,
               summary: String, images: [ImageAttachment],
               model: String = "", geminiCalls: Int = 0, reasoning: String = "") -> Int {
        var d = data
        var meeting = Meeting(title: meetingTitle, date: meetingDate, text: text, summary: summary, changeCount: 0)
        meeting.model = model
        meeting.geminiCalls = geminiCalls
        meeting.reasoning = reasoning
        func estimateInfo(_ minutes: Int, _ reason: String) -> EstimateInfo {
            EstimateInfo(minutes: minutes, reason: reason, source: .meetingAgent, model: model, meetingTitle: meetingTitle)
        }
        meeting.attachments = saveAttachments(images, meetingId: meeting.id)
        var newIds: [String: UUID] = [:]
        var applied = 0
        let source = "“\(meetingTitle)”"

        func personId(_ name: String) -> UUID {
            let q = name.lowercased()
            if let p = d.people.first(where: { $0.matchKeys.contains(q) }) { return p.id }
            let p = Person(name: name)
            d.people.append(p)
            return p.id
        }
        func ownerships(_ drafts: [OwnerDraft]) -> [Ownership] {
            var out: [Ownership] = []
            for o in drafts {
                let pid = personId(o.name)
                if out.contains(where: { $0.personId == pid }) { continue }
                out.append(Ownership(personId: pid, share: o.share, responsibility: o.responsibility))
            }
            return out
        }
        func resolve(_ ref: TaskRef) -> UUID? {
            switch ref {
            case .existing(let id): return id
            case .new(let key): return newIds[key]
            }
        }
        func touch(_ i: Int, _ note: String) {
            d.tasks[i].notes.append(TaskNote(text: note))
            if !d.tasks[i].meetingIds.contains(meeting.id) { d.tasks[i].meetingIds.append(meeting.id) }
            d.tasks[i].updatedAt = Date()
        }
        func evidenceSuffix(_ e: String) -> String { e.isEmpty ? "" : " — \(e)" }

        // Order matters: people → new tasks → updates → dependencies.
        for c in changes {
            if case let .addPerson(name, aliases) = c.kind {
                if d.people.contains(where: { $0.name.lowercased() == name.lowercased() }) { continue }
                d.people.append(Person(name: name, aliases: aliases))
                applied += 1
            }
        }
        for c in changes {
            if case let .createTask(tempKey, draft) = c.kind {
                var t = TrackedTask(number: d.nextNumber, title: draft.title)
                d.nextNumber += 1
                t.details = draft.details
                t.owners = ownerships(draft.owners)
                t.status = draft.status
                t.priority = draft.priority
                t.dueDate = draft.due
                t.estimateMinutes = draft.estimateMinutes
                if let m = draft.estimateMinutes { t.estimateInfo = estimateInfo(m, draft.estimateReason) }
                t.meetingIds = [meeting.id]
                t.notes = [TaskNote(text: "Created from \(source)\(evidenceSuffix(c.evidence))")]
                d.tasks.append(t)
                newIds[tempKey] = t.id
                applied += 1
            }
        }
        for c in changes {
            guard case let .updateTask(taskId, patch) = c.kind,
                  let i = d.tasks.firstIndex(where: { $0.id == taskId }) else { continue }
            if let v = patch.title { d.tasks[i].title = v }
            if let v = patch.details { d.tasks[i].details = v }
            if let v = patch.owners { d.tasks[i].owners = ownerships(v) }
            if let v = patch.status { d.tasks[i].status = v }
            if let v = patch.priority { d.tasks[i].priority = v }
            if patch.clearDue { d.tasks[i].dueDate = nil } else if let v = patch.due { d.tasks[i].dueDate = v }
            if let v = patch.estimateMinutes {
                d.tasks[i].estimateMinutes = v
                d.tasks[i].estimateInfo = estimateInfo(v, patch.estimateReason)
            }
            touch(i, "\(patch.note ?? "Updated") (from \(source))\(evidenceSuffix(c.evidence))")
            applied += 1
        }
        for c in changes {
            switch c.kind {
            case let .addDependency(blocked, blocking):
                guard let a = resolve(blocked), let b = resolve(blocking), a != b,
                      let i = d.tasks.firstIndex(where: { $0.id == a }) else { continue }
                if !d.tasks[i].blockedBy.contains(b) {
                    d.tasks[i].blockedBy.append(b)
                    let bKey = d.tasks.first { $0.id == b }?.key ?? "?"
                    touch(i, "Now blocked by \(bKey) (from \(source))\(evidenceSuffix(c.evidence))")
                    applied += 1
                }
            case let .removeDependency(blocked, blocking):
                guard let a = resolve(blocked), let b = resolve(blocking),
                      let i = d.tasks.firstIndex(where: { $0.id == a }) else { continue }
                if d.tasks[i].blockedBy.contains(b) {
                    d.tasks[i].blockedBy.removeAll { $0 == b }
                    let bKey = d.tasks.first { $0.id == b }?.key ?? "?"
                    touch(i, "No longer blocked by \(bKey) (from \(source))\(evidenceSuffix(c.evidence))")
                    applied += 1
                }
            default:
                break
            }
        }

        meeting.changeCount = applied
        d.meetings.insert(meeting, at: 0)
        data = d
        return applied
    }
}
