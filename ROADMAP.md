<!-- active-globs: desktop/lean/lakefile.lean, desktop/lean/lean-toolchain -->
# `scribe` Roadmap & Non-Overlapping Contribution Targets

_Layer 3 — Local-First Markdown, LaTeX & Voice Notes (`ScribeDesktop` + Android)_

This file maps **what is actively in flight** (so contributors do not collide with ongoing waves) and **self-contained targets that are safe to grab right now** via the fast-tracked `tier:mechanical-only` PR lane (see [`CONTRIBUTING.md`](CONTRIBUTING.md)).

---

## 1. Active Tracks (In-Flight — Avoid Overlapping Here)

PRs touching the active path globs below are automatically tagged `warn:active-overlap` by `.github/workflows/triage.yml`.

| Active Track | Active Path Globs | Current Scope |
| :--- | :--- | :--- |
| Lean `v4.36.0` & Shared `lean-ui` v2 Chrome Alignment | `desktop/lean/lakefile.lean`, `desktop/lean/lean-toolchain` | Toolchain lockstep with `lean-ui` v2 and rolling `turbo-lean` warm cache |

---

## 2. Open & Safe-to-Grab Contribution Targets (`tier:mechanical-only`)

These targets sit outside `[verify] protected_paths` in [`turbo-lean.toml`](turbo-lean.toml), so clean PRs get instant mechanical verification and fast-track review/merge:

| Target | Scope (Outside Protected Paths) | Local Verification | Win Metric |
| :--- | :--- | :--- | :--- |
| **`ScribeDesktop` sidebar filtering, search & palette state lemmas** | `desktop/lean/**` *(outside `*Spec*.lean` & `lakefile.lean`)* | `turbo-lean --project-dir desktop/lean pr-verify` | Fast `0 sorryAx` state derivations across dark/light themes |
| **Markdown + KaTeX canvas memoization & SQLite FTS5 search tests** | `desktop/ui/**`, `desktop/daemon/**` | `turbo-lean --project-dir desktop/lean pr-verify` | Zero redraw flicker & sub-millisecond note search |
| **Android Jetpack Compose note editor & voice-memo transcript UX** | `android/**` | `cd android && ./gradlew testDebugUnitTest` | Desktop/Android feature and visual parity |

### Claim Hygiene (No Permanent Locks)

- Comment on an existing issue (or open a short issue) linking your branch when starting a target.
- **Claims expire automatically after 7 days** without an open draft or ready PR so tasks never stay permanently locked.
