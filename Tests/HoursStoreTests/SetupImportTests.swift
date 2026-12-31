import Foundation
import HoursCore
import Testing
@testable import HoursStore

final class SetupImportTests {
    @Test func testImportAddsReplacesOrdersAndNeverDeletes() async throws {
        let store = try HoursStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("SetupImport-\(UUID().uuidString).db"), machine: "Alpha")
        try await TestSetup.seed(store)
        let existingRule = TestSetup.rules[0]
        let newRule1 = Rule(id: UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000001")!,
                            name: "First new", match: .init(projects: ["ORCH"]),
                            assign: [.init(code: "ORCH")])
        let newRule2 = Rule(id: UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000002")!,
                            name: "Second new", match: .init(projects: ["LARK"]),
                            assign: [.init(code: "LARK")])
        var changedRule = existingRule
        changedRule.name = "Changed"
        let setup = SetupFile(
            version: 1,
            projects: [ProjectDefinition(name: "ORCH", patterns: ["changed"]),
                       ProjectDefinition(name: "NewClient", patterns: ["new client"])],
            codes: [TimeCode(code: "ORCH", name: "Orchard Health", details: "changed", projects: ["ORCH"], active: true),
                    TimeCode(code: "NEW", name: "New Code")],
            rules: [newRule1, newRule2, changedRule]
        )

        try await store.importSetup(setup)

        let projects = try await store.projects()
        #expect(projects.first { $0.name == "ORCH" }?.patterns == ["changed"])
        #expect(projects.last?.name == "NewClient")
        #expect(projects.contains { $0.name == "LARK" }, "import never deletes")
        let codes = try await store.codes()
        #expect(codes.first { $0.code == "ORCH" }?.details == "changed")
        #expect(codes.last?.code == "NEW")
        #expect(codes.contains { $0.code == "PRESALES" })
        let rules = try await store.rules()
        #expect(rules.map(\.name) == ["First new", "Second new", "Changed"])

        let pending = try await store.pendingRecords(limit: 500)
        #expect(!(pending.isEmpty))
        #expect(pending.allSatisfy { !$0.deleted })
        #expect(Set(pending.filter { $0.table == "projects" }.map(\.id)) == ["ORCH", "NewClient"])
        #expect(Set(pending.filter { $0.table == "codes" }.map(\.id)) == ["ORCH", "NEW"])
        #expect(Set(pending.filter { $0.table == "rules" }.map(\.id)) == Set([newRule1.id.uuidString, newRule2.id.uuidString, existingRule.id.uuidString]))
    }

    @Test func testImportingSameFileTwiceChangesNothing() async throws {
        let store = try HoursStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("SetupImport-\(UUID().uuidString).db"), machine: "Alpha")
        try await TestSetup.seed(store)
        let setup = SetupFile(version: 1,
                              projects: [ProjectDefinition(name: "NewClient", patterns: ["new client"])],
                              codes: [TimeCode(code: "NEW", name: "New Code")],
                              rules: [])
        try await store.importSetup(setup)
        let firstPending = try await store.pendingRecords(limit: 500)
        try await store.importSetup(setup)
        let secondPending = try await store.pendingRecords(limit: 500)
        #expect(secondPending == firstPending, "a second identical import does not rewrite rows")
        try await store.markPushed(secondPending)
        try await store.importSetup(setup)
        let afterPush = try await store.pendingRecords(limit: 500)
        #expect(afterPush.isEmpty)
    }

    @Test func testImportKeepsSyncedItemsAndAppendsAfterThem() async throws {
        let store = try HoursStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("SetupImport-\(UUID().uuidString).db"), machine: "Alpha")
        try await TestSetup.seed(store)
        let remote = SyncRecord(
            table: "projects", id: "Synced", updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            machine: "Beta",
            body: .object(["order": .int(100), "item": .object([
                "name": .string("Synced"), "patterns": .array([.string("synced")]),
            ])])
        )
        try await store.apply([remote])
        let setup = SetupFile(version: 1,
                              projects: [ProjectDefinition(name: "NewClient", patterns: ["new client"])])
        try await store.importSetup(setup)
        let names = try await store.projects().map(\.name)
        #expect(names.contains("Synced"))
        #expect(names.last == "NewClient")
        #expect(names.contains("LARK"))
    }

    @Test func testProjectRenameMovesRulesAndCodesInOneTransaction() async throws {
        let store = try HoursStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("SetupImport-\(UUID().uuidString).db"), machine: "Alpha")
        try await TestSetup.seed(store)
        try await store.saveRules([Rule(name: "Orch rule", match: .init(projects: ["ORCH"]),
                                        assign: [.init(code: "ORCH")])])
        try await store.markPushed(store.pendingRecords(limit: 500))
        var projects = try await store.projects()
        let index = try #require(projects.firstIndex { $0.name == "ORCH" })
        projects[index].name = "HEALTH"
        try await store.saveProjects(projects, basedOn: TestSetup.projects, renaming: ["ORCH": "HEALTH"])

        let rules = try await store.rules()
        #expect(rules[0].match.projects == ["HEALTH"])
        let codes = try await store.codes()
        #expect(codes.first { $0.code == "ORCH" }?.projects == ["HEALTH"])
        let pending = try await store.pendingRecords(limit: 500)
        let tables = Set(pending.map(\.table))
        #expect(tables.contains("projects"))
        #expect(tables.contains("rules"))
        #expect(tables.contains("codes"))
    }
}
