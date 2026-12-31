import HoursApp
import HoursCore
import SwiftUI

struct ProjectsTabView: View {
    let environment: AppEnvironment

    var body: some View {
        if let model = environment.model {
            ProjectsTabContent(model: model)
        } else {
            Text("Projects are not available.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct AddClientRequest: Identifiable {
    let id = UUID()
    let name: String
    let projects: [ProjectDefinition]
    let codes: [TimeCode]
    let baseCodes: [TimeCode]
}

private struct ProjectsTabContent: View {
    let model: AppModel
    @State private var projects: [ProjectDefinition] = []
    @State private var lastLoaded: [ProjectDefinition] = []
    @State private var selection: Int?
    @State private var testText = ""
    @State private var errorMessage: String?
    @State private var saving = false
    @State private var showingAdd = false
    @State private var pendingRemoval: Int?

    private var repoProjects: [RepoProjectSuggestion] {
        ProjectSettings.repoProjects(from: Array(model.results.values))
    }

    private var matchedTest: String? {
        ProjectSettings.matchedProject(for: testText, definitions: projects)
    }

    private var projectTargets: [String] {
        var names: [String] = []
        for project in projects where !project.name.isEmpty && !names.contains(project.name) {
            names.append(project.name)
        }
        return names
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button("Add client or project") { showingAdd = true }
                Button("Save") {
                    Task { await save() }
                }
                .disabled(saving)
                if saving {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                TextField("Test a path or title", text: $testText)
                    .frame(width: 230)
                Text(testResultText)
                    .font(.callout)
                    .foregroundStyle(matchedTest == nil ? Color.secondary : Color.primary)
                    .frame(minWidth: 120, alignment: .leading)
            }
            .padding(12)
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
            HSplitView {
                List(selection: $selection) {
                    ForEach(Array(projects.enumerated()), id: \.offset) { index, project in
                        Text(project.name.isEmpty ? "Untitled" : project.name)
                            .tag(index)
                    }
                }
                .frame(minWidth: 180, idealWidth: 220, maxWidth: 280)
                detail
                    .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minHeight: 260)
            Divider()
            repoSection
        }
        .task {
            projects = model.projects
            lastLoaded = model.projects
        }
        .onChange(of: model.projects) { _, newProjects in
            guard projects == lastLoaded, !saving else { return }
            projects = newProjects
            lastLoaded = newProjects
        }
        .confirmationDialog("Remove this project?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { index in
            Button("Remove", role: .destructive) { Task { await save(removing: index) } }
        } message: { index in
            Text(projects.indices.contains(index)
                 ? "\(projects[index].name) and its words. Rules that use it stop matching." : "")
        }
        .sheet(isPresented: $showingAdd) {
            AddClientSheet(existingProjects: projects, existingCodes: model.codes) { request in
                Task { await addClient(request) }
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let index = selection, projects.indices.contains(index) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Name", text: Binding(
                        get: { projects[index].name },
                        set: { projects[index].name = $0 }
                    ))
                    .font(.title3)
                    Text("Words to look for")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    PlainWordsEditor(patterns: Binding(
                        get: { projects.indices.contains(index) ? projects[index].patterns : [] },
                        set: { if projects.indices.contains(index) { projects[index].patterns = $0 } }
                    ))
                        .id(index)
                        .font(.body)
                        .frame(minHeight: 70)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25)))
                    Text("One per line. Case is ignored; a space also matches -, _ or nothing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    let warnings = ProjectSettings.warnings(for: projects[index])
                    let patternWarnings = ProjectSettings.patternWarnings(for: projects[index].patterns)
                    DisclosureGroup("Advanced patterns") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Case-insensitive regular expressions")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(Array(projects[index].patterns.enumerated()), id: \.offset) { pIndex, pattern in
                                HStack {
                                    TextField("Pattern", text: Binding(
                                        get: {
                                            guard projects.indices.contains(index),
                                                  projects[index].patterns.indices.contains(pIndex) else { return "" }
                                            return projects[index].patterns[pIndex]
                                        },
                                        set: { newValue in
                                            guard projects.indices.contains(index),
                                                  projects[index].patterns.indices.contains(pIndex) else { return }
                                            projects[index].patterns[pIndex] = newValue
                                        }
                                    ))
                                    Button("Remove") {
                                        guard projects.indices.contains(index),
                                              projects[index].patterns.indices.contains(pIndex) else { return }
                                        projects[index].patterns.remove(at: pIndex)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                if let warning = patternWarning(for: pattern, all: patternWarnings) {
                                    Label(warning, systemImage: "exclamationmark.triangle")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Button("Add pattern") {
                                if projects.indices.contains(index) {
                                    projects[index].patterns.append("")
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                    HStack {
                        Spacer()
                        Button("Remove project", role: .destructive) {
                            pendingRemoval = index
                        }
                    }
                    if !warnings.isEmpty {
                        Text("Invalid patterns are skipped when matching.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if projects.isEmpty {
            ContentUnavailableView("No projects yet", systemImage: "folder",
                                   description: Text("Add a client or project and the words to look for."))
        } else {
            ContentUnavailableView("Choose a project", systemImage: "folder",
                                   description: Text("Pick a project to edit its name and patterns."))
        }
    }

    private var repoSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Folders seen lately")
                .font(.headline)
            let suggestions = repoProjects
            if suggestions.isEmpty {
                Text("No repo: folders seen in the last 35 days.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(suggestions) { suggestion in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(suggestion.project)
                                    Text("\(suggestion.lastSeen.description) · \(HoursText.hours(suggestion.total))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Menu("Add to project") {
                                    ForEach(projectTargets, id: \.self) { target in
                                        Button(target) { add(suggestion, to: target) }
                                    }
                                }
                                .frame(width: 150)
                                Button("Not work") {
                                    markNotWork(suggestion)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 135)
            }
        }
        .padding(12)
    }

    private var testResultText: String {
        let trimmed = testText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        if let matched = matchedTest { return "Matches: \(matched)" }
        return "No project"
    }

    private func patternWarning(for pattern: String, all warnings: [String]) -> String? {
        if warnings.contains("A pattern cannot be empty"),
           pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "A pattern cannot be empty"
        }
        let expected = "Pattern \"\(pattern)\" is not valid"
        return warnings.contains(expected) ? expected : nil
    }

    private func add(_ suggestion: RepoProjectSuggestion, to target: String) {
        projects = ProjectSettings.adding(repo: suggestion.project, to: target, projects: projects)
        Task { await save() }
    }

    private func markNotWork(_ suggestion: RepoProjectSuggestion) {
        projects = ProjectSettings.markNotWork(repo: suggestion.project, projects: projects)
        if let index = projects.firstIndex(where: { $0.name == "Private" }) {
            selection = index
        }
        Task { await save() }
    }

    @MainActor
    private func addClient(_ request: AddClientRequest) async {
        // Names typed but not saved yet go first, so that their rules and codes move with them.
        await save()
        guard errorMessage == nil else { return }
        saving = true
        defer { saving = false }
        do {
            try await model.saveProjects(request.projects, codes: request.codes,
                                         basedOn: lastLoaded, basedOnCodes: request.baseCodes)
            projects = model.projects
            lastLoaded = model.projects
            selection = projects.firstIndex { $0.name == request.name }
            errorMessage = nil
        } catch {
            errorMessage = String(((error as? LocalizedError)?.errorDescription ?? String(describing: error)).prefix(200))
        }
    }

    @MainActor
    private func save(removing removed: Int? = nil) async {
        var cleaned = projects.map { project in
            ProjectDefinition(name: project.name.trimmingCharacters(in: .whitespacesAndNewlines),
                              patterns: project.patterns)
        }
        if cleaned.contains(where: { $0.name.isEmpty }) {
            errorMessage = "Enter a project name"
            return
        }
        if Set(cleaned.map(\.name)).count != cleaned.count {
            errorMessage = "Project names must be unique"
            return
        }
        saving = true
        defer { saving = false }
        do {
            let renames = ProjectSettings.projectRenames(from: lastLoaded, to: cleaned)
            if let removed, cleaned.indices.contains(removed) {
                cleaned.remove(at: removed)
                selection = nil
            }
            try await model.saveProjects(cleaned, basedOn: lastLoaded, renaming: renames)
            projects = model.projects
            lastLoaded = model.projects
            errorMessage = nil
        } catch {
            errorMessage = String(((error as? LocalizedError)?.errorDescription ?? String(describing: error)).prefix(200))
        }
    }
}

/// Keeps what is typed as it is, because a half-typed line or a trailing space is not a word yet.
private struct PlainWordsEditor: View {
    @Binding var patterns: [String]
    @State private var text = ""

    private var plain: [String] { patterns.filter(ProjectSettings.isPlainPattern) }

    var body: some View {
        TextEditor(text: $text)
            .onAppear { show() }
            .onChange(of: text) { _, new in
                let words = ProjectSettings.patterns(fromPlainText: new)
                if words != plain { patterns = words + patterns.filter { !ProjectSettings.isPlainPattern($0) } }
            }
            .onChange(of: patterns) { _, _ in
                if ProjectSettings.patterns(fromPlainText: text) != plain { show() }
            }
    }

    private func show() {
        text = ProjectSettings.plainWords(from: patterns).joined(separator: "\n")
    }
}

private struct AddClientSheet: View {
    let existingProjects: [ProjectDefinition]
    let existingCodes: [TimeCode]
    let onSave: (AddClientRequest) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var words = ""
    @State private var booking = "review"
    @State private var newCode = ""
    @State private var newCodeName = ""
    @State private var advancedPatterns = ""
    @State private var showAdvanced = false

    init(existingProjects: [ProjectDefinition], existingCodes: [TimeCode],
         onSave: @escaping (AddClientRequest) -> Void) {
        self.existingProjects = existingProjects
        self.existingCodes = existingCodes
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add client or project")
                .font(.title3)
            Form {
                TextField("Name", text: $name, prompt: Text("e.g. LARK"))
                    .onChange(of: name) { old, new in
                        if words.isEmpty || words == old { words = new }
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Words to look for")
                    TextEditor(text: $words)
                        .frame(minHeight: 70)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25)))
                    Text("Plain text, one per line. A space also matches -, _ or nothing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Picker("Book to", selection: $booking) {
                    Text("Decide in review").tag("review")
                    ForEach(existingCodes) { code in
                        Text("\(code.code) — \(code.name)").tag("code:\(code.code)")
                    }
                    Text("New code…").tag("new")
                }
                if booking == "new" {
                    TextField("New code", text: $newCode, prompt: Text("e.g. LARK"))
                    TextField("Code name", text: $newCodeName, prompt: Text("e.g. Lark Insurance"))
                }
                DisclosureGroup("Advanced patterns", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 4) {
                        TextEditor(text: $advancedPatterns)
                            .frame(minHeight: 54)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25)))
                        Text("Regular expressions, one per line.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") {
                    let request = makeRequest()
                    onSave(request)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private var bookingValue: ProjectSettings.ClientBooking {
        if booking == "new" {
            return .newCode(code: newCode, name: newCodeName)
        }
        if booking.hasPrefix("code:") {
            return .existingCode(String(booking.dropFirst("code:".count)))
        }
        return .decideInReview
    }

    private var advancedList: [String] {
        advancedPatterns.split(whereSeparator: \.isNewline).map { String($0) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var problem: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Enter a name" }
        if existingProjects.contains(where: { $0.name == trimmed }) {
            return "A project with that name already exists"
        }
        if case .newCode(let code, let codeName) = bookingValue {
            let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedCode.isEmpty { return "Enter a code" }
            if existingCodes.contains(where: { $0.code == trimmedCode }) {
                return "A code with that name already exists"
            }
            if codeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Enter a code name"
            }
        }
        let wordsList = words.split(whereSeparator: \.isNewline).map(String.init)
        let patterns = wordsList.compactMap { ProjectSettings.plainPattern(for: $0) } + advancedList
        if let warning = ProjectSettings.patternWarnings(for: patterns).first {
            return warning
        }
        return nil
    }

    private func makeRequest() -> AddClientRequest {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let wordsList = words.split(whereSeparator: \.isNewline).map(String.init)
        let result = ProjectSettings.addingClient(name: trimmed, words: wordsList,
                                                  bookTo: bookingValue,
                                                  projects: existingProjects,
                                                  codes: existingCodes,
                                                  advancedPatterns: advancedList)
        return AddClientRequest(name: trimmed, projects: result.projects, codes: result.codes,
                                baseCodes: existingCodes)
    }
}

#Preview("Projects") {
    PreviewHost { ProjectsTabView(environment: $0).frame(width: 820, height: 540) }
}
