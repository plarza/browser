import Observation

/// Whether the iPhone's Settings are open, and on both apps the page of them to go to next.
@Observable
final class SettingsDoor {
    static let shared = SettingsDoor()
    var isOpen = false
    var path: [String] = []
}

