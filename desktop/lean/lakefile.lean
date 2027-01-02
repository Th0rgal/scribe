import Lake
open System Lake DSL

package «ScribeDesktop» where
  leanOptions := #[⟨`autoImplicit, false⟩, ⟨`warningAsError, true⟩]
  moreLinkArgs := #[
    "-lwayland-client",
    "-lxkbcommon",
    "-lfreetype",
    "-lharfbuzz",
    "-lfontconfig",
    "-ldl"
  ]

require «lean-ui» from git
  "https://github.com/lfglabs-dev/lean-ui.git" @ "ec50e1104d8b5b8b5ba901431834029d7d3e84e0" / "lean"

@[default_target]
lean_lib «ScribeDesktop» where
  roots := #[`ScribeDesktop]
  precompileModules := false

lean_lib «ScribeDesktopSpec» where
  roots := #[`ScribeDesktop.Spec]
  precompileModules := false

lean_exe «scribe-shell» where
  root := `ScribeDesktop.Main
  supportInterpreter := false
