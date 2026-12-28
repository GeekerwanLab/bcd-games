#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
"""Exercise the event queue, window list and the real Wine poll with mock window owners."""
from pathlib import Path
import subprocess
import tempfile


native = Path(__file__).resolve().parents[2]
winios = native / "app/Madeira/Winios"
w = (winios / "Winios.m").read_text()
h = (winios / "Winios.h").read_text()
d = (native / "build/win32u-unix/driver_ios.c").read_text()


def between(source, left, right):
    begin = source.index(left)
    return source[begin:source.index(right, begin)]


window = between(h, "#define WINIOS_CENSUS_IMAGE", "\n") + "\n"
window += between(h, "#define WINIOS_WINLIST_MAX", "/* Main thread. */")
menu = between(w, "static _Atomic int g_winlist_wanted;", "void winios_pDestroyWindow(HWND hwnd) {")
clock = between(menu, "static uint64_t winios_winlist_now_ns(void) {", "\n}")
menu = menu.replace(clock, "static uint64_t winios_winlist_now_ns(void) { return test_ns;")
mouse = between(w, "#define MOUSEEVENTF_MOVE ", "extern void winios_drv_post_mouse")
queue = between(w, "#define WINIOS_RING_SIZE", "static _Atomic unsigned int g_text_generation;")
queue += between(w, "static void winios_q_push_ev(", "static void winios_game_cursor_touch")
click = between(w, "static void deck_focus_click(uint64_t session, uint64_t start, int x, int y) {",
                "void winios_compositor_set_backgrounded")
poll = between(d, "static void ios_window_menu_poll(void)", "/* From winios_drv_window_pos_changed,")
for name in ("winios_pDestroyWindow", "winios_window_frame", "winios_window_geometry",
             "winios_window_visibility", "winios_compositor_set_backgrounded", "winios_compositor_set_hidden"):
    signature = ("int " if name == "winios_compositor_set_hidden" else "void ") + name + "("
    assert "deck_focus_cancel();" in w[w.index(signature):][:220], name
assert "void winios_session_reset(void) {\n    deck_focus_reset();" in w
assert w.count('#include "DeckRDRFocus.h"') == 1

fixture = Path(__file__).resolve().with_name("MinimizedFocus.m")
with tempfile.TemporaryDirectory(prefix="gladios-minimized-") as directory:
    for name, text in (("window", window), ("menu", menu), ("q", mouse + queue), ("click", click), ("poll", poll)):
        (Path(directory) / (name + ".inc")).write_text(text)
    subprocess.run([
        "xcrun", "--sdk", "macosx", "clang", "-O1", "-std=gnu11", "-fobjc-arc", "-pthread",
        "-Wall", "-Wextra", "-Werror", "-Wno-pointer-bool-conversion",
        "-fno-omit-frame-pointer", "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
        "-I.", "-I", winios, "-I", native / "build", fixture,
        "-framework", "Foundation", "-framework", "CoreGraphics", "-o", "check",
    ], cwd=directory, check=True)
    subprocess.run(["./check"], cwd=directory, check=True)
