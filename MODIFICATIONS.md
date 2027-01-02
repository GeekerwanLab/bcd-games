# GLaDiOS Modifications to BCD 0.1.1023

This repository (`GeekerwanLab/bcd-games`) is maintained by **GeekerwanLab** as a standalone
split of the BCD 0.1.1023 runtime host (`app/Madeira`, `madeira-d3d12`, `madeira-dock`,
`build/`, `tools/`) for [**GeekerwanLab/GLaDiOS**](https://github.com/GeekerwanLab/GLaDiOS).
Wine, FEX-Emu, and DXMT are maintained in `GeekerwanLab/wine`, `GeekerwanLab/fex`, and
`GeekerwanLab/dxmt`.

> Includes work from BCD by thebcd69 (`https://github.com/thebcd69/bcd-games`) and Madeira
> by Will Faust (`https://github.com/willfaust/Madeira`).

## 2027-01-02 · Uncharted: Legacy of Thieves Collection startup & GPU R32G32B32 typed views / 《神秘海域：盗贼遗产合集》启动与 GPU R32G32B32 类型化视图

- In `build/ntdll-unix/ios_big_hint.h` and `build/ntdll-unix/virtual_ios.c`,
  extend `MADEIRA_BIG_HINT_EXACT = 3` so Uncharted: Legacy of Thieves Collection
  (Steam 1659420) can relocate its 64 GiB virtual-memory area and shrink its
  reserved slots to 64 MiB while preserving existing behavior for other titles.
  These Wine changes remain LGPL-2.1-or-later.
- 在 `build/ntdll-unix/ios_big_hint.h` 与 `build/ntdll-unix/virtual_ios.c` 中，
  扩展 `MADEIRA_BIG_HINT_EXACT = 3`，仅在《神秘海域：盗贼遗产合集》（Steam 1659420）下
  允许重定位 64 GiB 虚拟地址区并将预留槽位缩至 64 MiB，其他游戏保持原行为。
  Wine 相关修改保留 LGPL-2.1-or-later。
- In `madeira-d3d12/src/pe/mad_kernels.metal` and `madeira-d3d12/src/pe/madeira_d3d12.c`,
  add `typed-view-rgb32 = 2` with the `mad_rgb32_expand` compute kernel so
  `R32G32B32` typed SRVs backed by `DEFAULT`/GPU heaps or `UPLOAD` ranges larger
  than 64 KiB expand into 16-byte RGBA32 shadow buffers (`1.0f` for float, `1` for
  uint/sint). Track invalidation across `Fill`/`WriteBufferImmediate`/`CopyBufferRegion`,
  compute UAV writes, placed-heap overlaps, and `ExecuteCommandLists` submissions
  for large `UPLOAD` shadows; initialize helper kernels before taking `view_lock`
  and report the active mode number in `[typed-view]`.
- 在 `madeira-d3d12/src/pe/mad_kernels.metal` 与 `madeira-d3d12/src/pe/madeira_d3d12.c` 中，
  新增 `typed-view-rgb32 = 2` 与 `mad_rgb32_expand` 计算着色器，将 `DEFAULT`/GPU 堆以及
  大于 64 KiB 的 `UPLOAD` 缓冲上的 `R32G32B32` 类型化 SRV 展开到 16 字节对齐的 RGBA32
  影子缓冲（浮点补 `1.0f`，整型补 `1`）。覆盖 `Fill`、`WriteBufferImmediate`、
  `CopyBufferRegion`、计算 UAV 写入、placed 堆重叠及 `ExecuteCommandLists` 提交时的
  大 `UPLOAD` 影子失效刷新；在持有 `view_lock` 前初始化辅助着色器并在 `[typed-view]` 日志中输出实际模式值。
- Rollback switches / 回退开关: set `env.MADEIRA_BIG_HINT_EXACT = 0` or
  `typed-view-rgb32 = 0` in the game configuration.
- Host checks / 主机校验: `python3 -B tests/host/check-big-hint.py` and
  `python3 -B tests/host/check-rgb32-gpu.py`.

## 2027-01-01 · Hearts of Iron IV address lookup experiment / 《钢铁雄心 IV》地址查找实验

- Only for Steam 394360 in `hoi4.exe`, remember one lower boundary per size
  after at least 1,024 failed probes and a successful automatic placement
  of a 1,088 or 2,112 KiB private read/write region. Walk guest views and
  host regions in ascending order. Limit the walk to 256 steps, at most 32
  host obstacles and one no-replacement mapping attempt. Invalid replies,
  a miss, a lower Wine release in the window, a newly vacant adjacent host
  boundary or 63 hits triggers a normal search. The hint retains no pages.
  Other changes to the lower host map may go unseen until the next scan.
  Explicit addresses, top-down requests, executable mappings and measured
  interior scans keep their existing paths. Wine stays LGPL-2.1-or-later.
- 仅在 Steam 394360 的 `hoi4.exe` 自动分配 1,088 或 2,112 KiB 私有读写区域时，
  经至少 1,024 次失败尝试后成功，才为该大小记录一个查找下界。按地址升序检查
  Wine 视图和宿主区域，最多走 256 步、跳过 32 个宿主占用区、尝试一次不会覆盖已有
  映射的分配。查询返回异常、分配失败、窗口内更低
  的 Wine 视图释放、紧邻下界的宿主区域腾空或连续命中 63 次，均触发完整查找。
  不保留内存页。其他低地址宿主映射变动可能到下次完整查找才发现。指定地址、
  从高到低分配、可执行区域和内部扫描测量沿用原路径。Wine 代码保留 LGPL-2.1-or-later。
- Version 4 follows the stock allocator's current LayerKit preference.
  It never changes that preference, and reports counts by fallback reason.
- 第四版按原分配器当前的 LayerKit 范围设置选址。实验代码只读取该设置，
  另按原因统计回退次数。
- On this experimental build, add `env.MADEIRA_HOI4_RECENT = 0` to this
  game's configuration and restart the app for the baseline. Remove that
  line to test again. Keep `dowser.exe=hoi4.exe` in both runs. The
  `[hoi4-va]` diagnostic contains counters and flags only.
- 在实验版的单游戏配置里加入 `env.MADEIRA_HOI4_RECENT = 0` 并重启应用可做原路径对照。
  删除此行即可恢复实验。两轮均保留 `dowser.exe=hoi4.exe`。新增的 `[hoi4-va]` 诊断
  只记录计数和请求属性。
- Mac test / Mac 验证命令 — `python3 -B tests/host/check-hoi4-recent.py`.
  On macOS, add `--mach` for a bounded synthetic allocation benchmark on the
  calling process. An M4 iPad Pro ran a new 1936 campaign and two cold
  reloads using this path, a Steam launch override and per-game memory and
  texture settings. This tests the combination, not the speedup in isolation.
  在 macOS 上可加 `--mach`，在测试进程自身的地址空间内测量重复查找。
  M4 iPad Pro 使用此路径、Steam 启动映射和单游戏内存与纹理配置完成了 1936 新战役
  开局和两次冷启动读档。结果只验证组合配置，尚未单独量化此改动的提速。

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
