import LeanUI.Defs
import LeanUI.Style
import LeanUI.Scene
import LeanUI.Kit.Theme
import LeanUI.Kit.Icons
import LeanUI.Kit.Selection
import LeanUI.Kit.SidebarTree
import LeanUI.Kit.CommandPalette
import LeanUI.Kit.ContextMenu
import LeanUI.Kit.AppShell
import ScribeDesktop.State
/-!
# ScribeDesktop.Ui — Declarative `LeanUI.Kit.AppShell` + WPE Editorial Stage Builder (`0` FFI)

Builds the `AppShellFrameSpec` for Scribe Desktop:
- **Left Pane**: `LeanUI.Kit.SidebarTree` (`220px` resizable `160..420px`, `78%`/`86%` frosted blur,
  `35px` aligned topbar with sidebar toggle, back/forward history, search, and `+` new note, curved
  `.treeDecoration` rails, `InlineRenameState`, `SelectionState String` multi-select + Cut dimming,
  and live 60-step voice recording spinner).
- **Right Pane**: 1:1 texel blit (`Prim.image 0`) of `leanui-webview-host`'s WPE WebKit 2.54.3
  editorial canvas (`#131110` Warm Charcoal Dark / `#FBFAF6` Warm Paper Light).
- **Modals**: Native adaptive Dark & Light `ContextMenu` (with cascading `Move to ▸` folder submenu)
  and `560px` `CommandPalette` (`Cmd+Shift+F` / `Cmd+K`).
-/
namespace ScribeDesktop.Ui

open LeanUI
open LeanUI.Kit
open LeanUI.Kit.Theme
open LeanUI.Kit.SidebarTree
open LeanUI.Kit.CommandPalette
open LeanUI.Kit.ContextMenu
open LeanUI.Kit.AppShell
open ScribeDesktop

/-- Build the theme-adaptive 2-level context menu at logical `(lx, ly)` for the current selection. -/
def buildScribeContextMenu (st : ScribeState) (targetRel : String) (lx ly : Int) : ContextMenuState := Id.run do
  let count := max 1 st.selection.count
  let countSuffix := if count > 1 then s!" ({count})" else ""
  let targetNode := findNodeByPath st.tree targetRel
  let isFolder := targetNode.any (·.kind == .folder)
  let targetFolder :=
    if isFolder then targetRel
    else parentRelFolder targetRel

  -- Build `Move to ▸` folder submenu (excluding folders inside any selected folder)
  let allFolders := collectFolderPaths st.tree
  let validDest (destRel : String) : Bool :=
    !st.selection.selected.any fun sel =>
      sel == destRel || (!sel.isEmpty && destRel.startsWith (sel ++ "/")) ||
      parentRelFolder sel == destRel
  let rootChecked := st.selection.selected.all (fun sel => (parentRelFolder sel).isEmpty)
  let mut moveChildren : Array MenuItem :=
    #[MenuItem.action "move:" "Notes (Root)" "folder" "" (disabled := rootChecked) (checked := rootChecked)]
  if !allFolders.isEmpty then
    moveChildren := moveChildren.push MenuItem.separator
    for (fRel, fName) in allFolders do
      let ok := validDest fRel
      let alreadyHere := st.selection.selected.all (fun sel => parentRelFolder sel == fRel)
      moveChildren := moveChildren.push
        (MenuItem.action ("move:" ++ fRel) fName "folder" ""
          (disabled := !ok || alreadyHere) (checked := alreadyHere))

  let mut items : Array MenuItem := #[
    MenuItem.action ("open:" ++ targetRel) (if isFolder then "Toggle Folder" else "Open Note")
      (if isFolder then "folder-open" else "note") "↵",
    MenuItem.action ("new-note:" ++ targetFolder) "New Note Here" "new-note" "⌘N",
    MenuItem.action ("new-folder:" ++ targetFolder) "New Folder" "folder" "",
    MenuItem.separator,
    MenuItem.action ("rename:" ++ targetRel) "Rename Inline" "rename" "F2"
      (disabled := count > 1),
    MenuItem.folderSubmenu "ctx:move" "Move to" moveChildren "folder",
    MenuItem.action "ctx:cut" ("Cut" ++ countSuffix) "cut" "⌘X"
  ]
  if !st.selection.cutIds.isEmpty then
    items := items.push
      (MenuItem.action ("paste:" ++ targetFolder)
        s!"Paste ({st.selection.cutIds.length}) Here" "paste" "⌘V")
  items := items ++ #[
    MenuItem.separator,
    MenuItem.action "ctx:delete" ("Delete" ++ countSuffix) "trash" "⌫" (danger := true)
  ]
  return { x := lx, y := ly, items := items }

/-- Build the searchable `PaletteItem` catalog combining all notes/voice memos/files + Scribe commands. -/
def buildScribePaletteItems (st : ScribeState) : Array PaletteItem := Id.run do
  let pal := (kitTheme st.theme true).palette
  let mut out : Array PaletteItem := #[]
  for n in collectAllLeaves st.tree do
    let folderSub :=
      let pf := parentRelFolder n.relPath
      if pf.isEmpty then "Notes" else pf
    let sub :=
      if !n.preview.isEmpty then s!"{folderSub} · {n.preview}"
      else folderSub
    out := out.push {
      id := "open:" ++ n.relPath
      title := n.displayLabel
      subtitle := sub
      icon := n.iconName false
      shortcut := n.durationBadge
      iconColor := if n.isVoice then some pal.accent else none
      keywords := n.relPath ++ " " ++ (if n.isVoice then "voice audio transcript" else "markdown latex note")
    }
  out := out ++ #[
    { id := "cmd:newNote"
      title := "New Note"
      subtitle := "Create a Markdown & LaTeX note in the active folder"
      icon := "new-note"
      shortcut := "⌘N"
      keywords := "create compose write markdown" },
    { id := "cmd:newRecording"
      title := "New Voice Recording"
      subtitle := "Record & diarize desktop/mic audio into ~/Notes"
      icon := "microphone"
      shortcut := "⌘R"
      keywords := "audio voice record mic transcribe" },
    { id := "cmd:newFolder"
      title := "New Folder (Inline)"
      subtitle := "Create and name a folder inline inside the sidebar"
      icon := "folder"
      shortcut := ""
      keywords := "directory folder organize" },
    { id := "cmd:toggleMode"
      title := "Toggle Edit / Preview Mode"
      subtitle := "Switch between rendered KaTeX/Mermaid prose and Markdown source"
      icon := "editorial"
      shortcut := "⌘/"
      keywords := "edit preview source reader" },
    { id := "cmd:toggleCopilot"
      title := "Toggle Scribe Copilot"
      subtitle := "Open the local-first AI writing & research assistant"
      icon := "copilot"
      shortcut := "⌘J"
      keywords := "ai assistant chat edit" },
    { id := "cmd:sync"
      title := "Sync Notes with Hindsight"
      subtitle := "Push local Markdown & voice notes to memory.thomas.md"
      icon := "sync"
      shortcut := ""
      keywords := "hindsight sync backup memory" },
    { id := "cmd:toggleTheme"
      title := if st.theme.isDark then "Switch to Warm Paper Light Theme" else "Switch to Warm Charcoal Dark Theme"
      subtitle := "Editorial #FBFAF6 Warm Paper / #131110 Warm Charcoal + frosted sidebar"
      icon := if st.theme.isDark then "sun" else "moon"
      shortcut := "⌘T"
      keywords := "dark light theme appearance warm paper" }
  ]
  return out

/-- Assemble the declarative `AppShellFrameSpec` for device buffer `(devW, devH)` at `scale120`,
blitting the live WPE WebKit `RasterImage` 1:1 into the right-hand editorial stage. -/
def buildFrameSpec (st : ScribeState) (rows : Array SidebarRow)
    (paletteCatalog : Array PaletteItem) (webImage : Option RasterImage)
    (devW devH scale120 : Nat) (spinnerPhase : Nat := 0)
    (sidebarScrollbarDragActive : Bool := false) : AppShellFrameSpec :=
  let sc := max 1 scale120
  let theme := kitTheme st.theme (frosted := true)
  let sbDevW := st.shellLayout.effectiveSidebarWidthDev sc
  let paneDevW := devW - min devW sbDevW
  let stagePrims : Array Prim :=
    match webImage with
    | some img =>
      let blitW := min paneDevW img.width
      let blitH := min devH img.height
      if blitW > 0 && blitH > 0 then
        #[.image 0 ⟨0, 0, (blitW : Int), (blitH : Int)⟩ ⟨(sbDevW : Int), 0, (blitW : Int), (blitH : Int)⟩ 0 img.generation]
      else #[]
    | none => #[]
  let topbar : SidebarTopbarConfig := {
    showToggle := true
    showBackForward := true
    canBack := st.canBack
    canForward := st.canForward
    showSearch := true
    showNew := true
    newIcon := "new-note"
  }
  { theme := theme
    layout := st.shellLayout
    topbar := topbar
    sidebarRows := rows
    sidebarSelection := st.selection
    sidebarScrollYPx := st.sidebarScroll.offsetPx
    sidebarScrollSub := some st.sidebarScroll.offsetSub
    sidebarScrollbar := st.sidebarScrollbar
    sidebarScrollbarDragging := sidebarScrollbarDragActive
    nowMs := st.nowMs
    inlineRename := st.inlineRename
    hoveredHitId := st.hoveredHitId
    spinnerPhase := spinnerPhase
    stageCustomPrims := stagePrims
    contextMenu := st.kitContextMenu
    palette := st.kitPalette
    paletteItems := st.kitPalette.filterItems paletteCatalog }

/-- Curated demo `~/Notes` hierarchy used by `--self-test` and `--headless-golden` sample vault seeding. -/
def curatedDemoTree : List NoteNode :=
  [ { kind := .folder
      name := "Research"
      relPath := "Research"
      children := [
        { kind := .note
          name := "variational-inference.md"
          relPath := "Research/variational-inference.md"
          title := "Variational Free Energy & ELBO"
          preview := "Evidence lower bound derivation and amortized posteriors"
          synced := true
          updatedAt := 1796764800 },
        { kind := .note
          name := "leanui-architecture.md"
          relPath := "Research/leanui-architecture.md"
          title := "LeanUI v2 + WPE Zero-Copy DMA-BUF"
          preview := "Unified frosted Vulkan chrome paired with WPE 2.54.3"
          synced := true
          updatedAt := 1796754000 },
        { kind := .note
          name := "formal-selection-spec.md"
          relPath := "Research/formal-selection-spec.md"
          title := "SelectionSpec Contiguity Proofs"
          preview := "Kernel-checked Shift-click range & Cut dimming invariants"
          synced := true
          updatedAt := 1796740000 }
      ] },
    { kind := .folder
      name := "Voice Memos"
      relPath := "Voice Memos"
      children := [
        { kind := .note
          name := "morning-architecture-walk.md"
          relPath := "Voice Memos/morning-architecture-walk.md"
          title := "Morning Architecture Walk"
          preview := "Thomas: Consolidate Orb, Scribe, Folio, and Fuji on LeanUI.Kit"
          isVoice := true
          durationBadge := "02:14"
          synced := true
          updatedAt := 1796761200 },
        { kind := .note
          name := "kyoto-field-notes.md"
          relPath := "Voice Memos/kyoto-field-notes.md"
          title := "Kyoto Rain & Film Recipes"
          preview := "Classic Neg grain settings for night street photography"
          isVoice := true
          durationBadge := "01:28"
          synced := true
          updatedAt := 1796680000 }
      ] },
    { kind := .folder
      name := "Journal"
      relPath := "Journal"
      children := [
        { kind := .note
          name := "2026-12-08.md"
          relPath := "Journal/2026-12-08.md"
          title := "December 8, 2026"
          preview := "Winter light over the Alps & sovereign desktop polish"
          synced := true
          updatedAt := 1796730000 }
      ] },
    { kind := .note
      name := "reading-list.md"
      relPath := "reading-list.md"
      title := "Winter Reading & Papers"
      preview := "Type theory, perceptual color spaces, and typography"
      synced := true
      updatedAt := 1796650000 }
  ]

end ScribeDesktop.Ui
