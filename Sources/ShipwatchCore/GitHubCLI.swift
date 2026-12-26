import Foundation

/// Runs the GitHub CLI: reads its token (`gh auth token`) on demand, which Shipwatch never writes to disk, and merges
/// Dependabot pull requests where the user turned that on.
public struct GitHubCLI: Sendable {
    public enum CLIError: Error, LocalizedError, Equatable {
        case notInstalled
        case notSignedIn(String)
        case commandFailed(String)

        public var errorDescription: String? {
            switch self {
            case .notInstalled:
                "GitHub CLI (gh) not found. Install it with `brew install gh`."
            case .notSignedIn(let detail):
                "GitHub CLI isn't signed in. Run `gh auth login`.\(detail.isEmpty ? "" : " (\(detail))")"
            case .commandFailed(let message):
                message
            }
        }
    }

    /// Apps launched from Finder get a minimal PATH, so look in the usual install locations first.
    public static let candidatePaths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]

    private static let timeout: TimeInterval = 60

    /// Returns the trimmed output, or throws `CLIError.commandFailed` with gh's message.
    package typealias Runner = @Sendable (URL, [String]) throws -> String

    private let executable: URL?
    private let runner: Runner

    public init(executable: URL? = GitHubCLI.locate()) {
        self.init(executable: executable, runner: Self.run)
    }

    /// Lets previews and tests stand in for the real `gh` process.
    package init(executable: URL?, runner: @escaping Runner) {
        self.executable = executable
        self.runner = runner
    }

    public var path: String? { executable?.path }

    public static func locate(fileManager: FileManager = .default) -> URL? {
        let pathDirectories = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map { "\($0)/gh" }
        for path in candidatePaths + pathDirectories where fileManager.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    public func token() async throws -> String {
        let token: String
        do {
            token = try await run(["auth", "token", "--hostname", "github.com"])
        } catch CLIError.commandFailed(let detail) {
            throw CLIError.notSignedIn(detail)
        }
        guard !token.isEmpty else { throw CLIError.notSignedIn("") }
        return token
    }

    func run(_ arguments: [String]) async throws -> String {
        guard let executable else { throw CLIError.notInstalled }
        let runner = runner
        return try await Task.detached(priority: .utility) {
            try runner(executable, arguments)
        }.value
    }

    private static func run(_ executable: URL, _ arguments: [String]) throws -> String {
        var environment = ProcessInfo.processInfo.environment
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        environment["NO_COLOR"] = "1"
        let output: Subprocess.Output
        do {
            output = try Subprocess.run(
                executable, arguments, in: FileManager.default.temporaryDirectory, environment: environment, timeout: timeout
            )
        } catch Subprocess.Failure.launchFailed(let detail) {
            throw CLIError.commandFailed("Could not run gh: \(detail)")
        } catch Subprocess.Failure.timedOut(let seconds) {
            throw CLIError.commandFailed("gh did not finish within \(seconds) s")
        } catch Subprocess.Failure.unreadableOutput(let detail) {
            throw CLIError.commandFailed("Could not read gh output: \(detail)")
        }
        guard output.status == 0 else {
            let detail = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CLIError.commandFailed(detail.isEmpty ? "gh exited with status \(output.status)" : detail)
        }
        return output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
