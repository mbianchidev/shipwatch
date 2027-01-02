import Foundation

/// The Dependabot pull requests Shipwatch merged itself. GitHub shows them as merged by the user, so it can't tell.
public struct DependabotMergeLog: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public struct Entry: Codable, Equatable, Sendable {
        /// `RepoRef.key` at the time of the merge.
        public var repo: String
        public var number: Int
        public var mergedAt: Date

        public init(repo: RepoRef, number: Int, mergedAt: Date) {
            self.repo = repo.key
            self.number = number
            self.mergedAt = mergedAt
        }
    }

    public var version: Int
    public private(set) var entries: [Entry]

    public init(entries: [Entry] = []) {
        version = Self.currentVersion
        self.entries = entries
    }

    public var count: Int { entries.count }
    public var firstMergedAt: Date? { entries.map(\.mergedAt).min() }

    /// Merges in the repository, including those from before it was renamed or transferred.
    public func count(in repo: TrackedRepo) -> Int {
        let keys = Set(([repo.ref] + repo.formerRefs).map(\.key))
        return entries.count { keys.contains($0.repo) }
    }

    /// Ignores a pull request that is already listed: it can only be merged once.
    public mutating func add(_ entry: Entry) {
        guard !entries.contains(where: { $0.repo == entry.repo && $0.number == entry.number }) else { return }
        entries.append(entry)
    }
}

public enum DependabotMergeLogError: LocalizedError {
    case otherVersion

    public var errorDescription: String? {
        "The saved merges are from another version of Shipwatch."
    }
}

/// Keeps the merge log on disk, readable only by the user. Unlike the caches it can't be rebuilt, so a file that
/// can't be read is reported and never overwritten.
public struct DependabotMergeStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    private var file: SupportFile { SupportFile(url: url) }

    /// Empty when nothing was merged yet.
    public func load() throws -> DependabotMergeLog {
        if let log = try file.load(DependabotMergeLog.self, version: DependabotMergeLog.currentVersion) { return log }
        guard !FileManager.default.fileExists(atPath: url.path) else { throw DependabotMergeLogError.otherVersion }
        return DependabotMergeLog()
    }

    /// Adds to what is on disk and returns the whole log.
    public func record(_ entry: DependabotMergeLog.Entry) throws -> DependabotMergeLog {
        var log = try load()
        log.add(entry)
        try file.save(log)
        return log
    }
}
