# GLaDiOS Modifications to BCD 0.1.1023

This repository (`GeekerwanLab/bcd-games`) is maintained by **GeekerwanLab** as a standalone
split of the BCD 0.1.1023 runtime host (`app/Madeira`, `madeira-d3d12`, `madeira-dock`,
`build/`, `tools/`) for [**GeekerwanLab/GLaDiOS**](https://github.com/GeekerwanLab/GLaDiOS).
Wine, FEX-Emu, and DXMT are maintained in `GeekerwanLab/wine`, `GeekerwanLab/fex`, and
`GeekerwanLab/dxmt`.

> Includes work from BCD by thebcd69 (`https://github.com/thebcd69/bcd-games`) and Madeira
> by Will Faust (`https://github.com/willfaust/Madeira`).

## 2026-12-28 · Steam RDR2 sessions (GLaDiOS #127)

- In the Wine loader and virtual memory manager, route only the three selected
  translator modules, skip unsafe swap reuse, sample decommits and allow an
  opt-in split-pool budget. These Wine changes remain LGPL-2.1-or-later.
- The bridge, Winios and frame ring select and clear the game-specific
  translator and pressure state, preserve raw present counts and support
  opt-in visible samples and minimize recovery. The D3D12 PE tracks deferred
  texture heap returns, permits bounded growth and optional argument indexing,
  and expands replay timings.
- SteamOwnedLibrary, the AutoTune rules, their generator and generated Swift
  distinguish an idle cloud comparison interrupted by launch from a save
  transfer, and local DNS refusal from upload delay. No cloud choice changes.
- The host tests cover launch, teardown, pool and swap behavior, graphics and
  Steam diagnostics. Existing headers and BCD Material terms remain in force.
  New original host code is GPL-3.0-or-later with the Madeira Converter
  Exception (LICENSE-EXCEPTION.md).

## 2026-12-27 · JIT image recycling

- The iOS Wine image recycler can use its existing spare free-list slots on
  the first unmergeable overflow if image recycling has been explicitly enabled.
  Changes to `build/ntdll-unix/virtual_ios.c` remain LGPL-2.1-or-later.
- The host test in `tests/host/check-jit-image-reclaim.py` checks the opt-in,
  merging, reuse delay, capacity ceiling and invalid overflow candidates.

## Summary of GeekerwanLab Changes (2026-12-26)

1. **Runtime, Graphics & Commercial-Game Integration**:
   - Integrated GLaDiOS D3D12/Metal 4 backend, MetalFX/XeSS bridge, WASAPI/audio updates,
     Launch/Steam integration, and stability optimizations.
2. **GPL-3.0 + Madeira Converter Exception Compliance & Clean-Room Rewrites**:
   - Adopted the Madeira Converter Exception (`LICENSE-EXCEPTION.md`) for GeekerwanLab original
     contributions on 2026-12-26 and synchronized `app/Madeira/licenses/LICENSE-MADEIRA-EXCEPTION.txt`
     and `app/Madeira/licenses/THIRD-PARTY-NOTICES.txt`.
   - Replaced all three previously un-excepted third-party GPL-3.0 portions in the host binary
     with clean-room GeekerwanLab implementations under **GPL-3.0-or-later with the Madeira
     Converter Exception**:
     - `app/Madeira/BCDSettingsSections.swift` (`BCDFolderPicker` and `chooseExternalFolder`);
     - `app/Madeira/BCDGOG/BCDGOGContentV1.swift` (`v1Languages` and `v1LanguageCode`);
     - `app/Madeira/BCDEpic/EpicCloudSaves.swift` (Epic DataStorage cloud-save wire format,
       ChunkV4/manifest encoder, path resolver, sync planner, and atomic transfer logic).
   - Replaced StosVPN-derived loopback constants in `app/GLaDiOS/Core/DeckLoopback.swift` with
     clean-room GPL-3.0-or-later constants.
3. **Repository Hygiene & Proprietary/Tarball Scrubbing**:
   - Omitted proprietary Apple `libmetalirconverter.dylib` from Git (staged locally via
     `build/madeira-d3d12/fetch-converter.sh` from Apple's official installer `.pkg`).
   - Removed tracked third-party source tarballs (`ffmpeg-7.1.5.tar.xz`, `gnutls-3.8.9.tar.xz`,
     `gmp-6.3.0.tar.xz`, `nettle-3.10.1.tar.gz`, `7z2605-src.tar.xz`) from Git and updated
     `build/ffmpeg/build.sh`, `build/gnutls-ios/build.sh`, and `tools/build-7zip.py` to fetch
     and SHA-256-verify them on demand.
   - Scrubbed inherited upstream developer identifiers (`DEVELOPMENT_TEAM`) and local author
     paths from `app/Madeira.xcodeproj/project.pbxproj` and `tests/x64/build.sh`.

## 2026-12-27 · Steam RDR2 service startup

- The iOS Wine process host supplies missing host core count and feature probe
  values to RockstarService.exe only in the Steam RDR2 service launch path.
  The Wine changes in `build/ntdll-unix/process_ios.c` remain LGPL-2.1-or-later.
- `app/Madeira/WineProcessBridge.m` resets the per-game inheritance option.
  The new bridge change uses GPL-3.0-or-later with the Madeira Converter Exception.
  All existing source notices and attributions remain in force.
- The host regression in `tests/host/check-rdr2-service-env.py` covers the
  request lifetime on success and failure without running the game.
