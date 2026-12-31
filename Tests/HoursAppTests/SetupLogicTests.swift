import Foundation
import HoursCore
import HoursStore
import Testing
@testable import HoursApp

final class SetupLogicTests {
    private let calendar = utcCalendar()

    @Test func testValidationListsEveryProblemInPlainEnglish() {
        let id = UUID()
        let setup = SetupFile(
            version: 1,
            projects: [
                ProjectDefinition(name: "", patterns: ["("]),
                ProjectDefinition(name: "Dup", patterns: ["ok"]),
                ProjectDefinition(name: "Dup", patterns: [""]),
            ],
            codes: [
                TimeCode(code: "", name: ""),
                TimeCode(code: "A", name: "A"),
                TimeCode(code: "A", name: "B"),
            ],
            rules: [
                Rule(id: id, name: "", match: .init(projects: ["Missing"]),
                     assign: [.init(code: "GONE", maxHoursPerDay: 99)]),
                Rule(id: id, name: "Second", match: .init(projects: []), assign: []),
            ]
        )
        let problems = SetupValidation.problems(in: setup)
        let joined = problems.joined(separator: "\n")
        for expected in [
            "A project name cannot be blank",
            "Duplicate project name: Dup",
            "is not valid",
            "cannot be empty",
            "A code cannot be blank",
            "Duplicate code: A",
            "A rule name cannot be blank",
            "Duplicate rule ID",
            "Unknown project: Missing",
            "Unknown code: GONE",
            "Invalid cap for GONE",
            "No projects selected",
            "Assign rule has no steps",
        ] {
            #expect(joined.contains(expected), "missing problem: \(expected) in \(joined)")
        }
        #expect(SetupValidation.problems(in: SetupFile(
            version: 1,
            projects: [ProjectDefinition(name: "LARK", patterns: ["lark"])],
            codes: [TimeCode(code: "LARK", name: "Lark Insurance")],
            rules: [Rule(name: "Lark rule", match: .init(projects: ["LARK"]), assign: [.init(code: "LARK")])]
        )).first == nil)
    }

    @MainActor
    @Test func testNothingIsSavedWhenThereIsAProblem() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let rig = try await TestRig(readers: [], now: now, seedStore: false, confirmedMe: false)
        defer { rig.cleanup() }
        let setup = SetupFile(
            version: 1,
            projects: [ProjectDefinition(name: "LARK", patterns: ["("])],
            codes: [TimeCode(code: "LARK", name: "Lark Insurance")]
        )
        do {
            _ = try await rig.model.importSetup(setup)
            Issue.record("an invalid setup must not import")
        } catch let error as SetupImportError {
            #expect(error.problems.contains { $0.contains("is not valid") })
        }
        let projects = try await rig.store.projects()
        let codes = try await rig.store.codes()
        let rules = try await rig.store.rules()
        let pending = try await rig.store.pendingRecords(limit: 100)
        #expect(projects.isEmpty)
        #expect(codes.isEmpty)
        #expect(rules.isEmpty)
        #expect(pending.isEmpty)
    }

    @MainActor
    @Test func testImportCountsPartialFileAndImportingTwice() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let rig = try await TestRig(readers: [], now: now, seedStore: false, confirmedMe: false)
        defer { rig.cleanup() }
        let rule = Rule(name: "Lark rule", match: .init(projects: ["LARK"]), assign: [.init(code: "LARK")])
        let setup = SetupFile(
            version: 1,
            me: ["rivera"],
            projects: [ProjectDefinition(name: "LARK", patterns: ["lark insurance"])],
            codes: [TimeCode(code: "LARK", name: "Lark Insurance", projects: ["LARK"])],
            rules: [rule]
        )
        let before = try await rig.model.setupImportCounts(for: setup)
        #expect(before == SetupImportCounts(projectsAdded: 1, codesAdded: 1, rulesAdded: 1))
        let result = try await rig.model.importSetup(setup)
        await rig.model.waitForFollowUp()
        #expect(result == before)
        #expect(rig.model.meWasSet)
        #expect(rig.model.projects == setup.projects)
        #expect(rig.model.codes == setup.codes)
        #expect(rig.model.rules == setup.rules)

        let pending = try await rig.store.pendingRecords(limit: 100)
        #expect(Set(pending.map(\.table)) == ["projects", "codes", "rules"])
         let secondCounts = try await rig.model.setupImportCounts(for: setup)
        #expect(secondCounts == SetupImportCounts())
        _ = try await rig.model.importSetup(setup)
        let pendingAfter = try await rig.store.pendingRecords(limit: 100)
        #expect(pendingAfter == pending, "a second import changes nothing")

        // Missing lists leave what is stored alone.
        let partial = SetupFile(version: 1, projects: [ProjectDefinition(name: "New", patterns: ["new"])])
        let partialCounts = try await rig.model.importSetup(partial)
        await rig.model.waitForFollowUp()
        #expect(partialCounts == SetupImportCounts(projectsAdded: 1))
        #expect(rig.model.codes == setup.codes)
        #expect(rig.model.rules == setup.rules)
        #expect(rig.model.projects.map(\.name) == ["LARK", "New"])
    }

    @MainActor
    @Test func testExportThenImportIntoEmptyStoreGivesTheSameSetup() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let first = try await TestRig(readers: [], now: now, seedStore: false, confirmedMe: false,
                                      identitySuggestion: { ["rivera"] })
        defer { first.cleanup() }
        let setup = SetupFile(
            version: 1,
            me: ["rivera"],
            projects: [ProjectDefinition(name: "LARK", patterns: ["lark insurance"])],
            codes: [TimeCode(code: "LARK", name: "Lark Insurance", details: "Client work",
                             projects: ["LARK"], active: true)],
            rules: [Rule(name: "Lark rule", match: .init(projects: ["LARK"]), assign: [.init(code: "LARK")])]
        )
        _ = try await first.model.importSetup(setup)
        let exported = try await first.model.exportSetup()
        #expect(exported.projects == setup.projects)
        #expect(exported.codes == setup.codes)
        #expect(exported.rules == setup.rules)

        let second = try await TestRig(readers: [], now: now, seedStore: false, confirmedMe: false,
                                       identitySuggestion: { ["other"] })
        defer { second.cleanup() }
        _ = try await second.model.importSetup(exported)
        await second.model.waitForFollowUp()
        let exportedAgain = try await second.model.exportSetup()
        #expect(exportedAgain == exported)
    }

    @MainActor
    @Test func testMeSuggestionIsNotSavedWithoutTheUser() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let rig = try await TestRig(readers: [], now: now, seedStore: false, confirmedMe: false,
                                    identitySuggestion: { ["Sam Rivera", "sam@example.com"] })
        defer { rig.cleanup() }
        #expect(rig.model.me == ["Sam Rivera", "sam@example.com"])
        #expect(!(rig.model.meWasSet))
        #expect(rig.defaults.object(forKey: AppSettings.meKey) == nil)
        #expect(!(rig.model.setupStepIsDone))

        rig.model.confirmMe(["sam@example.com"])
        #expect(rig.model.meWasSet)
        #expect(rig.defaults.stringArray(forKey: AppSettings.meKey) == ["sam@example.com"])
        #expect(!(rig.model.setupStepIsDone))
        rig.model.markStartEmpty()
        #expect(rig.model.setupStepIsDone)

        rig.model.confirmMe([])
        #expect(rig.defaults.stringArray(forKey: AppSettings.meKey) == [])
        #expect(rig.model.meWasSet)
    }

    @Test func testSetupStepLogic() {
        let empty = SetupStepLogic.state(hasCodes: false, startedEmpty: false, meConfirmed: false)
        #expect(!(empty.isDone))
        #expect(!(empty.projectsAndCodesDone))
        let noMe = SetupStepLogic.state(hasCodes: true, startedEmpty: false, meConfirmed: false)
        #expect(noMe.projectsAndCodesDone)
        #expect(!(noMe.isDone))
        #expect(!(SetupStepLogic.shouldCloseByItself(fullDiskAccessGranted: true, state: noMe)))
        let done = SetupStepLogic.state(hasCodes: true, startedEmpty: false, meConfirmed: true)
        #expect(SetupStepLogic.isDone(hasCodes: true, startedEmpty: false, meConfirmed: true))
        #expect(SetupStepLogic.shouldCloseByItself(fullDiskAccessGranted: true, state: done))
        #expect(!(SetupStepLogic.shouldCloseByItself(fullDiskAccessGranted: false, state: done)))
        let emptyDone = SetupStepLogic.state(hasCodes: false, startedEmpty: true, meConfirmed: true)
        #expect(emptyDone.isDone)
        #expect(!(SetupStepLogic.isDone(hasCodes: false, startedEmpty: false, meConfirmed: true)))
    }

    @Test func testPlainWordsBecomePatternsAndBack() {
        let elmPattern = ProjectSettings.plainPattern(for: "elm")
        #expect(elmPattern != nil)
        let elm = ProjectMatcher([ProjectDefinition(name: "Elm", patterns: [elmPattern ?? ""])])
        #expect(elm.project(in: "elm") == "Elm")
        #expect(elm.project(in: "elm_api") == "Elm")
        #expect(elm.project(in: "/ELM/") == "Elm")
        #expect(elm.project(in: "helmet") == nil)
        #expect(elm.project(in: "elm2") == nil)

        let phrasePattern = ProjectSettings.plainPattern(for: "lark insurance")
        #expect(phrasePattern != nil)
        let lark = ProjectMatcher([ProjectDefinition(name: "Lark", patterns: [phrasePattern ?? ""])])
        for text in ["Lark Insurance", "lark-insurance", "lark_insurance", "larkinsurance", "LARK INSURANCE"] {
            #expect(lark.project(in: text) == "Lark")
        }
        #expect(lark.project(in: "lark insurances") == nil)

        #expect(ProjectSettings.plainWord(from: elmPattern ?? "") == "elm")
        #expect(ProjectSettings.plainWord(from: phrasePattern ?? "") == "lark insurance")
        #expect(ProjectSettings.plainWord(from: #"\blark\b"#) == nil)
        #expect(ProjectSettings.plainWord(from: "paper-?boat") == nil)

        let patterns = ProjectSettings.patterns(fromPlainText: "Lark Insurance\n\n  Elm  \nLark Insurance\n")
        #expect(patterns.count == 2)
        #expect(ProjectSettings.plainWords(from: patterns) == ["Lark Insurance", "Elm"])
    }

    @Test func testAddingClientWithExistingNewCodeOrReview() {
        let baseProjects = [ProjectDefinition(name: "ORCH", patterns: ["orch"])]
        let baseCodes = [TimeCode(code: "ORCH", name: "Orchard Health", projects: ["ORCH"])]

        let existing = ProjectSettings.addingClient(name: "Elm", words: ["elm", "elm airport"],
                                                    bookTo: .existingCode("ORCH"),
                                                    projects: baseProjects, codes: baseCodes)
        #expect(existing.projects.last?.name == "Elm")
        #expect(existing.projects.last?.patterns == [ProjectSettings.plainPattern(for: "elm") ?? "",
                        ProjectSettings.plainPattern(for: "elm airport") ?? ""])
        #expect(existing.codes.first?.projects == ["ORCH", "Elm"])

        let created = ProjectSettings.addingClient(name: "Elm", words: ["elm"],
                                                   bookTo: .newCode(code: "ELM", name: "Elm Airport"),
                                                   projects: baseProjects, codes: baseCodes)
        #expect(created.codes.last == TimeCode(code: "ELM", name: "Elm Airport", details: "",
                                                    projects: ["Elm"], active: true))

        let review = ProjectSettings.addingClient(name: "Elm", words: ["elm"],
                                                  bookTo: .decideInReview,
                                                  projects: baseProjects, codes: baseCodes)
        #expect(review.codes == baseCodes)
        #expect(review.projects.last?.name == "Elm")

        let advanced = ProjectSettings.addingClient(name: "Elm", words: ["elm"],
                                                    bookTo: .decideInReview,
                                                    projects: [], codes: [],
                                                    advancedPatterns: ["elm-[0-9]+"])
        #expect(advanced.projects.first?.patterns.last == "elm-[0-9]+")
    }

    @Test func testProjectRenamesAreFoundByPlace() {
        func projects(_ names: String...) -> [ProjectDefinition] { names.map { ProjectDefinition(name: $0, patterns: []) } }
        #expect(ProjectSettings.projectRenames(from: projects("A", "B"), to: projects("A", "B")) == [:])
        #expect(ProjectSettings.projectRenames(from: projects("A", "B"), to: projects("C", "D")) == ["A": "C", "B": "D"])
        #expect(ProjectSettings.projectRenames(from: projects("A"), to: projects("C", "New")) == ["A": "C"])
        #expect(ProjectSettings.projectRenames(from: projects("A", "B"), to: projects("B", "A")) == ["A": "B", "B": "A"], "nothing moves projects, so changed places are changed names")
        #expect(ProjectSettings.projectRenames(from: projects("A", "B"), to: projects("B")) == [:])
    }

    @MainActor
    @Test func testASuggestedNameIsNotExportedAsConfirmed() async throws {
        let rig = try await TestRig(now: utcDate(2026, 12, 22, 12, 0, calendar: calendar), confirmedMe: false)
        defer { rig.cleanup() }
        let before = try await rig.model.exportSetup()
        #expect(before.me == nil)
        rig.model.confirmMe(["Rivera"])
        let after = try await rig.model.exportSetup()
        #expect(after.me?.count == 1)
    }

    @MainActor
    @Test func testNothingIsReadUntilSetupIsDoneAndANewNameReadsAgain() async throws {
        let reader = FakeReader(name: "Git") { _, _ in ReaderResult(evidence: [], note: "") }
        let rig = try await TestRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])],
                                    now: utcDate(2026, 12, 22, 12, 0, calendar: calendar),
                                    seedStore: false, completedSetup: false)
        defer { rig.cleanup() }
        await rig.model.start()
        try await rig.model.importSetup(SetupFile(me: ["Rivera"], projects: TestSetup.projects, codes: TestSetup.codes))
        await rig.model.waitForFollowUp()
        let ran = await rig.model.runNow()
        #expect(!(ran))
        #expect(reader.callCount == 0)

        rig.model.markSetupComplete()
        await rig.model.tick()
        let before = reader.callCount
        #expect(before > 0)
        rig.model.confirmMe(["Rivera"])
        await rig.model.waitForFollowUp()
        #expect(reader.callCount == before, "the same name changes nothing")
        rig.model.confirmMe(["Rivera", "sam@example.com"])
        await rig.model.waitForFollowUp()
        #expect(reader.callCount > before)
    }

    @MainActor
    @Test func testNewClientWithNewCodeBooksHoursWithoutRestart() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let event = utcDate(2026, 12, 22, 10, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, context in
            guard let project = context.matcher.project(in: "new client work") else {
                return ReaderResult(evidence: [], note: "none")
            }
            return ReaderResult(evidence: [
                Evidence(id: "new-client", kind: .commit, start: event, project: project,
                         machine: "TestMac"),
            ], note: "1 commit")
        }
        let rig = try await TestRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])],
                                    now: now, seedStore: false)
        defer { rig.cleanup() }
        await rig.model.start()

        let updated = ProjectSettings.addingClient(name: "NewClient", words: ["new client"],
                                                   bookTo: .newCode(code: "NEWC", name: "New Client"),
                                                   projects: rig.model.projects, codes: rig.model.codes)
        let day = DayKey("2026-12-22")
        try await rig.model.saveProjects(updated.projects, codes: updated.codes,
                                         basedOn: rig.model.projects, basedOnCodes: rig.model.codes)
        await rig.model.waitForFollowUp()
        #expect(rig.model.codes.map(\.code) == ["NEWC"])
        #expect(rig.model.result(for: day)?.totals["NEWC"] ?? 0 > 0)
        #expect(rig.model.result(for: day)?.allocations.first?.code == "NEWC")
    }

    @MainActor
    @Test func testRenamingProjectMovesRulesAndCodesThroughTheModel() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let rig = try await TestRig(readers: [], now: now)
        defer { rig.cleanup() }
        await rig.model.start()
        try await rig.model.saveRules([
            Rule(name: "Orch rule", match: .init(projects: ["ORCH"]), assign: [.init(code: "ORCH")]),
        ])
        let beforeRename = try await rig.store.pendingRecords(limit: 500)
        try await rig.store.markPushed(beforeRename)
        var projects = rig.model.projects
        let index = try #require(projects.firstIndex { $0.name == "ORCH" })
        projects[index].name = "HEALTH"
        try await rig.model.saveProjects(projects, basedOn: rig.model.projects,
                                         renaming: ["ORCH": "HEALTH"])
        await rig.model.waitForFollowUp()
        #expect(rig.model.rules.first?.match.projects == ["HEALTH"])
        #expect(rig.model.codes.first { $0.code == "ORCH" }?.projects == ["HEALTH"])
        let pending = try await rig.store.pendingRecords(limit: 500)
        #expect(pending.contains { $0.table == "rules" })
        #expect(pending.contains { $0.table == "codes" })
        #expect(pending.contains { $0.table == "projects" && $0.id == "HEALTH" })
    }
}
