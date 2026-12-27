#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright 2026 thebcd69 (BCD)
# BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.
# Modified 2026-12-27 for GLaDiOS. Check that the confirmation state reaches the candidate explanation.
# Modified 2026-12-27 for GLaDiOS. Isolate host preferences and verify the current Ask alert and localized prompt.
# Modified 2026-12-27 for GLaDiOS. Compile the production offer and exercise a real memory rule in both languages.
"""Auto-tune's "Ask before trying a fix" (Porthole port, item 10; app/Madeira/AutoTuneAsk.swift). No iPhone.

1. The rules, compiled with AutoTuneCore.swift and AutoTune.swift (tests/host/bcd_autotune_ask_checks.swift): off changes nothing; on, a
   new fix waits for the player's yes, Not now is not asked again, Try it lets the next start have it, Undo forgets the answers.
2. Off path, on the source: every hook goes through AutoTuneAsk, which with the switch off returns auto-tune's own values; the switch is
   a UserDefaults bool (absent: off), shown in Settings only while auto-tune is on.
3. The alert, the game page and the Settings row; the workflow.
check-autotune.py registers every new line outside AutoTune*.swift that names auto-tune.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

R = Path(__file__).resolve().parents[2]
APP = R / "app/Madeira"
failures = []


def check(what, cond, detail=""):
    print(("PASS: " if cond else "FAIL: ") + what + (f"\n      {detail}" if detail and not cond else ""))
    if not cond:
        failures.append(what)
    return cond


def ordered(text, *fragments):
    """Missing or reordered source anchors fail a check without aborting the rest."""
    for fragment in fragments:
        _, match, text = text.partition(fragment)
        if not match:
            return False
    return True


ask = (APP / "AutoTuneAsk.swift").read_text()
glue = (APP / "AutoTune.swift").read_text()
views = (APP / "AutoTuneViews.swift").read_text()
page = (APP / "BCDGamePage.swift").read_text()
page_live = (APP / "BCDGamePageLive.swift").read_text()
sections = (APP / "BCDSettingsSections.swift").read_text()
settings_live = (APP / "BCDSettingsLive.swift").read_text()

# ---- 1. behaviour
swiftc = shutil.which("swiftc")
if not swiftc:
    check("swiftc for the behaviour checks", "--require-swift" not in sys.argv)
else:
    with tempfile.TemporaryDirectory(prefix="bcd-autotune-ask-") as tmp:
        exe = Path(tmp) / "bcd-autotune-ask-checks"
        # Both the harness and AutoTuneAsk use this in-memory store, never the player's defaults.
        prefs = Path(tmp) / "Preferences.swift"
        prefs.write_text("""// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
@_exported import Combine
final class UserDefaults {
    static let standard = UserDefaults()
    private var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
}
""")
        r = subprocess.run(["nice", "-n", "17", swiftc, "-O", "-j1", "-num-threads", "1", "-whole-module-optimization",
                            "-parse-as-library", "-swift-version", "5", "-o", exe, APP / "AutoTuneCore.swift",
                            APP / "AutoTuneRules.generated.swift", R / "app/GLaDiOS/Core/DeckProductText.swift",
                            APP / "AutoTune.swift", APP / "AutoTuneAsk.swift", R / "tests/host/autotune_glue_stubs.swift",
                            prefs, R / "tests/host/bcd_autotune_ask_checks.swift"],
                           capture_output=True, text=True)
        if check("AutoTuneAsk.swift compiles with auto-tune's core and its harness", r.returncode == 0, (r.stderr or r.stdout)[-3000:]):
            docs = Path(tmp) / "docs"
            docs.mkdir()
            r = subprocess.run([str(exe)], capture_output=True, text=True, timeout=120,
                               env={"HOME": tmp, "CFFIXED_USER_HOME": tmp, "TMPDIR": tmp, "AUTOTUNE_TEST_DOCS": str(docs)})
            lines = r.stdout.splitlines()
            failed = [line for line in lines if line.startswith("FAIL")]
            n = sum(line.startswith("PASS") for line in lines)
            check(f"the Swift harness: {n} passed, {len(failed)} failed",
                  r.returncode == 0 and "ALL PASS" in lines and not failed,
                  "\n".join(failed) or (r.stderr or r.stdout)[-1500:])
            check("the localized pending-fix regression ran and passed",
                  "PASS: localized ask changes only the automatic instructions" in lines)
            check("a real memory kill waits for confirmation in both languages",
                  all(f"PASS: {lang} memory diagnosis makes no promise before consent" in lines
                      for lang in ("en", "zh-Hans")))
            check("candidate explanations run before consent in both languages",
                  all(f"PASS: {lang} pending {rule} explains the option without committing to it" in lines
                      for lang in ("en", "zh-Hans")
                      for rule in ("pool-split-exhausted", "mfplay-dll-optin", "bgfx-opengl-no-context",
                                   "swap-8gb-memory-kill-sure", "swap-16gb-memory-kill-sure")))

# ---- 2. off path
check("the switch is a UserDefaults bool, off while absent", 'static let key = "madeira.autotune.ask"' in ask
      and "static var on: Bool { UserDefaults.standard.bool(forKey: key) }" in ask)
check("nothing waits while it is off, and the layer is then auto-tune's own",
      "guard on, let next = state.candidate, !next.isEmpty else { return [] }" in ask
      and "waiting(state, windowsPath).isEmpty ? state.layerLines : AutoTuneState.merge(state.kept, [])" in ask)
check("the launch file gets AutoTuneAsk.layer (auto-tune's layer while off), and the start says when a fix waits",
      # round 707 (agent M1 S6): the layer is named first, so a start that gets none can say what held it back
      "let layer = AutoTuneAsk.layer(s, path)\n        let lines = layer.filter { !blocked.contains(AutoTuneRules.key($0)) }" in glue
      and "waits for the player's yes (Ask before trying a fix); this start runs without it" in glue)
check("the session's marker records what the start really got, only while the switch is on",
      "if AutoTuneAsk.on { m.layer = AutoTuneAsk.layer(state(entry.windowsPath), entry.windowsPath)" in glue)
post = glue.partition("            // madeira-bcd (Porthole port, item 10): the player put this very fix off")[2]
check("a result about a fix the player put off is held back (logged), before the one place that posts a result",
      ordered(post, "if AutoTuneAsk.quiet(offer) {", "result not shown, the fix it would try waits", "return",
              "AutoTuneOffers.shared.offer = offer") and post.count("AutoTuneOffers.shared.offer = offer") == 1)
alert = views.partition("struct AutoTuneAlert: ViewModifier {")[2]
pending, _, result = alert.partition("} else if AutoTuneAsk.asks(offer) {")[2].partition("} else {")
check("the alert asks about the exit first, then a played game's suggestion, then a pending fix, then the ordinary result",
      ordered(alert, "if offer.ask {", "} else if offer.state.asksSuggestion {", "} else if AutoTuneAsk.asks(offer) {",
              "} else {", 'Button("Close GLaDiOS")'))
check("the ask: Try it next start, Stop for this game, Not now (no restart from it)",
      ordered(pending, 'Button("Try it next start") { AutoTuneAsk.approve(offer.state, offer.windowsPath); offers.offer = nil }',
              'Button("Stop for this game", role: .destructive) {', "AutoTune.setOn(offer.windowsPath, false)", "offers.offer = nil",
              'Button("Not now", role: .cancel) { AutoTuneAsk.decline(offer.state, offer.windowsPath); offers.offer = nil }')
      and alert.count("exit(0)") == 1 and "exit(0)" not in pending)
check("only Close GLaDiOS exits, in the ordinary result with a candidate",
      alert.count('Button("Close GLaDiOS")') == 1
      and re.search(r'if offer\.state\.candidate != nil \{\s*Button\("Close GLaDiOS"\) \{[^{}]*\n\s*exit\(0\)\s*\}', result))
check("Undo only when the switch is on and lines were kept; it is the page's Undo",
      ordered(result, "if AutoTuneAsk.offersUndo(offer) {", "AutoTune.reset(offer.windowsPath)", "AutoTuneAsk.forget(offer.windowsPath)")
      and "on && !offer.ask && offer.state.status == \"found\" && !offer.state.kept.isEmpty" in ask)
check("the words: the ask's own while a fix waits, else the result's as always",
      ordered(alert, "let words = displayOffer", "} message: { offer in", "let display = words ?? offer",
              "let message = AutoTuneAsk.asks(offer) ? AutoTuneAsk.message(display) : display.message",
              "display.state.candidate == nil ? Text(message) : Text(verbatim: message)"))
check("the result and pending prompt share a renderer without rewriting complete messages",
      ordered(glue, "struct AutoTuneOffer: Equatable {", "var message: String {",
              "return message(waitingForApproval: false)", "func message(waitingForApproval: Bool)",
              'copy.deckText("下次启动将尝试 ", "The next start tries: ")', 'text += c.joined(separator: "; ") + "."',
              'if let reason = candidateExplanation(copy, pending: pending) { text += " " + reason }',
              'copy.deckText(" 请重启 GLaDiOS 后再试。", " Restart GLaDiOS and play again.")')
      and "offer.message(waitingForApproval: asks(offer))" in ask)

# ---- 3. page, Settings, CI
check("the game page: the waiting fix in the status line and a Try the suggested fix row (only while one waits)",
      ordered(page, "var waiting: [String] = []", "if !tuning.waiting.isEmpty {", 'title: "Try the suggested fix"', "model.request(.approveTuning)")
      and "func approveTuning(_ game: BCDGame) {}" in page and "var waiting = tuned.on ? AutoTuneAsk.waiting(state, path) : []" in page_live   # var since round 670 (I1: a suggestion fills it too)
      and "if !waiting.isEmpty { status = AutoTuneAsk.pageStatus(waiting) }" in page_live
      and "if tuned.on, waiting.isEmpty, let lines = state.suggestion, !lines.isEmpty {" in page_live
      and "AutoTuneAsk.approve(AutoTune.state(path), path)" in page_live)
check("Settings › Logs › After a crash has the switch, off by default, under Auto-tune and only while it is on",
      ordered(sections, 'BCDSettingsGroup(title: "After a crash")', '"autotune"), title: "Auto-tune"', "if backend.crashTuning {",
              '"askfix"), title: "Ask before trying a fix"', "isOn: backend.asksBeforeFix) { backend.setAsksBeforeFix($0) }")
      and "var asksBeforeFix: Bool { false }" in sections
      and "UserDefaults.standard.set(on, forKey: AutoTuneAsk.key)" in settings_live)
# The fork records dated modifications before or after the original, contiguous BCD header.
check("the new file is BCD's own and in the project",
      re.match(r"(?:// Modified \d{4}-\d{2}-\d{2} for GLaDiOS\. [^\n]+\n)*"
               r"// SPDX-License-Identifier: GPL-3\.0-only\n// Copyright 2026 thebcd69 \(BCD\)\n"
               r"// BCD Material: additional terms under GPL-3\.0 section 7 apply; see LICENSE-BCD\.md\.\n", ask)
      and "AutoTuneAsk.swift in Sources" in (R / "app/Madeira.xcodeproj/project.pbxproj").read_text())
check("no timer, observer or environment read in it", not re.search(r"Timer|NotificationCenter|getenv\(|DispatchSource", ask))
check("the workflow runs this check", "run: python3 tests/host/check-autotune-ask.py" in
      (line.strip() for line in (R / ".github/workflows/build-ipa.yml").read_text().splitlines()))

print("FAILED: ask before trying a fix" if failures else "PASS: ask before trying a fix")
sys.exit(1 if failures else 0)
