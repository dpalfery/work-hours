import HoursApp
import HoursCore
import SwiftUI

struct CodesTabView: View {
    let environment: AppEnvironment

    var body: some View {
        if let model = environment.model {
            CodesTabContent(model: model)
        } else {
            Text("Codes are not available.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct CodeEditRequest: Identifiable {
    let id = UUID()
    let originalCode: String?
    let code: TimeCode
}

private struct CodesTabContent: View {
    let model: AppModel
    @State private var codes: [TimeCode] = []
    @State private var selection: String?
    @State private var editRequest: CodeEditRequest?
    @State private var pendingRemoval: TimeCode?
    @State private var removalOutcome: CodeRemovalOutcome = .remove
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button("Add") {
                    editRequest = CodeEditRequest(originalCode: nil,
                                                  code: TimeCode(code: "", name: "", details: "", projects: [], active: true))
                }
                Button("Edit") {
                    if let selected = selectedCode {
                        editRequest = CodeEditRequest(originalCode: selected.code, code: selected)
                    }
                }
                .disabled(selectedCode == nil)
                Button("Remove") {
                    if let selected = selectedCode { askToRemove(selected) }
                }
                .disabled(selectedCode == nil)
                Divider().frame(height: 16)
                Button("Move Up") { moveSelected(by: -1) }
                    .disabled(!canMove(by: -1))
                Button("Move Down") { moveSelected(by: 1) }
                    .disabled(!canMove(by: 1))
                Spacer()
            }
            .padding(12)
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
            if codes.isEmpty {
                ContentUnavailableView("No codes yet", systemImage: "tag",
                                       description: Text("Add a code to book hours to."))
            } else {
                Table(codes, selection: $selection) {
                    TableColumn("Code") { code in
                        Text(code.code).fontWeight(.medium)
                    }
                    TableColumn("Name") { code in
                        Text(code.name)
                    }
                    TableColumn("Description") { code in
                        Text(code.details).foregroundStyle(.secondary)
                    }
                    TableColumn("Projects") { code in
                        Text(code.projects.joined(separator: ", ")).foregroundStyle(.secondary)
                    }
                    TableColumn("Active") { code in
                        Text(code.active ? "Yes" : "No")
                    }
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first, let code = codes.first(where: { $0.code == id }) {
                        Button("Edit") {
                            editRequest = CodeEditRequest(originalCode: code.code, code: code)
                        }
                        Button("Remove", role: .destructive) { askToRemove(code) }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, let code = codes.first(where: { $0.code == id }) {
                        editRequest = CodeEditRequest(originalCode: code.code, code: code)
                    }
                }
            }
        }
        .task { codes = model.codes }
        .onChange(of: model.codes) { _, newCodes in
            if editRequest == nil { codes = newCodes }
        }
        .sheet(item: $editRequest) { request in
            CodeEditorSheet(request: request, existing: codes) { code in
                apply(code, originalCode: request.originalCode)
            }
        }
        .confirmationDialog(
            pendingRemoval.map { "Remove \($0.code)?" } ?? "Remove code?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { code in
            if case .ask = removalOutcome {
                Button("Turn Inactive") { turnInactive(code) }
            }
            Button("Remove Anyway", role: .destructive) { remove(code) }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: { code in
            Text(CodeSettings.removalMessage(code: code.code, rules: model.rules))
        }
    }

    private var selectedCode: TimeCode? {
        guard let selection else { return nil }
        return codes.first { $0.code == selection }
    }

    private func moveSelected(by delta: Int) {
        guard let selected = selectedCode,
              let index = codes.firstIndex(where: { $0.code == selected.code }) else { return }
        let target = index + delta
        guard codes.indices.contains(target) else { return }
        let moved = Ordering.move(codes, from: index, to: target)
        let base = codes
        codes = moved
        selection = selected.code
        Task { await save(moved, basedOn: base) }
    }

    private func canMove(by delta: Int) -> Bool {
        guard let selected = selectedCode,
              let index = codes.firstIndex(where: { $0.code == selected.code }) else { return false }
        return codes.indices.contains(index + delta)
    }

    private func apply(_ code: TimeCode, originalCode: String?) {
        let updated = CodeSettings.upserting(code, in: codes, originalCode: originalCode)
        let base = codes
        codes = updated
        selection = code.code
        Task {
            if let originalCode, originalCode != code.code {
                await save(updated, basedOn: base, renaming: (originalCode, code.code))
            } else {
                await save(updated, basedOn: base)
            }
        }
    }

    private func askToRemove(_ code: TimeCode) {
        let outcome = CodeSettings.removalOutcome(code: code.code, rules: model.rules)
        switch outcome {
        case .remove:
            remove(code)
        case .ask:
            removalOutcome = outcome
            pendingRemoval = code
        }
    }

    private func turnInactive(_ code: TimeCode) {
        let updated = CodeSettings.settingActive(code: code.code, active: false, in: codes)
        let base = codes
        codes = updated
        pendingRemoval = nil
        Task { await save(updated, basedOn: base) }
    }

    private func remove(_ code: TimeCode) {
        let updated = CodeSettings.removing(code: code.code, from: codes)
        let base = codes
        codes = updated
        if selection == code.code { selection = nil }
        pendingRemoval = nil
        Task { await save(updated, basedOn: base) }
    }

    @MainActor
    private func save(_ updated: [TimeCode], basedOn base: [TimeCode],
                      renaming rename: (from: String, to: String)? = nil) async {
        do {
            try await model.saveCodes(updated, basedOn: base, renaming: rename)
            codes = model.codes
            errorMessage = nil
        } catch {
            codes = model.codes
            errorMessage = String(((error as? LocalizedError)?.errorDescription ?? String(describing: error)).prefix(200))
        }
    }
}

private struct CodeEditorSheet: View {
    let request: CodeEditRequest
    let existing: [TimeCode]
    let onSave: (TimeCode) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var code: String
    @State private var name: String
    @State private var details: String
    @State private var projectsText: String
    @State private var active: Bool

    init(request: CodeEditRequest, existing: [TimeCode], onSave: @escaping (TimeCode) -> Void) {
        self.request = request
        self.existing = existing
        self.onSave = onSave
        _code = State(initialValue: request.code.code)
        _name = State(initialValue: request.code.name)
        _details = State(initialValue: request.code.details)
        _projectsText = State(initialValue: request.code.projects.joined(separator: ", "))
        _active = State(initialValue: request.code.active)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.originalCode == nil ? "Add code" : "Edit code")
                .font(.title3)
            Form {
                TextField("Code", text: $code)
                TextField("Name", text: $name)
                TextField("Description", text: $details)
                TextField("Projects (comma separated)", text: $projectsText)
                Toggle("Active", isOn: $active)
            }
            if let problem = validationProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") {
                    let projects = projectsText.split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let result = TimeCode(code: code.trimmingCharacters(in: .whitespacesAndNewlines),
                                          name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                          details: details.trimmingCharacters(in: .whitespacesAndNewlines),
                                          projects: projects, active: active)
                    onSave(result)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(validationProblem != nil)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private var validationProblem: String? {
        let candidate = TimeCode(code: code.trimmingCharacters(in: .whitespacesAndNewlines),
                                 name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        return CodeSettings.validationProblem(for: candidate, existing: existing, originalCode: request.originalCode)
    }
}

#Preview("Codes") {
    PreviewHost { CodesTabView(environment: $0).frame(width: 820, height: 540) }
}
