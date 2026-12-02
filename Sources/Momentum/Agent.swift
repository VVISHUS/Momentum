import Foundation

// MARK: - Proposed changes (staged until the user approves them)

enum TaskRef: Hashable {
    case existing(UUID)
    case new(String) // temp key such as "NEW-1"
}

struct OwnerDraft: Hashable {
    var name: String
    var share: Int?
    var responsibility: String = ""

    var label: String {
        var s = name
        if let share { s += " \(share)%" }
        if !responsibility.isEmpty { s += " (\(responsibility))" }
        return s
    }
}

struct TaskDraft {
    var title: String
    var details: String
    var owners: [OwnerDraft]
    var status: TaskStatus
    var priority: Priority
    var due: Date?
    var estimateMinutes: Int?
    var estimateReason = ""
}

struct TaskPatch {
    var title: String?
    var details: String?
    /// Replaces the whole owner list when set.
    var owners: [OwnerDraft]?
    var status: TaskStatus?
    var priority: Priority?
    var due: Date?
    var clearDue = false
    var estimateMinutes: Int?
    var estimateReason = ""
    var note: String?

    var isEmpty: Bool {
        title == nil && details == nil && owners == nil && status == nil && priority == nil
            && due == nil && !clearDue && estimateMinutes == nil && note == nil
    }
}

struct ProposedChange: Identifiable {
    enum Kind {
        case addPerson(name: String, aliases: [String])
        case createTask(tempKey: String, draft: TaskDraft)
        case updateTask(taskId: UUID, patch: TaskPatch)
        case addDependency(blocked: TaskRef, blocking: TaskRef)
        case removeDependency(blocked: TaskRef, blocking: TaskRef)
    }

    let id = UUID()
    var kind: Kind
    var evidence: String
    var accepted = true
}

// MARK: - Agent

@MainActor
final class MeetingAgent: ObservableObject {
    enum Phase: Equatable {
        case idle, running, review, failed(String)
    }

    struct LogLine: Identifiable {
        let id = UUID()
        let symbol: String
        let text: String
        var isError = false
    }

    @Published var phase: Phase = .idle
    @Published var log: [LogLine] = []
    @Published var changes: [ProposedChange] = []
    @Published var summary = ""
    @Published var step = 0
    /// Thought summaries Gemini returned during the run (empty when the model doesn't send any).
    @Published var reasoning: [String] = []
    /// Model used for the last run.
    private(set) var model = ""
    /// Successful generateContent calls in the last run.
    private(set) var geminiCalls = 0

    private var store: Store!
    private var newCounter = 0
    private var runTask: Task<Void, Never>?
    let maxSteps = 30

    // MARK: Running

    func start(title: String, date: Date, text: String, images: [ImageAttachment], store: Store, client: GeminiClient) {
        runTask = Task { await run(title: title, date: date, text: text, images: images, store: store, client: client) }
    }

    func cancel() {
        runTask?.cancel()
        if phase == .running { phase = .failed("Cancelled.") }
    }

    private func run(title: String, date: Date, text: String, images: [ImageAttachment], store: Store, client: GeminiClient) async {
        self.store = store
        phase = .running
        log = []
        changes = []
        summary = ""
        reasoning = []
        model = client.model
        geminiCalls = 0
        newCounter = 0
        step = 0
        trace(.init(symbol: "sparkles", text: "Using \(client.model)"))
        if !images.isEmpty {
            trace(.init(symbol: "photo.on.rectangle", text: "Sending \(images.count) image\(images.count == 1 ? "" : "s") with the notes"))
        }

        let notes = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let userText = """
        Meeting: \(title.isEmpty ? "(untitled)" : title)
        Meeting date: \(DateFormat.weekdayYmd.string(from: date))
        Attached images: \(images.isEmpty ? "none" : "\(images.count) (after the notes)")

        --- NOTES / TRANSCRIPT START ---
        \(notes.isEmpty ? "(no text — read the attached images)" : notes)
        --- NOTES / TRANSCRIPT END ---
        """
        var parts: [[String: Any]] = [["text": userText]]
        for (i, img) in images.enumerated() {
            parts.append(["text": "Image \(i + 1): \(img.name)"])
            parts.append(["inlineData": ["mimeType": "image/jpeg", "data": img.jpeg.base64EncodedString()]])
        }
        var contents: [[String: Any]] = [["role": "user", "parts": parts]]

        do {
            var finished = false
            while !finished {
                try Task.checkCancellation()
                step += 1
                if step > maxSteps {
                    trace(.init(symbol: "exclamationmark.triangle", text: "Stopped after \(maxSteps) steps. Review what was proposed so far.", isError: true))
                    break
                }
                let body: [String: Any] = [
                    "systemInstruction": ["parts": [["text": systemPrompt(meetingDate: date)]]],
                    "contents": contents,
                    "tools": [["functionDeclarations": Self.toolDeclarations]],
                    "toolConfig": ["functionCallingConfig": ["mode": "AUTO"]],
                    "generationConfig": ["thinkingConfig": ["includeThoughts": true]],
                ]
                let response = try await client.generateContent(body, feature: .meetingAgent)
                geminiCalls += 1
                let thought = GeminiClient.thoughts(in: response)
                if !thought.isEmpty { reasoning.append("Step \(step): \(thought)") }
                try Task.checkCancellation()

                guard let candidate = (response["candidates"] as? [[String: Any]])?.first else {
                    let reason = (response["promptFeedback"] as? [String: Any])?["blockReason"] as? String
                    throw GeminiError(message: "Gemini returned no answer\(reason.map { " (blocked: \($0))" } ?? "").")
                }
                var content = candidate["content"] as? [String: Any] ?? [:]
                let parts = content["parts"] as? [[String: Any]] ?? []
                if parts.isEmpty {
                    let reason = candidate["finishReason"] as? String ?? "unknown"
                    throw GeminiError(message: "Gemini stopped without a reply (finishReason: \(reason)).")
                }
                content["role"] = "model"
                contents.append(content) // echoed back verbatim, incl. thought signatures

                let calls = parts.compactMap { $0["functionCall"] as? [String: Any] }
                let texts = parts.compactMap { p -> String? in
                    (p["thought"] as? Bool) == true ? nil : p["text"] as? String
                }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

                if calls.isEmpty {
                    if summary.isEmpty { summary = texts.joined(separator: "\n") }
                    break
                }

                var responseParts: [[String: Any]] = []
                for call in calls {
                    let name = call["name"] as? String ?? ""
                    let args = call["args"] as? [String: Any] ?? [:]
                    let result = execute(name, args)
                    var fr: [String: Any] = ["name": name, "response": result]
                    if let id = call["id"] { fr["id"] = id }
                    responseParts.append(["functionResponse": fr])
                    if name == "finish" { finished = true }
                }
                contents.append(["role": "user", "parts": responseParts])
            }
            trace(.init(symbol: "checkmark.seal", text: "Done — \(changes.count) proposed change\(changes.count == 1 ? "" : "s")."))
            phase = .review
        } catch is CancellationError {
            phase = .failed("Cancelled.")
        } catch {
            if (error as? URLError)?.code == .cancelled { phase = .failed("Cancelled."); return }
            trace(.init(symbol: "xmark.octagon", text: error.localizedDescription, isError: true))
            phase = changes.isEmpty ? .failed(error.localizedDescription) : .review
        }
    }

    private func trace(_ line: LogLine) { log.append(line) }

    // MARK: Prompt

    private func systemPrompt(meetingDate: Date) -> String {
        let meName = store.me?.name ?? "the user"
        let team = store.people.map { p -> String in
            var s = "- \(p.name)"
            if !p.aliases.isEmpty { s += " (also called: \(p.aliases.joined(separator: ", ")))" }
            if p.isMe { s += "  ← this is the user" }
            return s
        }.joined(separator: "\n")
        let openCount = store.allOpen.count

        return """
        You are Momentum, an agent that keeps a personal task tracker up to date from meeting notes. \
        The tracker belongs to \(meName) ("the user"). You work by calling tools; your changes are staged \
        as proposals that the user reviews before they are saved, so be precise rather than exhaustive.

        Today is \(DateFormat.weekdayYmd.string(from: Date())). The meeting took place on \(DateFormat.weekdayYmd.string(from: meetingDate)).

        Known people:
        \(team)

        The tracker currently has \(openCount) open task(s). Task keys look like T-12; tasks you create in this \
        session get temporary keys like NEW-1, which you can use in later tool calls.

        The input is usually meeting minutes, a meeting summary, or a raw transcript (possibly in English, Hindi \
        or Hinglish, with misspelled speaker names). It may include images — whiteboard photos, screenshots of \
        notes, chats, slides or task boards. Read images as part of the notes: extract action items, owners, \
        dates and dependencies from them just like from text. The input may also be a direct instruction from \
        the user such as "mark the tokenizer task done". Work like this:

        1. Read all text and images and identify every concrete action item, status update, ownership change, \
        deadline and dependency ("X is waiting on Y", "can't start until", "blocked on", "need … from …", \
        "once … is done").
        2. Before creating a task, call search_tasks with a few distinctive keywords to check whether it already \
        exists, possibly worded differently. If it does, use update_task instead.
        3. Every task needs at least one owner. Use the user's name for work the user committed to or was asked \
        to do. When several people share one piece of work, list all of them as owners with a responsibility \
        describing each person's part (e.g. "backend API", "reviews"). Give share_percent only when the split is \
        stated or clearly implied (e.g. "split equally", "Rahul does most of it"); shares must not add up to \
        more than 100. If a piece of work has clearly separate deliverables with separate deadlines, prefer \
        separate tasks over one shared task. If an owner isn't a known person and is clearly a new person, call \
        add_person first. Map misspellings and nicknames to known people when it is clearly the same person.
        4. Model blockers as dependencies: add_dependency(blocked_task_key, blocking_task_key). If person A is \
        waiting on person B for something, there must be a task owned by B for that something (create it if \
        missing), and A's task is blocked by it. Pay special attention to anything the user is waiting on and \
        anyone who is waiting on the user — those are the most important things to capture.
        5. Update statuses when the input says work was finished (done), started (in_progress) or dropped \
        (cancelled). When a blocker is resolved, mark the blocking task done.
        6. Convert relative deadlines ("by Friday", "next week", "EOD") into YYYY-MM-DD based on the meeting \
        date. Do not invent deadlines that weren't mentioned.
        7. Only track real commitments. Skip brainstorming, vague ideas and FYIs.
        8. Give every new task estimate_minutes: a realistic estimate of focused working time the owner needs \
        (e.g. 15 for a quick reply, 30–60 for a small change, 120–240 for a larger piece of work). The user starts \
        a countdown timer from it, so estimate the hands-on effort, not the calendar time until the deadline. \
        Always add estimate_reason: one short sentence on why that much time.
        9. Give every change a short evidence quote or paraphrase from the input (for images, say which image).
        10. If a tool returns an error, fix the call and retry.
        11. When everything is captured, call finish with a short summary for the user (2–5 lines): what's new \
        for them, who is waiting on them, and what they are waiting on.
        """
    }

    // MARK: Tools

    static let toolDeclarations: [[String: Any]] = {
        let statusEnum = TaskStatus.allCases.map(\.rawValue)
        let priorityEnum = Priority.allCases.map(\.rawValue)
        func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
        let evidence = str("Short quote or paraphrase from the input that justifies this change.")
        let estimate: [String: Any] = ["type": "integer", "description": "Suggested focused working time in minutes (5–2400), e.g. 30 or 90."]
        let estimateReason = str("One short sentence explaining the estimate_minutes, e.g. 'Small config change plus a quick test run'.")
        let owners: [String: Any] = [
            "type": "array",
            "description": "Everyone responsible for the task, primary owner first.",
            "items": [
                "type": "object",
                "properties": [
                    "name": str("Person's name. Must be a known person or one added with add_person."),
                    "share_percent": ["type": "integer", "description": "This person's share of the work, 0–100. Only if the split is stated or clearly implied."],
                    "responsibility": str("This person's part of the work, e.g. 'backend API' or 'review'. Optional."),
                ],
                "required": ["name"],
            ],
        ]

        return [
            [
                "name": "search_tasks",
                "description": "Search tracked tasks (including ones proposed in this session). With no query, lists open tasks. Use this before creating tasks to avoid duplicates.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "query": str("Keywords to match against title and details. Any keyword may match."),
                        "owner": str("Only tasks where this person is one of the owners."),
                        "include_closed": ["type": "boolean", "description": "Also include done/cancelled tasks."],
                    ],
                ],
            ],
            [
                "name": "get_task",
                "description": "Get full details of one task, including owners, notes history and dependencies.",
                "parameters": [
                    "type": "object",
                    "properties": ["task_key": str("Task key, e.g. T-12 or NEW-1.")],
                    "required": ["task_key"],
                ],
            ],
            [
                "name": "create_task",
                "description": "Propose a new task. Returns its temporary key (NEW-n).",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "title": str("Short imperative title, e.g. 'Share eval results with Priya'."),
                        "owners": owners,
                        "details": str("Optional context: what exactly needs doing, acceptance criteria, links."),
                        "status": ["type": "string", "enum": statusEnum, "description": "Defaults to todo."],
                        "priority": ["type": "string", "enum": priorityEnum, "description": "Defaults to medium."],
                        "due_date": str("Deadline as YYYY-MM-DD, only if one was mentioned."),
                        "estimate_minutes": estimate,
                        "estimate_reason": estimateReason,
                        "evidence": evidence,
                        "confirmed_not_duplicate": ["type": "boolean", "description": "Set true if you were warned about similar tasks and checked that this is genuinely different work."],
                    ],
                    "required": ["title", "owners", "estimate_minutes", "estimate_reason", "evidence"],
                ],
            ],
            [
                "name": "update_task",
                "description": "Propose changes to an existing task. Only pass the fields that change.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "task_key": str("Task key, e.g. T-12 (or NEW-n to amend a task proposed in this session)."),
                        "title": str("New title."),
                        "details": str("New details (replaces existing details)."),
                        "owners": owners.merging(["description": "The complete new owner list (replaces the current owners). Include existing owners you want to keep."]) { $1 },
                        "status": ["type": "string", "enum": statusEnum],
                        "priority": ["type": "string", "enum": priorityEnum],
                        "due_date": str("New deadline YYYY-MM-DD, or 'none' to clear it."),
                        "estimate_minutes": estimate,
                        "estimate_reason": estimateReason,
                        "note": str("One-line progress note to add to the task's history, e.g. 'Draft shared, waiting for review'."),
                        "evidence": evidence,
                    ],
                    "required": ["task_key", "evidence"],
                ],
            ],
            [
                "name": "add_dependency",
                "description": "Record that one task is blocked until another task is done.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "blocked_task_key": str("The task that is waiting."),
                        "blocking_task_key": str("The task that must be finished first."),
                        "evidence": evidence,
                    ],
                    "required": ["blocked_task_key", "blocking_task_key", "evidence"],
                ],
            ],
            [
                "name": "remove_dependency",
                "description": "Remove a dependency that is no longer true (not needed when the blocking task is simply done).",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "blocked_task_key": str("The task that was waiting."),
                        "blocking_task_key": str("The task it was waiting on."),
                        "evidence": evidence,
                    ],
                    "required": ["blocked_task_key", "blocking_task_key", "evidence"],
                ],
            ],
            [
                "name": "add_person",
                "description": "Add a new team member so tasks can be assigned to them.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "name": str("Full or commonly used name."),
                        "aliases": ["type": "array", "items": ["type": "string"], "description": "Nicknames or alternate spellings."],
                        "evidence": evidence,
                    ],
                    "required": ["name", "evidence"],
                ],
            ],
            [
                "name": "finish",
                "description": "Call once all changes are proposed.",
                "parameters": [
                    "type": "object",
                    "properties": ["summary": str("2–5 line summary for the user.")],
                    "required": ["summary"],
                ],
            ],
        ]
    }()

    // MARK: Tool execution

    private func execute(_ name: String, _ args: [String: Any]) -> [String: Any] {
        let result: [String: Any]
        switch name {
        case "search_tasks": result = searchTasks(args)
        case "get_task": result = getTask(args)
        case "create_task": result = createTask(args)
        case "update_task": result = updateTask(args)
        case "add_dependency": result = dependency(args, add: true)
        case "remove_dependency": result = dependency(args, add: false)
        case "add_person": result = addPerson(args)
        case "finish":
            summary = (args["summary"] as? String) ?? ""
            result = ["ok": true]
        default:
            result = ["error": "Unknown tool \(name)."]
        }
        if let err = result["error"] as? String {
            trace(.init(symbol: "arrow.uturn.backward", text: "\(name): \(err)", isError: true))
        }
        return result
    }

    private func string(_ args: [String: Any], _ key: String) -> String? {
        guard let s = args[key] as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    // Pending (proposed) state

    private var pendingPeople: [String] {
        changes.compactMap { if case let .addPerson(n, _) = $0.kind { return n } else { return nil } }
    }

    private func draftIndex(_ tempKey: String) -> Int? {
        changes.firstIndex { if case let .createTask(k, _) = $0.kind { return k == tempKey } else { return false } }
    }

    private func draft(_ tempKey: String) -> TaskDraft? {
        guard let i = draftIndex(tempKey), case let .createTask(_, d) = changes[i].kind else { return nil }
        return d
    }

    private func resolveRef(_ raw: String?) -> TaskRef? {
        guard let raw else { return nil }
        let key = raw.uppercased().trimmingCharacters(in: .whitespaces)
        if key.hasPrefix("NEW-") { return draft(key) != nil ? .new(key) : nil }
        if let t = store.task(key: key) { return .existing(t.id) }
        if let n = Int(key), let t = store.task(key: "T-\(n)") { return .existing(t.id) }
        return nil
    }

    private func keyFor(_ ref: TaskRef) -> String {
        switch ref {
        case .existing(let id): return store.task(id)?.key ?? "?"
        case .new(let k): return k
        }
    }

    /// Returns the canonical person name, or nil if unknown.
    private func resolvePerson(_ raw: String) -> String? {
        if let p = store.findPerson(named: raw) { return p.name }
        let q = raw.lowercased()
        return pendingPeople.first { $0.lowercased() == q || $0.lowercased().split(separator: " ").first.map(String.init) == q }
    }

    private func unknownPersonError(_ raw: String) -> [String: Any] {
        ["error": "Unknown person '\(raw)'. Use one of: \((store.people.map(\.name) + pendingPeople).joined(separator: ", ")), or call add_person first."]
    }

    /// Parses the `owners` argument. Returns nil owners when the key is absent.
    private func parseOwners(_ args: [String: Any]) -> (owners: [OwnerDraft]?, error: [String: Any]?) {
        guard let raw = args["owners"] else { return (nil, nil) }
        var items: [[String: Any]] = []
        if let list = raw as? [[String: Any]] {
            items = list
        } else if let names = raw as? [String] {
            items = names.map { ["name": $0] }
        } else if let name = raw as? String {
            items = [["name": name]]
        }
        guard !items.isEmpty else { return (nil, ["error": "owners must be a non-empty list of {name, share_percent?, responsibility?}."]) }

        var out: [OwnerDraft] = []
        for item in items {
            guard let rawName = (item["name"] as? String)?.trimmingCharacters(in: .whitespaces), !rawName.isEmpty else {
                return (nil, ["error": "Every owner needs a name."])
            }
            guard let name = resolvePerson(rawName) else { return (nil, unknownPersonError(rawName)) }
            if out.contains(where: { $0.name == name }) { continue }
            var share: Int?
            if let n = item["share_percent"] as? NSNumber { share = n.intValue }
            else if let s = item["share_percent"] as? String { share = Int(s.replacingOccurrences(of: "%", with: "")) }
            if let s = share, !(0...100).contains(s) {
                return (nil, ["error": "share_percent for \(name) must be between 0 and 100."])
            }
            let resp = (item["responsibility"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            out.append(OwnerDraft(name: name, share: share, responsibility: resp))
        }
        let total = out.compactMap(\.share).reduce(0, +)
        if total > 100 {
            return (nil, ["error": "Owner shares add up to \(total)%, which is more than 100%."])
        }
        return (out, nil)
    }

    private func ownersPayload(_ task: TrackedTask) -> [[String: Any]] {
        task.owners.compactMap { o in
            guard let p = store.person(o.personId) else { return nil }
            var d: [String: Any] = ["name": p.name]
            if let s = o.share { d["share_percent"] = s }
            if !o.responsibility.isEmpty { d["responsibility"] = o.responsibility }
            return d
        }
    }

    private func ownersPayload(_ owners: [OwnerDraft]) -> [[String: Any]] {
        owners.map { o in
            var d: [String: Any] = ["name": o.name]
            if let s = o.share { d["share_percent"] = s }
            if !o.responsibility.isEmpty { d["responsibility"] = o.responsibility }
            return d
        }
    }

    private func dict(_ t: TrackedTask, full: Bool) -> [String: Any] {
        var d: [String: Any] = [
            "key": t.key,
            "title": t.title,
            "owners": ownersPayload(t),
            "status": t.status.rawValue,
            "priority": t.priority.rawValue,
        ]
        if let due = t.dueDate { d["due_date"] = DateFormat.ymd.string(from: due) }
        if let m = t.estimateMinutes { d["estimate_minutes"] = m }
        if let r = t.estimateInfo?.reason, !r.isEmpty { d["estimate_reason"] = r }
        let blockers = t.blockedBy.compactMap { store.task($0) }
        if !blockers.isEmpty { d["blocked_by"] = blockers.map { "\($0.key) (\(store.ownerName($0)), \($0.status.rawValue))" } }
        let dependents = store.tasks.filter { $0.blockedBy.contains(t.id) }
        if !dependents.isEmpty { d["blocking"] = dependents.map { "\($0.key) (\(store.ownerName($0)))" } }
        if !t.details.isEmpty { d["details"] = full ? t.details : String(t.details.prefix(200)) }
        if full {
            d["history"] = t.notes.suffix(10).map { "\(DateFormat.ymd.string(from: $0.date)): \($0.text)" }
        }
        let staged = changes.contains { if case let .updateTask(id, _) = $0.kind { return id == t.id } else { return false } }
        if staged { d["has_proposed_updates_this_session"] = true }
        return d
    }

    private func dict(tempKey: String, _ d: TaskDraft) -> [String: Any] {
        var out: [String: Any] = [
            "key": tempKey, "title": d.title, "owners": ownersPayload(d.owners),
            "status": d.status.rawValue, "priority": d.priority.rawValue, "proposed_this_session": true,
        ]
        if let due = d.due { out["due_date"] = DateFormat.ymd.string(from: due) }
        if let m = d.estimateMinutes { out["estimate_minutes"] = m }
        if !d.estimateReason.isEmpty { out["estimate_reason"] = d.estimateReason }
        if !d.details.isEmpty { out["details"] = d.details }
        return out
    }

    private static func tokens(_ s: String) -> Set<String> {
        Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 })
    }

    private func searchTasks(_ args: [String: Any]) -> [String: Any] {
        let query = string(args, "query")
        let includeClosed = args["include_closed"] as? Bool ?? false
        var ownerFilter: String?
        if let o = string(args, "owner") {
            guard let name = resolvePerson(o) else { return unknownPersonError(o) }
            ownerFilter = name
        }
        let ownerFilterId = ownerFilter.flatMap { store.findPerson(named: $0)?.id }
        let qTokens = query.map(Self.tokens) ?? []

        var scored: [(Int, [String: Any])] = []
        for t in store.tasks {
            if !includeClosed && !t.status.isOpen { continue }
            if ownerFilter != nil && !t.isOwned(by: ownerFilterId) { continue }
            var score = 1
            if !qTokens.isEmpty {
                let text = Self.tokens(t.title + " " + t.details + " " + t.key)
                score = qTokens.intersection(text).count
                if t.key == query?.uppercased() { score += 10 }
                if score == 0 { continue }
            }
            scored.append((score, dict(t, full: false)))
        }
        for c in changes {
            guard case let .createTask(k, d) = c.kind else { continue }
            if let ownerFilter, !d.owners.contains(where: { $0.name == ownerFilter }) { continue }
            var score = 1
            if !qTokens.isEmpty {
                score = qTokens.intersection(Self.tokens(d.title + " " + d.details)).count
                if score == 0 { continue }
            }
            scored.append((score, dict(tempKey: k, d)))
        }
        let results = scored.sorted { $0.0 > $1.0 }.prefix(40).map(\.1)
        trace(.init(symbol: "magnifyingglass", text: "Searched “\(query ?? "all open")”\(ownerFilter.map { " for \($0)" } ?? "") → \(results.count) result\(results.count == 1 ? "" : "s")"))
        return ["count": results.count, "tasks": Array(results)]
    }

    private func getTask(_ args: [String: Any]) -> [String: Any] {
        guard let ref = resolveRef(string(args, "task_key")) else {
            return ["error": "No task with key '\(string(args, "task_key") ?? "")'. Use search_tasks to find the right key."]
        }
        switch ref {
        case .existing(let id):
            guard let t = store.task(id) else { return ["error": "Task not found."] }
            trace(.init(symbol: "doc.text.magnifyingglass", text: "Read \(t.key) “\(t.title)”"))
            return dict(t, full: true)
        case .new(let k):
            return draft(k).map { dict(tempKey: k, $0) } ?? ["error": "Task not found."]
        }
    }

    private func similarOpenTasks(to title: String) -> [String] {
        let a = Self.tokens(title)
        guard !a.isEmpty else { return [] }
        func similar(_ other: String) -> Bool {
            let b = Self.tokens(other)
            let inter = Double(a.intersection(b).count)
            return inter / Double(max(1, min(a.count, b.count))) >= 0.6
        }
        var out = store.tasks.filter { $0.status.isOpen && similar($0.title) }.map { "\($0.key): \($0.title) (\(store.ownerName($0)))" }
        for c in changes {
            if case let .createTask(k, d) = c.kind, similar(d.title) {
                out.append("\(k): \(d.title) (\(d.owners.map(\.name).joined(separator: ", ")))")
            }
        }
        return out
    }

    private func parseStatus(_ args: [String: Any]) -> (value: TaskStatus?, error: String?) {
        guard let s = string(args, "status") else { return (nil, nil) }
        guard let v = TaskStatus(rawValue: s.lowercased()) else {
            return (nil, "Invalid status '\(s)'. Use one of: \(TaskStatus.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return (v, nil)
    }

    private func parseEstimate(_ args: [String: Any]) -> (value: Int?, error: String?) {
        guard let raw = args["estimate_minutes"] else { return (nil, nil) }
        var m: Int?
        if let n = raw as? NSNumber { m = Int(n.doubleValue.rounded()) }
        else if let str = raw as? String { m = Int(str.filter(\.isNumber)) }
        guard let v = m, (1...2400).contains(v) else { return (nil, "estimate_minutes must be a whole number of minutes between 1 and 2400.") }
        return (max(5, v), nil)
    }

    private func parsePriority(_ args: [String: Any]) -> (value: Priority?, error: String?) {
        guard let s = string(args, "priority") else { return (nil, nil) }
        guard let v = Priority(rawValue: s.lowercased()) else {
            return (nil, "Invalid priority '\(s)'. Use one of: \(Priority.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return (v, nil)
    }

    private func createTask(_ args: [String: Any]) -> [String: Any] {
        guard let title = string(args, "title") else { return ["error": "title is required."] }
        var ownerArgs = args
        if ownerArgs["owners"] == nil, let single = string(args, "owner") { ownerArgs["owners"] = single }
        let po = parseOwners(ownerArgs)
        if let e = po.error { return e }
        guard let owners = po.owners, !owners.isEmpty else { return ["error": "owners is required (at least one person)."] }
        var due: Date?
        if let d = string(args, "due_date") {
            guard let parsed = DateFormat.ymd.date(from: d) else { return ["error": "due_date must be YYYY-MM-DD."] }
            due = parsed
        }
        let ps = parseStatus(args)
        if let e = ps.error { return ["error": e] }
        let pp = parsePriority(args)
        if let e = pp.error { return ["error": e] }
        let pe = parseEstimate(args)
        if let e = pe.error { return ["error": e] }

        let similar = similarOpenTasks(to: title)
        if !similar.isEmpty && (args["confirmed_not_duplicate"] as? Bool) != true {
            return [
                "error": "Possible duplicate. Similar tasks already exist; update one of them instead, or call create_task again with confirmed_not_duplicate=true if this is genuinely different work.",
                "similar_tasks": similar,
            ]
        }

        newCounter += 1
        let key = "NEW-\(newCounter)"
        let draft = TaskDraft(
            title: title, details: string(args, "details") ?? "", owners: owners,
            status: ps.value ?? .todo, priority: pp.value ?? .medium, due: due, estimateMinutes: pe.value,
            estimateReason: string(args, "estimate_reason") ?? ""
        )
        changes.append(ProposedChange(kind: .createTask(tempKey: key, draft: draft), evidence: string(args, "evidence") ?? ""))
        trace(.init(symbol: "plus.circle", text: "Proposed \(key) “\(title)” → \(owners.map(\.label).joined(separator: ", "))"))
        return ["created": key]
    }

    private func updateTask(_ args: [String: Any]) -> [String: Any] {
        guard let ref = resolveRef(string(args, "task_key")) else {
            return ["error": "No task with key '\(string(args, "task_key") ?? "")'. Use search_tasks to find the right key."]
        }
        var patch = TaskPatch()
        patch.title = string(args, "title")
        patch.details = string(args, "details")
        patch.note = string(args, "note")
        var ownerArgs = args
        if ownerArgs["owners"] == nil, let single = string(args, "owner") { ownerArgs["owners"] = single }
        let po = parseOwners(ownerArgs)
        if let e = po.error { return e }
        patch.owners = po.owners
        let ps = parseStatus(args)
        if let e = ps.error { return ["error": e] }
        patch.status = ps.value
        let pp = parsePriority(args)
        if let e = pp.error { return ["error": e] }
        patch.priority = pp.value
        if let d = string(args, "due_date") {
            if d.lowercased() == "none" { patch.clearDue = true }
            else if let parsed = DateFormat.ymd.date(from: d) { patch.due = parsed }
            else { return ["error": "due_date must be YYYY-MM-DD or 'none'."] }
        }
        let pe = parseEstimate(args)
        if let e = pe.error { return ["error": e] }
        patch.estimateMinutes = pe.value
        if pe.value != nil { patch.estimateReason = string(args, "estimate_reason") ?? "" }
        guard !patch.isEmpty else { return ["error": "Nothing to update — pass at least one field to change."] }
        let evidence = string(args, "evidence") ?? ""

        switch ref {
        case .new(let k):
            // Amend the staged draft directly.
            guard let i = draftIndex(k), case .createTask(_, var d) = changes[i].kind else { return ["error": "Task not found."] }
            if let v = patch.title { d.title = v }
            if let v = patch.details { d.details = v }
            if let v = patch.owners { d.owners = v }
            if let v = patch.status { d.status = v }
            if let v = patch.priority { d.priority = v }
            if patch.clearDue { d.due = nil } else if let v = patch.due { d.due = v }
            if let v = patch.estimateMinutes { d.estimateMinutes = v; d.estimateReason = patch.estimateReason }
            changes[i].kind = .createTask(tempKey: k, draft: d)
            trace(.init(symbol: "pencil", text: "Amended \(k)"))
            return ["updated": k]
        case .existing(let id):
            guard let t = store.task(id) else { return ["error": "Task not found."] }
            changes.append(ProposedChange(kind: .updateTask(taskId: id, patch: patch), evidence: evidence))
            trace(.init(symbol: "pencil", text: "Proposed update to \(t.key) “\(t.title)”"))
            return ["updated": t.key]
        }
    }

    private func dependency(_ args: [String: Any], add: Bool) -> [String: Any] {
        guard let blocked = resolveRef(string(args, "blocked_task_key")) else {
            return ["error": "Unknown blocked_task_key '\(string(args, "blocked_task_key") ?? "")'."]
        }
        guard let blocking = resolveRef(string(args, "blocking_task_key")) else {
            return ["error": "Unknown blocking_task_key '\(string(args, "blocking_task_key") ?? "")'."]
        }
        guard blocked != blocking else { return ["error": "A task can't block itself."] }

        var alreadyLinked = false
        if case let .existing(a) = blocked, case let .existing(b) = blocking, let t = store.task(a) {
            alreadyLinked = t.blockedBy.contains(b)
        }
        let staged = changes.contains {
            if case let .addDependency(x, y) = $0.kind { return x == blocked && y == blocking } else { return false }
        }
        let evidence = string(args, "evidence") ?? ""
        let a = keyFor(blocked), b = keyFor(blocking)

        if add {
            if alreadyLinked || staged { return ["ok": true, "note": "\(a) is already blocked by \(b)."] }
            changes.append(ProposedChange(kind: .addDependency(blocked: blocked, blocking: blocking), evidence: evidence))
            trace(.init(symbol: "link", text: "Proposed: \(a) blocked by \(b)"))
        } else {
            if staged {
                changes.removeAll { if case let .addDependency(x, y) = $0.kind { return x == blocked && y == blocking } else { return false } }
                return ["ok": true]
            }
            guard alreadyLinked else { return ["error": "\(a) is not blocked by \(b)."] }
            changes.append(ProposedChange(kind: .removeDependency(blocked: blocked, blocking: blocking), evidence: evidence))
            trace(.init(symbol: "link.badge.plus", text: "Proposed: unlink \(a) from \(b)"))
        }
        return ["ok": true]
    }

    private func addPerson(_ args: [String: Any]) -> [String: Any] {
        guard let name = string(args, "name") else { return ["error": "name is required."] }
        if let existing = store.findPerson(named: name) {
            return ["error": "Already known as '\(existing.name)'. Use that name."]
        }
        if pendingPeople.contains(where: { $0.lowercased() == name.lowercased() }) { return ["ok": true] }
        let aliases = (args["aliases"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        changes.append(ProposedChange(kind: .addPerson(name: name, aliases: aliases), evidence: string(args, "evidence") ?? ""))
        trace(.init(symbol: "person.badge.plus", text: "Proposed new person: \(name)"))
        return ["ok": true, "name": name]
    }

    // MARK: Review helpers

    /// When a proposal is unticked, anything that depends on it is unticked too.
    func setAccepted(_ id: UUID, _ value: Bool) {
        guard let i = changes.firstIndex(where: { $0.id == id }) else { return }
        changes[i].accepted = value
        guard !value, case let .createTask(k, _) = changes[i].kind else { return }
        for j in changes.indices {
            switch changes[j].kind {
            case let .addDependency(x, y), let .removeDependency(x, y):
                if x == .new(k) || y == .new(k) { changes[j].accepted = false }
            default: break
            }
        }
    }

    func describe(_ change: ProposedChange) -> (symbol: String, title: String, detail: String) {
        switch change.kind {
        case let .addPerson(name, aliases):
            return ("person.badge.plus", "Add person: \(name)", aliases.isEmpty ? "" : "Aliases: \(aliases.joined(separator: ", "))")
        case let .createTask(k, d):
            let ownerLabel = d.owners.count > 1 ? "Owners" : "Owner"
            var bits = ["\(ownerLabel): \(d.owners.map(\.label).joined(separator: ", "))", d.priority.label]
            if d.status != .todo { bits.append(d.status.label) }
            if let due = d.due { bits.append("Due \(DateFormat.friendly(due))") }
            if let m = d.estimateMinutes { bits.append("~\(TimeText.minutes(m))") }
            return ("plus.circle.fill", "\(k)  \(d.title)", bits.joined(separator: " · "))
        case let .updateTask(id, p):
            let t = store.task(id)
            var bits: [String] = []
            if let v = p.status { bits.append("Status → \(v.label)") }
            if let v = p.owners { bits.append("Owners → \(v.map(\.label).joined(separator: ", "))") }
            if let v = p.priority { bits.append("Priority → \(v.label)") }
            if p.clearDue { bits.append("Clear due date") } else if let v = p.due { bits.append("Due → \(DateFormat.friendly(v))") }
            if let m = p.estimateMinutes { bits.append("Time → ~\(TimeText.minutes(m))") }
            if let v = p.title { bits.append("Rename → “\(v)”") }
            if p.details != nil { bits.append("New details") }
            if let v = p.note { bits.append("Note: \(v)") }
            return ("pencil.circle.fill", "\(t?.key ?? "?")  \(t?.title ?? "Unknown task")", bits.joined(separator: " · "))
        case let .addDependency(a, b):
            return ("link", "\(label(a)) is blocked by \(label(b))", "")
        case let .removeDependency(a, b):
            return ("link.badge.plus", "\(label(a)) no longer blocked by \(label(b))", "")
        }
    }

    private func label(_ ref: TaskRef) -> String {
        switch ref {
        case .existing(let id):
            guard let t = store.task(id) else { return "?" }
            return "\(t.key) “\(t.title)” (\(store.ownerName(t)))"
        case .new(let k):
            guard let d = draft(k) else { return k }
            return "\(k) “\(d.title)” (\(d.owners.map(\.name).joined(separator: ", ")))"
        }
    }
}
