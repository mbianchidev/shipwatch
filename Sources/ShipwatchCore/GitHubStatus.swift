import Foundation

/// An open incident on GitHub's status page that affects Actions.
public struct GitHubIncident: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// `none`, `minor`, `major` or `critical`; nil when GitHub reports Actions as down without an incident.
    public var impact: String?
    /// `investigating`, `identified` or `monitoring`.
    public var status: String?
    public var startedAt: Date?
    public var url: URL

    public init(id: String, name: String, impact: String? = nil, status: String? = nil, startedAt: Date? = nil, url: URL) {
        self.id = id
        self.name = name
        self.impact = impact
        self.status = status
        self.startedAt = startedAt
        self.url = url
    }

    /// `Minor impact · Investigating · started 1 h ago`
    public func detail(now: Date = Date()) -> String {
        var parts: [String] = []
        if let impact, impact != "none" { parts.append("\(impact.capitalized) impact") }
        if let status { parts.append(status.capitalized) }
        if let startedAt { parts.append("started \(RelativeTime.updated(startedAt, now: now))") }
        return parts.joined(separator: " · ")
    }
}

/// Reads GitHub's public status page. It is hosted apart from the API, so it also answers while GitHub is down,
/// and needs no token: none is ever sent there.
public struct GitHubStatusClient: Sendable {
    public static let pageURL = URL(string: "https://www.githubstatus.com")!
    private static let summaryURL = pageURL.appending(path: "api/v2/summary.json")
    private static let actions = "Actions"

    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport) {
        self.transport = transport
    }

    /// Open incidents that affect Actions right now, empty when it works.
    public func actionsIncidents() async throws -> [GitHubIncident] {
        let (data, response) = try await transport.send(URLRequest(url: Self.summaryURL))
        guard response.statusCode == 200 else {
            throw GitHubError.http(status: response.statusCode, message: "The status page could not be read.")
        }
        let summary = try JSON.decode(Summary.self, from: data)
        guard let actions = summary.components.first(where: { $0.name == Self.actions }) else {
            throw GitHubError.invalidResponse("The status page doesn't list Actions.")
        }
        let incidents = summary.incidents.filter(\.affectsActions).map(\.incident)
        guard incidents.isEmpty, actions.isDown else { return incidents }
        let state = actions.status.replacingOccurrences(of: "_", with: " ")
        return [GitHubIncident(id: "actions", name: "Actions: \(state)", url: Self.pageURL)]
    }

    private struct Summary: Decodable {
        var components: [Component]
        var incidents: [Incident]
    }

    private struct Component: Decodable {
        var name: String
        var status: String

        var isDown: Bool { status != "operational" && status != "under_maintenance" }
    }

    private struct Incident: Decodable {
        var id: String
        var name: String
        var status: String
        var impact: String?
        var startedAt: String?
        var components: [Component]?

        /// GitHub often opens an incident before listing the services it affects; until then its title has to do.
        var affectsActions: Bool {
            guard !["resolved", "postmortem"].contains(status) else { return false }
            guard let components, !components.isEmpty else {
                return name.range(of: #"\bActions\b"#, options: .regularExpression) != nil
            }
            return components.contains { $0.name == GitHubStatusClient.actions && $0.isDown }
        }

        var incident: GitHubIncident {
            GitHubIncident(
                id: id, name: name, impact: impact, status: status,
                // The status page sends fractional seconds, which `.iso8601` decoding refuses.
                startedAt: startedAt.flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) },
                url: GitHubStatusClient.pageURL.appending(path: "incidents").appending(path: id)
            )
        }
    }
}

/// The last answer of the status page. Short failures keep it; after `maxAge` it says nothing about now anymore.
public struct IncidentWatch: Equatable, Sendable {
    public static let maxAge: TimeInterval = 30 * 60

    public private(set) var incidents: [GitHubIncident] = []
    public private(set) var checkedAt: Date?

    public init() {}

    public mutating func succeeded(_ incidents: [GitHubIncident], at date: Date = Date()) {
        self.incidents = incidents
        checkedAt = date
    }

    public mutating func failed(at date: Date = Date()) {
        if let checkedAt, date.timeIntervalSince(checkedAt) > Self.maxAge { incidents = [] }
    }
}
