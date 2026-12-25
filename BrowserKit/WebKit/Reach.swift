import Foundation
import Network

/// Whether there's a way out to the network at all.
nonisolated enum Reach {
    /// Answers once there is: at once if there is now.
    static func online() async {
        let monitor = NWPathMonitor()
        for await path in monitor where path.status == .satisfied { return }
    }
}
