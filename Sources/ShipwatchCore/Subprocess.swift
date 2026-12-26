import Foundation

/// Runs a command-line tool without a terminal and collects its output, for `ProcessGit` and `GitHubCLI`.
enum Subprocess {
    enum Failure: Error, Equatable {
        case launchFailed(String)
        case timedOut(seconds: Int)
        case unreadableOutput(String)
    }

    struct Output {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    static func run(
        _ executable: URL, _ arguments: [String], in directory: URL, environment: [String: String], timeout: TimeInterval
    ) throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        // Files, not pipes: no reader threads that a busy thread pool can starve, no buffer to fill, and the
        // output is complete once the tool exits even if a background child (ssh, a credential helper) keeps the
        // descriptors.
        let output = try CaptureFile()
        let errors = try CaptureFile()
        process.standardOutput = output.handle
        process.standardError = errors.handle

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            throw Failure.launchFailed(error.localizedDescription)
        }

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 3) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                finished.wait()
            }
            throw Failure.timedOut(seconds: Int(timeout))
        }
        return Output(status: process.terminationStatus, stdout: try output.contents(), stderr: try errors.contents())
    }
}

/// An already unlinked temporary file: the open handle keeps it alive and nothing is left behind.
private final class CaptureFile {
    let handle: FileHandle

    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shipwatch-output-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Subprocess.Failure.launchFailed("could not create a temporary file in \(url.deletingLastPathComponent().path)")
        }
        do {
            handle = try FileHandle(forUpdating: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw Subprocess.Failure.launchFailed("could not open a temporary file: \(error.localizedDescription)")
        }
        try? FileManager.default.removeItem(at: url)
    }

    func contents() throws -> String {
        do {
            try handle.seek(toOffset: 0)
            return String(decoding: try handle.readToEnd() ?? Data(), as: UTF8.self)
        } catch {
            throw Subprocess.Failure.unreadableOutput(error.localizedDescription)
        }
    }

    deinit {
        try? handle.close()
    }
}
