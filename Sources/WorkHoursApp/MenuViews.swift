import AppKit
import HoursApp
import HoursCore
import SwiftUI

struct MenuBarLabel: View {
    let environment: AppEnvironment
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: symbolName)
            .task { await launch() }
    }

    private var symbolName: String {
        guard let model = environment.model else { return "exclamationmark.triangle" }
        if model.isRunning { return "arrow.triangle.2.circlepath" }
        if !model.fullDiskAccessGranted { return "exclamationmark.triangle" }
        if !model.daysNeedingReview.isEmpty { return "clock.badge.exclamationmark" }
        return "clock"
    }

    private func launch() async {
        if environment.storeErrorMessage != nil {
            openWindow(id: "store-error")
            return
        }
        guard let model = await environment.startIfNeeded() else { return }
        model.refreshPermission()
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: AppSettings.setupCompleteKey) || !model.fullDiskAccessGranted
            || !model.setupStepIsDone {
            openWindow(id: "setup")
        }
        Task { [model] in
            while !Task.isCancelled {
                // Reading earlier would bring up macOS folder prompts before the setup window explains them.
                let ready = model.hasCompletedSetup && model.setupStepIsDone
                if ready { await model.tick() }
                try? await Task.sleep(for: .seconds(ready ? 60 : 2))
            }
        }
        Task { [model] in
            for await _ in NotificationCenter.default.notifications(named: NSWorkspace.didWakeNotification)
                where model.hasCompletedSetup && model.setupStepIsDone {
                await model.tick()
            }
        }
    }
}

struct MenuContentView: View {
    let environment: AppEnvironment
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if let error = environment.storeErrorMessage {
            VStack(alignment: .leading, spacing: 10) {
                Text("Work Hours cannot open its data")
                    .font(.headline)
                Text(error)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
            .padding(14)
            .frame(width: 380, alignment: .leading)
        } else if let model = environment.model {
            VStack(alignment: .leading, spacing: 8) {
                if model.isRunning {
                    Text("Reading…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                totalsSection(title: "Yesterday", totals: model.yesterdayTotals)
                totalsSection(title: "This week", totals: model.weekTotals)
                if !model.daysNeedingReview.isEmpty || model.hoursNeedingReview > 0 {
                    Text("Needs review: \(HoursText.hours(model.hoursNeedingReview))")
                        .font(.callout)
                }
                if let problem = model.problems.first {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                Divider()
                Button("Review…") {
                    openWindow(id: "review")
                    NSApplication.shared.activate()
                }
                Button("Run now") {
                    Task { await model.runNow() }
                }
                .disabled(model.isRunning || !model.canRead)
                Button("Settings…") {
                    openSettings()
                    NSApplication.shared.activate()
                }
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
            .padding(14)
            .frame(width: 280, alignment: .leading)
            .task {
                if environment.storeErrorMessage != nil {
                    openWindow(id: "store-error")
                } else if let model = await environment.startIfNeeded() {
                    model.refreshPermission()
                }
            }
        }
    }

    @ViewBuilder
    private func totalsSection(title: String, totals: [String: TimeInterval]) -> some View {
        if !totals.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(totals.keys.sorted(), id: \.self) { code in
                    HStack {
                        Text(code)
                        Spacer()
                        Text(HoursText.hours(totals[code] ?? 0))
                            .monospacedDigit()
                    }
                    .font(.callout)
                }
            }
        }
    }
}

struct StoreErrorView: View {
    let environment: AppEnvironment

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Work Hours cannot open its data")
                .font(.title3)
            Text(environment.storeErrorMessage ?? "The hours store could not be opened.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(24)
        .frame(width: 440, alignment: .leading)
    }
}
