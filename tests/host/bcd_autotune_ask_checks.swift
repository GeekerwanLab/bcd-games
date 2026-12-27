// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 thebcd69 (BCD)
// BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md.
// Modified 2026-12-27 for GLaDiOS. Check the localized pending-fix prompt and preserve quoted diagnostics.
// Modified 2026-12-27 for GLaDiOS. Exercise the production alert renderer, rule scan and language changes.
// Modified 2026-12-27 for GLaDiOS. Check conditional rule actions, memory tiers and same-ID overrides.
// Modified 2026-12-27 for GLaDiOS. Exercise optional DXMT, .NET and Dock explanations in both languages.
// Modified 2026-12-27 for GLaDiOS. Cover overrides that reuse a built-in lead and cached guidance.

import Foundation

private func makeOffer(windowsPath: String, state: AutoTuneState, ask: Bool = false) -> AutoTuneOffer {
    let report = AutoTuneReport(outcome: "crashed", stage: 1, seconds: 3, presents: 0, dock: false, d3d12: false,
                                matched: [], evidence: [])
    return AutoTuneOffer(title: "Game", windowsPath: windowsPath, report: report, state: state, reason: "It helps.", ask: ask)
}

@main enum Checks {
    static var failures = 0
    static func check(_ what: String, _ ok: Bool) {
        print((ok ? "PASS: " : "FAIL: ") + what)
        if !ok { failures += 1 }
    }

    static func checkReasons(_ rules: [AutoTuneRule], _ path: String, _ language: String) {
        let cases = [
            ("pool-split-exhausted", "JIT", "分段分配", "split pool"),
            ("mfplay-dll-optin", "mfplay.dll", "播放组件", "Wine's mfplay.dll"),
            ("bgfx-opengl-no-context", "BGFX", "桌面版 OpenGL", "Desktop OpenGL"),
            ("swap-8gb-memory-kill-sure", "3072 MB", "交换文件", "swap file"),
            ("swap-16gb-memory-kill-sure", "3072 MB", "交换文件", "swap file"),
            ("dxmt-hang-fresh-set", "Direct3D 11", "已知问题", "one known cause"),
            ("dotnet-stub-page-tail-read", ".NET", "内存访问顺序", "stricter memory ordering"),
            ("rockstar-launcher-steam-113-trace", "113", "通用提示", "generic"),
            ("dock-steamapi-create-pipe-trace", "create pipe failed", "注册表值", "registry values")
        ]
        for (id, diagnostic, chinese, english) in cases {
            guard let rule = rules.first(where: { $0.id == id }) else { check("missing rule \(id)", false); continue }
            var state = AutoTuneState(status: "trying")
            state.candidateRule = id
            state.candidate = rule.lines
            var offer = makeOffer(windowsPath: path, state: state)
            offer.candidateReason = rule.reason
            offer.reason = AutoTuneState.deckRuleReason(id) ?? rule.reason
            for lang in ["zh-Hans", "en"] {
                UserDefaults.standard.set(lang, forKey: language)
                let text = AutoTuneAsk.message(offer)
                check("\(lang) pending \(id) explains the option without committing to it",
                      AutoTuneAsk.asks(offer) && AutoTuneAsk.layer(state, path).isEmpty
                      && text.contains(diagnostic) && text.contains(lang == "zh-Hans" ? chinese : english)
                      && !text.contains("下次将") && !text.contains("下次会") && !text.contains("Auto-tune will try")
                      && !text.lowercased().contains("the next start ")
                      && (lang != "zh-Hans" || !text.contains("iOS closed the game")))
                let custom = "Why? › Not now › 下次将尝试分段分配。Auto-tune will try Desktop OpenGL on the next start. The next start records this."
                var overridden = offer
                overridden.candidateReason = custom
                overridden.reason = AutoTuneState.deckRuleReason(id) ?? custom
                overridden.report.dialogs = [custom]
                check("\(lang) \(id) preserves both dialog and override", AutoTuneAsk.message(overridden).components(separatedBy: custom).count == 3)
                AutoTuneAsk.approve(state, path)
                check("\(lang) approved \(id) has the normal result and parameters",
                      !AutoTuneAsk.asks(offer) && AutoTuneAsk.message(offer) == offer.message
                      && AutoTuneAsk.layer(state, path) == state.layerLines && !state.layerLines.isEmpty)
                AutoTuneAsk.forget(path)
            }
        }
    }

    static func checkReasonFields(_ rules: [AutoTuneRule], _ offer: AutoTuneOffer, _ language: String) {
        guard let ea = rules.first(where: { $0.id == "eaapp-origin-stub-direct-start" }),
              let lead = ea.lead, lead != ea.reason, let translated = AutoTuneState.deckRuleReason(ea.id),
              let dock = rules.first(where: { $0.id == "dock-steam-client-lacks-interface-adapter" }),
              let dockLead = dock.lead else { check("missing reason or lead fixture", false); return }

        // An override can reuse the memory rule's lines under the EA rule's ID.
        var candidate = offer
        candidate.state.candidateRule = ea.id
        candidate.reason = translated
        for (kind, raw) in [("original", ea.reason), ("lead", lead), ("custom", "user note"), ("empty", "")] {
            candidate.candidateReason = raw
            for lang in ["zh-Hans", "en"] {
                UserDefaults.standard.set(lang, forKey: language)
                var expected = offer
                expected.state.candidateRule = nil
                expected.reason = lang == "zh-Hans" && raw == ea.reason ? translated : raw
                for approved in [false, true] {
                    if approved { AutoTuneAsk.approve(candidate.state, offer.windowsPath) }
                    check("\(lang) \(kind) reason, approved=\(approved)",
                          AutoTuneAsk.asks(candidate) == !approved
                          && AutoTuneAsk.layer(candidate.state, offer.windowsPath) == (approved ? offer.state.layerLines : [])
                          && AutoTuneAsk.message(candidate) == expected.message(waitingForApproval: !approved))
                }
                AutoTuneAsk.forget(offer.windowsPath)
            }
        }
        var cached = AutoTuneState()
        cached.known = dock.id
        for (field, text) in [("lead", dockLead), ("reason", dock.reason)] {
            let old = text.replacingOccurrences(of: "GLaDiOS", with: "iDeck")
            check("cached Dock \(field) updates only original text",
                  old != text && cached.deckCachedCopy(old) == text && cached.deckCachedCopy(old + "!") == old + "!")
        }
    }

    static func checkMemory(_ path: String, _ language: String) {
        let rules = AutoTune.rules(), signals = AutoTuneEngine.signals(rules)
        checkReasons(rules, path, language)
        let scanner = AutoTuneLogScanner(signals: signals)
        scanner.feed(Data("[device] model=Test ram=12288 MB\n[footprint] rev=ml358 phys=6050 MB (peak 6050 MB)\n".utf8))
        scanner.finish()
        let end = AutoTuneSessionEnd(seconds: 30, killed: true, limitMB: 6144)
        let report = AutoTuneEngine.report(end, scanner, rules: rules, signals: signals)
        let next = AutoTuneEngine.advance(AutoTuneState(), report: report, rules: rules, userKeys: [], fingerprint: "test", log: nil)
        let lines = ["swap-mb = 6144", "swap-mode = 2", "swap-min-mb = 1"]
        let id = "swap-12gb-memory-kill-sure"
        check("12 GB memory rule at 6050/6144 MB", report.memoryPct == 98 && next.candidateRule == id && next.candidate == lines)
        let offer = AutoTuneOffer(title: "Game", windowsPath: path, report: report, state: next,
                                  reason: rules.first { $0.id == id }?.reason)
        for lang in ["zh-Hans", "en"] {
            UserDefaults.standard.set(lang, forKey: language)
            let zh = lang == "zh-Hans"
            let message = AutoTuneAsk.message(offer)
            check("\(lang) memory diagnosis makes no promise before consent",
                  AutoTuneAsk.asks(offer) && AutoTuneAsk.layer(next, path).isEmpty
                  && message.contains("6050 MB") && message.contains("6 GB") && message.contains(lines.joined(separator: "; "))
                  && message.contains(zh ? "6144 MB 的交换文件" : "a 6144 MB swap file")
                  && message.contains(zh ? "「下次启动时尝试」" : "“Try it next start”")
                  && message.contains(zh ? "「暂不」" : "“Not now”")
                  && !message.contains("会尝试其他内存设置") && !message.contains("tries other memory settings")
                  && !message.contains("下次启动将尝试") && !message.contains("The next start tries:"))
            check("\(lang) game page names the matching action",
                  AutoTuneAsk.pageStatus(lines).contains(zh ? "尝试建议的修复方案" : "Try the suggested fix"))
            var empty = offer
            empty.reason = nil
            check("\(lang) no reason leaves the complete prompt", AutoTuneAsk.message(empty).contains("swap-min-mb = 1.\n\n"))
        }
        AutoTuneAsk.approve(next, path)
        check("approval restores the automatic memory attempt",
              !AutoTuneAsk.asks(offer) && AutoTuneAsk.layer(next, path) == lines && AutoTuneAsk.message(offer) == offer.message
              && offer.message.contains("The next start tries: " + lines.joined(separator: "; ")))
        AutoTuneAsk.forget(path)
        checkReasonFields(rules, offer, language)
    }

    static func main() {
        let defaults = UserDefaults.standard
        for k in [AutoTuneAsk.key, "madeira.autotune.ask.approved", "madeira.autotune.ask.declined"] { defaults.removeObject(forKey: k) }
        let language = "GLaDiOS.interfaceLanguage"
        defaults.set("en", forKey: language)
        let path = "C:\\Games\\Game.exe"
        var s = AutoTuneState()
        s.status = "trying"
        s.kept = ["env.A = 1"]
        s.candidate = ["env.B = 1"]

        // Off: everything as always.
        check("off by default (no key stored)", !AutoTuneAsk.on)
        check("off: nothing waits and the layer is auto-tune's own", AutoTuneAsk.waiting(s, path).isEmpty && AutoTuneAsk.layer(s, path) == s.layerLines)
        let offer = makeOffer(windowsPath: path, state: s)
        check("off: the result asks nothing, is never held back and offers no undo",
              !AutoTuneAsk.asks(offer) && !AutoTuneAsk.quiet(offer) && !AutoTuneAsk.offersUndo(makeOffer(windowsPath: path, state: { var f = s; f.status = "found"; return f }())))
        AutoTuneAsk.forget(path)
        check("off: forgetting writes nothing", defaults.object(forKey: "madeira.autotune.ask.approved") == nil && defaults.object(forKey: "madeira.autotune.ask.declined") == nil)

        // On.
        defaults.set(true, forKey: AutoTuneAsk.key)
        check("on: the new fix waits", AutoTuneAsk.waiting(s, path) == ["env.B = 1"])
        check("on: a start gets only what auto-tune kept", AutoTuneAsk.layer(s, path) == ["env.A = 1"])
        check("on: the result asks", AutoTuneAsk.asks(offer) && !AutoTuneAsk.quiet(offer))
        check("on: its words say nothing changes without a yes, and drop the restart line",
              AutoTuneAsk.message(offer).contains("Auto-tune would try: env.B = 1") && AutoTuneAsk.message(offer).contains("Nothing changes until you say so")
              && !AutoTuneAsk.message(offer).contains("Restart BCD and play again"))
        let automatic = "The next start tries: env.B = 1. It helps. Restart GLaDiOS and play again."
        let english = "Auto-tune would try: env.B = 1. It helps.\n\nNothing changes until you say so. Choose “Try it next start” and restart GLaDiOS to try the fix. “Not now” keeps your settings and the suggestion on the game’s page."
        check("the English prompt uses the GLaDiOS name and removes the direct restart instruction",
              offer.message == automatic && AutoTuneAsk.message(offer) == english)
        defaults.set("zh-Hans", forKey: language)
        var localized = offer
        let quote = "下次启动将尝试 env.B = 1. 请重启 GLaDiOS 后再试。"
        let dialog = "游戏提示「\(quote)」\n\n"
        localized.reason = quote
        localized.report.dialogs = [quote]
        let instructions = "\n\n选择「下次启动时尝试」并重启 GLaDiOS 后才会生效。选择「暂不」会保留当前设置和游戏详情页上的建议。"
        let expected = dialog + "自动调优建议下次启动尝试 env.B = 1. \(quote)" + instructions
        check("localized ask changes only the automatic instructions",
              localized.message == dialog + "下次启动将尝试 env.B = 1. \(quote) 请重启 GLaDiOS 后再试。"
              && AutoTuneAsk.message(localized) == expected)
        let unfamiliar = "Why? › Not now › Restart BCD and play again. " + automatic
        localized.report.dialogs = [unfamiliar]
        localized.state.candidate = ["env.B = " + unfamiliar]
        localized.reason = unfamiliar
        check("an unfamiliar message keeps its text and controls",
              AutoTuneAsk.message(localized) == "游戏提示「\(unfamiliar)」\n\n自动调优建议下次启动尝试 env.B = \(unfamiliar). \(unfamiliar)" + instructions)
        defaults.set("en", forKey: language)
        check("switching back updates the same offer", AutoTuneAsk.message(offer) == english)
        checkMemory(path, language)
        var retry = s; retry.candidate = []
        check("a retry with nothing changed needs no yes", AutoTuneAsk.waiting(retry, path).isEmpty && AutoTuneAsk.layer(retry, path) == retry.layerLines)
        let same = makeOffer(windowsPath: path, state: retry)
        check("unchanged retry has no approval instructions", AutoTuneAsk.message(same) == same.message && same.message.contains("same settings"))
        var none = s; none.candidate = nil
        check("no candidate: nothing waits", AutoTuneAsk.waiting(none, path).isEmpty)
        let absent = makeOffer(windowsPath: path, state: none)
        check("without a candidate the renderer adds nothing", absent.message.isEmpty && AutoTuneAsk.message(absent).isEmpty)
        var already = s; already.candidate = ["env.A = 1"]
        check("a candidate the game already has does not wait", AutoTuneAsk.waiting(already, path).isEmpty)

        AutoTuneAsk.decline(s, path)
        check("Not now: the same fix is not asked about again (held back), and still waits", AutoTuneAsk.quiet(offer) && AutoTuneAsk.waiting(s, path) == ["env.B = 1"])
        var other = s; other.candidate = ["env.C = 1"]
        check("... but another fix is asked about", !AutoTuneAsk.quiet(makeOffer(windowsPath: path, state: other)))
        check("the Windows path's case does not matter", AutoTuneAsk.quiet(makeOffer(windowsPath: path.uppercased(), state: s)))

        AutoTuneAsk.approve(s, path)
        check("Try it: nothing waits, the start gets the whole layer", AutoTuneAsk.waiting(s, path).isEmpty && AutoTuneAsk.layer(s, path) == s.layerLines
              && !AutoTuneAsk.quiet(offer) && !AutoTuneAsk.asks(offer))
        check("the yes is for that fix only: the next one waits again", AutoTuneAsk.waiting(other, path) == ["env.C = 1"])
        check("each answer is logged", LogStore.shared.lines.contains { $0.contains("said yes to env.B = 1") } && LogStore.shared.lines.contains { $0.contains("put off env.B = 1") })

        var found = s; found.status = "found"; found.candidate = nil; found.kept = ["env.A = 1", "env.B = 1"]
        check("once a fix was kept the result offers Undo", AutoTuneAsk.offersUndo(makeOffer(windowsPath: path, state: found)))
        check("... not for the What happened? question", !AutoTuneAsk.offersUndo(makeOffer(windowsPath: path, state: found, ask: true)))
        AutoTuneAsk.forget(path)
        check("Undo forgets the answers", AutoTuneAsk.waiting(s, path) == ["env.B = 1"] && !AutoTuneAsk.quiet(offer))

        var optin = AutoTuneState(); optin.kept = ["env.MADEIRA_OPTIN_DLLS = a"]; optin.candidate = ["env.MADEIRA_OPTIN_DLLS = b"]
        check("a list line that adds up (opt-in DLLs) keeps only the kept names while the new one waits",
              AutoTuneAsk.layer(optin, path) == ["env.MADEIRA_OPTIN_DLLS = a"] && optin.layerLines != AutoTuneAsk.layer(optin, path))

        for k in [AutoTuneAsk.key, "madeira.autotune.ask.approved", "madeira.autotune.ask.declined"] { defaults.removeObject(forKey: k) }
        print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
