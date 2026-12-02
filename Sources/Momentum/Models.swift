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

    init(number: Int, title: String, ownerId: UUID? = nil) {
        self.number = number
        self.title = title
        if let ownerId { owners = [Ownership(personId: ownerId)] }
    }

    private enum CodingKeys: String, CodingKey {
        case id, number, title, details, owners, status, priority, dueDate, blockedBy, meetingIds, notes, createdAt, updatedAt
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
    }
}

struct StoreData: Codable {
    var people: [Person] = []
    var tasks: [TrackedTask] = []
    var meetings: [Meeting] = []
    var nextNumber = 1

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        people = try c.value(.people, [])
        tasks = try c.value(.tasks, [])
        meetings = try c.value(.meetings, [])
        nextNumber = try c.value(.nextNumber, 1)
    }
}

/// An image attached to meeting notes, already downscaled and JPEG-encoded.
struct ImageAttachment: Identifiable {
    let id = UUID()
    let name: String
    let jpeg: Data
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
