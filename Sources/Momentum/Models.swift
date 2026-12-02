import Foundation

enum TaskStatus: String, Codable, CaseIterable, Identifiable {
    case todo
    case inProgress = "in_progress"
    case done
    case cancelled

    var id: String { rawValue }

    var label: String {
        switch self {
        case .todo: return "To do"
        case .inProgress: return "In progress"
        case .done: return "Done"
        case .cancelled: return "Cancelled"
        }
    }

    var symbol: String {
        switch self {
        case .todo: return "circle"
        case .inProgress: return "circle.lefthalf.filled"
        case .done: return "checkmark.circle.fill"
        case .cancelled: return "xmark.circle"
        }
    }

    var isOpen: Bool { self == .todo || self == .inProgress }
}

enum Priority: String, Codable, CaseIterable, Identifiable {
    case low, medium, high, urgent

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    var rank: Int {
        switch self {
        case .urgent: return 3
        case .high: return 2
        case .medium: return 1
        case .low: return 0
        }
    }
}

/// Lets every model type decode older files that lack newer fields.
extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, _ fallback: @autoclosure () -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback()
    }
}

struct Person: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var aliases: [String] = []
    var isMe = false
    /// Saved the first time tasks are emailed to this person.
    var email: String = ""

    init(name: String, aliases: [String] = [], isMe: Bool = false) {
        self.name = name
        self.aliases = aliases
        self.isMe = isMe
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, UUID())
        name = try c.value(.name, "Unnamed")
        aliases = try c.value(.aliases, [])
        isMe = try c.value(.isMe, false)
        email = try c.value(.email, "")
    }

    /// All lowercase strings this person can be referred to by.
    var matchKeys: [String] {
        var keys = [name] + aliases
        if let first = name.split(separator: " ").first { keys.append(String(first)) }
        return keys.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// One owner's stake in a task.
struct Ownership: Codable, Identifiable, Hashable {
    var id = UUID()
    var personId: UUID
    /// Share of the work in percent (0–100), if known.
    var share: Int?
    /// What this person is responsible for within the task.
    var responsibility: String = ""

    init(personId: UUID, share: Int? = nil, responsibility: String = "") {
        self.personId = personId
        self.share = share
        self.responsibility = responsibility
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, UUID())
        personId = try c.decode(UUID.self, forKey: .personId)
        share = try c.decodeIfPresent(Int.self, forKey: .share)
        responsibility = try c.value(.responsibility, "")
    }
}

struct TaskNote: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var text: String
}

struct TrackedTask: Codable, Identifiable, Hashable {
    var id = UUID()
    var number: Int
    var title: String
    var details: String = ""
    /// First owner is the primary owner.
    var owners: [Ownership] = []
    var status: TaskStatus = .todo
    var priority: Priority = .medium
    var dueDate: Date?
    /// Tasks that must be finished before this one can move.
    var blockedBy: [UUID] = []
    var meetingIds: [UUID] = []
    var notes: [TaskNote] = []
    var createdAt = Date()
    var updatedAt = Date()
    /// Suggested focused-work time in minutes; the timer counts down from this.
    var estimateMinutes: Int?
    /// Why Gemini suggested that time (kept even if you change the minutes later).
    var estimateInfo: EstimateInfo?
    /// Total time logged with the timer, in seconds.
    var timeSpent: TimeInterval = 0
    /// Set while the task sits in Recently Deleted.
    var deletedAt: Date?

    init(number: Int, title: String, ownerId: UUID? = nil) {
        self.number = number
        self.title = title
        if let ownerId { owners = [Ownership(personId: ownerId)] }
    }

    private enum CodingKeys: String, CodingKey {
        case id, number, title, details, owners, status, priority, dueDate, blockedBy, meetingIds, notes, createdAt, updatedAt
        case estimateMinutes, estimateInfo, timeSpent, deletedAt
    }
    private enum LegacyKeys: String, CodingKey { case ownerId }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, UUID())
        number = try c.decode(Int.self, forKey: .number)
        title = try c.value(.title, "")
        details = try c.value(.details, "")
        status = try c.value(.status, .todo)
        priority = try c.value(.priority, .medium)
        dueDate = try c.decodeIfPresent(Date.self, forKey: .dueDate)
        blockedBy = try c.value(.blockedBy, [])
        meetingIds = try c.value(.meetingIds, [])
        notes = try c.value(.notes, [])
        createdAt = try c.value(.createdAt, Date())
        updatedAt = try c.value(.updatedAt, Date())
        estimateMinutes = try c.decodeIfPresent(Int.self, forKey: .estimateMinutes)
        estimateInfo = try? c.decodeIfPresent(EstimateInfo.self, forKey: .estimateInfo)
        timeSpent = try c.value(.timeSpent, 0)
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        if let owners = try c.decodeIfPresent([Ownership].self, forKey: .owners) {
            self.owners = owners
        } else {
            // V1 files stored a single ownerId.
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            owners = (try legacy.decodeIfPresent(UUID.self, forKey: .ownerId)).map { [Ownership(personId: $0)] } ?? []
        }
    }

    var key: String { "T-\(number)" }
    var ownerIds: [UUID] { owners.map(\.personId) }
    func isOwned(by personId: UUID?) -> Bool { personId != nil && ownerIds.contains(personId!) }
    func ownership(of personId: UUID) -> Ownership? { owners.first { $0.personId == personId } }

    var isOverdue: Bool {
        guard let due = dueDate, status.isOpen else { return false }
        return due < Calendar.current.startOfDay(for: Date())
    }
}

/// A time estimate from Gemini, with its explanation.
struct EstimateInfo: Codable, Hashable {
    enum Source: String, Codable {
        case meetingAgent = "meeting_agent"   // set while processing meeting notes
        case estimateButton = "estimate_button" // ✨ in the task, or "Estimate with Gemini" in Plan My Day
    }
    var minutes: Int
    /// Gemini's one-line justification.
    var reason: String
    /// Gemini's thought summary, when the model returns one (many Flash-Lite calls don't).
    var thoughts: String = ""
    var source: Source
    var model: String
    var date = Date()
    /// Meeting the estimate came from, for meetingAgent.
    var meetingTitle: String?
}

struct Meeting: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var date: Date
    var text: String
    var summary: String
    var changeCount: Int
    var processedAt = Date()
    /// Image file names inside the meeting's attachment folder.
    var attachments: [String] = []
    /// Gemini model used, number of generateContent calls in the run, and the model's thought summaries (if any).
    var model = ""
    var geminiCalls = 0
    var reasoning = ""

    init(title: String, date: Date, text: String, summary: String, changeCount: Int) {
        self.title = title
        self.date = date
        self.text = text
        self.summary = summary
        self.changeCount = changeCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, UUID())
        title = try c.value(.title, "Meeting")
        date = try c.value(.date, Date())
        text = try c.value(.text, "")
        summary = try c.value(.summary, "")
        changeCount = try c.value(.changeCount, 0)
        processedAt = try c.value(.processedAt, Date())
        attachments = try c.value(.attachments, [])
        model = try c.value(.model, "")
        geminiCalls = try c.value(.geminiCalls, 0)
        reasoning = try c.value(.reasoning, "")
    }
}

struct StoreData: Codable {
    var people: [Person] = []
    var tasks: [TrackedTask] = []
    var meetings: [Meeting] = []
    /// Tasks in Recently Deleted (restorable). Kept apart so every other view ignores them.
    var deletedTasks: [TrackedTask] = []
    /// Day plans, one per date (yyyy-MM-dd). Only the last couple of weeks are kept.
    var plans: [DayPlan] = []
    var nextNumber = 1

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        people = try c.value(.people, [])
        tasks = try c.value(.tasks, [])
        meetings = try c.value(.meetings, [])
        deletedTasks = try c.value(.deletedTasks, [])
        plans = (try? c.value(.plans, [DayPlan]())) ?? []
        nextNumber = try c.value(.nextNumber, 1)
    }
}

// MARK: - Day plan

/// A meeting (or any fixed busy time) the user adds to a day. Times are minutes after midnight.
struct PlanMeeting: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var start: Int
    var end: Int
}

/// One person to check on, with the tasks and why.
struct FollowUp: Codable, Hashable {
    struct Item: Codable, Hashable {
        var taskId: UUID
        var reason: String
    }
    var personId: UUID
    var items: [Item]
}

enum PlanBlockKind: String, Codable {
    case task, followUp, lunch, meeting, free
}

struct PlanBlock: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: PlanBlockKind
    /// Minutes after midnight.
    var start: Int
    var end: Int
    var title = ""
    var taskId: UUID?
    var meetingId: UUID?
    /// "Part 1 of 2" when a task is split around meetings or lunch.
    var part: Int?
    var parts: Int?
    /// Planned on an earlier day but not finished.
    var carriedOver = false
    var followUps: [FollowUp] = []

    var minutes: Int { end - start }
}

struct DayPlan: Codable, Identifiable {
    /// yyyy-MM-dd
    var id: String
    var dayStart = 600
    var dayEnd = 1080
    var lunchStart = 840
    var lunchEnd = 900
    var meetings: [PlanMeeting] = []
    var blocks: [PlanBlock] = []
    /// Tasks that didn't (fully) fit in the day.
    var overflow: [UUID] = []
    /// Task order chosen with the up/down buttons; wins over the automatic order.
    var manualOrder: [UUID] = []
    /// Tasks taken out of this day's plan.
    var skipped: [UUID] = []
    /// Minutes already worked per task today, credited when a re-plan cuts a running block.
    var credited: [UUID: Int] = [:]
    var plannedAt = Date()

    var date: Date { DateFormat.ymd.date(from: id) ?? Calendar.current.startOfDay(for: Date()) }

    /// "10:00 AM" for minutes after midnight on this plan's date.
    func clock(_ minutes: Int) -> String {
        Calendar.current.date(byAdding: .minute, value: minutes, to: date)!.formatted(date: .omitted, time: .shortened)
    }
}

/// An image attached to meeting notes, already downscaled and JPEG-encoded.
struct ImageAttachment: Identifiable {
    let id = UUID()
    let name: String
    let jpeg: Data
}

enum TimeText {
    /// "45m", "1h 30m", "2h".
    static func minutes(_ m: Int) -> String {
        let h = m / 60, r = m % 60
        if h == 0 { return "\(r)m" }
        return r == 0 ? "\(h)h" : "\(h)h \(r)m"
    }

    /// Rounded down to minutes; under a minute shows "<1m".
    static func spent(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "<1m" : minutes(Int(seconds / 60))
    }

    /// Countdown clock, e.g. "24:59" or "1:04:59".
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }
}

enum DateFormat {
    static let ymd: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let weekdayYmd: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "EEEE, yyyy-MM-dd"
        return f
    }()

    static func friendly(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInTomorrow(date) { return "Tomorrow" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}
