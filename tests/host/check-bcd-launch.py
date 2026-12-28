#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright 2026 thebcd69 (BCD)
# BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.
# Modified 2026-12-27 for GLaDiOS: follow the shared Steam enqueue path for Windows resumes.
# Modified 2026-12-28 for GLaDiOS. Exercise current Play dispatch and JIT continuation paths.
"""Every way BCD's interface starts or downloads a game goes the classic library's way
(app/Madeira/BCDLiveStore.swift; docs/BCD-UI-ARCHITECTURE.md). The owner, 2026-10-18: a game
chosen on the home screen or in the library must start as before, whatever it is: a Steam game
through BCD Dock or started directly, a program added from Files, the Windows desktop; and Steam
downloads keep running in the background on iOS 26 as they do from the classic library.

Source checks, each pinned to the classic library's own code:
  - Play: the connected launchLibraryEntry gets the local entry, a store's entry or a Steam
    profile. Mac installs go to DeckMacPorts. Windows games pass the Steam blocker where
    applicable, and the one-time graphics tip.
  - ContentView: Windows preflight before JIT, then the prepared local or Dock session.
    Keep the saved profile separate from session-only changes.
  - downloads: Install, Update, Resume and Check files call SteamOwnedLibrary.install (repair) at
    once, as the classic download sheet and Game details do, so the queue's pump starts iOS 26's
    continued-processing task (SteamDownloadBackground) while BCD is in front; Pause and Stop are
    the classic calls; no BCD file touches the background task, and nothing BCD does when a screen
    closes or the app leaves the front pauses or cancels a download;
  - CI runs this check.
Behaviour (swiftc on the host; --require-swift makes its absence a failure):
  - SteamPlayCheck.blocker compiled from SteamGames.swift with the production SteamGamesRules
    and SteamDirectStart blockers: every state of a Steam game, BCD Dock and "The game";
  - BCDLiveStore's dispatch and graphics tip, and ContentView's JIT gate and completion,
    with host substitutes at the store, platform and engine boundaries;
  - BCDLiveID compiled from BCDLiveStore.swift: Steam and library ids round-trip; Epic, GOG (handled
    by GOG's hook first) and malformed ids are none of them.

  check-bcd-launch.py [--require-swift]
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

R = Path(__file__).resolve().parents[2]
APP = R / "app/Madeira"
ap = argparse.ArgumentParser()
ap.add_argument("--require-swift", action="store_true")
args = ap.parse_args()
failures = 0


def check(cond, what, detail=""):
    global failures
    print(("PASS: " if cond else "FAIL: ") + what + (("\n      " + detail) if detail and not cond else ""))
    if not cond:
        failures += 1


def block(text, header):
    """The declaration starting at `header`, through its closing brace ("" when it is gone, so the
    checks that need it fail instead of the script stopping)."""
    p = text.find(header)
    if p < 0:
        print(f"MISSING: {header}")
        return ""
    a = text.index("{", p)
    n, b = 1, a + 1
    while n:
        n += (text[b] == "{") - (text[b] == "}")
        b += 1
    return text[p:b]


def code(text):
    """The text without comments (whole-line and trailing `//`, outside strings well enough here)."""
    out = []
    for line in text.splitlines():
        if line.strip().startswith("//"):
            continue
        out.append(re.sub(r"\s//\s.*$", "", line))
    return "\n".join(out)


def ordered(text, *parts):
    """Each part found in `text` after the one before it."""
    # A call in a continuation cannot also satisfy the immediate, ready path.
    at = 0
    for part in parts:
        found = text.find(part, at)
        if found < 0:
            return False
        at = found + len(part)
    return True


HEADER = ("// SPDX-License-Identifier: GPL-3.0-only\n"
          "// Copyright 2026 thebcd69 (BCD)\n"
          "// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.\n")
mac = (R / "app/GLaDiOS/App/Integration/DeckMacPort.swift").read_text()
store = (APP / "BCDLiveStore.swift").read_text()
front = (APP / "BCDLiveFrontEnd.swift").read_text()
content = (APP / "ContentView.swift").read_text()
lib = (APP / "Library.swift").read_text()
games = (APP / "SteamGames.swift").read_text()
owned = (APP / "SteamOwnedLibrary.swift").read_text()
background = (APP / "SteamDownloadBackground.swift").read_text()
check(Path(__file__).read_text().startswith("#!/usr/bin/env python3\n# SPDX-License-Identifier: GPL-3.0-only\n"
                                            "# Copyright 2026 thebcd69 (BCD)\n"),
      "this check carries BCD's licence header")

# ---- Play: one way in, the classic library's ---------------------------------------------------
# Wave 3 (2026-10-19): the classic library (LibraryView) and the interface choice are deleted; BCD's interface is the
# only one and gets the one Play.
check(content.count("play: launchLibraryEntry, enableJIT: enableJIT,") == 1
      and "BCDLiveFrontEnd(play: launchLibraryEntry, enableJIT: enableJIT," in content
      and "LibraryView(" not in content,
      "ContentView hands BCD's interface the Play (launchLibraryEntry), Enable JIT and the Dock start; no other interface is left")
check("if library.current != nil && !library.desktopHome {\n                sessionBody" in content and "FrontendChoice" not in content + lib
      and "LibraryController.shared.configure(enabled: true, ownsInput: true)" in block(lib, "func refreshFlag()"),
      "BCD's interface runs with the library engine always on: its Play, JIT prompt and alerts are the library's (a session shows unless the Windows desktop runs behind BCD Home: desktopHome, native Duo interface only)")
play_game = code(block(store, "func play(_ game: BCDGame)"))
start = code(block(store, "private func start(_ game: BCDGame)"))
# The four store hooks, Files/desktop and Windows Steam all use begin().
# Mac installs alone skip the Windows blocker and graphics tip, not the connected Play.
tip = code(block(store, "private func begin(_ entry: LibraryEntry, _ launch: (LibraryEntry) -> Void)"))
answered = code(block(store, "func graphicsTipAnswered()"))
hooks = ("gog", "epic", "ea", "amazon")
check(ordered(play_game, "guard !starting, library.current == nil else { return }", "settled {", "self?.start(game)")
      and "guard let launch else { return }" in start
      and all(f"if let entry = {name}PlayEntry(game) {{ begin(entry, launch); return }}" in start for name in hooks)
      and start.count("begin(entry, launch)") == len(hooks) + 2
      and start.count("launch(entry)") == 1
      and ordered(tip, "if BCDGraphicsTip.due(entry) {", "graphicsTip = entry", "return", "launch(entry)")
      and tip.count("launch(entry)") == 1
      and ordered(answered, "guard let entry = graphicsTip else { return }", "graphicsTip = nil",
                  "BCDGraphicsTip.markShown(entry)", "launch?(entry)"),
      "GOG, Epic, EA, Amazon, Files/desktop and Windows Steam use the one-time tip before the connected Play")
mac_handle = code(block(mac, "static func handle(_ game: DockGame,"))
mac_start = code(block(mac, "private static func start(_ game: DockGame,"))
mac_resolve = code(block(mac, "static func resolve(_ game: DockGame)"))
check(ordered(start, "let entry = library.steamEntry(installed, title: title)",
              "if DeckMacPorts.installed(installed, owned: SteamOwnedLibrary.shared.game(appID)) {",
              "launch(entry)", "return", "SteamPlayCheck.blocker(entry)")
      and ordered(mac_handle, "guard installed(game, owned: SteamOwnedLibrary.shared.game(game.id)) else { return false }",
                  "start(game, launch: launch)", "return true")
      and "try resolve(game)" in mac_start
      and "guard game.installed, account.downloads[game.id] == nil, GameMover.shared.moving == nil else {" in mac_resolve,
      "Mac installs use the same Play, with Mac's own install, download and move gate")
check("library.entries.first(where: { $0.id == id })\n"
      "                    ?? (id == LibraryEntry.desktopID ? LibraryEntry.desktopEntry : nil)" in start,
      "a program added from Files and the Windows desktop: the stored entry, or the desktop's stand-in before its first start")
rebuild = code(block(store, "private func rebuild()"))
# (The classic Desktop button's own copy of this rule, in the deleted library screen, is no longer counted.)
check("if entry.desktop == true {\n                if desktop { continue }" in rebuild
      and "if !desktop { games.append(localGame(.desktopEntry)) }" in rebuild,
      "the desktop BCD lists is the first stored desktop entry, else the stand-in (the classic Desktop button's rule)")
steam_entry = code(block(lib, "func steamEntry(_ game: DockGame, title: String? = nil) -> LibraryEntry"))
check(ordered(start, "let title = SteamOwnedLibrary.enabled ?", "SteamOwnedLibrary.shared.game(appID)?.catalogName",
              "?? BCDSteamNames.title(appID,installed.name,nil)", ": BCDSteamNames.title(appID,installed.name,nil)",
              "library.steamEntry(installed, title: title)")
      and ordered(steam_entry, "entries.first(where: { $0.steamAppID == game.id })", "return entry",
                  "LibraryEntry(title: title ?? game.name", "entry.steamAppID = game.id"),
      "Steam keeps an existing profile, otherwise uses the catalog title or the installed-name fallback")
check("if let blocker = SteamPlayCheck.blocker(entry) {\n                library.error = blocker\n                return\n            }" in start
      and ordered(start, "library.steamEntry(installed, title: title)", "SteamPlayCheck.blocker(entry)", "begin(entry, launch)"),
      "a Steam game: the Steam check (SteamPlayCheck.blocker) before Play, then Play")
# Wave 3 (2026-10-19): the classic Game details page, the other caller of this check, is deleted
# (its "asks the same function first" assertion is retired); the function itself moved, unchanged.
check("steamBlocker" not in lib, "the Steam check lives in SteamGames.swift only (the classic page no longer carries a copy)")
blocker_fn = block(games, "@MainActor static func blocker(_ entry: LibraryEntry) -> String? {")
check(ordered(code(blocker_fn), "guard let appID = entry.steamAppID else { return nil }",
              "if SteamOwnedLibrary.shared.downloads[appID] != nil {",
              '"This game is still updating. Resume the update and let it finish, then play."',
              "let installed = SteamGamesModel.shared.games.first { $0.id == appID }?.installed ?? false",
              "if entry.startsSteamGameDirectly {",
              "SteamDirectStart.blocker(installed: installed, program: entry.steamProgram)",
              "SteamGamesRules.blocker(installed: installed, client: MadeiraDock.clientInstalled, signedIn: SteamSignIn.isSignedIn)")
      and "updating:" not in blocker_fn and "updating:" not in start,
      "SteamPlayCheck.blocker: an update still downloading first, then BCD Dock's or \"The game\"'s rules, as Game details always asked")
gone = start[start.index("guard let installed"):]
check("refreshLibrary()" in gone[:gone.index("return")]
      and not any("Refresh the library" in (APP / f).read_text() for f in ("BCDLiveStore.swift", "BCDLiveFrontEnd.swift")),
      "a Steam game Steam no longer lists: BCD reads the installs again itself and says so (no control it lacks is named)")
system = code(block(store, "private func refreshSystem()"))
home = (APP / "BCDHomeView.swift").read_text()
check(start.index("startingGame = game.id") < start.index("begin(entry, launch)")
      and "if let game = self?.startingGame { self?.playing = (entry.id, game) }" in block(store, "func connect(play:")
      and "let waiting = LibraryModel.shared.startingJIT.flatMap(gameID)" in system
      and "if let playing, playing.entry == entry { return playing.game }" in block(store, "private func gameID(_ entry: UUID) -> String?")
      and "library.$startingJIT.map { _ in () }" in store
      and "store.startingJIT = nil" in block(store, "private func session(running: Bool)")
      and 'Label(waiting ? "Turning on JIT…" : "Play"' in home and "let waiting = store.startingJIT == game.id" in home,
      "Play that turns JIT on first says so on the game's own Play (the classic Play button's \"Enabling JIT\"), not only in the chip")
live_files = {f.name: f.read_text() for f in sorted(APP.glob("BCD*.swift"))}
# A Live file may call a start it was handed (BCDDockLive's injected `startDock`, BCDLiveStore's
# startDock that hands Settings' Dock start to ContentView's own) and read whether Windows runs (wine_process_is_running); a touch's own press?.begin()
# is no session. Anything else that starts a game, a session or BCD Dock is not BCD's to call.
# The live store's own `func startDock` hands the start it was given on (ContentView's, set by BCDLiveFrontEnd), and
# Settings' BCD Dock section calls that through BCDLiveStore.shared (BCDSettingsLive): neither starts anything itself.
starters = (r"\brunWineFullSequence\b",
            r"(?<!self\.)(?<!let )(?<!func )(?<!BCDLiveStore\.shared\.)\bstartDock\((?!game, dock\.compactPool\))",
            r"\bstartLibraryEntry\b", r"\blaunchLibraryEntry\b", r"\bstartPrepared(?:LibraryEntry|Dock)\b",
            r"requestLaunch", r"(?<!CATransaction)(?<!press\?)\.begin\(", r"configureLaunch", r"applyEnvironment", r"BCDLaunch\.",
            r"wine_process_(?!is_running\b)")
found = {}
for name, text in live_files.items():
    stripped = code(text)
    found[name] = [w for w in starters if re.search(w, stripped)]
check(not any(found.values()), "no BCD file starts a game, a session or BCD Dock itself", str({k: v for k, v in found.items() if v}))
check("func startDock(_ game: DockGame, _ compactPool: Bool) { settled { [weak self] in self?.dockStart?(game, compactPool) } }" in live_files["BCDLiveStore.swift"]
      and "live.dockStart = startDock" in live_files["BCDLiveFrontEnd.swift"]
      and "startDock: { BCDLiveStore.shared.startDock($0, $1) }" in live_files["BCDSettingsLive.swift"],
      "the Dock start is handed over: ContentView's own start, through the live store, for Settings' BCD Dock section")

# ---- launchLibraryEntry: what every Play goes through ------------------------------------------
launch = code(block(content, "private func launchLibraryEntry(_ entry: LibraryEntry)"))
started = code(block(content, "private func startLibraryEntry(_ entry: LibraryEntry)"))
prepared = code(block(content, "private func startPreparedLibraryEntry("))
idle = "guard wine_process_is_running() == 0, wineserver_is_running() == 0, library.current == nil else {"
once = 'if LibraryModel.sessionsThisRun > 0, MadeiraConfig.flag("MADEIRA_ONE_SESSION_PER_RUN") {'
check(ordered(launch, "DeckMacPorts.handle(game, launch: startMac) { return }",
              "if let refusal = DeviceCapability.libraryRefusal(entry) { library.error = refusal; return }",
              "if GameRecommendations.prepare(&entry, new: isNew) { library.save(entry) }",
              "if let appID = entry.steamAppID, !entry.startsSteamGameDirectly {",
              "startDock(game, compactPool: MadeiraDockModel.shared.compactPool, profile: entry)", "return",
              "guard cloudClear(appID, name: entry.title, retry: { launchLibraryEntry(entry) }) else { return }",
              "guard entry.steamProgram?.isEmpty == false else {", idle, once, "startLibraryEntry(entry)")
      and ordered(started, "try entry.validate()", "let ready = entry",
                  "guard jitReadyForLaunch(entry: ready.id, then: { startPreparedLibraryEntry(ready) }) else { return }",
                  "startPreparedLibraryEntry(ready)")
      and launch.count("startLibraryEntry(") == 1 and started.count("startPreparedLibraryEntry(") == 2
      and "runWineFullSequence(" not in launch + started,
      "Play: Mac dispatch, device gate, recommendations, Dock or direct (cloud and program), one session, preflight and JIT")
check(ordered(prepared, "var entry = prepared.matchingPanel()", "let savedEntry = entry",
              "entry = BCDLocalFXLive.session(savedEntry)", "try entry.validate()", "entry.configureLaunch()",
              "BCDLaunch.applyLibrary(entry, sessionLog: false)", "LogStore.shared.startSessionLog(program: program)",
              "library.begin(savedEntry, remember: !BCDLaunchersLive.isSetup(savedEntry))",
              "runWineFullSequence(profile: entry)") and prepared.count("runWineFullSequence(") == 1,
      "After JIT: validate and log the session profile, remember the saved entry except for installers, run once")
dock = code(block(content, "private func startDock("))
prepared_dock = code(block(content, "private func startPreparedDock("))
settings_dock = code(block(content, "private func startDockFromSettings("))
check(ordered(settings_dock, "$0.steamAppID == game.id", "!stored.startsSteamGameDirectly",
              "let profile = library.steamEntry(game)", "profile.gameConfigText != nil",
              "startDock(game, compactPool: compactPool, profile: profile)")
      and settings_dock.count("startDock(game, compactPool: compactPool)") == 2,
      "Settings Dock uses the saved profile for the same installed Steam game and otherwise uses the temporary session")
check(ordered(dock, "guard !DockStartScreen.launchGate.busy(", "DeckMacPorts.handle(game, launch: startMac) { return }",
              "guard cloudClear(game.id, name: dockTitle, retry: { startDock(game, compactPool: compactPool, profile: originalProfile) }) else { return }",
              idle, once, "await SteamOwnedLibrary.shared.launchOptions(appID: game.id)",
              "guard !Task.isCancelled, library.current == nil", "guard DeckPartnerInstaller.shared.prepare(",
              "let play = { startPreparedDock(game, compactPool:compactPool, profile:originalProfile, options:options, dockTitle:dockTitle) }",
              "guard jitReadyForLaunch(entry:originalProfile?.id, then:play) else { return }", "play()")
      and dock.count("startPreparedDock(") == dock.count("play()") == 1 and "runWineFullSequence(" not in dock,
      "Dock: Mac dispatch, cloud, single session and partner preparation precede the JIT-gated launch")
check(ordered(prepared_dock, "try MadeiraDock.validate(game, drive: MadeiraDock.drive)",
              "profile = BCDLocalFXLive.session(originalProfile.matchingPanel(),option:selected)", "try profile?.validate()",
              "BCDLaunch.applyLibrary(profile, sessionLog: false)", "await SteamOwnedLibrary.shared.prepareDock()",
              "guard StikJITHelper.ready, wine_process_is_running() == 0, wineserver_is_running() == 0,",
              "library.current == nil else {", "DockInstallers.prepare(game, drive: MadeiraDock.drive, prefix: MadeiraDock.prefix,",
              "if let profile { library.begin(profile, dock: game) }", "remember: false, dock: game)",
              "beginRecordedSession(originalProfile)", "runWineFullSequence(profile: profile,")
      and prepared_dock.count("runWineFullSequence(") == 1,
      "Dock: validate, apply session options, recheck after waiting, prepare installs, record the original profile and run once")
jit = code(block(content, "private func jitReadyForLaunch("))
ended = code(block(content, "private func launchAfterJITEnded("))
enable = code(block(content, "private func enableJIT()"))
check(ordered(jit, "if StikJITHelper.ready {", "DeckJITNetwork.shared.adoptIfNeeded()", "return true",
              "if let launch {", "launchAfterJIT = launch", "library.startingJIT = entry",
              "if jitStatus != .testing { enableJIT() }")
      and ordered(enable, "jitCoordinator.enable(forPlay: launchAfterJIT != nil)", "case .success:",
                  "launchAfterJITEnded(started: true)", "case .failure(", "launchAfterJITEnded(started: false)")
      and ordered(ended, "launchAfterJIT = nil", "library.startingJIT = nil", "guard started, StikJITHelper.ready", "launch()"),
      "JIT: adopt a ready connection or resume the pending Play on successful completion")
begin = code(block(lib, "func begin(_ entry: LibraryEntry, remember: Bool = true, dock: DockGame? = nil)"))
check(ordered(begin, "if deckTool == nil && AutoTune.enabled { AutoTune.sessionBegan(entry, remember: remember, dockWithoutEntry: dock != nil && !remember) }",
              "current = entry.id", "if remember { var played = entry; played.lastPlayed = Date(); save(played) }"),
      "Session start: auto-tune only outside temporary tools, stamp only remembered games as played")
check("library.$current.sink { [weak self] current in self?.session(running: current != nil) }" in store,
      "BCD's in-game state follows the session LibraryModel.begin starts")

# ---- GOG and Epic: their own hooks, then the same Play ----------------------------------------
gog_live = (APP / "BCDGOG/BCDLiveStoreGOG.swift").read_text()
gog_core = (APP / "BCDGOG/BCDGOG.swift").read_text()
queue_src = (APP / "BCDContent/BCDContentQueue.swift").read_text()
check(ordered(start, "guard let launch else { return }", "startingGame = game.id",
              "if let entry = gogPlayEntry(game) { begin(entry, launch); return }", "switch BCDLiveID.parse(game.id) {")
      and "guard BCDGOG.enabled, let id = Self.gogProduct(game.id) else { return nil }" in block(gog_live, "func gogPlayEntry(_ game: BCDGame) -> LibraryEntry?"),
      "a GOG game: its hook gives the installed game's library entry (nil for every other game), handed to the same Play")
make = code(block(gog_core, "private func makeEntry(_ record: inout BCDGOGInstallRecord)"))
check(all(s in make for s in ("entry.relativePath = launch.relativePath", "entry.arguments = launch.arguments",
                              "entry.workingDirectory = launch.workingDirectory", "LibraryModel.shared.save(entry)"))
      and "steamAppID" not in make and "LibraryModel.shared.entries.first { $0.id == id }" in block(gog_core, "func playEntry(_ id: String)"),
      "a GOG game's program, arguments and working folder are a stored library entry's, as for a game added from Files "
      "(no Steam App ID: launchLibraryEntry starts it as a local game)")
check('queue.sessionRunning = { LibraryModel.shared.current != nil || wine_process_is_running() != 0 || wineserver_is_running() != 0 }' in gog_core
      and "LibraryModel.shared.$current.receive(on: DispatchQueue.main)" in gog_core
      and ordered(code(block(queue_src, "func sessionChanged(active running: Bool)")), "if let current = active { held[current.key] = .session; current.task.cancel() }",
                  "for key in order { held[key] = .session; jobs[key]?.state = .paused }")
      and "guard active == nil, !inSession," in block(queue_src, "private func pump()"),
      "GOG's download queue holds while a game runs and starts nothing then")
check("store: .local" in code(block(store, "private func localGame(_ entry: LibraryEntry) -> BCDGame"))
      and "store: .steam" in code(block(store, "private func steamGame("))
      and not re.search(r"BCDGame\([^)]*store:\s*\.epic", code(store) + code(gog_live))
      and len(re.findall(r"BCDGame\(id:", code(store))) == 2 and "gogMerge(&games)" in store,
      "the live store lists library and Steam games, GOG's and Epic's through their hooks")
epic_live = (APP / "BCDEpic/BCDLiveStoreEpic.swift").read_text()
check("epicMerge(&games)" in store and "epicState(id, installed: epic.installs[id], queue: queue)" in code(block(epic_live, "func epicMerge(_ games: inout [BCDGame])"))
      and "state: .ready" not in code(epic_live) and "return installed == nil ? .notInstalled : .ready" in code(epic_live)
      and "launch" not in code(epic_live),
      "Epic's hook lists a game as installed only when its record says so, and starts nothing itself (it hands BCDLiveStore the library entry, as GOG's does)")
check("epicAccount()," in store and "gogAccount()," in store and "BCDAccount(store: .epic" not in store,
      "Epic's account and GOG's come from their hooks")
ids = block(store, "enum BCDLiveID {")
check('id.hasPrefix("steam.")' in ids and 'id.hasPrefix("local.")' in ids and "epic" not in ids
      and "case nil:\n" in start and "GOG's and Epic's games start through gogPlayEntry and epicPlayEntry" in block(store, "private func start(_ game: BCDGame)"),
      "BCDLiveID knows Steam and library ids (GOG's and Epic's go to their hooks first): any other id starts nothing, and where Play plugs in is marked")
check('guard case .steam(let appID)? = BCDLiveID.parse(game.id) else { return }' in block(store, "func install(_ game: BCDGame, place: BCDInstallPlace)")
      and "if gog(.install, game.id) { return }" in block(store, "func install(_ game: BCDGame, place: BCDInstallPlace)")
      and "if epic(.install, game.id, place: place) { return }" in block(store, "func install(_ game: BCDGame, place: BCDInstallPlace)")
      and "guard front == .steam else { return }" in block(store, "func signIn(_ front: BCDStoreFront)"),
      "Install and sign-in: GOG's and Epic's hooks first, then Steam")

# ---- downloads: the classic calls, at once; the background task untouched ----------------------
download = code(block(store, "private func download(_ appID: Int, library: String? = nil)"))
check("if SteamOwnedLibrary.enabled && account.signedIn {\n            account.install(appID, library: library)\n        } else {\n"
      "            settled { account.install(appID, library: library) }" in download,
      "a download starts at once (SteamOwnedLibrary.install), while BCD is in front; only a start that can only fail waits for the page")
for fn in ("func install(_ game: BCDGame, place: BCDInstallPlace)", "func update(_ game: BCDGame)", "func resumeDownload(_ id: String)"):
    body = code(block(store, fn))
    # Install names the library: this device's, or the external drive's (ExternalDrives.externalInstallTarget, build 635).
    check("download(appID" in body and "settled" not in body and ".install(" not in body, f"{fn.split('(')[0]}: the download path above")
verify = code(block(store, "func verify(_ game: BCDGame)"))
check(verify.strip().endswith("SteamOwnedLibrary.shared.repair(appID)\n    }") and "SteamInstallPaths.isManaged(library: installed.library)" in verify
      and "install(appID)" in code(block(owned, "func repair(_ appID: Int)")),
      "Check files: SteamOwnedLibrary.repair at once (a download), for a game BCD downloaded, as Game details offers it")
check("SteamOwnedLibrary.shared.pause(appID)" in block(store, "func pauseDownload(_ id: String)")
      and "SteamOwnedLibrary.shared.cancelInstall(appID, installed: SteamGamesModel.shared.games.contains { $0.id == appID })"
      in block(store, "func cancelDownload(_ id: String)"),
      "Pause and Stop: the calls the classic download sheet made (the sheet is deleted, wave 3)")
# Wave 3: the classic download sheet's buttons (Install, Resume, Try again, Download the update, Check files) are
# deleted; BCDLiveStore's install, update, resume and verify (checked below) call the same SteamOwnedLibrary functions.
install = code(block(owned, "func install(_ appID: Int, library: String? = nil)"))
enqueue = code(block(owned, "private func enqueueInstall("))
held = code(block(owned, "func resumeAfterWindows("))
pump = code(block(owned, "private func pump()"))
run = code(block(owned, "private func run(_ appID: Int) async"))
check("enqueueInstall(appID, library: library)" in install and "return enqueueInstall(appID, library: nil)" in held
      and ordered(enqueue, "guard Self.enabled else { return false }", "guard signedIn else {", "queue.append(appID)", "pump()")
      and "SteamDownloadBackground.shared.downloadStarted(appID: appID," in pump
      and "SteamDownloadBackground.shared.progress(progress)" in run and "SteamDownloadBackground.shared.downloadEnded(" in run,
      "SteamOwnedLibrary.install queues the game and its pump starts iOS 26's continued-processing task (SteamDownloadBackground)")
check("SteamDownloadBackground.shared.attach(self)" in block(owned, "func start()")
      and "SteamOwnedLibrary.shared.start(); SteamOwnedLibrary.shared.reconcileSession()" in block(store, "func libraryAppeared()"),
      "BCD's interface starts the Steam library as the classic section does (which attaches the background handling)")
untouchable = ["SteamDownloadBackground", "BGTaskScheduler", "BGContinuedProcessingTask", "beginBackgroundTask", "endBackgroundTask",
               "setTaskCompleted", "pauseForBackground", "resumeAfterBackground", "didEnterBackgroundNotification"]
# The controller hub lets go of the keys it holds when BCD leaves the front (it knows nothing of downloads).
hub_text = live_files["BCDControllerHub.swift"]
hub_leaves = ("for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {" in hub_text
              and "MainActor.assumeIsolated { self?.router.releaseAll() }" in hub_text
              and not any(w in code(hub_text) for w in ("Steam", "Download", "BGTaskScheduler")))
check(hub_leaves, "the controller hub only releases its held keys when BCD leaves the front (no download task)")
# The session recorder notes when the app leaves the front (round 603): the open-session marker says "in the background", and one partial
# summary line goes into the log, which may be the last it hears of the session. It knows nothing of downloads either.
recorder_text = live_files["BCDSessionRecorderLive.swift"]
recorder_leaves = ("UIApplication.didEnterBackgroundNotification" in recorder_text and "self?.lifecycle(background: true)" in recorder_text
                   and not any(w in code(recorder_text) for w in ("Steam", "Download", "BGTaskScheduler", "beginBackgroundTask", "BGContinuedProcessingTask")))
check(recorder_leaves, "the session recorder only notes that the app left the front (the marker, a partial summary line); no download task")
touching = {name: [w for w in untouchable if w in code(text) and not (hub_leaves and name == "BCDControllerHub.swift"
                                                                      and w == "didEnterBackgroundNotification")
                   and not (recorder_leaves and name == "BCDSessionRecorderLive.swift" and w == "didEnterBackgroundNotification")]
            for name, text in live_files.items()}
check(not any(touching.values()), "no BCD file touches the background download task (only the engine does)",
      str({k: v for k, v in touching.items() if v}))
callers = {}
for name, text in live_files.items():
    stripped = code(text)
    for call in ("SteamOwnedLibrary.shared.pause(", "cancelInstall(", "SteamOwnedLibrary.shared.uninstall("):
        if call in stripped:
            callers.setdefault(call, []).append(name)
check(all(v == ["BCDLiveStore.swift"] for v in callers.values())
      and code(store).count("SteamOwnedLibrary.shared.pause(") == 1 and code(store).count("cancelInstall(") == 1,
      "only the player's Pause, Stop and Uninstall (BCDLiveStore's actions) stop a download", str(callers))
phase = block(front, ".onChange(of: scenePhase) { _, phase in")
check("guard phase == .active else { return }" in phase and "live.becameActive()" in phase
      and "SteamOwnedLibrary.shared.reconcileSession()" in block(store, "func becameActive()"),
      "BCD does nothing when the app leaves the front; back in front it reconciles Steam's session (as the classic library did)")
disappear = [m.group(0) for name, text in live_files.items() for m in re.finditer(r"\.onDisappear \{[^\n]*", code(text))]
check(not [d for d in disappear if re.search(r"Steam|download|install|pause|cancel", d, re.I)],
      "no screen stops a download when it closes", str(disappear))

ci = R / ".github/workflows/build-ipa.yml"
if ci.exists():
    check("run: python3 tests/host/check-bcd-launch.py --require-swift" in ci.read_text(), "CI runs this check")

# ---- behaviour: compile the Play routes, Steam checks and JIT callbacks -------------------------
SWIFTC = os.environ.get("SWIFTC") or shutil.which("swiftc")
rules_fn = block(games[games.index("enum SteamGamesRules {"):], "static func blocker(installed: Bool, client: Bool, signedIn: Bool, updating: Bool = false) -> String?")
direct_fn = block(games[games.index("enum SteamDirectStart {"):], "static func blocker(installed: Bool, program: String?, updating: Bool = false) -> String?")
steam_blocker = blocker_fn.replace("@MainActor ", "")
live_id = block(store, "enum BCDLiveID {")
PROGRAM = r'''
import Foundation
struct LibraryEntry {
    static let desktopID = UUID()
    static var desktopEntry: LibraryEntry { LibraryEntry(id: desktopID, desktop: true) }
    var id = UUID()
    var title = ""
    var relativePath = ""
    var bits = 0
    var desktop: Bool?
    var folderBytes: Int64?
    var steamAppID: Int?
    var steamStart: String?
    var steamProgram: String?
    var startsSteamGameDirectly: Bool { steamAppID != nil && steamStart == "game" }
}
struct DockGame {
    var id: Int; var installed: Bool; var name = "Installed"
    var library = "Library"; var installDir = "Game"
    var deckMac = false, deckMacReady = false
    var deckDepotIDs: Set<Int> = []
}
NAMES
struct SteamOwnedGame {
    var id: Int; var name: String; var simplifiedName: String?
    var deckMacDepots: Set<Int>?
    CATALOG
}
final class SteamOwnedLibrary {
    static let shared = SteamOwnedLibrary()
    static var enabled = true
    var downloads: [Int: Int] = [:]
    var item: SteamOwnedGame?
    func game(_ id: Int) -> SteamOwnedGame? { item?.id == id ? item : nil }
}
final class SteamGamesModel { static let shared = SteamGamesModel(); var games: [DockGame] = [] }
enum MadeiraDock { static var clientInstalled = true }
enum SteamSignIn { static var isSignedIn = true }
enum SteamGamesRules {
RULES
}
enum SteamDirectStart {
DIRECT
}
enum SteamPlayCheck {
BLOCKER
}
LIVEID
// Exercise the real route up to ContentView's injected Play. Keep the filesystem,
// UI, account backends and JIT transport out of this host test.
enum SteamInstallFiles { static func sizeOnDisk(appID: Int, steamApps: URL) -> Int64? { nil } }
final class LibraryModel {
    static let shared = LibraryModel()
    static let drive = URL(fileURLWithPath: "/")
    var entries: [LibraryEntry] = []
    var desktopHome = false
    var current, startingJIT: UUID?
    var error, jitNotice: String?
    STEAMENTRY
}
enum DeckMacPorts {
    MACINSTALLED
}
enum BCDDesktopHint { static func arm(games: Int) {} }
enum BCDGraphicsTip {
    static var pending = false
    static func due(_ entry: LibraryEntry) -> Bool { pending }
    static func markShown(_ entry: LibraryEntry) { pending = false }
}
struct BCDGame { let id: String }
struct LogStore {
    enum Level { case error }
    static let shared = LogStore()
    func log(_ text: String, level: Level? = nil) {}
}
final class PlayProbe {
    var startingGame: String?
    var graphicsTip: LibraryEntry?
    var launch: ((LibraryEntry) -> Void)?
    struct Store { var games: [BCDGame] = [] }
    let store = Store()
    var refreshed = false
    func refreshLibrary() { refreshed = true }
    var starting = false
    func settled(_ work: () -> Void) { work() }
    func play(_ id: String) { play(BCDGame(id: id)) }
    PLAY
    HOOKS
    START
    TIP
    ANSWER
}
enum StikJITHelper {
    static var ready = false, flaggedWithoutDebugger = false
    static let noDebuggerMessage = "No debugger"
}
final class DeckJITNetwork {
    static let shared = DeckJITNetwork()
    var busy = false, adopted = false
    func adoptIfNeeded() { adopted = true }
    func finish(reason: String) {}
}
var running = 0
func wine_process_is_running() -> Int { running }
final class JITProbe {
    enum Status { case off, testing }
    var jitStatus = Status.off
    let library = LibraryModel.shared, logStore = LogStore.shared
    var launchAfterJIT: (() -> Void)?
    var requests = 0
    func enableJIT() { requests += 1; jitStatus = .testing }
    GATE
    ENDED
}
var failed = 0
func expect(_ cond: Bool, _ what: String) { print((cond ? "PASS: " : "FAIL: ") + what); if !cond { failed += 1 } }
func reset() {
    SteamOwnedLibrary.shared.downloads = [:]
    SteamGamesModel.shared.games = [DockGame(id: 620, installed: true)]
    MadeiraDock.clientInstalled = true
    SteamSignIn.isSignedIn = true
}
let dock = LibraryEntry(steamAppID: 620, steamStart: nil, steamProgram: nil)
let direct = LibraryEntry(steamAppID: 620, steamStart: "game", steamProgram: "bin/game.exe")
let updating = "This game is still updating. Resume the update and let it finish, then play."
let partly = "Steam still lists this game as partly installed."
reset()
expect(SteamPlayCheck.blocker(LibraryEntry(steamAppID: nil)) == nil, "a game added from Files (or the desktop): no Steam check")
expect(SteamPlayCheck.blocker(dock) == nil && SteamPlayCheck.blocker(direct) == nil, "installed, client, signed in: Play")
SteamOwnedLibrary.shared.downloads = [620: 1]
expect(SteamPlayCheck.blocker(dock) == updating && SteamPlayCheck.blocker(direct) == updating, "an update downloading: wait for it")
SteamGamesModel.shared.games = [DockGame(id: 620, installed: false)]
expect(SteamPlayCheck.blocker(dock) == updating, "an update downloading is named before a partly installed record")
reset(); SteamGamesModel.shared.games = [DockGame(id: 620, installed: false)]
expect(SteamPlayCheck.blocker(dock) == partly && SteamPlayCheck.blocker(direct) == partly, "partly installed: no Play")
reset(); SteamGamesModel.shared.games = []
expect(SteamPlayCheck.blocker(dock) == partly, "a game Steam no longer lists counts as not installed")
reset(); MadeiraDock.clientInstalled = false
expect(SteamPlayCheck.blocker(dock)?.contains("Valve's client") == true && SteamPlayCheck.blocker(direct) == nil,
       "no client: BCD Dock waits, \"The game\" does not need it")
reset(); SteamSignIn.isSignedIn = false
expect(SteamPlayCheck.blocker(dock)?.contains("signed in") == true && SteamPlayCheck.blocker(direct) == nil,
       "signed out: BCD Dock waits, \"The game\" does not need a sign-in")
reset()
expect(SteamPlayCheck.blocker(LibraryEntry(steamAppID: 620, steamStart: "game", steamProgram: ""))?.contains("No program") == true,
       "\"The game\" without a program: pick one first")
let uuid = UUID()
expect(BCDLiveID.parse(BCDLiveID.steam(620)) == .steam(620) && BCDLiveID.parse(BCDLiveID.local(uuid)) == .local(uuid),
       "Steam and library ids round-trip")
expect(BCDLiveID.parse("epic.deathsdoor") == nil && BCDLiveID.parse("gog.moonscars") == nil && BCDLiveID.parse("steam.x") == nil,
       "BCDLiveID: Epic, GOG (its hook's) and malformed ids are none of Steam's or the library's")
let store = PlayProbe(), library = LibraryModel.shared
var launches: [LibraryEntry] = []
store.launch = { launches.append($0) }
let local = LibraryEntry(id: uuid, title: "From Files")
library.entries = [local]
let steam = BCDLiveID.steam(620)
library.current = uuid
store.play(steam)
expect(launches.isEmpty, "do not dispatch a second game during an active session")
library.current = nil
SteamOwnedLibrary.shared.item = SteamOwnedGame(id: 620, name: "Catalog", simplifiedName: "目录名")
for (id, title) in [("gog", "gog"), ("epic", "epic"), ("ea", "ea"), ("amazon", "amazon"),
                    (BCDLiveID.local(local.id), local.title), (BCDLiveID.local(LibraryEntry.desktopID), ""), (steam, "目录名")] {
    launches = []
    BCDGraphicsTip.pending = true
    store.play(id)
    let route = id == BCDLiveID.local(LibraryEntry.desktopID) ? "desktop" : String(id.prefix { $0 != "." })
    expect(launches.isEmpty && store.graphicsTip?.title == title, "graphics tip holds \(route)")
    store.graphicsTipAnswered()
    store.graphicsTipAnswered()
    expect(launches.map { $0.title } == [title] && !BCDGraphicsTip.pending, "acknowledging the tip plays \(route) once")
}
expect(launches.first?.steamAppID == 620, "Steam profile belongs to the selected app")
launches = []
SteamOwnedLibrary.shared.item?.simplifiedName = nil
store.play(steam)
SteamOwnedLibrary.enabled = false
store.play(steam)
SteamOwnedLibrary.enabled = true
SteamOwnedLibrary.shared.item = nil
store.play(steam)
let saved = LibraryEntry(title: "Custom", relativePath: "Old", steamAppID: 620)
library.entries = [saved]
store.play(steam)
expect(launches.last?.id == saved.id && launches.last?.relativePath == "Library/common/Game",
       "the stored profile follows the current Steam install")
expect(launches.map { $0.title } == ["Catalog", "Installed", "Installed", "Custom"], "Steam title fallback and saved title")
launches = []
store.play("unknown.620")
store.play(BCDLiveID.local(UUID()))
SteamOwnedLibrary.shared.downloads[620] = 1
store.play(steam)
expect(launches.isEmpty && library.error == updating, "unknown, removed and updating Windows games do not start")
launches = []
SteamOwnedLibrary.shared.downloads = [:]
SteamGamesModel.shared.games = []
store.play(steam)
expect(store.refreshed && launches.isEmpty, "missing Steam install refreshes instead of starting")
launches = []
SteamGamesModel.shared.games = [DockGame(id: 620, installed: true, deckMac: true)]
MadeiraDock.clientInstalled = false
BCDGraphicsTip.pending = true
store.play(steam)
expect(launches.map { $0.title } == ["Custom"] && store.graphicsTip == nil, "Mac dispatch does not need the Windows client or tip")

launches = []
SteamOwnedLibrary.shared.item = SteamOwnedGame(id: 620, name: "Catalog", deckMacDepots: [11])
SteamGamesModel.shared.games = [DockGame(id: 620, installed: true, deckDepotIDs: [22])]
store.play(steam)
expect(launches.isEmpty, "unrelated depots cannot bypass the Windows blocker")
SteamGamesModel.shared.games = [DockGame(id: 620, installed: true, deckDepotIDs: [11, 22])]
store.play(steam)
expect(launches.count == 1, "imported Mac installs use the same Mac route")

let probe = JITProbe()
var resumed: [UUID] = []
func request(_ id: UUID) -> Bool {
    probe.jitReadyForLaunch(entry: id, then: { resumed.append(id) })
}
DeckJITNetwork.shared.busy = true
expect(!request(uuid) && probe.launchAfterJIT == nil && probe.requests == 0, "busy JIT transport refuses a new launch")
DeckJITNetwork.shared.busy = false
expect(!request(uuid) && !request(UUID()) && library.startingJIT == uuid && probe.requests == 1,
       "a second Play cannot replace the pending launch")
StikJITHelper.ready = true
probe.launchAfterJITEnded(started: true)
probe.launchAfterJITEnded(started: true)
expect(resumed == [uuid] && library.startingJIT == nil, "successful JIT resumes only the original game, once")
resumed = []
expect(request(uuid) && DeckJITNetwork.shared.adopted && probe.requests == 1 && resumed.isEmpty,
       "ready JIT leaves the immediate launch to its caller")
for reason in ["failure", "not ready", "session", "process"] {
    StikJITHelper.ready = false
    probe.jitStatus = .off
    resumed = []
    expect(!request(uuid) && library.startingJIT == uuid, "queue before \(reason)")
    StikJITHelper.ready = reason != "not ready"
    library.current = reason == "session" ? uuid : nil
    running = reason == "process" ? 1 : 0
    probe.launchAfterJITEnded(started: reason != "failure")
    expect(resumed.isEmpty && probe.launchAfterJIT == nil && library.startingJIT == nil,
           "no stale JIT continuation after \(reason)")
    library.current = nil
    running = 0
}
exit(failed == 0 ? 0 : 1)
'''
if not SWIFTC:
    print("SKIP: no swiftc for the compiled checks")
    if args.require_swift:
        check(False, "swiftc is required (--require-swift)")
else:
    names = block((APP / "SwiftSteam/Library/SteamAppInfo.swift").read_text(), "enum BCDSteamNames {")
    hook_stubs = "\n".join(f'func {name}PlayEntry(_ game: BCDGame) -> LibraryEntry? {{ '
                           f'game.id == "{name}" ? LibraryEntry(title: game.id) : nil }}' for name in hooks)
    snippets = {
        "RULES": rules_fn, "DIRECT": direct_fn, "BLOCKER": steam_blocker, "LIVEID": live_id,
        "NAMES": names, "CATALOG": block(owned, "var catalogName: String"),
        "MACINSTALLED": block(mac, "static func installed(_ game: DockGame,"), "PLAY": play_game,
        "STEAMENTRY": steam_entry, "HOOKS": hook_stubs, "START": start, "TIP": tip, "ANSWER": answered,
        "GATE": jit.removeprefix("private "), "ENDED": ended.removeprefix("private "),
    }
    source = re.sub(r"(?m)^ *([A-Z]+)$", lambda match: snippets[match[1]], PROGRAM)
    with tempfile.TemporaryDirectory(prefix="bcd-launch-") as tmp:
        folder = Path(tmp)
        (folder / "main.swift").write_text(source)
        exe = folder / "check"
        build = subprocess.run([SWIFTC, "-swift-version", "5", "-o", str(exe), str(folder / "main.swift")],
                               capture_output=True, text=True)
        check(build.returncode == 0, "Play routes, Steam checks, IDs and JIT continuation compile on the host with stubs", build.stderr[-3000:])
        if build.returncode == 0:
            result = subprocess.run([str(exe)], capture_output=True, text=True)
            sys.stdout.write(result.stdout)
            check(result.returncode == 0, "Play routes, Steam checks, IDs and JIT continuation behave as expected", result.stderr[-2000:])

print("check-bcd-launch:", "FAIL" if failures else "PASS")
sys.exit(1 if failures else 0)
