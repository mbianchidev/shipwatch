import Foundation

/// Decides whether an open Dependabot pull request may be merged with administrator privileges. Those skip required
/// checks and reviews, so everything GitHub would have enforced for a green pull request is checked here instead.
public enum DependabotMerge {
    public enum Outcome: Equatable, Sendable {
        case merged
        case held(Hold)
    }

    /// Why a pull request is left alone. It is looked at again after the next refresh.
    public enum Hold: Equatable, Sendable, CustomStringConvertible {
        case notOpen
        case draft
        case notDependabot
        case foreignCommits
        case headMoved
        case checksNotGreen
        case missingRequiredChecks([String])
        case changesRequested
        case notMergeable(String)

        public var description: String {
            switch self {
            case .notOpen: "it is no longer open"
            case .draft: "it is a draft"
            case .notDependabot: "Dependabot didn't open it"
            case .foreignCommits: "it has commits that aren't Dependabot's own, signed by GitHub"
            case .headMoved: "its head commit changed since the last refresh"
            case .checksNotGreen: "not every check on its head commit passed"
            case .missingRequiredChecks(let names): "required checks haven't reported: \(names.joined(separator: ", "))"
            case .changesRequested: "a reviewer requested changes"
            case .notMergeable(let state): "GitHub reports it as \(state.lowercased())"
            }
        }
    }

    enum MergeMethod: String, Decodable {
        case merge = "MERGE"
        case squash = "SQUASH"
        case rebase = "REBASE"

        var flag: String { "--\(rawValue.lowercased())" }
    }

    static let commitLimit = 100

    static let query = """
    query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) {
        viewerDefaultMergeMethod
        pullRequest(number: $number) {
          state isDraft mergeable reviewDecision headRefOid
          author { __typename login }
          baseRef {
            branchProtectionRule { requiredStatusCheckContexts }
            rules(first: 100) { nodes { parameters { ... on RequiredStatusChecksParameters { requiredStatusChecks { context } } } } }
          }
          commits(first: \(commitLimit)) {
            totalCount
            nodes { commit { authors(first: 5) { totalCount nodes { user { login } } } signature { isValid wasSignedByGitHub } } }
          }
          head: commits(last: 1) {
            nodes { commit { oid statusCheckRollup {
              state contexts(first: 100) { nodes { ... on CheckRun { name } ... on StatusContext { context } } }
            } } }
          }
        }
      }
    }
    """

    static func parse(_ output: String) throws -> (pull: PullRequest, method: MergeMethod) {
        let repository = try JSON.decode(Response.self, from: Data(output.utf8), snakeCase: false).data.repository
        return (repository.pullRequest, repository.viewerDefaultMergeMethod)
    }

    /// `nil` when the pull request may be merged at `headSha`, the commit whose workflow runs Shipwatch saw pass.
    static func hold(_ pull: PullRequest, headSha: String) -> Hold? {
        guard pull.state == "OPEN" else { return .notOpen }
        guard !pull.isDraft else { return .draft }
        guard pull.author?.typename == "Bot", pull.author?.login == "dependabot" else { return .notDependabot }
        guard let head = pull.head.nodes.last?.commit, pull.headRefOid == headSha, head.oid == headSha else { return .headMoved }
        guard pull.commits.totalCount == pull.commits.nodes.count, pull.commits.nodes.allSatisfy(\.commit.isDependabots) else {
            return .foreignCommits
        }
        // The rollup also covers checks and statuses from outside Actions, which the workflow runs don't.
        guard let rollup = head.statusCheckRollup, rollup.state == "SUCCESS" else { return .checksNotGreen }
        let reported = Set(rollup.contexts.nodes.compactMap { $0.name ?? $0.context })
        let missing = pull.requiredChecks.subtracting(reported)
        guard missing.isEmpty else { return .missingRequiredChecks(missing.sorted()) }
        guard pull.reviewDecision != "CHANGES_REQUESTED" else { return .changesRequested }
        guard pull.mergeable == "MERGEABLE" else { return .notMergeable(pull.mergeable) }
        return nil
    }

    struct Response: Decodable {
        struct Body: Decodable { var repository: Repository }
        struct Repository: Decodable {
            var viewerDefaultMergeMethod: MergeMethod
            var pullRequest: PullRequest
        }

        var data: Body
    }

    struct PullRequest: Decodable {
        struct Author: Decodable {
            var typename: String
            var login: String

            enum CodingKeys: String, CodingKey { case typename = "__typename", login }
        }

        struct Base: Decodable {
            struct Protection: Decodable { var requiredStatusCheckContexts: [String]? }
            struct Rules: Decodable { var nodes: [Rule] }
            struct Rule: Decodable { var parameters: Parameters? }
            /// Empty for rules of other types.
            struct Parameters: Decodable { var requiredStatusChecks: [Check]? }
            struct Check: Decodable { var context: String }

            var branchProtectionRule: Protection?
            var rules: Rules?
        }

        struct Commits: Decodable {
            struct Node: Decodable { var commit: Commit }

            var totalCount: Int
            var nodes: [Node]
        }

        struct Commit: Decodable {
            struct Authors: Decodable {
                struct Author: Decodable { var user: User? }
                struct User: Decodable { var login: String }

                var totalCount: Int
                var nodes: [Author]
            }

            struct Signature: Decodable {
                var isValid: Bool
                var wasSignedByGitHub: Bool
            }

            var authors: Authors
            var signature: Signature?

            /// Anyone can write Dependabot's name into a commit, but not get it signed by GitHub.
            var isDependabots: Bool {
                authors.totalCount == 1 && authors.nodes.first?.user?.login == "dependabot[bot]"
                    && signature?.isValid == true && signature?.wasSignedByGitHub == true
            }
        }

        struct Head: Decodable {
            struct Node: Decodable { var commit: Commit }
            struct Commit: Decodable {
                var oid: String
                var statusCheckRollup: Rollup?
            }
            struct Rollup: Decodable {
                var state: String
                var contexts: Contexts
            }
            struct Contexts: Decodable { var nodes: [Context] }
            /// A check run has a name, a commit status a context.
            struct Context: Decodable {
                var name: String?
                var context: String?
            }

            var nodes: [Node]
        }

        var state: String
        var isDraft: Bool
        var mergeable: String
        var reviewDecision: String?
        var headRefOid: String
        var author: Author?
        var baseRef: Base?
        var commits: Commits
        var head: Head

        /// From classic branch protection and from rulesets.
        var requiredChecks: Set<String> {
            let rules = baseRef?.rules?.nodes.flatMap { $0.parameters?.requiredStatusChecks ?? [] }.map(\.context) ?? []
            return Set(rules + (baseRef?.branchProtectionRule?.requiredStatusCheckContexts ?? []))
        }
    }
}

extension GitHubCLI {
    /// Merges an open Dependabot pull request with `gh pr merge --admin`, after checking right before that it is still
    /// Dependabot's own and entirely green. Uses the repository's default merge method. Call it only for repositories
    /// the user turned merging on for. Needs `gh` signed in to an account that can bypass the branch's rules.
    public func mergeDependabotPull(_ pull: DependabotPullRequest, in ref: RepoRef) async throws -> DependabotMerge.Outcome {
        let output = try await run([
            "api", "graphql", "--hostname", "github.com", "-f", "query=\(DependabotMerge.query)",
            "-f", "owner=\(ref.owner)", "-f", "name=\(ref.name)", "-F", "number=\(pull.number)",
        ])
        let (current, method) = try DependabotMerge.parse(output)
        if let hold = DependabotMerge.hold(current, headSha: pull.headSha) { return .held(hold) }
        // GitHub refuses the merge if the head moves after the check.
        _ = try await run([
            "pr", "merge", String(pull.number), "--repo", "github.com/\(ref.fullName)", "--admin", method.flag,
            "--match-head-commit", pull.headSha,
        ])
        return .merged
    }
}
