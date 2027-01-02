import Foundation

/// Decides whether a Shipwatch release seen in the repository list is worth an update check before the next scheduled
/// one. The list only says that a release exists: what gets installed still comes from the verified update feed.
package enum UpdateSighting {
    /// GitHub's release feed can lag behind the list, so a check that missed the release is repeated, but not on every refresh.
    package static let minimumInterval: TimeInterval = 5 * 60

    /// - Parameters:
    ///   - offered: the newest release the last successful check found.
    ///   - lastCheck: `nil` until the check that follows every launch.
    ///   - failures: failed checks in a row. Their retries are already scheduled.
    package static func needsCheck(
        tag: String, current: UpdateVersion, offered: UpdateVersion?, lastCheck: Date?, failures: Int, now: Date = Date()
    ) -> Bool {
        guard let seen = UpdateVersion(tag: tag), seen > max(current, offered ?? .zero), failures == 0, let lastCheck else { return false }
        return now.timeIntervalSince(lastCheck) >= minimumInterval
    }
}
