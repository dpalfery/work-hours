import Foundation

/// A code hours can be booked to.
public struct TimeCode: Codable, Sendable, Hashable, Identifiable {
    public var code: String
    public var name: String
    /// What belongs on this code, in the user's words.
    public var details: String
    /// Projects that go here when no rule decides otherwise.
    public var projects: [String]
    public var active: Bool
    public var id: String { code }

    public init(code: String, name: String, details: String = "", projects: [String] = [], active: Bool = true) {
        self.code = code
        self.name = name
        self.details = details
        self.projects = projects
        self.active = active
    }
}

/// A code or rule written by hand may leave out anything that has a usual value.
extension TimeCode {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(code: try c.decode(String.self, forKey: .code),
                  name: try c.decode(String.self, forKey: .name),
                  details: try c.decodeIfPresent(String.self, forKey: .details) ?? "",
                  projects: try c.decodeIfPresent([String].self, forKey: .projects) ?? [],
                  active: try c.decodeIfPresent(Bool.self, forKey: .active) ?? true)
    }
}

public enum Weekday: String, Codable, Sendable, CaseIterable {
    case mon, tue, wed, thu, fri, sat, sun
    public static let workdays: [Weekday] = [.mon, .tue, .wed, .thu, .fri]
}

/// Rules are tried in list order; the first enabled rule whose `match` fits a block decides it.
public struct Rule: Codable, Sendable, Hashable, Identifiable {
    public enum Action: String, Codable, Sendable { case assign, exclude }
    public enum Fallback: String, Codable, Sendable { case ignore, review, nextRule }

    public struct Match: Codable, Sendable, Hashable {
        public var projects: [String]
        public init(projects: [String]) { self.projects = projects }
    }

    public struct Window: Codable, Sendable, Hashable {
        public var days: [Weekday]
        /// 24-hour "HH:MM", from inclusive, to exclusive. Nil means all day.
        public var from: String?
        public var to: String?
        public init(days: [Weekday] = Weekday.allCases, from: String? = nil, to: String? = nil) {
            self.days = days
            self.from = from
            self.to = to
        }
    }

    public struct Step: Codable, Sendable, Hashable {
        public var code: String
        /// Nil means no cap. Caps apply per rule, per day, across all Macs.
        public var maxHoursPerDay: Double?
        public init(code: String, maxHoursPerDay: Double? = nil) {
            self.code = code
            self.maxHoursPerDay = maxHoursPerDay
        }
    }

    public var id: UUID
    public var name: String
    public var enabled: Bool
    public var action: Action
    public var match: Match
    public var when: Window
    /// Filled in order, earliest time first: time over one step's cap goes to the next.
    public var assign: [Step]
    /// Time left once every step is full.
    public var leftover: Fallback
    /// Matching time outside `when`.
    public var outsideWindow: Fallback
    /// The sentence the user typed, if the rule was drafted from text.
    public var sourceText: String?

    public init(id: UUID = UUID(), name: String, enabled: Bool = true, action: Action = .assign, match: Match,
                when: Window = .init(), assign: [Step] = [], leftover: Fallback = .review,
                outsideWindow: Fallback = .nextRule, sourceText: String? = nil) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.action = action
        self.match = match
        self.when = when
        self.assign = assign
        self.leftover = leftover
        self.outsideWindow = outsideWindow
        self.sourceText = sourceText
    }
}

extension Rule {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  name: try c.decode(String.self, forKey: .name),
                  enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true,
                  action: try c.decodeIfPresent(Action.self, forKey: .action) ?? .assign,
                  match: try c.decode(Match.self, forKey: .match),
                  when: try c.decodeIfPresent(Window.self, forKey: .when) ?? .init(),
                  assign: try c.decodeIfPresent([Step].self, forKey: .assign) ?? [],
                  leftover: try c.decodeIfPresent(Fallback.self, forKey: .leftover) ?? .review,
                  outsideWindow: try c.decodeIfPresent(Fallback.self, forKey: .outsideWindow) ?? .nextRule,
                  sourceText: try c.decodeIfPresent(String.self, forKey: .sourceText))
    }
}

extension Rule.Window {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(days: try c.decodeIfPresent([Weekday].self, forKey: .days) ?? Weekday.allCases,
                  from: try c.decodeIfPresent(String.self, forKey: .from),
                  to: try c.decodeIfPresent(String.self, forKey: .to))
    }
}
