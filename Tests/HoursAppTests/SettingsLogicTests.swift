import Foundation
import HoursCore
import RuleDrafting
import Testing
@testable import HoursApp

final class SettingsLogicTests {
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

    @Test func testRuleVocabularyUsesActiveCodesSavedProjectsAndSeenProjects() {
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
        #expect(vocab.codes.map(\.code) == ["A"])
        #expect(vocab.projects == ["P1", "P2", "P3", "Private"])
        #expect(!(vocab.projects.contains("repo:foo")))
    }

    @Test func testRuleFormCoversEveryField() {
        let id = UUID()
        let original = Rule(id: id, name: "Complex", enabled: false, action: .assign,
                            match: .init(projects: ["ORCH", "ELM"]),
                            when: .init(days: [.mon, .wed, .fri], from: "08:30", to: "18:15"),
                            assign: [.init(code: "ORCH", maxHoursPerDay: 2), .init(code: "PRESALES")],
                            leftover: .nextRule, outsideWindow: .ignore, sourceText: "a sentence")
        let form = RuleForm(rule: original)
        #expect(form.id == id)
        #expect(form.name == "Complex")
        #expect(!(form.enabled))
        #expect(form.action == .assign)
        #expect(form.projects == ["ORCH", "ELM"])
        #expect(form.days == Set([.mon, .wed, .fri]))
        #expect(form.from == "08:30")
        #expect(form.to == "18:15")
        #expect(form.steps.map(\.code) == ["ORCH", "PRESALES"])
        #expect(form.steps.map(\.maxHoursPerDay) == [2, nil])
        #expect(form.leftover == .nextRule)
        #expect(form.outsideWindow == .ignore)
        #expect(form.sourceText == "a sentence")
        #expect(form.rule == original)

        let exclude = RuleForm(name: "No ORCH", enabled: true, action: .exclude,
                               projects: ["ORCH"], days: Set(Weekday.allCases),
                               from: "  ", to: "\n", steps: [], leftover: .ignore,
                               outsideWindow: .review, sourceText: nil)
        #expect(exclude.rule.when.from == nil)
        #expect(exclude.rule.when.to == nil)
        #expect(exclude.rule.action == .exclude)
    }

    @Test func testAlwaysRuleForProject() {
        let assign = RuleForm.alwaysRule(project: "ORCH", code: "ELM")
        #expect(assign.name == "ORCH rule")
        #expect(assign.action == .assign)
        #expect(assign.projects == ["ORCH"])
        #expect(assign.steps.map(\.code) == ["ELM"])
        #expect(assign.days == Set(Weekday.allCases))
        #expect(assign.from == "")
        #expect(assign.to == "")
        let exclude = RuleForm.alwaysRule(project: "ORCH", code: nil)
        #expect(exclude.action == .exclude)
        #expect(exclude.steps.isEmpty)
        let blank = RuleForm.alwaysRule(project: "ORCH", code: "  ")
        #expect(blank.action == .exclude)
    }

    @Test func testWhatBlocksARuleFromSaving() {
        let valid = validForm.rule
        let draftWithProblem = RuleDraft(rule: valid, assumptions: ["Every day."],
                                         problems: ["The sentence mentions ELM, but the rule does not."])
        var state = RuleEditingState(draft: draftWithProblem, vocabulary: vocabulary)
        #expect(!(state.canSave))
        #expect(state.blockingProblems.contains("The sentence mentions ELM, but the rule does not."))
        #expect(state.assumptions == ["Every day."])
        state.update(form: validForm)
        #expect(state.canSave)
        #expect(state.blockingProblems.isEmpty)

        let validDraft = RuleDraft(rule: valid)
        #expect(RuleEditingState(draft: validDraft, vocabulary: vocabulary).canSave)

        let unknownCode = Rule(name: "Bad", match: .init(projects: ["ORCH"]),
                               assign: [.init(code: "GONE")])
        let invalidDraft = RuleDraft(rule: unknownCode)
        var invalidState = RuleEditingState(draft: invalidDraft, vocabulary: vocabulary)
        #expect(!(invalidState.canSave))
        #expect(invalidState.validatorProblems.contains { $0.contains("GONE") })
        var fixedForm = RuleForm(rule: unknownCode)
        fixedForm.steps[0].code = "ORCH"
        invalidState.update(form: fixedForm)
        #expect(invalidState.canSave)

        var manual = RuleEditingState(form: validForm, vocabulary: vocabulary)
        #expect(manual.canSave)
        var invalidForm = validForm
        invalidForm.days = []
        manual.update(form: invalidForm)
        #expect(!(manual.canSave))
        #expect(manual.validatorProblems.contains { $0.lowercased().contains("days") })
    }

    @MainActor
    @Test func testRuleEditorModelAppliesDraftAndClearsProblemsOnEdit() {
        let draft = RuleDraft(rule: validForm.rule, assumptions: ["All day."],
                              problems: ["Sentence mismatch."])
        let editor = RuleEditorModel(draft: draft, vocabulary: vocabulary)
        #expect(editor.assumptions == ["All day."])
        #expect(!(editor.canSave))
        #expect(editor.blockingProblems.contains("Sentence mismatch."))
        editor.set(\.name, to: "Renamed")
        #expect(!(editor.canSave))
        editor.set(\.days, to: [.mon])
        #expect(editor.canSave)
        #expect(editor.draftProblems.isEmpty)
        let existing = [rule("Existing")]
        let candidates = editor.candidateRules(existing: existing)
        #expect(candidates.first?.name == "Renamed")
        #expect(candidates.count == 2)

        let invalid = RuleEditorModel(form: validForm, vocabulary: vocabulary, isNew: false)
        if let stepID = invalid.form.steps.first?.id {
            invalid.updateStep(id: stepID) { $0.code = "GONE" }
        }
        #expect(!(invalid.canSave))
        #expect(invalid.blockingProblems.contains { $0.contains("GONE") })
    }

    @Test func testRuleOrderingReordersAndUpserts() {
        let a = rule("A")
        let b = rule("B")
        let c = rule("C")
        let d = rule("D")
        let rules = [a, b, c, d]
        #expect(RuleOrdering.move(rules, from: IndexSet(integer: 0), to: 2).map(\.name) == ["B", "A", "C", "D"])
        #expect(RuleOrdering.move(rules, from: IndexSet(integer: 3), to: 0).map(\.name) == ["D", "A", "B", "C"])
        #expect(RuleOrdering.move(rules, from: IndexSet([1, 3]), to: 1).map(\.name) == ["A", "B", "D", "C"])
        #expect(RuleOrdering.move(rules, from: 0, to: 3).map(\.name) == ["B", "C", "D", "A"])
        #expect(RuleOrdering.move(rules, from: 2, to: 0).map(\.name) == ["C", "A", "B", "D"])

        let replacement = Rule(id: b.id, name: "B2", match: .init(projects: ["ORCH"]),
                               assign: [.init(code: "ELM")])
        #expect(RuleOrdering.upsert(replacement, in: rules).map(\.name) == ["A", "B2", "C", "D"])
        let fresh = rule("New")
        #expect(RuleOrdering.upsert(fresh, in: rules).map(\.name) == ["New", "A", "B", "C", "D"])
        #expect(RuleOrdering.upsert(fresh, in: rules, insertingAtTop: false).map(\.name) == ["A", "B", "C", "D", "New"])
    }

    @Test func testPreviewDaysAreLast14Unconfirmed() {
        var results: [DayResult] = []
        let base = utcDate(2026, 12, 1, 12, 0, calendar: utcCalendar())
        for index in 0..<20 {
            let date = base.addingTimeInterval(Double(index) * 86_400)
            let day = DayKey(date, calendar: utcCalendar())
            let confirmedAt = index == 17 ? date : nil
            results.append(DayResult(day: day, allocations: [], confirmedAt: confirmedAt))
        }
        let days = RulePreviewDays.lastUnconfirmed(from: results, count: 14)
        #expect(days.count == 14)
        #expect(days.first == DayKey("2026-12-20"))
        #expect(days.last == DayKey("2026-12-06"))
        #expect(!(days.contains(DayKey("2026-12-18"))))
        #expect(days == days.sorted(by: >))
        #expect(RulePreviewDays.lastUnconfirmed(from: results, count: 0).isEmpty)
        #expect(RulePreviewDays.lastUnconfirmed(from: Array(results.prefix(3)), count: 14).count == 3)

        let preview = RulePreview(days: days, before: ["ORCH": 3600, "ELM": 1800], after: ["ORCH": 7200])
        let rows = RulePreviewDisplay.rows(preview, codeOrder: ["ELM", "ORCH"])
        #expect(rows.map(\.code) == ["ELM", "ORCH"])
        #expect(rows[0].before == 1800)
        #expect(rows[0].after == 0)
        #expect(rows[0].delta == -1800)
        #expect(rows[0].changed)
        #expect(!(rows[1].before == rows[1].after))
    }

    @Test func testRunTimeKeepsItsClockTimeWhenTheClocksChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        for day in [8, 9] {
            let noon = utcDate(2026, 3, day, 12, 0, calendar: calendar)
            let date = try #require(RunTimeText.date(minutes: 420, calendar: calendar, reference: noon))
            #expect(RunTimeText.minutes(from: date, calendar: calendar) == 420)
        }
    }

    @Test func testANewNameDoesNotClearADraftsProblems() {
        let vocabulary = RuleVocabulary(projects: ["paper-boat"], codes: TestSetup.codes)
        var state = RuleEditingState(form: RuleForm(rule: TestSetup.rules[0]), vocabulary: vocabulary,
                                     draftProblems: ["Not understood: calls"], editedSinceDraft: false)
        var form = state.form
        form.name = "Another name"
        state.update(form: form)
        #expect(!(state.canSave))
        form.from = "09:00"
        state.update(form: form)
        #expect(state.canSave)
    }

    @Test func testDeletingACodeInUseNamesRulesAndPrefersInactive() {
        let paper = TestSetup.rules[0]
        let other = Rule(name: "ELM rule", match: .init(projects: ["ELM"]), assign: [.init(code: "ELM")])
        #expect(CodeSettings.rules(using: "ORCH", in: [paper, other]).map(\.name) == ["Paper-boat daytime"])
        #expect(CodeSettings.removalOutcome(code: "ORCH", rules: [paper, other]) == .ask(rules: ["Paper-boat daytime"]))
        let message = CodeSettings.removalMessage(code: "ORCH", rules: [paper, other])
        #expect(message.contains("Paper-boat daytime"))
        #expect(message.contains("inactive"))
        #expect(CodeSettings.removalOutcome(code: "UNUSED", rules: [paper, other]) == .remove)
        #expect(CodeSettings.removalMessage(code: "UNUSED", rules: [paper, other]) == "Remove UNUSED?")

        let codes = TestSetup.codes
        #expect(!(CodeSettings.removing(code: "ORCH", from: codes).contains { $0.code == "ORCH" }))
        let inactive = CodeSettings.settingActive(code: "ORCH", active: false, in: codes)
        #expect(inactive.first { $0.code == "ORCH" }?.active == false)
        #expect(inactive.count == codes.count)

        let existing = [TimeCode(code: "ORCH", name: "Orchard Health")]
        #expect(CodeSettings.validationProblem(for: TimeCode(code: "ORCH", name: "Orchard Health"),
                                                       existing: existing) == "A code with that name already exists")
        #expect(CodeSettings.validationProblem(for: TimeCode(code: "ORCH", name: "Orchard Health"),
                                                     existing: existing, originalCode: "ORCH") == nil)
        #expect(CodeSettings.validationProblem(for: TimeCode(code: " ", name: "X"), existing: existing) == "Enter a code")
        #expect(CodeSettings.validationProblem(for: TimeCode(code: "X", name: " "), existing: existing) == "Enter a name")
        let edited = CodeSettings.upserting(TimeCode(code: "NEW", name: "New"), in: existing,
                                            originalCode: "ORCH")
        #expect(edited.map(\.code) == ["NEW"])
        #expect(CodeSettings.upserting(TimeCode(code: "ADD", name: "Add"), in: existing).map(\.code) == ["ORCH", "ADD"])
    }

    @Test func testProjectPatternsTestAndSuggestions() {
        #expect(ProjectSettings.patternWarnings(for: ["\\bORCH\\b", "paper-?boat"]).isEmpty)
        let warnings = ProjectSettings.patternWarnings(for: ["(", "", "[a-"])
        #expect(warnings.count == 3)
        #expect(warnings.allSatisfy { $0.contains("valid") || $0.contains("empty") })
        let project = ProjectDefinition(name: "Bad", patterns: ["(", "ok"])
        #expect(ProjectSettings.warnings(for: project).count == 1)

        let definitions = [
            ProjectDefinition(name: "Paper", patterns: ["paper-?boat"]),
            ProjectDefinition(name: "ORCH", patterns: ["orchard[ -]?health|\\borch\\b"]),
        ]
        #expect(ProjectSettings.matchedProject(for: "Orchard Health sync", definitions: definitions) == "ORCH")
        #expect(ProjectSettings.matchedProject(for: "/Users/Sam/git/paper-boat", definitions: definitions) == "Paper")
        #expect(ProjectSettings.matchedProject(for: "/Users/Sam/git/other", definitions: definitions) == "repo:other")
        #expect(ProjectSettings.matchedProject(for: "/private/tmp/other", definitions: definitions) == nil)
        #expect(ProjectSettings.matchedProject(for: "  ", definitions: definitions) == nil)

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
        #expect(suggestions.map(\.project) == ["repo:foo", "repo:bar"])
        #expect(suggestions.first?.name == "foo")
        #expect(suggestions.first?.lastSeen == DayKey("2026-12-22"))
        #expect(suggestions.first?.total == 3600)

        let baseProjects = [ProjectDefinition(name: "Paper", patterns: ["paper"])]
        let added = ProjectSettings.adding(repo: "repo:foo", to: "Paper", projects: baseProjects)
        #expect(added.first?.patterns.count == 2)
        let again = ProjectSettings.adding(repo: "repo:foo", to: "Paper", projects: added)
        #expect(again.first?.patterns.count == 2)
        if let pattern = added.first?.patterns.last {
            let matcher = ProjectMatcher([ProjectDefinition(name: "Paper", patterns: [pattern])])
            #expect(matcher.project(forFolder: "/Users/Sam/git/foo") == "Paper")
            #expect(matcher.project(forFolder: "/Users/Sam/git/foobar") != "Paper")
        } else {
            Issue.record("adding a repo should append a pattern")
        }
        let created = ProjectSettings.adding(repo: "repo:new", to: "New Project", projects: baseProjects)
        #expect(created.map(\.name) == ["Paper", "New Project"])
        let notWork = ProjectSettings.markNotWork(repo: "repo:secret", projects: baseProjects)
        #expect(notWork.contains { $0.name == "Private" })
    }

    @Test func testSyncSettingsAndTokenHandling() throws {
        #expect(SyncSettingsLogic.serverProblem("https://sync.example.com") == nil)
        #expect(SyncSettingsLogic.serverProblem("  https://sync.example.com/  ") == nil)
        #expect(SyncSettingsLogic.serverProblem("http://localhost:8080") == nil)
        #expect(SyncSettingsLogic.serverProblem("http://127.0.0.1:8080") == nil)
        #expect(SyncSettingsLogic.serverProblem("http://example.com") != nil)
        #expect(SyncSettingsLogic.serverProblem("not a url") != nil)
        #expect(SyncSettingsLogic.serverProblem("") != nil)
        #expect(SyncSettingsLogic.normalizedServer("  https://x.test \n") == "https://x.test")

        let store = MemoryTokenStore()
        #expect(!(SyncSettingsLogic.hasStoredToken(in: store)))
        #expect(try SyncSettingsLogic.saveToken("  secret-token \n", to: store))
        #expect(try store.read() == "secret-token")
        #expect(SyncSettingsLogic.hasStoredToken(in: store))
        #expect(SyncSettingsLogic.tokenStatusText(stored: true).contains("never shown"))
        #expect(!(SyncSettingsLogic.tokenStatusText(stored: true).contains("secret-token")))
        #expect(!(try SyncSettingsLogic.saveToken("   ", to: store)))
        #expect(try store.read() == nil)
        #expect(!(SyncSettingsLogic.hasStoredToken(in: store)))
        #expect(SyncSettingsLogic.lastSyncText(nil) == "Never")
        #expect(!(SyncSettingsLogic.lastSyncText(Date()).isEmpty))
        #expect(SyncSettingsLogic.statusText(.disabled) == "Sync is not set up")
    }

    @Test func testRunTimeAndSourceRows() {
        #expect(RunTimeText.text(minutes: 7 * 60) == "07:00")
        #expect(RunTimeText.text(minutes: 18 * 60 + 5) == "18:05")
        #expect(RunTimeText.text(minutes: 25 * 60) == "01:00")
        let cal = utcCalendar()
        let reference = utcDate(2026, 12, 22, 12, 0, calendar: cal)
        let date = RunTimeText.date(minutes: 7 * 60 + 30, calendar: cal, reference: reference)
        #expect(date != nil)
        if let date {
            #expect(RunTimeText.minutes(from: date, calendar: cal) == 7 * 60 + 30)
        }
        let statuses = [
            ReaderStatus(name: "Git", lastSuccess: reference, note: "3 repos"),
            ReaderStatus(name: "Claude", note: "Not installed"),
            ReaderStatus(name: "Browser", error: "Read failed", needsAccess: true),
            ReaderStatus(name: "Files"),
        ]
        let rows = SourceRows.rows(from: statuses)
        #expect(rows.map(\.name) == ["Git", "Claude", "Browser", "Files"])
        #expect(rows[0].state == "3 repos")
        #expect(!(rows[0].isProblem))
        #expect(rows[1].state == "Not installed")
        #expect(rows[2].state == "Read failed")
        #expect(rows[2].isProblem)
        #expect(rows[3].state == "No result yet")
    }
}
