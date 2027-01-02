import ShipwatchCore
import SwiftUI

/// Every automation in one table: a checkbox per repository, group and for all of them.
struct AutomationsSettingsView: View {
    let model: AppModel
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    static let columnWidth: CGFloat = 76
    private static let rowHeight: CGFloat = 28

    private var repos: RepoList { model.prefs.repos }
    private var search: SearchText { SearchText(query) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                ForEach(AutomationKind.allCases) { kind in
                    AutomationSummaryRow(model: model, kind: kind, showsDivider: kind != AutomationKind.allCases.last)
                }
            }
            if repos.items.isEmpty {
                Text("Add repositories in the Repositories tab to choose what Shipwatch does for them.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .settingsTable()
            } else {
                SheetField(prompt: "Search repositories and groups", text: $query, symbol: "magnifyingglass", focused: $searchFocused, clearable: true)
                table
                Text("Ticking a group covers the repositories you add to it later. You can still untick single ones.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
        .confirmsAutomation(model)
    }

    private var table: some View {
        let rows = repos.rows(collapsing: model.collapsedSettingsGroups, matching: search)
        // Sized for the rows without the search, so typing doesn't resize the window.
        let count = min(max(repos.rows(collapsing: model.collapsedSettingsGroups).count, 4), 10)
        return VStack(spacing: 0) {
            header
            Divider()
            if search.isEmpty {
                AutomationRow(model: model, target: .everywhere, name: "all repositories") {
                    Text("All repositories").fontWeight(.semibold)
                }
                .frame(height: Self.rowHeight)
                Divider()
            }
            if rows.isEmpty {
                Text("No repository or group name contains “\(search.needle)”.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.rowHeight * CGFloat(count))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            rowView(row)
                                .frame(height: Self.rowHeight)
                                .background(index.isMultiple(of: 2) ? Color.clear : Color.white.opacity(0.03))
                        }
                    }
                }
                .frame(height: Self.rowHeight * CGFloat(count))
            }
        }
        .settingsTable()
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("Repository")
            Spacer()
            ForEach(AutomationKind.allCases) { kind in
                HStack(spacing: 4) {
                    Image(systemName: kind.symbol).font(.system(size: 10)).accessibilityHidden(true)
                    Text(kind.columnTitle)
                }
                .fixedSize()
                .frame(width: Self.columnWidth)
                    .help("\(kind.title). \(kind.summary)")
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(Color.white.opacity(0.03))
    }

    @ViewBuilder
    private func rowView(_ row: RepoListRow) -> some View {
        switch row {
        case .group(let group):
            let collapsed = search.isEmpty && model.collapsedSettingsGroups.contains(group.id)
            AutomationRow(model: model, target: .group(group.id), name: group.displayName) {
                Button { model.toggleSettingsGroup(group.id) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(collapsed ? 0 : 90))
                            .frame(width: 10)
                        Image(systemName: collapsed ? "folder" : "folder.fill")
                        Text(group.displayName).fontWeight(.semibold).foregroundStyle(.primary)
                        Text("\(repos.members(of: group.id).count)")
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!search.isEmpty)
                .accessibilityLabel(collapsed ? "Expand \(group.displayName)" : "Collapse \(group.displayName)")
            }
        case .repo(let repo):
            AutomationRow(model: model, target: .repos([repo.id]), name: repo.ref.fullName, repo: repo) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(repo.ref.name).layoutPriority(1)
                    Text(repo.ref.owner).foregroundStyle(.secondary)
                }
                .padding(.leading, repo.group == nil ? 0 : 18)
            }
        }
    }
}

/// What an automation does, for how many repositories it is on, and what it still needs.
private struct AutomationSummaryRow: View {
    let model: AppModel
    let kind: AutomationKind
    let showsDivider: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.link)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title).font(.system(size: 13, weight: .medium))
                    Text(kind.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                trailing
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            if showsDivider { Divider().padding(.leading, 43) }
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if needsWorkspace {
            Button("Set Up in Workspace…") { model.settingsTab = .workspace }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.link)
                .help(model.unavailableReason(kind, .everywhere) ?? "")
        } else {
            VStack(alignment: .trailing, spacing: 2) {
                let count = model.count(kind)
                Text(count == 0 ? "Off" : "On for \(count.counted("repository", "repositories"))")
                if kind == .merges { mergeCount }
            }
        }
    }

    private var needsWorkspace: Bool {
        kind.isLocal && (model.workspace.root == nil || !model.workspace.gitAvailable || (kind == .sync && !model.prefs.syncClones))
    }

    /// How many Dependabot pull requests Shipwatch merged, once there are any.
    @ViewBuilder
    private var mergeCount: some View {
        if let problem = model.mergeLogProblem {
            Text("Merge count unavailable")
                .foregroundStyle(Theme.warning)
                .help("Dependabot merges could not be counted: \(problem)")
                .accessibilityHint(problem)
        } else if let first = model.mergeLog.firstMergedAt {
            Text("\(model.mergeLog.count.counted("PR")) merged so far")
                .help("Merged by Shipwatch since \(first.formatted(date: .abbreviated, time: .omitted)). Hover a repository's checkbox for its own count.")
        }
    }
}

private struct AutomationRow<Label: View>: View {
    let model: AppModel
    let target: AutomationTarget
    let name: String
    var repo: TrackedRepo?
    @ViewBuilder let label: Label

    var body: some View {
        HStack(spacing: 0) {
            label
                .font(.system(size: 13))
                .lineLimit(1)
            Spacer(minLength: 8)
            ForEach(AutomationKind.allCases) { kind in
                AutomationCheckbox(
                    kind: kind, name: name, state: model.state(kind, target),
                    unavailable: model.unavailableReason(kind, target),
                    problem: repo.flatMap { model.problem(kind, $0) },
                    activity: repo.flatMap { model.activity(kind, $0) }
                ) { model.toggle(kind, target) }
                .frame(width: AutomationsSettingsView.columnWidth)
            }
        }
        .padding(.horizontal, 12)
    }
}

/// Orange while the last attempt failed, with the reason in its tooltip.
private struct AutomationCheckbox: View {
    let kind: AutomationKind
    let name: String
    let state: AutomationState
    let unavailable: String?
    let problem: String?
    let activity: String?
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(color)
                .frame(width: 30, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(unavailable != nil)
        .opacity(unavailable == nil ? 1 : 0.35)
        .help(help)
        .accessibilityLabel("\(kind.title) for \(name)")
        .accessibilityValue(([stateName] + [problem.map { "last attempt failed: \($0)" }, activity].compactMap { $0 }).joined(separator: ", "))
        .accessibilityHint(unavailable ?? "")
    }

    private var symbol: String {
        if problem != nil { return "exclamationmark.square.fill" }
        return switch state {
        case .on: "checkmark.square.fill"
        case .mixed: "minus.square.fill"
        case .off: "square"
        }
    }

    private var color: AnyShapeStyle {
        if problem != nil { return AnyShapeStyle(Theme.warning) }
        return state == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.link)
    }

    private var stateName: String {
        switch state {
        case .on: "On"
        case .mixed: "On for some"
        case .off: "Off"
        }
    }

    private var help: String {
        if let unavailable { return unavailable }
        return [problem.map { "The last attempt failed: \($0)\(requirement)" } ?? "\(kind.title): \(stateName.lowercased())", activity]
            .compactMap { $0 }.joined(separator: "\n")
    }

    private var requirement: String {
        switch kind {
        case .reruns: "\nReruns need write access to Actions and read access to Checks."
        case .merges: "\nMerging needs the GitHub CLI signed in as an administrator."
        case .sync, .prunes: ""
        }
    }
}

/// The automations as a right-click submenu, for one or several repositories or a group.
struct AutomationsMenu: View {
    let model: AppModel
    let target: AutomationTarget

    var body: some View {
        Menu("Automations") {
            ForEach(AutomationKind.allCases) { kind in
                Toggle(
                    model.state(kind, target) == .mixed || (kind == .merges && model.state(kind, target) == .off) ? "\(kind.title)…" : kind.title,
                    isOn: Binding(get: { model.state(kind, target) == .on }, set: { _ in model.toggle(kind, target) })
                )
                .disabled(model.unavailableReason(kind, target) != nil)
            }
            Divider()
            Button("Show All Automations") { model.settingsTab = .automations }
        }
    }
}

extension View {
    /// Asks the questions of `AppModel.toggle`.
    func confirmsAutomation(_ model: AppModel) -> some View {
        let pending = model.pendingAutomation
        let repos = model.prefs.repos
        let place = switch pending?.target {
        case .group(let id): "every repository of “\(repos.group(id)?.displayName ?? "")”"
        case .repos(let ids) where ids.count == 1: "“\(repos.items.first { $0.id == ids[0] }?.ref.fullName ?? ids[0])”"
        case .repos(let ids): ids.count.counted("repository", "repositories")
        case .everywhere: "all \(repos.items.count.counted("repository", "repositories"))"
        case nil: ""
        }
        let title = pending?.isMixed == false
            ? "Merge green Dependabot pull requests in \(place)?"
            : "Change “\(pending?.kind.title ?? "")” for \(place)?"
        return confirmationDialog(
            title,
            isPresented: Binding(get: { model.pendingAutomation != nil }, set: { if !$0 { model.pendingAutomation = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { pending in
            if pending.isMixed {
                Button("Turn On for All") { model.set(pending.kind, pending.target, true) }
                Button("Turn Off for All") { model.set(pending.kind, pending.target, false) }
            } else {
                Button("Merge Automatically") { model.set(pending.kind, pending.target, true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            let mixed = "It is on for only some of them. This replaces what you chose for each one."
            let merging = "Once on, Shipwatch merges the ones whose checks all pass after each refresh, starting now with those already open. It runs gh pr merge --admin with your GitHub CLI login, which bypasses required reviews and other branch rules."
            Text([pending.isMixed ? mixed : nil, pending.kind == .merges ? merging : nil].compactMap { $0 }.joined(separator: "\n\n"))
        }
    }
}
