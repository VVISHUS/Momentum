import AppKit
import SwiftUI

/// What to open the email composer for.
struct EmailRequest: Identifiable {
    let id = UUID()
    let personId: UUID
    /// Tasks to pre-select. Empty means all of the person's open tasks.
    var taskIds: [UUID] = []
}

/// Drafts an email with a person's tasks. Nothing is sent automatically: the draft opens in the
/// user's mail app (or is copied) and the user sends it themselves.
struct EmailComposerView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    let request: EmailRequest

    @State private var email = ""
    @State private var subject = ""
    @State private var message = ""
    @State private var selected: Set<UUID> = []
    @State private var includeBlockers = true
    @State private var includeDetails = true
    @State private var feedback: String?

    private var person: Person? { store.person(request.personId) }

    /// The person's open tasks plus any pre-selected closed ones.
    private var tasks: [TrackedTask] {
        var list = store.openTasks(of: request.personId)
        for id in request.taskIds where !list.contains(where: { $0.id == id }) {
            if let t = store.task(id) { list.append(t) }
        }
        return list
    }

    private var emailIsValid: Bool {
        email.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "envelope").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Email tasks to \(person?.name ?? "…")").font(.headline)
                    Text("Opens a draft in your mail app. Nothing is sent until you press Send there.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding()
            Divider()

            HSplitView {
                Form {
                    Section {
                        TextField("To", text: $email, prompt: Text("name@example.com"))
                        if !email.isEmpty && !emailIsValid {
                            Text("That doesn't look like an email address.").font(.caption).foregroundStyle(.orange)
                        } else if let saved = person?.email, !saved.isEmpty, saved == email {
                            Text("Saved address").font(.caption).foregroundStyle(.secondary)
                        }
                        TextField("Subject", text: $subject)
                        TextField("Personal note (optional)", text: $message, axis: .vertical)
                            .lineLimit(2...5)
                    }
                    Section {
                        Toggle("Include details & responsibilities", isOn: $includeDetails)
                        Toggle("Include blockers", isOn: $includeBlockers)
                    }
                    Section("Tasks (\(selected.count) of \(tasks.count))") {
                        if tasks.isEmpty {
                            Text("\(person?.name ?? "This person") has no open tasks.").foregroundStyle(.secondary)
                        }
                        ForEach(tasks) { t in
                            Toggle(isOn: Binding(
                                get: { selected.contains(t.id) },
                                set: { if $0 { selected.insert(t.id) } else { selected.remove(t.id) } }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(t.key) · \(t.title)").lineLimit(2)
                                    if let due = t.dueDate {
                                        Text("Due \(DateFormat.friendly(due))").font(.caption)
                                            .foregroundStyle(t.isOverdue ? .red : .secondary)
                                    }
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
                .formStyle(.grouped)
                .frame(minWidth: 340, idealWidth: 380)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Preview").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView {
                        Text(emailBody(for: selectedTasks))
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                }
                .padding()
                .frame(minWidth: 340)
            }

            Divider()
            HStack {
                if let feedback {
                    Label(feedback, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Copy Text") { copy() }
                    .disabled(selected.isEmpty)
                Button("Open in Mail App") { openInMail() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty || !emailIsValid)
            }
            .padding()
        }
        .frame(width: 820, height: 620)
        .onAppear(perform: setup)
    }

    private var selectedTasks: [TrackedTask] { tasks.filter { selected.contains($0.id) } }

    private func setup() {
        email = person?.email ?? ""
        let sender = store.me?.name ?? ""
        subject = "Your action items\(sender.isEmpty ? "" : " from \(sender)") – \(Date().formatted(date: .abbreviated, time: .omitted))"
        selected = Set(request.taskIds.isEmpty ? tasks.map(\.id) : request.taskIds)
    }

    // MARK: Body

    private func emailBody(for tasks: [TrackedTask]) -> String {
        let firstName = person?.name.split(separator: " ").first.map(String.init) ?? "there"
        var lines: [String] = ["Hi \(firstName),", ""]
        let note = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { lines += [note, ""] }
        lines.append(tasks.count == 1 ? "Here's the task on your plate:" : "Here are the \(tasks.count) tasks on your plate:")
        lines.append("")

        for (i, t) in tasks.enumerated() {
            lines.append("\(i + 1). \(t.title)  [\(t.key)]")
            var meta: [String] = [t.status.label]
            if let due = t.dueDate { meta.append("Due \(due.formatted(date: .abbreviated, time: .omitted))\(t.isOverdue ? " (overdue)" : "")") }
            if t.priority.rank >= Priority.high.rank { meta.append("\(t.priority.label) priority") }
            lines.append("   " + meta.joined(separator: " · "))

            if includeDetails {
                if let mine = t.ownership(of: request.personId) {
                    var part: [String] = []
                    if let s = mine.share { part.append("\(s)% of the work") }
                    if !mine.responsibility.isEmpty { part.append(mine.responsibility) }
                    if !part.isEmpty { lines.append("   Your part: " + part.joined(separator: " – ")) }
                }
                let others = t.owners.filter { $0.personId != request.personId }.compactMap { o -> String? in
                    guard let p = store.person(o.personId) else { return nil }
                    var s = p.name
                    if let share = o.share { s += " \(share)%" }
                    if !o.responsibility.isEmpty { s += " (\(o.responsibility))" }
                    return s
                }
                if !others.isEmpty { lines.append("   Shared with: " + others.joined(separator: ", ")) }
                let details = t.details.trimmingCharacters(in: .whitespacesAndNewlines)
                if !details.isEmpty {
                    lines.append(contentsOf: details.split(separator: "\n", omittingEmptySubsequences: false).map { "   " + $0 })
                }
            }

            if includeBlockers {
                let blockers = store.openBlockers(of: t)
                if !blockers.isEmpty {
                    lines.append("   Waiting on: " + blockers.map { "\($0.title) (\(store.ownerName($0)))" }.joined(separator: "; "))
                }
                let dependents = store.openDependents(of: t)
                if !dependents.isEmpty {
                    lines.append("   Others waiting on this: " + dependents.map { "\(store.ownerName($0)) – \($0.title)" }.joined(separator: "; "))
                }
            }
            lines.append("")
        }

        lines.append("Thanks,")
        lines.append(store.me?.name ?? "")
        return lines.joined(separator: "\n")
    }

    // MARK: Actions

    private func copy() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(emailBody(for: selectedTasks), forType: .string)
        feedback = "Copied to clipboard"
    }

    private func openInMail() {
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = email.trimmingCharacters(in: .whitespaces)
        comps.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: emailBody(for: selectedTasks)),
        ]
        // URLComponents leaves "+" unescaped, which some mail clients read as a space.
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = comps.url, NSWorkspace.shared.open(url) else {
            feedback = nil
            copy()
            feedback = "No mail app responded — the email text was copied instead"
            return
        }
        store.recordEmailShare(personId: request.personId, email: comps.path, taskIds: Array(selected))
        dismiss()
    }
}
