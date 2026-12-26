// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation

/// EAappInstaller exits before its background service downloads, verifies
/// and switches to the new client. Only probe after a successful bootstrap.
/// Read file metadata only, never the package, service logs or account data.
struct DeckEAInstallProgress {
    private struct Snapshot: Equatable {
        var folders = [String]()
        var payload = [Int64]()
        var packageBytes: Int64 = 0
        var complete: Bool {
            folders.count == 1 && payload.count == components.count &&
                payload.allSatisfy { $0 > 0 } && packageBytes == 0
        }
    }
    private static let components = ["EASteamLauncher.exe", "EABackgroundService.exe",
                                     "EADesktop.exe", "libcef.dll"]
    private var observed: Snapshot?
    private var changed: Date?
    private var checked: Date?

    private static func snapshot(_ drive: URL) -> Snapshot {
        let fs = FileManager.default
        func metadata(_ url: URL, _ kind: FileAttributeType) -> Int64? {
            guard let a = try? fs.attributesOfItem(atPath: url.path),
                  a[.type] as? FileAttributeType == kind else { return nil }
            return (a[.size] as? NSNumber)?.int64Value ?? 0
        }
        var root = drive
        for name in ["Program Files", "Electronic Arts", "EA Desktop"] {
            root.appendPathComponent(name)
            guard metadata(root, .typeDirectory) != nil else { return Snapshot() }
        }
        guard let names = try? fs.contentsOfDirectory(atPath: root.path), names.count <= 64 else {
            return Snapshot()
        }
        var state = Snapshot()
        for name in names.sorted() {
            let item = root.appendingPathComponent(name)
            // The updater leaves its signed download beside the version
            // directories until the swap. Its name varies by client build.
            if let bytes = metadata(item, .typeRegular) {
                if bytes >= 1 << 20 { state.packageBytes = max(state.packageBytes, bytes) }
                continue
            }
            guard metadata(item, .typeDirectory) != nil else { continue }
            let client: URL
            if name == "EA Desktop" {
                client = item
            } else {
                guard name.first?.isNumber == true, name.contains("."),
                      name.allSatisfy({ $0.isNumber || ".-".contains($0) }) else { continue }
                client = item.appendingPathComponent("EA Desktop")
                guard metadata(client, .typeDirectory) != nil else { continue }
            }
            let sizes = components.map { metadata(client.appendingPathComponent($0), .typeRegular) ?? 0 }
            // An empty mount point may coexist with the version directory.
            if name == "EA Desktop", !sizes.contains(where: { $0 > 0 }) { continue }
            state.folders.append(name)
            state.payload.append(contentsOf: sizes)
        }
        return state
    }

    /// The normal registry-flush countdown starts with a stable payload.
    /// A later download or directory change invalidates the offer. Never
    /// report success because an installer stayed quiet for a long time.
    mutating func pending(drive: URL, now: Date, finishedAt: inout Date?) -> String? {
        if checked.map({ !(0..<1).contains(now.timeIntervalSince($0)) }) ?? true {
            let next = Self.snapshot(drive)
            if next != observed || (checked ?? now) > now {
                changed = now
                observed = next
            }
            checked = now
        }
        let age = now.timeIntervalSince(changed ?? now)
        if observed?.complete == true, age >= 8 {
            finishedAt = changed
            return nil
        }
        finishedAt = nil
        if age >= 180 {
            return "EA app 安装状态已超过 3 分钟没有变化。请打开 Windows 桌面查看是否有提示。若安装中断，可在游戏详情的「首次安装」中选择下次重新运行。"
        }
        if let bytes = observed?.packageBytes, bytes > 0 {
            return "EA app 正在下载或处理更新，当前安装包约 \(bytes / 1_000_000) MB。请保持 GLaDiOS 打开。"
        }
        return "EA app 正在准备启动器和后台服务。完成更新前请保持 GLaDiOS 打开。"
    }
}
#endif
