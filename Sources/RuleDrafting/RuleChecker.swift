import Foundation
import HoursCore
import HoursEngine

// Plain-code checks between the user's sentence and the model's draft fields.
enum RuleChecker {
    static func draft(sentence: String, fields: DraftFields, vocabulary: RuleVocabulary) -> RuleDraft {
        var problems: [String] = []
        var assumptions: [String] = []
        func add(_ problem: String) {
            if !problems.contains(problem) { problems.append(problem) }
        }

        let facts = analyze(sentence: sentence, vocabulary: vocabulary, action: fields.action)

        let modelProjects = unique(fields.projects)
        let mentionedProjects = facts.mentionedProjects
        var projects = modelProjects
        if !mentionedProjects.isEmpty, modelProjects.contains(where: { mentionedProjects.contains($0) }) {
            // Drop a project the sentence does not mention, as long as one mentioned project remains.
            projects = modelProjects.filter { mentionedProjects.contains($0) }
        }

        var steps = fields.steps.map { step -> Rule.Step in
            var cap = step.maxHoursPerDay
            if let value = cap, abs(value) < 0.0001 { cap = nil }
            return Rule.Step(code: step.code, maxHoursPerDay: cap)
        }
        var capProblems: [String] = []
        if fields.action == .assign, facts.stepProblems.isEmpty, !facts.expectedSteps.isEmpty,
           steps.map(\.code) == facts.expectedSteps.map(\.code) {
            let sentenceCapValues = facts.expectedSteps.compactMap(\.cap)
            for index in steps.indices {
                let expectedCap = facts.expectedSteps[index].cap
                let modelCap = steps[index].maxHoursPerDay
                if let expectedCap {
                    if let modelCap, abs(modelCap - expectedCap) > 0.0001,
                       sentenceCapValues.contains(where: { abs($0 - modelCap) < 0.0001 }) {
                        capProblems.append("The cap \(formatNumber(modelCap)) on \(steps[index].code) belongs to another code in the sentence.")
                    }
                    steps[index].maxHoursPerDay = expectedCap
                } else {
                    if let modelCap, sentenceCapValues.contains(where: { abs($0 - modelCap) < 0.0001 }) {
                        capProblems.append("The cap \(formatNumber(modelCap)) on \(steps[index].code) belongs to another code in the sentence.")
                    }
                    steps[index].maxHoursPerDay = nil
                }
            }
        }

        let daysSet = facts.explicitDays ?? Set(Weekday.allCases)
        let days = Weekday.allCases.filter { daysSet.contains($0) }

        let from: String?
        let to: String?
        if facts.hasTimeStatement && facts.hasDirectionalWindow {
            from = facts.expectedFrom.map(formatTime)
            to = facts.expectedTo.map(formatTime)
        } else {
            from = nil
            to = nil
        }

        let leftover = facts.expectedLeftover ?? .review
        let outsideWindow = facts.expectedOutside ?? .nextRule
        let name: String
        if projects.isEmpty {
            name = "Drafted rule"
        } else {
            name = projects.joined(separator: ", ") + " rule"
        }

        let rule = Rule(
            name: name,
            action: fields.action,
            match: .init(projects: projects),
            when: .init(days: days, from: from, to: to),
            assign: steps,
            leftover: leftover,
            outsideWindow: outsideWindow,
            sourceText: sentence
        )

        assumptions.append(contentsOf: facts.mentionAssumptions)
        if facts.explicitDays == nil {
            assumptions.append("Every day, because no days were given.")
        }
        if !facts.hasTimeStatement {
            assumptions.append("All day, because no times were given.")
        } else if let timeAssumption = facts.timeAssumption {
            assumptions.append(timeAssumption)
        }
        if rule.action == .assign && facts.expectedLeftover == nil {
            assumptions.append("Anything left over needs review, because no leftover was given.")
        }
        if facts.expectedOutside == nil {
            assumptions.append("Other times follow the next rule, because nothing was said about time outside the window.")
        }

        for message in facts.unsupported {
            add(message)
        }
        for message in facts.sentenceProblems {
            add(message)
        }
        for message in facts.stepProblems {
            add(message)
        }
        for message in capProblems {
            add(message)
        }
        for token in facts.unusedNumbers {
            add("The number \(token) in the sentence is not used as a time or cap.")
        }
        for word in facts.unknownWords {
            add("Not understood: \(word)")
        }

        // Projects
        let ruleProjects = Set(rule.match.projects)
        for project in mentionedProjects.subtracting(ruleProjects).sorted() {
            add("The sentence mentions project \(project), but the rule does not match it.")
        }
        for project in ruleProjects.subtracting(mentionedProjects).sorted() {
            add("The rule matches project \(project), but the sentence does not mention it.")
        }

        // Steps, order, codes and caps
        if rule.action == .assign {
            let ruleCodeSet = Set(rule.assign.map(\.code))
            for code in ruleCodeSet.subtracting(facts.mentionedCodes).sorted() {
                add("The rule uses code \(code), but the sentence does not mention it.")
            }
            for code in facts.mentionedCodes.subtracting(ruleCodeSet).sorted() {
                add("The sentence mentions code \(code), but the rule does not use it.")
            }

            let ruleCodeOrder = rule.assign.map(\.code)
            let expectedCodeOrder = facts.expectedSteps.map(\.code)
            if ruleCodeSet == facts.mentionedCodes && ruleCodeOrder != expectedCodeOrder {
                add("The rule's steps are out of the order the sentence gives the codes.")
            }

            let sentenceCaps = facts.capOccurrences.map(\.value)
            let ruleCaps = rule.assign.compactMap(\.maxHoursPerDay)
            if sentenceCaps.isEmpty && !ruleCaps.isEmpty {
                add("The rule has a cap, but the sentence does not mention a cap.")
            } else if !sentenceCaps.isEmpty && ruleCaps.isEmpty {
                add("The sentence gives a cap, but the rule has no cap for it.")
            } else if sentenceCaps.count != ruleCaps.count
                        || zip(sentenceCaps, ruleCaps).contains(where: { abs($0 - $1) > 0.0001 }) {
                add("The rule's caps do not match the caps in the sentence.")
            }

            if facts.stepProblems.isEmpty {
                if ruleCodeOrder == expectedCodeOrder {
                    for (index, expected) in facts.expectedSteps.enumerated() where index < rule.assign.count {
                        let actualCap = rule.assign[index].maxHoursPerDay
                        if !capsEqual(expected.cap, actualCap) {
                            add("The cap for \(expected.code) does not match the sentence.")
                            add("The rule's caps do not match the caps in the sentence.")
                        }
                    }
                } else if ruleCodeSet == facts.mentionedCodes {
                    for expected in facts.expectedSteps {
                        let matching = rule.assign.filter { $0.code == expected.code }
                        if matching.count == 1, let actualCap = matching.first?.maxHoursPerDay,
                           !capsEqual(expected.cap, actualCap) {
                            add("The cap for \(expected.code) does not match the sentence.")
                            add("The rule's caps do not match the caps in the sentence.")
                        }
                    }
                }
            }
        }

        // Continuation phrases need a further step or a leftover
        if facts.hasContinuation {
            let hasFurther = rule.assign.count >= 2 || facts.expectedLeftover != nil
            if !hasFurther {
                add("The sentence continues after the first step, but the rule has no further step or leftover.")
            }
        }

        // Ignore / exclude wording
        if facts.hasNegativeMarker {
            let ignoresSomewhere = rule.action == .exclude
                || rule.leftover == .ignore
                || rule.outsideWindow == .ignore
            if !ignoresSomewhere {
                add("The sentence says to ignore or not count time, but the rule neither excludes it nor ignores leftover time.")
            }
            if facts.exclusionIntent {
                if rule.action != .exclude {
                    add("The sentence says to ignore time, but the rule does not exclude it.")
                }
            } else if rule.action == .exclude {
                add("The rule excludes time, but the sentence assigns time to codes.")
            }
        } else if rule.action == .exclude {
            add("The rule excludes time, but the sentence does not say to ignore it.")
        }
        if rule.action == .exclude && !rule.assign.isEmpty {
            add("The rule excludes time but also has assignment steps.")
        }

        for problem in RuleValidator.problems(in: rule, codes: vocabulary.codes, projects: vocabulary.projects) {
            add(problem)
        }

        return RuleDraft(rule: rule, assumptions: assumptions, problems: problems)
    }

    private static func capsEqual(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case let (x?, y?): return abs(x - y) < 0.0001
        case (nil, nil): return true
        default: return false
        }
    }

    // MARK: - Helpers

    private static func weekday(named token: String) -> Weekday? {
        switch token {
        case "mon", "monday", "mondays": return .mon
        case "tue", "tues", "tuesday", "tuesdays": return .tue
        case "wed", "wednesday", "wednesdays": return .wed
        case "thu", "thur", "thurs", "thursday", "thursdays": return .thu
        case "fri", "friday", "fridays": return .fri
        case "sat", "saturday", "saturdays": return .sat
        case "sun", "sunday", "sundays": return .sun
        default: return nil
        }
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values where seen.insert(value).inserted {
            result.append(value)
        }
        return result
    }

    private static func formatTime(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    private static func formatNumber(_ value: Double) -> String {
        let formatted = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value)
        var trimmed = formatted
        while trimmed.last == "0" { trimmed.removeLast() }
        if trimmed.last == "." { trimmed.removeLast() }
        return trimmed
    }

    // MARK: - Sentence analysis

    private struct CapOccurrence {
        var range: NSRange
        var value: Double
    }

    private struct CodeOccurrence {
        var code: String
        var range: NSRange
    }

    private struct ExpectedStep {
        var code: String
        var cap: Double?
    }

    private struct Facts {
        var explicitDays: Set<Weekday>?
        var excludedDays: Set<Weekday>?
        var hasTimeStatement = false
        var hasDirectionalWindow = false
        var expectedFrom: Int?
        var expectedTo: Int?
        var allTimeValues: [Int] = []
        var explicitAllDay = false
        var timeAssumption: String?
        var capOccurrences: [CapOccurrence] = []
        var mentionedProjects = Set<String>()
        var mentionedCodes = Set<String>()
        var codeOccurrences: [CodeOccurrence] = []
        var mentionAssumptions: [String] = []
        var hasNegativeMarker = false
        var exclusionIntent = false
        var hasContinuation = false
        var expectedLeftover: Rule.Fallback?
        var expectedOutside: Rule.Fallback?
        var unsupported: [String] = []
        var sentenceProblems: [String] = []
        var stepProblems: [String] = []
        var unusedNumbers: [String] = []
        var unknownWords: [String] = []
        var handledPhraseRanges: [NSRange] = []
        var expectedSteps: [ExpectedStep] = []
    }

    private struct Consumed {
        var flags: [Bool]
        init(length: Int) { flags = Array(repeating: false, count: length) }
        func isFree(_ range: NSRange) -> Bool {
            guard range.location != NSNotFound, range.location >= 0, range.location + range.length <= flags.count else {
                return false
            }
            for index in range.location..<(range.location + range.length) where flags[index] {
                return false
            }
            return true
        }
        mutating func consume(_ range: NSRange) {
            guard range.location != NSNotFound, range.location >= 0 else { return }
            let end = min(flags.count, range.location + range.length)
            guard range.location < end else { return }
            for index in range.location..<end { flags[index] = true }
        }
    }

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func normalizeSentence(_ sentence: String) -> String {
        sentence.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private static func group(_ index: Int, _ match: NSTextCheckingResult, _ ns: NSString) -> String? {
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return nil }
        return ns.substring(with: range)
    }

    private static func overlaps(_ a: NSRange, _ b: NSRange) -> Bool {
        guard a.location != NSNotFound, b.location != NSNotFound else { return false }
        return a.location < b.location + b.length && b.location < a.location + a.length
    }

    private static func analyze(sentence: String, vocabulary: RuleVocabulary, action: Rule.Action) -> Facts {
        var facts = Facts()
        let text = normalizeSentence(sentence)
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var consumed = Consumed(length: ns.length)

        analyzeDays(text: text, ns: ns, full: full, facts: &facts)
        analyzeTimes(text: text, ns: ns, full: full, consumed: &consumed, facts: &facts)
        analyzeCaps(text: text, ns: ns, full: full, consumed: &consumed, facts: &facts)
        analyzeUnusedNumbers(text: text, ns: ns, full: full, consumed: consumed, vocabulary: vocabulary, facts: &facts)
        analyzeMentions(text: text, ns: ns, full: full, vocabulary: vocabulary, action: action, facts: &facts)
        analyzeUnsupported(text: text, ns: ns, full: full, facts: &facts)
        analyzeNegation(text: text, ns: ns, full: full, facts: &facts)
        analyzeOutsideAndLeftover(text: text, ns: ns, full: full, facts: &facts)
        analyzeExpectedSteps(text: text, ns: ns, full: full, facts: &facts)
        facts.unknownWords = unknownWords(text: text, ns: ns, full: full, consumed: consumed,
                                          vocabulary: vocabulary, facts: facts)
        return facts
    }

    // MARK: Days

    private static let dayPattern = "(?:mondays?|monday|mon|tuesdays?|tuesday|tues|tue|wednesdays?|wednesday|wed|thursdays?|thursday|thurs|thur|thu|fridays?|friday|fri|saturdays?|saturday|sat|sundays?|sunday|sun)"

    private static func daysInText(_ text: String, ns: NSString, range: NSRange, excluding: [NSRange]) -> Set<Weekday> {
        var days = Set<Weekday>()
        func allowed(_ match: NSTextCheckingResult) -> Bool {
            match.range.location >= range.location
                && match.range.location + match.range.length <= range.location + range.length
                && !excluding.contains(where: { overlaps($0, match.range) })
        }
        if let re = regex("\\b(\(dayPattern))\\s*(?:to|through|until|till|-)\\s*(\(dayPattern))\\b") {
            for match in re.matches(in: text, options: [], range: range) where allowed(match) {
                guard let a = group(1, match, ns), let b = group(2, match, ns),
                      let first = weekday(named: a), let last = weekday(named: b) else { continue }
                let order = Weekday.allCases
                if let i = order.firstIndex(of: first), let j = order.firstIndex(of: last) {
                    if i <= j {
                        days.formUnion(order[i...j])
                    } else {
                        days.formUnion(order[i...])
                        days.formUnion(order[...j])
                    }
                }
            }
        }
        let phrases: [(String, Set<Weekday>)] = [
            ("\\b(?:weekdays?|workdays?|week\\s*days?|during\\s+the\\s+week)\\b", Set(Weekday.workdays)),
            ("\\b(?:weekends?|week\\s*ends?)\\b", [.sat, .sun]),
            ("\\b(?:every\\s+day|each\\s+day|daily|all\\s+days|any\\s+day|every\\s+single\\s+day)\\b", Set(Weekday.allCases)),
        ]
        for (pattern, set) in phrases {
            if let re = regex(pattern) {
                for match in re.matches(in: text, options: [], range: range) where allowed(match) {
                    days.formUnion(set)
                }
            }
        }
        if let re = regex("\\b(\(dayPattern))\\b") {
            for match in re.matches(in: text, options: [], range: range) where allowed(match) {
                guard let raw = group(1, match, ns), let day = weekday(named: raw) else { continue }
                days.insert(day)
            }
        }
        return days
    }

    private static let excludedDayList: String = {
        let day = "(?:on\\s+)?(?:the\\s+|every\\s+|each\\s+|any\\s+)?(?:\(dayPattern)(?:\\s*(?:to|through|until|till|-)\\s*\(dayPattern))?"
            + "|weekdays?|workdays?|week\\s*days?|weekends?|week\\s*ends?)\\b"
        return "\\s*\(day)(?:\\s*(?:,\\s*(?:and\\s+|or\\s+)?|and\\s+|or\\s+|&\\s*)\(day))*"
    }()

    private static func analyzeDays(text: String, ns: NSString, full: NSRange, facts: inout Facts) {
        var excludedRanges: [NSRange] = []
        var excludedDays = Set<Weekday>()
        if let re = regex("\\b(?:except(?:\\s+for)?|but\\s+not|other\\s+than)\\b") {
            for match in re.matches(in: text, options: [], range: full) {
                let rest = NSRange(location: match.range.location + match.range.length,
                                   length: full.location + full.length - (match.range.location + match.range.length))
                // Only the days named straight after "except"; "except Fridays on weekdays" keeps the weekdays.
                let tail = regex(excludedDayList)?
                    .firstMatch(in: text, options: .anchored, range: rest)?.range ?? NSRange(location: rest.location, length: 0)
                let days = daysInText(text, ns: ns, range: tail, excluding: [])
                if days.isEmpty {
                    facts.sentenceProblems.append("Could not tell which days are excluded.")
                } else {
                    facts.handledPhraseRanges.append(match.range)
                    excludedRanges.append(tail)
                    excludedDays.formUnion(days)
                }
            }
        }
        let included = daysInText(text, ns: ns, range: full, excluding: excludedRanges)
        if !excludedDays.isEmpty {
            facts.excludedDays = excludedDays
            let base = included.isEmpty ? Set(Weekday.allCases) : included
            facts.explicitDays = base.subtracting(excludedDays)
        } else if !included.isEmpty {
            facts.explicitDays = included
        }
    }

    // MARK: Times

    private static let timePattern = #"(\d{1,2})(?::([0-5]\d))?(?:\s*(a\.?m\.?|p\.?m\.?))?(?![a-z0-9])(?!\s*(?:hours?|hrs?|minutes?|mins?|days?|weeks?|months?)\b)"#

    private struct TimeParts {
        var hour: Int
        var minute: Int
        var hadMinutes: Bool
        var meridian: String?
    }

    private static func timeParts(_ match: NSTextCheckingResult, offset: Int, ns: NSString) -> TimeParts? {
        guard let hourText = group(offset, match, ns), let hour = Int(hourText) else { return nil }
        let minuteText = group(offset + 1, match, ns)
        let minute = minuteText.flatMap { Int($0) } ?? 0
        let meridianRaw = group(offset + 2, match, ns)?
            .lowercased()
            .replacingOccurrences(of: ".", with: "")
            .trimmingCharacters(in: .whitespaces)
        let meridian: String?
        if meridianRaw == "am" || meridianRaw == "pm" {
            meridian = meridianRaw
        } else {
            meridian = nil
        }
        return TimeParts(hour: hour, minute: minute, hadMinutes: minuteText != nil, meridian: meridian)
    }

    private static func displayRaw(_ parts: TimeParts) -> String {
        var text = "\(parts.hour)"
        if parts.hadMinutes { text += String(format: ":%02d", parts.minute) }
        if let meridian = parts.meridian { text += meridian }
        return text
    }

    private static func singleMinutes(_ parts: TimeParts) -> Int? {
        if let meridian = parts.meridian {
            guard (1...12).contains(parts.hour) else { return nil }
            let hour = parts.hour % 12 + (meridian == "pm" ? 12 : 0)
            return hour * 60 + parts.minute
        }
        guard (0...23).contains(parts.hour) else { return nil }
        return parts.hour * 60 + parts.minute
    }

    private static func pairMinutes(_ a: TimeParts, _ b: TimeParts) -> (Int, Int)? {
        guard (0...59).contains(a.minute), (0...59).contains(b.minute) else { return nil }
        if let ma = a.meridian, let mb = b.meridian {
            guard (1...12).contains(a.hour), (1...12).contains(b.hour) else { return nil }
            let ah = a.hour % 12 + (ma == "pm" ? 12 : 0)
            let bh = b.hour % 12 + (mb == "pm" ? 12 : 0)
            return (ah * 60 + a.minute, bh * 60 + b.minute)
        }
        if let ma = a.meridian {
            guard (1...12).contains(a.hour), (0...23).contains(b.hour) else { return nil }
            let ah = a.hour % 12 + (ma == "pm" ? 12 : 0)
            let bh: Int
            if ma == "pm" {
                bh = (b.hour % 12) + 12
            } else if b.hour == 12 {
                bh = 12
            } else if b.hour < a.hour {
                bh = b.hour + 12
            } else {
                bh = b.hour
            }
            return (ah * 60 + a.minute, bh * 60 + b.minute)
        }
        if let mb = b.meridian {
            guard (0...23).contains(a.hour), (1...12).contains(b.hour) else { return nil }
            let bh = b.hour % 12 + (mb == "pm" ? 12 : 0)
            let ah: Int
            if mb == "pm" {
                ah = (a.hour <= b.hour ? 12 : 0) + (a.hour % 12)
            } else {
                ah = a.hour % 12
            }
            return (ah * 60 + a.minute, bh * 60 + b.minute)
        }
        guard (0...23).contains(a.hour), (0...23).contains(b.hour) else { return nil }
        if (1...12).contains(a.hour) && (1...12).contains(b.hour) {
            let ah = a.hour % 12 + (a.hour == 12 ? 12 : 0)
            let bh: Int
            if b.hour == 12 {
                bh = 12
            } else if b.hour < a.hour {
                bh = b.hour + 12
            } else {
                bh = b.hour
            }
            return (ah * 60 + a.minute, bh * 60 + b.minute)
        }
        return (a.hour * 60 + a.minute, b.hour * 60 + b.minute)
    }

    private static func timePairIsAmbiguous(_ a: TimeParts, _ b: TimeParts) -> Bool {
        if a.meridian == nil && b.meridian == nil {
            return max(a.hour, b.hour) <= 12
        }
        return a.meridian == nil || b.meridian == nil
    }

    private static func analyzeTimes(text: String, ns: NSString, full: NSRange, consumed: inout Consumed, facts: inout Facts) {
        if let re = regex("\\b(?:all\\s+day|any\\s+time|all\\s+hours|around\\s+the\\s+clock)\\b"),
           re.firstMatch(in: text, options: [], range: full) != nil {
            facts.explicitAllDay = true
        }

        func takeRange(_ match: NSTextCheckingResult, firstOffset: Int = 1, secondOffset: Int = 4) {
            guard consumed.isFree(match.range),
                  let a = timeParts(match, offset: firstOffset, ns: ns),
                  let b = timeParts(match, offset: secondOffset, ns: ns),
                  let (from, to) = pairMinutes(a, b) else { return }
            consumed.consume(match.range)
            facts.hasTimeStatement = true
            facts.allTimeValues.append(contentsOf: [from, to])
            if !facts.hasDirectionalWindow {
                facts.hasDirectionalWindow = true
                facts.expectedFrom = from
                facts.expectedTo = to
                if facts.timeAssumption == nil && timePairIsAmbiguous(a, b) {
                    facts.timeAssumption = "\(displayRaw(a)) to \(displayRaw(b)) read as \(formatTime(from)) to \(formatTime(to))."
                }
            }
        }

        if let re = regex("\\bbetween\\s+\(timePattern)\\s+and\\s+\(timePattern)\\b") {
            for match in re.matches(in: text, options: [], range: full) {
                takeRange(match)
            }
        }
        if let re = regex("\\bfrom\\s+\(timePattern)\\s+(?:to|until|till|through)\\s+\(timePattern)\\b") {
            for match in re.matches(in: text, options: [], range: full) {
                takeRange(match)
            }
        }
        if let re = regex("\(timePattern)\\s*(?:to|until|till|through|-)\\s*\(timePattern)") {
            for match in re.matches(in: text, options: [], range: full) {
                takeRange(match)
            }
        }

        func takeDirectional(_ pattern: String, isFrom: Bool) {
            guard let re = regex(pattern) else { return }
            for match in re.matches(in: text, options: [], range: full) {
                guard consumed.isFree(match.range),
                      let parts = timeParts(match, offset: 1, ns: ns),
                      let minutes = singleMinutes(parts) else { continue }
                consumed.consume(match.range)
                facts.hasTimeStatement = true
                facts.hasDirectionalWindow = true
                if isFrom {
                    facts.expectedFrom = minutes
                } else {
                    facts.expectedTo = minutes
                }
                facts.allTimeValues.append(minutes)
                if facts.timeAssumption == nil && parts.meridian == nil {
                    facts.timeAssumption = "\(displayRaw(parts)) read as \(formatTime(minutes))."
                }
            }
        }
        takeDirectional("\\b(?:after|from)\\s+\(timePattern)", isFrom: true)
        takeDirectional("\\b(?:before|until|till)\\s+\(timePattern)", isFrom: false)

        if let re = regex("\\b(\\d{1,2})(?::([0-5]\\d))?(?:\\s*(a\\.?m\\.?|p\\.?m\\.?))(?![a-z0-9])") {
            for match in re.matches(in: text, options: [], range: full) {
                guard consumed.isFree(match.range),
                      let parts = timeParts(match, offset: 1, ns: ns),
                      let minutes = singleMinutes(parts) else { continue }
                consumed.consume(match.range)
                facts.hasTimeStatement = true
                facts.allTimeValues.append(minutes)
            }
        }
        if let re = regex("\\b([01]?\\d|2[0-3]):([0-5]\\d)\\b(?!\\s*(?:hours?|hrs?|minutes?|mins?)\\b)") {
            for match in re.matches(in: text, options: [], range: full) {
                guard consumed.isFree(match.range),
                      let hourText = group(1, match, ns), let minuteText = group(2, match, ns),
                      let hour = Int(hourText), let minute = Int(minuteText) else { continue }
                consumed.consume(match.range)
                facts.hasTimeStatement = true
                facts.allTimeValues.append(hour * 60 + minute)
            }
        }

        if facts.explicitAllDay && facts.allTimeValues.isEmpty {
            facts.hasTimeStatement = true
            facts.hasDirectionalWindow = true
            facts.expectedFrom = nil
            facts.expectedTo = nil
        } else if facts.hasTimeStatement && !facts.hasDirectionalWindow {
            facts.sentenceProblems.append("Could not tell whether the time in the sentence is the start or end of the window.")
        } else if facts.hasTimeStatement && facts.hasDirectionalWindow {
            let expectedValues = [facts.expectedFrom, facts.expectedTo].compactMap { $0 }.sorted()
            if facts.allTimeValues.sorted() != expectedValues {
                facts.sentenceProblems.append("The sentence has a time left over that the rule does not use.")
            }
        }
    }

    // MARK: Caps and numbers

    private static let wordNumbers: [String: Double] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11,
        "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
    ]

    private static var wordNumberPattern: String {
        wordNumbers.keys.sorted { $0.count > $1.count }.joined(separator: "|")
    }

    private static func numberOf(_ raw: String) -> Double? {
        if let value = Double(raw) { return value }
        return wordNumbers[raw.lowercased()]
    }

    private static func analyzeCaps(text: String, ns: NSString, full: NSRange, consumed: inout Consumed, facts: inout Facts) {
        if let re = regex("\\bno\\s+more\\s+than\\b") {
            for match in re.matches(in: text, options: [], range: full) {
                facts.handledPhraseRanges.append(match.range)
            }
        }
        var found: [(NSRange, Double)] = []
        let words = wordNumberPattern
        let durRegex = regex("\\b((?:\\d+(?:\\.\\d+)?|\(words)))\\s*(hours?|hrs?|hr|h|minutes?|mins?|min)\\b")
        if let re = durRegex {
            for match in re.matches(in: text, options: [], range: full) {
                guard consumed.isFree(match.range),
                      let numberText = group(1, match, ns), let unit = group(2, match, ns),
                      let value = numberOf(numberText) else { continue }
                let hours = unit.lowercased().hasPrefix("min") ? value / 60 : value
                consumed.consume(match.range)
                found.append((match.range, hours))
            }
        }
        let fallbackRegex = regex("\\b(?:max(?:imum)?|up to|first|at most|capped at|cap of|no more than)\\s+((?:\\d+(?:\\.\\d+)?|\(words)))(?![a-z0-9])")
        if let re = fallbackRegex {
            for match in re.matches(in: text, options: [], range: full) {
                guard consumed.isFree(match.range),
                      let numberText = group(1, match, ns),
                      let value = numberOf(numberText) else { continue }
                consumed.consume(match.range)
                found.append((match.range, value))
            }
        }
        facts.capOccurrences = found.sorted { $0.0.location < $1.0.location }
            .map { CapOccurrence(range: $0.0, value: $0.1) }
    }

    private static func analyzeUnusedNumbers(text: String, ns: NSString, full: NSRange, consumed: Consumed,
                                             vocabulary: RuleVocabulary, facts: inout Facts) {
        var vocabularyTokens = Set<String>()
        for project in vocabulary.projects {
            vocabularyTokens.formUnion(candidates(project))
        }
        for code in vocabulary.codes {
            vocabularyTokens.formUnion(candidates(code.code))
            vocabularyTokens.formUnion(candidates(code.name))
        }
        func isVocabularyToken(at range: NSRange) -> Bool {
            var start = range.location
            var end = range.location + range.length
            let length = ns.length
            func isWordUnit(_ index: Int) -> Bool {
                guard index >= 0, index < length else { return false }
                let unit = ns.character(at: index)
                return (unit >= 48 && unit <= 57) || (unit >= 97 && unit <= 122)
            }
            while start > 0, isWordUnit(start - 1) { start -= 1 }
            while end < length, isWordUnit(end) { end += 1 }
            return vocabularyTokens.contains(ns.substring(with: NSRange(location: start, length: end - start)))
        }
        if let re = regex("\\b\\d+(?:\\.\\d+)?\\b") {
            for match in re.matches(in: text, options: [], range: full)
            where consumed.isFree(match.range) && !isVocabularyToken(at: match.range) {
                facts.unusedNumbers.append(ns.substring(with: match.range))
            }
        }
        let words = wordNumberPattern
        if let re = regex("\\b(\(words))\\b") {
            for match in re.matches(in: text, options: [], range: full)
            where consumed.isFree(match.range) && !isVocabularyToken(at: match.range) {
                facts.unusedNumbers.append(ns.substring(with: match.range))
            }
        }
    }

    // MARK: Mentions

    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "from", "that", "this", "your", "you", "any", "all",
        "are", "was", "were", "has", "have", "not", "but", "its", "into", "onto", "per",
        "day", "days", "hour", "hours", "work", "time",
    ]

    private static func tokens(in text: String) -> [String] {
        guard let re = regex("[a-z0-9]+") else { return [] }
        let ns = text as NSString
        return re.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range).lowercased() }
    }

    private struct TokenMatch {
        var text: String
        var range: NSRange
    }

    private static func tokenMatches(in text: String) -> [TokenMatch] {
        guard let re = regex("[a-z0-9]+") else { return [] }
        let ns = text as NSString
        return re.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
            .map { TokenMatch(text: ns.substring(with: $0.range).lowercased(), range: $0.range) }
    }

    private static func candidates(_ text: String) -> [String] {
        tokens(in: text).filter { $0.count >= 2 && !stopWords.contains($0) }
    }

    private static func mentionMaps(_ vocabulary: RuleVocabulary) -> (codeMap: [String: Set<String>], projectMap: [String: Set<String>]) {
        var codeMap: [String: Set<String>] = [:]
        for code in vocabulary.codes {
            var keys = candidates(code.code)
            keys.append(contentsOf: candidates(code.name))
            let name = code.name.lowercased()
            if name.contains("pre-sales") || name.contains("business development") {
                keys.append(contentsOf: ["biz", "dev", "presales", "presale", "business", "development"])
            }
            for key in Set(keys) { codeMap[key, default: []].insert(code.code) }
        }
        var projectMap: [String: Set<String>] = [:]
        for project in vocabulary.projects {
            for key in candidates(project) { projectMap[key, default: []].insert(project) }
        }
        return (codeMap, projectMap)
    }

    private struct MentionOccurrence {
        var token: String
        var range: NSRange
        var projects: Set<String>
        var codes: Set<String>
        var isProject: Bool
        var isCode: Bool
    }

    private struct SharedPair: Hashable {
        var project: String
        var code: String
    }

    private static func analyzeMentions(text: String, ns: NSString, full: NSRange, vocabulary: RuleVocabulary,
                                        action: Rule.Action, facts: inout Facts) {
        let maps = mentionMaps(vocabulary)
        let matches = tokenMatches(in: text)
        let cue = regex("\\b(?:goes\\s+to|go\\s+to|assigned\\s+to|assign\\s+to|to|first|then|next|over|rest|remainder|remaining|max(?:imum)?|up\\s+to|capped?|cap\\s+of|hours?|hrs?|minutes?|mins?|after\\s+that|into|is|are)\\b")
        let followCue = regex("^\\s*(?:first|max(?:imum)?|up\\s+to|capped?|cap\\s+of|hours?|hrs?|minutes?|mins?)\\b")

        func clauseStart(before location: Int) -> Int {
            var index = location
            while index > 0 {
                let ch = ns.character(at: index - 1)
                if ch == 44 || ch == 58 || ch == 59 || ch == 46 { break } // , : ; .
                index -= 1
            }
            return index
        }

        // Full-name token spans for each project. A single word that is only part of a
        // multi-word project name counts as that project only when no other project is named.
        var fullProjectIndices: [String: Set<Int>] = [:]
        for project in vocabulary.projects {
            let parts = tokens(in: project)
            guard !parts.isEmpty else { continue }
            var indices = Set<Int>()
            if parts.count == 1 {
                for (index, token) in matches.enumerated() where token.text == parts[0] {
                    indices.insert(index)
                }
            } else if matches.count >= parts.count {
                for startIndex in 0...(matches.count - parts.count) {
                    var isMatch = true
                    for offset in 0..<parts.count where matches[startIndex + offset].text != parts[offset] {
                        isMatch = false
                        break
                    }
                    if isMatch {
                        for offset in 0..<parts.count { indices.insert(startIndex + offset) }
                    }
                }
            }
            fullProjectIndices[project] = indices
        }
        var allProjectTokenCandidates = Set<String>()
        for token in matches {
            allProjectTokenCandidates.formUnion(maps.projectMap[token.text] ?? [])
        }

        // A colon after a project turns the rest into a list of codes.
        var codeListColon: Int?
        if let colonRegex = regex("(?<!\\d):(?!\\d)") {
            for colon in colonRegex.matches(in: text, options: [], range: full) {
                let prefixTokens = matches.filter { $0.range.location < colon.range.location }
                let hasProjectBefore = prefixTokens.contains { token in
                    !(maps.projectMap[token.text] ?? []).isEmpty
                }
                if hasProjectBefore {
                    codeListColon = colon.range.location
                    break
                }
            }
        }

        var occurrences: [MentionOccurrence] = []
        for (tokenIndex, token) in matches.enumerated() {
            let codes = maps.codeMap[token.text] ?? []
            let rawProjects = maps.projectMap[token.text] ?? []
            if codes.isEmpty && rawProjects.isEmpty { continue }
            var isProject = false
            var isCode = false
            if !codes.isEmpty && !rawProjects.isEmpty {
                let start = clauseStart(before: token.range.location)
                let beforeRange = NSRange(location: start, length: token.range.location - start)
                let before = ns.substring(with: beforeRange)
                let afterStart = token.range.location + token.range.length
                let afterLength = min(24, ns.length - afterStart)
                let after = afterLength > 0 ? ns.substring(with: NSRange(location: afterStart, length: afterLength)) : ""
                let precededByCue = cue?.firstMatch(in: before, options: [], range: NSRange(location: 0, length: (before as NSString).length)) != nil
                let followedByCue = tokenIndex > 0 && followCue?.firstMatch(in: after, options: [], range: NSRange(location: 0, length: (after as NSString).length)) != nil
                if precededByCue || followedByCue {
                    isCode = true
                } else {
                    isProject = true
                }
            } else if !codes.isEmpty {
                isCode = true
            } else {
                isProject = true
            }

            if let colon = codeListColon, token.range.location > colon, !codes.isEmpty {
                isCode = true
                isProject = false
            }

            var validProjects = Set<String>()
            for project in rawProjects {
                if fullProjectIndices[project]?.contains(tokenIndex) == true {
                    validProjects.insert(project)
                } else if !allProjectTokenCandidates.contains(where: { $0 != project }) {
                    validProjects.insert(project)
                }
            }
            if isProject && validProjects.isEmpty {
                isProject = false
                if !codes.isEmpty { isCode = true } else { continue }
            }
            occurrences.append(MentionOccurrence(token: token.text, range: token.range,
                                                 projects: validProjects, codes: codes,
                                                 isProject: isProject, isCode: isCode))
        }

        // A shared project/code name that appears twice: first is the project, later ones are codes.
        let sharedIndices = occurrences.indices.filter {
            !occurrences[$0].projects.isEmpty && !occurrences[$0].codes.isEmpty
        }
        let grouped = Dictionary(grouping: sharedIndices, by: { occurrences[$0].token })
        for (_, indices) in grouped where indices.count >= 2 {
            if !indices.contains(where: { occurrences[$0].isCode }) {
                for index in indices.dropFirst() {
                    occurrences[index].isProject = false
                    occurrences[index].isCode = true
                }
            }
        }

        for occurrence in occurrences {
            if occurrence.isProject { facts.mentionedProjects.formUnion(occurrence.projects) }
            if occurrence.isCode { facts.mentionedCodes.formUnion(occurrence.codes) }
        }

        var projectPairs = Set<SharedPair>()
        var codePairs = Set<SharedPair>()
        for occurrence in occurrences {
            if occurrence.isProject {
                for project in occurrence.projects {
                    for code in occurrence.codes { projectPairs.insert(SharedPair(project: project, code: code)) }
                }
            }
            if occurrence.isCode {
                for project in occurrence.projects {
                    for code in occurrence.codes { codePairs.insert(SharedPair(project: project, code: code)) }
                }
            }
        }

        if action == .assign && facts.mentionedCodes.isEmpty {
            for pair in projectPairs.sorted(by: { ($0.project, $0.code) < ($1.project, $1.code) })
            where !facts.mentionedCodes.contains(pair.code) {
                facts.mentionedCodes.insert(pair.code)
                facts.mentionAssumptions.append(sharedAssumption(pair))
                if let index = occurrences.firstIndex(where: {
                    $0.isProject && $0.projects.contains(pair.project) && $0.codes.contains(pair.code)
                }) {
                    occurrences[index].isCode = true
                }
            }
        }
        if action == .assign && facts.mentionedProjects.isEmpty {
            for pair in codePairs.sorted(by: { ($0.project, $0.code) < ($1.project, $1.code) })
            where !facts.mentionedProjects.contains(pair.project) {
                facts.mentionedProjects.insert(pair.project)
                facts.mentionAssumptions.append(sharedAssumption(pair))
                if let index = occurrences.firstIndex(where: {
                    $0.isCode && $0.projects.contains(pair.project) && $0.codes.contains(pair.code)
                }) {
                    occurrences[index].isProject = true
                }
            }
        }

        var codeOccurrences: [CodeOccurrence] = []
        for occurrence in occurrences where occurrence.isCode {
            for code in occurrence.codes.sorted() {
                codeOccurrences.append(CodeOccurrence(code: code, range: occurrence.range))
            }
        }
        facts.codeOccurrences = codeOccurrences.sorted {
            if $0.range.location == $1.range.location { return $0.code < $1.code }
            return $0.range.location < $1.range.location
        }
        if action == .assign {
            facts.mentionedCodes.formUnion(codeOccurrences.map(\.code))
        }
    }

    private static func sharedAssumption(_ pair: SharedPair) -> String {
        if pair.project == pair.code {
            return "\(pair.project) is used as both the project and the code, because nothing else gives the other one."
        }
        return "\(pair.project) is used as the project and \(pair.code) as the code, because nothing else gives the other one."
    }

    // MARK: Expected step order and cap ownership

    private static func analyzeExpectedSteps(text: String, ns: NSString, full: NSRange, facts: inout Facts) {
        guard !facts.codeOccurrences.isEmpty || !facts.capOccurrences.isEmpty else { return }
        let boundaryRegex = regex("[,;]|(?<!\\d):(?!\\d)|(?<!\\d)\\.(?!\\d)|\\b(?:and\\s+then|after\\s+that|the\\s+rest|rest|anything\\s+over|remainder|remaining|whatever\\s+is\\s+left|whatever's\\s+left|what's\\s+left|what\\s+is\\s+left|then)\\b")
        var boundaries = boundaryRegex?.matches(in: text, options: [], range: full).map(\.range) ?? []
        if let andRegex = regex("\\band\\b") {
            for match in andRegex.matches(in: text, options: [], range: full) {
                if boundaries.contains(where: { overlaps($0, match.range) }) { continue }
                let afterStart = match.range.location + match.range.length
                let nextBoundary = boundaries.filter { $0.location > match.range.location }
                    .map(\.location).min() ?? (full.location + full.length)
                if afterStart < nextBoundary,
                   facts.codeOccurrences.contains(where: { $0.range.location >= afterStart && $0.range.location < nextBoundary }) {
                    boundaries.append(match.range)
                }
            }
        }
        boundaries.sort { $0.location < $1.location }

        var segments: [NSRange] = []
        var cursor = full.location
        for boundary in boundaries {
            if boundary.location > cursor {
                segments.append(NSRange(location: cursor, length: boundary.location - cursor))
            }
            cursor = max(cursor, boundary.location + boundary.length)
        }
        if cursor < full.location + full.length {
            segments.append(NSRange(location: cursor, length: full.location + full.length - cursor))
        }

        var expected: [ExpectedStep] = []
        var lastCode: String?
        for segment in segments {
            let segmentEnd = segment.location + segment.length
            let codesInSegment = facts.codeOccurrences
                .filter { $0.range.location >= segment.location && $0.range.location < segmentEnd }
                .sorted { $0.range.location < $1.range.location }
            var uniqueCodes: [String] = []
            for occurrence in codesInSegment where !uniqueCodes.contains(occurrence.code) {
                uniqueCodes.append(occurrence.code)
            }
            let capsInSegment = facts.capOccurrences
                .filter { $0.range.location >= segment.location && $0.range.location < segmentEnd }
                .sorted { $0.range.location < $1.range.location }

            if capsInSegment.isEmpty {
                for code in uniqueCodes {
                    expected.append(ExpectedStep(code: code, cap: nil))
                    lastCode = code
                }
            } else if uniqueCodes.count == 1 {
                let code = uniqueCodes[0]
                if capsInSegment.count == 1 {
                    expected.append(ExpectedStep(code: code, cap: capsInSegment[0].value))
                } else {
                    facts.stepProblems.append("Cannot tell which cap applies to \(code); more than one cap is given for it.")
                    expected.append(ExpectedStep(code: code, cap: capsInSegment[0].value))
                }
                lastCode = code
            } else if uniqueCodes.isEmpty {
                if capsInSegment.count == 1, let last = lastCode,
                   let index = expected.lastIndex(where: { $0.code == last }) {
                    if expected[index].cap == nil {
                        expected[index].cap = capsInSegment[0].value
                    } else {
                        facts.stepProblems.append("Cannot tell which cap applies to \(last); more than one cap is given for it.")
                    }
                } else if lastCode != nil || capsInSegment.count > 1 {
                    for cap in capsInSegment {
                        facts.stepProblems.append("Cannot tell which code the cap \(formatNumber(cap.value)) belongs to.")
                    }
                } else {
                    for cap in capsInSegment {
                        facts.stepProblems.append("Cannot tell which code the cap \(formatNumber(cap.value)) belongs to.")
                    }
                }
            } else {
                for cap in capsInSegment {
                    facts.stepProblems.append("Cannot tell which code the cap \(formatNumber(cap.value)) belongs to.")
                }
                for code in uniqueCodes {
                    expected.append(ExpectedStep(code: code, cap: nil))
                    lastCode = code
                }
            }
        }
        // Preserve code order from occurrences even when an ambiguous segment had multiple codes.
        if expected.isEmpty, !facts.codeOccurrences.isEmpty {
            var seen = Set<String>()
            for occurrence in facts.codeOccurrences where seen.insert(occurrence.code).inserted {
                expected.append(ExpectedStep(code: occurrence.code, cap: nil))
            }
        }
        facts.expectedSteps = expected
    }

    // MARK: Unsupported, negation, fallbacks

    private static func analyzeUnsupported(text: String, ns: NSString, full: NSRange, facts: inout Facts) {
        func has(_ pattern: String) -> Bool {
            regex(pattern)?.firstMatch(in: text, options: [], range: full) != nil
        }
        func flagPhrases(_ pattern: String, _ message: String) {
            guard let re = regex(pattern) else { return }
            let matches = re.matches(in: text, options: [], range: full)
            guard !matches.isEmpty else { return }
            facts.unsupported.append(message)
            for match in matches { facts.handledPhraseRanges.append(match.range) }
        }

        if has("%|\\bpercent\\b|\\bper\\s+cent\\b") {
            facts.unsupported.append("Percentages are not supported.")
        }
        if has("\\bsplit\\b|\\bsplitting\\b|\\b\\d+\\s*/\\s*\\d+\\b") {
            facts.unsupported.append("Splitting time is not supported.")
        }
        // "after 2 hours" says when a code starts, which is the opposite of a cap on it.
        if has("\\b(?:after|once|past|beyond|above|over|(?<!no )more\\s+than)\\s+(?:the\\s+)?(?:first\\s+)?(?:\\d+(?:\\.\\d+)?|\(wordNumberPattern))\\s*(?:hours?|hrs?|h|minutes?|mins?)\\b") {
            facts.unsupported.append("A code that starts after some hours is not supported. Say what the first hours go to.")
        }
        if has("\\bhalf\\b|\\bhalves\\b|\\bhalve\\b") {
            facts.unsupported.append("Halving time is not supported.")
        }
        if has("\\b(?:per|a|an|each|every)\\s+(?:week|month)\\b|\\bweekly\\b|\\bmonthly\\b|\\b(?:hours?|hrs?)\\s*(?:a|per|each)?\\s*(?:week|month)\\b") {
            facts.unsupported.append("Weekly or monthly limits are not supported.")
        }
        if has("\\bevery\\s+other\\b|\\bevery\\s+second\\b") {
            facts.unsupported.append("Every-other-day or every-other-week schedules are not supported.")
        }
        flagPhrases("\\bat\\s+least\\b|\\bminimum\\b",
                    "A minimum is not supported; only a maximum cap is.")
        flagPhrases("\\b(?:should\\s+not|shouldn't)\\s+(?:go|be)\\b",
                    "The sentence says a code should not be used; that is not supported.")
        if !facts.capOccurrences.isEmpty {
            flagPhrases("\\bper\\s+project\\b",
                        "A cap for each project is not supported; a cap applies to all projects of a rule together.")
            flagPhrases("\\beach\\b(?!\\s+(?:day|weeks?|weekdays?|weekends?|months?))",
                        "A cap for each project is not supported; a cap applies to all projects of a rule together.")
        }
    }

    private static func analyzeNegation(text: String, ns: NSString, full: NSRange, facts: inout Facts) {
        let markerPattern = "\\b(?:never|ignore|ignoring|ignored|don't\\s+count|do\\s+not\\s+count|doesn't\\s+count|does\\s+not\\s+count|isn't\\s+counted|is\\s+not\\s+counted|not\\s+counted|exclude|excluded|skip|skipped)\\b"
        if let re = regex(markerPattern) {
            let matches = re.matches(in: text, options: [], range: full)
            facts.hasNegativeMarker = !matches.isEmpty
            for match in matches { facts.handledPhraseRanges.append(match.range) }
        }
        let positiveCue = regex("\\b(?:first|goes\\s+to|go\\s+to|assigned\\s+to|assign|up\\s+to|max(?:imum)?|capped?|cap\\s+of|then|anything\\s+over|the\\s+rest|rest|remainder|remaining|whatever\\s+is\\s+left|what's\\s+left|hours?|hrs?|minutes?|mins?)\\b")
        let hasPositiveCue = positiveCue?.firstMatch(in: text, options: [], range: full) != nil
        facts.exclusionIntent = facts.hasNegativeMarker && !hasPositiveCue
    }

    private static func fallbackPhrase(in text: String, ns: NSString, range: NSRange, excluding: [NSRange]) -> Rule.Fallback? {
        let patterns: [(Rule.Fallback, String)] = [
            (.review, "\\b(?:check\\s+with\\s+me|ask\\s+me|needs?\\s+review|for\\s+review|review(?:\\s+it)?|confirm\\s+with\\s+me|flag(?:\\s+it)?)\\b"),
            (.ignore, "\\b(?:ignore(?:d)?|not\\s+counted|isn't\\s+counted|is\\s+not\\s+counted|don't\\s+count|do\\s+not\\s+count|never\\s+count|skip(?:ped)?|not\\s+count)\\b"),
            (.nextRule, "\\b(?:next\\s+rule|following\\s+rule|subsequent\\s+rule|other\\s+rules?)\\b"),
        ]
        var best: (Int, Rule.Fallback)?
        for (fallback, pattern) in patterns {
            guard let re = regex(pattern) else { continue }
            for match in re.matches(in: text, options: [], range: range) {
                if excluding.contains(where: { overlaps($0, match.range) }) { continue }
                if let current = best {
                    if match.range.location < current.0 { best = (match.range.location, fallback) }
                } else {
                    best = (match.range.location, fallback)
                }
            }
        }
        return best?.1
    }

    private static let outsideMarkerPattern = "\\b(?:outside(?:\\s+(?:those|that|the)\\s+(?:hours|window|times))?|outside\\s+hours|other\\s+times?|otherwise|after\\s+hours|before\\s+hours|not\\s+(?:in|during)\\s+(?:those|the)\\s+(?:hours|window))\\b"
    private static let leftoverCuePattern = "\\b(?:the\\s+rest|rest|remainder|remaining|anything\\s+over|anything\\s+else|whatever\\s+is\\s+left|whatever's\\s+left|what's\\s+left|what\\s+is\\s+left|left\\s+over|leftover)\\b"
    private static let continuationPattern = "\\b(?:the\\s+rest|rest|anything\\s+over|anything\\s+else|remaining|remainder|whatever\\s+is\\s+left|whatever's\\s+left|what's\\s+left|what\\s+is\\s+left|after\\s+that|then)\\b"

    private static func clauseRanges(text: String, ns: NSString, full: NSRange) -> [NSRange] {
        let boundaryRegex = regex("[,;]|(?<!\\d):(?!\\d)|(?<!\\d)\\.(?!\\d)")
        let boundaries = boundaryRegex?.matches(in: text, options: [], range: full).map(\.range) ?? []
        var clauses: [NSRange] = []
        var cursor = full.location
        for boundary in boundaries.sorted(by: { $0.location < $1.location }) {
            if boundary.location > cursor {
                clauses.append(NSRange(location: cursor, length: boundary.location - cursor))
            }
            cursor = max(cursor, boundary.location + boundary.length)
        }
        if cursor < full.location + full.length {
            clauses.append(NSRange(location: cursor, length: full.location + full.length - cursor))
        }
        return clauses
    }

    private static func analyzeOutsideAndLeftover(text: String, ns: NSString, full: NSRange, facts: inout Facts) {
        let clauses = clauseRanges(text: text, ns: ns, full: full)
        let clauseFallbacks: [(fallback: Rule.Fallback, range: NSRange)] = clauses.compactMap { clause in
            guard let fallback = fallbackPhrase(in: text, ns: ns, range: clause, excluding: []) else { return nil }
            return (fallback, clause)
        }
        let cueRegex = regex(leftoverCuePattern)
        let markerRegex = regex(outsideMarkerPattern)
        var outsideMarkerClauses = Set<Int>()
        if let markerRegex {
            for match in markerRegex.matches(in: text, options: [], range: full) {
                if let index = clauses.firstIndex(where: {
                    match.range.location >= $0.location && match.range.location < $0.location + $0.length
                }) {
                    outsideMarkerClauses.insert(index)
                }
            }
        }
        func fallback(forClause index: Int) -> Rule.Fallback? {
            clauseFallbacks.first { $0.range == clauses[index] }?.fallback
        }
        func hasLeftoverCue(_ index: Int) -> Bool {
            cueRegex?.firstMatch(in: text, options: [], range: clauses[index]) != nil
        }

        var outsideAssignments: [(index: Int, fallback: Rule.Fallback)] = []
        var attachedOutside = Set<Int>()
        if !outsideMarkerClauses.isEmpty {
            for index in outsideMarkerClauses.sorted() {
                guard let fallback = fallback(forClause: index) else { continue }
                if hasLeftoverCue(index) {
                    facts.sentenceProblems.append("Could not tell whether the fallback applies to leftover time or time outside the window.")
                } else {
                    outsideAssignments.append((index, fallback))
                    attachedOutside.insert(index)
                }
            }
            for markerIndex in outsideMarkerClauses.sorted() where !attachedOutside.contains(markerIndex) {
                if fallback(forClause: markerIndex) != nil { continue }
                var candidates: [(index: Int, fallback: Rule.Fallback)] = []
                for adjacent in [markerIndex - 1, markerIndex + 1]
                where adjacent >= 0 && adjacent < clauses.count {
                    if outsideMarkerClauses.contains(adjacent) || attachedOutside.contains(adjacent) { continue }
                    if let fallback = fallback(forClause: adjacent), !hasLeftoverCue(adjacent) {
                        candidates.append((adjacent, fallback))
                    }
                }
                if candidates.count == 1 {
                    outsideAssignments.append(candidates[0])
                    attachedOutside.insert(candidates[0].index)
                } else if candidates.count > 1 {
                    facts.sentenceProblems.append("Could not tell which fallback applies outside the window.")
                }
            }
        }
        if !outsideAssignments.isEmpty {
            let distinct = Set(outsideAssignments.map(\.fallback))
            if distinct.count == 1 {
                facts.expectedOutside = outsideAssignments.first?.fallback
            } else {
                facts.sentenceProblems.append("Could not tell what to do outside the window; conflicting fallbacks were given.")
            }
        }

        if !facts.exclusionIntent {
            let remaining = clauseFallbacks.filter { entry in
                !attachedOutside.contains(where: { clauses[$0] == entry.range })
            }
            for entry in remaining {
                if let index = clauses.firstIndex(of: entry.range),
                   !outsideMarkerClauses.isEmpty, !hasLeftoverCue(index) {
                    facts.sentenceProblems.append("Could not tell whether the fallback applies to leftover time or time outside the window.")
                }
            }
            let distinct = Set(remaining.map(\.fallback))
            if distinct.count > 1 {
                facts.sentenceProblems.append("Could not tell what to do with leftover time; conflicting fallbacks were given.")
            } else if let fallback = remaining.first?.fallback {
                facts.expectedLeftover = fallback
            }
        }

        if let re = regex(continuationPattern),
           re.firstMatch(in: text, options: [], range: full) != nil {
            facts.hasContinuation = true
        }
    }

    // MARK: Word safety net

    private static let safeWords: Set<String> = [
        "a", "an", "the", "and", "or", "on", "at", "in", "of", "to", "from", "for", "with", "by",
        "as", "into", "onto", "per", "that", "this", "those", "these", "it", "is", "are", "be",
        "been", "being", "was", "were", "has", "have", "had", "do", "does", "did", "all", "any",
        "each", "every", "some", "both", "please", "also", "single", "work", "works",
        "working", "time", "times", "hour", "hours", "hr", "hrs", "h", "minute", "minutes", "min",
        "mins", "go", "goes", "going", "gone", "put", "puts", "book", "books", "booked", "assign",
        "assigned", "assigns", "count", "counts", "counted", "should", "first", "next", "then",
        "after", "before", "until", "till", "through", "between", "over", "rest", "remainder",
        "remaining", "anything", "everything", "else", "whatever", "whatever's", "what", "what's", "left", "max", "maximum", "up", "capped", "cap", "caps", "during",
        "week", "weeks", "weekday", "weekdays", "workday", "workdays", "weekend", "weekends",
        "daily", "day", "days", "other", "outside", "otherwise", "around", "clock", "check", "me",
        "ask", "needs", "need", "review", "confirm", "flag", "rule", "rules", "following",
        "subsequent", "am", "pm", "ignore", "ignores", "ignoring", "ignored", "never", "don't",
        "dont", "doesn't", "doesnt", "isn't", "isnt", "exclude", "excludes", "excluded", "skip",
        "skipped", "mon", "monday", "mondays", "tue", "tues", "tuesday", "tuesdays", "wed",
        "wednesday", "wednesdays", "thu", "thur", "thurs", "thursday", "thursdays", "fri", "friday",
        "fridays", "sat", "saturday", "saturdays", "sun", "sunday", "sundays", "biz", "dev",
        "presales", "presale",
    ]

    private static func unknownWords(text: String, ns: NSString, full: NSRange, consumed: Consumed,
                                     vocabulary: RuleVocabulary, facts: Facts) -> [String] {
        let maps = mentionMaps(vocabulary)
        var known = safeWords
        known.formUnion(maps.codeMap.keys)
        known.formUnion(maps.projectMap.keys)
        known.formUnion(wordNumbers.keys)
        for project in vocabulary.projects { known.formUnion(tokens(in: project)) }
        for code in vocabulary.codes {
            known.formUnion(tokens(in: code.code))
            known.formUnion(tokens(in: code.name))
        }

        var unknown: [String] = []
        var seen = Set<String>()
        if let re = regex("[a-z0-9]+(?:'[a-z0-9]+)?") {
            for match in re.matches(in: text, options: [], range: full) {
                let token = ns.substring(with: match.range)
                if token.allSatisfy({ $0.isASCII && $0.isNumber }) { continue }
                if known.contains(token) { continue }
                if !consumed.isFree(match.range) { continue }
                if facts.handledPhraseRanges.contains(where: { overlaps($0, match.range) }) { continue }
                if seen.insert(token).inserted { unknown.append(token) }
            }
        }
        return unknown
    }
}
