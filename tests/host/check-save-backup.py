#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Madeira Converter Exception: see LICENSE-EXCEPTION.md
# Modified 2026-12-28 for GLaDiOS to exercise the Settings share lifecycle.
# Modified 2026-12-28 for GLaDiOS to exercise game options and report sharing.
"""Exercise the whole-drive save backup on a synthetic drive on macOS."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--require-swift", action="store_true")
args = parser.parse_args()
swiftc = os.environ.get("SWIFTC") or shutil.which("swiftc")
if sys.platform != "darwin" or not swiftc:
    sys.exit("swiftc on macOS required" if args.require_swift else 0)

here = Path(__file__).resolve().parent
src = (here.parents[1] / "app/Madeira/SavesAndShortcuts.swift").read_text()
backup = src[src.index("final class SaveZipWriter {"):]
# FileManager may ignore TMPDIR on macOS. Redirect only the temporary output
# directory and supply a synthetic LibraryModel.drive in the test harness.
backup = backup.replace("fm.temporaryDirectory", "LibraryModel.output")
if ".temporaryDirectory" in backup or "LibraryModel.output" not in backup:
    sys.exit("Check the backup output directory before running the host test")


def span(source, start, stop):
    i = source.index(start)
    return source[i:source.index(stop, i)]


def settings():
    # Keep the real action, sheet creation, completion and cleanup. Replace
    # only SwiftUI state storage, the UIKit controller and the worker queue.
    app = here.parents[1] / "app/Madeira"
    page = (app / "BCDSettingsSections.swift").read_text()
    live = (app / "BCDSettingsLive.swift").read_text()
    group = span(page, 'BCDSettingsGroup(title: "Saves",', '.fileImporter(isPresented:')
    action = span(group, 'enabled: !backend.savesBusy) {', '\n                }').split('{', 1)[1]
    sheet = span(group, '.sheet(item: $backup) {', '\n            }').split(' in\n', 1)[1]
    leave = span(group, '.onDisappear {', '}').split('{', 1)[1]
    state = span(page, '    @State private var backup:', '    @State private var choosingBackup')
    return (page[:page.index('import SwiftUI')] + live[:live.index('import SwiftUI')]
            + span(page, '@MainActor final class BCDBackupShare:', 'struct BCDStorageSettings<')
            + span(page, 'struct BCDShareSheet:', '// MARK: - Updates')
            + '@MainActor private struct SettingsHost {\n'
            + state.replace('@State private ', '@State ')
            + '    let backend = ShareBackend()\n'
            + '    func tap() {\n' + action + '\n    }\n'
            + '    func leave() {' + leave + '}\n'
            + '    func sheet(_ share: BCDBackupShare) -> BCDShareSheet {\n' + sheet + '\n    }\n}\n'
            + 'private enum Storage {\n    static '
            + span(live, 'func discardBackup(_ url:', '    func restoreSaves') + '}\n')


def game_options():
    # Keep both share routes and the real async model. The host supplies the
    # backend and can change the visible page before a backup returns.
    page = (here.parents[1] / "app/Madeira/BCDGamePage.swift").read_text()
    state = span(page, '    @State private var sharing:', '    @State private var importKind')
    hooks = span(page, '.onChange(of: page) { _, _ in backupRequest', '.fileImporter(isPresented: $importing')
    move = span(hooks, '_, _ in ', '}').split(' in ', 1)[1]
    leave = span(hooks, '.onDisappear {', '}').split('{', 1)[1]
    dismiss = span(hooks, 'onDismiss: ', ') { share in').split(': ', 1)[1]
    sheet = span(hooks, 'switch share.item {', '\n        }')
    report = span(page, 'if let text = model.backend?.tuningReport(for: game)', '\n')
    return (page[:page.index('import SwiftUI')] + page[page.index('private struct BCDGameShare:'):]
            + '\n@MainActor private extension GameModel {\n'
            + span(page, '    func backUpSaves() async -> URL?', '    private func work(_ row:') + '}\n'
            + '@MainActor private struct GameHost {\n'
            + '    let model = GameModel()\n    let game = Game()\n' + state.replace('@State private ', '@State ')
            + span(page, '    private func backUp() {', '    /// The main list')
            + '    func move() { ' + move + '}\n    func leave() {' + leave + '}\n'
            + '    func report() { ' + report + ' }\n'
            + '    func dismissal() -> () -> Void { ' + dismiss + ' }\n'
            + '    func sheet(_ share: BCDGameShare) -> any UIViewControllerRepresentable {\n'
            + sheet + '\n    }\n}\n')


with tempfile.TemporaryDirectory(prefix="save-backup-") as work:
    main = Path(work) / "main.swift"
    main.write_text((here / "save_backup_checks.swift").read_text() + "\n" + backup + "\n" + settings() + game_options())
    exe = Path(work) / "check"
    subprocess.run([swiftc, "-O", "-j", "1", "-num-threads", "1", "-whole-module-optimization",
                    "-swift-version", "5", main, "-o", exe], check=True)
    subprocess.run([exe, work], check=True, timeout=30)
