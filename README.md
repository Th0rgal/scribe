<p align="center">
  <img src="docs/icon.png" width="96" height="96" alt="Scribe icon" />
</p>

<h1 align="center">Scribe</h1>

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

Scribe syncs Markdown to Hindsight under the initial document ID `scribe/<rel_path>`. Content hashes track changes. The tags `#private`, `#nosync` and `sync: false` exclude a note from upload.

### Folders and sharing

Create folders on desktop under `~/Notes`. Android shows the same hierarchy inside Scribe after sync. Open a folder before writing or recording to save there. Search covers all folders and shows the path for each match. Quick capture from outside the app still goes to the root. Android keeps its local audio and metadata files in their existing storage location.

When a synced note moves in the desktop app it keeps its document ID. Desktop publishes the new paths in `scribe-moves-v1` and empty folders in `scribe-folders-v1`. Android caches both for offline use. The original audio stays on its device.

Deleting a folder on desktop removes it locally and records the deletion in the Scribe state database. Subsequent pulls skip the removed paths, including after restart. Remote copies and phone recordings remain available. Keep the state database with the vault when backing up.

### Todo history

Keep the active checklist at the root as `Todo.md`. On the first change after a day boundary, desktop saves the previous checklist under `Docs/Todo History/YYYY-MM-DD.md`, using the previous file’s local modification date. This includes changes pulled from the phone. Multiple edits on one day produce one historical version. Days without edits have no entry. Existing snapshots are never overwritten by the archiver.

Share sends the open note as Markdown text through the system share sheet. Desktop copies the Markdown to the clipboard when the share sheet is unavailable. The recipient gets a snapshot without access to the rest of the library.

## The Verity Lean Stack

`scribe` is part of **[The Verity Lean Stack](https://veritylabs.dev/tools)** — an open-source Lean 4 toolchain, runtime, compiler, and verified application ecosystem:

### Core Toolchain & Runtimes

| Repository | Role |
| --- | --- |
| [`Th0rgal/turbo-lean`](https://github.com/Th0rgal/turbo-lean) | Content-addressed incremental Lean 4 build DAG engine, rolling GitHub Release CAS sync (`turbo-lean cache pull` / `push`), shared-RAM CoW Zygote MCP workers, sandboxed `pr-verify` / `ci-verify` with `[verify] protected_paths`, and `audit-spec --proved-runs` / `spec-card` / CPU `fast-check` |
| [`Th0rgal/lean-native`](https://github.com/Th0rgal/lean-native) | Standalone formally verified optimizing compiler backend (`Lean.Compiler.LCNF` → `LNIR0` → `LLVMAst`, `--backend=lnir\|lake-llvm\|hybrid`, offline `lean-native optimize` with `@[csimp]` certs, plus opt-in Metal/CUDA/TPU/MCU targets) |
| [`Th0rgal/lean-sys`](https://github.com/Th0rgal/lean-sys) | Standalone `0 import Lean`, `libleanrt.a`-only verified systems & wire runtime (crash-atomic WAL/CAS/LSM storage, `ShmRing` IPC, zero-copy JSON/JSON-RPC 2.0, HTTP/1.1 Keep-Alive, Landlock sandboxing, and unboxed C-ABI safety gates) |
| [`Th0rgal/lean-ui`](https://github.com/Th0rgal/lean-ui) | Pure Lean 4 GPU-accelerated native UI engine (Wayland, Vulkan 1.3 SDF pipeline, HarfBuzz/FreeType) with `233/233` kernel-checked layout, damage, focus, glyph-atlas, and Shared Verified Widget Kit specifications |

### Verified Compilers, Platforms & Applications

| Repository | Role |
| --- | --- |
| [`Th0rgal/orb`](https://github.com/Th0rgal/orb) | Multi-agent orchestration platform (`OrbCore`, `OrbNode`, `OrbLocald`) backed by a formal Lean 4 decision kernel (`Orb/Kernel.lean`), native desktop shell, and Jetpack Compose Android client |
| [`lfglabs-dev/verity`](https://github.com/lfglabs-dev/verity) | Formally verified EVM smart-contract compiler and embedded DSL in Lean 4 with Solidity import and differential validation |
| [`Th0rgal/lean-ffmpeg`](https://github.com/Th0rgal/lean-ffmpeg) | Standalone in-process Lean 4 multimedia engine (`lffmpeg` / `LeanAV`) with formally verified demuxing, decoding, filters, and muxing |
| [`Th0rgal/folio-photos`](https://github.com/Th0rgal/folio-photos) + [`Th0rgal/fuji-bridge`](https://github.com/Th0rgal/fuji-bridge) | Sovereign local-first photo library and Fujifilm X-series camera bridge built on `lean-sys`, `lean-ui` desktop shells, and Jetpack Compose Android clients |
| [`Th0rgal/scribe`](https://github.com/Th0rgal/scribe) *(this repo)* | Local-first Markdown, LaTeX, and multi-speaker voice notes app with hybrid Lean 4 / `lean-ui` desktop chrome (`ScribeDesktop`), `scribe-locald`, and Android client |
| [`lfglabs-dev/lean-silicon`](https://github.com/lfglabs-dev/lean-silicon) | Traceable Lean 4-to-RTL hardware assurance chain for a physical scalar coprocessor for `leanVM-b` (`LSC-1` and Tiny Tapeout SKY130 `LSC-1µ`) |

<!-- thin-repo-kit:contributing -->
## Contributing

Pull requests are mechanically triaged into `tier:docs-only`, `tier:mechanical-only` (fast-tracked), and `tier:spec-or-tcb-delta` (30-second Spec Brief + `CODEOWNERS` review):

```bash
turbo-lean cache pull --project-dir desktop/lean && turbo-lean pr-verify --project-dir desktop/lean
```

See [**`CONTRIBUTING.md`**](CONTRIBUTING.md) for the PR lanes & rules, and [**`ROADMAP.md`**](ROADMAP.md) for active tracks to avoid overlapping and self-contained targets ready to grab.
