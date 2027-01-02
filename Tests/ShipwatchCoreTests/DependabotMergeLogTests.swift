import Foundation
import Testing
@testable import ShipwatchCore

struct DependabotMergeLogTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shipwatch-tests-\(UUID().uuidString)")
    var store: DependabotMergeStore { DependabotMergeStore(url: directory.appendingPathComponent("Shipwatch/DependabotMerges.json")) }
    let api = RepoRef(owner: "octocat", name: "api-server")
    let site = RepoRef(owner: "octocat", name: "website")

    func entry(_ repo: RepoRef, _ number: Int, daysAgo: Double = 0) -> DependabotMergeLog.Entry {
        .init(repo: repo, number: number, mergedAt: Fixtures.now.addingTimeInterval(-daysAgo * 86_400))
    }

    @Test func keepsCountingAcrossLaunches() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try store.load() == DependabotMergeLog())

        _ = try store.record(entry(api, 7, daysAgo: 3))
        _ = try store.record(entry(site, 7, daysAgo: 1))
        let recorded = try store.record(entry(api, 9))

        let loaded = try store.load()
        #expect(loaded == recorded)
        #expect(loaded.count == 3)
        #expect(loaded.count(in: TrackedRepo(ref: api)) == 2)
        #expect(loaded.firstMergedAt == entry(api, 7, daysAgo: 3).mergedAt)
        let permissions = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }

    @Test func countsAPullRequestOnce() {
        var log = DependabotMergeLog()
        log.add(entry(api, 7, daysAgo: 1))
        log.add(entry(api, 7))
        #expect(log.entries == [entry(api, 7, daysAgo: 1)])
    }

    @Test func followsRenamedRepositories() {
        let log = DependabotMergeLog(entries: [entry(api, 7), entry(site, 8)])
        let renamed = TrackedRepo(ref: RepoRef(owner: "acme-org", name: "api"), formerRefs: [api])
        #expect(log.count(in: renamed) == 1)
    }

    @Test(arguments: [#"{"version":99,"entries":[]}"#, "not json"])
    func neverOverwritesAFileItCannotRead(_ content: String) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: store.url)

        #expect(throws: (any Error).self) { try store.load() }
        #expect(throws: (any Error).self) { try store.record(entry(api, 7)) }
        #expect(try String(contentsOf: store.url, encoding: .utf8) == content)
    }
}
