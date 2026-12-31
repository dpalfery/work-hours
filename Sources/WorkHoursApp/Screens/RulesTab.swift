import HoursApp
import HoursCore
import HoursEngine
import RuleDrafting
import SwiftUI

struct RulesTabView: View {
    let environment: AppEnvironment

    var body: some View {
        if let model = environment.model {
            RulesTabContent(environment: environment, model: model)
        } else {
            Text("Rules are not available.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct RuleEditorRequest: Identifiable {
    let id = UUID()
    let form: RuleForm
    let isNew: Bool
}

private struct RulesTabContent: View {
    let environment: AppEnvironment
    let model: AppModel
    @State private var rules: [Rule] = []
    @State private var editorRequest: RuleEditorRequest?
    @State private var pendingRemoval: Rule?
    @State private var errorMessage: String?

    private var vocabulary: RuleVocabulary {
        RuleVocabularyBuilder.vocabulary(codes: model.codes, projects: model.projects,
                                         results: model.dayResults)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button("Add rule") {
                    editorRequest = RuleEditorRequest(form: RuleForm(), isNew: true)
                }
                Spacer()
                Text("Rules are tried from the top.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
            if rules.isEmpty {
                ContentUnavailableView("No rules yet", systemImage: "list.number",
                                       description: Text("Add a rule to decide which code gets matching time."))
            } else {
                List {
                    ForEach(rules) { rule in
                        HStack(alignment: .top, spacing: 10) {
                            Toggle("", isOn: enabledBinding(for: rule))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .accessibilityLabel("\(rule.name) enabled")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(RuleDescriber.sentence(for: rule, codes: model.codes))
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(rule.name)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                ForEach(RuleValidator.problems(in: rule, codes: model.codes, projects: vocabulary.projects),
                                        id: \.self) { problem in
                                    Label(problem, systemImage: "exclamationmark.triangle")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            Button("Edit") {
                                editorRequest = RuleEditorRequest(form: RuleForm(rule: rule), isNew: false)
                            }
                            Button("Delete") { pendingRemoval = rule }
                                .accessibilityLabel("Delete \(rule.name)")
                        }
                        .padding(.vertical, 3)
                    }
                    .onMove { offsets, destination in
                        let moved = RuleOrdering.move(rules, from: offsets, to: destination)
                        let base = rules
                        rules = moved
                        Task { await save(moved, basedOn: base) }
                    }
                }
            }
        }
        .task {
            rules = model.rules
            consumePendingRule()
        }
        .onChange(of: model.rules) { _, newRules in
            rules = newRules
        }
        .onChange(of: environment.pendingRule) { _, _ in
            consumePendingRule()
        }
        .confirmationDialog("Delete this rule?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { rule in
            Button("Delete", role: .destructive) {
                let updated = rules.filter { $0.id != rule.id }
                let base = rules
                rules = updated
                Task { await save(updated, basedOn: base) }
            }
        } message: { rule in
            Text("\(rule.name). Unconfirmed days are worked out again without it.")
        }
        .sheet(item: $editorRequest) { request in
            RuleEditorSheet(model: model, vocabulary: vocabulary, request: request)
        }
    }

    private func enabledBinding(for rule: Rule) -> Binding<Bool> {
        Binding(
            get: {
                rules.first(where: { $0.id == rule.id })?.enabled ?? rule.enabled
            },
            set: { newValue in
                guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
                var updated = rules
                updated[index].enabled = newValue
                let base = rules
                rules = updated
                Task { await save(updated, basedOn: base) }
            }
        )
    }

    private func consumePendingRule() {
        guard let pending = environment.pendingRule else { return }
        environment.pendingRule = nil
        editorRequest = RuleEditorRequest(form: pending.form, isNew: true)
    }

    @MainActor
    private func save(_ updated: [Rule], basedOn base: [Rule]) async {
        do {
            try await model.saveRules(updated, basedOn: base)
            rules = model.rules
            errorMessage = nil
        } catch {
            rules = model.rules
            errorMessage = String(((error as? LocalizedError)?.errorDescription ?? String(describing: error)).prefix(200))
        }
    }
}

private struct RuleEditorSheet: View {
    let model: AppModel
    let vocabulary: RuleVocabulary
    let request: RuleEditorRequest
    @Environment(\.dismiss) private var dismiss
    @State private var editor: RuleEditorModel
    @State private var sentence = ""
    @State private var saving = false
    @State private var saveError: String?

    init(model: AppModel, vocabulary: RuleVocabulary, request: RuleEditorRequest) {
        self.model = model
        self.vocabulary = vocabulary
        self.request = request
        _editor = State(initialValue: RuleEditorModel(form: request.form, vocabulary: vocabulary,
                                                       isNew: request.isNew))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(request.isNew ? "New rule" : "Edit rule")
                .font(.title3)
                .padding(.horizontal, 18)
                .padding(.top, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    describeSection
                    problemsSection
                    fieldSection
                    previewSection
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                if let saveError {
                    Label(saveError, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
                if saving {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") {
                    Task { await save() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!editor.canSave || saving)
            }
            .padding(12)
        }
        .frame(minWidth: 640, minHeight: 640)
        .task(id: editor.form) {
            await editor.refreshPreview(using: model, existingRules: model.rules)
        }
    }

    @ViewBuilder
    private var describeSection: some View {
        if request.isNew {
            if RuleDraftingSupport.isAvailable {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Describe a rule")
                        .font(.headline)
                    HStack {
                        TextField("Paper-boat on weekdays 9am to 5pm goes to ORCH", text: $sentence)
                        Button("Draft rule") {
                            Task {
                                await editor.draft(sentence: sentence, using: AppleRuleModel())
                            }
                        }
                        .disabled(sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editor.isDrafting)
                    }
                    if editor.isDrafting {
                        ProgressView("Drafting…")
                            .controlSize(.small)
                    }
                    if let draftError = editor.draftError {
                        Label(draftError, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    Text("Or fill in the fields below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(RuleDraftingSupport.unavailableMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var problemsSection: some View {
        if !editor.blockingProblems.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Problems")
                    .font(.headline)
                ForEach(editor.blockingProblems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if !editor.assumptions.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Assumptions")
                    .font(.headline)
                ForEach(editor.assumptions, id: \.self) { assumption in
                    Text("• \(assumption)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var fieldSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rule")
                .font(.headline)
            TextField("Name", text: binding(\.name))
            Toggle("Enabled", isOn: binding(\.enabled))
            Picker("Action", selection: binding(\.action)) {
                Text("Assign to codes").tag(Rule.Action.assign)
                Text("Not counted").tag(Rule.Action.exclude)
            }
            .frame(maxWidth: 320)

            VStack(alignment: .leading, spacing: 4) {
                Text("Projects")
                    .font(.subheadline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(projectChoices, id: \.self) { project in
                            Toggle(project, isOn: projectBinding(project))
                                .toggleStyle(.checkbox)
                        }
                    }
                    .padding(4)
                }
                .frame(maxHeight: 110)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Days")
                    .font(.subheadline)
                HStack(spacing: 6) {
                    ForEach(Weekday.allCases, id: \.self) { day in
                        Toggle(shortDay(day), isOn: dayBinding(day))
                            .toggleStyle(.button)
                            .accessibilityLabel(fullDay(day))
                    }
                }
            }

            HStack(spacing: 10) {
                TextField("From HH:MM", text: binding(\.from))
                    .frame(width: 110)
                TextField("To HH:MM", text: binding(\.to))
                    .frame(width: 110)
                Text("Leave empty for all day")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Steps")
                    .font(.subheadline)
                ForEach(editor.form.steps) { step in
                    stepRow(step)
                }
                Button("Add step") { editor.addStep() }
                    .disabled(vocabulary.codes.isEmpty)
                Text("Steps are filled in order; time over a cap goes to the next step.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 16) {
                Picker("After the steps", selection: binding(\.leftover)) {
                    Text("Needs review").tag(Rule.Fallback.review)
                    Text("Not counted").tag(Rule.Fallback.ignore)
                    Text("Follow next rule").tag(Rule.Fallback.nextRule)
                }
                Picker("Outside the window", selection: binding(\.outsideWindow)) {
                    Text("Needs review").tag(Rule.Fallback.review)
                    Text("Not counted").tag(Rule.Fallback.ignore)
                    Text("Follow next rule").tag(Rule.Fallback.nextRule)
                }
            }

            TextField("Original sentence", text: Binding(
                get: { editor.form.sourceText ?? "" },
                set: { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    editor.set(\.sourceText, to: trimmed.isEmpty ? nil : trimmed)
                }
            ))
        }
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Effect on the last unconfirmed days")
                .font(.headline)
            if let preview = editor.preview {
                if preview.days.isEmpty {
                    Text("No unconfirmed days to preview.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(preview.days.count) unconfirmed days")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    let rows = RulePreviewDisplay.rows(preview, codeOrder: model.codes.map(\.code))
                        .filter(\.changed)
                    if rows.isEmpty {
                        Text("No change to these days.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(rows) { row in
                            HStack {
                                Text(row.code)
                                    .fontWeight(.medium)
                                Spacer()
                                Text("\(HoursText.hours(row.before)) → \(HoursText.hours(row.after))")
                                    .monospacedDigit()
                                Text(deltaText(row.delta))
                                    .monospacedDigit()
                                    .foregroundStyle(row.delta >= 0 ? Color.green : Color.orange)
                            }
                            .font(.callout)
                        }
                    }
                }
            } else if editor.isPreviewing {
                ProgressView("Calculating effect…")
                    .controlSize(.small)
            } else if let error = editor.previewError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            } else {
                Text("Preview appears here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func stepRow(_ step: RuleForm.Step) -> some View {
        let codes = codeChoices(including: step.code)
        return HStack(spacing: 8) {
            Picker("Code", selection: Binding(
                get: { step.code },
                set: { newCode in
                    editor.updateStep(id: step.id) { $0.code = newCode }
                }
            )) {
                ForEach(codes, id: \.self) { code in
                    Text(code).tag(code)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 160)
            Toggle("Cap", isOn: Binding(
                get: { step.maxHoursPerDay != nil },
                set: { capped in
                    editor.updateStep(id: step.id) { updated in
                        updated.maxHoursPerDay = capped ? (updated.maxHoursPerDay ?? 1) : nil
                    }
                }
            ))
            .toggleStyle(.checkbox)
            if let cap = step.maxHoursPerDay {
                TextField("Hours", value: Binding(
                    get: { cap },
                    set: { newValue in
                        editor.updateStep(id: step.id) { $0.maxHoursPerDay = newValue }
                    }
                ), format: .number)
                .frame(width: 64)
                Text("h")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove", role: .destructive) {
                editor.removeStep(id: step.id)
            }
            .buttonStyle(.borderless)
        }
    }

    private var projectChoices: [String] {
        var choices = vocabulary.projects
        for project in editor.form.projects where !choices.contains(project) {
            choices.append(project)
        }
        return choices
    }

    private func codeChoices(including code: String) -> [String] {
        var choices = vocabulary.codes.map(\.code)
        if !code.isEmpty, !choices.contains(code) {
            choices.append(code)
        }
        return choices
    }

    private func projectBinding(_ project: String) -> Binding<Bool> {
        Binding(
            get: { editor.form.projects.contains(project) },
            set: { isOn in
                editor.update { form in
                    if isOn {
                        if !form.projects.contains(project) { form.projects.append(project) }
                    } else {
                        form.projects.removeAll { $0 == project }
                    }
                }
            }
        )
    }

    private func dayBinding(_ day: Weekday) -> Binding<Bool> {
        Binding(
            get: { editor.form.days.contains(day) },
            set: { isOn in
                editor.update { form in
                    if isOn {
                        form.days.insert(day)
                    } else {
                        form.days.remove(day)
                    }
                }
            }
        )
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<RuleForm, Value>) -> Binding<Value> {
        Binding(
            get: { editor.form[keyPath: keyPath] },
            set: { value in editor.set(keyPath, to: value) }
        )
    }

    private func deltaText(_ seconds: TimeInterval) -> String {
        if seconds == 0 { return "0.0 h" }
        let sign = seconds > 0 ? "+" : "−"
        return sign + HoursText.hours(abs(seconds))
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

    @MainActor
    private func save() async {
        saving = true
        defer { saving = false }
        let candidates = editor.candidateRules(existing: model.rules)
        do {
            try await model.saveRules(candidates)
            saveError = nil
            dismiss()
        } catch {
            saveError = String(((error as? LocalizedError)?.errorDescription ?? String(describing: error)).prefix(200))
        }
    }
}

#Preview("Rules") {
    PreviewHost { RulesTabView(environment: $0).frame(width: 820, height: 540) }
}
