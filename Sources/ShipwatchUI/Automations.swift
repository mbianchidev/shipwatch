import Foundation
import ShipwatchCore

/// Something Shipwatch does on its own after a refresh, as the Automations tab lists them.
public enum AutomationKind: CaseIterable, Identifiable, Sendable {
    case reruns, merges, sync, prunes

    public var id: Self { self }

    /// `nil` for clone sync, which is on for every clone unless opted out while its switch in Workspace is on.
    var setting: RepoAutomation? {
        switch self {
        case .reruns: .reruns
        case .merges: .merges
        case .prunes: .prunes
        case .sync: nil
        }
    }

    /// Acts on local clones instead of GitHub.
    var isLocal: Bool { self == .sync || self == .prunes }

    var title: String {
        switch self {
        case .reruns: "Rerun stuck jobs"
        case .merges: "Merge Dependabot PRs"
        case .sync: "Keep main up to date"
        case .prunes: "Forget deleted branches"
        }
    }

    /// Short enough for a table column.
    var columnTitle: String {
        switch self {
        case .reruns: "Rerun"
        case .merges: "Merge"
        case .sync: "Update"
        case .prunes: "Prune"
        }
    }

    var symbol: String {
        switch self {
        case .reruns: "arrow.clockwise.circle"
        case .merges: "checkmark.seal"
        case .sync: "arrow.triangle.pull"
        case .prunes: "scissors"
        }
    }

    var summary: String {
        switch self {
        case .reruns: "Reruns jobs that were cancelled because GitHub had no runner for them."
        case .merges: "Merges them once every check passes, without waiting for a review."
        case .sync: "Fast-forwards the default branch of your local clones when GitHub has new commits."
        case .prunes: "Runs git fetch --prune in your local clones every hour. Your own branches stay."
        }
    }
}

/// Where a checkbox of the Automations tab applies.
public enum AutomationTarget: Equatable, Sendable {
    case everywhere
    case group(RepoGroup.ID)
    case repos([TrackedRepo.ID])
}

/// A change to an automation that needs a confirmation.
public struct PendingAutomation: Equatable, Sendable {
    public var kind: AutomationKind
    public var target: AutomationTarget
    /// On for only some repositories, so either answer replaces their single choices.
    public var isMixed: Bool
}

extension AppModel {
    private func ids(_ target: AutomationTarget) -> [TrackedRepo.ID] {
        switch target {
        case .everywhere: prefs.repos.items.map(\.id)
        case .group(let id): prefs.repos.members(of: id).map(\.id)
        case .repos(let ids): ids
        }
    }

    func isOn(_ kind: AutomationKind, _ repo: TrackedRepo) -> Bool {
        if let setting = kind.setting { return prefs.repos.isOn(setting, repo) }
        return workspace.canSync && !workspace.isOptedOut(repo.ref)
    }

    func state(_ kind: AutomationKind, _ target: AutomationTarget) -> AutomationState {
        if let setting = kind.setting, case .group(let id) = target { return prefs.repos.state(setting, group: id) }
        var ids = Set(ids(target))
        if kind == .sync { ids.formIntersection(workspace.clonedRepos) }
        return AutomationState(prefs.repos.items.filter { ids.contains($0.id) }.map { isOn(kind, $0) })
    }

    /// How many repositories it is on for. Clone sync only counts those with a clone.
    func count(_ kind: AutomationKind) -> Int {
        let cloned = workspace.clonedRepos
        return prefs.repos.items.count { isOn(kind, $0) && (kind != .sync || cloned.contains($0.id)) }
    }

    /// Why the automation can't be set there, or `nil` when it can.
    func unavailableReason(_ kind: AutomationKind, _ target: AutomationTarget) -> String? {
        guard kind.isLocal else { return nil }
        if !workspace.gitAvailable { return "Needs git. Install it with xcode-select --install, then restart Shipwatch." }
        if workspace.root == nil { return "Choose the folder with your clones in Workspace first." }
        if kind == .sync, !prefs.syncClones { return "Turn on “Keep main up to date” in Workspace first." }
        if workspace.scannedAt != nil {
            let hasClone = !workspace.clonedRepos.isDisjoint(with: ids(target))
            // A group's prune choice also covers clones that turn up later.
            if !hasClone, kind == .sync || isRepos(target) { return "No clone in your workspace folder." }
        }
        return nil
    }

    private func isRepos(_ target: AutomationTarget) -> Bool {
        if case .repos = target { true } else { false }
    }

    /// Asks before turning on merges, which can't be undone, and where it is on for only some repositories: one
    /// click would lose the choices made for each of them.
    func toggle(_ kind: AutomationKind, _ target: AutomationTarget) {
        let state = state(kind, target)
        if state == .mixed || (state == .off && kind == .merges) {
            pendingAutomation = PendingAutomation(kind: kind, target: target, isMixed: state == .mixed)
        } else {
            set(kind, target, state == .off)
        }
    }

    /// Acts right away, also where the last attempt failed, so newly granted access is picked up.
    func set(_ kind: AutomationKind, _ target: AutomationTarget, _ enabled: Bool) {
        let ids = ids(target)
        guard let setting = kind.setting else {
            workspace.setOptedOut(ids, !enabled, statuses: statuses)
            return
        }
        switch target {
        case .everywhere: prefs.repos.setEverywhere(setting, enabled)
        case .group(let id): prefs.repos.set(setting, group: id, enabled)
        case .repos: prefs.repos.set(setting, ids, enabled)
        }
        if setting == .prunes {
            workspace.pruneSettingChanged(ids, enabled, statuses: statuses)
        } else {
            forgetProblems(setting, ids)
            if enabled { requestRefresh(force: true) }
        }
    }

    /// Why it last failed for the repository, while it is on.
    func problem(_ kind: AutomationKind, _ repo: TrackedRepo) -> String? {
        guard isOn(kind, repo) else { return nil }
        switch kind {
        case .reruns: return rerunProblems[repo.id]?.message
        case .merges: return mergeProblems[repo.id]?.message
        case .prunes: return workspace.pruneProblem(of: repo.ref)
        // Skipped clones are explained in the Workspace tab.
        case .sync: return nil
        }
    }

    /// What it did for the repository so far.
    func activity(_ kind: AutomationKind, _ repo: TrackedRepo) -> String? {
        switch kind {
        case .merges:
            let merged = mergeLog.count(in: repo)
            return merged > 0 ? "\(merged.counted("pull request")) merged by Shipwatch" : nil
        case .prunes: return workspace.pruneActivity(of: repo.ref)
        case .reruns, .sync: return nil
        }
    }
}
