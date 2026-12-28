#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
"""Test launch routing with local dummy files, no Windows modules or credentials."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
app = root / "app/Madeira"
bridge = (app / "WineProcessBridge.m").read_text()
loader = (root / "build/ntdll-unix/loader_ios.c").read_text()
start = loader.index("static int ios_rdr2_fex_builtin(")
selector = loader[start:loader.index("\n}", start) + 2]
assert 'dll_paths[i] == dll_dir && ios_rdr2_fex_builtin( file + pos, pe_dir )' in loader
assert 'maxlen += sizeof("/RDR2FEX") - 1;' in loader
assert 'prepend( ptr, "/RDR2FEX", sizeof("/RDR2FEX") - 1 )' in loader
assert bridge.index('translatorLinksReady = deck_rdr2_link_translators(') < bridge.index('if (!translatorLinksReady)')
assert bridge.index('if (!translatorLinksReady)') < bridge.index('if (setjmp(wine_ios_exit_jmpbuf) == 0)')
redirect = loader.split('&& ios_rdr2_fex_builtin( file + pos, pe_dir )', 1)[1].split('#endif', 1)[0]
assert redirect.index('open_builtin_pe_file(') < redirect.index('goto done;')
assert 'deck_rdr2_translator_reset();' in bridge.split('static void wine_session_end(void)\n{')[-1]
assert 'objectForInfoDictionaryKey:@"GLaDiOSRDR2FEXSeries"' in bridge
source = r'''
#import <Foundation/Foundation.h>
#include <assert.h>
#include "madeira_cfg.h"
#include <stdio.h>
static int swaps, failAt, failBack;
static int move_link(const char *src, const char *dst) {
    ++swaps;
    return swaps == failAt || swaps == failBack ? -1 : rename(src, dst);
}
#define rename move_link
#include "DeckRDRTranslator.h"
#undef rename
extern int route(const char *, const char *);
static void put(NSString *p, NSString *s) {
    assert([s writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
}
int main(void) {
  @autoreleasepool {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = fm.currentDirectoryPath, *root = [dir stringByAppendingPathComponent:@"RDR2FEX"];
    NSString *series = @"674c283d4e82a92dda8652f50f4e1b5b7f25f42df796abf13f1ecc65cdf1084c";
    const char *keys[] = { "MADEIRA_STEAM_HOST_APPID", "MADEIRA_DOCK_SESSION", "MADEIRA_STEAM_HOST_LAUNCH", "MADEIRA_EXE" };
    const char *values[] = {"1174180", "1", "1", "explorer.exe"};
    setenv("MADEIRA_DOCS_DIR", ".", 1);
    setenv("MADEIRA_CFG_GAME", "game.cfg", 1);
    for (int i = 0; i != 4; ++i) setenv(keys[i], values[i], 1);
    NSArray *names = @[@"xtajit.dll", @"xtajit64.dll", @"xtajit64-avx.dll"];
    NSMutableDictionary *paths = [NSMutableDictionary dictionary];
    for (NSString *name in names) {
        NSString *arch = [name isEqual:names[0]] ? @"aarch64-windows" : @"arm64ec-windows";
        NSString *folder = [dir stringByAppendingPathComponent:arch];
        NSString *usual = [folder stringByAppendingPathComponent:name];
        NSString *altDir = [root stringByAppendingPathComponent:arch];
        NSString *alt = [altDir stringByAppendingPathComponent:name];
        assert([fm createDirectoryAtPath:altDir withIntermediateDirectories:YES attributes:nil error:NULL]);
        assert(!deck_rdr2_translator_root(dir, series, fm));
        put(alt, @"");
        assert(!deck_rdr2_translator_root(dir, series, fm));
        put(alt, @"fixture");
        assert([fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
        put(usual, @"default");
        for (NSString *where in @[@"system32", [name isEqual:names[0]] ? @"sysaa64" : @"sysx64"]) {
            NSString *farm = [[dir stringByAppendingPathComponent:@"drive_c/windows"] stringByAppendingPathComponent:where];
            assert([fm createDirectoryAtPath:farm withIntermediateDirectories:YES attributes:nil error:NULL]);
            NSString *dst = [farm stringByAppendingPathComponent:name];
            assert(!symlink(usual.fileSystemRepresentation, dst.fileSystemRepresentation));
            paths[dst] = @[usual,alt];
        }
    }
    assert(paths.count == 6);
    void (^check)(int) = ^(int selected) {
        assert(gladios_rdr2_fex_active() == selected);
        for (NSString *path in paths) {
            NSString *link = [fm destinationOfSymbolicLinkAtPath:path error:NULL];
            assert([link isEqual:paths[path][selected]]);
        }
    };
    check(0);
    assert(!deck_rdr2_translator_root(dir, @0, fm));
    assert(!deck_rdr2_translator_root(dir, @"older", fm));
    assert(!deck_rdr2_translator_root(dir, nil, fm));
    for (int i = 0; i != 4; ++i) {
        assert([deck_rdr2_translator_root(dir, series, fm) isEqual:root]);
        unsetenv(keys[i]);
        assert(!deck_rdr2_translator_root(dir, series, fm) && !gladios_rdr2_fex_active());
        setenv(keys[i], "11741800", 1);
        assert(!deck_rdr2_translator_root(dir, series, fm));
        setenv(keys[i], values[i], 1);
    }
    setenv("MADEIRA_DOCK_INSTALLS_SESSION", "1", 1);
    assert(!deck_rdr2_translator_root(dir, series, fm));
    unsetenv("MADEIRA_DOCK_INSTALLS_SESSION");
    put(@"bcd.cfg", @"rdr2-fex = 0\n");
    assert(!deck_rdr2_translator_root(dir, series, fm));
    put(@"game.cfg", @"rdr2-fex = 1\n");
    assert([deck_rdr2_translator_root(dir, series, fm) isEqual:root]);
    check(0);
    for (int i = 1; i <= 6; ++i) {
        swaps = 0;
        failAt = i;
        assert(deck_rdr2_link_translators(fm, dir, dir, root));
        check(0);
    }
    swaps = 0;
    failAt = 3;
    failBack = 4;
    assert(!deck_rdr2_link_translators(fm, dir, dir, root));
    failAt = failBack = 0;
    assert(deck_rdr2_link_translators(fm, dir, dir, nil));
    check(0);
    NSString *path = [dir stringByAppendingPathComponent:@"drive_c/windows/system32/xtajit64.dll"];
    assert(unlink(path.fileSystemRepresentation) == 0);
    put(path, @"user file");
    assert(deck_rdr2_link_translators(fm, dir, dir, root));
    assert(!gladios_rdr2_fex_active() && [fm fileExistsAtPath:path]);
    assert(unlink(path.fileSystemRepresentation) == 0);
    assert(!symlink("override.dll", path.fileSystemRepresentation));
    assert(deck_rdr2_link_translators(fm, dir, dir, root));
    assert(!gladios_rdr2_fex_active() && [[fm destinationOfSymbolicLinkAtPath:path error:NULL] isEqual:@"override.dll"]);
    assert(unlink(path.fileSystemRepresentation) == 0);
    paths[path] = paths[[dir stringByAppendingPathComponent:@"drive_c/windows/system32/xtajit64-avx.dll"]];
    assert(!symlink([paths[path][0] fileSystemRepresentation], path.fileSystemRepresentation));
    assert(deck_rdr2_link_translators(fm, dir, dir, root));
    check(1);
    assert(route("/xtajit64.dll", "/arm64ec-windows"));
    assert(route("/xtajit64-avx.dll", "/arm64ec-windows"));
    assert(route("/xtajit.dll", "/aarch64-windows"));
    assert(!route("/xtajit.dll", "/arm64ec-windows"));
    assert(!route("/xtajit64.dll", "/aarch64-windows"));
    assert(!route("/xtajit64.dll.extra", "/arm64ec-windows"));
    assert(!route("/ntdll.dll", "/aarch64-windows"));
    deck_rdr2_translator_reset();
    assert(!route("/xtajit64.dll", "/arm64ec-windows"));
    assert(deck_rdr2_link_translators(fm, dir, dir, nil));
    check(0);
    put(@"game.cfg", @"rdr2-fex = 0\n");
    assert(!deck_rdr2_translator_root(dir, series, fm));
    puts("PASS RDR2 FEX routing, profile selection, missing kit, stale links and reset");
  }
}
'''
with tempfile.TemporaryDirectory() as folder:
    tmp = Path(folder)
    (tmp / 'launch.m').write_text(source)
    (tmp / 'route.c').write_text('#include <string.h>\n' + selector +
        '\nint route(const char *name, const char *dir) { return ios_rdr2_fex_builtin(name, dir); }\n')
    env = {k: v for k, v in os.environ.items() if not k.startswith("MADEIRA_")}
    subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-O1", "-Wall", "-Wextra", "-Werror",
                    "-Wno-unused-function", "-fobjc-arc", "-fsanitize=address,undefined",
                    "-fno-sanitize-recover=all", "-I", app, "-I", root / "build", "launch.m", "route.c",
                    "-framework", "Foundation", "-o", "launch"], cwd=tmp, env=env, check=True)
    subprocess.run(["./launch"], cwd=tmp, env=env, check=True)
