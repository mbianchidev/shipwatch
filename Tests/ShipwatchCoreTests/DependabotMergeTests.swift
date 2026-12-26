import Foundation
import Testing
@testable import ShipwatchCore

struct DependabotMergeTests {
    static let repo = RepoRef(owner: "octocat", name: "api-server")
    static let sha = "9f1c2e7a4b3d5e6f708192a3b4c5d6e7f8091a2b"
    static let pull = DependabotPullRequest(
        number: 7, url: URL(string: "https://github.com/octocat/api-server/pull/7")!, headSha: sha, checks: .passing
    )
    static let dependabotCommit = commit("dependabot[bot]")

    static func commit(_ login: String, authors: Int = 1, signature: String = #"{"isValid":true,"wasSignedByGitHub":true}"#) -> String {
        #"{"commit":{"authors":{"totalCount":\#(authors),"nodes":[{"user":{"login":"\#(login)"}}]},"signature":\#(signature)}}"#
    }

    static func rollup(_ state: String) -> String {
        #"{"state":"\#(state)","contexts":{"nodes":[{"name":"Test"},{"context":"ci/external"}]}}"#
    }

    static func response(
        method: String = "SQUASH", state: String = "OPEN", draft: Bool = false, mergeable: String = "MERGEABLE",
        review: String = #""REVIEW_REQUIRED""#, head: String = sha, author: String = #"{"__typename":"Bot","login":"dependabot"}"#,
        protection: String = "null", rules: String = #"[{"parameters":null},{"parameters":{}}]"#,
        commits: [String] = [dependabotCommit], total: Int? = nil, rollup: String = rollup("SUCCESS")
    ) -> String {
        """
        {"data":{"repository":{"viewerDefaultMergeMethod":"\(method)","pullRequest":{
         "state":"\(state)","isDraft":\(draft),"mergeable":"\(mergeable)","reviewDecision":\(review),"headRefOid":"\(head)",
         "author":\(author),"baseRef":{"branchProtectionRule":\(protection),"rules":{"nodes":\(rules)}},
         "commits":{"totalCount":\(total ?? commits.count),"nodes":[\(commits.joined(separator: ","))]},
         "head":{"nodes":[{"commit":{"oid":"\(head)","statusCheckRollup":\(rollup)}}]}}}}}
        """
    }

    /// Answers the check with `response` and records every command.
    static func cli(_ response: String, commands: Locked<[[String]]>, merge: GitHubCLI.CLIError? = nil) -> GitHubCLI {
        GitHubCLI(executable: URL(fileURLWithPath: "/mock/gh")) { _, arguments in
            commands.value += [arguments]
            if arguments.first == "api" { return response }
            if let merge { throw merge }
            return ""
        }
    }

    @Test(arguments: [("SQUASH", "--squash"), ("MERGE", "--merge"), ("REBASE", "--rebase")])
    func mergesAGreenPullRequestAsAdministrator(method: String, flag: String) async throws {
        let commands = Locked<[[String]]>([])
        let cli = Self.cli(Self.response(method: method), commands: commands)
        #expect(try await cli.mergeDependabotPull(Self.pull, in: Self.repo) == .merged)
        #expect(commands.value.count == 2)
        #expect(commands.value.last == [
            "pr", "merge", "7", "--repo", "github.com/octocat/api-server", "--admin", flag, "--match-head-commit", Self.sha,
        ])
    }

    @Test(arguments: [
        (response(state: "MERGED"), .notOpen),
        (response(draft: true), .draft),
        (response(author: #"{"__typename":"User","login":"dependabot"}"#), .notDependabot),
        (response(author: "null"), .notDependabot),
        (response(head: "0000000000000000000000000000000000000000"), .headMoved),
        (response(commits: [dependabotCommit, commit("octocat")]), .foreignCommits),
        (response(commits: [commit("dependabot[bot]", authors: 2)]), .foreignCommits),
        (response(commits: [commit("dependabot[bot]", signature: "null")]), .foreignCommits),
        (response(commits: [commit("dependabot[bot]", signature: #"{"isValid":true,"wasSignedByGitHub":false}"#)]), .foreignCommits),
        (response(total: 101), .foreignCommits),
        (response(rollup: rollup("PENDING")), .checksNotGreen),
        (response(rollup: rollup("FAILURE")), .checksNotGreen),
        (response(rollup: "null"), .checksNotGreen),
        (response(protection: #"{"requiredStatusCheckContexts":["Test","e2e"]}"#), .missingRequiredChecks(["e2e"])),
        (
            response(rules: #"[{"parameters":{"requiredStatusChecks":[{"context":"ci/external"},{"context":"lint"}]}}]"#),
            .missingRequiredChecks(["lint"])
        ),
        (response(review: #""CHANGES_REQUESTED""#), .changesRequested),
        (response(mergeable: "CONFLICTING"), .notMergeable("CONFLICTING")),
        (response(mergeable: "UNKNOWN"), .notMergeable("UNKNOWN")),
    ] as [(String, DependabotMerge.Hold)])
    func holdsEverythingElse(response: String, hold: DependabotMerge.Hold) async throws {
        let commands = Locked<[[String]]>([])
        #expect(try await Self.cli(response, commands: commands).mergeDependabotPull(Self.pull, in: Self.repo) == .held(hold))
        #expect(commands.value.map(\.first) == ["api"])
    }

    @Test func reportsWhatGHRefuses() async {
        let refused = GitHubCLI.CLIError.commandFailed("GraphQL: Must have admin rights to Repository. (mergePullRequest)")
        let cli = Self.cli(Self.response(), commands: Locked([]), merge: refused)
        await #expect(throws: refused) { try await cli.mergeDependabotPull(Self.pull, in: Self.repo) }
        await #expect(throws: GitHubCLI.CLIError.notInstalled) {
            try await GitHubCLI(executable: nil).mergeDependabotPull(Self.pull, in: Self.repo)
        }
    }

    @Test func neverMergesOnAnUnreadableAnswer() async {
        let commands = Locked<[[String]]>([])
        let cli = Self.cli(#"{"data":{"repository":null}}"#, commands: commands)
        await #expect(throws: (any Error).self) { try await cli.mergeDependabotPull(Self.pull, in: Self.repo) }
        #expect(commands.value.count == 1)
    }
}

struct MergeSettingTests {
    static let alpha = RepoRef(owner: "octocat", name: "alpha")
    static let beta = RepoRef(owner: "octocat", name: "beta")

    private func merges(_ list: RepoList) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: list.items.map { ($0.ref.name, list.mergesDependabot($0)) })
    }

    @Test func isOffInSavedLists() throws {
        let group = "6F1C1B7E-6A53-4C1B-9C55-0D3C8B1D2A11"
        let json = """
        {"items":[{"ref":{"owner":"octocat","name":"alpha"},"rerunsUnacquired":true,"group":"\(group)"}],
         "groups":[{"id":"\(group)","name":"Tools","rerunsUnacquired":true}]}
        """
        #expect(merges(try JSONDecoder().decode(RepoList.self, from: Data(json.utf8))) == ["alpha": false])
    }

    @Test func followsTheGroupAndStaysApartFromReruns() throws {
        var list = RepoList([TrackedRepo(ref: Self.alpha), TrackedRepo(ref: Self.beta)])
        let group = list.addGroup(named: "Tools", members: [Self.alpha.key, Self.beta.key])
        list.setMergesDependabot(group: group, true)
        list.setMergesDependabot([Self.beta.key], false)
        #expect(merges(list) == ["alpha": true, "beta": false])
        #expect(list.items.allSatisfy { !list.rerunsUnacquired($0) })
        #expect(try JSONDecoder().decode(RepoList.self, from: JSONEncoder().encode(list)) == list)
    }
}

struct GitHubCLITests {
    @Test func tokenFailuresMeanSignedOut() async {
        let failing = GitHubCLI(executable: URL(fileURLWithPath: "/mock/gh")) { _, _ in
            throw GitHubCLI.CLIError.commandFailed("no oauth token found")
        }
        await #expect(throws: GitHubCLI.CLIError.notSignedIn("no oauth token found")) { try await failing.token() }
        let empty = GitHubCLI(executable: URL(fileURLWithPath: "/mock/gh")) { _, _ in "" }
        await #expect(throws: GitHubCLI.CLIError.notSignedIn("")) { try await empty.token() }
    }

    @Test func runsTheToolAndReportsItsError() async throws {
        let cli = GitHubCLI(executable: URL(fileURLWithPath: "/bin/sh"))
        #expect(try await cli.run(["-c", "echo ' done '"]) == "done")
        await #expect(throws: GitHubCLI.CLIError.commandFailed("refused")) { try await cli.run(["-c", "echo refused >&2; exit 1"]) }
        await #expect(throws: GitHubCLI.CLIError.commandFailed("gh exited with status 3")) { try await cli.run(["-c", "exit 3"]) }
    }
}
