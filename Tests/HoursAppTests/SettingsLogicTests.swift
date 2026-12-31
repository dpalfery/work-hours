import Foundation
import HoursCore
import RuleDrafting
import XCTest
@testable import HoursApp

final class SettingsLogicTests: XCTestCase {
    private func rule(_ name: String) -> Rule {
        Rule(name: name, match: .init(projects: ["ORCH"]), assign: [.init(code: "ORCH")])
    }

    private var vocabulary: RuleVocabulary {
        RuleVocabulary(projects: ["ORCH", "Private"], codes: TestSetup.codes)
    }

    private var validForm: RuleForm {
        RuleForm(name: "ORCH rule", projects: ["ORCH"], days: Set(Weekday.workdays),
                 from: "09:00", to: "17:00", steps: [.init(code: "ORCH")])
    }

    func testRuleVocabularyUsesActiveCodesSavedProjectsAndSeenProjects() {
        let codes = [
            TimeCode(code: "A", name: "A", active: true),
            TimeCode(code: "B", name: "B", active: false),
        ]
        let projects = [
            ProjectDefinition(name: "P1", patterns: ["p1"]),
            ProjectDefinition(name: "P2", patterns: ["p2"]),
        ]
        let day = DayKey("2026-12-22")
        let start = utcDate(2026, 12, 22, 9, 0, calendar: utcCalendar())
        let result = DayResult(day: day, allocations: [
            Allocation(start: start, end: start.addingTimeInterval(60), project: "P2", code: "A",
                       status: .assigned, confidence: .high, decidedBy: "x", reason: "x", evidenceIDs: []),
            Allocation(start: start, end: start.addingTimeInterval(60), project: "Private", code: nil,
                       status: .ignored, confidence: .low, decidedBy: "x", reason: "x", evidenceIDs: []),
            Allocation(start: start, end: start.addingTimeInterval(60), project: "repo:foo", code: nil,
                       status: .ignored, confidence: .low, decidedBy: "x", reason: "x", evidenceIDs: []),
            Allocation(start: start, end: start.addingTimeInterval(60), project: "P3", code: nil,
                       status: .review, confidence: .low, decidedBy: "x", reason: "x", evidenceIDs: []),
            Allocation(start: start, end: start.addingTimeInterval(60), project: nil, code: nil,
                       status: .review, confidence: .low, decidedBy: "x", reason: "x", evidenceIDs: []),
        ])
        let vocab = RuleVocabularyBuilder.vocabulary(codes: codes, projects: projects, results: [result])
        XCTAssertEqual(vocab.codes.map(\.code), ["A"])
        XCTAssertEqual(vocab.projects, ["P1", "P2", "P3", "Private"])
        XCTAssertFalse(vocab.projects.contains("repo:foo"))
    }

    func testRuleFormCoversEveryField() {
        let id = UUID()
        let original = Rule(id: id, name: "Complex", enabled: false, action: .assign,
                            match: .init(projects: ["ORCH", "ELM"]),
                            when: .init(days: [.mon, .wed, .fri], from: "08:30", to: "18:15"),
                            assign: [.init(code: "ORCH", maxHoursPerDay: 2), .init(code: "PRESALES")],
                            leftover: .nextRule, outsideWindow: .ignore, sourceText: "a sentence")
        let form = RuleForm(rule: original)
        XCTAssertEqual(form.id, id)
        XCTAssertEqual(form.name, "Complex")
        XCTAssertFalse(form.enabled)
        XCTAssertEqual(form.action, .assign)
        XCTAssertEqual(form.projects, ["ORCH", "ELM"])
        XCTAssertEqual(form.days, Set([.mon, .wed, .fri]))
        XCTAssertEqual(form.from, "08:30")
        XCTAssertEqual(form.to, "18:15")
        XCTAssertEqual(form.steps.map(\.code), ["ORCH", "PRESALES"])
        XCTAssertEqual(form.steps.map(\.maxHoursPerDay), [2, nil])
        XCTAssertEqual(form.leftover, .nextRule)
        XCTAssertEqual(form.outsideWindow, .ignore)
        XCTAssertEqual(form.sourceText, "a sentence")
        XCTAssertEqual(form.rule, original)

        let exclude = RuleForm(name: "No ORCH", enabled: true, action: .exclude,
                               projects: ["ORCH"], days: Set(Weekday.allCases),
                               from: "  ", to: "\n", steps: [], leftover: .ignore,
                               outsideWindow: .review, sourceText: nil)
        XCTAssertEqual(exclude.rule.when.from, nil)
        XCTAssertEqual(exclude.rule.when.to, nil)
        XCTAssertEqual(exclude.rule.action, .exclude)
    }

    func testAlwaysRuleForProject() {
        let assign = RuleForm.alwaysRule(project: "ORCH", code: "ELM")
        XCTAssertEqual(assign.name, "ORCH rule")
        XCTAssertEqual(assign.action, .assign)
        XCTAssertEqual(assign.projects, ["ORCH"])
        XCTAssertEqual(assign.steps.map(\.code), ["ELM"])
        XCTAssertEqual(assign.days, Set(Weekday.allCases))
        XCTAssertEqual(assign.from, "")
        XCTAssertEqual(assign.to, "")
        let exclude = RuleForm.alwaysRule(project: "ORCH", code: nil)
        XCTAssertEqual(exclude.action, .exclude)
        XCTAssertTrue(exclude.steps.isEmpty)
        let blank = RuleForm.alwaysRule(project: "ORCH", code: "  ")
        XCTAssertEqual(blank.action, .exclude)
    }

    func testWhatBlocksARuleFromSaving() {
        let valid = validForm.rule
        let draftWithProblem = RuleDraft(rule: valid, assumptions: ["Every day."],
                                         problems: ["The sentence mentions ELM, but the rule does not."])
        var state = RuleEditingState(draft: draftWithProblem, vocabulary: vocabulary)
        XCTAssertFalse(state.canSave)
        XCTAssertTrue(state.blockingProblems.contains("The sentence mentions ELM, but the rule does not."))
        XCTAssertEqual(state.assumptions, ["Every day."])
        state.update(form: validForm)
        XCTAssertTrue(state.canSave)
        XCTAssertTrue(state.blockingProblems.isEmpty)

        let validDraft = RuleDraft(rule: valid)
        XCTAssertTrue(RuleEditingState(draft: validDraft, vocabulary: vocabulary).canSave)

        let unknownCode = Rule(name: "Bad", match: .init(projects: ["ORCH"]),
                               assign: [.init(code: "GONE")])
        let invalidDraft = RuleDraft(rule: unknownCode)
        var invalidState = RuleEditingState(draft: invalidDraft, vocabulary: vocabulary)
        XCTAssertFalse(invalidState.canSave)
        XCTAssertTrue(invalidState.validatorProblems.contains { $0.contains("GONE") })
        var fixedForm = RuleForm(rule: unknownCode)
        fixedForm.steps[0].code = "ORCH"
        invalidState.update(form: fixedForm)
        XCTAssertTrue(invalidState.canSave)

        var manual = RuleEditingState(form: validForm, vocabulary: vocabulary)
        XCTAssertTrue(manual.canSave)
        var invalidForm = validForm
        invalidForm.days = []
        manual.update(form: invalidForm)
        XCTAssertFalse(manual.canSave)
        XCTAssertTrue(manual.validatorProblems.contains { $0.lowercased().contains("days") })
    }

    @MainActor
    func testRuleEditorModelAppliesDraftAndClearsProblemsOnEdit() {
        let draft = RuleDraft(rule: validForm.rule, assumptions: ["All day."],
                              problems: ["Sentence mismatch."])
        let editor = RuleEditorModel(draft: draft, vocabulary: vocabulary)
        XCTAssertEqual(editor.assumptions, ["All day."])
        XCTAssertFalse(editor.canSave)
        XCTAssertTrue(editor.blockingProblems.contains("Sentence mismatch."))
        editor.set(\.name, to: "Renamed")
        XCTAssertFalse(editor.canSave)
        editor.set(\.days, to: [.mon])
        XCTAssertTrue(editor.canSave)
        XCTAssertTrue(editor.draftProblems.isEmpty)
        let existing = [rule("Existing")]
        let candidates = editor.candidateRules(existing: existing)
        XCTAssertEqual(candidates.first?.name, "Renamed")
        XCTAssertEqual(candidates.count, 2)

        let invalid = RuleEditorModel(form: validForm, vocabulary: vocabulary, isNew: false)
        if let stepID = invalid.form.steps.first?.id {
            invalid.updateStep(id: stepID) { $0.code = "GONE" }
        }
        XCTAssertFalse(invalid.canSave)
        XCTAssertTrue(invalid.blockingProblems.contains { $0.contains("GONE") })
    }

    func testRuleOrderingReordersAndUpserts() {
        let a = rule("A")
        let b = rule("B")
        let c = rule("C")
        let d = rule("D")
        let rules = [a, b, c, d]
        XCTAssertEqual(RuleOrdering.move(rules, from: IndexSet(integer: 0), to: 2).map(\.name),
                       ["B", "A", "C", "D"])
        XCTAssertEqual(RuleOrdering.move(rules, from: IndexSet(integer: 3), to: 0).map(\.name),
                       ["D", "A", "B", "C"])
        XCTAssertEqual(RuleOrdering.move(rules, from: IndexSet([1, 3]), to: 1).map(\.name),
                       ["A", "B", "D", "C"])
        XCTAssertEqual(RuleOrdering.move(rules, from: 0, to: 3).map(\.name),
                       ["B", "C", "D", "A"])
        XCTAssertEqual(RuleOrdering.move(rules, from: 2, to: 0).map(\.name),
                       ["C", "A", "B", "D"])

        let replacement = Rule(id: b.id, name: "B2", match: .init(projects: ["ORCH"]),
                               assign: [.init(code: "ELM")])
        XCTAssertEqual(RuleOrdering.upsert(replacement, in: rules).map(\.name),
                       ["A", "B2", "C", "D"])
        let fresh = rule("New")
        XCTAssertEqual(RuleOrdering.upsert(fresh, in: rules).map(\.name),
                       ["New", "A", "B", "C", "D"])
        XCTAssertEqual(RuleOrdering.upsert(fresh, in: rules, insertingAtTop: false).map(\.name),
                       ["A", "B", "C", "D", "New"])
    }

    func testPreviewDaysAreLast14Unconfirmed() {
        var results: [DayResult] = []
        let base = utcDate(2026, 12, 1, 12, 0, calendar: utcCalendar())
        for index in 0..<20 {
            let date = base.addingTimeInterval(Double(index) * 86_400)
            let day = DayKey(date, calendar: utcCalendar())
            let confirmedAt = index == 17 ? date : nil
            results.append(DayResult(day: day, allocations: [], confirmedAt: confirmedAt))
        }
        let days = RulePreviewDays.lastUnconfirmed(from: results, count: 14)
        XCTAssertEqual(days.count, 14)
        XCTAssertEqual(days.first, DayKey("2026-12-20"))
        XCTAssertEqual(days.last, DayKey("2026-12-06"))
        XCTAssertFalse(days.contains(DayKey("2026-12-18")))
        XCTAssertEqual(days, days.sorted(by: >))
        XCTAssertTrue(RulePreviewDays.lastUnconfirmed(from: results, count: 0).isEmpty)
        XCTAssertEqual(RulePreviewDays.lastUnconfirmed(from: Array(results.prefix(3)), count: 14).count, 3)

        let preview = RulePreview(days: days, before: ["ORCH": 3600, "ELM": 1800], after: ["ORCH": 7200])
        let rows = RulePreviewDisplay.rows(preview, codeOrder: ["ELM", "ORCH"])
        XCTAssertEqual(rows.map(\.code), ["ELM", "ORCH"])
        XCTAssertEqual(rows[0].before, 1800)
        XCTAssertEqual(rows[0].after, 0)
        XCTAssertEqual(rows[0].delta, -1800)
        XCTAssertTrue(rows[0].changed)
        XCTAssertFalse(rows[1].before == rows[1].after)
    }

    func testRunTimeKeepsItsClockTimeWhenTheClocksChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for day in [8, 9] {
            let noon = utcDate(2026, 3, day, 12, 0, calendar: calendar)
            let date = try XCTUnwrap(RunTimeText.date(minutes: 420, calendar: calendar, reference: noon))
            XCTAssertEqual(RunTimeText.minutes(from: date, calendar: calendar), 420)
        }
    }

    func testANewNameDoesNotClearADraftsProblems() {
        let vocabulary = RuleVocabulary(projects: ["paper-boat"], codes: TestSetup.codes)
        var state = RuleEditingState(form: RuleForm(rule: TestSetup.rules[0]), vocabulary: vocabulary,
                                     draftProblems: ["Not understood: calls"], editedSinceDraft: false)
        var form = state.form
        form.name = "Another name"
        state.update(form: form)
        XCTAssertFalse(state.canSave)
        form.from = "09:00"
        state.update(form: form)
        XCTAssertTrue(state.canSave)
    }

    func testDeletingACodeInUseNamesRulesAndPrefersInactive() {
        let paper = TestSetup.rules[0]
        let other = Rule(name: "ELM rule", match: .init(projects: ["ELM"]), assign: [.init(code: "ELM")])
        XCTAssertEqual(CodeSettings.rules(using: "ORCH", in: [paper, other]).map(\.name),
                       ["Paper-boat daytime"])
        XCTAssertEqual(CodeSettings.removalOutcome(code: "ORCH", rules: [paper, other]),
                       .ask(rules: ["Paper-boat daytime"]))
        let message = CodeSettings.removalMessage(code: "ORCH", rules: [paper, other])
        XCTAssertTrue(message.contains("Paper-boat daytime"))
        XCTAssertTrue(message.contains("inactive"))
        XCTAssertEqual(CodeSettings.removalOutcome(code: "UNUSED", rules: [paper, other]), .remove)
        XCTAssertEqual(CodeSettings.removalMessage(code: "UNUSED", rules: [paper, other]), "Remove UNUSED?")

        let codes = TestSetup.codes
        XCTAssertFalse(CodeSettings.removing(code: "ORCH", from: codes).contains { $0.code == "ORCH" })
        let inactive = CodeSettings.settingActive(code: "ORCH", active: false, in: codes)
        XCTAssertEqual(inactive.first { $0.code == "ORCH" }?.active, false)
        XCTAssertEqual(inactive.count, codes.count)

        let existing = [TimeCode(code: "ORCH", name: "Orchard Health")]
        XCTAssertEqual(CodeSettings.validationProblem(for: TimeCode(code: "ORCH", name: "Orchard Health"),
                                                       existing: existing), "A code with that name already exists")
        XCTAssertNil(CodeSettings.validationProblem(for: TimeCode(code: "ORCH", name: "Orchard Health"),
                                                     existing: existing, originalCode: "ORCH"))
        XCTAssertEqual(CodeSettings.validationProblem(for: TimeCode(code: " ", name: "X"), existing: existing),
                       "Enter a code")
        XCTAssertEqual(CodeSettings.validationProblem(for: TimeCode(code: "X", name: " "), existing: existing),
                       "Enter a name")
        let edited = CodeSettings.upserting(TimeCode(code: "NEW", name: "New"), in: existing,
                                            originalCode: "ORCH")
        XCTAssertEqual(edited.map(\.code), ["NEW"])
        XCTAssertEqual(CodeSettings.upserting(TimeCode(code: "ADD", name: "Add"), in: existing).map(\.code),
                       ["ORCH", "ADD"])
    }

    func testProjectPatternsTestAndSuggestions() {
        XCTAssertTrue(ProjectSettings.patternWarnings(for: ["\\bORCH\\b", "paper-?boat"]).isEmpty)
        let warnings = ProjectSettings.patternWarnings(for: ["(", "", "[a-"])
        XCTAssertEqual(warnings.count, 3)
        XCTAssertTrue(warnings.allSatisfy { $0.contains("valid") || $0.contains("empty") })
        let project = ProjectDefinition(name: "Bad", patterns: ["(", "ok"])
        XCTAssertEqual(ProjectSettings.warnings(for: project).count, 1)

        let definitions = [
            ProjectDefinition(name: "Paper", patterns: ["paper-?boat"]),
            ProjectDefinition(name: "ORCH", patterns: ["orchard[ -]?health|\\borch\\b"]),
        ]
        XCTAssertEqual(ProjectSettings.matchedProject(for: "Orchard Health sync", definitions: definitions), "ORCH")
        XCTAssertEqual(ProjectSettings.matchedProject(for: "/Users/Sam/git/paper-boat", definitions: definitions),
                       "Paper")
        XCTAssertEqual(ProjectSettings.matchedProject(for: "/Users/Sam/git/other", definitions: definitions),
                       "repo:other")
        XCTAssertNil(ProjectSettings.matchedProject(for: "/private/tmp/other", definitions: definitions))
        XCTAssertNil(ProjectSettings.matchedProject(for: "  ", definitions: definitions))

        let cal = utcCalendar()
        func allocation(day: Int, project: String, minutes: Double) -> (DayKey, Allocation) {
            let date = utcDate(2026, 12, day, 9, 0, calendar: cal)
            let key = DayKey(date, calendar: cal)
            return (key, Allocation(start: date, end: date.addingTimeInterval(minutes * 60),
                                    project: project, code: nil, status: .ignored,
                                    confidence: .low, decidedBy: "x", reason: "x", evidenceIDs: []))
        }
        let foo1 = allocation(day: 21, project: "repo:foo", minutes: 30)
        let foo2 = allocation(day: 22, project: "repo:foo", minutes: 30)
        let bar = allocation(day: 20, project: "repo:bar", minutes: 60)
        let other = allocation(day: 22, project: "ORCH", minutes: 60)
        let results = [
            DayResult(day: foo1.0, allocations: [foo1.1, other.1]),
            DayResult(day: foo2.0, allocations: [foo2.1]),
            DayResult(day: bar.0, allocations: [bar.1]),
        ]
        let suggestions = ProjectSettings.repoProjects(from: results)
        XCTAssertEqual(suggestions.map(\.project), ["repo:foo", "repo:bar"])
        XCTAssertEqual(suggestions.first?.name, "foo")
        XCTAssertEqual(suggestions.first?.lastSeen, DayKey("2026-12-22"))
        XCTAssertEqual(suggestions.first?.total, 3600)

        let baseProjects = [ProjectDefinition(name: "Paper", patterns: ["paper"])]
        let added = ProjectSettings.adding(repo: "repo:foo", to: "Paper", projects: baseProjects)
        XCTAssertEqual(added.first?.patterns.count, 2)
        let again = ProjectSettings.adding(repo: "repo:foo", to: "Paper", projects: added)
        XCTAssertEqual(again.first?.patterns.count, 2)
        if let pattern = added.first?.patterns.last {
            let matcher = ProjectMatcher([ProjectDefinition(name: "Paper", patterns: [pattern])])
            XCTAssertEqual(matcher.project(forFolder: "/Users/Sam/git/foo"), "Paper")
            XCTAssertNotEqual(matcher.project(forFolder: "/Users/Sam/git/foobar"), "Paper")
        } else {
            XCTFail("adding a repo should append a pattern")
        }
        let created = ProjectSettings.adding(repo: "repo:new", to: "New Project", projects: baseProjects)
        XCTAssertEqual(created.map(\.name), ["Paper", "New Project"])
        let notWork = ProjectSettings.markNotWork(repo: "repo:secret", projects: baseProjects)
        XCTAssertTrue(notWork.contains { $0.name == "Private" })
    }

    func testSyncSettingsAndTokenHandling() throws {
        XCTAssertNil(SyncSettingsLogic.serverProblem("https://sync.example.com"))
        XCTAssertNil(SyncSettingsLogic.serverProblem("  https://sync.example.com/  "))
        XCTAssertNil(SyncSettingsLogic.serverProblem("http://localhost:8080"))
        XCTAssertNil(SyncSettingsLogic.serverProblem("http://127.0.0.1:8080"))
        XCTAssertNotNil(SyncSettingsLogic.serverProblem("http://example.com"))
        XCTAssertNotNil(SyncSettingsLogic.serverProblem("not a url"))
        XCTAssertNotNil(SyncSettingsLogic.serverProblem(""))
        XCTAssertEqual(SyncSettingsLogic.normalizedServer("  https://x.test \n"), "https://x.test")

        let store = MemoryTokenStore()
        XCTAssertFalse(SyncSettingsLogic.hasStoredToken(in: store))
        XCTAssertTrue(try SyncSettingsLogic.saveToken("  secret-token \n", to: store))
        XCTAssertEqual(try store.read(), "secret-token")
        XCTAssertTrue(SyncSettingsLogic.hasStoredToken(in: store))
        XCTAssertTrue(SyncSettingsLogic.tokenStatusText(stored: true).contains("never shown"))
        XCTAssertFalse(SyncSettingsLogic.tokenStatusText(stored: true).contains("secret-token"))
        XCTAssertFalse(try SyncSettingsLogic.saveToken("   ", to: store))
        XCTAssertNil(try store.read())
        XCTAssertFalse(SyncSettingsLogic.hasStoredToken(in: store))
        XCTAssertEqual(SyncSettingsLogic.lastSyncText(nil), "Never")
        XCTAssertFalse(SyncSettingsLogic.lastSyncText(Date()).isEmpty)
        XCTAssertEqual(SyncSettingsLogic.statusText(.disabled), "Sync is not set up")
    }

    func testRunTimeAndSourceRows() {
        XCTAssertEqual(RunTimeText.text(minutes: 7 * 60), "07:00")
        XCTAssertEqual(RunTimeText.text(minutes: 18 * 60 + 5), "18:05")
        XCTAssertEqual(RunTimeText.text(minutes: 25 * 60), "01:00")
        let cal = utcCalendar()
        let reference = utcDate(2026, 12, 22, 12, 0, calendar: cal)
        let date = RunTimeText.date(minutes: 7 * 60 + 30, calendar: cal, reference: reference)
        XCTAssertNotNil(date)
        if let date {
            XCTAssertEqual(RunTimeText.minutes(from: date, calendar: cal), 7 * 60 + 30)
        }
        let statuses = [
            ReaderStatus(name: "Git", lastSuccess: reference, note: "3 repos"),
            ReaderStatus(name: "Claude", note: "Not installed"),
            ReaderStatus(name: "Browser", error: "Read failed", needsAccess: true),
            ReaderStatus(name: "Files"),
        ]
        let rows = SourceRows.rows(from: statuses)
        XCTAssertEqual(rows.map(\.name), ["Git", "Claude", "Browser", "Files"])
        XCTAssertEqual(rows[0].state, "3 repos")
        XCTAssertFalse(rows[0].isProblem)
        XCTAssertEqual(rows[1].state, "Not installed")
        XCTAssertEqual(rows[2].state, "Read failed")
        XCTAssertTrue(rows[2].isProblem)
        XCTAssertEqual(rows[3].state, "No result yet")
    }
}
