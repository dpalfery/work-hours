import HoursApp
import SwiftUI

struct SyncTabView: View {
    let environment: AppEnvironment

    var body: some View {
        if let model = environment.model {
            SyncTabContent(model: model)
        } else {
            Text("Sync is not available.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct SyncTabContent: View {
    let model: AppModel
    @State private var token = ""
    @State private var tokenStored = false
    @State private var tokenMessage: String?
    @State private var tokenError: String?

    private var serverProblem: String? {
        let text = SyncSettingsLogic.normalizedServer(model.syncServerURL)
        if text.isEmpty { return nil }
        return SyncSettingsLogic.serverProblem(text)
    }

    var body: some View {
        Form {
            Section("Server") {
                TextField("Server address", text: Binding(
                    get: { model.syncServerURL },
                    set: { model.syncServerURL = $0 }
                ))
                if let problem = serverProblem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                } else {
                    Text("Use an https address, or http on this Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Token") {
                SecureField("Token", text: $token)
                Text(SyncSettingsLogic.tokenStatusText(stored: tokenStored))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Save token") { saveToken() }
                    if let tokenMessage {
                        Text(tokenMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let tokenError {
                    Label(tokenError, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
            Section("Sync") {
                HStack(spacing: 10) {
                    Button("Test") {
                        Task { await model.syncNow() }
                    }
                    .disabled(model.isSyncing || SyncSettingsLogic.serverProblem(model.syncServerURL) != nil)
                    if model.isSyncing {
                        ProgressView().controlSize(.small)
                    }
                }
                Text("Last sync: \(SyncSettingsLogic.lastSyncText(model.lastSyncAt))")
                    .font(.callout)
                Text("Status: \(SyncSettingsLogic.statusText(model.syncStatus))")
                    .font(.callout)
                    .foregroundStyle(model.syncStatus.isFailure ? Color.red : Color.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            tokenStored = SyncSettingsLogic.hasStoredToken(in: model.tokenStore)
        }
    }

    private func saveToken() {
        do {
            let stored = try SyncSettingsLogic.saveToken(token, to: model.tokenStore)
            token = ""
            tokenStored = SyncSettingsLogic.hasStoredToken(in: model.tokenStore) || stored
            tokenMessage = stored ? "Token saved." : "Token removed."
            tokenError = nil
        } catch {
            tokenStored = SyncSettingsLogic.hasStoredToken(in: model.tokenStore)
            tokenError = String(((error as? LocalizedError)?.errorDescription ?? String(describing: error)).prefix(200))
            tokenMessage = nil
        }
    }
}

#Preview("Sync") {
    PreviewHost { SyncTabView(environment: $0).frame(width: 820, height: 540) }
}
