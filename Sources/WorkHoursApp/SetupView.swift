import AppKit
import HoursApp
import HoursCore
import MacUsageReader
import SwiftUI
import UniformTypeIdentifiers

private enum SetupPage {
    case projects
    case sources
}

struct SetupView: View {
    let environment: AppEnvironment
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var granted = false
    @State private var movedOn = false
    @State private var page: SetupPage = .projects
    @State private var showSourcesAfterProjects = true
    @State private var sourcesUnsaved = false
    @State private var nameText = ""
    @State private var nameLoaded = false
    @State private var stepMessage: String?
    @State private var stepError: String?
    @State private var importing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Work Hours")
                .font(.title2)
            Text("Work Hours reads signs of work already on this Mac, such as git commits, AI tool sessions, calls, journals, saved files, browser history and app usage. It works out your hours here and keeps everything on this Mac unless you choose to set up sync in Settings.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Full Disk Access lets it read browser history, Mac app usage and a few protected files.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if granted {
                Label("Full Disk Access is on", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            HStack {
                Button("Open Full Disk Access Settings…") {
                    NSWorkspace.shared.open(FullDiskAccess.settingsURL)
                }
                Button("Relaunch") { relaunch() }
            }
            Text("Without Full Disk Access, browser history, Mac app usage and some session files will be missing.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Divider()

            if let model = environment.model {
                switch page {
                case .projects:
                    stepsSection(model: model)
                case .sources:
                    sourcesStepSection(model: model)
                }
            }

            HStack {
                Spacer()
                if page == .projects {
                    Button("Continue") { continueSetup() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Skip for now") { moveOn() }
                    Button("Continue") { moveOn() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(sourcesUnsaved)
                }
            }
        }
        .padding(24)
        .frame(width: 720, alignment: .leading)
        .task {
            await prepare()
            await monitor()
        }
    }

    @ViewBuilder
    private func stepsSection(model: AppModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your projects and codes")
                .font(.headline)
            if model.codes.isEmpty && !model.startedEmptySetup {
                Text("Import a setup file, or start empty and add projects and codes in Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.startedEmptySetup && model.codes.isEmpty {
                Text("Starting empty. Add projects and codes in Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text("\(model.codes.count) codes ready.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Import setup file…") { pickSetupFile(model) }
                    .disabled(importing)
                Button("Start empty") {
                    model.markStartEmpty()
                    stepError = nil
                }
            }
            if importing {
                ProgressView().controlSize(.small)
            }
            Text("Your name")
                .font(.subheadline)
                .padding(.top, 4)
            TextField("Name or email", text: $nameText, prompt: Text("e.g. rivera"))
            Text("Names or email parts that identify you in git and Office files.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let stepMessage {
                Text(stepMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let stepError {
                Label(stepError, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func sourcesStepSection(model: AppModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sources")
                .font(.headline)
            Text("Tell Work Hours where your notes, calls and documents are. This step is optional; you can change it later in Settings.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SourcesEditorView(model: model, unsaved: $sourcesUnsaved)
                .frame(minHeight: 260, maxHeight: 360)
            if sourcesUnsaved {
                Text("You have changes that are not saved. Click Save to keep them, or Skip for now to drop them.")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
    }

    @MainActor
    private func prepare() async {
        if let model = environment.model {
            model.refreshPermission()
            granted = model.fullDiskAccessGranted
            await model.refresh()
            showSourcesAfterProjects = !model.hasCompletedSetup
            if !nameLoaded {
                nameText = model.me.joined(separator: ", ")
                nameLoaded = true
            }
        }
    }

    @MainActor
    private func monitor() async {
        while !Task.isCancelled {
            if let model = environment.model {
                model.refreshPermission()
                granted = model.fullDiskAccessGranted
                if page == .projects, !showSourcesAfterProjects,
                   SetupStepLogic.shouldCloseByItself(fullDiskAccessGranted: granted,
                                                      state: model.setupStepState) {
                    moveOn()
                    return
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    @MainActor
    private func pickSetupFile(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Import setup file"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing = true
        Task { await importFile(url, model: model) }
    }

    @MainActor
    private func importFile(_ url: URL, model: AppModel) async {
        stepMessage = nil
        stepError = nil
        defer { importing = false }
        do {
            let setup = try SetupFile.decode(try Data(contentsOf: url))
            let problems = try await model.setupProblems(in: setup)
            guard problems.isEmpty else {
                stepError = problems.joined(separator: "\n")
                return
            }
            let counts = try await model.importSetup(setup)
            nameText = model.me.joined(separator: ", ")
            stepMessage = counts.summary
        } catch {
            stepError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func continueSetup() {
        guard let model = environment.model else {
            moveOn()
            return
        }
        let values = nameText.split(whereSeparator: { $0 == "," || $0.isNewline }).map { String($0) }
        model.confirmMe(values)
        nameText = model.me.joined(separator: ", ")
        guard model.setupStepIsDone else {
            stepError = "Import a setup file or choose Start empty first."
            return
        }
        if showSourcesAfterProjects {
            page = .sources
        } else {
            moveOn()
        }
    }

    @MainActor
    private func moveOn() {
        guard !movedOn else { return }
        movedOn = true
        environment.model?.markSetupComplete()
        dismissWindow(id: "setup")
    }

    @MainActor
    private func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            guard error == nil else { return }
            Task { @MainActor in NSApplication.shared.terminate(nil) }
        }
    }
}
