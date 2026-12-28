// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.

// Modified 2026-12-28 for GLaDiOS. Verify which downloads actually pause and resume.

// Platform doubles for the production Steam download coordinator. The queue
// methods called by the tests are copied from SteamOwnedLibrary by the runner.
import Foundation

enum Bundle {
    static let main = TestBundle()
    final class TestBundle {
        let bundleIdentifier: String? = "org.example.bcd"
        var permitted = ["org.example.bcd.download.*"]
        func object(forInfoDictionaryKey key: String) -> Any? {
            key == "BGTaskSchedulerPermittedIdentifiers" ? permitted : nil
        }
    }
}
final class UIApplication {
    enum State { case active, background }
    static let shared = UIApplication()
    static let didEnterBackgroundNotification = Notification.Name("enter")
    static let didBecomeActiveNotification = Notification.Name("active")
    var applicationState = State.active
}
enum SteamSignIn {
    static var notifications = false, allow = true
    static func flag(_ key: String, default enabled: Bool) -> Bool {
        key == "MADEIRA_BACKGROUND_DOWNLOADS" ? allow : notifications
    }
}
enum SteamLog { static var messages: [String] = []; static func event(_ line: String) { messages.append(line) } }
struct SteamDownloadProgress { var totalBytes, doneBytes: UInt64 }
class BGTask {
    var completions: [Bool] = []
    func setTaskCompleted(success: Bool) { completions.append(success) }
}
final class BGContinuedProcessingTask: BGTask {
    var expirationHandler: (() -> Void)?
    let progress = Progress(totalUnitCount: 0)
    var title = ""
    func updateTitle(_ text: String, subtitle: String) { title = text }
}
final class BGContinuedProcessingTaskRequest {
    enum Strategy { case fail, queue }
    var strategy = Strategy.fail
    let identifier: String
    init(identifier: String, title: String, subtitle: String) { self.identifier = identifier }
}
final class BGTaskScheduler {
    static let shared = BGTaskScheduler()
    var registrations: [String] = [], submissions: [BGContinuedProcessingTaskRequest] = [], cancellations: [String] = []
    var launch: ((BGTask) -> Void)?
    func register(forTaskWithIdentifier id: String, using queue: DispatchQueue, launchHandler: @escaping (BGTask) -> Void) -> Bool {
        precondition(!registrations.contains(id))
        registrations.append(id)
        launch = launchHandler
        return true
    }
    func submit(_ request: BGContinuedProcessingTaskRequest) throws { submissions.append(request) }
    func cancel(taskRequestWithIdentifier id: String) { cancellations.append(id) }
    func deliver() -> BGContinuedProcessingTask {
        let task = BGContinuedProcessingTask()
        launch!(task)
        return task
    }
}
final class BackgroundRun {
    typealias Token = Int
    static let shared = BackgroundRun()
    var next = 0
    var active: [Int: () -> Void] = [:]
    func beginTask(_ name: String, expiration: @escaping () -> Void) -> Token {
        next += 1
        active[next] = expiration
        return next
    }
    func endTask(_ token: Token) { active[token] = nil }
}
enum UNOption { case alert, sound }
enum UNSound { case normal; static let `default` = Self.normal }
final class UNMutableNotificationContent { var title = "", body = ""; var sound: UNSound? }
struct UNNotificationRequest { let identifier: String; let content: UNMutableNotificationContent; let trigger: Int? }
final class UNUserNotificationCenter {
    static let instance = UNUserNotificationCenter()
    static func current() -> UNUserNotificationCenter { instance }
    func requestAuthorization(options: [UNOption], completionHandler: (Bool, Error?) -> Void) { completionHandler(false, nil) }
    var posted: [String] = []
    func add(_ request: UNNotificationRequest) { posted.append(request.content.title + "|" + request.content.body) }
}

@MainActor final class SteamOwnedLibrary {
    enum State { case active, queued, paused, failed }
    struct Download { var state: State }
    var active: (id: Int, task: Task<Void, Never>)?
    var downloads: [Int: Download] = [:], queue: [Int] = []
    var resumeAfterSession = Set<Int>()
    var resumeAfterBackgroundIDs: [Int] = []
    var hasActiveDownload = true
    var started: [Int] = []
    func reconcileSession() {}
    func install(_ id: Int) { if active?.id != id { started.append(id) } }

    // PRODUCTION_QUEUE_METHODS
}

@main struct Check {
    @MainActor static func main() async {
        let manager = SteamDownloadBackground.shared, scheduler = BGTaskScheduler.shared
        let app = UIApplication.shared, grace = BackgroundRun.shared, library = SteamOwnedLibrary()
        let id = "org.example.bcd.download.queue"
        manager.attach(library)
        Bundle.main.permitted = ["org.example.old.download.*"]
        manager.downloadStarted(appID: 1, name: "One")
        precondition(scheduler.registrations.isEmpty && SteamLog.messages.last?.hasSuffix("reason=bundle-task-mismatch") == true)
        Bundle.main.permitted = [id]
        SteamSignIn.allow = false
        manager.downloadStarted(appID: 1, name: "One")
        precondition(scheduler.submissions.isEmpty)
        SteamSignIn.allow = true
        app.applicationState = .background
        manager.downloadStarted(appID: 1, name: "One")
        precondition(scheduler.registrations == [id] && scheduler.submissions.count == 1 && scheduler.submissions[0].strategy == .queue)
        precondition(grace.active.count == 1)
        manager.progress(.init(totalBytes: 1000, doneBytes: 410))
        let first = scheduler.deliver()
        let expiredFirst = first.expirationHandler!
        let title = first.title
        precondition(["Downloading One", "正在下载 One"].contains(title) && first.progress.totalUnitCount == 1000 && first.progress.completedUnitCount == 410 && grace.active.isEmpty)
        manager.downloadEnded(appID: 1, name: "One", outcome: .completed, queueEmpty: false)
        manager.downloadStarted(appID: 2, name: "Two")
        precondition(first.title == title.replacingOccurrences(of: "One", with: "Two") && first.progress.completedUnitCount == 0 && scheduler.submissions.count == 1)
        manager.progress(.init(totalBytes: 0, doneBytes: 35))
        precondition(first.progress.totalUnitCount == 1 && first.progress.completedUnitCount == 0)
        manager.progress(.init(totalBytes: 10, doneBytes: 45))
        precondition(first.progress.completedUnitCount == 10)
        manager.downloadEnded(appID: 2, name: "Two", outcome: .completed, queueEmpty: true)
        precondition(first.completions == [true] && first.expirationHandler == nil)
        Bundle.main.permitted = ["org.example.bcd.download.*"]
        manager.downloadStarted(appID: 3, name: "Three")
        manager.downloadEnded(appID: 3, name: "Three", outcome: .paused, queueEmpty: true)
        let late = scheduler.deliver()
        precondition(late.completions == [false] && grace.active.isEmpty && scheduler.cancellations == [id])
        manager.downloadStarted(appID: 4, name: "Four")
        let current = scheduler.deliver()
        expiredFirst()
        await withCheckedContinuation { waiter in DispatchQueue.main.async { waiter.resume() } }
        precondition(current.completions.isEmpty && current.expirationHandler != nil)
        library.queue = [12, 7]
        for id in library.queue { library.downloads[id] = .init(state: .queued) }
        current.expirationHandler?()
        await withCheckedContinuation { waiter in DispatchQueue.main.async { waiter.resume() } }
        precondition(current.completions == [false] && library.resumeAfterBackgroundIDs == [12, 7])
        library.pause(12)
        app.applicationState = .active
        library.resumeAfterBackground()
        precondition(library.started == [7])
        app.applicationState = .background
        var allowCleanup: CheckedContinuation<Void, Never>?
        library.downloads[90] = .init(state: .active)
        library.active = (90, Task { @MainActor in
            await withCheckedContinuation { allowCleanup = $0 }
            library.downloads[90]?.state = .paused
            library.active = nil
        })
        while allowCleanup == nil { await Task.yield() }
        library.queue = [80, 20, 60]
        for id in library.queue { library.downloads[id] = .init(state: .queued) }
        library.pauseForBackground()
        library.pauseForBackground()
        library.pause(20)
        precondition(library.resumeAfterBackgroundIDs == [90, 80, 60])
        app.applicationState = .active
        library.resumeAfterBackground()
        precondition(library.started == [7])
        allowCleanup?.resume()
        for _ in 0..<100 where library.started.count != 4 { await Task.yield() }
        precondition(library.started == [7, 90, 80, 60] && library.resumeAfterBackgroundIDs.isEmpty)
        app.applicationState = .background
        manager.downloadStarted(appID: 5, name: "Five")
        grace.active.values.first!()
        let afterGrace = scheduler.deliver()
        precondition(afterGrace.completions == [false] && scheduler.cancellations == [id, id] && grace.active.isEmpty)
        precondition(scheduler.registrations == [id])
        for continued in [false, true] {
            for notifications in [false, true] {
                for scenario in Expiration.allCases {
                    await checkExpiry(scenario, continued: continued, notifications: notifications)
                }
            }
        }
        print("Steam download task ownership, queue delivery, progress, cancellation, expiration and ordered foreground resume passed")
    }

    enum Expiration: CaseIterable {
        case committing, committingWithQueue, backInFront, active, userPaused, stopped, failed
        case finishedAfterCancel, removedWhilePaused
    }

    @MainActor static func checkExpiry(_ scenario: Expiration, continued: Bool, notifications: Bool) async {
        let manager = SteamDownloadBackground.shared, scheduler = BGTaskScheduler.shared
        let library = SteamOwnedLibrary(), center = UNUserNotificationCenter.current()
        SteamSignIn.allow = continued
        SteamSignIn.notifications = notifications
        center.posted.removeAll()
        manager.attach(library)
        UIApplication.shared.applicationState = .background
        library.downloads[620] = .init(state: .active)
        manager.downloadStarted(appID: 620, name: "One")
        let task = continued ? scheduler.deliver() : nil
        let expire = task?.expirationHandler ?? BackgroundRun.shared.active.values.first!
        var release: CheckedContinuation<Void, Never>?
        // Hold run() open as it is while a Mac install's architecture is read.
        let worker = Task { @MainActor in await withCheckedContinuation { release = $0 } }
        library.active = (620, worker)
        while release == nil { await Task.yield() }

        switch scenario {
        case .committing, .committingWithQueue, .backInFront:
            library.downloads[620] = nil
            if scenario == .backInFront { UIApplication.shared.applicationState = .active }
            if scenario == .committingWithQueue {
                library.queue = [800, 700]
                for id in library.queue { library.downloads[id] = .init(state: .queued) }
            }
        case .userPaused, .stopped:
            library.pause(620)
            if scenario == .stopped { library.downloads[620] = nil }
        case .failed: library.downloads[620]?.state = .failed
        default: break
        }
        expire()
        expire() // a duplicate callback must not announce or enqueue the same work twice
        await withCheckedContinuation { waiter in DispatchQueue.main.async { waiter.resume() } }
        precondition(BackgroundRun.shared.active.isEmpty && (task == nil || task?.completions == [false]))
        let interrupted = [.active, .finishedAfterCancel, .removedWhilePaused].contains(scenario)
        let expected = scenario == .committingWithQueue ? [800, 700] : interrupted ? [620] : []
        precondition(library.resumeAfterBackgroundIDs == expected && library.queue.isEmpty, "wrong queue for \(scenario)")
        precondition(worker.isCancelled == (interrupted || scenario == .userPaused || scenario == .stopped))
        let immediate = scenario == .committingWithQueue
        precondition(center.posted.count == (notifications && immediate ? 1 : 0))
        release?.resume()
        await worker.value
        library.active = nil
        let outcome: SteamDownloadBackground.Outcome
        switch scenario {
        case .committing, .committingWithQueue, .backInFront, .finishedAfterCancel:
            library.downloads[620] = nil
            outcome = .completed
        case .failed: outcome = .failed("offline")
        default:
            library.downloads[620]?.state = .paused
            outcome = .paused
        }
        manager.downloadEnded(appID: 620, name: "One", outcome: outcome, queueEmpty: true)
        if scenario == .removedWhilePaused { library.downloads[620] = nil }
        var expectedNotes = [String]()
        if immediate || scenario == .active || scenario == .removedWhilePaused {
            expectedNotes.append("Steam 下载已暂停|请打开 GLaDiOS 继续下载。")
        }
        if [.committing, .committingWithQueue, .finishedAfterCancel].contains(scenario) {
            expectedNotes.append("One 已就绪|Steam 下载已完成。打开 GLaDiOS 即可开始游戏。")
        }
        if scenario == .failed { expectedNotes.append("One 下载失败|offline") }
        precondition(center.posted == (notifications ? expectedNotes : []), "unexpected notice for \(scenario)")
        UIApplication.shared.applicationState = .active
        library.resumeAfterBackground()
        library.resumeAfterBackground()
        let starts = scenario == .active ? [620] : scenario == .committingWithQueue ? [800, 700] : []
        precondition(library.started == starts && library.resumeAfterBackgroundIDs.isEmpty)
    }
}
