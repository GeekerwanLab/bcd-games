// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Run with python3 tests/host/check-content-queue-progress.py --require-swift

import Foundation

private final class EmptySource: BCDChunkSource {
    func urls(for chunk: BCDContentChunk) async throws -> [URL] { fatalError("empty plan") }
    func refresh(group: String) async throws { fatalError("offline") }
}

extension BCDContentQueue {
    fileprivate func report(_ key: BCDContentKey, _ phase: BCDContentProgress.Phase, _ done: Int64) {
        update(key, BCDContentProgress(phase: phase, doneBytes: done, totalBytes: 8))
    }
}

/// Create the reporting task during the original run. Release and join it at a chosen point.
@MainActor private func hold(_ report: @escaping @MainActor () -> Void) -> () async -> Void {
    let (gate, release) = AsyncStream<Void>.makeStream()
    let task = Task { @MainActor in
        for await _ in gate { report() }
    }
    return {
        release.yield()
        release.finish()
        await task.value
    }
}

@MainActor private final class Driver: BCDContentDriver, BCDContentBackgroundHost {
    let store = "test", storeTitle = "Test"
    let key = BCDContentKey(store: "test", id: "1")
    let target = BCDInstallRoot(drive: "C", folder: "Test")
    unowned let queue: BCDContentQueue
    var attempt = 0
    var reports = [BCDContentProgress]()
    var delayed: [(String, () async -> Void)] = []
    var ended: CheckedContinuation<BCDContentQueue.Outcome, Never>?
    var failures = 0

    init(_ queue: BCDContentQueue) { self.queue = queue }
    func blocker(_ key: BCDContentKey) -> String? { nil }
    func root(for key: BCDContentKey) -> BCDInstallRoot { target }
    func source(for plan: BCDContentPlan) async throws -> BCDChunkSource { EmptySource() }
    func cancelled(_ key: BCDContentKey) { fatalError("unexpected cancellation") }
    func jobStarted(title: String, store: String) { reports.removeAll() }
    func progress(_ progress: BCDContentProgress) { reports.append(progress) }
    func jobEnded(title: String, store: String, outcome: BCDContentQueue.Outcome, queueEmpty: Bool) {
        ended!.resume(returning: outcome)
        ended = nil
    }

    func check(_ passed: Bool, _ what: String) {
        print(passed ? "PASS" : "FAIL", what)
        if !passed { failures += 1 }
    }

    func deliverLateReports(_ when: String) async {
        for (kind, deliver) in delayed {
            let job = queue.job(key), before = reports
            await deliver()
            check(queue.job(key) == job && reports == before, "late \(kind) ignored \(when)")
        }
        delayed.removeAll()
    }

    func plan(for key: BCDContentKey, stored: BCDContentPlan?) async throws -> BCDContentPlan {
        attempt += 1
        check(queue.job(key)?.progress.phase != .finishing, "planning starts outside finishing")
        let done = Int64(attempt)
        await Task { @MainActor [queue] in queue.planning(key, done: done, of: 8) }.value
        check(queue.job(key)?.progress == BCDContentProgress(phase: .verifying, doneBytes: done, totalBytes: 8)
              && reports.last == queue.job(key)?.progress, "current planning reaches the job and background")
        if attempt == 2 {
            check(stored != nil, "retry reuses the saved plan")
            await deliverLateReports("on retry")
        }
        delayed.append(("planning", hold { [queue] in queue.planning(key, done: 7, of: 8) }))
        if let stored { return stored }
        return try BCDContentPlanBuilder(key: key, title: "Test", version: "1", folder: "Test").build()
    }

    func options(for plan: BCDContentPlan) -> BCDContentOptions {
        // A file check can trigger another download within one run.
        queue.report(key, .downloading, 5)
        queue.report(key, .verifying, 8)
        queue.report(key, .downloading, 3)
        check(reports.suffix(3).map(\.phase) == [.downloading, .verifying, .downloading],
              "download progress can resume after verification")
        delayed.append(("download", hold { [queue, key] in queue.report(key, .downloading, 6) }))
        var options = BCDContentOptions()
        options.streams = 1
        return options
    }

    enum Failure: Error { case retry }

    func finish(_ plan: BCDContentPlan, stage: URL) async throws {
        let job = queue.job(key)
        check(job?.state == .active && job?.progress.phase == .finishing && reports.last == job?.progress,
              "finishing is visible before the driver starts")
        if attempt == 1 { throw Failure.retry }
        await deliverLateReports("during finish")
    }

    func run() async {
        let first = await withCheckedContinuation {
            ended = $0
            queue.enqueue(key, title: "Test")
        }
        guard case .failed(let message) = first else { fatalError("expected finish failure") }
        let failed = queue.job(key)
        check(failed?.state == .failed(message) && queue.hasPartial(key), "failed finish keeps the job and plan")
        check(BCDContentQueue(folder: queue.folder).job(key) == failed, "the saved job survives a restart")
        queue.otherDownloadActive = { true }
        queue.enqueue(key, title: "Test")
        check(queue.job(key)?.state == .queued && queue.job(key)?.progress == failed?.progress,
              "waiting for another downloader preserves progress")
        queue.otherDownloadActive = { false }
        let second = await withCheckedContinuation {
            ended = $0
            queue.otherDownloadChanged()
        }
        check(second == .completed && queue.job(key) == nil && !queue.hasWork, "retry completes")
    }
}

@main @MainActor private enum Check {
    static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        BCDInstallRoot.hostDrive = { _ in folder }
        BCDContentLog.sink = { _ in }
        let queue = BCDContentQueue(folder: folder.appendingPathComponent("state"))
        let driver = Driver(queue)
        queue.register(driver)
        queue.background = driver
        try FileManager.default.createDirectory(at: driver.target.url!, withIntermediateDirectories: true)
        await driver.run()
        withExtendedLifetime(queue) {}
        if driver.failures != 0 { exit(1) }
    }
}
