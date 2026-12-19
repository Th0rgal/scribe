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
  "https://github.com/lfglabs-dev/lean-ui.git" @ "484908a5371e1733e4b1ee5677fff8281f2807bc" / "lean"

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
