import ScribeDesktop.State
import LeanUI.Spec.SelectionSpec
/-!
# ScribeDesktop.Spec — Kernel-checked Contracts for Zero-GTK Scribe Desktop (`0 sorryAx`, `0 native_decide`)

Spec Card:
- Intent: Guarantee Scribe's 4-tier `Esc` modal confinement (`InlineRename` → `ContextMenu` →
  `CommandPalette` → `SelectionState.escapeReset`), Shift-click contiguous range endpoints across
  visible tree rows, sidebar resize clamping `[160, 420]`, and theme/sidebar toggle involutions.
- Proved:
  - `escape_cancels_inlineRename_first`
  - `escape_closes_contextMenu_second`
  - `escape_closes_palette_third`
  - `escape_resets_selection_fourth`
  - `sidebarResize_within_160_420`
  - `toggleTheme_involution`
  - `toggleSidebar_when_not_resizing_involution`
  - `shiftSelect_includes_both_endpoints`
- Unchecked / TCB: `scribe-locald` loopback HTTP daemon and `leanui-webview-host` WPE IPC.
-/
namespace ScribeDesktop.Spec

open ScribeDesktop
open LeanUI.Kit.AppShell

theorem escape_cancels_inlineRename_first (s : ScribeState)
    (hir : s.inlineRename.isSome = true) :
    (reduce s .escape).inlineRename = none ∧
    (reduce s .escape).kitContextMenu = s.kitContextMenu ∧
    (reduce s .escape).kitPalette = s.kitPalette ∧
    (reduce s .escape).activePath = s.activePath := by
  simp [reduce, hir]

theorem escape_closes_contextMenu_second (s : ScribeState)
    (hir : s.inlineRename = none) (hcm : s.kitContextMenu.isSome = true) :
    (reduce s .escape).kitContextMenu = none ∧
    (reduce s .escape).kitPalette = s.kitPalette ∧
    (reduce s .escape).activePath = s.activePath := by
  simp [reduce, hir, hcm]

theorem escape_closes_palette_third (s : ScribeState)
    (hir : s.inlineRename = none) (hcm : s.kitContextMenu = none)
    (hp : s.kitPalette.isOpen = true) :
    (reduce s .escape).kitPalette.isOpen = false ∧
    (reduce s .escape).activePath = s.activePath := by
  simp [reduce, hir, hcm, hp, LeanUI.Kit.CommandPalette.PaletteState.close]

theorem escape_resets_selection_fourth (s : ScribeState)
    (hir : s.inlineRename = none) (hcm : s.kitContextMenu = none)
    (hp : s.kitPalette.isOpen = false) :
    (reduce s .escape).selection.cutIds = [] ∧
    (reduce s .escape).selection.selected.length ≤ 1 := by
  have hsel : (reduce s .escape).selection = s.selection.escapeReset := by
    simp [reduce, hir, hcm, hp]
  rw [hsel]
  have h := LeanUI.Kit.SelectionSpec.escapeReset_clears_and_collapses s.selection
  exact ⟨h.1, h.2.1⟩

theorem sidebarResize_within_160_420 (s : ScribeState) (w : Nat) :
    160 ≤ (reduce s (.resizeSidebarTo w)).shellLayout.sidebarWidthPx ∧
    (reduce s (.resizeSidebarTo w)).shellLayout.sidebarWidthPx ≤ 420 := by
  simp only [reduce, clampSidebarWidth, sidebarMinWidthPx, sidebarMaxWidthPx]
  omega

theorem toggleTheme_involution (s : ScribeState) :
    reduce (reduce s .toggleTheme) .toggleTheme = s := by
  cases s with
  | mk theme =>
    cases theme <;> simp [reduce, LeanUI.Kit.Theme.ThemeMode.toggle]

theorem toggleSidebar_when_not_resizing_involution (s : ScribeState)
    (hres : s.shellLayout.resizingDivider = false) :
    reduce (reduce s .toggleSidebar) .toggleSidebar = s := by
  cases s with
  | mk _ sh =>
    cases sh with
    | mk vis w res ms =>
      dsimp only at hres
      subst hres
      cases vis <;> rfl

theorem shiftSelect_includes_both_endpoints (s : ScribeState) (anc target : String)
    (hanc : s.selection.anchor = some anc)
    (hmemA : anc ∈ visibleTreeOrder s)
    (hmemT : target ∈ visibleTreeOrder s) :
    anc ∈ (reduce s (.selectTreeItem target true false)).selection.selected ∧
    target ∈ (reduce s (.selectTreeItem target true false)).selection.selected := by
  have hsel : (reduce s (.selectTreeItem target true false)).selection =
      s.selection.shiftClick (visibleTreeOrder s) target := rfl
  rw [hsel]
  generalize visibleTreeOrder s = order at hmemA hmemT ⊢
  exact LeanUI.Kit.SelectionSpec.shiftClick_includes_both s.selection order anc target hanc hmemA hmemT

end ScribeDesktop.Spec
