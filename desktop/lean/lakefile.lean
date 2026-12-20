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
  "https://github.com/lfglabs-dev/lean-ui.git" @ "781983149056f79fbe9303cf4623ee6210fde4f4" / "lean"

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
