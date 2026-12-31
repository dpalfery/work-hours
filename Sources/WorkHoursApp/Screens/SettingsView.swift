import HoursApp
import SwiftUI

struct SettingsView: View {
    let environment: AppEnvironment
    @State private var selectedTab: SettingsTab = .codes

    var body: some View {
        Group {
            if environment.model != nil {
                TabView(selection: $selectedTab) {
                    CodesTabView(environment: environment)
                        .tabItem { Label(SettingsTab.codes.title, systemImage: SettingsTab.codes.systemImage) }
                        .tag(SettingsTab.codes)
                    RulesTabView(environment: environment)
                        .tabItem { Label(SettingsTab.rules.title, systemImage: SettingsTab.rules.systemImage) }
                        .tag(SettingsTab.rules)
                    ProjectsTabView(environment: environment)
                        .tabItem { Label(SettingsTab.projects.title, systemImage: SettingsTab.projects.systemImage) }
                        .tag(SettingsTab.projects)
                    SourcesTabView(environment: environment)
                        .tabItem { Label(SettingsTab.sources.title, systemImage: SettingsTab.sources.systemImage) }
                        .tag(SettingsTab.sources)
                    SyncTabView(environment: environment)
                        .tabItem { Label(SettingsTab.sync.title, systemImage: SettingsTab.sync.systemImage) }
                        .tag(SettingsTab.sync)
                    GeneralTabView(environment: environment)
                        .tabItem { Label(SettingsTab.general.title, systemImage: SettingsTab.general.systemImage) }
                        .tag(SettingsTab.general)
                }
            } else {
                VStack(spacing: 8) {
                    Text("Settings are not available")
                        .font(.title3)
                    if let error = environment.storeErrorMessage {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(32)
            }
        }
        .frame(minWidth: 780, minHeight: 560)
        .task { applyRequest() }
        .onChange(of: environment.requestedSettingsTab) { _, _ in applyRequest() }
    }

    private func applyRequest() {
        guard let tab = environment.requestedSettingsTab else { return }
        selectedTab = tab
        environment.requestedSettingsTab = nil
    }
}

#Preview("Settings") {
    PreviewHost { SettingsView(environment: $0) }
}
