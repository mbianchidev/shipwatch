// Renders the README screenshots from mocked data, fully offline, plus the app icon and installer background for packaging.
import AppKit
import ShipwatchCore
import ShipwatchUI
import SwiftUI

/// Answers `/user` for the mocked `gh` sign-in check and refuses everything else.
struct OfflineTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, url.path == "/user" else {
            throw GitHubError.network("Snapshots run offline.")
        }
        let body = Data(#"{"login":"octocat","name":"Mona Octocat"}"#.utf8)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        return (body, response)
    }
}

/// Looks installed so the Workspace tab renders normally, but never touches a real clone.
struct OfflineGit: GitRunning {
    func run(_ arguments: [String], in directory: URL, environment: [String: String], timeout: TimeInterval) throws -> GitOutput {
        throw GitError.notInstalled
    }
}

enum SnapshotError: Error, CustomStringConvertible {
    case render(String)
    var description: String {
        switch self {
        case .render(let name): "Could not render \(name)"
        }
    }
}

let now = Date()
func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
let minute: TimeInterval = 60, hour: TimeInterval = 3600, day: TimeInterval = 86400

func ref(_ fullName: String) -> RepoRef { RepoRef(parsing: fullName)! }

func run(
    _ id: Int, _ name: String, number: Int, status: String, conclusion: String? = nil,
    branch: String = "main", event: String = "push", startedAgo: TimeInterval, repo: RepoRef
) -> WorkflowRun {
    WorkflowRun(
        id: id, name: name, workflowId: id / 10, runNumber: number, status: status, conclusion: conclusion,
        headBranch: branch, event: event, htmlUrl: URL(string: "https://github.com/\(repo)/actions/runs/\(id)")!,
        createdAt: ago(startedAgo), updatedAt: ago(max(startedAgo - 3 * minute, 0)),
        runStartedAt: status == "queued" ? nil : ago(startedAgo)
    )
}

func release(_ tag: String, _ repo: RepoRef, daysAgo: Double, pre: Bool = false) -> Release {
    Release(tagName: tag, url: URL(string: "https://github.com/\(repo)/releases/tag/\(tag)")!, publishedAt: ago(daysAgo * day), isPrerelease: pre)
}

/// Open Dependabot pull requests, numbered from 100, whose head commits' runs read as `checks`.
func dependabotPulls(_ repo: RepoRef, _ checks: [CIState]) -> [DependabotPullRequest] {
    checks.enumerated().map { index, state in
        DependabotPullRequest(
            number: 100 + index, url: URL(string: "https://github.com/\(repo)/pull/\(100 + index)")!,
            headSha: String(format: "%040x", index + 1), checks: state
        )
    }
}

func mockStatuses() -> [RepoStatus] {
    let api = ref("octocat/api-server")
    let apiCI = run(4820, "CI", number: 482, status: "in_progress", startedAgo: 134, repo: api)
    let codeQL = run(3011, "CodeQL", number: 301, status: "queued", branch: "dependabot/npm_and_yarn/express-4.21.2", event: "pull_request", startedAgo: 20, repo: api)
    let website = ref("octocat/website")
    let cli = ref("octocat/cli-tool")
    let dotfiles = ref("octocat/dotfiles")
    let infra = ref("acme-org/infra")
    var terraformPlan = run(6400, "Terraform plan", number: 640, status: "completed", conclusion: "failure", startedAgo: 26 * hour, repo: infra)
    terraformPlan.jobsNeverStarted = true
    let noAlerts = SecurityAlerts(dependabot: 0, codeScanning: 0, secretScanning: 0)
    return [
        RepoStatus(
            ref: api, isPrivate: true, defaultBranch: "main", latestRelease: release("v2.4.1", api, daysAgo: 3),
            openIssues: 4, openPullRequests: 11, dependabotPullRequests: 5,
            dependabotPulls: dependabotPulls(api, [.failing, .queued, .passing, .passing, .passing]), pushedAt: ago(12 * minute),
            ci: CISummary(state: .running, running: [apiCI], queued: [codeQL], latestOnDefault: [
                apiCI,
                run(3010, "CodeQL", number: 300, status: "completed", conclusion: "success", startedAgo: 5 * hour, repo: api),
                run(5710, "Release", number: 57, status: "completed", conclusion: "success", event: "release", startedAgo: 3 * day + hour, repo: api),
            ]),
            securityAlerts: SecurityAlerts(dependabot: 3, codeScanning: 1, secretScanning: 0)
        ),
        RepoStatus(
            ref: website, defaultBranch: "main", latestRelease: release("v1.8.0", website, daysAgo: 14),
            openIssues: 2, openPullRequests: 3, dependabotPullRequests: 2,
            dependabotPulls: dependabotPulls(website, [.passing, .passing]), pushedAt: ago(2 * day),
            ci: CISummary(state: .passing, latestOnDefault: [
                run(1200, "Deploy", number: 120, status: "completed", conclusion: "success", startedAgo: 2 * day, repo: website),
            ]),
            securityAlerts: SecurityAlerts(dependabot: 0, codeScanning: 0, secretScanning: 0)
        ),
        RepoStatus(
            ref: cli, defaultBranch: "main", latestRelease: release("v0.9.3-beta.2", cli, daysAgo: 1, pre: true),
            openIssues: 12, openPullRequests: 1, pushedAt: ago(5 * hour),
            ci: CISummary(state: .failing, running: [], latestOnDefault: [
                run(9050, "Test", number: 905, status: "completed", conclusion: "failure", startedAgo: 5 * hour, repo: cli),
            ]),
            securityAlerts: SecurityAlerts(dependabot: 0, codeScanning: nil, secretScanning: 0)
        ),
        RepoStatus(
            ref: infra, isPrivate: true, defaultBranch: "main", openIssues: 7, openPullRequests: 4,
            dependabotPullRequests: 1, dependabotPulls: dependabotPulls(infra, [.running]), pushedAt: ago(26 * hour),
            ci: CISummary(state: .notStarted, running: [], latestOnDefault: [terraformPlan]),
            securityAlerts: SecurityAlerts(dependabot: 1, codeScanning: nil, secretScanning: nil),
            onlyMine: "octocat"
        ),
        RepoStatus(
            ref: dotfiles, defaultBranch: "main", pushedAt: ago(41 * day),
            ci: CISummary(state: .queued, queued: [
                run(2210, "Lint", number: 221, status: "queued", startedAgo: 45, repo: dotfiles),
            ], latestOnDefault: [
                run(2200, "Lint", number: 220, status: "completed", conclusion: "success", startedAgo: 41 * day, repo: dotfiles),
            ]),
            securityAlerts: noAlerts
        ),
        RepoStatus(ref: ref("octocat/old-blog"), isArchived: true, defaultBranch: "main", latestRelease: release("v1.0.0", ref("octocat/old-blog"), daysAgo: 700), pushedAt: ago(620 * day), ci: .empty, securityAlerts: noAlerts),
        RepoStatus(ref: ref("octocat/experiments"), defaultBranch: "main", openIssues: 1, pushedAt: ago(9 * day), ci: .empty, securityAlerts: noAlerts),
        RepoStatus(ref: ref("acme-org/legacy-api"), problem: .noAccess),
    ]
}

@MainActor
func makeModel(defaults: UserDefaults, signedIn: Bool) -> AppModel {
    let prefs = Preferences(defaults: defaults)
    let hidden: Set = ["octocat/old-blog", "octocat/experiments"]
    let statuses = mockStatuses()
    var repos = RepoList(statuses.map { TrackedRepo(ref: $0.ref, hidden: hidden.contains($0.ref.fullName)) })
    repos.addGroup(named: "Tools", members: ["octocat/cli-tool", "octocat/dotfiles", "octocat/experiments"])
    if let tools = repos.groups.first?.id { repos.set(.reruns, group: tools, true) }
    repos.set(.reruns, ["octocat/dotfiles"], false)
    repos.set(.reruns, ["octocat/api-server"], true)
    repos.set(.merges, ["octocat/api-server", "octocat/website"], true)
    repos.set(.prunes, ["octocat/api-server", "octocat/website", "octocat/cli-tool"], true)
    prefs.repos = repos
    prefs.cliFallback = true
    prefs.showSecurityAlerts = true
    prefs.releaseNotifications = ["octocat/api-server", "octocat/website"]
    prefs.onlyMineRepos = ["acme-org/infra"]
    prefs.reviewRequests = .all

    let cli = GitHubCLI(executable: URL(fileURLWithPath: "/opt/homebrew/bin/gh")) { _, _ in "gho_snapshot_mock" }
    let model = AppModel(
        prefs: prefs,
        bundled: AppConfig(clientID: "Iv23liSNAPSHOTMOCK00", appSlug: "shipwatch"),
        store: MemoryTokenStore(),
        cli: cli,
        transport: OfflineTransport(),
        git: OfflineGit(),
        statusCache: nil,
        mergeStore: nil,
        lineCountCache: nil,
        notifier: ReleaseNotifier(previewing: signedIn ? .allowed : .notDetermined)
    )
    model.loginItemAvailable = true
    model.launchAtLogin = true
    model.cliStatus = .signedIn("octocat")
    guard signedIn else { return model }

    model.authMethod = .githubApp
    model.user = GitHubUser(login: "octocat", name: "Mona Octocat")
    model.installations = [
        AppInstallation(id: 1, appSlug: "shipwatch", account: "octocat", repositorySelection: "selected", permissions: [
            "actions": "read", "contents": "read", "issues": "read", "metadata": "read", "pull_requests": "read",
            "vulnerability_alerts": "read", "security_events": "read", "secret_scanning_alerts": "read",
        ]),
        AppInstallation(id: 2, appSlug: "shipwatch", account: "acme-org", repositorySelection: "all", permissions: [
            "actions": "read", "contents": "read", "issues": "read", "metadata": "read", "pull_requests": "read",
            "vulnerability_alerts": "read", "security_events": "read", "secret_scanning_alerts": "read",
        ]),
    ]
    model.installationRepoCounts = [1: 6, 2: 14]
    model.mergeLog = DependabotMergeLog(entries: (1...14).map {
        .init(repo: ref($0 % 3 == 0 ? "octocat/website" : "octocat/api-server"), number: 100 + $0, mergedAt: ago(Double(15 - $0) * day))
    })
    model.statuses = Dictionary(uniqueKeysWithValues: statuses.map { ($0.ref.key, $0) })
    model.statuses["octocat/website"]?.reviewRequests = 1
    model.statuses["octocat/cli-tool"]?.reviewRequests = 2
    model.expanded = ["octocat/api-server"]
    // Weekly counts run on the first refresh of a week, usually Monday morning.
    let weekStart = LineCountReport.calendar.dateInterval(of: .weekOfYear, for: now)!.start
    model.workspace.lineCounts.reports["octocat/api-server"] = LineCountReport(
        latest: LineCount(
            date: weekStart.addingTimeInterval(9 * hour), branch: "main", commit: "4f9c2e17b3a85d06c1e2f4a7b9d0c3e5f6a7b8c9",
            counts: LineCounts(code: 48_210, tests: 12_904, markdown: 3_120)
        ),
        previous: LineCount(
            date: weekStart.addingTimeInterval(9 * hour - 7 * day), branch: "main", commit: "0b7d3e5a9c1f2468ace0bd13579f2468ace0bd13",
            counts: LineCounts(code: 47_386, tests: 12_511, markdown: 3_052)
        )
    )
    model.lastUpdated = ago(40)
    model.lastRefreshDuration = 7
    model.nextRefresh = now.addingTimeInterval(20)
    return model
}

/// Lists only running repositories, with the jobs per account above them: one account at its macOS limit.
@MainActor
func configureJobs(_ model: AppModel) {
    let infra = ref("acme-org/infra")
    let deploy = run(7120, "Deploy", number: 712, status: "in_progress", startedAgo: 6 * minute, repo: infra)
    model.statuses["acme-org/infra"]?.ci = CISummary(state: .running, running: [deploy], latestOnDefault: [deploy])
    model.statuses["octocat/api-server"]?.ci?.activeJobs = ActiveJobs(tallies: [
        .macOS: JobTally(running: 5, queued: 2), .linux: JobTally(running: 2, queued: 1),
    ])
    model.statuses["octocat/dotfiles"]?.ci?.activeJobs = ActiveJobs(tallies: [.linux: JobTally(queued: 1)])
    model.statuses["acme-org/infra"]?.ci?.activeJobs = ActiveJobs(tallies: [
        .macOS: JobTally(running: 1), .linux: JobTally(running: 4), .windows: JobTally(running: 1),
        .selfHosted: JobTally(running: 2),
    ])
    model.expanded = []
    model.filter = .ci(.running)
}

/// Fills the Workspace tab with clones under `~/Developer` in every sync state.
@MainActor
func configureWorkspace(_ model: AppModel) {
    let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Developer", isDirectory: true)
    let prefs = model.prefs
    prefs.workspacePath = root.path
    prefs.excludedFolders = [root.appendingPathComponent("archive").path, root.appendingPathComponent("forks").path]
    prefs.syncClones = true
    prefs.cloneSyncOptOut = ["octocat/dotfiles"]
    prefs.ignoredRepos = ["octocat/hello-world", "acme-org/sandbox"]

    func clone(_ relative: String, _ repo: String, on branch: String = "main") -> LocalClone {
        LocalClone(path: root.appendingPathComponent(relative, isDirectory: true), ref: ref(repo), remote: "origin", headBranch: branch)
    }
    let clones = [
        clone("acme/infra", "acme-org/infra"),
        clone("api-server", "octocat/api-server"),
        clone("cli-tool", "octocat/cli-tool"),
        clone("dotfiles", "octocat/dotfiles"),
        clone("scratch/infra", "acme-org/infra"),
        clone("web/website", "octocat/website", on: "feat/nav"),
    ]
    let workspace = model.workspace
    workspace.scan = WorkspaceScan(clones: clones, untracked: [
        clone("acme/handbook", "acme-org/handbook"),
        clone("playground", "octocat/playground"),
        clone("Spoon-Knife", "octocat/Spoon-Knife"),
        clone("scratch/hello-world", "octocat/hello-world"),
    ])
    workspace.scannedAt = ago(40)
    let head = String(repeating: "a", count: 40)
    func result(_ outcome: CloneSyncOutcome, fastForward: FastForward? = nil) -> CloneSyncResult {
        CloneSyncResult(outcome: outcome, branch: "main", remoteHead: head, date: ago(40), lastFastForward: fastForward)
    }
    workspace.results = [
        clones[0].path: result(.skipped(.diverged)),
        clones[1].path: result(.upToDate),
        clones[2].path: result(.skipped(.uncommittedChanges)),
        clones[4].path: result(.upToDate),
        clones[5].path: result(.upToDate, fastForward: FastForward(date: ago(3 * minute), commits: 4)),
    ]
    workspace.lastSync = WorkspaceSyncSummary(date: ago(40), updated: 1, skipped: 2)
}

/// A stand-in for the transparent title bar the real Settings window draws.
struct TitleBar: View {
    let title: String

    var body: some View {
        ZStack {
            HStack(spacing: 8) {
                ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(white: 0.38)], id: \.self) {
                    Circle().fill($0).frame(width: 12, height: 12)
                }
                Spacer()
            }
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
    }
}

struct SettingsWindowFrame<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            TitleBar(title: title)
            content
        }
        .background(Color(white: 0.17))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .environment(\.colorScheme, .dark)
    }
}

@MainActor
func spin(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

@MainActor
func render(_ view: some View, dark: Bool, name: String, into directory: URL) throws {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    // A fixed locale keeps numbers and dates in the screenshots the same on every Mac.
    let root = view
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.controlActiveState, .key)
        .environment(\.locale, Locale(identifier: "en_US"))
    let host = NSHostingView(rootView: AnyView(root))
    host.appearance = appearance
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = appearance
    window.isOpaque = false
    window.backgroundColor = .clear
    window.contentView = host
    defer { window.close() }

    for _ in 0..<3 {
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        spin(0.4)
    }
    guard host.bounds.width > 1, let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw SnapshotError.render(name)
    }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw SnapshotError.render(name) }
    let url = directory.appending(path: "\(name).png")
    try png.write(to: url)
    print("Wrote \(url.path) (\(bitmap.pixelsWide)x\(bitmap.pixelsHigh))")
}

@MainActor
func popover(_ model: AppModel, dark: Bool) -> some View {
    PopoverView(model: model)
        .background(dark ? Color(white: 0.16) : Color(white: 0.97))
        .clipShape(RoundedRectangle(cornerRadius: 12))
}

@MainActor
func settings(_ model: AppModel, _ tab: SettingsTab) -> some View {
    model.settingsTab = tab
    return SettingsWindowFrame(title: tab.title) { SettingsView(model: model) }
}

@MainActor
func addSheet(_ model: AppModel) -> some View {
    let picker = RepoPickerModel()
    picker.listings = [
        RepoListing(owner: "octocat", name: "payments", isPrivate: true, pushedAt: ago(3 * hour)),
        RepoListing(owner: "octocat", name: "pay-widget", isPrivate: false, pushedAt: ago(6 * day)),
        RepoListing(owner: "octocat", name: "api-server", isPrivate: true, pushedAt: ago(12 * minute)),
        RepoListing(owner: "acme-org", name: "payroll", isPrivate: true, pushedAt: ago(2 * day)),
        RepoListing(owner: "acme-org", name: "gateway-pay", isPrivate: true, pushedAt: ago(20 * day)),
        RepoListing(owner: "acme-org", name: "infra", isPrivate: true, pushedAt: ago(26 * hour)),
    ]
    picker.query = "pay"
    picker.selected = ["octocat/payments", "acme-org/payroll"]
    return sheet(model, over: .repositories, AddRepositoriesSheet(model: model, picker: picker, loadsOnAppear: false))
}

@MainActor
func groupSheet(_ model: AppModel) -> some View {
    guard let tools = model.prefs.repos.groups.first?.id else { fail("The mock repositories have no group") }
    return sheet(model, over: .repositories, GroupEditorSheet(model: model, editor: .edit(tools)))
}

/// The settings window on `tab`, dimmed, with `content` shown as its sheet.
@MainActor
func sheet(_ model: AppModel, over tab: SettingsTab, _ content: some View) -> some View {
    model.settingsTab = tab
    return SettingsWindowFrame(title: tab.title) {
        ZStack(alignment: .top) {
            SettingsView(model: model)
            Color.black.opacity(0.3)
            content
                .background(Color(white: 0.2))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12)))
                .shadow(color: .black.opacity(0.5), radius: 20, y: 8)
                .padding(.top, 6)
        }
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let usage = """
Usage: ShipwatchSnapshots [output-dir]          Render README screenshots (default docs/screenshots).
       ShipwatchSnapshots --iconset <dir>       Write the AppIcon.iconset used by packaging.
       ShipwatchSnapshots --dmg-background <dir> Write the installer background (@1x and @2x PNG).
       ShipwatchSnapshots --benchmark [dir]    Check CPU and memory against the resource budget (shows windows).
                                               With a directory, phases over their CPU budget leave a call-stack sample there.
"""

MainActor.assumeIsolated {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.first == "--iconset" || arguments.first == "--dmg-background" {
        guard arguments.count == 2 else { fail(usage) }
        let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
        do {
            if arguments[0] == "--iconset" {
                try AppIcon.writeIconset(to: directory)
            } else {
                try DMGBackground.write(to: directory)
            }
        } catch {
            fail("Packaging artwork failed: \(error)")
        }
        return
    }
    let benchmarks = arguments.first == "--benchmark" && arguments.count <= 2
    guard benchmarks || (arguments.count <= 1 && !(arguments.first?.hasPrefix("-") ?? false)) else { fail(usage) }

    let suite = "dev.mbianchi.shipwatch.snapshots.\(ProcessInfo.processInfo.processIdentifier)"
    guard let defaults = UserDefaults(suiteName: suite) else { fail("Could not open defaults suite \(suite)") }
    if benchmarks {
        let samples = arguments.dropFirst().first.map { URL(fileURLWithPath: $0, isDirectory: true) }
        runBenchmark(model: makeModel(defaults: defaults, signedIn: true), sampleDirectory: samples) {
            defaults.removePersistentDomain(forName: suite)
        }
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let output = URL(fileURLWithPath: arguments.first ?? "docs/screenshots")
    defer { defaults.removePersistentDomain(forName: suite) }

    do {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let model = makeModel(defaults: defaults, signedIn: true)
        try render(popover(model, dark: true), dark: true, name: "popover-dark", into: output)
        try render(popover(model, dark: false), dark: false, name: "popover-light", into: output)
        try render(settings(model, .repositories), dark: true, name: "settings-repositories", into: output)
        try render(addSheet(model), dark: true, name: "settings-add", into: output)
        try render(groupSheet(model), dark: true, name: "settings-group", into: output)
        try render(settings(model, .account), dark: true, name: "settings-account", into: output)
        try render(settings(model, .general), dark: true, name: "settings-general", into: output)
        configureWorkspace(model)
        try render(settings(model, .automations), dark: true, name: "settings-automations", into: output)
        try render(settings(model, .workspace), dark: true, name: "settings-workspace", into: output)
        let trackFound = TrackFoundRepositoriesSheet(model: model, clones: model.workspace.untracked) {}
        try render(sheet(model, over: .workspace, trackFound), dark: true, name: "settings-track-found", into: output)
        let ignored = IgnoredRepositoriesSheet(model: model) {}
        try render(sheet(model, over: .workspace, ignored), dark: true, name: "settings-ignored", into: output)

        let jobs = makeModel(defaults: defaults, signedIn: true)
        configureJobs(jobs)
        try render(popover(jobs, dark: true), dark: true, name: "popover-jobs", into: output)
        jobs.filter = nil

        let incident = makeModel(defaults: defaults, signedIn: true)
        incident.incidentWatch.succeeded([GitHubIncident(
            id: "mock", name: "Run start delays for Actions runners", impact: "major", status: "investigating",
            startedAt: ago(52 * minute), url: GitHubStatusClient.pageURL
        )])
        try render(popover(incident, dark: true), dark: true, name: "popover-incident", into: output)

        let signedOut = makeModel(defaults: defaults, signedIn: false)
        try render(popover(signedOut, dark: true), dark: true, name: "onboarding", into: output)
    } catch {
        defaults.removePersistentDomain(forName: suite)
        fail("Snapshot failed: \(error)")
    }
}
