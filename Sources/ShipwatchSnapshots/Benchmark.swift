// Measures the CPU and memory the menu bar item, popover and Settings window use with mocked data,
// and fails when a phase goes over its budget. It drives the real controllers, so it shows them on screen.
import AppKit
import ShipwatchUI

/// What Shipwatch may use. CPU is the share of one core; memory is the physical footprint Activity Monitor shows.
/// The CPU budgets are several times what a Mac and the CI runner measure, so a busy runner does not fail the run.
enum ResourceBudget {
    /// Nothing on screen: the app spends nearly all of its life here.
    static let hiddenCPU = 1.5
    /// The popover or Settings is open and a workflow is running.
    static let visibleCPU = 6.0
    static let peakFootprintMB = 150.0
    /// SwiftUI hosting views still alive after their popover or window closed.
    static let viewsKeptAfterClose = 0.0
    /// Growth over `cycles` open and close rounds. Framework caches make this drift by about 1 MB a round in
    /// some runs, so it is only a backstop behind `viewsKeptAfterClose`.
    static let cycleGrowthMB = 50.0
    static let cycles = 15
    /// Rounds before the growth baseline, so caches that fill once are not counted as growth.
    static let warmUpCycles = 5
}

struct BenchmarkError: Error, CustomStringConvertible {
    let description: String
}

struct Measurement {
    let name: String
    let value: Double
    let budget: Double
    let unit: String

    var passes: Bool { value <= budget }
    var row: String {
        func text(_ number: Double) -> String {
            number == number.rounded() && unit != "% CPU" ? String(Int(number)) : String(format: "%.1f", number)
        }
        return "| \(name) | \(text(value)) \(unit) | \(text(budget)) \(unit) | \(passes ? "ok" : "OVER BUDGET") |"
    }
}

enum ProcessUsage {
    /// User plus system CPU seconds this process has used.
    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    static func footprintMB() throws -> (current: Double, peak: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { throw BenchmarkError(description: "task_info failed with \(status)") }
        let megabyte = 1024.0 * 1024.0
        return (Double(info.phys_footprint) / megabyte, Double(info.ledger_phys_footprint_peak) / megabyte)
    }
}

struct WeakView {
    weak var view: NSView?
}

@MainActor
struct Benchmark {
    let model: AppModel
    let statusItem: StatusItemController
    let settings: SettingsWindowController
    /// Where a call-stack sample of each phase that is over its CPU budget goes, to show what kept it busy.
    let sampleDirectory: URL?
    private var results: [Measurement] = []
    private var openedViews: [WeakView] = []

    init(model: AppModel, sampleDirectory: URL?) {
        self.model = model
        self.sampleDirectory = sampleDirectory
        // A transient popover closes as soon as another app takes focus, which would cut the measurement short,
        // and its closing animation never ends while the display sleeps.
        statusItem = StatusItemController(model: model, popoverBehavior: .applicationDefined, animatesPopover: false)
        settings = SettingsWindowController(model: model)
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// The median of three windows, so one burst from another process on a busy runner does not fail the run.
    private mutating func measureCPU(_ name: String, budget: Double) async {
        var samples: [Double] = []
        for _ in 0..<3 {
            let window = 3.0
            let start = ProcessUsage.cpuSeconds()
            let began = ContinuousClock.now
            await pause(window)
            let elapsed = ContinuousClock.now - began
            let wall = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            samples.append((ProcessUsage.cpuSeconds() - start) / wall * 100)
        }
        let measurement = Measurement(name: name, value: samples.sorted()[1], budget: budget, unit: "% CPU")
        results.append(measurement)
        if !measurement.passes { await sampleCallStacks(name) }
    }

    private func sampleCallStacks(_ phase: String) async {
        guard let sampleDirectory else { return }
        let file = sampleDirectory.appending(path: phase.lowercased().replacingOccurrences(of: " ", with: "-") + ".sample.txt")
        let sample = Process()
        sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sample.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "3", "-file", file.path]
        sample.standardOutput = FileHandle.nullDevice
        sample.standardError = FileHandle.nullDevice
        do {
            try FileManager.default.createDirectory(at: sampleDirectory, withIntermediateDirectories: true)
            try sample.run()
        } catch {
            FileHandle.standardError.write(Data("Could not sample \(phase): \(error)\n".utf8))
            return
        }
        while sample.isRunning { await pause(0.5) }
        FileHandle.standardError.write(Data("Call stacks of \(phase): \(file.path)\n".utf8))
    }

    /// Remembers the SwiftUI hosting views on screen, to check after closing that nothing keeps them alive.
    private mutating func trackHostingViews() {
        func hostingViews(in view: NSView) -> [NSView] {
            let own = view.className.contains("NSHostingView") ? [view] : []
            return own + view.subviews.flatMap(hostingViews)
        }
        let found = NSApp.windows.compactMap(\.contentView).flatMap(hostingViews)
        openedViews += found.filter { view in !openedViews.contains { $0.view === view } }.map(WeakView.init)
    }

    private mutating func openPopover() async throws {
        // A fresh timestamp keeps the popover from asking for a refresh, which the offline transport would fail.
        model.lastUpdated = Date()
        statusItem.showPopover()
        await pause(1)
        guard statusItem.isPopoverShown else { throw BenchmarkError(description: "The popover did not open") }
        trackHostingViews()
    }

    private func closePopover() async throws {
        statusItem.closePopover()
        await pause(1)
        guard !statusItem.isPopoverShown else { throw BenchmarkError(description: "The popover did not close") }
    }

    private mutating func openSettings() async throws {
        settings.show(.repositories)
        await pause(1)
        guard settings.isShown else { throw BenchmarkError(description: "Settings did not open") }
        trackHostingViews()
    }

    private func closeSettings() async throws {
        settings.close()
        await pause(1)
        guard !settings.isShown else { throw BenchmarkError(description: "Settings did not close") }
    }

    private mutating func openAndClose(rounds: Int) async throws {
        for _ in 0..<rounds {
            try await openPopover()
            try await closePopover()
            try await openSettings()
            try await closeSettings()
        }
    }

    mutating func run() async throws -> [Measurement] {
        guard model.overall.running > 0 else {
            throw BenchmarkError(description: "The mock data has no running workflow, so nothing would animate")
        }
        // Launch work is not what this phase is about, and it runs on for a few seconds on a slow runner.
        await pause(6)
        await measureCPU("Menu bar only", budget: ResourceBudget.hiddenCPU)

        try await openPopover()
        await measureCPU("Popover open", budget: ResourceBudget.visibleCPU)
        try await closePopover()
        await measureCPU("Popover closed", budget: ResourceBudget.hiddenCPU)

        try await openSettings()
        await measureCPU("Settings open", budget: ResourceBudget.visibleCPU)
        try await closeSettings()
        await measureCPU("Settings closed", budget: ResourceBudget.hiddenCPU)

        try await openAndClose(rounds: ResourceBudget.warmUpCycles)
        let before = try ProcessUsage.footprintMB().current
        try await openAndClose(rounds: ResourceBudget.cycles)
        await measureCPU("After \(ResourceBudget.cycles) open and close rounds", budget: ResourceBudget.hiddenCPU)
        let after = try ProcessUsage.footprintMB()
        guard !openedViews.isEmpty else { throw BenchmarkError(description: "No SwiftUI hosting view was found on screen") }
        results.append(Measurement(
            name: "Views kept after closing (of \(openedViews.count) opened)",
            value: Double(openedViews.filter { $0.view != nil }.count), budget: ResourceBudget.viewsKeptAfterClose, unit: "views"
        ))
        results.append(Measurement(
            name: "Memory growth over \(ResourceBudget.cycles) rounds", value: max(0, after.current - before),
            budget: ResourceBudget.cycleGrowthMB, unit: "MB"
        ))
        results.append(Measurement(name: "Peak memory", value: after.peak, budget: ResourceBudget.peakFootprintMB, unit: "MB"))
        return results
    }
}

/// Runs the benchmark inside a real run loop, prints a Markdown table and exits with 1 when a budget is broken.
@MainActor
func runBenchmark(model: AppModel, sampleDirectory: URL?, cleanUp: @escaping @MainActor () -> Void) -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        var benchmark = Benchmark(model: model, sampleDirectory: sampleDirectory)
        let code: Int32
        do {
            let results = try await benchmark.run()
            print("| Phase | Measured | Budget | Result |")
            print("| --- | --- | --- | --- |")
            results.forEach { print($0.row) }
            let broken = results.filter { !$0.passes }
            if !broken.isEmpty {
                let names = broken.map(\.name).joined(separator: ", ")
                FileHandle.standardError.write(Data("Resource budget broken: \(names)\n".utf8))
            }
            code = broken.isEmpty ? 0 : 1
        } catch {
            FileHandle.standardError.write(Data("Benchmark failed: \(error)\n".utf8))
            code = 2
        }
        cleanUp()
        exit(code)
    }
    app.run()
    fail("The benchmark run loop ended early")
}
