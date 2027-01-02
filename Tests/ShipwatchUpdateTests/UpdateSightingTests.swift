import Foundation
import Testing
@testable import ShipwatchUpdate

struct UpdateSightingTests {
    private let current = UpdateVersion(major: 1, minor: 2, patch: 3)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func needsCheck(_ tag: String, offered: UpdateVersion? = nil, checkedAgo: TimeInterval? = 3600, failures: Int = 0) -> Bool {
        UpdateSighting.needsCheck(
            tag: tag, current: current, offered: offered, lastCheck: checkedAgo.map { now.addingTimeInterval(-$0) },
            failures: failures, now: now
        )
    }

    @Test func checksForANewerRelease() {
        #expect(needsCheck("v1.2.4"))
        #expect(needsCheck("v1.2.5", offered: UpdateVersion(major: 1, minor: 2, patch: 4)))
    }

    @Test(arguments: ["v1.2.3", "v1.2.2", "v1.3.0-beta.1", "nightly", ""])
    func ignoresReleasesItCannotUpdateTo(_ tag: String) {
        #expect(!needsCheck(tag))
    }

    @Test func leavesAReleaseAlreadyOnOfferAlone() {
        #expect(!needsCheck("v1.2.4", offered: UpdateVersion(major: 1, minor: 2, patch: 4)))
    }

    @Test func repeatsAMissedReleaseAtMostEveryFiveMinutes() {
        #expect(!needsCheck("v1.2.4", checkedAgo: 299))
        #expect(needsCheck("v1.2.4", checkedAgo: 300))
    }

    @Test func leavesLaunchAndFailedChecksToTheSchedule() {
        #expect(!needsCheck("v1.2.4", checkedAgo: nil))
        #expect(!needsCheck("v1.2.4", failures: 1))
    }
}
