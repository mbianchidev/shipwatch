import Foundation
import Testing
@testable import ShipwatchCore

struct ClonePruneTests {
    private func makeFixture(branches: [String]) throws -> GitFixture {
        let fixture = try GitFixture()
        let upstream = TempDirectory(existing: fixture.upstream)
        for branch in branches {
            try fixture.runner.checked(["push", "--quiet", "origin", "main:refs/heads/\(branch)"], in: upstream.base)
        }
        try fixture.git(["fetch", "--quiet", "origin"])
        return fixture
    }

    private func prune(_ fixture: GitFixture) -> ClonePruneOutcome {
        CloneSyncer(git: fixture.runner).prune(fixture.clone)
    }

    private func refs(_ fixture: GitFixture) throws -> [String] {
        try fixture.git(["for-each-ref", "--format=%(refname)"]).trimmed.split(separator: "\n").map(String.init)
    }

    @Test func forgetsOnlyBranchesGoneFromTheRemote() throws {
        let fixture = try makeFixture(branches: ["feat/gone", "feat/kept"])
        defer { fixture.remove() }
        // Local work on the deleted branch, a tag only this clone has, and an edited file all have to survive.
        try fixture.git(["branch", "--quiet", "feat/gone", "origin/feat/gone"])
        try fixture.git(["tag", "local-only"])
        try fixture.git(["config", "fetch.pruneTags", "true"])
        try fixture.local.write("README.md", "edited locally\n")
        try fixture.runner.checked(["push", "--quiet", "origin", "--delete", "feat/gone"], in: fixture.upstream)

        #expect(prune(fixture) == .pruned(["feat/gone"]))
        let left = try refs(fixture)
        #expect(!left.contains("refs/remotes/origin/feat/gone"))
        #expect(left.contains("refs/remotes/origin/feat/kept"))
        #expect(left.contains("refs/heads/feat/gone"))
        #expect(left.contains("refs/tags/local-only"))
        #expect(try String(contentsOf: fixture.local.url("README.md"), encoding: .utf8) == "edited locally\n")
        #expect(prune(fixture) == .pruned([]))
    }

    @Test(arguments: ["+refs/heads/*:refs/heads/*", "+refs/*:refs/*", "+refs/tags/*:refs/tags/*"])
    func refusesClonesWherePruningWouldDeleteLocalRefs(_ refspec: String) throws {
        let fixture = try makeFixture(branches: [])
        defer { fixture.remove() }
        try fixture.git(["branch", "--quiet", "local-work"])
        try fixture.git(["tag", "local-only"])
        try fixture.git(["config", "--add", "remote.origin.fetch", refspec])
        let before = try refs(fixture)

        guard case .failed = prune(fixture) else { Issue.record("pruned with \(refspec)"); return }
        #expect(try refs(fixture) == before)
    }

    @Test func reportsAnUnreachableRemoteAndKeepsItsBranches() throws {
        let fixture = try makeFixture(branches: ["feat/kept"])
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.remote)
        guard case .failed = prune(fixture) else { Issue.record("expected a failure"); return }
        #expect(try refs(fixture).contains("refs/remotes/origin/feat/kept"))
    }
}

struct AutomationSettingTests {
    static let alpha = RepoRef(owner: "octocat", name: "alpha")
    static let beta = RepoRef(owner: "octocat", name: "beta")
    static let solo = RepoRef(owner: "acme-org", name: "solo")

    /// What Shipwatch 0.0.28 saved. Updating must keep all of it and leave the new setting off.
    @Test func keepsEverySettingOfAnOlderVersion() throws {
        let group = "6F1C1B7E-6A53-4C1B-9C55-0D3C8B1D2A11"
        let json = """
        {"groups":[{"id":"\(group)","name":"Tools","isExpanded":true,"rerunsUnacquired":true,"mergesDependabot":false}],
         "items":[
          {"ref":{"owner":"octocat","name":"alpha"},"formerRefs":[{"owner":"octocat","name":"old-alpha"}],"hidden":true,"group":"\(group)","mergesDependabot":true},
          {"ref":{"owner":"octocat","name":"beta"},"formerRefs":[],"hidden":false,"group":"\(group)","rerunsUnacquired":false},
          {"ref":{"owner":"acme-org","name":"solo"},"formerRefs":[],"hidden":false,"mergesDependabot":true}]}
        """
        let list = try JSONDecoder().decode(RepoList.self, from: Data(json.utf8))
        let id = try #require(UUID(uuidString: group))

        #expect(list.groups == [RepoGroup(id: id, name: "Tools", isExpanded: true, rerunsUnacquired: true)])
        #expect(list.items == [
            TrackedRepo(ref: Self.alpha, hidden: true, group: id, formerRefs: [RepoRef(owner: "octocat", name: "old-alpha")], mergesDependabot: true),
            TrackedRepo(ref: Self.beta, group: id, rerunsUnacquired: false),
            TrackedRepo(ref: Self.solo, mergesDependabot: true),
        ])
        #expect(list.items.map { list.isOn(.reruns, $0) } == [true, false, false])
        #expect(list.items.map { list.isOn(.merges, $0) } == [true, false, true])
        #expect(list.items.allSatisfy { !list.isOn(.prunes, $0) })
        #expect(try JSONDecoder().decode(RepoList.self, from: JSONEncoder().encode(list)) == list)
    }

    private func makeList() -> (RepoList, RepoGroup.ID) {
        var list = RepoList([Self.alpha, Self.beta, Self.solo].map { TrackedRepo(ref: $0) })
        let group = list.addGroup(named: "Tools", members: [Self.alpha.key, Self.beta.key])
        return (list, group)
    }

    @Test(arguments: RepoAutomation.allCases)
    func groupsReadMixedWhileAMemberDiffers(_ automation: RepoAutomation) {
        var (list, group) = makeList()
        #expect(list.state(automation, group: group) == .off)
        list.set(automation, group: group, true)
        #expect(list.state(automation, group: group) == .on)
        list.set(automation, [Self.beta.key], false)
        #expect(list.state(automation, group: group) == .mixed)
        for other in RepoAutomation.allCases where other != automation {
            #expect(list.state(other, group: group) == .off)
        }
    }

    @Test func turnsEverythingOnAndOff() {
        var (list, group) = makeList()
        list.set(.prunes, [Self.beta.key], true)
        list.setEverywhere(.prunes, true)
        #expect(list.items.allSatisfy { list.isOn(.prunes, $0) })
        #expect(list.state(.prunes, group: group) == .on)
        list.setEverywhere(.prunes, false)
        #expect(list.items.allSatisfy { !list.isOn(.prunes, $0) && $0.prunesBranches == nil })
    }
}
