import Foundation
import Testing
@testable import ShipwatchCore

@Suite struct GitHubStatusTests {
    private func component(_ name: String, _ status: String) -> String {
        #"{"id":"\#(name.lowercased())","name":"\#(name)","status":"\#(status)"}"#
    }

    private func incident(
        _ id: String, _ name: String, status: String = "investigating", impact: String = "minor", components: [String]
    ) -> String {
        """
        {"id":"\(id)","name":"\(name)","status":"\(status)","impact":"\(impact)",
         "started_at":"2026-11-14T15:05:27.803Z","components":[\(components.joined(separator: ","))]}
        """
    }

    private func summary(actions: String, incidents: [String] = []) -> String {
        """
        {"page":{"id":"p"},"status":{"indicator":"minor"},
         "components":[\(component("Webhooks", "operational")),\(component("Actions", actions))],
         "incidents":[\(incidents.joined(separator: ","))],"scheduled_maintenances":[]}
        """
    }

    private func incidents(_ body: String) async throws -> [GitHubIncident] {
        try await GitHubStatusClient(transport: MockTransport { _ in .json(body) }).actionsIncidents()
    }

    @Test func reportsAnOpenIncidentThatDegradesActions() async throws {
        let found = try await incidents(summary(actions: "degraded_performance", incidents: [
            incident("abc123", "Run start delays", components: [component("Actions", "degraded_performance")]),
        ]))
        #expect(found.map(\.name) == ["Run start delays"])
        #expect(found.first?.url.absoluteString == "https://www.githubstatus.com/incidents/abc123")
        #expect(found.first?.detail(now: Fixtures.date("2026-11-14T16:05:28Z")).hasPrefix("Minor impact · Investigating · started ") == true)
        let startedAt = try #require(found.first?.startedAt)
        #expect(abs(startedAt.timeIntervalSince(Fixtures.date("2026-11-14T15:05:27Z"))) < 1)
    }

    @Test func ignoresIncidentsOfOtherServices() async throws {
        let found = try await incidents(summary(actions: "operational", incidents: [
            incident("a", "Incident with Webhooks", impact: "critical", components: [component("Webhooks", "major_outage")]),
        ]))
        #expect(found.isEmpty)
    }

    @Test func clearsOnceActionsRecoveredWhileTheIncidentGoesOn() async throws {
        let found = try await incidents(summary(actions: "operational", incidents: [
            incident("a", "Incident with Webhooks and Actions", components: [
                component("Webhooks", "major_outage"), component("Actions", "operational"),
            ]),
        ]))
        #expect(found.isEmpty)
    }

    @Test func readsTheTitleWhenAnIncidentListsNoServices() async throws {
        let found = try await incidents(summary(actions: "operational", incidents: [
            incident("a", "Disruption with GitHub Actions", impact: "none", components: []),
            incident("b", "Incident with GitHub services", components: []),
            incident("c", "Delayed user interactions", components: []),
        ]))
        #expect(found.map(\.id) == ["a"])
    }

    @Test func leavesOutResolvedIncidents() async throws {
        let found = try await incidents(summary(actions: "operational", incidents: [
            incident("a", "Incident with Actions", status: "resolved", components: []),
        ]))
        #expect(found.isEmpty)
    }

    @Test func reportsADegradedServiceWithoutAnIncident() async throws {
        let found = try await incidents(summary(actions: "major_outage"))
        #expect(found.map(\.name) == ["Actions: major outage"])
        #expect(found.first?.url.absoluteString == "https://www.githubstatus.com")
    }

    @Test func plannedMaintenanceIsNoOutage() async throws {
        #expect(try await incidents(summary(actions: "under_maintenance")).isEmpty)
    }

    @Test func neverSendsTheTokenToTheStatusPage() async throws {
        let body = summary(actions: "operational")
        let transport = MockTransport { _ in .json(body) }
        _ = try await GitHubStatusClient(transport: transport).actionsIncidents()
        let request = try #require(transport.requests.first)
        #expect(request.url?.host() == "www.githubstatus.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aFailedCheckIsAnErrorNotAnAllClear() async {
        let down = GitHubStatusClient(transport: MockTransport { _ in .json("{}", status: 503) })
        await #expect(throws: GitHubError.self) { try await down.actionsIncidents() }
        let changed = GitHubStatusClient(transport: MockTransport { _ in .json(#"{"components":[],"incidents":[]}"#) })
        await #expect(throws: GitHubError.self) { try await changed.actionsIncidents() }
    }

    @Test func keepsTheLastAnswerThroughShortFailuresOnly() {
        let outage = GitHubIncident(id: "a", name: "Incident with Actions", url: GitHubStatusClient.pageURL)
        var watch = IncidentWatch()
        watch.succeeded([outage], at: Fixtures.now)
        watch.failed(at: Fixtures.now.addingTimeInterval(10 * 60))
        #expect(watch.incidents == [outage])
        watch.failed(at: Fixtures.now.addingTimeInterval(31 * 60))
        #expect(watch.incidents.isEmpty)
    }
}
