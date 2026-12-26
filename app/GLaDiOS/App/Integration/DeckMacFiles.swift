// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation

/// Preserve case and the relative links inside Steam's macOS frameworks.
/// Validate the graph before sizing any file. Create links only after the
/// regular files are complete, in dependency order, on the install volume.
struct DeckMacFiles: Sendable {
    private enum Kind: Equatable {
        case directory, file, link(String)
    }
    private struct Link: Sendable {
        let name: String
        let target: String
        let resolved: String
    }
    private let links: [Link]
    private let bundles: [String: [String]]
    private let programs: Set<String>
    private static var invalid: SteamFileError {
        .invalid("Mac 版清单中存在无效的文件路径或链接。请检查安装目录和磁盘格式。")
    }

    private static func parts(_ name: String, target: Bool = false) throws -> [String] {
        let components = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard name.utf8.count < 1024, !components.isEmpty, components.count <= 64,
              !components.contains(where: {
                  $0.isEmpty || $0.utf8.count > 255 || $0.contains(":") || $0.contains("\\") ||
                  (!target && ($0 == "." || $0 == "..")) ||
                  $0.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
              }) else { throw invalid }
        return components
    }

    // Check each component without following an old link or a broken link.
    // The installer may truncate existing regular files, never a second
    // name for a file outside the install.
    private static func present(_ url: URL, as kind: Kind) throws -> Bool {
        var status = stat()
        guard lstat(url.path, &status) == 0 else {
            guard errno == ENOENT else { throw invalid }
            return false
        }
        let type = status.st_mode & S_IFMT
        switch kind {
        case .directory: guard type == S_IFDIR else { throw invalid }
        case .file: guard type == S_IFREG, status.st_nlink == 1 else { throw invalid }
        case let .link(target):
            guard type == S_IFLNK,
                  try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == target else { throw invalid }
        }
        return true
    }

    static func checkRoot(_ root: URL) throws {
        _ = try present(root.deletingLastPathComponent(), as: .directory)
        _ = try present(root, as: .directory)
    }

    init(_ manifests: [DepotManifest], in root: URL) throws {
        try Self.checkRoot(root)
        var paths: [String: Kind] = [:]
        var aliases = [String: String]()
        let sensitive = (try? root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames) == true
        func register(_ name: String, _ kind: Kind) throws {
            if let prior = paths[name] {
                guard prior == kind else { throw Self.invalid }
                return
            }
            if !sensitive, let other = aliases.updateValue(name, forKey: name.lowercased()), other != name {
                throw Self.invalid
            }
            _ = try Self.present(root.appendingPathComponent(name), as: kind)
            paths[name] = kind
        }
        for manifest in manifests {
            for file in manifest.files {
                try Task.checkCancellation()
                let name = file.filename
                let parts = try Self.parts(name)
                var prefix = ""
                for component in parts.dropLast() {
                    prefix = prefix.isEmpty ? component : prefix + "/" + component
                    try register(prefix, .directory)
                }
                if file.flags & 0x200 != 0 {
                    guard let target = file.linkTarget, file.chunks.isEmpty else { throw Self.invalid }
                    try register(name, .link(target))
                } else {
                    guard file.linkTarget == nil else { throw Self.invalid }
                    try register(name, file.isDirectory ? .directory : .file)
                }
            }
        }

        // Follow only declared components. Resolve Versions/Current before
        // the Resources and binary links which traverse that directory.
        var visiting = Set<String>(), resolved = [String: String]()
        var ordered = [Link]()
        func resolve(_ name: String) throws -> String {
            if let path = resolved[name] { return path }
            guard visiting.count < 32, visiting.insert(name).inserted,
                  case let .link(target) = paths[name] else { throw Self.invalid }
            defer { visiting.remove(name) }
            var components = name.split(separator: "/").dropLast().map(String.init)
            for part in try Self.parts(target, target: true) {
                if !components.isEmpty, paths[components.joined(separator: "/")] != .directory { throw Self.invalid }
                if part == "." { continue }
                if part == ".." {
                    guard components.popLast() != nil else { throw Self.invalid }
                    continue
                }
                components.append(part)
                let next = components.joined(separator: "/")
                guard let entry = paths[next] else { throw Self.invalid }
                if case .link = entry {
                    components = try resolve(next).split(separator: "/").map(String.init)
                }
            }
            let path = components.joined(separator: "/")
            guard !path.isEmpty, !name.hasPrefix(path + "/") else { throw Self.invalid }
            resolved[name] = path
            ordered.append(.init(name: name, target: target, resolved: path))
            return path
        }
        for (name, kind) in paths {
            if case .link = kind { _ = try resolve(name) }
        }
        links = ordered
        // Steam can spell an app name differently in config.launch and the
        // Mac depot (e.g. Limbo.app and LIMBO.app). Only index regular
        // entries from the selected manifests, never old files on disk.
        let suffix = "/Contents/Info.plist"
        var apps = [String](), executables = Set<String>()
        for (name, kind) in paths where kind == .file {
            if name.hasSuffix(suffix) {
                let value = String(name.dropLast(suffix.count))
                if DeckMacGame.bundle(value) == value { apps.append(value) }
            } else if name.contains("/Contents/MacOS/") {
                executables.insert(name)
            }
        }
        bundles = Dictionary(grouping: apps, by: { $0.lowercased() })
        programs = executables
    }

    func application(_ requested: String, in root: URL) -> String? {
        guard DeckMacGame.bundle(requested) == requested,
              let candidates = bundles[requested.lowercased()], candidates.count == 1,
              let name = candidates.first,
              let file = DeckMacBundle.executable(in: root, bundle: name),
              programs.contains(name + "/Contents/MacOS/" + file.lastPathComponent) else { return nil }
        return name
    }

    func containsApplication(_ requested: String, in root: URL) -> Bool {
        application(requested, in: root) != nil
    }

    /// A launch preflight must never recreate missing installation files.
    func verifyLinks(in root: URL) throws {
        let base = root.resolvingSymlinksInPath()
        for link in links {
            let url = base.appendingPathComponent(link.name)
            guard try Self.present(url, as: .link(link.target)),
                  url.resolvingSymlinksInPath().path == base.appendingPathComponent(link.resolved).path
            else { throw Self.invalid }
        }
    }

    func finish(in root: URL) throws {
        guard !links.isEmpty else { return }
        let fm = FileManager.default
        let base = root.resolvingSymlinksInPath()
        for link in links {
            let url = base.appendingPathComponent(link.name)
            let file = base.appendingPathComponent(link.resolved)
            guard fm.fileExists(atPath: file.path), file.resolvingSymlinksInPath().path == file.path,
                  url.deletingLastPathComponent().resolvingSymlinksInPath().path == url.deletingLastPathComponent().path
            else { throw Self.invalid }
            if try !Self.present(url, as: .link(link.target)) {
                try fm.createSymbolicLink(atPath: url.path, withDestinationPath: link.target)
            }
            guard url.resolvingSymlinksInPath().path == file.path else { throw Self.invalid }
        }
    }
}
#endif
