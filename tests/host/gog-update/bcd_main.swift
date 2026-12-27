// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.
// Host test for GOG's DLC, update and repair in BCD (tests/host/check-gog-update.py). Synthetic data only; GOG is never contacted.
// Modified 2026-12-27 for GLaDiOS: check GOG game and dependency overlays, retained bytes and pending plans when resuming.

import CryptoKit
import Foundation

var failures = 0
func check(_ ok: Bool, _ label: String) { print((ok ? "PASS: " : "FAIL: ") + label); if !ok { failures += 1 } }

func md5(_ data: Data) -> String { Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined() }
func hash(_ c: Character) -> String { String(repeating: c, count: 32) }

/// A chunk of a manifest for the bytes `data`: its MD5 as GOG states it, and a made-up compressed MD5 (the plan never reads the bytes).
func chunk(_ data: Data, packed n: Int) -> [String: Any] {
    ["md5": md5(data), "size": data.count, "compressedMd5": String(format: "%032x", n), "compressedSize": max(1, data.count / 2)]
}
func file(_ path: String, _ pieces: [Data], packed: Int, extra: [String: Any] = [:]) -> [String: Any] {
    var item: [String: Any] = ["type": "DepotFile", "path": path, "chunks": pieces.enumerated().map { chunk($1, packed: packed + $0) }]
    for (k, v) in extra { item[k] = v }
    return item
}
func depot(_ items: [[String: Any]]) -> [String: Any] { ["depot": ["items": items], "version": 2] }
func bytes(_ text: String) -> Data { Data(text.utf8) }

// ---- identity and the files' reading ----------------------------------------------------------
let a1 = bytes("hello "), a2 = bytes("world")
check(BCDGOGUpdate.identity(ofItem: file("a", [a1, a2], packed: 100)) == "chunks:\(md5(a1)),\(md5(a2))", "identity: the MD5s of the chunks in order")
check(BCDGOGUpdate.identity(ofItem: file("a", [a1], packed: 100, extra: ["md5": "ABCDEF"])) == "md5:abcdef", "identity: the whole-file digest first")
check(BCDGOGUpdate.identity(ofItem: ["type": "DepotFile", "path": "a", "chunks": [], "sfcRef": ["offset": 0, "size": 3]]) == nil, "identity: nothing for a file only in the container")
check(BCDGOGUpdate.identity(ofItem: ["type": "DepotFile", "path": "a", "chunks": [["size": 1]]]) == nil, "identity: nothing for a chunk with no MD5")
let ids = BCDGOGUpdate.identities(ofDepot: depot([file("Bin\\Game.exe", [a1], packed: 1), file("setup.exe", [a1], packed: 2, extra: ["flags": ["support"]]),
                                                    ["type": "DepotDirectory", "path": "x"]]))
check(ids.count == 1 && ids["bin/game.exe"] == .some("chunks:\(md5(a1))"), "identities: folded paths, support files and folders left out")

let fm = FileManager.default
let work = fm.temporaryDirectory.appendingPathComponent("gog-update-bcd-\(getpid())")
try? FileManager.default.removeItem(at: work)   // start empty: exit() skips defer, so a folder with a reused process id may be left
try? fm.createDirectory(at: work, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: work) }
let folder = work.appendingPathComponent("Game")
try? fm.createDirectory(at: folder.appendingPathComponent("Data"), withIntermediateDirectories: true)
try! (a1 + a2).write(to: folder.appendingPathComponent("Data/Pak.bin"))
func facts(_ path: String, _ pieces: [Data], digest: BCDDigest? = nil, chunked: Bool = true) -> BCDGOGFileFacts {
    BCDGOGFileFacts(path: path, size: Int64(pieces.reduce(0) { $0 + $1.count }), digest: digest,
                    chunks: chunked ? pieces.map { BCDContentChunk(locator: md5($0), group: "1", fetchSize: 1, size: Int64($0.count), fetchDigest: nil, digest: BCDDigest(.md5, md5($0)), codec: .zlib) } : [],
                    identity: nil)
}
let real = folder.appendingPathComponent("Data/Pak.bin")
var readBytes: Int64 = 0
check(BCDGOGUpdate.matches(real, facts("Data/Pak.bin", [a1, a2])) { readBytes += $0 } == true && readBytes == 11, "matches: every chunk's MD5 agrees (the file is read once: \(readBytes) bytes)")
check(!BCDGOGUpdate.matches(real, facts("Data/Pak.bin", [a1, bytes("worlD")])), "matches: a changed byte is found")
check(!BCDGOGUpdate.matches(real, facts("Data/Pak.bin", [a1])), "matches: another size")
check(!BCDGOGUpdate.matches(folder.appendingPathComponent("Data/none.bin"), facts("Data/none.bin", [a1])), "matches: a missing file")
check(BCDGOGUpdate.matches(real, facts("Data/Pak.bin", [a1, a2], digest: BCDDigest(.md5, md5(a1 + a2)), chunked: false)), "matches: the whole-file digest when there are no chunk MD5s")
check(!BCDGOGUpdate.matches(real, facts("Data/Pak.bin", [a1, a2], digest: BCDDigest(.md5, hash("0")), chunked: false)), "matches: a wrong whole-file digest")
check(!BCDGOGUpdate.matches(real, facts("Data/Pak.bin", [a1, a2], chunked: false)), "matches: nothing to compare with: the file is downloaded again")
try? fm.createSymbolicLink(at: folder.appendingPathComponent("link.bin"), withDestinationURL: real)
check(!BCDGOGUpdate.matches(folder.appendingPathComponent("link.bin"), facts("link.bin", [a1, a2])) && BCDGOGUpdate.existing("link.bin", in: folder) == nil, "a symbolic link is not a file of the game")
check(BCDGOGUpdate.existing("data/PAK.BIN", in: folder)?.lastPathComponent == "Pak.bin" && BCDGOGUpdate.existing("Data", in: folder) == nil
      && BCDGOGUpdate.existing("Data/Missing.bin", in: folder) == nil, "existing: letter case is free; a folder or a missing file is nil")

// ---- merging ---------------------------------------------------------------------------------------
do {
    var builder = try BCDContentPlanBuilder(key: .init(store: "gog", id: "1"), title: "T", version: "2", folder: "Game")
    for (path, data) in [("data/pak.bin", bytes("NEWPAK")), ("New/Deep/x.dat", bytes("xyz")), ("Root.txt", bytes("r"))] {
        let i = try builder.addFile(path, size: Int64(data.count), digest: nil)
        let c = try builder.addChunk(BCDContentChunk(locator: md5(data), group: "1", fetchSize: 1, size: Int64(data.count), fetchDigest: nil, digest: nil, codec: .zlib))
        try builder.addPart(chunk: c, chunkOffset: 0, length: Int64(data.count), file: i, fileOffset: 0)
    }
    let plan = try builder.build()
    let stage = work.appendingPathComponent("stage")
    for file in plan.files {
        let url = stage.appendingPathComponent(file.path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: Int(file.size)).write(to: url)
    }
    try bytes("old").write(to: folder.appendingPathComponent("Gone.txt"))
    try fm.createDirectory(at: folder.appendingPathComponent("OLD"), withIntermediateDirectories: true)
    try bytes("old").write(to: folder.appendingPathComponent("OLD/Dead.dll"))
    let merged = try BCDGOGUpdate.merge(plan, stage: stage, into: folder, remove: ["gone.txt", "old/dead.dll", "not/there.txt"])
    check(merged == BCDGOGUpdate.MergeResult(replaced: 1, added: 2, removed: 2), "merge: one file replaced, two added, two removed (a file that is not there is no error): \(merged)")
    check((try? fm.contentsOfDirectory(atPath: folder.path))?.contains("Data") == true && (try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent("Data").path)) == ["Pak.bin"]
          && (try? Data(contentsOf: folder.appendingPathComponent("Data/Pak.bin")))?.count == 6, "merge: the device's spelling of a folder and file that exist is kept (a listing shows it: this Mac's disk ignores letter case), the new bytes are in it")
    check(fm.fileExists(atPath: folder.appendingPathComponent("New/Deep/x.dat").path) && fm.fileExists(atPath: folder.appendingPathComponent("Root.txt").path)
          && !fm.fileExists(atPath: folder.appendingPathComponent("Gone.txt").path) && !fm.fileExists(atPath: folder.appendingPathComponent("OLD/Dead.dll").path),
          "merge: new folders made, removed files gone")
    check(!fm.fileExists(atPath: stage.appendingPathComponent("Root.txt").path), "merge: the staged files moved (a rename each)")
    // a file where a folder is
    try bytes("f").write(to: folder.appendingPathComponent("Blocker"))
    var clash = try BCDContentPlanBuilder(key: .init(store: "gog", id: "1"), title: "T", version: "3", folder: "Game")
    let i = try clash.addFile("Blocker/inside.txt", size: 1, digest: nil)
    let c = try clash.addChunk(BCDContentChunk(locator: md5(bytes("z")), group: "1", fetchSize: 1, size: 1, fetchDigest: nil, digest: nil, codec: .zlib))
    try clash.addPart(chunk: c, chunkOffset: 0, length: 1, file: i, fileOffset: 0)
    let clashPlan = try clash.build()
    let stage2 = work.appendingPathComponent("stage2")
    try fm.createDirectory(at: stage2.appendingPathComponent("Blocker"), withIntermediateDirectories: true)
    try bytes("z").write(to: stage2.appendingPathComponent("Blocker/inside.txt"))
    do { _ = try BCDGOGUpdate.merge(clashPlan, stage: stage2, into: folder, remove: []); check(false, "merge: a file where a folder is needed is refused") }
    catch { check(error as? BCDContentError == .pathClash && (try? Data(contentsOf: folder.appendingPathComponent("Blocker"))) == bytes("f"), "merge: a file where a folder is needed is refused and left alone") }
    // a missing staged file
    let stage3 = work.appendingPathComponent("stage3")
    try fm.createDirectory(at: stage3, withIntermediateDirectories: true)
    do { _ = try BCDGOGUpdate.merge(plan, stage: stage3, into: folder, remove: []); check(false, "merge: a staged file that is not there is an error") }
    catch { check(true, "merge: a staged file that is not there is an error, nothing is made up") }
} catch {
    check(false, "merge: \(error)")
}

// ---- planning an update, a repair and DLC ---------------------------------------------------------
let X1 = bytes("game-exe-bytes"), P1 = bytes("pak-part-one"), P2 = bytes("pak-part-two"), P3 = bytes("pak-part-three-NEW")
let N1 = bytes("added-in-78"), R1 = bytes("readme"), E1 = bytes("dlc-extra-pak"), G1 = bytes("gone-dll")
let oldDepot = depot([file("Bin\\Game.exe", [X1], packed: 100), file("Data\\Pak.bin", [P1, P2], packed: 200), file("Docs\\readme.txt", [R1], packed: 300),
                      file("Old\\Gone.dll", [G1], packed: 400)])
let newDepot = depot([file("Bin\\Game.exe", [X1], packed: 100), file("Data\\Pak.bin", [P1, P3], packed: 210), file("New\\Added.dat", [N1], packed: 500),
                      file("Docs\\readme.txt", [R1], packed: 300)])
let dlcDepot = depot([file("DLC\\Extra.pak", [E1], packed: 600)])
let linkName = "https://cdn.gog.com/content-system/v2/meta/aa/bb/build78"
let buildJSON: [String: Any] = [
    "version": 2, "baseProductId": "1234567890", "buildId": "78", "installDirectory": "Game",
    "depots": [["manifest": hash("b"), "productId": "1234567890", "languages": ["*"], "size": 100],
               ["manifest": hash("c"), "productId": "555", "languages": ["*"], "size": 20],
               ["manifest": hash("d"), "productId": "777", "languages": ["fr-FR"], "size": 20]],
]
final class Net: @unchecked Sendable {
    let lock = NSLock()
    var asked: [String] = []
    var failing: Set<String> = []
    var owned: [String: Any] = ["owned": [1234567890, 555, "777"]]
    var builds: [String: Any] = ["items": [["build_id": "78", "generation": 2, "branch": NSNull(), "version_name": "1.1", "link": linkName]]]
    func answer(_ url: URL, _ signedIn: Bool) async throws -> [String: Any] {
        let key = url.absoluteString
        lock.withLock { asked.append(key) }
        if failing.contains(where: { key.hasSuffix($0) || key.contains($0) }) { throw URLError(.timedOut) }
        if key == linkName { return buildJSON }
        if key.hasSuffix(hash("a")) { return oldDepot }
        if key.hasSuffix(hash("b")) { return newDepot }
        if key.hasSuffix(hash("c")) { return dlcDepot }
        if key.hasSuffix(hash("d")) { return depot([]) }
        if key == BCDGOGContent.ownedURL.absoluteString { return owned }
        if key.contains("/builds") { return builds }
        throw BCDGOGError.badReply("unexpected " + key)
    }
}
func planKey(_ id: String = "1234567890") -> BCDContentKey { .init(store: "gog", id: id) }
let build78 = BCDGOGBuild(id: "78", version: "1.1", link: URL(string: linkName)!)

// The game as installed from build 77: Game.exe's bytes are NOT the manifest's (same size), the pak is the old one, Gone.dll only the old build had.
let installed = work.appendingPathComponent("installed")
func lay(_ files: [(String, Data)]) {
    try? fm.removeItem(at: installed)
    for (path, data) in files {
        let url = installed.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data.write(to: url)
    }
}

// The recorded size covers the same files as a fresh install, even when the download is empty.
do {
    let game = bytes("game"), app = bytes("sample"), script = bytes("trial"), runtime = bytes("library")
    let support = ["flags": ["support"]]
    let items = depot([file("Game.bin", [game], packed: 1),
                       file("app\\Extra.cfg", [app], packed: 2, extra: support),
                       file("app/EXTRA.cfg", [app], packed: 3, extra: support),
                       file("goggame-1234567890.script", [script], packed: 4, extra: support),
                       file("ignored.dat", [R1], packed: 5, extra: support)])
    var manifest = buildJSON
    manifest["dependencies"] = ["Mini", "DirectX", "Incomplete"]
    let repository: [[String: Any]] = [
        ["dependencyId": "Mini", "manifest": hash("e"), "size": 999],
        ["dependencyId": "DirectX", "manifest": hash("f"), "size": 777],
        ["dependencyId": "Incomplete", "manifest": hash("a"), "executable": ["path": "missing.exe"]]
    ]
    func sizePlan(_ current: BCDGOGContent.Current?, replace: Bool = false) async throws -> (plan: BCDContentPlan, info: BCDGOGPlanInfo) {
        try await BCDGOGContent.plan(planKey(), title: "Game", build: build78, preferred: [], containers: false,
                                     redistributables: true, current: current) { url, _ in
            if url == build78.link { return manifest }
            if url == BCDGOGContent.repositoryURL { return ["repository_manifest": "https://cdn.gog.com/repo"] }
            if url.lastPathComponent == "repo" { return ["depots": repository] }
            if url.lastPathComponent == hash("b") { return items }
            if url.lastPathComponent == hash("9") {
                // Previously ordinary files now supplied by support data or a dependency.
                return depot([file("EXTRA.cfg", [app], packed: 2), file("lib\\R.bin", [runtime], packed: 7),
                              file("leftover.bin", [R1], packed: 6), file("Gone.dll", [G1], packed: 8)])
            }
            if url.lastPathComponent == hash("a") { return depot([file("leftover.bin", [R1], packed: 6)]) }
            if url.lastPathComponent == hash("e") {
                var files = [file("Lib\\r.bin", [runtime], packed: 7), file("lib/R.bin", [runtime], packed: 8)]
                if replace { files.append(file("extra.CFG", [bytes("new")], packed: 9)) }
                return depot(files)
            }
            throw BCDGOGError.badReply("unexpected fixture")
        }
    }
    let migrated = BCDGOGContent.Current(kind: .update, folder: installed, oldDepots: [hash("9")], language: "en-US")
    for bytesChanged in [false, true] {
        lay([("Extra.cfg", bytesChanged ? G1 : app), ("Lib/r.bin", bytesChanged ? G1 : runtime),
             ("leftover.bin", R1), ("Gone.dll", G1)])
        let result = try await sizePlan(migrated)
        check(result.info.removed == ["gone.dll", "leftover.bin"] && result.info.installBytes == 22,
              "update: keep support and accepted dependency paths after a role change, changed=\(bytesChanged)")
    }
    let fresh = try await sizePlan(nil)
    check(fresh.plan.totalBytes == 22 && fresh.info.installBytes == 22 && fresh.info.setupNotes?.map(\.id) == ["DirectX", "Incomplete"],
          "install size uses accepted files once, ignoring repository estimates and skipped dependencies")
    for kind in [BCDGOGJobKind.update, .repair] {
        let current = BCDGOGContent.Current(kind: kind, folder: installed, oldDepots: fresh.info.depots, language: fresh.info.language)
        lay([("Game.bin", game), ("Extra.cfg", app), ("goggame-1234567890.script", script), ("Lib/r.bin", runtime),
             ("ignored.dat", R1), ("leftover.bin", R1)])
        let kept = try await sizePlan(current)
        check(kept.plan.files.isEmpty && kept.info.installBytes == fresh.plan.totalBytes && kept.info.setupNotes == fresh.info.setupNotes,
              "\(kind): retained support, script and runtime count once, a rejected dependency contributes nothing")
        let replaced = try await sizePlan(current, replace: true)
        check(replaced.plan.totalBytes == 3 && replaced.info.installBytes == 19,
              "\(kind): a staged replacement takes the place of a retained file at the same folded path")
        lay([("Game.bin", game), ("Extra.cfg", bytes("broken")), ("Lib/r.bin", runtime)])
        let partial = try await sizePlan(current)
        check(partial.plan.totalBytes == 11 && partial.info.installBytes == fresh.plan.totalBytes,
              "\(kind): only changed and missing support files are staged, the installed size stays complete")
    }
} catch {
    check(false, "install size: \(error)")
}

// An installed dependency can supersede an earlier write, within one list or across lists.
do {
    let first = file("Data\\Locale.bin", [bytes("START")], packed: 810)
    let last = file("data/LOCALE.BIN", [bytes("LAST")], packed: 811)
    var manifest = buildJSON
    manifest["dependencies"] = ["First", "Mini"]
    func dependencies(_ current: BCDGOGContent.Current?, together: Bool = false, reject: Bool = false,
                      middle: [String: Any]? = nil) async throws
        -> (plan: BCDContentPlan, info: BCDGOGPlanInfo) {
        var mini: [String: Any] = ["dependencyId": "Mini", "manifest": hash("f")]
        if reject { mini["executable"] = ["path": "missing.exe"] }
        var build = manifest
        if together { build["dependencies"] = ["Mini"] }
        var lists: [[String: Any]] = [["dependencyId": "First", "manifest": hash("e")], mini]
        if middle != nil {
            build["dependencies"] = ["First", "Mini", "After"]
            lists.append(["dependencyId": "After", "manifest": hash("3")])
        }
        return try await BCDGOGContent.plan(planKey(), title: "Game", build: build78, preferred: [], containers: false,
                                            redistributables: true, current: current) { url, _ in
            if url == build78.link { return build }
            if url == BCDGOGContent.repositoryURL { return ["repository_manifest": "https://cdn.gog.com/repo"] }
            if url.lastPathComponent == "repo" { return ["depots": lists] }
            if url.lastPathComponent == hash("b") { return depot([]) }
            if url.lastPathComponent == hash("e") { return depot([first]) }
            if url.lastPathComponent == hash("f") { return middle ?? depot(together ? [first, last] : [last]) }
            if url.lastPathComponent == hash("3") {
                return depot([file("Next/B.bin", [bytes("LAST")], packed: 811), file("Next/A.bin", [bytes("START")], packed: 810)])
            }
            throw BCDGOGError.badReply("unexpected depot")
        }
    }
    let fresh = try await dependencies(nil)
    check(fresh.plan.chunks.map { $0.digest?.hex } == [md5(bytes("LAST"))], "install: the last dependency wins")
    lay([("Data/Locale.bin", bytes("LAST"))])
    for kind in [BCDGOGJobKind.update, .repair] {
        let current = BCDGOGContent.Current(kind: kind, folder: installed, oldDepots: fresh.info.depots, language: fresh.info.language)
        for together in [false, true] {
            let kept = try await dependencies(current, together: together)
            check(kept.plan.files.isEmpty && kept.plan.directories.isEmpty && kept.info.installBytes == 4 && kept.info.setupNotes == [],
                  "\(kind): a matching last dependency cancels an earlier write (same list: \(together))")
        }
        let folders = depot([last, ["type": "DepotDirectory", "path": "NEXT/Empty"]])
        let spelled = try await dependencies(current, middle: folders)
        check(spelled.plan.directories == ["NEXT", "NEXT/Empty"] && spelled.plan.files.map(\.path) == ["NEXT/B.bin", "NEXT/A.bin"],
              "\(kind): a matched dependency's explicit folder still supplies the spelling of later files")
        let container = ["chunks": [chunk(bytes("START"), packed: 810)]]
        let ordered = try await dependencies(current, middle: ["depot": ["items": [last], "smallFilesContainer": container]])
        check(ordered.plan.chunks.map { $0.digest?.hex } == [md5(bytes("START")), md5(bytes("LAST"))],
              "\(kind): a matched dependency's container still registers shared chunks in order")
        let failed = try await dependencies(current, reject: true)
        check(failed.plan.chunks.map { $0.digest?.hex } == [md5(bytes("START"))] && failed.info.installBytes == 5
              && failed.info.setupNotes?.map(\.id) == ["Mini"], "\(kind): a rejected dependency cannot cancel an earlier write")
    }
} catch {
    check(false, "dependency order: \(error)")
}

let tampered = Data(repeating: 0x5A, count: X1.count)
lay([("bin/game.exe", tampered), ("Data/Pak.bin", P1 + P2), ("Docs/readme.txt", R1), ("Old/Gone.dll", G1)])

func run(_ kind: BCDGOGJobKind, owned: Set<String>, net: Net, old: [String] = [hash("a")], language: String = "en-US", preferred: [String] = ["en-US"],
         report: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }) async throws -> (plan: BCDContentPlan, info: BCDGOGPlanInfo) {
    try await BCDGOGContent.plan(planKey(), title: "Game", build: build78, preferred: preferred, containers: false, ownedDLC: owned,
                                 current: .init(kind: kind, folder: installed, oldDepots: old, language: language, report: report), fetch: { try await net.answer($0, $1) })
}

// A later selected depot replaces the same path even if that copy is already on disk.
do {
    let base = file("Docs\\Readme.txt", [bytes("common")], packed: 801)
    let localized = file("docs/readme.TXT", [R1], packed: 802)
    let neutral = ["manifest": hash("b"), "productId": planKey().id, "languages": ["*"]] as [String: Any]
    let language = ["manifest": hash("c"), "productId": planKey().id, "languages": ["zh-Hans"]] as [String: Any]
    func overlay(_ current: BCDGOGContent.Current?, reverse: Bool = false, languageOnly: Bool = false,
                 dependency: [String: Any]? = nil) async throws -> (plan: BCDContentPlan, info: BCDGOGPlanInfo) {
        var manifest = buildJSON
        manifest["depots"] = languageOnly ? [language] : (reverse ? [language, neutral] : [neutral, language])
        if dependency != nil { manifest["dependencies"] = ["Mini"] }
        return try await BCDGOGContent.plan(planKey(), title: "Game", build: build78, preferred: ["zh-Hans"], containers: false,
                                            redistributables: dependency != nil, current: current) { url, _ in
            if url == build78.link { return manifest }
            if url == BCDGOGContent.repositoryURL { return ["repository_manifest": "https://cdn.gog.com/repository.json"] }
            if url.lastPathComponent == "repository.json", let dependency { return ["depots": [dependency]] }
            if url.lastPathComponent == hash("f") { return depot([base]) }
            if url.lastPathComponent == hash("b") { return depot([base]) }
            if url.lastPathComponent == hash("c") { return depot([localized]) }
            if url.lastPathComponent == hash("e") { return depot([base, localized]) }
            throw BCDGOGError.badReply("unexpected depot")
        }
    }
    let fresh = try await overlay(nil)
    check(fresh.plan.chunks.map { $0.digest?.hex } == [md5(R1)], "install: the later language depot overlays the base")
    for kind in [BCDGOGJobKind.repair, .update] {
        let current = BCDGOGContent.Current(kind: kind, folder: installed, oldDepots: fresh.info.depots, language: fresh.info.language)
        let kept = try await overlay(current)
        check(kept.plan.files.isEmpty && kept.plan.chunks.isEmpty && kept.info.installBytes == fresh.plan.totalBytes,
              "\(kind): the installed overlay leaves no base download and counts once")
        let reversed = try await overlay(current, reverse: true)
        check(reversed.plan.chunks.map { $0.digest?.hex } == [md5(bytes("common"))] && reversed.info.installBytes == fresh.plan.totalBytes,
              "\(kind): reversing the depot order changes the overlay to the base file")
    }
    // An older update may have left the equal-sized base file behind. Even if only the
    // language file remains in the new build, its old manifest entry cannot vouch for the bytes.
    let installedFile = installed.appendingPathComponent("Docs/readme.txt")
    try bytes("common").write(to: installedFile)
    defer { try? R1.write(to: installedFile) }
    for old in [fresh.info.depots, [hash("e")]] {
        let current = BCDGOGContent.Current(kind: .update, folder: installed, oldDepots: old, language: fresh.info.language)
        let upgrade = try await overlay(current, languageOnly: true)
        check(upgrade.plan.chunks.map { $0.digest?.hex } == [md5(R1)] && upgrade.info.removed == [],
              "update: replace a stale overlay from \(old.count) old depot(s) when the base entry disappears")
    }
    // A matching dependency must still win over the pending language file, but only if accepted.
    let update = BCDGOGContent.Current(kind: .update, folder: installed, oldDepots: fresh.info.depots, language: fresh.info.language)
    var runtime: [String: Any] = ["dependencyId": "Mini", "manifest": hash("f")]
    let accepted = try await overlay(update, dependency: runtime)
    check(accepted.plan.chunks.map(\.group) == [BCDGOGContent.redistGroup], "update: a dependency overrides a staged overlay")
    runtime["executable"] = ["path": "missing.exe"]
    let rejected = try await overlay(update, dependency: runtime)
    check(rejected.plan.chunks.map { $0.digest?.hex } == [md5(R1)] && rejected.info.setupNotes?.map(\.id) == ["Mini"],
          "update: a rejected dependency leaves the language overlay intact")
} catch {
    check(false, "overlay: \(error)")
}

do {
    // An update compares the two builds' file lists and does not read the disk: Game.exe is the same in both, so it stays out although its bytes on the disk are wrong.
    let net = Net()
    let up = try await run(.update, owned: ["555"], net: net)
    check(up.plan.files.map(\.path).sorted() == ["DLC/Extra.pak", "Data/Pak.bin", "New/Added.dat"], "update: the changed pak, the added file and the DLC's file: \(up.plan.files.map(\.path))")
    check(up.info.kind == .update && up.info.dlc == ["555"] && up.info.removed == ["old/gone.dll"], "update: the info says the DLC chosen and the one file the new build no longer has: \(up.info.removed ?? [])")
    let allBytes = [X1, P1 + P3, N1, R1, E1].reduce(0) { $0 + $1.count }
    check(up.info.installBytes == Int64(allBytes), "update: the size the game takes afterwards counts the files left out of the plan: \(up.info.installBytes ?? -1) of \(allBytes)")
    check(net.asked.contains { $0.hasSuffix(hash("a")) }, "update: the installed build's file list was read")

    // A repair reads the disk: the tampered Game.exe and the old pak come back, the missing files too, the right readme does not.
    var seenReports: [Int64] = []
    let reportLock = NSLock()
    let rep = try await run(.repair, owned: ["555"], net: Net(), report: { done, _ in reportLock.withLock { seenReports.append(done) } })
    check(rep.plan.files.map(\.path).sorted() == ["Bin/Game.exe", "DLC/Extra.pak", "Data/Pak.bin", "New/Added.dat"] && rep.info.removed == nil,
          "repair: every file that is missing or wrong, none that is right (the readme stays out), nothing removed: \(rep.plan.files.map(\.path))")
    check(!seenReports.isEmpty && seenReports == seenReports.sorted(), "repair: progress is reported while the files are read (\(seenReports.last ?? 0) bytes)")

    // Build 663: a support app/ file at the path of a game file the disk has right is not laid over it in a repair (an install keeps the
    // game's file too, through addSupportFiles' own test).
    let supportDepot = depot([file("Bin\\Game.exe", [X1], packed: 100), file("Data\\Pak.bin", [P1, P3], packed: 210), file("New\\Added.dat", [N1], packed: 500),
                              file("Docs\\readme.txt", [R1], packed: 300),
                              file("app\\Docs\\readme.txt", [bytes("a-support-readme")], packed: 700, extra: ["flags": ["support"]])])
    let supportNet = Net()
    let sup = try await BCDGOGContent.plan(planKey(), title: "Game", build: build78, preferred: ["en-US"], containers: false, ownedDLC: [],
                                           current: .init(kind: .repair, folder: installed, oldDepots: [], language: "en-US"),
                                           fetch: { url, signedIn in url.absoluteString.hasSuffix(hash("b")) ? supportDepot : try await supportNet.answer(url, signedIn) })
    check(!sup.plan.files.map(\.path).contains("Docs/readme.txt") && sup.info.supportFiles >= 1,
          "repair: a support app/ file never goes over a game file the disk has right: \(sup.plan.files.map(\.path))")

    // An update whose old file lists cannot be read checks every file as a repair does.
    let blind = Net()
    blind.failing = [hash("a")]
    let fallback = try await run(.update, owned: ["555"], net: blind)
    check(fallback.plan.files.map(\.path).sorted() == ["Bin/Game.exe", "DLC/Extra.pak", "Data/Pak.bin", "New/Added.dat"] && fallback.info.removed == nil,
          "update without the old file lists: every file is checked against the disk, nothing is removed: \(fallback.plan.files.map(\.path))")

    // The installed language is kept: a French DLC depot is not taken, and an installed de-DE stays de-DE although the device prefers en-US.
    var langDepots = buildJSON
    langDepots["depots"] = [["manifest": hash("b"), "productId": "1234567890", "languages": ["*"]],
                            ["manifest": hash("d"), "productId": "1234567890", "languages": ["de-DE"]],
                            ["manifest": hash("c"), "productId": "1234567890", "languages": ["en-US"]]]
    let german = Net()
    let kept = try await BCDGOGContent.plan(planKey(), title: "Game", build: build78, preferred: ["en-US"], containers: false, ownedDLC: [],
                                            current: .init(kind: .repair, folder: installed, oldDepots: [], language: "de-DE"),
                                            fetch: { url, signedIn in url.absoluteString == linkName ? langDepots : try await german.answer(url, signedIn) })
    check(kept.info.language == "de-DE" && !kept.info.depots.contains(hash("c")), "an update or a repair keeps the installed language: \(kept.info.language), \(kept.info.depots.count) depot(s)")

    // A fresh install with DLC: the owned DLC's depot is in the plan, a DLC with another language list is not, and its chunks are its own group.
    let fresh = try await BCDGOGContent.plan(planKey(), title: "Game", build: build78, preferred: ["en-US"], containers: false, ownedDLC: ["555", "777", "999"], fetch: { try await Net().answer($0, $1) })
    check(fresh.info.kind == .install && fresh.info.dlc == ["555"] && fresh.plan.files.map(\.path).contains("DLC/Extra.pak")
          && fresh.plan.chunks.filter { $0.group == "555" }.count == 1, "install: the owned DLC with a depot for this language comes with the game, its chunks are served by its own product: dlc=\(fresh.info.dlc ?? [])")
    let alone = try await BCDGOGContent.plan(planKey(), title: "Game", build: build78, preferred: ["en-US"], containers: false, fetch: { try await Net().answer($0, $1) })
    check(alone.info.dlc == [] && !alone.plan.files.map(\.path).contains("DLC/Extra.pak"), "install without the owned list: the game alone, as before")
    check(fresh.info.removed == nil && fresh.info.installBytes == fresh.plan.totalBytes, "install: nothing removed, the size is the plan's")

    // Old pending records have no plan identity. The earliest ones also have no kind.
    var legacy = fresh.info
    legacy.kind = nil
    let decoded = try JSONDecoder().decode(BCDGOGPlanInfo.self, from: JSONEncoder().encode(legacy))
    check(decoded.matches(fresh.plan) && fresh.info.matches(fresh.plan), "resume: older full installs keep their plans")
    for job in [up, rep] {
        var pending = job.info
        check(!pending.matches(job.plan), "resume: an older update or repair needs a fresh comparison")
        pending.plannedIdentity = job.plan.identity
        let saved = try JSONDecoder().decode(BCDGOGPlanInfo.self, from: JSONEncoder().encode(pending))
        check(saved.matches(job.plan) && !saved.matches(fresh.plan), "resume: a new pending record cannot vouch for another plan of the same build")
        pending.buildID = "77"
        check(!pending.matches(job.plan), "resume: reject metadata for another build")
        pending = saved
        pending.productID = "555"
        check(!pending.matches(job.plan), "resume: reject metadata for another product")
    }

    // The owned list.
    check(BCDGOGContent.parseOwned(["owned": [1234567890, "555", "x1", 0.5, "123456789012345678901"]]) == ["1234567890", "555"], "the owned list: numbers or strings, only product ids")
    let bad = Net()
    bad.failing = ["user/data/games"]
    let ownedFetch: BCDGOGContent.Fetch = { try await bad.answer($0, $1) }
    check((try await BCDGOGContent.owned(fetch: ownedFetch, required: false)).isEmpty, "install: an owned list that cannot be read is the game alone")
    var refused = false
    do { _ = try await BCDGOGContent.owned(fetch: ownedFetch, required: true) } catch { refused = true }
    check(refused, "update and repair: an owned list that cannot be read stops them (a DLC's files must not be taken for removed ones)")

    // Is there an update?
    let avail = Net()
    let newer = try await BCDGOGContent.available(product: "1234567890", buildID: "77", depots: [hash("a")], language: "en-US", dlc: true, fetch: { try await avail.answer($0, $1) })
    check(newer == BCDGOGContent.Available(buildID: "78", version: "1.1", dlc: [], newerBuild: true), "a newer build is an update (no further call)")
    let dlcOnly = try await BCDGOGContent.available(product: "1234567890", buildID: "78", depots: [hash("b")], language: "en-US", dlc: true, fetch: { try await avail.answer($0, $1) })
    check(dlcOnly == BCDGOGContent.Available(buildID: "78", version: "1.1", dlc: ["555"], newerBuild: false), "the same build with an owned DLC the game lacks is an update: \(String(describing: dlcOnly))")
    let have = try await BCDGOGContent.available(product: "1234567890", buildID: "78", depots: [hash("b"), hash("c")], language: "en-US", dlc: true, fetch: { try await avail.answer($0, $1) })
    check(have == nil, "…and not once the DLC is installed")
    let off = try await BCDGOGContent.available(product: "1234567890", buildID: "78", depots: [hash("b")], language: "en-US", dlc: false, fetch: { try await avail.answer($0, $1) })
    check(off == nil, "…nor with DLC off")
    avail.owned = ["owned": [1234567890]]
    let none = try await BCDGOGContent.available(product: "1234567890", buildID: "78", depots: [hash("b")], language: "en-US", dlc: true, fetch: { try await avail.answer($0, $1) })
    check(none == nil, "the same build, nothing owned beyond the game: no update")

    // finishUpdate: the record takes the new build.
    let root = work.appendingPathComponent("root")
    BCDInstallRoot.hostDrive = { _ in root }
    let gameFolder = root.appendingPathComponent("GOG Games/Game")
    try fm.createDirectory(at: gameFolder.appendingPathComponent("Data"), withIntermediateDirectories: true)
    try (P1 + P2).write(to: gameFolder.appendingPathComponent("Data/Pak.bin"))
    try G1.write(to: gameFolder.appendingPathComponent("Gone.dll"))
    let stage = work.appendingPathComponent("stage-up")
    for f in up.plan.files {
        let url = stage.appendingPathComponent(f.path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: Int(f.size)).write(to: url)
    }
    var info = up.info
    info.removed = ["gone.dll"]
    let record = BCDGOGInstallRecord(productID: "1234567890", title: "Game", buildID: "77", versionName: "1.0", language: "en-US",
                                     root: BCDInstallRoot(drive: "C", folder: "GOG Games"), folder: "Game", bytes: 1, depots: [hash("a")], dependencies: [], supportFiles: 0,
                                     play: BCDGOGPlayTask(path: "Bin/Game.exe", arguments: "", workingDirectory: "", category: "game"), entryID: nil,
                                     installed: Date(timeIntervalSince1970: 0))
    let finished = try BCDGOGInstall.finishUpdate(up.plan, info: info, stage: stage, record: record)
    check(finished.record.buildID == "78" && finished.record.versionName == "1.1" && finished.record.depots == info.depots && finished.record.dlc == ["555"]
          && finished.record.scripts == true && finished.record.bytes == Int64(allBytes) && finished.record.play?.path == "Bin/Game.exe",
          "finishUpdate: the record takes the new build, its depots, DLC, size and the script mark; the play task stays when the build names none")
    check(finished.merged == BCDGOGUpdate.MergeResult(replaced: 1, added: 2, removed: 1) && !fm.fileExists(atPath: stage.path)
          && !fm.fileExists(atPath: gameFolder.appendingPathComponent("Gone.dll").path) && fm.fileExists(atPath: gameFolder.appendingPathComponent("DLC/Extra.pak").path),
          "finishUpdate: the files are in place, the removed one is gone, the staging folder is gone: \(finished.merged)")
} catch {
    check(false, "planning: \(error)")
}

// The first usable support file wins even when it is already on disk and absent from the download plan.
do {
    let support = ["flags": ["support"]]
    let first = bytes("first"), later = bytes("later")
    // A conflicting chunk description makes the first attempt fail after addFile. Its path must stay available.
    var rejected = file("app/Docs/readme.txt", [], packed: 700, extra: support)
    rejected["chunks"] = [chunk(first, packed: 700), chunk(later, packed: 700)]
    let items = depot([
        rejected,
        file("app\\Docs\\readme.txt", [first], packed: 701, extra: support),
        file("App/docs/README.txt", [later], packed: 702, extra: support),
        file("support/goggame-1234567890.script", [first], packed: 703, extra: support),
        file("GOGGAME-1234567890.SCRIPT", [later], packed: 704, extra: support)
    ])
    let net = Net()
    let fetch: BCDGOGContent.Fetch = { url, signedIn in
        if url.lastPathComponent == hash("b") { return items }
        return try await net.answer(url, signedIn)
    }
    let fresh = try await BCDGOGContent.plan(planKey(), title: "Game", build: build78, preferred: [], containers: false, fetch: fetch)
    check(fresh.plan.files.map(\.path) == ["Docs/readme.txt", "goggame-1234567890.script"] && fresh.info.supportFiles == 3
          && fresh.plan.chunks.map { $0.digest?.hex } == [md5(first), md5(first)], "install: first app file and script win by folded path")
    for kind in [BCDGOGJobKind.update, .repair] {
        lay([("docs/Readme.txt", first), ("goggame-1234567890.script", first)])
        let current = BCDGOGContent.Current(kind: kind, folder: installed, oldDepots: fresh.info.depots, language: fresh.info.language)
        let kept = try await BCDGOGContent.plan(planKey(), title: "Game", build: build78, preferred: [], containers: false, current: current, fetch: fetch)
        check(kept.plan.files.isEmpty && kept.plan.chunks.isEmpty && kept.info.supportFiles == 3,
              "\(kind): current app file and script suppress later copies just as on install")
        lay([("docs/Readme.txt", later)])
        let changed = try await BCDGOGContent.plan(planKey(), title: "Game", build: build78, preferred: [], containers: false, current: current, fetch: fetch)
        check(changed.plan.identity == fresh.plan.identity && changed.info.supportFiles == 3,
              "\(kind): wrong app file and missing script get the same first copies as on install")
    }
} catch {
    check(false, "duplicate support files: \(error)")
}

print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
