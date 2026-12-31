import XCTest
import HoursCore
@testable import RuleDrafting

// MARK: - Helpers

private struct FakeRuleModel: RuleModel {
    let fields: DraftFields
    func draft(_ sentence: String, vocabulary: RuleVocabulary) async throws -> DraftFields {
        fields
    }
}

private struct ThrowingRuleModel: RuleModel {
    struct Boom: Error {}
    func draft(_ sentence: String, vocabulary: RuleVocabulary) async throws -> DraftFields {
        throw Boom()
    }
}

private let vocabulary: RuleVocabulary = {
    var projects = ["paper-boat"]
    for code in TestSetup.codes {
        for project in code.projects where !projects.contains(project) {
            projects.append(project)
        }
    }
    return RuleVocabulary(projects: projects, codes: TestSetup.codes)
}()

private let allDays = Weekday.allCases.map(\.rawValue)
private let weekdays = Weekday.workdays.map(\.rawValue)
private let weekend = [Weekday.sat.rawValue, Weekday.sun.rawValue]

private func step(_ code: String, _ cap: Double? = nil) -> DraftFields.Step {
    DraftFields.Step(code: code, maxHoursPerDay: cap)
}

private func fields(_ projects: [String], action: Rule.Action = .assign, days: [String]? = nil,
                    from: String? = nil, to: String? = nil, steps: [DraftFields.Step] = [],
                    leftover: Rule.Fallback? = nil, outside: Rule.Fallback? = nil) -> DraftFields {
    DraftFields(projects: projects, action: action, days: days, from: from, to: to,
                steps: steps, leftover: leftover, outsideWindow: outside)
}

private func draft(_ sentence: String, _ fields: DraftFields) async throws -> RuleDraft {
    try await RuleDrafter(model: FakeRuleModel(fields: fields)).draft(sentence, vocabulary: vocabulary)
}

private struct WrongDraft {
    let name: String
    let fields: DraftFields
    let expected: String
}

private struct SentenceCase {
    let sentence: String
    let right: DraftFields
    let wrong: [WrongDraft]
}

private let sentenceCases: [SentenceCase] = [
    SentenceCase(
        sentence: "paper-boat on weekdays 8am to 6pm: first 2 hours ORCH, anything over that pre-sales",
        right: fields(["paper-boat"], days: weekdays, from: "08:00", to: "18:00",
                      steps: [step("ORCH", 2), step("PRESALES")]),
        wrong: [
                        WrongDraft(name: "dropped second code",
                       fields: fields(["paper-boat"], days: weekdays, from: "08:00", to: "18:00",
                                      steps: [step("ORCH", 2)]),
                       expected: "further step"),
                                    WrongDraft(name: "missing project",
                       fields: fields([], days: weekdays, from: "08:00", to: "18:00",
                                      steps: [step("ORCH", 2), step("PRESALES")]),
                       expected: "mentions project paper-boat"),
                        WrongDraft(name: "extra code",
                       fields: fields(["paper-boat"], days: weekdays, from: "08:00", to: "18:00",
                                      steps: [step("ORCH", 2), step("PRESALES"), step("ELM")]),
                       expected: "uses code ELM"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["paper-boat"], action: .exclude, days: weekdays,
                                      from: "08:00", to: "18:00"),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "ELM work between 9 and 5 goes to ELM up to 4 hours, then internal",
        right: fields(["ELM"], from: "09:00", to: "17:00", steps: [step("ELM", 4), step("INTERNAL")]),
        wrong: [
                        WrongDraft(name: "dropped second code",
                       fields: fields(["ELM"], from: "09:00", to: "17:00", steps: [step("ELM", 4)]),
                       expected: "further step"),
                                                WrongDraft(name: "wrong project",
                       fields: fields(["LARK"], from: "09:00", to: "17:00", steps: [step("ELM", 4), step("INTERNAL")]),
                       expected: "mentions project ELM"),
        ]
    ),
    SentenceCase(
        sentence: "ignore anything on LARK",
        right: fields(["LARK"], action: .exclude),
        wrong: [
                        WrongDraft(name: "assigned with no steps", fields: fields(["LARK"]), expected: "does not exclude"),
                        WrongDraft(name: "assigned with step",
                       fields: fields(["LARK"], steps: [step("LARK")]), expected: "does not exclude"),
                        WrongDraft(name: "wrong project",
                       fields: fields(["ELM"], action: .exclude), expected: "mentions project LARK"),
                        WrongDraft(name: "exclude with steps",
                       fields: fields(["LARK"], action: .exclude, steps: [step("LARK")]),
                       expected: "assignment steps"),
        ]
    ),
    SentenceCase(
        sentence: "ORCH goes to ORCH, 6 hours max, check with me after that",
        right: fields(["ORCH"], steps: [step("ORCH", 6)], leftover: .review),
        wrong: [
                                    WrongDraft(name: "wrong code",
                       fields: fields(["ORCH"], steps: [step("ELM")], leftover: .review),
                       expected: "uses code ELM"),
                        WrongDraft(name: "missing project",
                       fields: fields([], steps: [step("ORCH", 6)], leftover: .review),
                       expected: "mentions project ORCH"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["ORCH"], action: .exclude), expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat weekdays: first two hours ORCH, rest to pre-sales",
        right: fields(["paper-boat"], days: weekdays, steps: [step("ORCH", 2), step("PRESALES")]),
        wrong: [
                                                WrongDraft(name: "dropped second code",
                       fields: fields(["paper-boat"], days: weekdays, steps: [step("ORCH", 2)]),
                       expected: "further step"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat every day 9am to 5pm, first 90 minutes ELM, then ORCH",
        right: fields(["paper-boat"], days: allDays, from: "09:00", to: "17:00",
                      steps: [step("ELM", 1.5), step("ORCH")]),
        wrong: [
                                    WrongDraft(name: "wrong order",
                       fields: fields(["paper-boat"], days: allDays, from: "09:00", to: "17:00",
                                      steps: [step("ORCH"), step("ELM", 1.5)]),
                       expected: "out of the order"),
                        WrongDraft(name: "dropped second code",
                       fields: fields(["paper-boat"], days: allDays, from: "09:00", to: "17:00",
                                      steps: [step("ELM", 1.5)]),
                       expected: "further step"),
        ]
    ),
    SentenceCase(
        sentence: "LARK on Monday and Wednesday from 8:30am to 12:30pm goes to LARK",
        right: fields(["LARK"], days: ["mon", "wed"], from: "08:30", to: "12:30", steps: [step("LARK")]),
        wrong: [
                        WrongDraft(name: "wrong project",
                       fields: fields(["ELM"], days: ["mon", "wed"], from: "08:30", to: "12:30",
                                      steps: [step("LARK")]),
                       expected: "mentions project LARK"),
                        WrongDraft(name: "extra code",
                       fields: fields(["LARK"], days: ["mon", "wed"], from: "08:30", to: "12:30",
                                      steps: [step("LARK"), step("ELM")]),
                       expected: "uses code ELM"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["LARK"], action: .exclude, days: ["mon", "wed"],
                                      from: "08:30", to: "12:30"),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "ignore LARK on weekends",
        right: fields(["LARK"], action: .exclude, days: weekend),
        wrong: [
                        WrongDraft(name: "assigned with no steps", fields: fields(["LARK"], days: weekend),
                       expected: "does not exclude"),
                        WrongDraft(name: "assigned with step",
                       fields: fields(["LARK"], days: weekend, steps: [step("LARK")]),
                       expected: "does not exclude"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat before 9am goes to ORCH",
        right: fields(["paper-boat"], to: "09:00", steps: [step("ORCH")]),
        wrong: [
                                    WrongDraft(name: "wrong code",
                       fields: fields(["paper-boat"], to: "09:00", steps: [step("PRESALES")]),
                       expected: "uses code PRESALES"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["paper-boat"], action: .exclude, to: "09:00"),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat after 6pm goes to internal",
        right: fields(["paper-boat"], from: "18:00", steps: [step("INTERNAL")]),
        wrong: [
                        WrongDraft(name: "wrong code",
                       fields: fields(["paper-boat"], from: "18:00", steps: [step("PRESALES")]),
                       expected: "mentions code INTERNAL"),
                        WrongDraft(name: "missing project",
                       fields: fields([], from: "18:00", steps: [step("INTERNAL")]),
                       expected: "mentions project paper-boat"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["paper-boat"], action: .exclude, from: "18:00"),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "ELM on weekdays 9-5: first 3 hours ELM, anything over internal",
        right: fields(["ELM"], days: weekdays, from: "09:00", to: "17:00",
                      steps: [step("ELM", 3), step("INTERNAL")]),
        wrong: [
                                    WrongDraft(name: "dropped second code",
                       fields: fields(["ELM"], days: weekdays, from: "09:00", to: "17:00",
                                      steps: [step("ELM", 3)]),
                       expected: "further step"),
                        WrongDraft(name: "wrong project",
                       fields: fields(["paper-boat"], days: weekdays, from: "09:00", to: "17:00",
                                      steps: [step("ELM", 3), step("INTERNAL")]),
                       expected: "mentions project ELM"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat between 8 and 6, first 1 hour ORCH, then pre-sales",
        right: fields(["paper-boat"], from: "08:00", to: "18:00",
                      steps: [step("ORCH", 1), step("PRESALES")]),
        wrong: [
                                                WrongDraft(name: "dropped second code",
                       fields: fields(["paper-boat"], from: "08:00", to: "18:00",
                                      steps: [step("ORCH", 1)]),
                       expected: "further step"),
        ]
    ),
    SentenceCase(
        sentence: "Harbor Company all day goes to pre-sales",
        right: fields(["Harbor Company"], steps: [step("PRESALES")]),
        wrong: [
                        WrongDraft(name: "wrong project",
                       fields: fields(["Cobalt"], steps: [step("PRESALES")]),
                       expected: "mentions project Harbor Company"),
                        WrongDraft(name: "wrong code",
                       fields: fields(["Harbor Company"], steps: [step("ORCH")]),
                       expected: "uses code ORCH"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["Harbor Company"], action: .exclude), expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "Fabrikam every day goes to internal",
        right: fields(["Fabrikam"], days: allDays, steps: [step("INTERNAL")]),
        wrong: [
                                    WrongDraft(name: "missing project",
                       fields: fields([], days: allDays, steps: [step("INTERNAL")]),
                       expected: "mentions project Fabrikam"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["Fabrikam"], action: .exclude, days: allDays),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "Bluebird on weekdays from 10am to 2pm: all time to pre-sales",
        right: fields(["Bluebird"], days: weekdays, from: "10:00", to: "14:00", steps: [step("PRESALES")]),
        wrong: [
                        WrongDraft(name: "wrong code",
                       fields: fields(["Bluebird"], days: weekdays, from: "10:00", to: "14:00",
                                      steps: [step("INTERNAL")]),
                       expected: "uses code INTERNAL"),
                        WrongDraft(name: "missing project",
                       fields: fields([], days: weekdays, from: "10:00", to: "14:00", steps: [step("PRESALES")]),
                       expected: "mentions project Bluebird"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["Bluebird"], action: .exclude, days: weekdays, from: "10:00", to: "14:00"),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "Maple Kestrel on Tuesday 9am to 11am: first 1.5 hours ORCH, then internal",
        right: fields(["Maple Kestrel"], days: ["tue"], from: "09:00", to: "11:00",
                      steps: [step("ORCH", 1.5), step("INTERNAL")]),
        wrong: [
                                    WrongDraft(name: "dropped second code",
                       fields: fields(["Maple Kestrel"], days: ["tue"], from: "09:00", to: "11:00",
                                      steps: [step("ORCH", 1.5)]),
                       expected: "further step"),
                        WrongDraft(name: "wrong order",
                       fields: fields(["Maple Kestrel"], days: ["tue"], from: "09:00", to: "11:00",
                                      steps: [step("INTERNAL"), step("ORCH", 1.5)]),
                       expected: "out of the order"),
        ]
    ),
    SentenceCase(
        sentence: "Cobalt weekends 10am-4pm goes to internal",
        right: fields(["Cobalt"], days: weekend, from: "10:00", to: "16:00", steps: [step("INTERNAL")]),
        wrong: [
                        WrongDraft(name: "wrong action",
                       fields: fields(["Cobalt"], action: .exclude, days: weekend, from: "10:00", to: "16:00"),
                       expected: "does not say to ignore"),
                        WrongDraft(name: "missing project",
                       fields: fields([], days: weekend, from: "10:00", to: "16:00", steps: [step("INTERNAL")]),
                       expected: "mentions project Cobalt"),
                        WrongDraft(name: "wrong code",
                       fields: fields(["Cobalt"], days: weekend, from: "10:00", to: "16:00", steps: [step("ORCH")]),
                       expected: "uses code ORCH"),
        ]
    ),
    SentenceCase(
        sentence: "Summit every day, 6pm to 8pm, goes to internal",
        right: fields(["Summit"], days: allDays, from: "18:00", to: "20:00", steps: [step("INTERNAL")]),
        wrong: [
                        WrongDraft(name: "wrong project",
                       fields: fields(["Cobalt"], days: allDays, from: "18:00", to: "20:00",
                                      steps: [step("INTERNAL")]),
                       expected: "mentions project Summit"),
                        WrongDraft(name: "wrong code",
                       fields: fields(["Summit"], days: allDays, from: "18:00", to: "20:00",
                                      steps: [step("PRESALES")]),
                       expected: "uses code PRESALES"),
                        WrongDraft(name: "missing project",
                       fields: fields([], days: allDays, from: "18:00", to: "20:00", steps: [step("INTERNAL")]),
                       expected: "mentions project Summit"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat on weekdays: first 2 hours ORCH, then presales max 3 hours",
        right: fields(["paper-boat"], days: weekdays, steps: [step("ORCH", 2), step("PRESALES", 3)]),
        wrong: [
                                    WrongDraft(name: "dropped second code",
                       fields: fields(["paper-boat"], days: weekdays, steps: [step("ORCH", 2)]),
                       expected: "further step"),
                        WrongDraft(name: "swapped caps",
                       fields: fields(["paper-boat"], days: weekdays, steps: [step("ORCH", 3), step("PRESALES", 2)]),
                       expected: "belongs to another code"),
        ]
    ),
    SentenceCase(
        sentence: "ALTO on Monday 8am to 12pm goes to pre-sales",
        right: fields(["ALTO"], days: ["mon"], from: "08:00", to: "12:00", steps: [step("PRESALES")]),
        wrong: [
                        WrongDraft(name: "wrong code",
                       fields: fields(["ALTO"], days: ["mon"], from: "08:00", to: "12:00",
                                      steps: [step("INTERNAL")]),
                       expected: "uses code INTERNAL"),
                        WrongDraft(name: "missing project",
                       fields: fields([], days: ["mon"], from: "08:00", to: "12:00", steps: [step("PRESALES")]),
                       expected: "mentions project ALTO"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["ALTO"], action: .exclude, days: ["mon"], from: "08:00", to: "12:00"),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "Northwind weekdays 8-6: first 2 hours ORCH, anything over ELM",
        right: fields(["Northwind"], days: weekdays, from: "08:00", to: "18:00",
                      steps: [step("ORCH", 2), step("ELM")]),
        wrong: [
                        WrongDraft(name: "wrong order",
                       fields: fields(["Northwind"], days: weekdays, from: "08:00", to: "18:00",
                                      steps: [step("ELM"), step("ORCH", 2)]),
                       expected: "out of the order"),
                        WrongDraft(name: "dropped second code",
                       fields: fields(["Northwind"], days: weekdays, from: "08:00", to: "18:00",
                                      steps: [step("ORCH", 2)]),
                       expected: "further step"),
        ]
    ),
    SentenceCase(
        sentence: "K-Files on weekdays 8am to 6pm: first 2 hours ORCH, then internal max 3 hours",
        right: fields(["K-Files"], days: weekdays, from: "08:00", to: "18:00",
                      steps: [step("ORCH", 2), step("INTERNAL", 3)]),
        wrong: [
                                    WrongDraft(name: "swapped caps",
                       fields: fields(["K-Files"], days: weekdays, from: "08:00", to: "18:00",
                                      steps: [step("ORCH", 3), step("INTERNAL", 2)]),
                       expected: "belongs to another code"),
                        WrongDraft(name: "missing project",
                       fields: fields([], days: weekdays, from: "08:00", to: "18:00",
                                      steps: [step("ORCH", 2), step("INTERNAL", 3)]),
                       expected: "mentions project K-Files"),
        ]
    ),
    SentenceCase(
        sentence: "Granite Energy Partners weekdays 9am to 5pm goes to pre-sales",
        right: fields(["Granite Energy Partners"], days: weekdays, from: "09:00", to: "17:00",
                      steps: [step("PRESALES")]),
        wrong: [
                        WrongDraft(name: "invented project",
                       fields: fields(["Granite Energy"], days: weekdays, from: "09:00", to: "17:00",
                                      steps: [step("PRESALES")]),
                       expected: "Unknown project: Granite Energy"),
                        WrongDraft(name: "wrong code",
                       fields: fields(["Granite Energy Partners"], days: weekdays, from: "09:00", to: "17:00",
                                      steps: [step("INTERNAL")]),
                       expected: "uses code INTERNAL"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat on Sunday 10am to 2pm: first 1 hour ORCH, anything over that LARK",
        right: fields(["paper-boat"], days: ["sun"], from: "10:00", to: "14:00",
                      steps: [step("ORCH", 1), step("LARK")]),
        wrong: [
                        WrongDraft(name: "wrong order",
                       fields: fields(["paper-boat"], days: ["sun"], from: "10:00", to: "14:00",
                                      steps: [step("LARK"), step("ORCH", 1)]),
                       expected: "out of the order"),
                                    WrongDraft(name: "dropped second code",
                       fields: fields(["paper-boat"], days: ["sun"], from: "10:00", to: "14:00",
                                      steps: [step("ORCH", 1)]),
                       expected: "further step"),
        ]
    ),
    SentenceCase(
        sentence: "LARK weekdays 8am to 6pm: all time to LARK",
        right: fields(["LARK"], days: weekdays, from: "08:00", to: "18:00", steps: [step("LARK")]),
        wrong: [
                        WrongDraft(name: "wrong code",
                       fields: fields(["LARK"], days: weekdays, from: "08:00", to: "18:00",
                                      steps: [step("ELM")]),
                       expected: "mentions code LARK"),
                        WrongDraft(name: "missing project",
                       fields: fields([], days: weekdays, from: "08:00", to: "18:00", steps: [step("LARK")]),
                       expected: "mentions project LARK"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["LARK"], action: .exclude, days: weekdays, from: "08:00", to: "18:00"),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat on weekdays 8am to 6pm: first 2 hours ORCH, anything over that pre-sales, outside those hours ignore",
        right: fields(["paper-boat"], days: weekdays, from: "08:00", to: "18:00",
                      steps: [step("ORCH", 2), step("PRESALES")], outside: .ignore),
        wrong: [
                                    WrongDraft(name: "wrong order",
                       fields: fields(["paper-boat"], days: weekdays, from: "08:00", to: "18:00",
                                      steps: [step("PRESALES"), step("ORCH", 2)], outside: .ignore),
                       expected: "out of the order"),
                        WrongDraft(name: "missing project",
                       fields: fields([], days: weekdays, from: "08:00", to: "18:00",
                                      steps: [step("ORCH", 2), step("PRESALES")], outside: .ignore),
                       expected: "mentions project paper-boat"),
        ]
    ),
    SentenceCase(
        sentence: "ORCH goes to ORCH, 6 hours max, anything over needs review",
        right: fields(["ORCH"], steps: [step("ORCH", 6)], leftover: .review),
        wrong: [
                                    WrongDraft(name: "missing project", fields: fields([], steps: [step("ORCH", 6)], leftover: .review),
                       expected: "mentions project ORCH"),
        ]
    ),
    SentenceCase(
        sentence: "ELM 9am to 5pm goes to ELM 4 hours max, check with me after that",
        right: fields(["ELM"], from: "09:00", to: "17:00", steps: [step("ELM", 4)], leftover: .review),
        wrong: [
                                    WrongDraft(name: "wrong code",
                       fields: fields(["ELM"], from: "09:00", to: "17:00", steps: [step("INTERNAL", 4)],
                                      leftover: .review),
                       expected: "uses code INTERNAL"),
                        WrongDraft(name: "missing project",
                       fields: fields([], from: "09:00", to: "17:00", steps: [step("ELM", 4)],
                                      leftover: .review),
                       expected: "mentions project ELM"),
        ]
    ),
    SentenceCase(
        sentence: "LARK goes to LARK, 6 hours max, the rest next rule",
        right: fields(["LARK"], steps: [step("LARK", 6)], leftover: .nextRule),
        wrong: [
                                    WrongDraft(name: "wrong project",
                       fields: fields(["ELM"], steps: [step("LARK", 6)], leftover: .nextRule),
                       expected: "mentions project LARK"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["LARK"], action: .exclude), expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat weekdays 8 to 6: first 2 hours ORCH, the rest is not counted",
        right: fields(["paper-boat"], days: weekdays, from: "08:00", to: "18:00",
                      steps: [step("ORCH", 2)], leftover: .ignore),
        wrong: [
                                    WrongDraft(name: "wrong project",
                       fields: fields(["ELM"], days: weekdays, from: "08:00", to: "18:00",
                                      steps: [step("ORCH", 2)], leftover: .ignore),
                       expected: "mentions project paper-boat"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["paper-boat"], action: .exclude, days: weekdays,
                                      from: "08:00", to: "18:00", leftover: .ignore),
                       expected: "assigns time to codes"),
        ]
    ),
    SentenceCase(
        sentence: "Company internal on weekdays 9am to 5pm goes to internal",
        right: fields(["Company internal"], days: weekdays, from: "09:00", to: "17:00", steps: [step("INTERNAL")]),
        wrong: [
                        WrongDraft(name: "wrong code",
                       fields: fields(["Company internal"], days: weekdays, from: "09:00", to: "17:00",
                                      steps: [step("ORCH")]),
                       expected: "mentions code INTERNAL"),
                        WrongDraft(name: "missing project",
                       fields: fields([], days: weekdays, from: "09:00", to: "17:00", steps: [step("INTERNAL")]),
                       expected: "mentions project Company internal"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["Company internal"], action: .exclude, days: weekdays, from: "09:00", to: "17:00"),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "Never count LARK on weekends",
        right: fields(["LARK"], action: .exclude, days: weekend),
        wrong: [
                        WrongDraft(name: "assigned instead of excluding",
                       fields: fields(["LARK"], days: weekend, steps: [step("LARK")]),
                       expected: "does not exclude"),
                        WrongDraft(name: "wrong project",
                       fields: fields(["ELM"], action: .exclude, days: weekend),
                       expected: "mentions project LARK"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat: don't count time before 9am",
        right: fields(["paper-boat"], action: .exclude, to: "09:00"),
        wrong: [
                        WrongDraft(name: "assigned with no steps",
                       fields: fields(["paper-boat"], to: "09:00"), expected: "does not exclude"),
                        WrongDraft(name: "wrong project",
                       fields: fields(["ELM"], action: .exclude, to: "09:00"),
                       expected: "mentions project paper-boat"),
        ]
    ),
]

private struct UnsupportedCase {
    let sentence: String
    let fields: DraftFields
    let expected: String
}

private let unsupportedCases: [UnsupportedCase] = [
    UnsupportedCase(
        sentence: "paper-boat on weekdays 8am to 6pm: split 50/50 between ORCH and pre-sales",
        fields: fields(["paper-boat"], days: weekdays, from: "08:00", to: "18:00",
                       steps: [step("ORCH", 25), step("PRESALES", 25)]),
        expected: "Splitting time is not supported."
    ),
    UnsupportedCase(
        sentence: "paper-boat weekdays 8am to 6pm: 50% ORCH, 50% pre-sales",
        fields: fields(["paper-boat"], days: weekdays, from: "08:00", to: "18:00",
                       steps: [step("ORCH", 25), step("PRESALES", 25)]),
        expected: "Percentages are not supported."
    ),
    UnsupportedCase(
        sentence: "ORCH on weekdays 8 to 6: half ORCH, half pre-sales",
        fields: fields(["ORCH"], days: weekdays, from: "08:00", to: "18:00",
                       steps: [step("ORCH", 5), step("PRESALES", 5)]),
        expected: "Halving time is not supported."
    ),
    UnsupportedCase(
        sentence: "paper-boat on weekdays: max 20 hours per week to ORCH",
        fields: fields(["paper-boat"], days: weekdays, steps: [step("ORCH", 20)]),
        expected: "Weekly or monthly limits are not supported."
    ),
    UnsupportedCase(
        sentence: "LARK on weekdays: up to 40 hours a month of LARK then internal",
        fields: fields(["LARK"], days: weekdays, steps: [step("LARK", 40), step("INTERNAL")]),
        expected: "Weekly or monthly limits are not supported."
    ),
    UnsupportedCase(
        sentence: "paper-boat every other Saturday goes to ORCH",
        fields: fields(["paper-boat"], days: ["sat"], steps: [step("ORCH")]),
        expected: "Every-other-day or every-other-week schedules are not supported."
    ),
    UnsupportedCase(
        sentence: "ELM on weekdays: split the day between ELM and internal",
        fields: fields(["ELM"], days: weekdays, steps: [step("ELM"), step("INTERNAL")]),
        expected: "Splitting time is not supported."
    ),
]

private let feedbackCases: [SentenceCase] = [
    SentenceCase(
        sentence: "paper-boat: first 2 hours ORCH, then 3 hours pre-sales",
        right: fields(["paper-boat"], steps: [step("ORCH", 2), step("PRESALES", 3)]),
        wrong: [
                        WrongDraft(name: "swapped order and caps",
                       fields: fields(["paper-boat"], steps: [step("PRESALES", 2), step("ORCH", 3)]),
                       expected: "out of the order"),
                        WrongDraft(name: "swapped caps",
                       fields: fields(["paper-boat"], steps: [step("ORCH", 3), step("PRESALES", 2)]),
                       expected: "belongs to another code"),
                        WrongDraft(name: "dropped second code",
                       fields: fields(["paper-boat"], steps: [step("ORCH", 2)]),
                       expected: "further step"),
                    ]
    ),
    SentenceCase(
        sentence: "paper-boat: first 2 hours ORCH, the rest pre-sales",
        right: fields(["paper-boat"], steps: [step("ORCH", 2), step("PRESALES")]),
        wrong: [
                        WrongDraft(name: "swapped order and cap",
                       fields: fields(["paper-boat"], steps: [step("PRESALES", 2), step("ORCH")]),
                       expected: "out of the order"),
                                    WrongDraft(name: "invented second cap",
                       fields: fields(["paper-boat"], steps: [step("ORCH", 2), step("PRESALES", 2)]),
                       expected: "belongs to another code"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat goes to ORCH except on Fridays",
        right: fields(["paper-boat"], days: ["fri"], steps: [step("ORCH")]),
        wrong: [
                        WrongDraft(name: "wrong code",
                       fields: fields(["paper-boat"], days: ["fri"], steps: [step("ELM")]),
                       expected: "uses code ELM"),
                        WrongDraft(name: "wrong action",
                       fields: fields(["paper-boat"], action: .exclude, days: ["fri"]),
                       expected: "does not say to ignore"),
                        WrongDraft(name: "missing project",
                       fields: fields([], days: ["fri"], steps: [step("ORCH")]),
                       expected: "mentions project paper-boat"),
        ]
    ),
    SentenceCase(
        sentence: "All ELM work is ELM",
        right: fields(["ELM"], steps: [step("ELM")]),
        wrong: [
                        WrongDraft(name: "wrong code", fields: fields(["ELM"], steps: [step("INTERNAL")]),
                       expected: "uses code INTERNAL"),
                        WrongDraft(name: "missing project", fields: fields([], steps: [step("ELM")]),
                       expected: "mentions project ELM"),
                        WrongDraft(name: "wrong action", fields: fields(["ELM"], action: .exclude),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "ORCH up to 6 hours then ask me",
        right: fields(["ORCH"], steps: [step("ORCH", 6)]),
        wrong: [
                                    WrongDraft(name: "wrong code", fields: fields(["ORCH"], steps: [step("PRESALES", 6)]),
                       expected: "mentions code ORCH"),
                        WrongDraft(name: "missing project", fields: fields([], steps: [step("ORCH", 6)]),
                       expected: "mentions project ORCH"),
        ]
    ),
    SentenceCase(
        sentence: "LARK to LARK",
        right: fields(["LARK"], steps: [step("LARK")]),
        wrong: [
                        WrongDraft(name: "wrong code", fields: fields(["LARK"], steps: [step("ELM")]),
                       expected: "uses code ELM"),
                        WrongDraft(name: "missing project", fields: fields([], steps: [step("LARK")]),
                       expected: "mentions project LARK"),
                        WrongDraft(name: "wrong action", fields: fields(["LARK"], action: .exclude),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat during the week goes to ORCH",
        right: fields(["paper-boat"], steps: [step("ORCH")]),
        wrong: [
                        WrongDraft(name: "wrong code", fields: fields(["paper-boat"], steps: [step("PRESALES")]),
                       expected: "uses code PRESALES"),
                        WrongDraft(name: "wrong action", fields: fields(["paper-boat"], action: .exclude),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat first 2 hours ORCH a day, remainder pre-sales",
        right: fields(["paper-boat"], steps: [step("ORCH", 2), step("PRESALES")]),
        wrong: [
                                    WrongDraft(name: "dropped second code",
                       fields: fields(["paper-boat"], steps: [step("ORCH", 2)]),
                       expected: "further step"),
                        WrongDraft(name: "invented second cap",
                       fields: fields(["paper-boat"], steps: [step("ORCH", 2), step("PRESALES", 2)]),
                       expected: "belongs to another code"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat no more than 3 hours ORCH",
        right: fields(["paper-boat"], steps: [step("ORCH", 3)]),
        wrong: [
                                ]
    ),
    SentenceCase(
        sentence: "Bluebird on weekdays 10am to 2pm: biz dev",
        right: fields(["Bluebird"], steps: [step("PRESALES")]),
        wrong: [
                        WrongDraft(name: "wrong code", fields: fields(["Bluebird"], steps: [step("INTERNAL")]),
                       expected: "uses code INTERNAL"),
                        WrongDraft(name: "missing project", fields: fields([], steps: [step("PRESALES")]),
                       expected: "mentions project Bluebird"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat goes to ORCH but not on Fridays",
        right: fields(["paper-boat"], steps: [step("ORCH")]),
        wrong: [
                        WrongDraft(name: "wrong code", fields: fields(["paper-boat"], steps: [step("ELM")]),
                       expected: "uses code ELM"),
                        WrongDraft(name: "wrong action", fields: fields(["paper-boat"], action: .exclude),
                       expected: "does not say to ignore"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat on weekdays except Friday goes to ORCH",
        right: fields(["paper-boat"], steps: [step("ORCH")]),
        wrong: [
                        WrongDraft(name: "wrong code", fields: fields(["paper-boat"], steps: [step("ELM")]),
                       expected: "uses code ELM"),
                        WrongDraft(name: "missing project", fields: fields([], steps: [step("ORCH")]),
                       expected: "mentions project paper-boat"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat before 8am goes to ORCH",
        right: fields(["paper-boat"], steps: [step("ORCH")]),
        wrong: [
                                    WrongDraft(name: "wrong code", fields: fields(["paper-boat"], steps: [step("ELM")]),
                       expected: "uses code ELM"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat after 5pm goes to ORCH",
        right: fields(["paper-boat"], steps: [step("ORCH")]),
        wrong: [
                        WrongDraft(name: "wrong action", fields: fields(["paper-boat"], action: .exclude),
                       expected: "does not say to ignore"),
                        WrongDraft(name: "missing project", fields: fields([], steps: [step("ORCH")]),
                       expected: "mentions project paper-boat"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat 8 to 6 goes to ORCH",
        right: fields(["paper-boat"], steps: [step("ORCH")]),
        wrong: [
                        WrongDraft(name: "wrong code", fields: fields(["paper-boat"], steps: [step("ELM")]),
                       expected: "uses code ELM"),
                    ]
    ),
    SentenceCase(
        sentence: "paper-boat goes to ORCH, 3 hours max, pre-sales",
        right: fields(["paper-boat"], steps: [step("ORCH", 3), step("PRESALES")]),
        wrong: [
                        WrongDraft(name: "cap attached to later code",
                       fields: fields(["paper-boat"], steps: [step("ORCH"), step("PRESALES", 3)]),
                       expected: "belongs to another code"),
                        WrongDraft(name: "wrong order",
                       fields: fields(["paper-boat"], steps: [step("PRESALES"), step("ORCH", 3)]),
                       expected: "out of the order"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat: first 2 hours ORCH and 3 hours pre-sales",
        right: fields(["paper-boat"], steps: [step("ORCH", 2), step("PRESALES", 3)]),
        wrong: [
                    WrongDraft(name: "swapped caps",
                       fields: fields(["paper-boat"], steps: [step("ORCH", 3), step("PRESALES", 2)]),
                       expected: "belongs to another code"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat 8-6 weekdays ORCH max 2h then PRESALES, ignore it outside those hours",
        right: fields(["paper-boat"], steps: [step("ORCH", 2), step("PRESALES")]),
        wrong: [
            WrongDraft(name: "wrong order",
                       fields: fields(["paper-boat"], steps: [step("PRESALES"), step("ORCH", 2)]),
                       expected: "out of the order"),
            WrongDraft(name: "disabled action",
                       fields: fields(["paper-boat"], action: .exclude),
                       expected: "assigns time to codes"),
        ]
    ),
    SentenceCase(
        sentence: "paper-boat: 1.5h ORCH, 2h ELM, remainder pre-sales",
        right: fields(["paper-boat"], steps: [step("ORCH", 1.5), step("ELM", 2), step("PRESALES")]),
        wrong: [
            WrongDraft(name: "wrong order",
                       fields: fields(["paper-boat"], steps: [step("ORCH", 1.5), step("PRESALES"), step("ELM", 2)]),
                       expected: "out of the order"),
            WrongDraft(name: "swapped caps",
                       fields: fields(["paper-boat"], steps: [step("ORCH", 2), step("ELM", 1.5), step("PRESALES")]),
                       expected: "belongs to another code"),
            WrongDraft(name: "missing code",
                       fields: fields(["paper-boat"], steps: [step("ORCH", 1.5), step("ELM", 2)]),
                       expected: "mentions code PRESALES"),
        ]
    ),
    SentenceCase(
        sentence: "First three hours of ELM go on ELM and whatever is left goes on internal",
        right: fields(["ELM"], steps: [step("ELM", 3), step("INTERNAL")]),
        wrong: [
            WrongDraft(name: "wrong order",
                       fields: fields(["ELM"], steps: [step("INTERNAL"), step("ELM", 3)]),
                       expected: "out of the order"),
            WrongDraft(name: "missing internal",
                       fields: fields(["ELM"], steps: [step("ELM", 3)]),
                       expected: "further step"),
            WrongDraft(name: "wrong project",
                       fields: fields(["Fabrikam"], steps: [step("ELM", 3), step("INTERNAL")]),
                       expected: "mentions project ELM"),
        ]
    ),
]

private struct AlwaysFlaggedCase {
    let sentence: String
    let fields: [DraftFields]
    let expected: String
}

private let alwaysFlaggedCases: [AlwaysFlaggedCase] = [
    AlwaysFlaggedCase(
        sentence: "only calls on LARK go to LARK",
        fields: [fields(["LARK"], steps: [step("LARK")]),
                 fields(["LARK"], action: .exclude)],
        expected: "Not understood: only"
    ),
    AlwaysFlaggedCase(
        sentence: "ELM goes to ELM unless I'm on holiday",
        fields: [fields(["ELM"], steps: [step("ELM")]),
                 fields(["ELM"], steps: [step("ELM", 2)])],
        expected: "Not understood: unless"
    ),
    AlwaysFlaggedCase(
        sentence: "paper-boat in the mornings goes to ORCH",
        fields: [fields(["paper-boat"], steps: [step("ORCH")]),
                 fields(["paper-boat"], steps: [step("ORCH", 2)])],
        expected: "Not understood: mornings"
    ),
    AlwaysFlaggedCase(
        sentence: "paper-boat goes to ORCH, at least 2 hours",
        fields: [fields(["paper-boat"], steps: [step("ORCH", 2)]),
                 fields(["paper-boat"], steps: [step("ORCH")])],
        expected: "A minimum is not supported"
    ),
    AlwaysFlaggedCase(
        sentence: "paper-boat should not go to ORCH",
        fields: [fields(["paper-boat"], steps: [step("ORCH")]),
                 fields(["paper-boat"], action: .exclude)],
        expected: "should not be used"
    ),
]

private func equivalent(_ a: Rule, _ b: Rule) -> Bool {
    a.action == b.action
        && Set(a.match.projects) == Set(b.match.projects)
        && Set(a.when.days) == Set(b.when.days)
        && a.when.from == b.when.from
        && a.when.to == b.when.to
        && a.assign == b.assign
        && a.leftover == b.leftover
        && a.outsideWindow == b.outsideWindow
}

// MARK: - Tests

final class RuleDraftingTests: XCTestCase {

    func testExceptCoversOnlyTheDaysNamedRightAfterIt() async throws {
        let cases: [(String, [Weekday])] = [
            ("paper-boat except Fridays on weekdays goes to ORCH", [.mon, .tue, .wed, .thu]),
            ("paper-boat except on Mondays and Fridays goes to ORCH", [.tue, .wed, .thu, .sat, .sun]),
            ("paper-boat goes to ORCH except the weekend", Weekday.workdays),
            ("paper-boat goes to ORCH except Monday to Wednesday, and Friday", [.thu, .sat, .sun]),
        ]
        for (sentence, days) in cases {
            let result = try await draft(sentence, fields(["paper-boat"], steps: [step("ORCH")]))
            XCTAssertEqual(Set(result.rule.when.days), Set(days), sentence)
            XCTAssertEqual(result.problems, [], sentence)
        }
    }

    func testRightDraftsHaveNoProblems() async throws {
        for testCase in sentenceCases + feedbackCases {
            let result = try await draft(testCase.sentence, testCase.right)
            XCTAssertTrue(result.problems.isEmpty,
                          "Expected no problems for \"\(testCase.sentence)\", got \(result.problems)")
            XCTAssertEqual(result.rule.sourceText, testCase.sentence)
        }
    }

    func testWrongDraftsAreFlagged() async throws {
        for testCase in sentenceCases + feedbackCases {
            for wrong in testCase.wrong {
                let result = try await draft(testCase.sentence, wrong.fields)
                XCTAssertFalse(result.problems.isEmpty,
                               "Expected a problem for \(wrong.name) in \"\(testCase.sentence)\"")
                XCTAssertTrue(result.problems.contains { $0.localizedCaseInsensitiveContains(wrong.expected) },
                              "Expected a problem containing \"\(wrong.expected)\" for \(wrong.name) in \"\(testCase.sentence)\", got \(result.problems)")
            }
        }
    }

    func testUnsupportedConstructsAreFlagged() async throws {
        for testCase in unsupportedCases {
            let result = try await draft(testCase.sentence, testCase.fields)
            XCTAssertTrue(result.problems.contains(testCase.expected),
                          "Expected \"\(testCase.expected)\" for \"\(testCase.sentence)\", got \(result.problems)")
        }
    }

    func testAlwaysFlaggedConditionsAreFlagged() async throws {
        for testCase in alwaysFlaggedCases {
            for fields in testCase.fields {
                let result = try await draft(testCase.sentence, fields)
                XCTAssertTrue(result.problems.contains { $0.contains(testCase.expected) },
                              "Expected \"\(testCase.expected)\" for \"\(testCase.sentence)\", got \(result.problems)")
            }
        }
    }

    func testUnclearWordsAreFlagged() async throws {
        let cases: [(String, String)] = [
            ("paper-boat only on calls goes to ORCH", "Not understood: only"),
            ("paper-boat meetings go to ORCH", "Not understood: meetings"),
            ("paper-boat emails go to ORCH", "Not understood: emails"),
            ("paper-boat goes to ORCH in the morning", "Not understood: morning"),
            ("paper-boat goes to ORCH in the evening", "Not understood: evening"),
            ("paper-boat goes to ORCH without approval", "Not understood: without"),
            ("paper-boat goes to ORCH if possible", "Not understood: if"),
            ("paper-boat goes to ORCH when done", "Not understood: when"),
            ("paper-boat client Acme goes to ORCH", "Not understood: acme"),
            ("paper-boat goes to ORCH except holidays", "Could not tell which days are excluded."),
            ("paper-boat 9am to 5pm and 7pm goes to ORCH", "time left over"),
            ("paper-boat at 9am goes to ORCH", "Could not tell whether the time"),
        ]
        for (sentence, expected) in cases {
            let result = try await draft(sentence, fields(["paper-boat"], steps: [step("ORCH")]))
            XCTAssertTrue(result.problems.contains { $0.localizedCaseInsensitiveContains(expected) },
                          "Expected \"\(expected)\" for \"\(sentence)\", got \(result.problems)")
        }
    }

    func testSwappedOrDroppedRightDraftsAreFlagged() async throws {
        let all = sentenceCases + feedbackCases
        for testCase in all where testCase.right.steps.count >= 2 {
            var swappedCodes = testCase.right
            let codes = testCase.right.steps.map { $0.code }
            let reversedCodes = Array(codes.reversed())
            for index in swappedCodes.steps.indices {
                swappedCodes.steps[index].code = reversedCodes[index]
            }
            XCTAssertNotEqual(swappedCodes.steps, testCase.right.steps)
            let codesResult = try await draft(testCase.sentence, swappedCodes)
            XCTAssertFalse(codesResult.problems.isEmpty,
                           "Swapped codes were not flagged for \"\(testCase.sentence)\"")

            var swappedCaps = testCase.right
            let caps: [Double?] = testCase.right.steps.map { $0.maxHoursPerDay }
            let reversedCaps = Array(caps.reversed())
            for index in swappedCaps.steps.indices {
                swappedCaps.steps[index].maxHoursPerDay = reversedCaps[index]
            }
            XCTAssertNotEqual(swappedCaps.steps, testCase.right.steps)
            let capsResult = try await draft(testCase.sentence, swappedCaps)
            XCTAssertFalse(capsResult.problems.isEmpty,
                           "Swapped caps were not flagged for \"\(testCase.sentence)\"")

            for index in testCase.right.steps.indices {
                var dropped = testCase.right
                dropped.steps.remove(at: index)
                let droppedResult = try await draft(testCase.sentence, dropped)
                XCTAssertFalse(droppedResult.problems.isEmpty,
                               "Dropping step \(index) was not flagged for \"\(testCase.sentence)\"")
            }
        }
    }

    func testCanonicalExampleRuleAndAssumptions() async throws {
        let sentence = "paper-boat on weekdays 8am to 6pm: first 2 hours ORCH, anything over that pre-sales"
        let result = try await draft(sentence, sentenceCases[0].right)
        XCTAssertEqual(result.rule.action, .assign)
        XCTAssertEqual(result.rule.match.projects, ["paper-boat"])
        XCTAssertEqual(result.rule.when.days, Weekday.workdays)
        XCTAssertEqual(result.rule.when.from, "08:00")
        XCTAssertEqual(result.rule.when.to, "18:00")
        XCTAssertEqual(result.rule.assign.map(\.code), ["ORCH", "PRESALES"])
        XCTAssertEqual(result.rule.assign.map(\.maxHoursPerDay), [2, nil])
        XCTAssertEqual(result.rule.leftover, .review)
        XCTAssertEqual(result.rule.outsideWindow, .nextRule)
        XCTAssertEqual(result.assumptions, [
            "Anything left over needs review, because no leftover was given.",
            "Other times follow the next rule, because nothing was said about time outside the window.",
        ])
    }

    func testDefaultsWhenNothingElseIsStated() async throws {
        let result = try await draft("ORCH goes to ORCH, 6 hours max, check with me after that",
                                     fields(["ORCH"], steps: [step("ORCH", 6)], leftover: .review))
        XCTAssertEqual(result.rule.when.days, Weekday.allCases)
        XCTAssertNil(result.rule.when.from)
        XCTAssertNil(result.rule.when.to)
        XCTAssertEqual(result.rule.outsideWindow, .nextRule)
        XCTAssertEqual(result.assumptions, [
            "Every day, because no days were given.",
            "All day, because no times were given.",
            "Other times follow the next rule, because nothing was said about time outside the window.",
        ])
    }

    func testExplicitAllDayIsNotAnAssumption() async throws {
        let result = try await draft("Harbor Company all day goes to pre-sales",
                                     fields(["Harbor Company"], steps: [step("PRESALES")]))
        XCTAssertTrue(result.problems.isEmpty)
        XCTAssertFalse(result.assumptions.contains("All day, because no times were given."))
        XCTAssertTrue(result.assumptions.contains("Every day, because no days were given."))
    }

    func testDaysTimesAndFallbacksComeFromSentenceNotModel() async throws {
        let sentence = "paper-boat on weekdays 9am to 5pm goes to ORCH"
        let wrongModelFields = fields(["paper-boat"], days: ["sun"], from: "00:00", to: "23:59",
                                      steps: [step("ORCH")], leftover: .ignore, outside: .ignore)
        let result = try await draft(sentence, wrongModelFields)
        XCTAssertTrue(result.problems.isEmpty, "Got \(result.problems)")
        XCTAssertEqual(result.rule.when.days, Weekday.workdays)
        XCTAssertEqual(result.rule.when.from, "09:00")
        XCTAssertEqual(result.rule.when.to, "17:00")
        XCTAssertEqual(result.rule.leftover, .review)
        XCTAssertEqual(result.rule.outsideWindow, .nextRule)

        let askMe = try await draft("ORCH up to 6 hours then ask me",
                                    fields(["ORCH"], steps: [step("ORCH", 6)], leftover: .nextRule,
                                           outside: .ignore))
        XCTAssertTrue(askMe.problems.isEmpty, "Got \(askMe.problems)")
        XCTAssertEqual(askMe.rule.leftover, .review)
        XCTAssertEqual(askMe.rule.outsideWindow, .nextRule)
        XCTAssertTrue(askMe.assumptions.contains { $0.contains("both the project and the code") })

        let outside = try await draft(
            "paper-boat on weekdays 8am to 6pm: first 2 hours ORCH, anything over that pre-sales, outside those hours ignore",
            fields(["paper-boat"], days: weekdays, from: "08:00", to: "18:00",
                   steps: [step("ORCH", 2), step("PRESALES")], leftover: .ignore, outside: .review))
        XCTAssertTrue(outside.problems.isEmpty, "Got \(outside.problems)")
        XCTAssertEqual(outside.rule.outsideWindow, .ignore)
    }

    func testTimeWithoutMeridianAndMissingEnds() async throws {
        let range = try await draft("paper-boat 8 to 6 goes to ORCH",
                                    fields(["paper-boat"], steps: [step("ORCH")]))
        XCTAssertTrue(range.problems.isEmpty, "Got \(range.problems)")
        XCTAssertEqual(range.rule.when.from, "08:00")
        XCTAssertEqual(range.rule.when.to, "18:00")
        XCTAssertTrue(range.assumptions.contains("8 to 6 read as 08:00 to 18:00."))

        let before = try await draft("paper-boat before 8am goes to ORCH",
                                     fields(["paper-boat"], steps: [step("ORCH")]))
        XCTAssertTrue(before.problems.isEmpty, "Got \(before.problems)")
        XCTAssertNil(before.rule.when.from)
        XCTAssertEqual(before.rule.when.to, "08:00")

        let after = try await draft("paper-boat after 5pm goes to ORCH",
                                    fields(["paper-boat"], steps: [step("ORCH")]))
        XCTAssertTrue(after.problems.isEmpty, "Got \(after.problems)")
        XCTAssertEqual(after.rule.when.from, "17:00")
        XCTAssertNil(after.rule.when.to)
    }

    func testZeroCapMeansNoCap() async throws {
        let result = try await draft("paper-boat goes to ORCH",
                                     fields(["paper-boat"], steps: [step("ORCH", 0)]))
        XCTAssertTrue(result.problems.isEmpty, "Got \(result.problems)")
        XCTAssertEqual(result.rule.assign.map(\.maxHoursPerDay), [nil])

        let fromSentence = try await draft("paper-boat goes to ORCH, 2 hours max",
                                           fields(["paper-boat"], steps: [step("ORCH", 0)]))
        XCTAssertTrue(fromSentence.problems.isEmpty, "Got \(fromSentence.problems)")
        XCTAssertEqual(fromSentence.rule.assign.map(\.maxHoursPerDay), [2])
    }

    func testExtraUnmentionedProjectsAreDropped() async throws {
        let sentence = "paper-boat on weekdays 8am to 6pm: first 2 hours ORCH, anything over that pre-sales"
        let extra = fields(["paper-boat", "ORCH", "Company internal"], days: weekdays, from: "08:00", to: "18:00",
                           steps: [step("ORCH", 2), step("PRESALES")])
        let result = try await draft(sentence, extra)
        XCTAssertTrue(result.problems.isEmpty, "Got \(result.problems)")
        XCTAssertEqual(result.rule.match.projects, ["paper-boat"])

        let Cobalt = try await draft("Cobalt weekends 10am-4pm goes to internal",
                                    fields(["Cobalt", "Company internal"], days: weekend, from: "10:00", to: "16:00",
                                           steps: [step("INTERNAL")]))
        XCTAssertTrue(Cobalt.problems.isEmpty, "Got \(Cobalt.problems)")
        XCTAssertEqual(Cobalt.rule.match.projects, ["Cobalt"])

        let noMentionedProject = try await draft(sentence, fields(["ORCH"], steps: [step("ORCH", 2), step("PRESALES")]))
        XCTAssertTrue(noMentionedProject.problems.contains { $0.contains("mentions project paper-boat") },
                      "Got \(noMentionedProject.problems)")
    }

    func testSharedProjectAndCodeName() async throws {
        let ELM = try await draft("All ELM work is ELM", fields(["ELM"], steps: [step("ELM")]))
        XCTAssertTrue(ELM.problems.isEmpty, "Got \(ELM.problems)")
        XCTAssertEqual(ELM.rule.match.projects, ["ELM"])
        XCTAssertEqual(ELM.rule.assign.map(\.code), ["ELM"])

        let LARK = try await draft("LARK to LARK", fields(["LARK"], steps: [step("LARK")]))
        XCTAssertTrue(LARK.problems.isEmpty, "Got \(LARK.problems)")
        XCTAssertEqual(LARK.rule.match.projects, ["LARK"])
        XCTAssertEqual(LARK.rule.assign.map(\.code), ["LARK"])

        let ORCH = try await draft("ORCH up to 6 hours then ask me",
                                   fields(["ORCH"], steps: [step("ORCH", 6)]))
        XCTAssertTrue(ORCH.problems.isEmpty, "Got \(ORCH.problems)")
        XCTAssertEqual(ORCH.rule.match.projects, ["ORCH"])
        XCTAssertEqual(ORCH.rule.assign.map(\.code), ["ORCH"])
        XCTAssertTrue(ORCH.assumptions.contains { $0.contains("both the project and the code") })
    }

    func testExceptAndButNotDays() async throws {
        let allMinusFriday = Set(Weekday.allCases).subtracting([.fri])
        let except = try await draft("paper-boat goes to ORCH except on Fridays",
                                     fields(["paper-boat"], days: ["fri"], steps: [step("ORCH")]))
        XCTAssertTrue(except.problems.isEmpty, "Got \(except.problems)")
        XCTAssertEqual(Set(except.rule.when.days), allMinusFriday)

        let butNot = try await draft("paper-boat goes to ORCH but not on Fridays",
                                     fields(["paper-boat"], steps: [step("ORCH")]))
        XCTAssertTrue(butNot.problems.isEmpty, "Got \(butNot.problems)")
        XCTAssertEqual(Set(butNot.rule.when.days), allMinusFriday)

        let weekdaysExceptFriday = try await draft("paper-boat on weekdays except Friday goes to ORCH",
                                                   fields(["paper-boat"], steps: [step("ORCH")]))
        XCTAssertTrue(weekdaysExceptFriday.problems.isEmpty, "Got \(weekdaysExceptFriday.problems)")
        XCTAssertEqual(Set(weekdaysExceptFriday.rule.when.days), Set(Weekday.workdays).subtracting([.fri]))

        let wrap = try await draft("paper-boat on Friday to Monday goes to ORCH",
                                   fields(["paper-boat"], steps: [step("ORCH")]))
        XCTAssertTrue(wrap.problems.isEmpty, "Got \(wrap.problems)")
        XCTAssertEqual(Set(wrap.rule.when.days), [.fri, .sat, .sun, .mon])
    }

    func testDuringTheWeekAndNormalPhrases() async throws {
        let week = try await draft("paper-boat during the week goes to ORCH",
                                   fields(["paper-boat"], steps: [step("ORCH")]))
        XCTAssertTrue(week.problems.isEmpty, "Got \(week.problems)")
        XCTAssertEqual(Set(week.rule.when.days), Set(Weekday.workdays))

        let bizDev = try await draft("Bluebird on weekdays 10am to 2pm: biz dev",
                                     fields(["Bluebird"], steps: [step("PRESALES")]))
        XCTAssertTrue(bizDev.problems.isEmpty, "Got \(bizDev.problems)")
        XCTAssertEqual(bizDev.rule.assign.map(\.code), ["PRESALES"])

        let noMore = try await draft("paper-boat no more than 3 hours ORCH",
                                     fields(["paper-boat"], steps: [step("ORCH", 3)]))
        XCTAssertTrue(noMore.problems.isEmpty, "Got \(noMore.problems)")
        XCTAssertEqual(noMore.rule.assign.map(\.maxHoursPerDay), [3])
    }

    func testCapOwnershipSplitting() async throws {
        let afterCode = try await draft("paper-boat goes to ORCH, 3 hours max, pre-sales",
                                        fields(["paper-boat"], steps: [step("ORCH", 3), step("PRESALES")]))
        XCTAssertTrue(afterCode.problems.isEmpty, "Got \(afterCode.problems)")
        XCTAssertEqual(afterCode.rule.assign.map(\.code), ["ORCH", "PRESALES"])
        XCTAssertEqual(afterCode.rule.assign.map(\.maxHoursPerDay), [3, nil])

        let ambiguous = try await draft("paper-boat goes to ORCH or pre-sales 2 hours max",
                                        fields(["paper-boat"], steps: [step("ORCH", 2), step("PRESALES")]))
        XCTAssertTrue(ambiguous.problems.contains { $0.contains("Cannot tell which code the cap") },
                      "Got \(ambiguous.problems)")
    }

    func testCodeMentionedByWordsInItsName() async throws {
        let sentence = "Bluebird on weekdays 10am to 2pm: all time to business development"
        let right = fields(["Bluebird"], days: weekdays, from: "10:00", to: "14:00", steps: [step("PRESALES")])
        let result = try await draft(sentence, right)
        XCTAssertTrue(result.problems.isEmpty, "Got \(result.problems)")

        let wrong = fields(["Bluebird"], days: weekdays, from: "10:00", to: "14:00", steps: [step("INTERNAL")])
        let wrongResult = try await draft(sentence, wrong)
        XCTAssertTrue(wrongResult.problems.contains { $0.localizedCaseInsensitiveContains("mentions code PRESALES") },
                      "Got \(wrongResult.problems)")
    }

    func testDuringTheDayDoesNotMeanWeekdays() async throws {
        let sentence = "paper-boat during the day 9am to 5pm goes to ORCH"
        let right = fields(["paper-boat"], from: "09:00", to: "17:00", steps: [step("ORCH")])
        let result = try await draft(sentence, right)
        XCTAssertTrue(result.problems.isEmpty, "Got \(result.problems)")
        XCTAssertTrue(result.assumptions.contains("Every day, because no days were given."))

        let wrong = fields(["paper-boat"], days: weekdays, from: "09:00", to: "17:00", steps: [step("ORCH")])
        let wrongResult = try await draft(sentence, wrong)
        XCTAssertTrue(wrongResult.problems.contains { $0.localizedCaseInsensitiveContains("mentions code") } == false)
        XCTAssertTrue(wrongResult.problems.isEmpty, "Got \(wrongResult.problems)")
    }

    func testRuleValidatorMessagesAreIncluded() async throws {
        let sentence = "paper-boat on weekdays 8am to 6pm: first 2 hours ORCH, anything over that pre-sales"
        let unknownCode = fields(["paper-boat"], days: weekdays, from: "08:00", to: "18:00",
                                 steps: [step("ORCH", 2), step("GHOST")])
        let unknownCodeDraft = try await draft(sentence, unknownCode)
        XCTAssertTrue(unknownCodeDraft.problems.contains("Unknown code: GHOST"))

        let unknownProject = fields(["ghost-project"], days: weekdays, from: "08:00", to: "18:00",
                                    steps: [step("ORCH", 2), step("PRESALES")])
        let unknownProjectDraft = try await draft(sentence, unknownProject)
        XCTAssertTrue(unknownProjectDraft.problems.contains("Unknown project: ghost-project"))

        let badCap = fields(["paper-boat"], steps: [step("ORCH")])
        let badCapDraft = try await draft("paper-boat goes to ORCH, 30 hours max", badCap)
        XCTAssertTrue(badCapDraft.problems.contains("Invalid cap for ORCH: must be above 0 and at most 24"),
                      "Got \(badCapDraft.problems)")

        let afterUncapped = fields(["paper-boat"], steps: [step("ORCH"), step("PRESALES", 2)])
        let afterUncappedDraft = try await draft("paper-boat goes to ORCH or pre-sales 2 hours max", afterUncapped)
        XCTAssertTrue(afterUncappedDraft.problems.contains("Steps after an uncapped step are never reached"),
                      "Got \(afterUncappedDraft.problems)")

        let noSteps = fields(["paper-boat"], days: weekdays, from: "08:00", to: "18:00")
        let noStepsDraft = try await draft(sentence, noSteps)
        XCTAssertTrue(noStepsDraft.problems.contains("Assign rule has no steps"))
    }

    func testModelErrorIsPropagated() async {
        let drafter = RuleDrafter(model: ThrowingRuleModel())
        do {
            _ = try await drafter.draft("paper-boat on weekdays goes to ORCH", vocabulary: vocabulary)
            XCTFail("Expected the model error to be thrown")
        } catch is ThrowingRuleModel.Boom {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testOutsideFallbacksBeforeAndAfterMarker() async throws {
        let rightFields = fields(["paper-boat"], steps: [step("ORCH", 2), step("PRESALES")])
        let cases: [(String, Rule.Fallback)] = [
            ("paper-boat 8-6 weekdays ORCH max 2h then PRESALES, ignore it outside those hours", .ignore),
            ("paper-boat 8-6 weekdays ORCH max 2h then PRESALES, outside those hours ignore it", .ignore),
            ("paper-boat 8-6 weekdays ORCH max 2h then PRESALES, don't count other times", .ignore),
            ("paper-boat 8-6 weekdays ORCH max 2h then PRESALES, otherwise ask me", .review),
            ("paper-boat 8-6 weekdays ORCH max 2h then PRESALES, outside those hours review", .review),
            ("paper-boat 8-6 weekdays ORCH max 2h then PRESALES, otherwise next rule", .nextRule),
            ("paper-boat 8-6 weekdays ORCH max 2h then PRESALES, outside those hours, ignore it", .ignore),
            ("paper-boat 8-6 weekdays ORCH max 2h then PRESALES, ignore it, outside those hours", .ignore),
        ]
        for (sentence, expectedOutside) in cases {
            let result = try await draft(sentence, rightFields)
            XCTAssertTrue(result.problems.isEmpty, "Got \(result.problems) for \"\(sentence)\"")
            XCTAssertEqual(result.rule.outsideWindow, expectedOutside, "For \"\(sentence)\"")
            XCTAssertEqual(result.rule.leftover, .review, "For \"\(sentence)\"")
        }

        let conflicting = try await draft(
            "paper-boat 8-6 weekdays ORCH max 2h then PRESALES, ignore it outside those hours, otherwise ask me",
            rightFields)
        XCTAssertTrue(conflicting.problems.contains { $0.contains("conflicting fallbacks") },
                      "Got \(conflicting.problems)")

        let ambiguous = try await draft(
            "paper-boat 8-6 weekdays ORCH max 2h then PRESALES, outside those hours ignore the rest",
            rightFields)
        XCTAssertTrue(ambiguous.problems.contains { $0.contains("Could not tell whether the fallback") },
                      "Got \(ambiguous.problems)")
    }

    func testPerProjectCapsAreFlagged() async throws {
        let rightFields = fields(["Bluebird", "ELM"], steps: [step("PRESALES", 2)])
        for sentence in [
            "Bluebird and ELM: 2 hours each to pre-sales",
            "Bluebird and ELM: 2 hours per project to pre-sales",
            "Bluebird and ELM: each 2 hours to pre-sales",
        ] {
            let result = try await draft(sentence, rightFields)
            XCTAssertTrue(result.problems.contains { $0.contains("A cap for each project is not supported") },
                          "For \"\(sentence)\" got \(result.problems)")
        }

        let eachDay = try await draft("Bluebird and ELM: 2 hours each day to pre-sales", rightFields)
        XCTAssertTrue(eachDay.problems.isEmpty, "Got \(eachDay.problems)")
        XCTAssertEqual(eachDay.rule.assign.map(\.maxHoursPerDay), [2])
    }

    func testCapValuesComeFromSentence() async throws {
        let ninety = try await draft(
            "put 90 minutes a day of paper-boat on ORCH, then pre-sales",
            fields(["paper-boat"], steps: [step("ORCH", 9.0), step("PRESALES")]))
        XCTAssertTrue(ninety.problems.isEmpty, "Got \(ninety.problems)")
        XCTAssertEqual(ninety.rule.assign.map(\.maxHoursPerDay), [1.5, nil])

        let invented = try await draft(
            "Paper-boat work Monday through Thursday, 9 to 5, goes to pre-sales",
            fields(["paper-boat"], steps: [step("PRESALES", 6.0)]))
        XCTAssertTrue(invented.problems.isEmpty, "Got \(invented.problems)")
        XCTAssertEqual(invented.rule.assign.map(\.maxHoursPerDay), [nil])
        XCTAssertTrue(invented.assumptions.contains("9 to 5 read as 09:00 to 17:00."))

        let wrongValue = try await draft(
            "paper-boat: first 2 hours ORCH, then 3 hours pre-sales",
            fields(["paper-boat"], steps: [step("ORCH", 2.5), step("PRESALES", 3)]))
        XCTAssertTrue(wrongValue.problems.isEmpty, "Got \(wrongValue.problems)")
        XCTAssertEqual(wrongValue.rule.assign.map(\.maxHoursPerDay), [2, 3])
    }

    func testInternalPartialProjectName() async throws {
        let Fabrikam = try await draft("Put Fabrikam on internal between 10am and 2:30pm",
                                        fields(["Fabrikam"], steps: [step("INTERNAL")]))
        XCTAssertTrue(Fabrikam.problems.isEmpty, "Got \(Fabrikam.problems)")
        XCTAssertEqual(Fabrikam.rule.match.projects, ["Fabrikam"])
        XCTAssertEqual(Fabrikam.rule.assign.map(\.code), ["INTERNAL"])
        XCTAssertEqual(Fabrikam.rule.when.from, "10:00")
        XCTAssertEqual(Fabrikam.rule.when.to, "14:30")

        let ELM = try await draft(
            "First three hours of ELM go on ELM and whatever is left goes on internal",
            fields(["ELM"], steps: [step("ELM", 3), step("INTERNAL")]))
        XCTAssertTrue(ELM.problems.isEmpty, "Got \(ELM.problems)")
        XCTAssertEqual(ELM.rule.match.projects, ["ELM"])
        XCTAssertEqual(ELM.rule.assign.map(\.code), ["ELM", "INTERNAL"])
        XCTAssertEqual(ELM.rule.assign.map(\.maxHoursPerDay), [3, nil])

        let partialAlone = try await draft("internal work on weekdays goes to pre-sales",
                                           fields(["Company internal"], steps: [step("PRESALES")]))
        XCTAssertTrue(partialAlone.problems.isEmpty, "Got \(partialAlone.problems)")
        XCTAssertEqual(partialAlone.rule.match.projects, ["Company internal"])

        let fullWithOther = try await draft("Fabrikam and Company internal go to internal",
                                            fields(["Fabrikam", "Company internal"], steps: [step("INTERNAL")]))
        XCTAssertTrue(fullWithOther.problems.isEmpty, "Got \(fullWithOther.problems)")
        XCTAssertEqual(Set(fullWithOther.rule.match.projects), ["Fabrikam", "Company internal"])
    }

    func testColonListCapsAndWhateverIsLeft() async throws {
        let colon = try await draft("paper-boat: 1.5h ORCH, 2h ELM, remainder pre-sales",
                                    fields(["paper-boat"],
                                           steps: [step("ORCH", 1.5), step("ELM", 2), step("PRESALES")]))
        XCTAssertTrue(colon.problems.isEmpty, "Got \(colon.problems)")
        XCTAssertEqual(colon.rule.assign.map(\.code), ["ORCH", "ELM", "PRESALES"])
        XCTAssertEqual(colon.rule.assign.map(\.maxHoursPerDay), [1.5, 2, nil])

        for phrase in ["whatever is left", "what's left"] {
            let sentence = "paper-boat: 1.5h ORCH, \(phrase) pre-sales"
            let right = fields(["paper-boat"], steps: [step("ORCH", 1.5), step("PRESALES")])
            let result = try await draft(sentence, right)
            XCTAssertTrue(result.problems.isEmpty, "Got \(result.problems) for \"\(sentence)\"")
            XCTAssertEqual(result.rule.assign.map(\.code), ["ORCH", "PRESALES"])

            let dropped = fields(["paper-boat"], steps: [step("ORCH", 1.5)])
            let wrongResult = try await draft(sentence, dropped)
            XCTAssertTrue(wrongResult.problems.contains { $0.contains("further step") },
                          "Got \(wrongResult.problems) for \"\(sentence)\"")
        }
    }

    func testAppleSchemaBuildsWhenAvailable() throws {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            XCTAssertNoThrow(try AppleRuleSchema.schema(for: vocabulary))
            let instructions = AppleRuleSchema.instructions(for: vocabulary)
            XCTAssertTrue(instructions.contains("\"ELM work between 9 and 5 goes to ELM up to 4 hours, then internal\""))
            XCTAssertTrue(instructions.contains("\"ignore anything on LARK\""))
            XCTAssertTrue(instructions.contains("\"ORCH goes to ORCH, 6 hours max, check with me after that\""))
            XCTAssertTrue(instructions.contains("not stated"))
        } else {
            throw XCTSkip("FoundationModels needs macOS 26")
        }
        #else
        throw XCTSkip("FoundationModels is not available")
        #endif
    }

    func testHoursBeforeACodeStartsAreNotItsCap() async throws {
        let wrong = DraftFields(projects: ["paper-boat"], steps: [.init(code: "PRESALES", maxHoursPerDay: 2)])
        for sentence in ["paper-boat after 2 hours goes to pre-sales", "paper-boat over two hours goes to pre-sales",
                         "more than 2 hours of paper-boat goes to pre-sales"] {
            let result = try await draft(sentence, wrong)
            XCTAssertFalse(result.problems.isEmpty, sentence)
        }
        let result = try await draft("paper-boat to pre-sales, no more than 2 hours", wrong)
        XCTAssertEqual(result.problems, [])
    }

    func testRealAppleModelOptIn() async throws {
        guard ProcessInfo.processInfo.environment["HOURS_TEST_APPLE_MODEL"] == "1" else {
            throw XCTSkip("Set HOURS_TEST_APPLE_MODEL=1 to call the on-device model")
        }
        guard AppleRuleModel.isAvailable else {
            throw XCTSkip("On-device model is not available")
        }

        let model = AppleRuleModel()
        var supportedRight = 0
        var supportedWrong = 0
        var supportedFlagged = 0
        var supportedWrongNotFlagged = 0
        var unsupportedFlagged = 0
        var unsupportedNotFlagged = 0
        var failures: [String] = []

        for testCase in sentenceCases {
            let expected = try await draft(testCase.sentence, testCase.right).rule
            let result: RuleDraft
            do {
                result = try await RuleDrafter(model: model).draft(testCase.sentence, vocabulary: vocabulary)
            } catch {
                supportedWrong += 1
                failures.append("ERROR \(testCase.sentence): \(error)")
                continue
            }
            let isRight = equivalent(result.rule, expected)
            let isFlagged = !result.problems.isEmpty
            if isRight { supportedRight += 1 } else { supportedWrong += 1 }
            if isFlagged { supportedFlagged += 1 }
            if !isRight && !isFlagged {
                supportedWrongNotFlagged += 1
                failures.append("SUPPORTED WRONG BUT NOT FLAGGED \(testCase.sentence)")
            } else if !isRight {
                failures.append("supported flagged \(testCase.sentence): \(result.problems.joined(separator: " | "))")
            } else if isFlagged {
                failures.append("supported right but flagged \(testCase.sentence): \(result.problems.joined(separator: " | "))")
            }
        }

        for testCase in unsupportedCases {
            let result = try await RuleDrafter(model: model).draft(testCase.sentence, vocabulary: vocabulary)
            if result.problems.isEmpty {
                unsupportedNotFlagged += 1
                failures.append("UNSUPPORTED BUT NOT FLAGGED \(testCase.sentence)")
            } else {
                unsupportedFlagged += 1
            }
        }

        let total = sentenceCases.count + unsupportedCases.count
        let totalWrong = supportedWrong + unsupportedCases.count
        let totalFlagged = supportedFlagged + unsupportedFlagged
        let wrongNotFlagged = supportedWrongNotFlagged + unsupportedNotFlagged
        print("APPLE_MODEL_SUPPORTED total=\(sentenceCases.count) right=\(supportedRight) wrong=\(supportedWrong) flagged=\(supportedFlagged) wrongNotFlagged=\(supportedWrongNotFlagged)")
        print("APPLE_MODEL_ALL total=\(total) right=\(supportedRight) wrong=\(totalWrong) flagged=\(totalFlagged) wrongNotFlagged=\(wrongNotFlagged)")
        for failure in failures { print("APPLE_MODEL_DETAIL \(failure)") }
        XCTAssertEqual(wrongNotFlagged, 0, "Some wrong drafts were not flagged")
    }
}
