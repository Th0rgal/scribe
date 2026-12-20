import LeanUI.Defs
import LeanUI.Style
import LeanUI.Kit.Theme
import LeanUI.Kit.Selection
import LeanUI.Kit.SidebarTree
import LeanUI.Kit.CommandPalette
import LeanUI.Kit.ContextMenu
import LeanUI.Kit.AppShell
/-!
# ScribeDesktop.State — Pure Native `LeanUI.Kit` State & Tree Reducer for Scribe (`0` FFI)

Owns the 100% native Vulkan left pane + modal overlays for Scribe Desktop:
- **Editorial `LeanUI.Kit.Theme` preset**: Dark `#121313` @ `78%` (`0xC7`) / Light `#F6F6F4` @ `86%` (`0xDB`)
  frosted sidebar paired with `#131110` Warm Charcoal / `#FBFAF6` Warm Paper WPE editorial stage.
- **Hierarchical `NoteNode` tree** over `~/Notes` (`folder` | `note` | `file`) with recursive item
  counts, curved `.treeDecoration` rails via `SidebarTree.annotateTreeRails`, live 60-step voice
  recording spinner, hover `+` actions, and native in-place `InlineRenameState` (zero `window.prompt()`).
- **`LeanUI.Kit.SelectionState String`**: plain click, Shift-click contiguous range, Cmd/Ctrl-click
  toggle, right-click inside-preserve / outside-clear, `0x70` Cut dimming, and Escape reset.
- **Native `CommandPalette` (`Cmd+Shift+F` / `Cmd+K`)** and adaptive Dark/Light **`ContextMenu`**.
-/
namespace ScribeDesktop

open LeanUI
open LeanUI.Kit
open LeanUI.Kit.Theme
open LeanUI.Kit.SidebarTree
open LeanUI.Kit.CommandPalette
open LeanUI.Kit.ContextMenu
open LeanUI.Kit.AppShell

abbrev ThemeMode := LeanUI.Kit.Theme.ThemeMode

inductive NoteNodeKind where
  | folder
  | note
  | file
  deriving DecidableEq, Repr, Inhabited

/-- One node in the `~/Notes` directory tree (`folder`, Markdown/Voice `note`, or media/code `file`). -/
structure NoteNode where
  kind : NoteNodeKind := .note
  name : String
  relPath : String
  title : String := ""
  preview : String := ""
  isVoice : Bool := false
  durationBadge : String := ""
  synced : Bool := false
  fileKind : String := ""
  updatedAt : Nat := 0
  children : List NoteNode := []
  deriving Repr, BEq, Inhabited

namespace NoteNode

partial def leafCount : NoteNode → Nat
  | n =>
    match n.kind with
    | .folder => n.children.foldl (fun acc c => acc + leafCount c) 0
    | _ => 1

def displayLabel (n : NoteNode) : String :=
  match n.kind with
  | .folder => n.name
  | .note => if n.title.isEmpty then n.name else n.title
  | .file => n.name

def iconName (n : NoteNode) (expanded : Bool := false) : String :=
  match n.kind with
  | .folder => if expanded then "folder-open" else "folder"
  | .note => if n.isVoice then "voice" else "note"
  | .file =>
    if n.fileKind == "image" then "photo"
    else if n.fileKind == "audio" then "waveform"
    else "file"

end NoteNode

/-- Reserved sidebar row IDs for top-level actions & footer. -/
def rowIdNewNote : String := "nav:new-note"
def rowIdNewRecording : String := "nav:new-recording"
def rowIdImportFile : String := "nav:import-file"
def rowIdPhoneLive : String := "nav:phone-live"
def rowIdSectionNotes : String := "sec:notes"
def rowIdFooterSync : String := "footer:sync"
def rowIdPendingFolderPrefix : String := "__new_folder__:"

/-- Base widget hit ID for sidebar rows (`10000 + rowIndex`). -/
def sidebarRowHitBase : Nat := 10000

/-- Full pure UI model of Scribe's native chrome. -/
structure ScribeState where
  theme : ThemeMode := .dark
  shellLayout : ShellLayoutState := {}
  sidebarScroll : ScrollPhysics := {}
  sidebarScrollbar : OverlayScrollbarState := {}
  nowMs : Nat := 0
  notesRootLabel : String := "~/Notes"
  tree : List NoteNode := []
  expandedFolders : List String := []
  activePath : String := ""
  activeFolder : String := ""
  selection : SelectionState String := {}
  inlineRename : Option InlineRenameState := none
  inlineRenameParentFolder : Option String := none
  kitContextMenu : Option ContextMenuState := none
  kitPalette : PaletteState :=
    { placeholder := "Search notes, voice transcripts, LaTeX, or commands…" }
  canBack : Bool := false
  canForward : Bool := false
  recordingActive : Bool := false
  recordingElapsed : String := ""
  phoneConnected : Bool := false
  phoneRecording : Bool := false
  syncStatusText : String := "Hindsight synced"
  syncBusy : Bool := false
  hoveredHitId : Option Nat := none
  webFocused : Bool := false
  deriving Repr, Inhabited

def kitTheme (mode : ThemeMode) (frosted : Bool := true) : LeanUI.Theme :=
  LeanUI.Kit.Theme.resolveTheme .editorial mode frosted

/-- Parent directory of a slash-separated relative path (`""` for root entries). -/
def parentRelFolder (relPath : String) : String :=
  let parts := (relPath.splitOn "/").filter (!·.isEmpty)
  match parts.reverse with
  | [] | [_] => ""
  | _ :: revParents => String.intercalate "/" revParents.reverse

/-- Lookup a `NoteNode` by `relPath` across the recursive tree. -/
partial def findNodeByPath (nodes : List NoteNode) (target : String) : Option NoteNode :=
  match nodes with
  | [] => none
  | n :: rest =>
    if n.relPath == target then some n
    else
      match findNodeByPath n.children target with
      | some hit => some hit
      | none => findNodeByPath rest target

/-- Collect all folder relative paths in pre-order (used to build the `Move to ▸` submenu). -/
partial def collectFolderPaths (nodes : List NoteNode) : List (String × String) :=
  nodes.foldl (fun acc n =>
    if n.kind == .folder then
      acc ++ [(n.relPath, n.name)] ++ collectFolderPaths n.children
    else acc) []

/-- Flatten all notes & files in pre-order (used by `CommandPalette`). -/
partial def collectAllLeaves (nodes : List NoteNode) : List NoteNode :=
  nodes.foldl (fun acc n =>
    match n.kind with
    | .folder => acc ++ collectAllLeaves n.children
    | _ => acc ++ [n]) []

/-- Pre-order visible `relPath` order of tree nodes (folders + leaves) currently shown in the sidebar. -/
partial def visibleTreeOrderFrom (expanded : List String) (nodes : List NoteNode) : List String :=
  nodes.foldl (fun acc n =>
    match n.kind with
    | .folder =>
      let isExp := expanded.contains n.relPath
      let kids := if isExp then visibleTreeOrderFrom expanded n.children else []
      acc ++ [n.relPath] ++ kids
    | _ =>
      acc ++ [n.relPath]) []

def visibleTreeOrder (st : ScribeState) : List String :=
  visibleTreeOrderFrom st.expandedFolders st.tree

/-- Build the complete `Array SidebarRow` (top actions, `"NOTES"` header, curved-rail tree, and Hindsight footer). -/
partial def buildSidebarRows (st : ScribeState) : Array SidebarRow := Id.run do
  let pal := (kitTheme st.theme true).palette
  let mut raw : Array SidebarRow := #[]
  let nextWid (arr : Array SidebarRow) : Nat := sidebarRowHitBase + arr.size

  -- 1. Top-level Scribe navigation / quick creation rows
  raw := raw.push {
    widgetId := nextWid raw
    id := rowIdNewNote
    kind := .nav
    title := "New Note"
    icon := "new-note"
    shortcut := "⌘N"
  }
  let recTitle :=
    if st.recordingActive then
      if st.recordingElapsed.isEmpty then "Recording · Live" else s!"Recording · {st.recordingElapsed}"
    else "New Recording"
  raw := raw.push {
    widgetId := nextWid raw
    id := rowIdNewRecording
    kind := .nav
    title := recTitle
    icon := "microphone"
    shortcut := if st.recordingActive then "" else "⌘R"
    isRunning := st.recordingActive
    iconColor := if st.recordingActive then some pal.danger else none
  }
  if st.phoneConnected then
    raw := raw.push {
      widgetId := nextWid raw
      id := rowIdPhoneLive
      kind := .nav
      title := if st.phoneRecording then "Phone Live · Rec" else "Phone Live"
      icon := "phone"
      isRunning := st.phoneRecording
      statusDot := some (if st.phoneRecording then pal.danger else pal.success)
    }

  -- 2. Section header (`NOTES` + hover/visible `+` for inline New Folder!)
  raw := raw.push {
    widgetId := nextWid raw
    id := rowIdSectionNotes
    kind := .sectionHeader
    title := "NOTES"
    hasPlusAction := true
  }

  -- 3. Optional pending inline New Folder row at root (`parent == ""`)
  if let (some ir, some parentF) := (st.inlineRename, st.inlineRenameParentFolder) then
    if parentF.isEmpty then
      raw := raw.push {
        widgetId := nextWid raw
        id := ir.rowId
        kind := .folder
        title := ir.text
        icon := "folder-open"
        depth := 0
        expanded := true
        expandable := false
      }

  -- 4. Recursive `~/Notes` hierarchy
  let rec appendTree (depth : Nat) (nodes : List NoteNode) (acc0 : Array SidebarRow) : Array SidebarRow :=
    Id.run do
      let mut acc := acc0
      for n in nodes do
        let isFolder := n.kind == .folder
        let isExp := isFolder && st.expandedFolders.contains n.relPath
        let countOpt := if isFolder then some n.leafCount else none
        let dotOpt : Option Color :=
          if !isFolder && n.synced then some pal.success else none
        acc := acc.push {
          widgetId := sidebarRowHitBase + acc.size
          id := n.relPath
          kind := if isFolder then .folder else .item
          title := n.displayLabel
          icon := n.iconName isExp
          depth := depth
          expanded := isExp
          expandable := isFolder
          badge := countOpt
          shortcut := if !isFolder then n.durationBadge else ""
          hasPlusAction := isFolder
          statusDot := dotOpt
        }
        if isFolder && isExp then
          if let (some ir, some parentF) := (st.inlineRename, st.inlineRenameParentFolder) then
            if parentF == n.relPath then
              acc := acc.push {
                widgetId := sidebarRowHitBase + acc.size
                id := ir.rowId
                kind := .folder
                title := ir.text
                icon := "folder-open"
                depth := depth + 1
                expanded := true
                expandable := false
              }
          acc := appendTree (depth + 1) n.children acc
      return acc

  raw := appendTree 0 st.tree raw

  -- 5. Pinned Hindsight sync & vault footer row
  raw := raw.push {
    widgetId := nextWid raw
    id := rowIdFooterSync
    kind := .footer
    title := st.syncStatusText
    icon := "sync"
    isRunning := st.syncBusy
    shortcut := "⌘T"
  }

  return annotateTreeRails raw

/-- Pure state transitions for Scribe's native chrome (testable & formally verified). -/
inductive ScribeAction where
  | toggleTheme
  | setTheme (mode : ThemeMode)
  | toggleSidebar
  | resizeSidebarTo (widthPx : Nat)
  | toggleFolder (relPath : String)
  | expandFolder (relPath : String)
  | selectTreeItem (relPath : String) (shift : Bool) (cmdOrCtrl : Bool)
  | contextSelectTreeItem (relPath : String)
  | markSelectionCut
  | clearSelection
  | startInlineRename (relPath currentLabel : String)
  | startInlineNewFolder (parentFolder : String)
  | cancelInlineRename
  | openPalette
  | closePalette
  | openContextMenu (cm : ContextMenuState)
  | closeContextMenu
  | escape
  deriving Repr

def reduce (st : ScribeState) (act : ScribeAction) : ScribeState :=
  match act with
  | .toggleTheme =>
    { st with theme := st.theme.toggle }
  | .setTheme m =>
    { st with theme := m }
  | .toggleSidebar =>
    { st with shellLayout := { st.shellLayout with sidebarVisible := !st.shellLayout.sidebarVisible, resizingDivider := false } }
  | .resizeSidebarTo w =>
    { st with shellLayout := { st.shellLayout with sidebarWidthPx := clampSidebarWidth w } }
  | .toggleFolder rel =>
    let nextExp :=
      if st.expandedFolders.contains rel then st.expandedFolders.filter (· != rel)
      else st.expandedFolders ++ [rel]
    { st with expandedFolders := nextExp, activeFolder := rel }
  | .expandFolder rel =>
    let nextExp := if st.expandedFolders.contains rel then st.expandedFolders else st.expandedFolders ++ [rel]
    { st with expandedFolders := nextExp, activeFolder := rel }
  | .selectTreeItem rel shift cmdOrCtrl =>
    let order := visibleTreeOrder st
    let nextSel :=
      if shift then st.selection.shiftClick order rel
      else if cmdOrCtrl then st.selection.toggleClick rel
      else st.selection.plainClick rel
    let nextActive :=
      if !shift && !cmdOrCtrl then rel
      else if st.activePath.isEmpty then rel else st.activePath
    let nextFolder :=
      match findNodeByPath st.tree rel with
      | some n => if n.kind == .folder then n.relPath else parentRelFolder rel
      | none => parentRelFolder rel
    { st with
      selection := nextSel
      activePath := nextActive
      activeFolder := nextFolder
      kitContextMenu := none
      webFocused := false }
  | .contextSelectTreeItem rel =>
    { st with
      selection := st.selection.contextClick rel
      webFocused := false }
  | .markSelectionCut =>
    { st with selection := st.selection.markCut st.selection.selected, kitContextMenu := none }
  | .clearSelection =>
    { st with selection := {} }
  | .startInlineRename rel curLabel =>
    { st with
      inlineRename := some (InlineRenameState.start rel curLabel)
      inlineRenameParentFolder := none
      kitContextMenu := none
      kitPalette := st.kitPalette.close
      webFocused := false }
  | .startInlineNewFolder parentF =>
    let nextExp :=
      if !parentF.isEmpty && !st.expandedFolders.contains parentF then st.expandedFolders ++ [parentF]
      else st.expandedFolders
    let rowId := rowIdPendingFolderPrefix ++ parentF
    { st with
      expandedFolders := nextExp
      activeFolder := parentF
      inlineRename := some (InlineRenameState.start rowId "New Folder")
      inlineRenameParentFolder := some parentF
      kitContextMenu := none
      kitPalette := st.kitPalette.close
      webFocused := false }
  | .cancelInlineRename =>
    { st with inlineRename := none, inlineRenameParentFolder := none }
  | .openPalette =>
    { st with
      kitPalette := st.kitPalette.openFresh
      kitContextMenu := none
      inlineRename := none
      inlineRenameParentFolder := none }
  | .closePalette =>
    { st with kitPalette := st.kitPalette.close }
  | .openContextMenu cm =>
    { st with kitContextMenu := some cm, inlineRename := none, inlineRenameParentFolder := none, webFocused := false }
  | .closeContextMenu =>
    { st with kitContextMenu := none }
  | .escape =>
    if st.inlineRename.isSome then
      { st with inlineRename := none, inlineRenameParentFolder := none }
    else if st.kitContextMenu.isSome then
      { st with kitContextMenu := none }
    else if st.kitPalette.isOpen then
      { st with kitPalette := st.kitPalette.close }
    else
      { st with selection := st.selection.escapeReset }

-- =============================================================================
-- WPE input encoding (`leanui-webview-host` contract, `ORB_WV_MOD_*` / device px)
-- =============================================================================

/-- Translate LeanUI modifier bits (Shift=1, Ctrl=2, Alt=4, Super=8) into the WPE / `ORB_WV_MOD_*`
encoding expected by `leanui-webview-host` (Ctrl=1, Shift=2, Alt=4, Meta=8). Sending LeanUI bits
verbatim turns Ctrl+C/V/X/A/Z into Shift+letter (literal text) and Shift+Arrow into Ctrl+Arrow
(no selection extension) inside the WPE markdown editor. -/
def wpeMods (m : UInt32) : UInt32 :=
  (if m &&& 1 != 0 then 2 else 0) ||| (if m &&& 2 != 0 then 1 else 0) ||| (m &&& 0xC)

/-- Map a Wayland pointer position (1/64 logical px sub-units) to the WPE stage's device-pixel space.
The host divides by its own `wpe_scale` and zooms the page by `scale120`, so it expects device px
relative to the stage origin (right of the `sbDevW`-wide native sidebar), not logical px. -/
def webStagePointDev (scale120 : Nat) (sbDevW : Nat) (x y : Int) : Int × Int :=
  -- Same round-to-nearest as `LeanUI.roundDev` / `HybridInputSession.roundSubToDev`.
  -- Inlined so this module does not import `LeanUI.WebView.Session` (that cone pulls
  -- path-dep `LeanUI.FFI` into the untrusted kernel re-check).
  let sc : Nat := max 1 scale120
  let round (v : Int) := (v * sc + (subPerPx * scaleDen / 2 : Nat)) / (subPerPx * scaleDen : Nat)
  (round x - (sbDevW : Int), round y)

/-- The projection is within half a device pixel, including outside a captured stage. -/
theorem stage_rounding_bound (x : Int) (sc sb : Nat) :
    let device := (webStagePointDev sc sb x 0).1 + sb
    (device * 7680 - x * (max 1 sc : Nat)).natAbs ≤ 3840 := by
  simp only [webStagePointDev, subPerPx, scaleDen]
  omega

/-- Wayland's implicit grab covers the whole window. Keep its original client surface
    even when subsequent buttons or motion cross the native/WebKit divider. -/
inductive PointerOwner where
  | stage | native
  deriving BEq, DecidableEq, Inhabited

structure PointerGrab where
  owner : PointerOwner
  held : List Nat
  deriving Inhabited

/-- The first press selects the owner. An unmatched release has no recipient. -/
def routeButton (grab : Option PointerGrab) (hit : PointerOwner) (button : Nat) (down : Bool) :
    Option PointerOwner × Option PointerGrab :=
  match grab with
  | none => if down then (some hit, some ⟨hit, [button]⟩) else (none, none)
  | some g =>
    if down == g.held.contains button then (none, grab)
    else
      let held := if down then button :: g.held else g.held.erase button
      (some g.owner, if held.isEmpty then none else some { g with held })

/-- A matching release is delivered to the first surface, regardless of the new hit. -/
theorem release_to_owner (g : PointerGrab) (hit : PointerOwner) (button : Nat)
    (h : button ∈ g.held) :
    (routeButton (some g) hit button false).1 = some g.owner := by
  simp [routeButton, h]

/-- The final release ends capture even outside the original surface. -/
theorem last_release_ends_grab (owner hit : PointerOwner) (button : Nat) :
    routeButton (some ⟨owner, [button]⟩) hit button false = (some owner, none) := by
  simp [routeButton]

/-- Committed text forwarded to WPE as `imeCommit`. Plain ASCII typing already reaches WebKit via
the keysym path, so forwarding it again would insert every character twice. -/
def forwardTextAsImeCommit (utf8 : String) : Bool :=
  utf8.utf8ByteSize > 1

end ScribeDesktop
