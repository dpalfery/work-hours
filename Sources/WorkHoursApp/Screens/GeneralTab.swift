import AppKit
import HoursApp
import HoursCore
import MacUsageReader
import SwiftUI
import UniformTypeIdentifiers

struct GeneralTabView: View {
    let environment: AppEnvironment

    var body: some View {
        if let model = environment.model {
            GeneralTabContent(model: model)
        } else {
            Text("General settings are not available.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct GeneralTabContent: View {
    let model: AppModel
    @State private var startAtLogin = LoginItem.isEnabled
    @State private var loginError: String?
    @State private var nameText = ""
    @State private var nameLoaded = false
    @State private var setupMessage: String?
    @State private var setupError: String?

    var body: some View {
        Form {
            Section("Your name") {
                TextField("Name or email", text: $nameText, prompt: Text("e.g. rivera"))
                Text("Names or email parts that identify you in git and Office files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Save name") { confirmName() }
                    if !model.meWasSet {
                        Text("Not confirmed yet")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("Setup") {
                HStack {
                    Button("Import setup…") { importSetup() }
                    Button("Export setup…") { exportSetup() }
                }
                if let setupMessage {
                    Text(setupMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let setupError {
                    Label(setupError, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("Daily run") {
                DatePicker("Run at", selection: runTimeBinding, displayedComponents: .hourAndMinute)
                Text("Work Hours checks once a day and catches up after a wake.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Login") {
                Toggle("Start at login", isOn: Binding(
                    get: { startAtLogin },
                    set: { newValue in setLoginItem(newValue) }
                ))
                if let loginError {
                    Label(loginError, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
            Section("Sources") {
                let rows = SourceRows.rows(from: model.readerStatuses)
                if rows.isEmpty {
                    Text("No sources have run yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(row.name)
                                    .fontWeight(.medium)
                                Spacer()
                                Text(row.state)
                                    .foregroundStyle(row.isProblem ? Color.orange : Color.secondary)
                            }
                            if let last = row.lastSuccess {
                                Text("Last result: \(last.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(row.warnings, id: \.self) { warning in
                                Text("Warning: \(warning)")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
                Button("Run now") {
                    Task { await model.runNow() }
                }
                .disabled(model.isRunning || !model.canRead)
            }
            Section("Full Disk Access") {
                Label(model.fullDiskAccessGranted ? "Full Disk Access is on" : "Full Disk Access is off",
                      systemImage: model.fullDiskAccessGranted ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .foregroundStyle(model.fullDiskAccessGranted ? Color.green : Color.orange)
                Button("Open Full Disk Access Settings…") {
                    NSWorkspace.shared.open(FullDiskAccess.settingsURL)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            model.refreshPermission()
            startAtLogin = LoginItem.isEnabled
            if !nameLoaded {
                nameText = model.me.joined(separator: ", ")
                nameLoaded = true
            }
        }
    }

    private var runTimeBinding: Binding<Date> {
        Binding(
            get: {
                RunTimeText.date(minutes: model.runTimeMinutes, calendar: model.calendar,
                                 reference: model.clock.now) ?? model.clock.now
            },
            set: { newDate in
                model.runTimeMinutes = RunTimeText.minutes(from: newDate, calendar: model.calendar)
            }
        )
    }

    private func confirmName() {
        let values = nameText.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { String($0) }
        model.confirmMe(values)
        nameText = model.me.joined(separator: ", ")
        setupError = nil
    }

    private func importSetup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Import setup"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setupMessage = nil
        setupError = nil
        Task { @MainActor in
            do {
                let setup = try SetupFile.decode(try Data(contentsOf: url))
                let problems = try await model.setupProblems(in: setup)
                guard problems.isEmpty else {
                    setupError = problems.joined(separator: "\n")
                    return
                }
                let counts = try await model.setupImportCounts(for: setup)
                let alert = NSAlert()
                alert.messageText = "Import setup?"
                alert.informativeText = counts.summary + "\nNew items are added and matching ones replaced. Nothing is deleted."
                alert.addButton(withTitle: "Import")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                let result = try await model.importSetup(setup)
                nameText = model.me.joined(separator: ", ")
                setupMessage = result.summary
            } catch {
                setupError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
        }
    }

    private func exportSetup() {
        setupMessage = nil
        setupError = nil
        Task { @MainActor in
            do {
                let setup = try await model.exportSetup()
                let data = try setup.encode()
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.json]
                panel.nameFieldStringValue = "work-hours-setup.json"
                panel.title = "Export setup"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try data.write(to: url, options: .atomic)
                setupMessage = "Setup exported."
            } catch {
                setupError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
        }
    }

    private func setLoginItem(_ enabled: Bool) {
        do {
            if enabled {
                try LoginItem.enable()
            } else {
                try LoginItem.disable()
            }
            loginError = nil
            startAtLogin = LoginItem.isEnabled
        } catch {
            loginError = error.localizedDescription
            startAtLogin = LoginItem.isEnabled
        }
    }
}

#Preview("General") {
    PreviewHost { GeneralTabView(environment: $0).frame(width: 820, height: 540) }
}
