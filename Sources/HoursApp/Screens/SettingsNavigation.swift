import Foundation

public enum SettingsTab: String, CaseIterable, Sendable, Identifiable {
    case codes
    case rules
    case projects
    case sources
    case sync
    case general

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .codes: return "Codes"
        case .rules: return "Rules"
        case .projects: return "Projects"
        case .sources: return "Sources"
        case .sync: return "Sync"
        case .general: return "General"
        }
    }

    public var systemImage: String {
        switch self {
        case .codes: return "tag"
        case .rules: return "list.number"
        case .projects: return "folder"
        case .sources: return "tray.full"
        case .sync: return "arrow.triangle.2.circlepath"
        case .general: return "gearshape"
        }
    }
}

public struct PendingRule: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let form: RuleForm

    public init(id: UUID = UUID(), form: RuleForm) {
        self.id = id
        self.form = form
    }
}
