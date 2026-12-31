import AppKit
import HoursApp
import HoursCore
import SwiftUI

struct SourcesTabView: View {
    let environment: AppEnvironment

    var body: some View {
        if let model = environment.model {
            SourcesEditorView(model: model)
        } else {
            Text("Sources are not available.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct SourcesEditorView: View {
    let model: AppModel
    /// Tells the setup window about edits that are not saved yet.
    var unsaved: Binding<Bool> = .constant(false)

    @State private var off: [String] = []
    @State private var codeFolders: [String] = []
    @State private var transcripts: [TranscriptSource] = []
    @State private var timelines: [TimelineSource] = []
    @State private var documents: [DocumentSource] = []
    @State private var workdayDays: Set<Weekday> = Set(Weekday.workdays)
    @State private var workdayFrom = "08:00"
    @State private var workdayTo = "18:00"
    @State private var loaded = false
    @State private var saving = false
    @State private var testing = false
    @State private var problems: [String] = []
    @State private var warnings: [String] = []
    @State private var message: String?
    @State private var report: SourcesTestReport?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                builtInSection
                notesSection
                codeFoldersSection
                workdaySection
                saveSection
                if !problems.isEmpty { problemSection }
                if !warnings.isEmpty { warningSection }
                testSection
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            if !loaded {
                loadFromModel()
            }
        }
        // An import or a sync can change these while the screen is open; edits in progress stay.
        .onChange(of: savedDraft) { old, _ in
            if loaded, currentDraft() == old { loadFromModel() }
        }
        .onChange(of: loaded && currentDraft() != savedDraft) { _, new in unsaved.wrappedValue = new }
    }

    /// An editor can still ask for its item just after the item was removed.
    private func item<Item>(_ list: Binding<[Item]>, _ index: Int, empty: Item) -> Binding<Item> {
        Binding(
            get: { list.wrappedValue.indices.contains(index) ? list.wrappedValue[index] : empty },
            set: { if list.wrappedValue.indices.contains(index) { list.wrappedValue[index] = $0 } }
        )
    }

    private var builtInSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Built-in sources")
                .font(.headline)
            Text("These read what is already on this Mac. They never download files from the cloud.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(SourcesSettingsLogic.builtInSources) { info in
                Toggle(isOn: Binding(
                    get: { !off.contains(info.name) },
                    set: { on in
                        off = SourcesSettingsLogic.setBuiltIn(info.name, on: on, in: currentDraft()).offList
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.name)
                        Text(info.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Notes and folders")
                .font(.headline)
            Text("Point at your own notes, calls and documents. Paths use ~, * and {project} or {date}.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Add call transcripts") {
                    transcripts.append(SourcesSettingsLogic.newTranscript())
                }
                Button("Add journal or agenda") {
                    timelines.append(SourcesSettingsLogic.newTimeline())
                }
                Button("Add document folder") {
                    documents.append(SourcesSettingsLogic.newDocument())
                }
            }

            ForEach(transcripts.indices, id: \.self) { index in
                transcriptEditor(index)
            }
            ForEach(timelines.indices, id: \.self) { index in
                timelineEditor(index)
            }
            ForEach(documents.indices, id: \.self) { index in
                documentEditor(index)
            }
        }
    }

    private func transcriptEditor(_ index: Int) -> some View {
        let source = item($transcripts, index, empty: SourcesSettingsLogic.newTranscript())
        return VStack(alignment: .leading, spacing: 8) {
            Text("Call transcripts")
                .font(.subheadline)
                .fontWeight(.medium)
            TextField("Name", text: source.name)
            HStack {
                TextField("Folder pattern", text: source.path,
                          prompt: Text("~/Notes/{project}/calls/*.md"))
                Button("Choose Folder…") {
                    chooseFolder { source.wrappedValue.path = SourcesSettingsLogic.transcriptPath(inFolder: $0) }
                }
            }
            Text("Put {project} in place of the folder named after the client, if there is one.")
                .font(.caption)
                .foregroundStyle(.secondary)
            DisclosureGroup("Advanced") {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Date field", text: source.dateField)
                    TextField("Title field", text: source.titleField)
                    TextField("ID field", text: source.idField)
                }
                .padding(.top, 4)
            }
            HStack {
                Spacer()
                Button("Remove", role: .destructive) {
                    transcripts.remove(at: index)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    private func timelineEditor(_ index: Int) -> some View {
        let source = item($timelines, index, empty: SourcesSettingsLogic.newTimeline())
        return VStack(alignment: .leading, spacing: 8) {
            Text("Journal or agenda")
                .font(.subheadline)
                .fontWeight(.medium)
            TextField("Name", text: source.name)
            HStack {
                TextField("File pattern", text: source.path,
                          prompt: Text("~/Notes/Journal/{date}.md"))
                Button("Choose Folder…") {
                    chooseFolder { source.wrappedValue.path = SourcesSettingsLogic.timelinePath(inFolder: $0) }
                }
            }
            TextField("Heading", text: source.heading)
            Picker("Counts as", selection: source.counts) {
                Text("Time attended").tag(TimelineCount.attended)
                Text("Meetings planned").tag(TimelineCount.planned)
            }
            .frame(maxWidth: 320)
            DisclosureGroup("Advanced") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Date field", text: source.dateField)
                    PlainLinesEditor(title: "Project fields, one per line", lines: source.projectFields)
                    PlainLinesEditor(title: "Meeting words, one per line", lines: source.meetingWords)
                    PlainLinesEditor(title: "Note words, one per line", lines: source.noteWords)
                    PlainLinesEditor(title: "Skip words, one per line", lines: source.skipWords)
                }
                .padding(.top, 4)
            }
            HStack {
                Spacer()
                Button("Remove", role: .destructive) {
                    timelines.remove(at: index)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    private func documentEditor(_ index: Int) -> some View {
        let source = item($documents, index, empty: SourcesSettingsLogic.newDocument())
        return VStack(alignment: .leading, spacing: 8) {
            Text("Document folder")
                .font(.subheadline)
                .fontWeight(.medium)
            TextField("Name", text: source.name)
            HStack {
                TextField("Folder", text: source.path, prompt: Text("~/Documents"))
                Button("Choose Folder…") {
                    chooseFolder { source.wrappedValue.path = $0 }
                }
            }
            DisclosureGroup("Advanced") {
                VStack(alignment: .leading, spacing: 8) {
                    PlainLinesEditor(title: "File types, one per line", lines: source.types)
                    PlainLinesEditor(title: "Folders to skip, one per line", lines: source.skipFolders)
                    PlainLinesEditor(title: "Shared folders, one per line", lines: source.sharedFolders)
                }
                .padding(.top, 4)
            }
            HStack {
                Spacer()
                Button("Remove", role: .destructive) {
                    documents.remove(at: index)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    private var codeFoldersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Code folders")
                .font(.headline)
            Text("Folders whose subfolders are repositories. One per line.")
                .font(.caption)
                .foregroundStyle(.secondary)
            PlainLinesEditor(title: "", lines: Binding(
                get: { codeFolders },
                set: { codeFolders = $0 }
            ))
                .frame(minHeight: 60)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25)))
            Button("Add code folder…") {
                chooseFolder { path in
                    if !codeFolders.contains(path) { codeFolders.append(path) }
                }
            }
        }
    }

    private var workdaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Working hours")
                .font(.headline)
            Text("Time at a Mac that nothing else explains asks for review only inside these hours. Both Macs share them.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(Weekday.allCases, id: \.self) { day in
                    Toggle(shortDay(day), isOn: dayBinding(day))
                        .toggleStyle(.button)
                        .accessibilityLabel(fullDay(day))
                }
            }
            HStack(spacing: 10) {
                TextField("From HH:MM", text: $workdayFrom)
                    .frame(width: 110)
                TextField("To HH:MM", text: $workdayTo)
                    .frame(width: 110)
            }
        }
    }

    private var saveSection: some View {
        HStack(spacing: 10) {
            Button("Save") { Task { await save() } }
                .disabled(saving)
            Button("Test") { Task { await runTest() } }
                .disabled(testing)
            if saving || testing {
                ProgressView().controlSize(.small)
            }
            if let message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var problemSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Problems")
                .font(.headline)
            ForEach(problems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var warningSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Warnings")
                .font(.headline)
            ForEach(warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var testSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let report {
                Text("Last \(report.days) days")
                    .font(.headline)
                ForEach(report.rows) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.name)
                            .fontWeight(.medium)
                        if let error = row.error {
                            Text(error)
                                .font(.callout)
                                .foregroundStyle(.orange)
                        } else {
                            Text(row.note)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Text("\(row.filesMatched) files matched, \(row.timedEntries) timed entries")
                                .font(.caption)
                        }
                        if !row.projects.isEmpty {
                            Text("Projects: \(row.projects.joined(separator: ", "))")
                                .font(.caption)
                        }
                        if !row.projects.isEmpty || row.error == nil {
                            ForEach(Array(row.skipped.enumerated()), id: \.offset) { item in
                                Text("Skipped: \(item.element)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private func loadFromModel() {
        off = model.sources.offList
        codeFolders = model.sources.codeFolderList
        transcripts = model.sources.transcriptList
        timelines = model.sources.timelineList
        documents = model.sources.documentList
        workdayDays = Set(model.workday.days)
        workdayFrom = model.workday.from
        workdayTo = model.workday.to
        loaded = true
    }

    private func currentDraft() -> SourcesConfig {
        let days = Weekday.allCases.filter { workdayDays.contains($0) }
        return SourcesConfig(
            off: off,
            codeFolders: codeFolders,
            workday: Workday(days: days, from: workdayFrom, to: workdayTo),
            transcripts: transcripts,
            timelines: timelines,
            documents: documents
        ).withoutUnknownOff
    }

    private var savedDraft: SourcesConfig {
        var saved = model.sourcesWithWorkday
        saved.workday?.days = Weekday.allCases.filter(model.workday.days.contains)
        return SourcesConfig(
            off: saved.offList, codeFolders: saved.codeFolderList, workday: saved.workday,
            transcripts: saved.transcriptList, timelines: saved.timelineList, documents: saved.documentList
        ).withoutUnknownOff
    }

    private func save() async {
        let draft = currentDraft()
        let found = model.sourcesProblems(in: draft)
        warnings = model.sourcesWarnings(in: draft)
        guard found.isEmpty else {
            problems = found
            message = nil
            return
        }
        saving = true
        defer { saving = false }
        do {
            try await model.saveSources(draft)
            problems = []
            warnings = model.sourcesWarnings(in: draft)
            message = model.hasCompletedSetup ? "Saved. Reading the last 31 days again." : "Saved."
        } catch {
            problems = [((error as? LocalizedError)?.errorDescription ?? String(describing: error))]
            message = nil
        }
    }

    private func runTest() async {
        let draft = currentDraft()
        warnings = model.sourcesWarnings(in: draft)
        problems = model.sourcesProblems(in: draft)
        message = nil
        guard problems.isEmpty else { return }
        testing = true
        defer { testing = false }
        report = await model.testSources(draft, days: 7)
    }

    private func chooseFolder(_ apply: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.title = "Choose Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        apply(SourcesSettingsLogic.displayPath(for: url, home: model.home))
    }

    private func dayBinding(_ day: Weekday) -> Binding<Bool> {
        Binding(
            get: { workdayDays.contains(day) },
            set: { on in
                if on { workdayDays.insert(day) } else { workdayDays.remove(day) }
            }
        )
    }

    private func shortDay(_ day: Weekday) -> String {
        switch day {
        case .mon: return "M"
        case .tue: return "T"
        case .wed: return "W"
        case .thu: return "T"
        case .fri: return "F"
        case .sat: return "S"
        case .sun: return "S"
        }
    }

    private func fullDay(_ day: Weekday) -> String {
        switch day {
        case .mon: return "Monday"
        case .tue: return "Tuesday"
        case .wed: return "Wednesday"
        case .thu: return "Thursday"
        case .fri: return "Friday"
        case .sat: return "Saturday"
        case .sun: return "Sunday"
        }
    }
}

/// A text editor whose binding is cleaned only as it changes, so spaces and new lines can be typed.
private struct PlainLinesEditor: View {
    let title: String
    @Binding var lines: [String]
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !title.isEmpty {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 54)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25)))
        }
        .onAppear { show() }
        .onChange(of: text) { _, new in
            let parsed = parse(new)
            if parsed != lines { lines = parsed }
        }
        .onChange(of: lines) { _, _ in
            if parse(text) != lines { show() }
        }
    }

    private func parse(_ value: String) -> [String] {
        value.split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func show() {
        text = lines.joined(separator: "\n")
    }
}

#Preview("Sources") {
    PreviewHost { SourcesTabView(environment: $0).frame(width: 820, height: 640) }
}
