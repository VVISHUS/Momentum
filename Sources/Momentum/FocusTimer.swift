import AppKit
import SwiftUI
import UserNotifications

/// One countdown timer for the task you're working on. It counts down from the task's suggested time,
/// survives app restarts, and logs the focused time on the task when it finishes or is stopped.
@MainActor
final class FocusTimer: ObservableObject {
    struct Session: Codable, Equatable {
        var taskId: UUID
        /// Full length of the countdown in seconds (grows with "+5 min").
        var total: TimeInterval
        /// When the countdown hits zero; nil while paused.
        var endDate: Date?
        /// Seconds left at the moment it was paused.
        var pausedRemaining: TimeInterval?
    }

    @Published private(set) var session: Session? { didSet { persist() } }
    @Published private(set) var now = Date()
    /// Set when a countdown finishes, so the UI can offer "Mark done".
    @Published var finished: (taskId: UUID, seconds: TimeInterval)?

    private let store: Store
    private var ticker: Timer?
    private static let defaultsKey = "focusTimerSession"

    init(store: Store) {
        self.store = store
        if let raw = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(Session.self, from: raw) {
            session = saved
            startTicking()
            tick()
        }
    }

    // MARK: State

    var isRunning: Bool { session?.endDate != nil }
    var isPaused: Bool { session != nil && session?.endDate == nil }
    func isActive(_ taskId: UUID) -> Bool { session?.taskId == taskId }

    var remaining: TimeInterval {
        guard let s = session else { return 0 }
        if let end = s.endDate { return max(0, end.timeIntervalSince(now)) }
        return s.pausedRemaining ?? 0
    }

    var elapsed: TimeInterval { max(0, (session?.total ?? 0) - remaining) }
    var progress: Double {
        guard let total = session?.total, total > 0 else { return 0 }
        return min(1, elapsed / total)
    }

    // MARK: Controls

    func start(taskId: UUID, minutes: Int) {
        if session != nil { stop() } // log whatever ran on the previous task
        let total = TimeInterval(max(1, minutes) * 60)
        now = Date()
        session = Session(taskId: taskId, total: total, endDate: now.addingTimeInterval(total))
        finished = nil
        if let b = store.binding(for: taskId), b.wrappedValue.status == .todo { b.wrappedValue.status = .inProgress }
        requestNotificationPermission()
        startTicking()
    }

    func pause() {
        now = Date()
        guard var s = session, s.endDate != nil else { return }
        s.pausedRemaining = remaining
        s.endDate = nil
        session = s
    }

    func resume() {
        guard var s = session, s.endDate == nil else { return }
        now = Date()
        s.endDate = now.addingTimeInterval(s.pausedRemaining ?? 0)
        s.pausedRemaining = nil
        session = s
    }

    func add(minutes: Int) {
        now = Date()
        guard var s = session else { return }
        let extra = TimeInterval(minutes * 60)
        s.total += extra
        if let end = s.endDate { s.endDate = end.addingTimeInterval(extra) }
        else { s.pausedRemaining = (s.pausedRemaining ?? 0) + extra }
        session = s
    }

    /// Stops early and logs the time spent so far.
    func stop() {
        now = Date()
        guard let s = session else { return }
        let spent = elapsed
        session = nil
        stopTicking()
        store.logTime(spent, to: s.taskId, finished: false)
    }

    // MARK: Ticking

    private func startTicking() {
        guard ticker == nil else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        now = Date()
        guard let s = session else { stopTicking(); return }
        // The task was deleted while the timer ran: drop the timer without logging.
        if store.task(s.taskId) == nil {
            session = nil
            stopTicking()
            return
        }
        if s.endDate != nil && remaining <= 0 { complete(s) }
    }

    private func complete(_ s: Session) {
        session = nil
        stopTicking()
        store.logTime(s.total, to: s.taskId, finished: true)
        finished = (s.taskId, s.total)
        let title = store.task(s.taskId).map { "\($0.key) · \($0.title)" } ?? "Task"
        notify(title: "Time's up", body: "\(TimeText.spent(s.total)) on \(title)")
        NSSound(named: "Glass")?.play()
        NSApp?.requestUserAttention(.criticalRequest)
    }

    private func persist() {
        if let s = session, let raw = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(raw, forKey: Self.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        }
    }

    // MARK: Notifications

    private func requestNotificationPermission() {
        guard Bundle.main.bundleIdentifier != nil else { return } // not available when run outside the .app
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

// MARK: - Suggested time from Gemini

enum TimeEstimator {
    /// Asks Gemini for a focused-work estimate for one task: minutes, a one-line reason and any thought summary.
    static func suggest(for task: TrackedTask, owners: String) async throws -> EstimateInfo {
        try await suggest(for: task, owners: owners, client: try await client())
    }

    private static func client() async throws -> GeminiClient {
        guard let key = Keychain.load(), !key.isEmpty else {
            throw GeminiError(message: "Add your Gemini API key in Settings (⌘,) first.")
        }
        var model = UserDefaults.standard.string(forKey: "geminiModel") ?? ""
        if model.isEmpty {
            guard let pick = GeminiClient.pickDefault(from: try await GeminiClient.listModels(apiKey: key)) else {
                throw GeminiError(message: "No Gemini model available. Choose one in Settings.")
            }
            model = pick
        }
        return GeminiClient(apiKey: key, model: model)
    }

    static func suggest(for task: TrackedTask, owners: String, client: GeminiClient) async throws -> EstimateInfo {
        let prompt = """
        Estimate the focused, hands-on working time needed to complete this task (not calendar time). \
        Reply as JSON: {"minutes": <integer 5-2400>, "reason": "<one short sentence>"}.

        Task: \(task.title)
        Owners: \(owners)
        Details: \(task.details.isEmpty ? "(none)" : task.details)
        """
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "generationConfig": ["responseMimeType": "application/json", "thinkingConfig": ["includeThoughts": true]],
        ]
        let resp = try await client.generateContent(body, feature: .timeEstimate)
        let parts = ((resp["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let n = (obj["minutes"] as? NSNumber)?.intValue, n > 0 else {
            throw GeminiError(message: "Gemini didn't return an estimate. Try again or set the time yourself.")
        }
        return EstimateInfo(minutes: min(2400, max(5, n)), reason: obj["reason"] as? String ?? "",
                            thoughts: GeminiClient.thoughts(in: resp), source: .estimateButton, model: client.model)
    }
}

// MARK: - Double-confirmed deletion

/// A destructive action that needs two confirmations: a dialog, then an "Are you sure?" alert.
struct DeletePrompt: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let button: String
    let confirmTitle: String
    let confirmMessage: String
    let confirmButton: String
    let action: () -> Void

    static func moveToDeleted(_ task: TrackedTask, perform: @escaping () -> Void) -> DeletePrompt {
        DeletePrompt(
            title: "Delete \(task.key) “\(task.title)”?",
            message: "The task moves to Recently Deleted, where you can restore it.",
            button: "Delete…",
            confirmTitle: "Are you sure?",
            confirmMessage: "\(task.key) will disappear from all lists and stop counting as a blocker.",
            confirmButton: "Yes, Delete",
            action: perform)
    }

    static func permanently(_ tasks: [TrackedTask], perform: @escaping () -> Void) -> DeletePrompt {
        let what = tasks.count == 1 ? "\(tasks[0].key) “\(tasks[0].title)”" : "\(tasks.count) tasks"
        return DeletePrompt(
            title: "Permanently delete \(what)?",
            message: "This can't be undone.",
            button: "Delete Permanently…",
            confirmTitle: "Delete forever?",
            confirmMessage: "\(what.prefix(1).uppercased() + what.dropFirst()) and \(tasks.count == 1 ? "its" : "their") history will be erased.",
            confirmButton: "Delete Forever",
            action: perform)
    }
}

private struct DoubleConfirmModifier: ViewModifier {
    @Binding var prompt: DeletePrompt?
    @State private var second: DeletePrompt?

    func body(content: Content) -> some View {
        content
            .confirmationDialog(prompt?.title ?? "", isPresented: Binding(
                get: { prompt != nil }, set: { if !$0 { prompt = nil } }
            ), presenting: prompt) { p in
                Button(p.button, role: .destructive) {
                    // Let the first dialog finish closing before showing the second.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { second = p }
                }
                Button("Cancel", role: .cancel) {}
            } message: { p in
                Text(p.message)
            }
            .alert(second?.confirmTitle ?? "", isPresented: Binding(
                get: { second != nil }, set: { if !$0 { second = nil } }
            ), presenting: second) { p in
                Button(p.confirmButton, role: .destructive) { p.action() }
                Button("Cancel", role: .cancel) {}
            } message: { p in
                Text(p.confirmMessage)
            }
    }
}

extension View {
    func doubleConfirm(_ prompt: Binding<DeletePrompt?>) -> some View {
        modifier(DoubleConfirmModifier(prompt: prompt))
    }
}

// MARK: - Timer banner (sidebar)

struct TimerBanner: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var timer: FocusTimer

    var body: some View {
        if let s = timer.session, let task = store.task(s.taskId) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: timer.isPaused ? "pause.circle.fill" : "timer")
                        .foregroundStyle(timer.isPaused ? Color.orange : Color.accentColor)
                    Text("\(task.key) · \(task.title)").lineLimit(1).font(.caption)
                }
                HStack {
                    Text(TimeText.clock(timer.remaining))
                        .font(.title2.monospacedDigit().weight(.semibold))
                    Spacer()
                    TimerControls(compact: true)
                }
                ProgressView(value: timer.progress)
            }
            .padding(10)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 12)
        }
    }
}

struct TimerControls: View {
    @EnvironmentObject private var timer: FocusTimer
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 4 : 8) {
            if timer.isPaused {
                Button { timer.resume() } label: { Label("Resume", systemImage: "play.fill") }
                    .help("Resume")
            } else {
                Button { timer.pause() } label: { Label("Pause", systemImage: "pause.fill") }
                    .help("Pause")
            }
            Button { timer.add(minutes: 5) } label: { Label("+5 min", systemImage: "goforward.5") }
                .help("Add 5 minutes")
            Button(role: .destructive) { timer.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                .help("Stop and log the time so far")
        }
        .labelStyle(compact ? AnyLabelStyle(.iconOnly) : AnyLabelStyle(.titleAndIcon))
        .buttonStyle(compact ? AnyButtonStyle(.borderless) : AnyButtonStyle(.bordered))
    }
}

struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView
    init<S: LabelStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

struct AnyButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: PrimitiveButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
