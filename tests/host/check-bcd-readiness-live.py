# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
"""Run the launch check and the actual page binding with deterministic queues on macOS."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

app = Path(__file__).resolve().parents[2] / "app/Madeira"
live = (app / "BCDReadinessLive.swift").read_text()
page = (app / "BCDGamePageLive.swift").read_text()
core = (app / "BCDReadinessCore.swift").read_text()

# Replace only device and file inputs. Keep the live cache, scheduling and evaluation.
live = (live[:live.index("    static var enabled:")] + "    static var enabled: Bool { BCDGraphicsDefaults.enabled }\n"
        + live[live.index("    private struct Scan"):live.index("    static func provided()")]
        + "    static func provided() -> BCDReadinessProvided { .init() }\n"
        + live[live.index("    static func mainFile("):])
core = core[:core.index("    static func scan(")] + """
    static func scan(_ root: URL) -> (modules: [BCDReadinessModule], files: Set<String>, complete: Bool) {
        ([], [], BCDGraphicsDefaults.complete)
    }
}
"""
page_header = page[:page.index("import Combine")]
binding = page[page.index("    var onChange:"):page.index("    var onNotice:")]
test = """
struct LibraryEntry { let title = "Test", launchRelativePath = "Test/a.exe", steamAppID: Int? = nil }
enum LibraryModel { static let drive = URL(fileURLWithPath: "/test", isDirectory: true) }
enum BCDGraphicsDefaults {
    static var stamp = "a"
    static var enabled = true, available = true, complete = true
    static func folder(of entry: LibraryEntry) -> URL? { available ? LibraryModel.drive : nil }
    static func folderSignature(_ root: URL, target: URL) -> String { stamp }
}
class LogStore { static let shared = LogStore(); func log(_ text: String) {} }
class DispatchQueue {
    enum QoS { case utility }
    static let main = DispatchQueue(), worker = DispatchQueue()
    static func global(qos: QoS) -> DispatchQueue { worker }
    var jobs: [() -> Void] = []
    func async(_ job: @escaping () -> Void) { jobs.append(job) }
    func step() { jobs.removeFirst()() }
}
@MainActor final class BCDGameDetailBackend {
""" + binding + """
    func watch() {}
    func read() -> BCDReadinessLive.Status {
        BCDReadinessLive.shared.status(for: LibraryEntry(), page: self)
    }
}
@main enum Test {
    static func check(_ ok: Bool, _ message: String) {
        if !ok { print("FAIL", message); exit(1) }
    }
    @MainActor static func main() {
        let worker = DispatchQueue.worker, ui = DispatchQueue.main
        let a = BCDGameDetailBackend(), b = BCDGameDetailBackend()
        var first: [Bool] = [], second: [Bool] = []
        a.onChange = { [weak a] in first.append(a?.read().checked == true) }
        b.onChange = { [weak b] in second.append(b?.read().checked == true) }
        for _ in 0..<12 { check(!a.read().checked && !b.read().checked, "still scanning") }
        check(worker.jobs.count == 1, "one scan")
        worker.step()
        check(first.isEmpty && second.isEmpty, "no early notifications")
        ui.step()
        check(first == [true] && second == [true] && a.read().note == nil, "one clean completion each")
        check(worker.jobs.isEmpty && ui.jobs.isEmpty, "cache hit")

        BCDGraphicsDefaults.stamp = "b"
        check(!a.read().checked && !b.read().checked, "signature invalidated")
        worker.step()
        a.onChange = { check(false, "old scan refreshed a new visit") }
        BCDGraphicsDefaults.stamp = "c"
        check(!b.read().checked, "new signature pending")
        ui.step() // b reloads synchronously and requests the new scan
        check(first == [true] && second == [true, false] && worker.jobs.count == 1, "only b retries")
        BCDGraphicsDefaults.stamp = "b"
        check(!b.read().checked, "obsolete result was not cached")
        BCDGraphicsDefaults.stamp = "c"
        worker.step()
        ui.step()
        check(second == [true, false, true] && worker.jobs.isEmpty && ui.jobs.isEmpty, "retry completes")
        a.onChange = nil
        BCDGraphicsDefaults.enabled = false
        check(a.read().limitation == .disabled, "disabled before cache lookup")
        BCDGraphicsDefaults.enabled = true
        BCDGraphicsDefaults.available = false
        check(a.read().limitation == .unavailable && worker.jobs.isEmpty, "no folder")
        BCDGraphicsDefaults.available = true
        BCDGraphicsDefaults.complete = false
        BCDGraphicsDefaults.stamp = "partial"
        check(!a.read().checked, "not settled until the scan returns")
        worker.step()
        ui.step()
        let limited = a.read()
        check(limited.checked && limited.note == nil && limited.limitation == .partial, "partial answer")
        print("PASS launch check completion, coalescing, rebinding and changed signature")
    }
}
"""
with TemporaryDirectory(prefix="bcd-readiness-") as directory:
    src, exe = Path(directory) / "Check.swift", Path(directory) / "check"
    src.write_text(live + "\n" + core + "\n" + page_header + test)
    run(["swiftc", "-swift-version", "5", "-parse-as-library", "-O", "-j1", "-num-threads", "1",
         str(src), "-o", str(exe)], check=True)
    run([str(exe)], check=True)
