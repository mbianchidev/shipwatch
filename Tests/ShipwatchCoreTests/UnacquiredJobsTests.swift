import Foundation
import Testing
@testable import ShipwatchCore

struct UnacquiredJobsTests {
    static let repo = RepoRef(owner: "octocat", name: "api-server")
    static let unacquired = """
    [{"annotation_level":"failure","message":"The job was not acquired by Runner of type hosted even after multiple attempts"},
     {"annotation_level":"notice","message":"Jobs targeting macOS arm64 runners may experience longer queue times."}]
    """
    static let jobs = """
    {"total_count":2,"jobs":[
     {"id":11,"status":"completed","conclusion":"success","labels":["ubuntu-latest"],"runner_id":7,"runner_name":"Runner 7","steps":[{"name":"Test"}]},
     {"id":12,"status":"completed","conclusion":"cancelled","labels":["macos-15"],"runner_id":0,"runner_name":"","steps":[]}]}
    """

    static func run(
        _ id: Int, conclusion: String? = "failure", status: String = "completed", branch: String = "main",
        created: String = "2026-11-14T15:00:00Z", attempt: Int = 1
    ) -> WorkflowRun {
        var run = Fixtures.run(id, workflow: 1, status: status, conclusion: conclusion, branch: branch, created: created)
        run.runAttempt = attempt
        return run
    }

    static func runsJSON(updated: String = "2026-11-14T15:20:00Z", attempt: Int = 1) -> String {
        """
        {"workflow_runs":[{"id":50,"name":"CI","workflow_id":1,"run_number":50,"run_attempt":\(attempt),"status":"completed",
         "conclusion":"cancelled","head_branch":"feature","event":"push","html_url":"https://github.com/octocat/api-server/actions/runs/50",
         "created_at":"2026-11-14T15:00:00Z","updated_at":"\(updated)"}]}
        """
    }

    static func client(_ transport: MockTransport) -> GitHubClient {
        GitHubClient(transport: transport, now: { Fixtures.now }, token: { "test-token" })
    }

    /// `annotations` and `rerun` answer the job's annotations and the rerun request.
    static func transport(
        runs: Locked<String> = Locked(runsJSON()), annotations: MockTransport.Reply = .json(unacquired),
        rerun: MockTransport.Reply = .json("{}", status: 201)
    ) -> MockTransport {
        MockTransport { request in
            switch request.url!.path {
            case "/repos/octocat/api-server/actions/runs": .json(runs.value)
            case "/repos/octocat/api-server/actions/runs/50/jobs": .json(jobs)
            case "/repos/octocat/api-server/check-runs/12/annotations": annotations
            case "/repos/octocat/api-server/actions/runs/50/rerun-failed-jobs": rerun
            default: .json("{}", status: 500)
            }
        }
    }

    static func posts(_ transport: MockTransport) -> [String] {
        transport.requests.filter { $0.httpMethod == "POST" }.map { $0.url!.path }
    }

    @Test func rerunsOncePerAttempt() async throws {
        let runs = Locked(Self.runsJSON())
        let transport = Self.transport(runs: runs)
        let client = Self.client(transport)
        #expect(try await client.rerunUnacquiredJobs(Self.repo) == 1)
        // GitHub may still list the old attempt.
        #expect(try await client.rerunUnacquiredJobs(Self.repo) == 0)
        #expect(Self.posts(transport) == ["/repos/octocat/api-server/actions/runs/50/rerun-failed-jobs"])

        runs.value = Self.runsJSON(updated: "2026-11-14T15:38:00Z", attempt: 2)
        #expect(try await client.rerunUnacquiredJobs(Self.repo) == 1)
        #expect(Self.posts(transport).count == 2)
    }

    @Test func leavesCancelledRunsWithoutTheAnnotationAlone() async throws {
        let transport = Self.transport(annotations: .json(#"[{"message":"The operation was canceled."}]"#))
        let client = Self.client(transport)
        #expect(try await client.rerunUnacquiredJobs(Self.repo) == 0)
        let requests = transport.requests.count
        #expect(try await client.rerunUnacquiredJobs(Self.repo) == 0)
        #expect(transport.requests.count == requests + 1)
        #expect(Self.posts(transport).isEmpty)
    }

    @Test func refusedRerunsAreReportedAndTriedAgain() async throws {
        let transport = Self.transport(rerun: .json(#"{"message":"Resource not accessible by integration"}"#, status: 403))
        let client = Self.client(transport)
        for _ in 0..<2 {
            await #expect(throws: GitHubError.http(status: 403, message: "Resource not accessible by integration")) {
                try await client.rerunUnacquiredJobs(Self.repo)
            }
        }
        #expect(Self.posts(transport).count == 2)
    }

    @Test(arguments: [
        run(1, conclusion: "success"),
        run(1, conclusion: "timed_out"),
        run(1, conclusion: nil, status: "in_progress"),
        run(1, attempt: UnacquiredJobs.maxAttempts),
        run(1, created: "2026-11-13T15:39:00Z"),
    ])
    func skipsRunsNotWorthARerun(_ run: WorkflowRun) {
        #expect(UnacquiredJobs.candidates([run], now: Fixtures.now).isEmpty)
    }

    @Test func skipsSupersededRuns() {
        let runs = [
            Self.run(1, created: "2026-11-14T14:00:00Z"),
            Self.run(2, conclusion: nil, status: "in_progress", created: "2026-11-14T15:00:00Z"),
            Self.run(3, branch: "feature", created: "2026-11-14T14:00:00Z", attempt: UnacquiredJobs.maxAttempts - 1),
        ]
        #expect(UnacquiredJobs.candidates(runs, now: Fixtures.now).map(\.id) == [3])
    }

    @Test func suspectsNeverGotAHostedRunner() {
        let jobs = [
            WorkflowJob(id: 1, conclusion: "cancelled", labels: ["macos-15"], runnerId: 0, runnerName: "", steps: []),
            WorkflowJob(id: 2, conclusion: "cancelled", labels: ["self-hosted"], runnerId: 0),
            WorkflowJob(id: 3, conclusion: "failure", labels: ["ubuntu-latest"], runnerId: 4, runnerName: "Runner 4"),
            WorkflowJob(id: 4, conclusion: "skipped"),
        ]
        #expect(UnacquiredJobs.suspects(jobs).map(\.id) == [1])
    }
}

struct RerunSettingTests {
    static let alpha = RepoRef(owner: "octocat", name: "alpha")
    static let beta = RepoRef(owner: "octocat", name: "beta")

    private func reruns(_ list: RepoList) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: list.items.map { ($0.ref.name, list.rerunsUnacquired($0)) })
    }

    @Test func isOffByDefaultAlsoInSavedLists() throws {
        let group = "6F1C1B7E-6A53-4C1B-9C55-0D3C8B1D2A11"
        let json = """
        {"items":[{"ref":{"owner":"octocat","name":"alpha"},"hidden":false,"group":"\(group)"}],"groups":[{"id":"\(group)","name":"Tools"}]}
        """
        #expect(reruns(try JSONDecoder().decode(RepoList.self, from: Data(json.utf8))) == ["alpha": false])
    }

    @Test func repositoriesFollowTheirGroupUntilSetThemselves() throws {
        var list = RepoList([TrackedRepo(ref: Self.alpha), TrackedRepo(ref: Self.beta)])
        let group = list.addGroup(named: "Tools", members: [Self.alpha.key, Self.beta.key])
        list.setRerunsUnacquired(group: group, true)
        #expect(reruns(list) == ["alpha": true, "beta": true])

        list.setRerunsUnacquired([Self.beta.key], false)
        #expect(reruns(list) == ["alpha": true, "beta": false])
        #expect(try JSONDecoder().decode(RepoList.self, from: JSONEncoder().encode(list)) == list)

        list.setRerunsUnacquired(group: group, true)
        #expect(reruns(list) == ["alpha": true, "beta": true])

        list.removeGroup(group)
        #expect(reruns(list) == ["alpha": false, "beta": false])
    }

    @Test func ownChoiceSurvivesJoiningAGroup() {
        var list = RepoList([TrackedRepo(ref: Self.alpha), TrackedRepo(ref: Self.beta)])
        list.setRerunsUnacquired([Self.alpha.key], true)
        list.addGroup(named: "Tools", members: [Self.alpha.key, Self.beta.key])
        #expect(reruns(list) == ["alpha": true, "beta": false])
    }
}
