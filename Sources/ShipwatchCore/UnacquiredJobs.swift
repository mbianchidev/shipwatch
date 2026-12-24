import Foundation

/// Finds workflow runs that ended because GitHub had no hosted runner for a job, so that job can be rerun.
public enum UnacquiredJobs {
    /// Part of the annotation GitHub leaves on the job. The job itself ends `cancelled` without a runner or a step,
    /// which is also how a job cancelled by a person or by fail-fast looks.
    static let message = "was not acquired by Runner of type hosted"
    /// Attempts of a run, by GitHub's own count, after which it is left alone.
    public static let maxAttempts = 5
    /// Runs that ended longer ago are left alone, so turning reruns on doesn't bring old runs back.
    static let maxAge: TimeInterval = 24 * 60 * 60
    /// Jobs of one run whose annotations are read at most.
    static let maxCheckedJobs = 10

    /// Recent unsuccessful runs with attempts left. Only the latest run of each workflow, branch and event counts: an
    /// older one was superseded.
    static func candidates(_ runs: [WorkflowRun], now: Date) -> [WorkflowRun] {
        struct Key: Hashable {
            var workflow: Int
            var branch: String?
            var event: String?
        }
        var seen = Set<Key>()
        return runs.sorted { $0.createdAt > $1.createdAt }
            .filter { seen.insert(Key(workflow: $0.workflowId, branch: $0.headBranch, event: $0.event)).inserted }
            .filter {
                $0.status == "completed" && ["failure", "cancelled"].contains($0.conclusion)
                    && ($0.runAttempt ?? 1) < maxAttempts && now.timeIntervalSince($0.updatedAt) < maxAge
            }
    }

    /// Jobs that ended without a GitHub-hosted runner, whose annotations say why.
    static func suspects(_ jobs: [WorkflowJob]) -> [WorkflowJob] {
        Array(jobs.filter {
            ["failure", "cancelled"].contains($0.conclusion) && $0.neverStarted
                && RunnerKind(labels: $0.labels ?? []) != .selfHosted
        }.prefix(maxCheckedJobs))
    }

    /// Whether GitHub's "Re-run failed jobs" would only rerun `unacquired` and jobs that depend on them.
    static func areTheOnlyFailures(_ unacquired: [WorkflowJob], among jobs: [WorkflowJob]) -> Bool {
        let passed: Set<String?> = ["success", "skipped", "neutral"]
        return jobs.filter { !passed.contains($0.conclusion) }.count == unacquired.count
    }
}
