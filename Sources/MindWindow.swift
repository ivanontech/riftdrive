import Cocoa
import SwiftUI

/// Everything riftdrive keeps, in one place: to read, change and delete. Nothing here is sent anywhere.
@MainActor final class MindWindow {
    enum Tab: String, CaseIterable { case memories = "Remembered", routines = "Skills", tasks = "Conversations" }
    private let state: MindState
    private var window: NSWindow?
    init(mind: Mind, book: TaskBook) { state = MindState(mind, book) }
    func show(_ tab: Tab) {
        state.tab = tab; state.refresh()
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
            w.title = "riftdrive Memory"; w.isReleasedWhenClosed = false; w.isRestorable = false; w.contentMinSize = NSSize(width: 460, height: 360)
            w.contentView = NSHostingView(rootView: MindView(state: state)); w.center(); window = w
        }
        Front.show(window)
    }
}

@MainActor final class MindState: ObservableObject {
    @Published var tab = MindWindow.Tab.memories
    @Published var memories: [Memory] = []
    @Published var routines: [Routine] = []
    @Published var jobs: [Job] = []
    @Published var note = ""
    let mind: Mind, book: TaskBook
    init(_ m: Mind, _ b: TaskBook) { mind = m; book = b; m.onChange = { [weak self] in self?.refresh() }; b.onChange = { [weak self] in self?.later() } }
    private var due = false
    private func later() { guard !due else { return }; due = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in MainActor.assumeIsolated { self?.due = false; self?.refresh() } } }
    func refresh() { memories = mind.memories.sorted { $0.at > $1.at }; routines = mind.routines; jobs = book.jobs.sorted { ($0.notes.last?.at ?? $0.at) > ($1.notes.last?.at ?? $1.at) } }
    func export() {
        let p = NSSavePanel(); p.nameFieldStringValue = "riftdrive Memory.json"; p.message = "The file is readable text, not encrypted. Keep it somewhere private."
        guard p.runModal() == .OK, let u = p.url, let d = mind.export() else { return }
        do { try d.write(to: u, options: .atomic); try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path); tell("Exported \(memories.count) memories and \(routines.count) routines.") } catch { tell("It could not be saved there.") }
    }
    func bring() {
        let p = NSOpenPanel(); p.allowsMultipleSelection = false; p.canChooseDirectories = false; p.message = "Adds what is not there yet. Nothing is replaced."
        guard p.runModal() == .OK, let u = p.url, ((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max) <= 2_000_000, let d = try? Data(contentsOf: u) else { return }
        tell(mind.bring(d)); refresh()
    }
    func tell(_ why: String?) { note = why ?? "" }
}

private struct MindView: View {
    @ObservedObject var state: MindState
    @State private var asking = false
    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $state.tab) { ForEach(MindWindow.Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().padding(12)
            Form {
                switch state.tab {
                case .memories:
                    Section {
                        if state.memories.isEmpty { Text("Nothing yet. Say “remember that I prefer Safari”.").foregroundStyle(.secondary) }
                        ForEach(state.memories) { m in MemoryRow(memory: m, state: state) }
                    } footer: { Text("Kept encrypted on this Mac, and sent along with your requests to the assistant you use. To stop that, turn off Send Along With Requests under Memory in the menu, or turn off single ones here. Learned ones say which words of yours they came from.") }
                case .routines:
                    Section {
                        if state.routines.isEmpty { Text("Nothing yet. Do a task once, then say “save this as Morning Setup”.").foregroundStyle(.secondary) }
                        ForEach(state.routines) { r in RoutineRow(routine: r, state: state) }
                    } footer: { Text("One step on each line, in plain words. In Go, sending, buying and deleting run without a question, also in a skill. With Ask Before Each Step on, each step asks first.") }
                case .tasks:
                    Section {
                        if state.jobs.isEmpty { Text("No conversations yet.").foregroundStyle(.secondary) }
                        ForEach(state.jobs, id: \.id) { j in TaskRow(job: j, state: state) }
                    } footer: { Text("Kept encrypted on this Mac. Text seen on your screen is not kept. Passwords, keys and card numbers that riftdrive recognises are hidden in the saved copy.") }
                }
            }.formStyle(.grouped)
            HStack {
                Text(state.note).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if state.tab != .tasks { Button("Import…") { state.bring() }; Button("Export…") { state.export() }.disabled(state.memories.isEmpty && state.routines.isEmpty) }
                Button("Delete All…", role: .destructive) { asking = true }
            }.padding(12)
        }
        .confirmationDialog(state.tab == .tasks ? "Delete all conversations?" : "Delete all memories and routines?", isPresented: $asking) {
            Button("Delete All", role: .destructive) { state.tell(state.tab == .tasks ? state.book.clear() : state.mind.clear()); state.refresh() }
        }
    }
}
private struct MemoryRow: View {
    let memory: Memory, state: MindState
    @State private var text = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Toggle("", isOn: Binding(get: { memory.on }, set: { var m = memory; m.on = $0; state.tell(state.mind.edit(m)) })).labelsHidden().accessibilityLabel("Send along")
            VStack(alignment: .leading, spacing: 2) {
                TextField("", text: $text, axis: .vertical).labelsHidden().onSubmit(save)
                Text("\(memory.from), \(memory.at.formatted(date: .abbreviated, time: .shortened))" + (memory.why.map { ". You said: “\($0)”" } ?? "") + (memory.was.map { ". Before: “\($0)”" } ?? "")).font(.caption).foregroundStyle(.secondary)
            }
            if text != memory.text { Button("Save", action: save) }
            Button { state.tell(state.mind.forget(memory.id)) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel("Delete")
        }.onAppear { text = memory.text }.onChange(of: memory.text) { text = memory.text }
    }
    private func save() { var m = memory; m.text = text.trimmingCharacters(in: .whitespacesAndNewlines); state.tell(state.mind.edit(m)) }
}
private struct RoutineRow: View {
    let routine: Routine, state: MindState
    @State private var name = ""
    @State private var steps = ""
    private var lines: [String] { steps.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Name", text: $name).labelsHidden().fontWeight(.medium)
                if name != routine.name || lines != routine.steps { Button("Save") { var r = routine; r.name = name; r.steps = lines; state.tell(state.mind.edit(r)) } }
                Button { state.tell(state.mind.drop(routine.id)) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel("Delete")
            }
            TextField("Steps", text: $steps, axis: .vertical).labelsHidden().lineLimit(2...12)
            if routine.auto == true || routine.worked != nil { Text([routine.auto == true ? "Learned by riftdrive" : "", routine.better.map { "improved \($0) time\($0 == 1 ? "" : "s")" } ?? "", routine.when.map { "for: " + $0 } ?? "", (routine.worked ?? []).isEmpty ? "" : "worked before: " + routine.worked!.joined(separator: "; ")].filter { !$0.isEmpty }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary) }
        }.onAppear(perform: load).onChange(of: routine) { load() }
    }
    private func load() { name = routine.name; steps = routine.steps.joined(separator: "\n") }
}
private struct TaskRow: View {
    let job: Job, state: MindState
    var body: some View {
        DisclosureGroup {
            ForEach(Array(Bill.lines(job.spend ?? []).enumerated()), id: \.offset) { Text($0.element).font(.callout).foregroundStyle(.secondary) }
            ForEach(Array((job.todo ?? []).enumerated()), id: \.offset) { Label($0.element.text, systemImage: $0.element.done ? "checkmark.circle" : "circle").font(.callout) }
            ForEach(job.notes.suffix(200), id: \.id) { n in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) { Text(TaskBook.label(n, now: Date())).font(.caption).foregroundStyle(.secondary); Text(n.text).textSelection(.enabled) }
                    Spacer()
                    Button { state.book.deleteNote(n.id) } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel("Delete this line")
                }
            }
            if job.notes.count > 200 { Text("Showing the newest 200 of \(job.notes.count) lines.").font(.caption).foregroundStyle(.secondary) }
        } label: {
            HStack { Text(job.title).lineLimit(1); Spacer(); Text(word).foregroundStyle(.secondary); Button { state.book.delete(job.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel("Delete conversation") }
        }
    }
    private var word: String { switch job.state { case .active: "Running"; case .waiting: "Waiting for you"; case .done: "Done"; case .stopped: "Not finished"; case .unsure: "Not sure" } }
}
