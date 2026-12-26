# GLaDiOS Runtime Host (`GeekerwanLab/bcd-games`)

Standalone iOS Windows runtime host, native Direct3D 12 runtime (`madeira-d3d12`),
Madeira Dock (`madeira-dock`), Swift store clients (`SwiftSteam`, `BCDEpic`, `BCDGOG`,
`SwiftItch`, `SwiftEA`), and MetalFX / XeSS bridge maintained by **GeekerwanLab** as a
locked dependency of [**GeekerwanLab/GLaDiOS**](https://github.com/GeekerwanLab/GLaDiOS).

> **Origin & Attribution (`LICENSE-BCD.md` §4(b)–(c)):**
> Includes work from BCD by thebcd69 (`https://github.com/thebcd69/bcd-games`) and Madeira
> by Will Faust (`https://github.com/willfaust/Madeira`).
> This repository is an independent derivative maintained by **GeekerwanLab** for GLaDiOS
> and is **not** the official BCD.

## Role in the GLaDiOS Ecosystem

- **Main repository & releases:** [GeekerwanLab/GLaDiOS](https://github.com/GeekerwanLab/GLaDiOS)
  ([Releases](https://github.com/GeekerwanLab/GLaDiOS/releases) · [Official Website](https://www.gladios.org))
- **Split runtime forks** (pinned in `GLaDiOS/deps.lock.json`):
  - [`GeekerwanLab/wine`](https://github.com/GeekerwanLab/wine) — LGPL-2.1-or-later Wine Unix runtime
  - [`GeekerwanLab/fex`](https://github.com/GeekerwanLab/fex) — FEX-Emu x86-64/ARM64EC JIT
  - [`GeekerwanLab/dxmt`](https://github.com/GeekerwanLab/dxmt) — DXMT D3D9/D3D10/D3D11 on Metal
  - [`GeekerwanLab/mesa-kosmickrisp`](https://github.com/GeekerwanLab/mesa-kosmickrisp) — Mesa KosmicKrisp Vulkan-on-Metal-4
  - [`GeekerwanLab/moltenvk`](https://github.com/GeekerwanLab/moltenvk) — MoltenVK Vulkan portability layer
  - [`GeekerwanLab/dxc-mingw`](https://github.com/GeekerwanLab/dxc-mingw) — DirectX Shader Compiler (MinGW-w64)
  - [`GeekerwanLab/vendor-archives`](https://github.com/GeekerwanLab/vendor-archives) — Verified third-party source archive & toolchain mirror

## Proprietary & Third-Party Source Policy

- **No proprietary Apple or Microsoft binaries are tracked in Git:**
  - Apple's `libmetalirconverter.dylib` (Metal Shader Converter) is **not** committed here.
    Stage it locally from Apple's official installer `.pkg` via `build/madeira-d3d12/fetch-converter.sh`
    (or during user-side signing via GLaDiOS `deploy.py`).
  - Microsoft VC++ Redistributables are never redistributed.
- **No multi-megabyte upstream source tarballs are tracked in Git:**
  - `build/ffmpeg/build.sh`, `build/gnutls-ios/build.sh`, and `tools/build-7zip.py` verify
    local archives against their pinned `SHA256SUMS` and fetch missing upstream tarballs over
    HTTPS with mandatory SHA-256 verification.

## License

- Combined work: **GNU GPL v3.0** (`LICENSE` / `COPYING`) with the **Madeira Converter Exception**
  (`LICENSE-EXCEPTION.md`, adopted by Will Faust on 2026-09-24 and by GeekerwanLab on 2026-12-26).
- Files retaining `BCD Material` headers remain under **GPL-3.0-only** with `LICENSE-BCD.md`.
- See `MODIFICATIONS.md` and `THIRD-PARTY-NOTICES.md` for full provenance and third-party notices.
