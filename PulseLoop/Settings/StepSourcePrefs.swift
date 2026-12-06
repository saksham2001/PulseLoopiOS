import Foundation
import Observation

enum StepSource: String, CaseIterable, Identifiable {
    case ring
    case phone
    case auto

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ring: return "Ring"
        case .phone: return "Phone"
        case .auto: return "Auto (Highest)"
        }
    }
}

/// User preference for where daily step counts come from (Android PR #98).
@MainActor
@Observable
final class StepSourcePrefsStore {
    static let shared = StepSourcePrefsStore()
    private static let key = "stepSourcePrefs.source"

    var source: StepSource {
        didSet {
            UserDefaults.standard.set(source.rawValue, forKey: Self.key)
            PulseDataChange.shared.notify()
        }
    }

    init() {
        let raw = UserDefaults.standard.string(forKey: Self.key)
        self.source = raw.flatMap(StepSource.init(rawValue:)) ?? .ring
    }
}
