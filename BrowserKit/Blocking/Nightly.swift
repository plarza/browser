import Foundation
#if os(iOS)
import BackgroundTasks
#endif

/// The filter lists' daily fetch and compile, half a minute of a core, at a moment the system picks when nobody waits
/// for the device: on the Mac while it's idle, on the iPhone while it charges.
public enum Nightly {
    #if os(iOS)
    private static let name = "network.aza.browser.filters"

    /// Before the app has finished launching, as iOS asks.
    public static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { task in
            MainActor.assumeIsolated {
                let work = Task {
                    await Blocker.shared.refreshed()
                    schedule()
                    task.setTaskCompleted(success: !Task.isCancelled)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
    }

    static func schedule() {
        let request = BGProcessingTaskRequest(identifier: name)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = (Blocker.shared.lastFetched ?? .now).addingTimeInterval(Blocker.day)
        // Refused where nothing runs in the background, as in the simulator: then the lists are fetched in use.
        try? BGTaskScheduler.shared.submit(request)
    }
    #else
    private static let activity = NSBackgroundActivityScheduler(identifier: "network.aza.browser.filters")

    static func schedule() {
        activity.repeats = true
        // Often enough to be the day's update soon after it's due; most times there's nothing to do.
        activity.interval = 4 * 60 * 60
        activity.tolerance = 2 * 60 * 60
        activity.qualityOfService = .background
        activity.schedule { done in
            Task { @MainActor in
                await Blocker.shared.refreshed()
                done(.finished)
            }
        }
    }
    #endif
}
