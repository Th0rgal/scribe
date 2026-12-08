# Scribe

**Scribe** is a fast, local-first **Markdown + LaTeX + Voice Notes** app for **Desktop (Linux/Wayland & macOS)** and **Android**, designed around the **Orb hybrid mode** aesthetic (dark & light mode) with automatic background sync to Hindsight (`thomas` bank under the `scribe/` folder).

## Repository Layout

- `desktop/linux_shell/` — Native GTK4 + WebKitGTK 6.0 hybrid shell (native lean-ui sidebar, search, theme toggle + WebKit Markdown/LaTeX canvas)
- `desktop/lean/` — Lean 4 hybrid desktop chrome state, sidebar filtering, and Orb `lean-ui` dark/light palette model (`ScribeDesktop.lean`, `turbo-lean.toml`)
- `desktop/macos_shell/` — Native AppKit + WKWebView macOS shell
- `desktop/daemon/` — Hardened loopback `scribe-locald` daemon (`~/Notes` Markdown + voice audio store, SQLite FTS5, automatic Hindsight `thomas/scribe` sync)
- `desktop/ui/` — Orb-styled Dark & Light Markdown + LaTeX + Voice Note web canvas
- `android/` — Jetpack Compose Android app (Apple Notes-inspired list & editor, Orb dark/light palette, on-device voice notes via Silero VAD + Parakeet ASR + WeSpeaker, Translate tucked into overflow menu, automatic Hindsight `thomas/scribe` sync)
- `spark-voice-service/` — FastAPI parity server for DGX Spark
- `nix/` & `flake.nix` — Nix package (`scribe-desktop`, `scribe-locald`) and Home Manager module (`programs.scribe`)

## Hindsight Sync

Every note (unless tagged `#private` / `#nosync` or `sync: false`) is automatically content-address synced (`SHA-256`) into your **`thomas`** Hindsight bank under `document_id = "scribe/<rel_path>"` (`folder_path = "scribe"`), so all notes are backed up and queryable by your assistants without cluttering the editor with a Hindsight or Notion browser.

## Ecosystem & Verified Lean 4 Stack

`scribe` is part of the maintained 3-layer Verified Lean 4 Stack:

### Layer 1 — Core Toolchain, Compiler, Systems & UI Pillars

| Repository | Role |
| --- | --- |
| [`Th0rgal/turbo-lean`](https://github.com/Th0rgal/turbo-lean) | Incremental Lean 4 build DAG engine, shared-RAM CoW multi-agent Zygote verification workers over MCP, 2-level CAS + diff-scoped `.tlpack` bundles, `audit-spec` / `spec-card` / `pr-verify`, and the `Matryoshka` CPU micro-router |
| [`Th0rgal/lean-native`](https://github.com/Th0rgal/lean-native) | Standalone formally verified optimizing compiler (`Lean.Compiler.LCNF` → `LNIR` → Target-IR across LLVM/Arm64/RV64/Wasm/GPU, plus kernel-checked `CodeRewriteCert` optimization plugins) |
| [`Th0rgal/lean-sys`](https://github.com/Th0rgal/lean-sys) | Standalone `0 import Lean`, `libleanrt.a`-only verified systems & network runtime (WAL/CAS/LSM storage, shared-memory IPC, bounded HTTP/1.1 & JSON-RPC 2.0, Landlock sandboxing, and unboxed C-ABI gates) |
| [`Th0rgal/lean-ui`](https://github.com/Th0rgal/lean-ui) | Pure Lean 4 GPU-accelerated native UI engine (Wayland, Vulkan 1.3 SDF pipeline, HarfBuzz/FreeType) with kernel-checked layout, damage tracking, focus, and glyph-atlas specifications |

### Layer 2 — Orchestration, CI, Mesh & Certified Research Infrastructure

| Repository | Role |
| --- | --- |
| [`Th0rgal/orb`](https://github.com/Th0rgal/orb) | 100% Lean 4 multi-agent orchestration server & node runtime (`OrbCore`, `OrbNode`, `OrbLocald`), shared formal decision kernel (`Orb/Kernel.lean`), native `LeanUI`/WebKit desktop client, and Jetpack Compose Android client |
| `lfglabs-dev/lean.ci` *(private)* | Zero-Trust Cloud-Hypervisor micro-VM CI, prebuild CAS, and JIT runner infrastructure gated by the formally proved `Boost/Kernel.lean` C-ABI policy kernel |
| `lfglabs-dev/maxwell` *(private)* | Formally proved Bayesian research-DAG governor (`ResearchGovernor.lean`, `0 sorryAx`), `Matryoshka` routing, and multi-agent vacuity/race pruning gates |
| `Th0rgal/lean-mesh` *(private)* | Formally verified WireGuard overlay network control plane (`LeanMesh.Kernel`, `0 import Lean`, `0 sorryAx`) |
| `Th0rgal/orb-library` & `Th0rgal/telemetry-hub` *(private)* | Versioned operational skill library verified in Lean (`OrbLib/Spec.lean`) and campaign telemetry calibration hub |

### Layer 3 — Maintained Verified Applications, Hardware & Systems Showcases

| Repository | Role |
| --- | --- |
| [`lfglabs-dev/verity`](https://github.com/lfglabs-dev/verity) | Formally verified EVM smart-contract compiler/EDSL and Lean 4 proof infrastructure (Ethereum Verification Benchmark, `lean.ci` + `turbo-lean` `pr-verify`) |
| [`Th0rgal/lean-ffmpeg`](https://github.com/Th0rgal/lean-ffmpeg) | Formally verified FFmpeg demuxing, decoding, and multimedia pipeline components in Lean 4 |
| [`Th0rgal/folio-photos`](https://github.com/Th0rgal/folio-photos) + [`Th0rgal/fuji-bridge`](https://github.com/Th0rgal/fuji-bridge) | Sovereign local-first photo library and Fujifilm X100VI bridge built on `lean-sys`, `lean-ui` (120 Hz desktop), and Android Compose |
| [`Th0rgal/scribe`](https://github.com/Th0rgal/scribe) *(this repo)* | Local-first multi-speaker voice notes, Markdown + LaTeX & live bidirectional interpreter with hybrid Lean 4 / `lean-ui` desktop chrome (`ScribeDesktop`), `scribe-locald` Hindsight CAS sync, and Jetpack Compose Android client |
| [`lfglabs-dev/lean-silicon`](https://github.com/lfglabs-dev/lean-silicon) | Lean 4 hardware coprocessor / chip prototype for Ethereum proof acceleration |

<!-- thin-repo-kit:contributing -->
## Contributing

Pull requests are mechanically triaged into `tier:docs-only`, `tier:mechanical-only` (fast-tracked), and `tier:spec-or-tcb-delta` (30-second Spec Brief + `CODEOWNERS` review):

```bash
turbo-lean cache pull --project-dir desktop/lean && turbo-lean pr-verify --project-dir desktop/lean
```

See [**`CONTRIBUTING.md`**](CONTRIBUTING.md) for the PR lanes & rules, and [**`ROADMAP.md`**](ROADMAP.md) for active tracks to avoid overlapping and self-contained targets ready to grab.
