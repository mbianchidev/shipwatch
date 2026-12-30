import AppKit
import ShipwatchCore
import SwiftUI

/// The menu bar icon and its popover.
@MainActor
public final class StatusItemController: NSObject, NSPopoverDelegate {
    private let model: AppModel
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let dot = NSView()
    private var frameObserver: (any NSObjectProtocol)?
    private static let normalImage = Sailboat.menuBarImage()
    private static let incidentImage = Sailboat.menuBarImage(tint: Theme.failingNS)

    public init(model: AppModel, popoverBehavior: NSPopover.Behavior = .transient, animatesPopover: Bool = true) {
        self.model = model
        super.init()
        popover.behavior = popoverBehavior
        popover.animates = animatesPopover
        configureButton()
        configurePopover()
        observeModel()
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        button.image = Self.normalImage
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(buttonClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.borderWidth = 1
        dot.isHidden = true
        button.addSubview(dot)
        button.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: button, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutDot() }
        }
        statusItem.isVisible = true
    }

    private func configurePopover() {
        popover.delegate = self
    }

    /// The popover only holds its view while it is open: a hidden hosting view keeps running its timelines.
    private func makeContent() -> NSViewController {
        // The hosting controller's own size fitting rebuilds the view list on every pass, once a second while
        // the "Updated 5 s ago" line ticks, so the content reports its size and the controller passes it on.
        let root = PopoverView(model: model)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                self?.resizeContent(to: size)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        host.preferredContentSize = host.view.fittingSize
        return host
    }

    private func resizeContent(to size: CGSize) {
        guard let content = popover.contentViewController, size.width > 0, size.height > 0,
              content.preferredContentSize != size else { return }
        content.preferredContentSize = size
    }

    /// Re-applies the icon state whenever anything it reads changes.
    private func observeModel() {
        withObservationTracking {
            updateButton()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeModel() }
        }
    }

    private func updateButton() {
        guard let button = statusItem.button else { return }
        let overall = model.overall
        let signedOut = model.authMethod == nil
        let offline: Bool = if case .offline = model.banner { true } else { false }
        let incidents = signedOut ? [] : model.incidentWatch.incidents
        // An incident stays red while GitHub's API is unreachable: that is when it matters most.
        button.appearsDisabled = signedOut || (offline && incidents.isEmpty)
        button.image = incidents.isEmpty ? Self.normalImage : Self.incidentImage

        // Only a running workflow gets the dot; queued, failing and config/billing repos show in the list and tooltip.
        dot.isHidden = overall.running == 0 || signedOut
        dot.layer?.backgroundColor = Theme.runningNS.cgColor
        dot.layer?.borderColor = NSColor.windowBackgroundColor.withAlphaComponent(0.9).cgColor

        let count = switch model.prefs.menuBarCount {
        case .running: overall.running
        case .failing: overall.failing
        case .none: 0
        }
        button.title = count > 0 && !signedOut ? " \(count)" : ""
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        button.toolTip = tooltip(overall: overall, signedOut: signedOut, incidents: incidents)
        layoutDot()
    }

    private func tooltip(overall: OverallStatus, signedOut: Bool, incidents: [GitHubIncident]) -> String {
        if signedOut { return "Shipwatch · not signed in" }
        var parts: [String] = []
        if overall.running > 0 { parts.append("\(overall.running) running") }
        if overall.queued > 0 { parts.append("\(overall.queued) queued") }
        if overall.failing > 0 { parts.append("\(overall.failing) failing") }
        if overall.notStarted > 0 { parts.append("\(overall.notStarted) config/billing") }
        if overall.passing > 0 { parts.append("\(overall.passing) passing") }
        let summary = parts.isEmpty ? "Shipwatch" : "Shipwatch · " + parts.joined(separator: ", ")
        return ([summary] + incidents.map { "GitHub Actions incident: \($0.name)" }).joined(separator: "\n")
    }

    /// Pins the dot to the top-right corner of the sailboat.
    private func layoutDot() {
        guard let button = statusItem.button, let cell = button.cell else { return }
        let image = cell.imageRect(forBounds: button.bounds)
        let side: CGFloat = 7
        let y = button.isFlipped ? image.minY - 1 : image.maxY - side + 1
        dot.frame = NSRect(x: image.maxX - side + 2, y: y, width: side, height: side)
    }

    // MARK: Clicks

    @objc private func buttonClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else {
            togglePopover()
        }
    }

    func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    public var isPopoverShown: Bool { popover.isShown }

    public func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        NSApp.activate()
        if popover.contentViewController == nil { popover.contentViewController = makeContent() }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    public func closePopover() {
        if popover.isShown { popover.performClose(nil) }
    }

    private func showMenu() {
        closePopover()
        let menu = NSMenu()
        menu.addItem(withTitle: "Refresh", action: #selector(refresh), keyEquivalent: "r").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Shipwatch", action: #selector(quit), keyEquivalent: "q").target = self
        // Attach the menu only for this click so a left click keeps opening the popover.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func refresh() { model.requestRefresh(force: true) }
    @objc private func openSettings() { model.actions.showSettings(.general) }
    @objc private func checkForUpdates() { model.checkForUpdates() }
    @objc private func quit() { model.actions.quit() }

    // MARK: NSPopoverDelegate

    public nonisolated func popoverWillShow(_ notification: Notification) {
        MainActor.assumeIsolated {
            statusItem.button?.highlight(true)
            model.popoverDidOpen()
        }
    }

    public nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            statusItem.button?.highlight(false)
            popover.contentViewController = nil
            model.popoverDidClose()
        }
    }
}
