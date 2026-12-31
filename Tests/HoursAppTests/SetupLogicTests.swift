import Foundation
import HoursCore
import HoursStore
import XCTest
@testable import HoursApp

final class SetupLogicTests: XCTestCase {
    private let calendar = utcCalendar()

    func testValidationListsEveryProblemInPlainEnglish() {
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
            XCTAssertTrue(joined.contains(expected), "missing problem: \(expected) in \(joined)")
        }
        XCTAssertNil(SetupValidation.problems(in: SetupFile(
            version: 1,
            projects: [ProjectDefinition(name: "LARK", patterns: ["lark"])],
            codes: [TimeCode(code: "LARK", name: "Lark Insurance")],
            rules: [Rule(name: "Lark rule", match: .init(projects: ["LARK"]), assign: [.init(code: "LARK")])]
        )).first)
    }

    @MainActor
    func testNothingIsSavedWhenThereIsAProblem() async throws {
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
            XCTFail("an invalid setup must not import")
        } catch let error as SetupImportError {
            XCTAssertTrue(error.problems.contains { $0.contains("is not valid") })
        }
        let projects = try await rig.store.projects()
        let codes = try await rig.store.codes()
        let rules = try await rig.store.rules()
        let pending = try await rig.store.pendingRecords(limit: 100)
        XCTAssertTrue(projects.isEmpty)
        XCTAssertTrue(codes.isEmpty)
        XCTAssertTrue(rules.isEmpty)
        XCTAssertTrue(pending.isEmpty)
    }

    @MainActor
    func testImportCountsPartialFileAndImportingTwice() async throws {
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
        XCTAssertEqual(before, SetupImportCounts(projectsAdded: 1, codesAdded: 1, rulesAdded: 1))
        let result = try await rig.model.importSetup(setup)
        await rig.model.waitForFollowUp()
        XCTAssertEqual(result, before)
        XCTAssertTrue(rig.model.meWasSet)
        XCTAssertEqual(rig.model.projects, setup.projects)
        XCTAssertEqual(rig.model.codes, setup.codes)
        XCTAssertEqual(rig.model.rules, setup.rules)

        let pending = try await rig.store.pendingRecords(limit: 100)
        XCTAssertEqual(Set(pending.map(\.table)), ["projects", "codes", "rules"])
         let secondCounts = try await rig.model.setupImportCounts(for: setup)
        XCTAssertEqual(secondCounts, SetupImportCounts())
        _ = try await rig.model.importSetup(setup)
        let pendingAfter = try await rig.store.pendingRecords(limit: 100)
        XCTAssertEqual(pendingAfter, pending, "a second import changes nothing")

        // Missing lists leave what is stored alone.
        let partial = SetupFile(version: 1, projects: [ProjectDefinition(name: "New", patterns: ["new"])])
        let partialCounts = try await rig.model.importSetup(partial)
        await rig.model.waitForFollowUp()
        XCTAssertEqual(partialCounts, SetupImportCounts(projectsAdded: 1))
        XCTAssertEqual(rig.model.codes, setup.codes)
        XCTAssertEqual(rig.model.rules, setup.rules)
        XCTAssertEqual(rig.model.projects.map(\.name), ["LARK", "New"])
    }

    @MainActor
    func testExportThenImportIntoEmptyStoreGivesTheSameSetup() async throws {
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
        XCTAssertEqual(exported.projects, setup.projects)
        XCTAssertEqual(exported.codes, setup.codes)
        XCTAssertEqual(exported.rules, setup.rules)

        let second = try await TestRig(readers: [], now: now, seedStore: false, confirmedMe: false,
                                       identitySuggestion: { ["other"] })
        defer { second.cleanup() }
        _ = try await second.model.importSetup(exported)
        await second.model.waitForFollowUp()
        let exportedAgain = try await second.model.exportSetup()
        XCTAssertEqual(exportedAgain, exported)
    }

    @MainActor
    func testMeSuggestionIsNotSavedWithoutTheUser() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let rig = try await TestRig(readers: [], now: now, seedStore: false, confirmedMe: false,
                                    identitySuggestion: { ["Sam Rivera", "sam@example.com"] })
        defer { rig.cleanup() }
        XCTAssertEqual(rig.model.me, ["Sam Rivera", "sam@example.com"])
        XCTAssertFalse(rig.model.meWasSet)
        XCTAssertNil(rig.defaults.object(forKey: AppSettings.meKey))
        XCTAssertFalse(rig.model.setupStepIsDone)

        rig.model.confirmMe(["sam@example.com"])
        XCTAssertTrue(rig.model.meWasSet)
        XCTAssertEqual(rig.defaults.stringArray(forKey: AppSettings.meKey), ["sam@example.com"])
        XCTAssertFalse(rig.model.setupStepIsDone)
        rig.model.markStartEmpty()
        XCTAssertTrue(rig.model.setupStepIsDone)

        rig.model.confirmMe([])
        XCTAssertEqual(rig.defaults.stringArray(forKey: AppSettings.meKey), [])
        XCTAssertTrue(rig.model.meWasSet)
    }

    func testSetupStepLogic() {
        let empty = SetupStepLogic.state(hasCodes: false, startedEmpty: false, meConfirmed: false)
        XCTAssertFalse(empty.isDone)
        XCTAssertFalse(empty.projectsAndCodesDone)
        let noMe = SetupStepLogic.state(hasCodes: true, startedEmpty: false, meConfirmed: false)
        XCTAssertTrue(noMe.projectsAndCodesDone)
        XCTAssertFalse(noMe.isDone)
        XCTAssertFalse(SetupStepLogic.shouldCloseByItself(fullDiskAccessGranted: true, state: noMe))
        let done = SetupStepLogic.state(hasCodes: true, startedEmpty: false, meConfirmed: true)
        XCTAssertTrue(SetupStepLogic.isDone(hasCodes: true, startedEmpty: false, meConfirmed: true))
        XCTAssertTrue(SetupStepLogic.shouldCloseByItself(fullDiskAccessGranted: true, state: done))
        XCTAssertFalse(SetupStepLogic.shouldCloseByItself(fullDiskAccessGranted: false, state: done))
        let emptyDone = SetupStepLogic.state(hasCodes: false, startedEmpty: true, meConfirmed: true)
        XCTAssertTrue(emptyDone.isDone)
        XCTAssertFalse(SetupStepLogic.isDone(hasCodes: false, startedEmpty: false, meConfirmed: true))
    }

    func testPlainWordsBecomePatternsAndBack() {
        let elmPattern = ProjectSettings.plainPattern(for: "elm")
        XCTAssertNotNil(elmPattern)
        let elm = ProjectMatcher([ProjectDefinition(name: "Elm", patterns: [elmPattern ?? ""])])
        XCTAssertEqual(elm.project(in: "elm"), "Elm")
        XCTAssertEqual(elm.project(in: "elm_api"), "Elm")
        XCTAssertEqual(elm.project(in: "/ELM/"), "Elm")
        XCTAssertNil(elm.project(in: "helmet"))
        XCTAssertNil(elm.project(in: "elm2"))

        let phrasePattern = ProjectSettings.plainPattern(for: "lark insurance")
        XCTAssertNotNil(phrasePattern)
        let lark = ProjectMatcher([ProjectDefinition(name: "Lark", patterns: [phrasePattern ?? ""])])
        for text in ["Lark Insurance", "lark-insurance", "lark_insurance", "larkinsurance", "LARK INSURANCE"] {
            XCTAssertEqual(lark.project(in: text), "Lark", text)
        }
        XCTAssertNil(lark.project(in: "lark insurances"))

        XCTAssertEqual(ProjectSettings.plainWord(from: elmPattern ?? ""), "elm")
        XCTAssertEqual(ProjectSettings.plainWord(from: phrasePattern ?? ""), "lark insurance")
        XCTAssertNil(ProjectSettings.plainWord(from: #"\blark\b"#))
        XCTAssertNil(ProjectSettings.plainWord(from: "paper-?boat"))

        let patterns = ProjectSettings.patterns(fromPlainText: "Lark Insurance\n\n  Elm  \nLark Insurance\n")
        XCTAssertEqual(patterns.count, 2)
        XCTAssertEqual(ProjectSettings.plainWords(from: patterns), ["Lark Insurance", "Elm"])
    }

    func testAddingClientWithExistingNewCodeOrReview() {
        let baseProjects = [ProjectDefinition(name: "ORCH", patterns: ["orch"])]
        let baseCodes = [TimeCode(code: "ORCH", name: "Orchard Health", projects: ["ORCH"])]

        let existing = ProjectSettings.addingClient(name: "Elm", words: ["elm", "elm airport"],
                                                    bookTo: .existingCode("ORCH"),
                                                    projects: baseProjects, codes: baseCodes)
        XCTAssertEqual(existing.projects.last?.name, "Elm")
        XCTAssertEqual(existing.projects.last?.patterns,
                       [ProjectSettings.plainPattern(for: "elm") ?? "",
                        ProjectSettings.plainPattern(for: "elm airport") ?? ""])
        XCTAssertEqual(existing.codes.first?.projects, ["ORCH", "Elm"])

        let created = ProjectSettings.addingClient(name: "Elm", words: ["elm"],
                                                   bookTo: .newCode(code: "ELM", name: "Elm Airport"),
                                                   projects: baseProjects, codes: baseCodes)
        XCTAssertEqual(created.codes.last, TimeCode(code: "ELM", name: "Elm Airport", details: "",
                                                    projects: ["Elm"], active: true))

        let review = ProjectSettings.addingClient(name: "Elm", words: ["elm"],
                                                  bookTo: .decideInReview,
                                                  projects: baseProjects, codes: baseCodes)
        XCTAssertEqual(review.codes, baseCodes)
        XCTAssertEqual(review.projects.last?.name, "Elm")

        let advanced = ProjectSettings.addingClient(name: "Elm", words: ["elm"],
                                                    bookTo: .decideInReview,
                                                    projects: [], codes: [],
                                                    advancedPatterns: ["elm-[0-9]+"])
        XCTAssertEqual(advanced.projects.first?.patterns.last, "elm-[0-9]+")
    }

    func testProjectRenamesAreFoundByPlace() {
        func projects(_ names: String...) -> [ProjectDefinition] { names.map { ProjectDefinition(name: $0, patterns: []) } }
        XCTAssertEqual(ProjectSettings.projectRenames(from: projects("A", "B"), to: projects("A", "B")), [:])
        XCTAssertEqual(ProjectSettings.projectRenames(from: projects("A", "B"), to: projects("C", "D")), ["A": "C", "B": "D"])
        XCTAssertEqual(ProjectSettings.projectRenames(from: projects("A"), to: projects("C", "New")), ["A": "C"])
        XCTAssertEqual(ProjectSettings.projectRenames(from: projects("A", "B"), to: projects("B", "A")), ["A": "B", "B": "A"],
                       "nothing moves projects, so changed places are changed names")
        XCTAssertEqual(ProjectSettings.projectRenames(from: projects("A", "B"), to: projects("B")), [:])
    }

    @MainActor
    func testASuggestedNameIsNotExportedAsConfirmed() async throws {
        let rig = try await TestRig(now: utcDate(2026, 12, 22, 12, 0, calendar: calendar), confirmedMe: false)
        defer { rig.cleanup() }
        let before = try await rig.model.exportSetup()
        XCTAssertNil(before.me)
        rig.model.confirmMe(["Rivera"])
        let after = try await rig.model.exportSetup()
        XCTAssertEqual(after.me?.count, 1)
    }

    @MainActor
    func testNothingIsReadUntilSetupIsDoneAndANewNameReadsAgain() async throws {
        let reader = FakeReader(name: "Git") { _, _ in ReaderResult(evidence: [], note: "") }
        let rig = try await TestRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])],
                                    now: utcDate(2026, 12, 22, 12, 0, calendar: calendar),
                                    seedStore: false, completedSetup: false)
        defer { rig.cleanup() }
        await rig.model.start()
        try await rig.model.importSetup(SetupFile(me: ["Rivera"], projects: TestSetup.projects, codes: TestSetup.codes))
        await rig.model.waitForFollowUp()
        let ran = await rig.model.runNow()
        XCTAssertFalse(ran)
        XCTAssertEqual(reader.callCount, 0)

        rig.model.markSetupComplete()
        await rig.model.tick()
        let before = reader.callCount
        XCTAssertGreaterThan(before, 0)
        rig.model.confirmMe(["Rivera"])
        await rig.model.waitForFollowUp()
        XCTAssertEqual(reader.callCount, before, "the same name changes nothing")
        rig.model.confirmMe(["Rivera", "sam@example.com"])
        await rig.model.waitForFollowUp()
        XCTAssertGreaterThan(reader.callCount, before)
    }

    @MainActor
    func testNewClientWithNewCodeBooksHoursWithoutRestart() async throws {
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
        XCTAssertEqual(rig.model.codes.map(\.code), ["NEWC"])
        XCTAssertGreaterThan(rig.model.result(for: day)?.totals["NEWC"] ?? 0, 0)
        XCTAssertEqual(rig.model.result(for: day)?.allocations.first?.code, "NEWC")
    }

    @MainActor
    func testRenamingProjectMovesRulesAndCodesThroughTheModel() async throws {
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
        let index = try XCTUnwrap(projects.firstIndex { $0.name == "ORCH" })
        projects[index].name = "HEALTH"
        try await rig.model.saveProjects(projects, basedOn: rig.model.projects,
                                         renaming: ["ORCH": "HEALTH"])
        await rig.model.waitForFollowUp()
        XCTAssertEqual(rig.model.rules.first?.match.projects, ["HEALTH"])
        XCTAssertEqual(rig.model.codes.first { $0.code == "ORCH" }?.projects, ["HEALTH"])
        let pending = try await rig.store.pendingRecords(limit: 500)
        XCTAssertTrue(pending.contains { $0.table == "rules" })
        XCTAssertTrue(pending.contains { $0.table == "codes" })
        XCTAssertTrue(pending.contains { $0.table == "projects" && $0.id == "HEALTH" })
    }
}
