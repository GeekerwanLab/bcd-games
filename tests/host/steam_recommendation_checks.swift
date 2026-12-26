// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see LICENSE-EXCEPTION.md.
//
// Run from the repository root:
// swiftc -O -j 1 -num-threads 1 app/Madeira/GameRecommendations{,List}.swift \
//     tests/host/steam_recommendation_checks.swift -o "$TMPDIR/steam-rules" && "$TMPDIR/steam-rules"

import Foundation

// Only local lists are used. The store is outside this host test.
enum RecommendationsStore {
    static func initialList() -> GameRecommendationList { fatalError("unexpected store access") }
}

@main enum SteamRecommendationChecks {
    typealias List = GameRecommendationList

    static func rule(_ name: String, _ match: GameRecommendationMatch?) -> List.Rule {
        .init(recommendation: .init(id: name, title: name, version: 1, config: ""), match: match)
    }

    static func direct(_ list: List, _ path: String, _ id: Int?) -> GameRecommendation? {
        list.match(windowsPath: path, steamAppID: id, fileExists: { _ in fatalError("unexpected file check") })
    }

    // Compare the full recommendation with a file-order scan, including pairs
    // where the two keys independently identify different games.
    static func compare(_ list: List) {
        let ids = list.rules.flatMap { $0.match?.steamAppIDs ?? [] }
        let folders = list.rules.flatMap { $0.match?.steamFolders ?? [] }.filter { !$0.hasSuffix(".exe") }
        let root = #"D:\Library/SteamApps\\COMMON/"#
        func check(_ folder: String, _ id: Int?) {
            let expected = list.rules.first { rule in
                guard let match = rule.match else { return false }
                return id.map(match.steamAppIDs.contains) == true || match.steamFolders.contains(folder)
            }?.recommendation
            let result = direct(list, root + folder + "//", id)
            precondition(result == expected, "folder \(folder), app \(String(describing: id))")
        }
        for id in ids { check("unlisted", id) }
        for folder in folders { check(folder, nil) }
        for (folder, id) in zip(folders, ids.reversed()) { check(folder, id) }
        check("unlisted", nil)
        check("unlisted", -1)
    }

    static func main() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: "recommended/recommendations.json"))
        let file = try RecommendationsFile.parse(data)
        for build in [602, 1023] { compare(file.list(build: build, origin: .builtIn)) }

        let first = rule("first", .init(steamAppIDs: [1, 2], steamFolders: ["shared", "café"]))
        let second = rule("second", .init(steamAppIDs: [2, 3], steamFolders: ["shared", "other"],
                                           programs: [.init(name: "only.exe")]))
        let programs = rule("programs", .init(programs: [
            .init(name: "play.exe", steam: true, beside: "need.dll", notBeside: "old.dll")
        ]))
        var list = List(version: 1, generated: "", origin: .builtIn,
                        rules: [rule("standard", nil), programs, first, second])
        let path = "E:/StEaMaPpS/common/SHARED///"
        compare(list)
        precondition(direct(list, path, 3)?.id == "first")
        precondition(direct(list, "E:/SteamApps/common/other", 1)?.id == "first")
        precondition(direct(list, "E:/SteamApps/common/CAFE\u{301}", nil)?.id == "first")
        precondition(direct(list, "E:/Games/shared", nil) == nil)
        precondition(direct(list, "E:/Games/shared", 2)?.id == "first")
        precondition(direct(list, path + "start.bat", nil) == nil)
        precondition(direct(list, path + "only.EXE", 1)?.id == "second")
        precondition(direct(list, "///", 1) == nil)

        // The fallback sees the original path after separator cleanup. A
        // direct hit never walks the folder, and an .exe never uses its ID.
        var calls = [String]()
        func lookup(_ path: String, old: Bool = false) -> String? {
            calls.removeAll()
            return list.match(windowsPath: path, steamAppID: 99, fileExists: {
                calls.append($0)
                return $0.hasSuffix("need.dll") || old
            }, programsIn: {
                calls.append($0)
                return ["X:/bin/only.exe", "X:/bin/PLAY.exe"]
            })?.id
        }
        precondition(lookup(path) == "first" && calls.isEmpty)
        precondition(lookup("X:/Unknown/") == "programs")
        precondition(calls == [#"X:\Unknown"#, #"X:\bin\need.dll"#, #"X:\bin\old.dll"#])
        precondition(lookup("X:/Unknown", old: true) == nil)
        precondition(lookup("X:/bin/PLAY.exe") == "programs")
        precondition(calls == [#"X:\bin\need.dll"#, #"X:\bin\old.dll"#])

        let original = list
        list.rules.reverse()
        precondition(direct(list, path, 2)?.id == "second")
        list.rules[0].match?.steamAppIDs = [4]
        list.rules[0].match?.steamFolders = ["new"]
        precondition(direct(list, path, 2)?.id == "first")
        precondition(direct(list, "E:/Games/Any", 3) == nil)
        precondition(direct(list, "E:/Games/Any", 4)?.id == "second")
        compare(list)
        list.rules = [first]
        compare(list)
        list.rules.append(second)
        compare(list)
        list.rules.removeAll()
        compare(list)
        precondition(direct(list, path, 2) == nil)
        precondition(direct(original, path, 3)?.id == "first")
        print("PASS Steam library order, bundled rules, paths, fallback and rule replacement")
    }
}
