// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md

import Foundation

enum Probe {
    static var reads: [URL] = []
    static var parses = 0
    static var replacement: Data?

    static func read(_ url: URL) throws -> Data {
        reads.append(url)
        let data = try Data(contentsOf: url)
        if let replacement {
            Probe.replacement = nil
            try replacement.write(to: url, options: .atomic)
        }
        return data
    }

    static func parse(_ parser: inout SteamKeyValues) throws -> SteamValue {
        parses += 1
        return try parser.read()
    }
}

let drive = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
let apps = SteamInstallPaths.steamApps(drive: drive)
let file = apps.appendingPathComponent("appmanifest_42.acf")
let local = DockGame(id: 42)
let external = DockGame(id: 42, library: "External/Test/steamapps")
let other = drive.appendingPathComponent(external.library, isDirectory: true).appendingPathComponent(file.lastPathComponent)
let fm = FileManager.default
try fm.createDirectory(at: apps, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: drive) }

func require(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); exit(1) }
}

func check(_ label: String, games: [DockGame] = [local], reads: [URL] = [file], parses: Int = 1,
           build: Int? = nil, language: String? = nil, depots: Set<Int> = [], branch: String? = nil) {
    Probe.reads = []
    Probe.parses = 0
    let result = refresh(games, drive: drive)
    require(Probe.reads == reads && Probe.parses == parses,
            "\(label) got \(Probe.reads.count) reads and \(Probe.parses) parses")
    require(result.builds == (build.map { [42: $0] } ?? [:]), "\(label) build")
    require(result.languages == (language.map { [42: $0] } ?? [:]), "\(label) language")
    require(result.depots == [42: depots], "\(label) depots")
    require(result.branches == (branch.map { [42: $0] } ?? [:]), "\(label) branch")
    print("PASS: \(label)")
}

func manifest(_ fields: String) -> Data {
    Data("aPpStAtE { AppID 42 \(fields) }".utf8)
}

check("missing record", parses: 0)
let original = manifest("""
    buildid 0 BUILDID 123 UserConfig { Language GERMan BetaKey other }
    MountedConfig { language ignored BetaKEY TestBranch }
    InstalledDepots { 5 {} 05 {} bad {} 0 {} } SharedDepots { 5 90 -1 90 6 90 }
    """)
let update = manifest("buildid -2 UserConfig { language JAPANESE BetaKey Preview } SharedDepots { 8 90 }")
try original.write(to: file)
Probe.replacement = update
check("replacement after read cannot mix two manifests",
      games: [local, DockGame(id: 43, installed: false), DockGame(id: 44, library: "Other/steamapps")],
      build: 123, language: "german", depots: [-1, 0, 5, 6], branch: "TestBranch")
check("next refresh reads the replacement", build: -2, language: "japanese", depots: [8], branch: "Preview")
require(SteamInstallFiles.buildID(appID: 42, steamApps: apps) == -2 &&
        SteamInstallFiles.language(appID: 42, steamApps: apps) == "japanese" &&
        SteamInstallFiles.depots(appID: 42, steamApps: apps) == [8] &&
        SteamInstallFiles.betaKey(appID: 42, steamApps: apps) == "Preview", "single-field accessors")

try fm.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
try original.write(to: other)
check("same ID in a second library", games: [local, external], reads: [file, other], parses: 2,
      build: 123, language: "german", depots: [-1, 0, 5, 6], branch: "TestBranch")
try manifest("buildid bad UserConfig { language \"\" BetaKey hidden } MountedConfig { BetaKey PuBlic }").write(to: other)
check("invalid second build keeps the first, other fields reset", games: [local, external],
      reads: [file, other], parses: 2, build: -2)
try fm.removeItem(at: other)
check("missing second record", games: [local, external], reads: [file, other], build: -2)

try fm.removeItem(at: file)
check("deletion between refreshes", parses: 0)
try Data("AppState { appid 42 buildid 99".utf8).write(to: file)
check("incomplete record")
try Data("AppState { appid 042 buildid 99 UserConfig { language fr } }".utf8).write(to: file)
check("nonmatching App ID")
try manifest("buildid 99 APPID 43 UserConfig { language fr }").write(to: file)
check("conflicting App IDs")
try manifest("buildid 18446744073709551616 MountedConfig { language fr } UserConfig { BetaKey Fallback }").write(to: file)
check("overflowing build, no user language and no mounted branch", branch: "Fallback")
try manifest("buildid {} UserConfig { language {} BetaKey other } MountedConfig { BetaKey {} }").write(to: file)
check("object values and invalid mounted branch")
try manifest("buildid 0 UserConfig { language \" EN \" BetaKey other } MountedConfig { BetaKey \"\" }").write(to: file)
check("zero build, untrimmed language and empty mounted branch", build: 0, language: " en ")
let key = String(repeating: "é", count: 32)
try manifest("UserConfig { BetaKey \(key) }").write(to: file)
check("64-byte branch", branch: key)
try manifest("UserConfig { BetaKey \(key)a }").write(to: file)
check("65-byte branch")
let installed = (1...510).map { "\($0) {}" }.joined(separator: " ")
try manifest("SharedDepots { 999 90 } InstalledDepots { \(installed) bad {} 01 {} }").write(to: file)
check("512 installed keys before shared keys, conversion and deduplication", depots: Set(1...510))
var bounded = manifest("buildid 91")
bounded.append(Data(repeating: 32, count: (1 << 20) - bounded.count))
try bounded.write(to: file)
check("exactly one MiB", build: 91)
bounded.append(32)
try bounded.write(to: file)
check("oversized record", parses: 0)
