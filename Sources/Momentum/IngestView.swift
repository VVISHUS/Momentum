import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ImageLoader {
    /// Longest side sent to Gemini. Big enough for whiteboards and screenshots, small enough to keep requests light.
    static let maxPixels: CGFloat = 2000

    static func attachment(from image: NSImage, name: String) -> ImageAttachment? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let scale = min(1, maxPixels / max(w, h))
        let size = NSSize(width: (w * scale).rounded(), height: (h * scale).rounded())

        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill() // flatten transparency (JPEG has no alpha)
        NSRect(origin: .zero, size: size).fill()
        NSGraphicsContext.current?.imageInterpolation = .high
        NSGraphicsContext.current?.cgContext.draw(cg, in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return nil }
        return ImageAttachment(name: name, jpeg: jpeg)
    }

    static func attachment(from url: URL) -> ImageAttachment? {
        guard let img = NSImage(contentsOf: url) else { return nil }
        return attachment(from: img, name: url.lastPathComponent)
    }
}

struct IngestView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var agent = MeetingAgent()

    @AppStorage("geminiModel") private var model = ""
    @State private var title = ""
    @State private var date = Date()
    @State private var text = ""
    @State private var images: [ImageAttachment] = []
    @State private var showImporter = false
    @State private var dropTargeted = false
    @State private var importNote: String?

    private var canRun: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                switch agent.phase {
                case .idle: input
                case .failed(let message): input.safeAreaInset(edge: .top) { banner(message) }
                case .running: progress
                case .review: review
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 880, height: 720)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: Self.importTypes, allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            importFiles(urls)
        }
    }

    private static let textTypes: [UTType] = [.plainText, .text, .utf8PlainText]
        + ["md", "markdown", "vtt", "srt", "json"].compactMap { UTType(filenameExtension: $0) }
    private static let importTypes: [UTType] = textTypes + [.image]

    // MARK: Sections

    private var header: some View {
        HStack {
            Image(systemName: "wand.and.stars").font(.title2).foregroundStyle(.tint)
            VStack(alignment: .leading) {
                Text("Process Meeting Notes").font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding()
    }

    private var subtitle: String {
        switch agent.phase {
        case .idle, .failed: return "Paste MOM, a Whisperflow summary or a transcript, add photos/screenshots — or type an instruction like “mark T-4 done”."
        case .running: return "The agent is reading your notes and checking the tracker…"
        case .review: return "Review the proposed changes. Nothing is saved until you apply."
        }
    }

    private var input: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Meeting title (e.g. Weekly ASR sync)", text: $title)
                    .textFieldStyle(.roundedBorder)
                DatePicker("", selection: $date, displayedComponents: .date)
                    .labelsHidden()
                    .frame(width: 130)
                Button("Import Files…") { showImporter = true }
                    .help("Text files (.txt, .md, .vtt, .srt) or images")
                Button {
                    pasteImages()
                } label: {
                    Label("Paste Image", systemImage: "photo.badge.plus")
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .help("Paste an image from the clipboard (⇧⌘V)")
            }
            TextEditor(text: $text)
                .font(.system(.body, design: .default))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Paste notes or transcript here…")
                            .foregroundStyle(.tertiary)
                            .padding(14)
                            .allowsHitTesting(false)
                    }
                }
            imageStrip
            if let importNote {
                Text(importNote).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding()
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(Label("Drop images or text files", systemImage: "square.and.arrow.down").font(.title3))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted, perform: handleDrop)
    }

    @ViewBuilder
    private var imageStrip: some View {
        if images.isEmpty {
            HStack {
                Image(systemName: "photo.on.rectangle.angled").foregroundStyle(.secondary)
                Text("Drop whiteboard photos or screenshots here, or use Paste Image (⇧⌘V)")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, style: StrokeStyle(lineWidth: 1, dash: [5])))
            .contentShape(Rectangle())
            .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted, perform: handleDrop)
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(images) { img in
                        ZStack(alignment: .topTrailing) {
                            if let ns = NSImage(data: img.jpeg) {
                                Image(nsImage: ns)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 110, height: 80)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                                    .help(img.name)
                            }
                            Button {
                                images.removeAll { $0.id == img.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                            .padding(4)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 88)
            Text("\(images.count) image\(images.count == 1 ? "" : "s") will be sent with the notes and saved with the meeting.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProgressView().controlSize(.small)
                Text("Step \(agent.step) · \(agent.changes.count) change\(agent.changes.count == 1 ? "" : "s") proposed so far")
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top])
            traceList
        }
    }

    private var traceList: some View {
        ScrollViewReader { proxy in
            List(agent.log) { line in
                Label {
                    Text(line.text).textSelection(.enabled)
                } icon: {
                    Image(systemName: line.symbol)
                        .foregroundStyle(line.isError ? Color.orange : Color.accentColor)
                }
                .font(.callout)
                .id(line.id)
            }
            .onChange(of: agent.log.count) {
                if let last = agent.log.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private var review: some View {
        List {
            if !agent.summary.isEmpty {
                Section("Summary") {
                    Text(agent.summary).textSelection(.enabled)
                }
            }
            if agent.changes.isEmpty {
                Section {
                    Text("The agent found nothing to change.").foregroundStyle(.secondary)
                }
            }
            changeSection("New people") { if case .addPerson = $0 { return true } else { return false } }
            changeSection("New tasks") { if case .createTask = $0 { return true } else { return false } }
            changeSection("Updates") { if case .updateTask = $0 { return true } else { return false } }
            changeSection("Dependencies") {
                switch $0 {
                case .addDependency, .removeDependency: return true
                default: return false
                }
            }
            Section {
                DisclosureGroup("Agent trace (\(agent.log.count) steps)") {
                    ForEach(agent.log) { line in
                        Label(line.text, systemImage: line.symbol)
                            .font(.caption)
                            .foregroundStyle(line.isError ? .orange : .secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func changeSection(_ title: String, _ match: (ProposedChange.Kind) -> Bool) -> some View {
        let items = agent.changes.filter { match($0.kind) }
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { change in
                    let d = agent.describe(change)
                    Toggle(isOn: Binding(
                        get: { agent.changes.first { $0.id == change.id }?.accepted ?? false },
                        set: { agent.setAccepted(change.id, $0) }
                    )) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: d.symbol).foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(d.title).fontWeight(.medium)
                                if !d.detail.isEmpty {
                                    Text(d.detail).font(.callout).foregroundStyle(.secondary)
                                }
                                if !change.evidence.isEmpty {
                                    Text("“\(change.evidence)”").font(.caption).italic().foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .opacity(change.accepted ? 1 : 0.45)
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func banner(_ message: String) -> some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).textSelection(.enabled)
            Spacer()
            if message.contains("API key") || message.contains("model") {
                SettingsLink { Text("Open Settings") }
            }
        }
        .font(.callout)
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .padding([.horizontal, .top])
    }

    private var footer: some View {
        HStack {
            switch agent.phase {
            case .idle, .failed:
                Text("Model: \(model.isEmpty ? "auto" : model)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Run Agent") { Task { await runAgent() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canRun)
            case .running:
                Spacer()
                Button("Stop") { agent.cancel() }.keyboardShortcut(.cancelAction)
            case .review:
                Button("Back to Notes") { agent.phase = .idle }
                Spacer()
                Button("Discard") { dismiss() }.keyboardShortcut(.cancelAction)
                let count = agent.changes.filter(\.accepted).count
                Button(count == 0 ? "Save Meeting Only" : "Apply \(count) Change\(count == 1 ? "" : "s")") {
                    store.apply(agent.changes.filter(\.accepted),
                                meetingTitle: title.isEmpty ? "Meeting \(DateFormat.ymd.string(from: date))" : title,
                                meetingDate: date, text: text, summary: agent.summary, images: images,
                                model: agent.model, geminiCalls: agent.geminiCalls, reasoning: agent.reasoning.joined(separator: "\n\n"))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
    }

    // MARK: Input handling

    private func importFiles(_ urls: [URL]) {
        var failed: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let type = UTType(filenameExtension: url.pathExtension)
            if type?.conforms(to: .image) == true {
                if let a = ImageLoader.attachment(from: url) { images.append(a) } else { failed.append(url.lastPathComponent) }
            } else if let s = try? String(contentsOf: url, encoding: .utf8) {
                text = text.isEmpty ? s : text + "\n\n" + s
                if title.isEmpty { title = url.deletingPathExtension().lastPathComponent }
            } else {
                failed.append(url.lastPathComponent)
            }
        }
        importNote = failed.isEmpty ? nil : "Couldn't read: \(failed.joined(separator: ", "))"
    }

    private func pasteImages() {
        let pb = NSPasteboard.general
        var added = 0
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let before = images.count
            importFiles(urls)
            added = images.count - before
        } else if let imgs = pb.readObjects(forClasses: [NSImage.self]) as? [NSImage] {
            for (i, img) in imgs.enumerated() {
                if let a = ImageLoader.attachment(from: img, name: "Pasted image \(images.count + i + 1)") {
                    images.append(a)
                    added += 1
                }
            }
        }
        importNote = added == 0 ? "No image found on the clipboard." : nil
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { importFiles([url]) }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                _ = provider.loadObject(ofClass: NSImage.self) { obj, _ in
                    guard let img = obj as? NSImage else { return }
                    DispatchQueue.main.async {
                        if let a = ImageLoader.attachment(from: img, name: "Dropped image \(images.count + 1)") { images.append(a) }
                    }
                }
            }
        }
        return true
    }

    // MARK: Actions

    private func runAgent() async {
        guard let key = Keychain.load(), !key.isEmpty else {
            agent.phase = .failed("Add your Gemini API key in Settings (⌘,) first.")
            return
        }
        var chosen = model
        if chosen.isEmpty {
            do {
                let models = try await GeminiClient.listModels(apiKey: key)
                guard let pick = GeminiClient.pickDefault(from: models) else {
                    agent.phase = .failed("No Gemini models available for this API key. Choose a model in Settings.")
                    return
                }
                chosen = pick
                model = pick
            } catch {
                agent.phase = .failed(error.localizedDescription)
                return
            }
        }
        agent.start(title: title, date: date, text: text, images: images, store: store,
                    client: GeminiClient(apiKey: key, model: chosen))
    }
}
