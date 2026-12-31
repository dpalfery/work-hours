import AppKit
import HoursApp
import HoursCore
import SwiftUI

struct ReviewView: View {
    let environment: AppEnvironment

    var body: some View {
        if let model = environment.model {
            ReviewScreenView(environment: environment, model: model)
        } else {
            VStack(spacing: 8) {
                Text("Review is not available")
                    .font(.title3)
                if let error = environment.storeErrorMessage {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(32)
            .frame(minWidth: 420, minHeight: 280)
        }
    }
}

private struct ReviewScreenView: View {
    let environment: AppEnvironment
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var controller: ReviewScreenModel
    @State private var showExport = false
    @State private var newCode = ""
    @State private var leftCode = ""
    @State private var rightCode = ""
    @State private var splitTime = Date()
    @State private var addStart = Date()
    @State private var addEnd = Date()
    @State private var addCode = ""

    init(environment: AppEnvironment, model: AppModel) {
        self.environment = environment
        self.model = model
        _controller = State(initialValue: ReviewScreenModel(model: model))
    }

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 240, idealWidth: 280, maxWidth: 340)
            detail
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 820, minHeight: 560)
        .task { controller.ensureInitialSelection() }
        .task(id: controller.selectedDay) {
            await controller.loadSelectedIfNeeded()
            resetDayInputs()
        }
        .onChange(of: controller.selectedAllocation) { _, allocation in
            configureInputs(for: allocation)
        }
        .sheet(isPresented: $showExport) {
            ExportSheet(environment: environment)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Review")
                    .font(.title2)
                Spacer()
                Button("Export…") { showExport = true }
                    .accessibilityLabel("Export hours")
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)
            List(selection: Binding<DayKey?>(
                get: { controller.selectedDay },
                set: { controller.select($0) }
            )) {
                ForEach(controller.summaries) { summary in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(HoursText.day(summary.day, calendar: model.calendar))
                                .fontWeight(.medium)
                            Spacer()
                            Text(HoursText.hours(summary.total))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Text(summary.state.label)
                            .font(.caption)
                            .foregroundStyle(stateColor(summary.state))
                    }
                    .padding(.vertical, 2)
                    .tag(summary.day)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(HoursText.day(summary.day, calendar: model.calendar)), \(summary.state.label), \(HoursText.hours(summary.total))")
                }
            }
            .listStyle(.sidebar)
            Divider()
            HStack {
                Button("Load older days") {
                    Task { await controller.loadOlder() }
                }
                .disabled(controller.loadingOlder)
                if controller.loadingOlder {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
            }
            .padding(10)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let result = controller.selectedResult {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(result)
                    if let error = controller.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    totalsSection
                    Divider()
                    timelineSection
                    if controller.alwaysRuleSuggestion != nil {
                        alwaysRuleOffer
                    }
                    if controller.selectedAllocation != nil {
                        Divider()
                        selectedSection
                    }
                    Divider()
                    addTimeSection
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if controller.selectedDay != nil {
            ProgressView("Loading day…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Choose a day", systemImage: "calendar",
                                   description: Text("Pick a day on the left to review its hours."))
        }
    }

    private func header(_ result: DayResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(HoursText.day(result.day, calendar: model.calendar))
                    .font(.title2)
                Text(ReviewSummaries.state(for: result).label)
                    .font(.callout)
                    .foregroundStyle(stateColor(ReviewSummaries.state(for: result)))
                Spacer()
                if controller.busy {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("Undo") {
                    Task { await controller.undo() }
                }
                .disabled(!controller.canUndo || controller.selectedIsConfirmed || controller.busy)
                .help("Undo the last correction on this day")
                if controller.selectedIsConfirmed {
                    Button("Reopen") {
                        Task { await controller.reopenSelectedDay() }
                    }
                    .disabled(controller.busy)
                } else {
                    Button("Confirm day") {
                        Task { await controller.confirmSelectedDay() }
                    }
                    .disabled(controller.busy || result.day >= model.today)
                    .help(result.day >= model.today ? "You can confirm a day once it is over" : "Lock these hours")
                }
            }
            HStack {
                Text("Booked")
                    .foregroundStyle(.secondary)
                Text(HoursText.hours(ReviewSummaries.assignedTotal(for: result)))
                    .fontWeight(.semibold)
                    .monospacedDigit()
                if !result.allocations.filter({ $0.status == .review }).isEmpty {
                    let reviewSeconds = result.allocations.filter { $0.status == .review }
                        .reduce(0) { $0 + $1.duration }
                    Text("· \(HoursText.hours(reviewSeconds)) needs a code")
                        .foregroundStyle(.orange)
                }
            }
            .font(.callout)
        }
    }

    private var totalsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Totals")
                .font(.headline)
            let totals = controller.codeTotals
            if totals.isEmpty {
                Text("No booked time yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(totals) { total in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(total.code)
                                .fontWeight(.semibold)
                            if let name = model.codes.first(where: { $0.code == total.code })?.name, !name.isEmpty {
                                Text(name)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(HoursText.hours(total.total))
                                .monospacedDigit()
                                .fontWeight(.medium)
                        }
                        Text("High \(HoursText.hours(total.high)) · Medium \(HoursText.hours(total.medium)) · Low \(HoursText.hours(total.low))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Timeline")
                    .font(.headline)
                Spacer()
                Toggle("Show time not counted", isOn: Binding(
                    get: { controller.showNotCounted },
                    set: { controller.showNotCounted = $0 }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            let rows = controller.timeline
            if rows.isEmpty {
                Text("Nothing to show.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, allocation in
                        timelineRow(allocation)
                    }
                }
            }
        }
    }

    private func timelineRow(_ allocation: Allocation) -> some View {
        let selected = controller.selectedAllocation == allocation
        let notCounted = ReviewTimeline.isNotCounted(allocation)
        return Button {
            Task { await controller.selectAllocation(allocation) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Text("\(shortTime(allocation.start))–\(shortTime(allocation.end))")
                    .monospacedDigit()
                    .frame(width: 142, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(ReviewTimeline.codeText(for: allocation))
                            .fontWeight(.semibold)
                        if let project = allocation.project, !project.isEmpty {
                            Text("· \(project)")
                                .foregroundStyle(.secondary)
                        }
                        Text("· \(allocation.confidence.rawValue.capitalized)")
                            .foregroundStyle(.secondary)
                    }
                    Text(ReviewTimeline.whyText(for: allocation))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(HoursText.hours(allocation.duration))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.16) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .opacity(notCounted ? 0.65 : 1)
        }
        .buttonStyle(.plain)
        .help(exactTimes(allocation))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(shortTime(allocation.start)) to \(shortTime(allocation.end)), \(ReviewTimeline.codeText(for: allocation)), \(allocation.project ?? "no project"), \(allocation.confidence.rawValue), \(ReviewTimeline.whyText(for: allocation))")
    }

    @ViewBuilder
    private var selectedSection: some View {
        if let allocation = controller.selectedAllocation {
            let active = activeCodes
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Selected piece")
                        .font(.headline)
                    Spacer()
                    Text("\(shortTime(allocation.start))–\(shortTime(allocation.end))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .help(exactTimes(allocation))
                }
                HStack(spacing: 8) {
                    Picker("Code", selection: $newCode) {
                        ForEach(active, id: \.code) { code in
                            Text(code.code).tag(code.code)
                        }
                    }
                    .frame(maxWidth: 180)
                    Button("Change code") {
                        guard !newCode.isEmpty else { return }
                        Task { await controller.changeCode(of: allocation, to: newCode) }
                    }
                    .disabled(newCode.isEmpty || newCode == allocation.code || controller.busy || controller.selectedIsConfirmed)
                    Button("Not work") {
                        Task { await controller.markNotWork(allocation) }
                    }
                    .disabled(controller.busy || controller.selectedIsConfirmed)
                    Spacer()
                }
                HStack(spacing: 8) {
                    DatePicker("Split at", selection: $splitTime, displayedComponents: .hourAndMinute)
                        .fixedSize()
                    Picker("Left code", selection: $leftCode) {
                        ForEach(active, id: \.code) { code in
                            Text(code.code).tag(code.code)
                        }
                    }
                    .frame(maxWidth: 130)
                    Picker("Right code", selection: $rightCode) {
                        ForEach(active, id: \.code) { code in
                            Text(code.code).tag(code.code)
                        }
                    }
                    .frame(maxWidth: 130)
                    Button("Split") {
                        let left = leftCode.isEmpty ? nil : leftCode
                        let right = rightCode.isEmpty ? nil : rightCode
                        Task { await controller.split(allocation, at: splitTime, leftCode: left, rightCode: right) }
                    }
                    .disabled(active.isEmpty || controller.busy || controller.selectedIsConfirmed)
                    Spacer()
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Evidence")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    if controller.evidenceLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else if controller.evidenceItems.isEmpty {
                        Text("No evidence items.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(controller.evidenceItems) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(item.kindLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text("\(shortTime(item.start))–\(shortTime(item.end))")
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                Text(item.detail)
                                    .font(.callout)
                                    .foregroundStyle(item.hasLocalDetail ? Color.primary : Color.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var alwaysRuleOffer: some View {
        if let suggestion = controller.alwaysRuleSuggestion,
           let project = controller.alwaysRuleProject {
            HStack {
                Text("Want this every time?")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Always do this for \(project)") {
                    environment.pendingRule = PendingRule(form: suggestion)
                    environment.requestedSettingsTab = .rules
                    openSettings()
                    NSApplication.shared.activate()
                }
                .disabled(controller.busy)
                .help("Open a new rule for this project")
                Spacer()
            }
        }
    }

    private var addTimeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add time the app missed")
                .font(.headline)
            HStack(spacing: 8) {
                DatePicker("Start", selection: $addStart, displayedComponents: .hourAndMinute)
                    .fixedSize()
                DatePicker("End", selection: $addEnd, displayedComponents: .hourAndMinute)
                    .fixedSize()
                Picker("Code", selection: $addCode) {
                    ForEach(activeCodes, id: \.code) { code in
                        Text(code.code).tag(code.code)
                    }
                }
                .frame(maxWidth: 140)
                Button("Add time") {
                    guard !addCode.isEmpty else { return }
                    Task { await controller.addTime(start: addStart, end: addEnd, code: addCode) }
                }
                .disabled(addCode.isEmpty || controller.busy || controller.selectedIsConfirmed)
            }
        }
    }

    private var activeCodes: [TimeCode] {
        let active = model.codes.filter(\.active)
        let current = controller.selectedAllocation?.code
        if let current, !active.contains(where: { $0.code == current }),
           let code = model.codes.first(where: { $0.code == current }) {
            return active + [code]
        }
        return active
    }

    private func resetDayInputs() {
        let calendar = model.calendar
        guard let day = controller.selectedDay,
              let start = CorrectionMath.defaultTime(on: day, hour: 10, calendar: calendar),
              let end = CorrectionMath.defaultTime(on: day, hour: 11, calendar: calendar) else {
            return
        }
        addStart = start
        addEnd = end
        if addCode.isEmpty || !activeCodes.contains(where: { $0.code == addCode }) {
            addCode = activeCodes.first?.code ?? ""
        }
        configureInputs(for: controller.selectedAllocation)
    }

    private func configureInputs(for allocation: Allocation?) {
        let codes = activeCodes
        let fallback = codes.first?.code ?? ""
        guard let allocation else {
            newCode = fallback
            leftCode = fallback
            rightCode = fallback
            return
        }
        newCode = allocation.code ?? fallback
        leftCode = allocation.code ?? fallback
        rightCode = allocation.code ?? fallback
        splitTime = allocation.start.addingTimeInterval(allocation.duration / 2)
    }

    private func stateColor(_ state: ReviewDayState) -> Color {
        switch state {
        case .needsReview: return .orange
        case .ready, .empty: return .secondary
        case .confirmed: return .green
        }
    }

    private func shortTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private func exactTimes(_ allocation: Allocation) -> String {
        let start = allocation.start.formatted(date: .omitted, time: .standard)
        let end = allocation.end.formatted(date: .omitted, time: .standard)
        return "\(start) – \(end)"
    }
}

struct ExportSheet: View {
    let environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Export")
                    .font(.title3)
                Spacer()
                Button("Done") { dismiss() }
            }
            if let source = environment.model {
                ExportContentView(source: source, copied: $copied)
            } else {
                Text("Export is not available.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 420)
    }
}

private struct ExportContentView: View {
    let source: AppModel
    @Binding var copied: Bool
    @State private var model: ExportScreenModel

    init(source: AppModel, copied: Binding<Bool>) {
        self.source = source
        self._copied = copied
        _model = State(initialValue: ExportScreenModel(model: source))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Picker("Period", selection: Binding(
                    get: { model.period },
                    set: { model.period = $0 }
                )) {
                    ForEach(ExportPeriod.allCases) { period in
                        Text(period.title).tag(period)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 180)
                DatePicker("Date", selection: Binding(
                    get: { model.referenceDate },
                    set: { model.referenceDate = $0 }
                ), displayedComponents: .date)
            }
            if model.isLoading {
                ProgressView("Loading…")
            }
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if let table = model.table {
                if let warning = table.warning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                Text("Days \(table.days.first?.description ?? "—") to \(table.days.last?.description ?? "—")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if table.rows.isEmpty {
                    ContentUnavailableView("No booked time", systemImage: "tablecells",
                                           description: Text("Only assigned time is exported."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Table(table.rows) {
                        TableColumn("Date") { row in Text(row.day.description) }
                        TableColumn("Code") { row in Text(row.code) }
                        TableColumn("Hours") { row in Text(row.hoursText).monospacedDigit() }
                    }
                    .frame(minHeight: 220)
                }
                HStack {
                    Spacer()
                    Button("Copy as table") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(table.tableText, forType: .string)
                        copied = true
                    }
                    Button("Save CSV…") { saveCSV(table.csv) }
                }
                if copied {
                    Text("Copied")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: RequestKey(period: model.period, date: model.referenceDate)) {
            copied = false
            await model.load()
        }
    }

    private func saveCSV(_ csv: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "work-hours.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(csv.utf8).write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private struct RequestKey: Equatable {
        let period: ExportPeriod
        let date: Date
    }
}

#Preview("Review") {
    PreviewHost { ReviewView(environment: $0) }
}

#Preview("Export") {
    PreviewHost { ExportSheet(environment: $0).frame(width: 620, height: 500) }
}
