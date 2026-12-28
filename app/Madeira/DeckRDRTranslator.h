// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
#pragma once

#import <Foundation/Foundation.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

/* This header is included by WineProcessBridge.m only. The Wine loader may
 * also resolve built-ins directly, without following a system32 link. */
static _Atomic int deck_rdr2_translator;
__attribute__((visibility("hidden"))) int gladios_rdr2_fex_active(void) {
    return atomic_load_explicit(&deck_rdr2_translator, memory_order_acquire);
}

static void deck_rdr2_translator_reset(void) {
    atomic_store_explicit(&deck_rdr2_translator, 0, memory_order_release);
}

static NSString *deck_rdr2_translator_root(NSString *bundle, id series, NSFileManager *fm) {
    deck_rdr2_translator_reset();
    const char *v;
    if (!(v = getenv("MADEIRA_STEAM_HOST_APPID")) || strcmp(v, "1174180") ||
        !(v = getenv("MADEIRA_DOCK_SESSION")) || strcmp(v, "1") ||
        !(v = getenv("MADEIRA_STEAM_HOST_LAUNCH")) || strcmp(v, "1") ||
        !(v = getenv("MADEIRA_EXE")) || strcmp(v, "explorer.exe") ||
        ((v = getenv("MADEIRA_DOCK_INSTALLS_SESSION")) && !strcmp(v, "1")) ||
        ![series isKindOfClass:[NSString class]] ||
        ![series isEqualToString:@"674c283d4e82a92dda8652f50f4e1b5b7f25f42df796abf13f1ecc65cdf1084c"] ||
        !madeira_cfg_bool("rdr2-fex", 1)) return nil;

    // The packager checks all three digests. Never mix a partial kit with the
    // default translators. The bundle is read-only, the prefix is per install.
    NSString *root = [bundle stringByAppendingPathComponent:@"RDR2FEX"];
    for (NSString *module in @[@"arm64ec-windows/xtajit64.dll", @"arm64ec-windows/xtajit64-avx.dll",
                               @"aarch64-windows/xtajit.dll"]) {
        NSString *path = [root stringByAppendingPathComponent:module];
        NSDictionary *attributes = [fm attributesOfItemAtPath:path error:nil];
        if (![attributes.fileType isEqualToString:NSFileTypeRegular] || !attributes.fileSize ||
            ![fm isReadableFileAtPath:path]) return nil;
    }
    return root;
}

/* Both architectures have a system32 link, plus their own farm. The
 * secondary architecture's system32 link may have survived a previous
 * launch. Only replace a link owned by the bundle, never a regular file. */
static BOOL deck_rdr2_replace_link(NSString *path, NSString *target) {
    NSString *tmp = [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    if (symlink(target.fileSystemRepresentation, tmp.fileSystemRepresentation)) return NO;
    if (rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation) == 0) return YES;
    unlink(tmp.fileSystemRepresentation);
    return NO;
}

/* The standard farms are built first. Validate all six links, including
 * the AVX alias, before changing any of them. Never start Wine with mixed
 * translators if a link cannot be changed or a previous route is stale. */
static BOOL deck_rdr2_link_translators(NSFileManager *fm, NSString *bundle, NSString *prefix, NSString *root) {
    deck_rdr2_translator_reset();
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSMutableArray<NSString *> *original = [NSMutableArray array];
    NSMutableArray<NSString *> *selected = [NSMutableArray array];
    NSString *windows = [prefix stringByAppendingPathComponent:@"drive_c/windows"];
    BOOL complete = YES;
    for (NSString *name in @[@"xtajit64.dll", @"xtajit64-avx.dll", @"xtajit.dll"]) {
        BOOL wow = [name isEqualToString:@"xtajit.dll"];
        NSString *arch = wow ? @"aarch64-windows" : @"arm64ec-windows";
        NSString *standard = [bundle stringByAppendingPathComponent:arch];
        NSString *extra = [[bundle stringByAppendingPathComponent:@"RDR2FEX"] stringByAppendingPathComponent:arch];
        for (NSString *farm in @[@"system32", wow ? @"sysaa64" : @"sysx64"]) {
            NSString *path = [[windows stringByAppendingPathComponent:farm] stringByAppendingPathComponent:name];
            NSString *old = [fm destinationOfSymbolicLinkAtPath:path error:NULL];
            NSString *leaf = old.lastPathComponent;
            if (!old || (![leaf isEqualToString:name] && !([name isEqualToString:@"xtajit64.dll"] &&
                                                         [leaf isEqualToString:@"xtajit64-avx.dll"]))) {
                complete = NO;
                continue;
            }
            NSString *normal = [standard stringByAppendingPathComponent:leaf];
            NSString *alt = [extra stringByAppendingPathComponent:leaf];
            if ([old isEqualToString:alt] ||
                [old hasSuffix:[NSString stringWithFormat:@"/RDR2FEX/%@/%@", arch, leaf]]) {
                // Even when a new session declines the optional kit.
                if (!deck_rdr2_replace_link(path, normal)) return NO;
            } else if (![old isEqualToString:normal]) {
                complete = NO;
                continue;
            }
            [paths addObject:path];
            [original addObject:normal];
            [selected addObject:alt];
        }
    }
    if (!complete || !root) return YES;
    NSUInteger i = 0;
    while (i < paths.count && deck_rdr2_replace_link(paths[i], selected[i])) ++i;
    if (i != paths.count) {
        BOOL clean = YES;
        while (i) {
            --i;
            if (!deck_rdr2_replace_link(paths[i], original[i])) clean = NO;
        }
        return clean;
    }
    atomic_store_explicit(&deck_rdr2_translator, 1, memory_order_release);
    return YES;
}
