import XCTest
import SwiftUI
@testable import IPABuilder

/// 只调用两版共有接口，便于把同一份用例注入临时基线目录。
@MainActor
final class DeliveryComparisonTests: XCTestCase {
    func testSyntheticRepositoryAndLayout() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let setup = await ShellRunner.run(executable: "/usr/bin/git", arguments: ["-C", root.path, "init", "--template=", "-b", "main"])
        XCTAssertTrue(setup.succeeded)
        for index in 0..<3000 {
            try Data("fixture".utf8).write(to: root.appendingPathComponent("input-\(index).txt"))
        }
        var before = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &before), 0)
        var milliseconds = [Double]()
        for _ in 0..<5 {
            let start = ProcessInfo.processInfo.systemUptime
            let status = await GitService.inspectWorkingTree(at: root.path)
            milliseconds.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            XCTAssertTrue(status.isGitRepo)
            XCTAssertEqual(status.untrackedCount, 3000)
        }
        let start = ProcessInfo.processInfo.systemUptime
        let store = AppStore(inMemoryOnly: true)
        let host = NSHostingView(rootView: BuildQueueSheet(store: store))
        host.frame = CGRect(x: 0, y: 0, width: 1060, height: 740)
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.width, 0)
        let layout = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let projectID = UUID()
        let loadedStart = ProcessInfo.processInfo.systemUptime
        store.buildQueue = (0..<1000).map { number in
            BuildQueueItem(projectID: projectID, projectName: "工程-\(number)", packagingType: .development,
                           scheme: "Example", configuration: "Debug")
        }
        let loaded = NSHostingView(rootView: BuildQueueSheet(store: store))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = loaded
        loaded.layoutSubtreeIfNeeded()
        let loadedMS = (ProcessInfo.processInfo.systemUptime - loadedStart) * 1000
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        let scroll = try XCTUnwrap(descendants(loaded).compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)
        let extent = document.bounds.height - scroll.contentView.bounds.height
        XCTAssertGreaterThan(extent, 0)
        let scrollStart = ProcessInfo.processInfo.systemUptime
        for step in 1...30 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: extent * CGFloat(step) / 30))
            scroll.reflectScrolledClipView(scroll.contentView)
            loaded.layoutSubtreeIfNeeded()
        }
        let scrollMS = (ProcessInfo.processInfo.systemUptime - scrollStart) * 1000
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, 0)
        var after = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &after), 0)
        func seconds(_ value: timeval) -> Double {
            Double(value.tv_sec) + Double(value.tv_usec) / 1_000_000
        }
        let metrics: [String: Double] = [
            "medianStatusMS": milliseconds.sorted()[2], "firstStatusMS": milliseconds[0],
            "loadedQueueMS": loadedMS, "queueScrollMS": scrollMS,
            "queueLayoutMS": layout, "peakRSS": Double(after.ru_maxrss),
            "userSeconds": seconds(after.ru_utime) - seconds(before.ru_utime),
            "systemSeconds": seconds(after.ru_stime) - seconds(before.ru_stime),
            "diskInputBlocks": Double(after.ru_inblock - before.ru_inblock),
            "diskOutputBlocks": Double(after.ru_oublock - before.ru_oublock)
        ]
        if let path = ProcessInfo.processInfo.environment["DELIVERY_COMPARISON_PATH"], path.hasPrefix("/tmp/ipabuilder-review.") {
            try JSONEncoder().encode(metrics).write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
    }
}
