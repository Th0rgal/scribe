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
  "https://github.com/lfglabs-dev/lean-ui.git" @ "f909a171c0d2fa1573f38e774de56041b32f34f6" / "lean"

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
