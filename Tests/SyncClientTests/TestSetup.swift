import Foundation
import HoursCore
import HoursStore

/// Made-up projects, codes and rules with the same shapes the app used to ship.
enum TestSetup {
    static let projects: [ProjectDefinition] = [
        ProjectDefinition(name: "LARK", patterns: ["lark[ -]?insurance|\\blark\\b|lark[^a-z]"]),
        ProjectDefinition(name: "ORCH", patterns: ["orch|orchard[ -]?health|orchard/contoso|\\borch\\b"]),
        ProjectDefinition(name: "Bluebird", patterns: ["bluebird"]),
        ProjectDefinition(name: "ELM", patterns: ["flyelm|/ELM/|\\bELM\\b|elm airport|elm international|ElmIntegrations"]),
        ProjectDefinition(name: "Harbor Company", patterns: ["harbor company|harbor\\.md|harbor power"]),
        ProjectDefinition(name: "Maple Kestrel", patterns: ["maple kestrel|maple|kestrel"]),
        ProjectDefinition(name: "ALTO", patterns: ["\\balto\\b"]),
        ProjectDefinition(name: "OAK", patterns: ["/OAK/|\\bOAKFIELD\\b"]),
        ProjectDefinition(name: "Northwind", patterns: ["northwind"]),
        ProjectDefinition(name: "Cloud Practice", patterns: ["cloud practice"]),
        ProjectDefinition(name: "K-Files", patterns: ["k-files"]),
        ProjectDefinition(name: "Cobalt", patterns: ["cobalt"]),
        ProjectDefinition(name: "Copper Resources", patterns: ["copper resources"]),
        ProjectDefinition(name: "Granite Energy Partners", patterns: ["granite energy"]),
        ProjectDefinition(name: "Summit", patterns: ["/summit"]),
        ProjectDefinition(name: "Fabrikam", patterns: ["notes/fabrikam/|\\bhorizon\\b|pipeline and intake"]),
        ProjectDefinition(name: "paper-boat", patterns: ["paper-?boat|paper-?dash|paper-?squad|pb-worktrees"]),
        ProjectDefinition(name: "Company internal", patterns: ["notes/contoso/"]),
    ]

    static let codes: [TimeCode] = [
        TimeCode(code: "ORCH", name: "Orchard Health", details: "Orchard Health client work", projects: ["ORCH"]),
        TimeCode(code: "LARK", name: "Lark Insurance", details: "Lark Insurance client work", projects: ["LARK"]),
        TimeCode(code: "ELM", name: "Elm Airport", details: "Elm Airport client work", projects: ["ELM"]),
        TimeCode(code: "PRESALES", name: "Business development / pre-sales",
                 details: "Prospects, proposals and pursuit calls",
                 projects: ["Bluebird", "Harbor Company", "Maple Kestrel", "ALTO", "Northwind", "K-Files",
                            "Cobalt", "Copper Resources", "Granite Energy Partners", "Summit"]),
        TimeCode(code: "INTERNAL", name: "Company internal", details: "Internal meetings, hiring and training",
                 projects: ["Company internal", "Cloud Practice", "Fabrikam"]),
    ]
    static let rules: [Rule] = [
        Rule(id: UUID(uuidString: "6B1F0B1E-0000-4000-8000-000000000001")!, name: "Paper-boat daytime",
             match: .init(projects: ["paper-boat"]),
             when: .init(days: Weekday.workdays, from: "08:00", to: "18:00"),
             assign: [.init(code: "ORCH", maxHoursPerDay: 2), .init(code: "PRESALES")],
             leftover: .review, outsideWindow: .ignore,
             sourceText: "Paper-boat on weekdays 8am to 6pm: first 2 hours ORCH, anything over that pre-sales."),
    ]

    /// Loads the fixture as rows seeded by an older version: 1970, machine "defaults", not pending.
    static func seed(_ store: HoursStore) async throws {
        let encoder = JSONEncoder()
        func json<T: Encodable>(_ item: T) throws -> JSONValue {
            try JSONDecoder().decode(JSONValue.self, from: try encoder.encode(item))
        }
        let epoch = Date(timeIntervalSince1970: 0)
        var records: [SyncRecord] = []
        for (index, item) in projects.enumerated() {
            records.append(SyncRecord(table: "projects", id: item.name, updatedAt: epoch,
                                      machine: "defaults",
                                      body: .object(["order": .int(Int64(index)), "item": try json(item)])))
        }
        for (index, item) in codes.enumerated() {
            records.append(SyncRecord(table: "codes", id: item.code, updatedAt: epoch,
                                      machine: "defaults",
                                      body: .object(["order": .int(Int64(index)), "item": try json(item)])))
        }
        for (index, item) in rules.enumerated() {
            records.append(SyncRecord(table: "rules", id: item.id.uuidString, updatedAt: epoch,
                                      machine: "defaults",
                                      body: .object(["order": .int(Int64(index)), "item": try json(item)])))
        }
        try await store.apply(records)
    }

    static let setupFile = SetupFile(version: 1, me: ["rivera"], projects: projects,
                                     codes: codes, rules: rules)
}
