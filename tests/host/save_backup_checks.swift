// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
// Run with python3 tests/host/check-save-backup.py --require-swift

import Foundation
import Darwin
import Compression
import zlib

enum LibraryModel {
    static let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let drive = work.appendingPathComponent("drive_c")
    static let output = work.appendingPathComponent("out")
}
enum BCDFormat {
    static func fileStamp(_ date: Date, seconds: Bool) -> String { "2026-12-27_12-34" }
}
enum LibraryError: Error { case message(String) }
struct LogStore {
    static let shared = LogStore()
    func log(_ text: String) {}
}

func check(_ ok: Bool, _ message: String) {
    if !ok { print("FAIL: " + message); exit(1) }
}

let fm = FileManager.default
let output = LibraryModel.output
try fm.createDirectory(at: output, withIntermediateDirectories: true)
let first = "users/Test/Documents/slot.sav"
let second = "users/Test/Saved Games/进度.sav"
let empty = "users/Test/AppData/LocalLow/empty.sav"
let large = "users/Test/Documents/large.sav"
func file(_ name: String) -> URL { LibraryModel.drive.appendingPathComponent(name) }
for name in [first, second, empty, large, "users/Test/Documents/CaChe/ignored", "users/Test/AppData/Local/Steam/ignored"] {
    try fm.createDirectory(at: file(name).deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(name.utf8).write(to: file(name))
}
try Data().write(to: file(empty))
let sparse = try FileHandle(forWritingTo: file(large))
try sparse.truncate(atOffset: UInt64(SaveBackup.maxFile + 1))
try sparse.close()
try fm.createSymbolicLink(at: file("users/Test/Documents/linked"), withDestinationURL: file(first))

// Both UI callers may export into an initially empty directory in the same minute.
for round in 0..<24 {
    async let a = SaveBackup.backup()
    async let b = SaveBackup.backup()
    let (left, right) = try await (a, b)
    check(left.url != right.url, "simultaneous shares must have distinct URLs")
    let (discard, keep) = round.isMultiple(of: 2) ? (left.url, right.url) : (right.url, left.url)
    let bytes = try Data(contentsOf: discard)
    try fm.removeItem(at: discard)
    check(try Data(contentsOf: keep) == bytes, "discarding one share must preserve the other")
    try fm.removeItem(at: keep)
    check(try fm.contentsOfDirectory(atPath: output.path).isEmpty, "no unclaimed files")
}
print("PASS: simultaneous exports and independent share cleanup")

let prior = try SaveBackup.backup()
check(prior.url.lastPathComponent == "GLaDiOS-saves-2026-12-27_12-34.zip", "minute stamp")
check(prior.files == 3 && prior.leftOut == 1, "only the oversized file counts as left out")
let original = try Data(contentsOf: prior.url)

// The second root is visited after Documents, so a partial zip has already been written.
try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file(second).path)
check((try? Data(contentsOf: file(second))) == nil, "run as a user who cannot read mode 000")
do {
    let result = try SaveBackup.backup()
    check(false, "unreadable file returned success (files=\(result.files), leftOut=\(result.leftOut))")
} catch {
    check((error as? CocoaError)?.code == .fileReadNoPermission, "propagate the file read error")
}
check(try fm.contentsOfDirectory(atPath: output.path) == [prior.url.lastPathComponent], "no partial output")
check(try Data(contentsOf: prior.url) == original, "failure preserved the previous backup")

try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(second).path)
let changed = Data("updated".utf8)
try changed.write(to: file(first))
let retry = try SaveBackup.backup()
check(retry.url != prior.url && retry.url.pathExtension == "zip", "same-minute retry gets its own zip")
check(try Data(contentsOf: prior.url) == original, "retry preserved the previous backup")
check(retry.files == 3 && retry.leftOut == 1, "retry counts")
let archive = try SaveZipReader(url: retry.url)
check(Set(archive.entries.map { $0.name }) == [first, second, empty], "filtered paths")
for name in [first, second, empty] { try fm.removeItem(at: file(name)) }
check(try SaveBackup.restore(from: retry.url) == 3, "restore count")
check(try Data(contentsOf: file(first)) == changed, "retry backed up the changed file")
check(try Data(contentsOf: file(second)) == Data(second.utf8), "previously unreadable save")
check(try Data(contentsOf: file(empty)).isEmpty, "empty save")

// Missing optional roots are normal. An unreadable directory in a selected
// tree must fail the whole backup, even after other roots have been written.
let nested = "users/玩家🌍/Saved Games/嵌套 #1/Cafe\u{301} 100%/进度🧩.sav"
try fm.createDirectory(at: file(nested).deletingLastPathComponent(), withIntermediateDirectories: true)
try Data(nested.utf8).write(to: file(nested))
let existing = try fm.contentsOfDirectory(atPath: output.path).sorted()
for folder in ["users", "users/Test", "users/Test/Saved Games", "users/Test/AppData",
               "users/Test/AppData/LocalLow", "users/玩家🌍/Saved Games/嵌套 #1"] {
    let path = file(folder).path
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
    defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
    check((try? fm.contentsOfDirectory(atPath: path)) == nil, "directory must be unreadable")
    do {
        _ = try SaveBackup.backup()
        check(false, "returned success for unreadable directory " + folder)
    } catch {
        check((error as? CocoaError)?.code == .fileReadNoPermission, "directory read error")
    }
    check(try fm.contentsOfDirectory(atPath: output.path).sorted() == existing, "no partial zip")
    check(try Data(contentsOf: prior.url) == original, "old archive preserved")
}

let cache = file("users/Test/Documents/CaChe").path
try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: cache)
defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cache) }
for (link, target) in [("users/Alias", "users/Test"), ("users/玩家🌍/AppData", "users/Test/AppData"),
                       ("users/Test/AppData/Roaming", "users/Test/Documents"),
                       ("users/Test/Documents/LinkFolder", "users/Test/Saved Games")] {
    try fm.createSymbolicLink(at: file(link), withDestinationURL: file(target))
}
let resumed = try SaveBackup.backup()
let saved = try SaveZipReader(url: resumed.url)
check(resumed.files == 4 && resumed.leftOut == 1, "retry ignores cache trees and directory links")
check(Set(saved.entries.map { $0.name }) == [first, second, empty, nested], "relative Unicode paths")
try fm.removeItem(at: file(nested))
check(try SaveBackup.restore(from: resumed.url) == 4, "directory retry restore count")
check(try Data(contentsOf: file(nested)) == Data(nested.utf8), "nested save restored")
print("PASS: directory errors, optional roots, skipped trees, Unicode paths and retry")

print("PASS: save backup failure, preservation, retry, filters and restore")

// A configured root can redirect to a separate profile on the same drive.
// Keep the Windows path in the ZIP, ignoring links inside the selected folder.
let profile = file("users/Redirected")
let documents = profile.appendingPathComponent("Documents")
let physical = file("Profiles/D/only.sav")
let logical = "users/Redirected/Documents/only.sav"
let only = Data("independent progress".utf8)
try fm.createDirectory(at: profile, withIntermediateDirectories: true)
try fm.createDirectory(at: physical.deletingLastPathComponent(), withIntermediateDirectories: true)
try only.write(to: physical)
try fm.createSymbolicLink(atPath: documents.path, withDestinationPath: "../../Profiles/D")
try fm.createSymbolicLink(at: file("Profiles/D/Inside"), withDestinationURL: file("users/Test/Documents"))
let linked = try SaveBackup.backup()
let linkedZip = try SaveZipReader(url: linked.url)
check(linked.files == 5 && linked.leftOut == 1, "include the independent root once")
check(Set(linkedZip.entries.map { $0.name }) == [first, second, empty, nested, logical], "logical root name")
let entry = linkedZip.entries.first { $0.name == logical }
check(try entry.map { try linkedZip.extract($0) } == only, "redirected file bytes")

// A configured link outside drive_c must not publish a partial success.
try fm.removeItem(at: documents)
let sibling = LibraryModel.work.appendingPathComponent("drive_c-other")
try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
try fm.createSymbolicLink(at: documents, withDestinationURL: sibling)
let protectedNames = try fm.contentsOfDirectory(atPath: output.path).sorted()
do {
    _ = try SaveBackup.backup()
    check(false, "accepted a root outside drive_c")
} catch {
    check((error as? CocoaError)?.code == .fileReadNoPermission, "invalid root must report failure")
}
check(try fm.contentsOfDirectory(atPath: output.path).sorted() == protectedNames, "failed link cleanup")
try fm.removeItem(at: documents)
try fm.createSymbolicLink(atPath: documents.path, withDestinationPath: "../../Profiles/D")
let recovered = try SaveBackup.backup()
check(try Data(contentsOf: recovered.url) == Data(contentsOf: linked.url), "redirected root retry")
print("PASS: independent redirected roots, logical names, boundary and retry")
