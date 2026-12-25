import LeanUI
import LeanUI.Runtime
import LeanUI.WebView
import LeanUI.Json
import LeanUI.Kit
import LeanUI.Kit.Shaper
import ScribeDesktop.State
import ScribeDesktop.Ui
/-!
# ScribeDesktop.Main — Zero-GTK Native `LeanUI.Kit.AppShell` + WPE 2.54.3 DMA-BUF Entry Point

Replaces the legacy GTK3 + WebKit2GTK shell (`desktop/linux_shell/main.c`) with a 100% pure Lean 4 +
Vulkan + WPE WebKit 2.54.3 (`leanui-webview-host`) binary:
- **Left Pane**: Native Vulkan `LeanUI.Kit.SidebarTree` over `~/Notes` (`220px` resizable `160..420px`,
  `78%`/`86%` frosted blur, `35px` aligned topbar, curved `.treeDecoration` rails, native in-place
  `InlineRenameState` replacing `window.prompt()`, `SelectionState String` Shift/Cmd multi-select +
  Cut/Paste/Bulk Delete, live recording/phone spinner), native `560px` `CommandPalette` (`Cmd+Shift+F`),
  and native Dark/Light `ContextMenu` (`Move to ▸`).
- **Right Pane**: `LeanUI.WebView` (`leanui-webview-host`) zero-copy DMA-BUF / RGBA8 editorial stage
  (`#FBFAF6` Warm Paper / `#131110` Warm Charcoal, Markdown + KaTeX + Mermaid + voice playback + Copilot)
  talking to `scribe-locald`.
-/
namespace ScribeDesktop

open LeanUI
open LeanUI.Kit
open LeanUI.Kit.Theme
open LeanUI.Kit.SidebarTree
open LeanUI.Kit.CommandPalette
open LeanUI.Kit.ContextMenu
open LeanUI.Kit.AppShell
open LeanUI.Kit.ShellController
open LeanUI.Kit.Shaper

-- =============================================================================
-- 1. Pure Lean `~/Notes` Filesystem Scanner + XDG Portal Theme Detection
-- =============================================================================

private def extractLineAfterPrefix (line pfx : String) : Option String :=
  let t := line.trimAscii.toString
  if t.startsWith pfx then
    let rest := (t.drop pfx.length).toString.trimAscii.toString
    let unq :=
      if rest.length >= 2 && rest.startsWith "\"" && rest.endsWith "\"" then
        String.ofList (rest.toList.drop 1 |>.dropLast)
      else rest
    if unq.isEmpty then none else some unq
  else none

private def formatDurationSecs (raw : String) : String :=
  let whole : Nat := ((raw.splitOn ".").head?.getD "").trimAscii.toString.toNat?.getD 0
  if whole == 0 then ""
  else
    let mins := whole / 60
    let secs := whole % 60
    let pad2 (n : Nat) := if n < 10 then s!"0{n}" else toString n
    s!"{pad2 mins}:{pad2 secs}"

private def parseMarkdownMeta (fallbackStem md : String) : String × String × Bool × String := Id.run do
  let lines := md.splitOn "\n"
  let mut inFm := false
  let mut fmDone := false
  let mut title := ""
  let mut preview := ""
  let mut isVoice := false
  let mut durBadge := ""
  let mut idx := 0
  for rawLine in lines do
    let line := rawLine.trimAscii.toString
    if idx == 0 && line == "---" then
      inFm := true
    else if inFm then
      if line == "---" then
        inFm := false
        fmDone := true
      else
        if let some t := extractLineAfterPrefix line "title:" then
          if title.isEmpty then title := t
        if (extractLineAfterPrefix line "recorded_at:").isSome then
          isVoice := true
        if let some ds := extractLineAfterPrefix line "duration_secs:" then
          isVoice := true
          durBadge := formatDurationSecs ds
    else
      if title.isEmpty && line.startsWith "#" then
        let h := (line.dropWhile (· == '#')).toString.trimAscii.toString
        if !h.isEmpty then title := h
      else if preview.isEmpty && !line.isEmpty && !line.startsWith "```" && !line.startsWith "$$" then
        let clean := String.ofList (line.toList.take 72)
        preview := clean
    idx := idx + 1
    if !title.isEmpty && !preview.isEmpty && (fmDone || idx > 24) then
      break
  let finalTitle := if title.isEmpty then fallbackStem.replace "_" " " |>.replace "-" " " else title
  return (finalTitle, preview, isVoice, durBadge)

private def classifyNonNoteExt (ext : String) : String :=
  if [".png", ".jpg", ".jpeg", ".webp", ".gif", ".svg", ".avif"].contains ext then "image"
  else if ext == ".pdf" then "pdf"
  else if [".m4a", ".mp3", ".wav", ".ogg", ".flac", ".opus"].contains ext then "audio"
  else if [".mp4", ".webm", ".mov", ".mkv"].contains ext then "video"
  else "text"

private def fileExtensionLower (fname : String) : String × String :=
  let parts := fname.splitOn "."
  match parts.reverse with
  | [] | [_] => (fname, "")
  | ext :: revStem =>
    (String.intercalate "." revStem.reverse, "." ++ ext.toLower)

/-- Recursively scan `notesRoot` into a sorted `List NoteNode` in pure Lean `IO`. -/
partial def scanNotesDirectory (notesRoot : System.FilePath) (relDir : String := "") : IO (List NoteNode) := do
  let dirPath := if relDir.isEmpty then notesRoot else notesRoot / relDir
  if !(← dirPath.pathExists) then return []
  let entries ← try dirPath.readDir catch _ => pure #[]
  let audioExts : List String := [".m4a", ".mp3", ".wav", ".ogg", ".webm"]
  -- Collect `.md` stems in this folder so companion audio files stay tucked under their voice note
  let mut mdStems : List String := []
  let mut audioStems : List String := []
  for e in entries do
    if !e.fileName.startsWith "." && !e.fileName.endsWith ".tmp" then
      let (stem, ext) := fileExtensionLower e.fileName
      if ext == ".md" then mdStems := stem :: mdStems
      else if audioExts.contains ext then audioStems := stem :: audioStems

  let mut folders : Array NoteNode := #[]
  let mut leaves : Array NoteNode := #[]
  for e in entries do
    let name := e.fileName
    if !name.startsWith "." && !name.endsWith ".tmp" then
      let rel := if relDir.isEmpty then name else s!"{relDir}/{name}"
      let isDir ← try e.path.isDir catch _ => pure false
      if isDir then
        let kids ← scanNotesDirectory notesRoot rel
        folders := folders.push {
          kind := .folder
          name := name
          relPath := rel
          children := kids
        }
      else
        let (stem, ext) := fileExtensionLower name
        if !(audioExts.contains ext && mdStems.contains stem) then
          if ext == ".md" then
            let md ← try IO.FS.readFile e.path catch _ => pure ""
            let (title, preview, fmVoice, durBadge) := parseMarkdownMeta stem md
            let hasAudio := audioStems.contains stem
            leaves := leaves.push {
              kind := .note
              name := name
              relPath := rel
              title := title
              preview := preview
              isVoice := fmVoice || hasAudio
              durationBadge := durBadge
              synced := true
            }
          else
            leaves := leaves.push {
              kind := .file
              name := name
              relPath := rel
              title := name
              fileKind := classifyNonNoteExt ext
            }
  let sortedFolders := folders.qsort (fun a b => a.name.toLower < b.name.toLower)
  let sortedLeaves := leaves.qsort (fun a b => a.name.toLower < b.name.toLower)
  return sortedFolders.toList ++ sortedLeaves.toList

/-- Detect system Dark/Light preference via XDG Desktop Portal `org.freedesktop.appearance` / `gsettings`. -/
def detectSystemThemeMode (fallback : ThemeMode := .dark) : IO ThemeMode := do
  if let some envTheme ← IO.getEnv "SCRIBE_THEME" then
    let clean := envTheme.trimAscii.toString.toLower
    if clean == "light" then return .light
    if clean == "dark" then return .dark
  try
    let out ← IO.Process.output {
      cmd := "gdbus"
      args := #["call", "--session", "--dest", "org.freedesktop.portal.Desktop",
                "--object-path", "/org/freedesktop/portal/desktop",
                "--method", "org.freedesktop.portal.Settings.Read",
                "org.freedesktop.appearance", "color-scheme"]
    }
    if out.exitCode == 0 then
      if (out.stdout.splitOn "uint32 2").length > 1 then return .light
      if (out.stdout.splitOn "uint32 1").length > 1 then return .dark
  catch _ => pure ()
  try
    let out ← IO.Process.output {
      cmd := "gsettings"
      args := #["get", "org.gnome.desktop.interface", "color-scheme"]
    }
    if out.exitCode == 0 then
      let s := out.stdout.toLower
      if (s.splitOn "prefer-light").length > 1 || (s.splitOn "'default'").length > 1 then return .light
      if (s.splitOn "prefer-dark").length > 1 then return .dark
  catch _ => pure ()
  return fallback

-- =============================================================================
-- 2. Loopback HTTP Helpers (`scribe-locald` + JS Escaping)
-- =============================================================================

private def jsStringLiteral (s : String) : String :=
  "\"" ++ (s.foldl (fun acc c =>
    if c == '\\' then acc ++ "\\\\"
    else if c == '"' then acc ++ "\\\""
    else if c == '\n' then acc ++ "\\n"
    else if c == '\r' then acc ++ "\\r"
    else acc.push c) "") ++ "\""

private def jsonEscape (s : String) : String :=
  s.foldl (fun acc c =>
    if c == '\\' then acc ++ "\\\\"
    else if c == '"' then acc ++ "\\\""
    else if c == '\n' then acc ++ "\\n"
    else if c == '\r' then acc ++ "\\r"
    else if c == '\t' then acc ++ "\\t"
    else acc.push c) ""

private def percentEncodePath (s : String) : String := Id.run do
  let hexDigit (n : Nat) : Char :=
    if n < 10 then Char.ofNat ('0'.toNat + n) else Char.ofNat ('A'.toNat + (n - 10))
  let mut out := ""
  for b in s.toUTF8 do
    let n := b.toNat
    let safe :=
      (0x30 <= n && n <= 0x39) || (0x41 <= n && n <= 0x5A) ||
      (0x61 <= n && n <= 0x7A) || n == 0x2D || n == 0x5F || n == 0x2E
    if safe then out := out.push (Char.ofNat n)
    else
      out := out.push '%'
      out := out.push (hexDigit (n / 16))
      out := out.push (hexDigit (n % 16))
  return out

inductive BgCommand where
  | reloadVault
  | createNote (folder title : String)
  | createFolder (relPath : String)
  | renamePath (oldRel newRel : String)
  | movePaths (paths : List String) (destFolder : String)
  | deletePaths (paths : List String)
  | triggerSync
  deriving Repr

inductive BgUpdate where
  | treeLoaded (nodes : List NoteNode) (openAfter : Option String) (reloadWeb : Bool)
  | recordingStatus (recActive : Bool) (elapsed : String) (phoneConn phoneRec : Bool)
  | syncDone (label : String)
  | systemTheme (mode : ThemeMode)

private def curlJson (method url : String) (bodyJson : Option String := none) : IO (Bool × String) := do
  let baseArgs : Array String := #["-sS", "--max-time", "4", "-X", method]
  let args := match bodyJson with
    | some body => baseArgs ++ #["-H", "Content-Type: application/json", "-d", body, url]
    | none => baseArgs ++ #[url]
  try
    let out ← IO.Process.output { cmd := "curl", args := args }
    return (out.exitCode == 0, out.stdout)
  catch _ =>
    return (false, "")

private def extractJsonStringField (j : LeanUI.Json) (k : String) : Option String :=
  match j.getObjVal? k with
  | .ok (.str s) => some s
  | _ => none

private def extractJsonBoolField (j : LeanUI.Json) (k : String) : Option Bool :=
  match j.getObjVal? k with
  | .ok (.bool b) => some b
  | _ => none

private def extractJsonIntField (j : LeanUI.Json) (k : String) : Option Int :=
  match j.getObjVal? k with
  | .ok (.num n) =>
    if n.exponent == 0 then some n.mantissa
    else some (n.mantissa / (Int.ofNat (10 ^ n.exponent)))
  | _ => none

private def pushUpdate (qRef : IO.Ref (Array BgUpdate)) (notify : IO Unit) (u : BgUpdate) : IO Unit := do
  qRef.modify (·.push u)
  notify

private def spawnBgCommand (port : Nat) (notesDir : System.FilePath) (cmd : BgCommand)
    (qRef : IO.Ref (Array BgUpdate)) (notify : IO Unit) : IO Unit := do
  let base := s!"http://127.0.0.1:{port}"
  let _ ← IO.asTask do
    match cmd with
    | .reloadVault =>
      let tree ← scanNotesDirectory notesDir
      pushUpdate qRef notify (.treeLoaded tree none false)
    | .createNote folder title =>
      let payload := s!"\{\"title\":\"{jsonEscape title}\",\"folder\":\"{jsonEscape folder}\"}"
      let (_, resp) ← curlJson "POST" s!"{base}/api/notes" (some payload)
      let createdPath : Option String :=
        match LeanUI.Json.parse resp with
        | .ok j => extractJsonStringField j "rel_path"
        | .error _ => none
      let tree ← scanNotesDirectory notesDir
      pushUpdate qRef notify (.treeLoaded tree createdPath true)
    | .createFolder relPath =>
      let payload := s!"\{\"rel_path\":\"{jsonEscape relPath}\"}"
      discard <| curlJson "POST" s!"{base}/api/folder" (some payload)
      let tree ← scanNotesDirectory notesDir
      pushUpdate qRef notify (.treeLoaded tree none true)
    | .renamePath oldRel newRel =>
      let payload := s!"\{\"old_path\":\"{jsonEscape oldRel}\",\"new_path\":\"{jsonEscape newRel}\"}"
      let (ok, _) ← curlJson "POST" s!"{base}/api/rename" (some payload)
      let tree ← scanNotesDirectory notesDir
      let openAfter := if ok && newRel.toLower.endsWith ".md" then some newRel else none
      pushUpdate qRef notify (.treeLoaded tree openAfter true)
    | .movePaths paths destFolder =>
      for oldRel in paths do
        let baseName := (oldRel.splitOn "/").getLast?.getD oldRel
        let newRel := if destFolder.isEmpty then baseName else s!"{destFolder}/{baseName}"
        if newRel != oldRel then
          let payload := s!"\{\"old_path\":\"{jsonEscape oldRel}\",\"new_path\":\"{jsonEscape newRel}\"}"
          discard <| curlJson "POST" s!"{base}/api/rename" (some payload)
      let tree ← scanNotesDirectory notesDir
      pushUpdate qRef notify (.treeLoaded tree none true)
    | .deletePaths paths =>
      for rel in paths do
        discard <| curlJson "DELETE" s!"{base}/api/path?path={percentEncodePath rel}"
      let tree ← scanNotesDirectory notesDir
      pushUpdate qRef notify (.treeLoaded tree none true)
    | .triggerSync =>
      let (ok, _) ← curlJson "POST" s!"{base}/api/sync" (some "{}")
      pushUpdate qRef notify (.syncDone (if ok then "Hindsight synced" else "Local vault ready"))

-- =============================================================================
-- 3. Live Hybrid Window Model (`LeanUI.Kit` + `LeanUI.WebView` WPE 2.54.3)
-- =============================================================================

inductive WebCommand where
  | execJs (script : String)
  | sendInput (ev : WebView.InputEvent)
  | resize (devW devH scale120 : UInt32)

structure LiveApp where
  ui : ScribeState := {}
  wv : WebView.Handle := ⟨0⟩
  webImage : Option RasterImage := none
  webImageId : Option UInt32 := none
  webGen : Nat := 0
  takenAtFrame : Nat := 0
  retiring : Array (UInt32 × Nat) := #[]
  focusSidebar : Option Bool := none
  webCursorShape : UInt32 := 1
  webImeCaret : Option Rect := none
  nativeImeField : Option Rect := none
  webImeSession : Nat := 0
  lastStageDevSize : Nat × Nat × Nat := (0, 0, 120)
  cachedRows : Array SidebarRow := #[]
  paintedRows : Array SidebarRow := #[]
  cachedPalette : Array PaletteItem := #[]
  pendingBg : List BgCommand := []
  pendingWeb : List WebCommand := []
  modsHeld : UInt32 := 0
  committedSyms : List UInt32 := []
  pointerSub : Option (Int × Int) := none
  grab : Option PointerGrab := none
  windowActive : Bool := true
  scrollOwner : Option PointerOwner := none
  scrollRemainder : Int × Int := (0, 0)
  lastEventMs : Nat := 0
  lastRowClickId : String := ""
  lastRowClickMs : Nat := 0
  spinnerPhase : Nat := 0
  /-- The host currently sends zero-copy DMA-BUF frames (cleared the moment the renderer can no
      longer import them, see `pollFrame`). -/
  zeroCopyOn : Bool := false
  /-- Wave R2 shell router. `modalOpen` stays false here: inline rename commits on an outside
  click, while the palette and context menu use the controller's focus trap. -/
  shellCtrl : ShellControllerState := {}
  /-- Previous frame's overlay-scrollbar thumb visibility, so the fade can request the one frame
  that erases a ghost thumb after opacity hits zero. -/
  prevThumbVisible : Bool := false
  deriving Inhabited

/-- Zero copy needs both ends: the compositor must offer `zwp_linux_dmabuf_v1` frames *and* the
    renderer must be able to import another process's buffer as a sampled texture. The Phase 1
    (`present`) and CPU backends draw pixels only, so a DMA-BUF frame shows up there as the flat
    placeholder box — which is what turned the note pane into a blank `#C8D2E6` rectangle. -/
private def zeroCopyFits (hostHasDmabuf : Bool) (vk : Vulkan.VulkanContext) : Bool :=
  hostHasDmabuf && vk.backend == .vkInstanced && vk.canImportDmabuf

private def refreshCaches (a : LiveApp) : LiveApp :=
  let rows := buildSidebarRows a.ui
  { a with
    cachedRows := rows
    paintedRows := if a.paintedRows.isEmpty then rows else a.paintedRows
    cachedPalette := Ui.buildScribePaletteItems a.ui }

private def paintedSidebarRow? (a : LiveApp) (rIdx : Nat) : Option SidebarRow :=
  let painted := if a.paintedRows.isEmpty then a.cachedRows else a.paintedRows
  match painted[rIdx]? with
  | some pRow =>
    a.cachedRows.find? (fun cur => cur.id == pRow.id && cur.kind == pRow.kind)
  | none => none

private def LiveApp.pointerLogX (a : LiveApp) : Int := (a.pointerSub.getD (0, 0)).1 / subPerPx
private def LiveApp.pointerLogY (a : LiveApp) : Int := (a.pointerSub.getD (0, 0)).2 / subPerPx

private def LiveApp.stageGrab (a : LiveApp) : Bool := a.grab.any (·.owner == .stage)

/-- Project palette / context-menu / divider flags into the shell router. Inline rename is not a
shell modal (`modalOpen` stays false) so an outside click still commits it. -/
private def syncShellFlags (a : LiveApp) : LiveApp :=
  let s := a.shellCtrl
  { a with shellCtrl := { s with
      darkTheme := a.ui.theme.isDark
      modalOpen := false
      paletteOpen := a.ui.kitPalette.isOpen
      contextMenuOpen := a.ui.kitContextMenu.isSome
      activeDividerDrag := a.ui.shellLayout.resizingDivider } }

/-- Monotonic shell clock. `rawNowMs` may go backwards; `nowMs` never does. -/
private def advanceShellClock (a : LiveApp) (rawNowMs : Nat) : LiveApp × Nat :=
  let a := syncShellFlags a
  let (s, now) := a.shellCtrl.stepClock rawNowMs
  ({ a with shellCtrl := s, ui := { a.ui with nowMs := now } }, now)

/-- An outside press on the open palette or context menu. The controller closes that layer and
sets `swallowNextPointerUp` so the matching release cannot become a web-stage click. Call this
while the overlay is still open. -/
private def markOutsideOverlayDismiss (a : LiveApp) : LiveApp :=
  let a := syncShellFlags a
  if !a.shellCtrl.hasOverlay then a
  else
    let (s, tgt) := a.shellCtrl.routePointerDown false false
    if tgt == .swallowed then { a with shellCtrl := s } else a

/-- Zero-idle frame: coasting, scrollbar fade (including one ghost-thumb removal), or a visible
spinner. No overflow must not treat a stale `lastScrollMs` as a fade. -/
private def shellFadeActive (a : LiveApp) (hasOverflow sbDrag : Bool) : Bool :=
  if !hasOverflow then false
  else scrollbarFadeActive a.ui.sidebarScrollbar a.ui.nowMs sbDrag a.prevThumbVisible

private def shellFrameDue (a : LiveApp) (hasOverflow sbDrag : Bool) (viewRowsH : Nat) : Bool :=
  let spinner := a.windowActive &&
    hasVisibleRunningSidebarRow a.cachedRows a.ui.sidebarScroll.offsetPx viewRowsH
  needsFrame (needsAnimationTick a.ui.sidebarScroll.coasting (shellFadeActive a hasOverflow sbDrag)
    spinner false) false false

private def cssCursorToWaylandShape (css : String) : UInt32 :=
  match css with
  | "pointer" => 4
  | "text" => 9
  | "vertical-text" => 10
  | "ew-resize" => 26
  | "col-resize" => 30
  | "ns-resize" => 27
  | "row-resize" => 31
  | "grab" => 16
  | "grabbing" => 17
  | "move" => 13
  | "not-allowed" => 15
  | _ => 1

private def nextHeldMods (mods : UInt32) (sym : UInt32) (state : KeyState) : UInt32 :=
  let bit : UInt32 :=
    if sym == 0xffe1 || sym == 0xffe2 then 1       -- Shift
    else if sym == 0xffe3 || sym == 0xffe4 then 2  -- Ctrl
    else if sym == 0xffe9 || sym == 0xffea then 4  -- Alt
    else if sym == 0xffeb || sym == 0xffec then 8  -- Super
    else 0
  if bit == 0 then mods
  else if state == .released then mods &&& (0xFFFFFFFF ^^^ bit)
  else mods ||| bit

private def enqueueJs (a : LiveApp) (js : String) : LiveApp :=
  { a with pendingWeb := a.pendingWeb ++ [.execJs js] }

private def focusWebCommand (a : LiveApp) (js : String) : LiveApp :=
  enqueueJs { a with ui := { a.ui with webFocused := true } } js

private def enqueueWebInput (a : LiveApp) (ev : WebView.InputEvent) : LiveApp :=
  { a with pendingWeb := a.pendingWeb ++ [.sendInput ev] }

private def enqueueBg (a : LiveApp) (c : BgCommand) : LiveApp :=
  { a with pendingBg := a.pendingBg ++ [c] }

private def syncThemeToWeb (a : LiveApp) : LiveApp :=
  let tStr := if a.ui.theme.isDark then "dark" else "light"
  let cmd := WebCommand.execJs s!"window.__SCRIBE_SET_THEME__ && window.__SCRIBE_SET_THEME__(\"{tStr}\");"
  { a with pendingWeb := a.pendingWeb ++ [cmd] }

private def openNodeInWeb (a : LiveApp) (relPath : String) : LiveApp :=
  let kindStr :=
    match findNodeByPath a.ui.tree relPath with
    | some n => if n.kind == NoteNodeKind.file then "file" else "note"
    | none => if relPath.toLower.endsWith ".md" then "note" else "file"
  enqueueJs a s!"window.__SCRIBE_OPEN_PATH__ && window.__SCRIBE_OPEN_PATH__({jsStringLiteral relPath}, \"{kindStr}\");"

private def commitInlineRename (a : LiveApp) (rowId newTitle : String) : LiveApp :=
  let clean := (newTitle.replace "/" "-").replace "\\" "-" |>.trimAscii.toString
  let s0 := reduce a.ui .cancelInlineRename
  let a0 := refreshCaches { a with ui := s0 }
  if clean.isEmpty then a0
  else if rowId.startsWith rowIdPendingFolderPrefix then
    let parentF := (rowId.drop rowIdPendingFolderPrefix.length).toString
    let rel := if parentF.isEmpty then clean else s!"{parentF}/{clean}"
    let s1 := reduce a0.ui (.expandFolder rel)
    enqueueBg (refreshCaches { a0 with ui := s1 }) (.createFolder rel)
  else
    let parentF := parentRelFolder rowId
    let isNote := rowId.toLower.endsWith ".md"
    let finalName :=
      if isNote && !clean.toLower.endsWith ".md" then clean ++ ".md" else clean
    let newRel := if parentF.isEmpty then finalName else s!"{parentF}/{finalName}"
    if newRel == rowId then a0
    else enqueueBg a0 (.renamePath rowId newRel)

private def executePaletteChoice (a0 : LiveApp) (it : PaletteItem) : LiveApp :=
  let a := refreshCaches { a0 with ui := reduce a0.ui .closePalette }
  if it.id.startsWith "open:" then
    let rel := (it.id.drop 5).toString
    let s1 := reduce a.ui (.selectTreeItem rel false false)
    openNodeInWeb (refreshCaches { a with ui := s1 }) rel
  else if it.id == "cmd:newNote" then
    focusWebCommand a s!"window.__SCRIBE_NEW_NOTE__ && window.__SCRIBE_NEW_NOTE__({jsStringLiteral a.ui.activeFolder});"
  else if it.id == "cmd:newRecording" then
    focusWebCommand a s!"window.__SCRIBE_NEW_RECORDING__ && window.__SCRIBE_NEW_RECORDING__({jsStringLiteral a.ui.activeFolder});"
  else if it.id == "cmd:newFolder" then
    refreshCaches { a with ui := reduce a.ui (.startInlineNewFolder a.ui.activeFolder) }
  else if it.id == "cmd:toggleMode" then
    focusWebCommand a "window.__SCRIBE_TOGGLE_MODE__ && window.__SCRIBE_TOGGLE_MODE__();"
  else if it.id == "cmd:toggleCopilot" then
    focusWebCommand a "window.__SCRIBE_TOGGLE_COPILOT__ && window.__SCRIBE_TOGGLE_COPILOT__();"
  else if it.id == "cmd:sync" then
    enqueueBg (refreshCaches { a with ui := { a.ui with syncBusy := true, syncStatusText := "Syncing Hindsight…" } }) .triggerSync
  else if it.id == "cmd:toggleTheme" then
    syncThemeToWeb (refreshCaches { a with ui := reduce a.ui .toggleTheme })
  else a

private def executeContextMenuChoice (a0 : LiveApp) (it : MenuItem) : LiveApp :=
  let a := refreshCaches { a0 with ui := reduce a0.ui .closeContextMenu }
  if it.id.startsWith "open:" then
    let rel := (it.id.drop 5).toString
    match findNodeByPath a.ui.tree rel with
    | some n =>
      if n.kind == NoteNodeKind.folder then refreshCaches { a with ui := reduce a.ui (.toggleFolder rel) }
      else
        let s1 := reduce a.ui (.selectTreeItem rel false false)
        openNodeInWeb (refreshCaches { a with ui := s1 }) rel
    | none => openNodeInWeb a rel
  else if it.id.startsWith "new-note:" then
    let folder := (it.id.drop 9).toString
    let s1 := if folder.isEmpty then a.ui else reduce a.ui (.expandFolder folder)
    enqueueBg (refreshCaches { a with ui := s1 }) (.createNote folder "Untitled Note")
  else if it.id.startsWith "new-folder:" then
    let folder := (it.id.drop 11).toString
    refreshCaches { a with ui := reduce a.ui (.startInlineNewFolder folder) }
  else if it.id.startsWith "rename:" then
    let rel := (it.id.drop 7).toString
    let curName := match findNodeByPath a.ui.tree rel with
      | some n => if n.kind == NoteNodeKind.note then (fileExtensionLower n.name).1 else n.name
      | none => rel
    refreshCaches { a with ui := reduce a.ui (.startInlineRename rel curName) }
  else if it.id.startsWith "move:" then
    let dest := (it.id.drop 5).toString
    let targets := if a.ui.selection.selected.isEmpty then [a.ui.activePath] else a.ui.selection.selected
    let s1 := if dest.isEmpty then a.ui else reduce a.ui (.expandFolder dest)
    enqueueBg (refreshCaches { a with ui := reduce s1 .clearSelection }) (.movePaths targets dest)
  else if it.id == "ctx:cut" then
    refreshCaches { a with ui := reduce a.ui .markSelectionCut }
  else if it.id.startsWith "paste:" then
    let dest := (it.id.drop 6).toString
    let targets := a.ui.selection.cutIds
    if targets.isEmpty then a
    else
      let s1 := if dest.isEmpty then a.ui else reduce a.ui (.expandFolder dest)
      enqueueBg (refreshCaches { a with ui := reduce s1 .clearSelection }) (.movePaths targets dest)
  else if it.id == "ctx:delete" then
    let targets := if a.ui.selection.selected.isEmpty then
      (if a.ui.activePath.isEmpty then [] else [a.ui.activePath])
    else a.ui.selection.selected
    if targets.isEmpty then a
    else enqueueBg (refreshCaches { a with ui := reduce a.ui .clearSelection }) (.deletePaths targets)
  else a

private def currentViewportLogical (rt : Runtime.RuntimeState LiveApp) : Int × Int :=
  let sc := max 1 rt.wayland.scale120
  let (bw, bh) := rt.wayland.deviceBufferSize
  (max 360 (((bw * 120) / sc : Nat) : Int), max 240 (((bh * 120) / sc : Nat) : Int))

private def stageSplitDev (layout : ShellLayoutState) (devW sc : Nat) : Nat :=
  WebView.HybridInputSession.splitDevX devW sc layout.sidebarVisible layout.effectiveSidebarWidthPx

private def stageSizeDev (layout : ShellLayoutState) (devW devH sc : Nat) : Nat × Nat :=
  WebView.HybridInputSession.webStageSizeDev devW devH sc layout.sidebarVisible layout.effectiveSidebarWidthPx

private def cancelGesture (a : LiveApp) : LiveApp :=
  let st := a.ui
  let sp := st.sidebarScroll.onScrollStop false a.lastEventMs
  let sb := st.sidebarScrollbar.onWindowBlur
  let layout := { st.shellLayout with resizingDivider := false }
  let ui := { st with hoveredHitId := none, sidebarScroll := sp, sidebarScrollbar := sb, shellLayout := layout }
  { a with grab := none, scrollOwner := none, scrollRemainder := (0, 0), webCursorShape := 1, ui }

/-- WPE flags: SUBPX = 1, FINGER = 2, STOP = 4. Preserve fractions of a
    Wayland subpixel across samples, with symmetric rounding on direction changes. -/
private def webScroll (a : LiveApp) (dx dy : Int) (finger : Bool) : LiveApp :=
  let gain : Int := if finger then 53 else 112
  let (rx, ry) := a.scrollRemainder
  let x := dx * gain + rx
  let y := dy * gain + ry
  let next := { a with scrollOwner := some .stage, scrollRemainder := (x.tmod 32, y.tmod 32) }
  enqueueWebInput next (.scroll (Int32.ofInt (x.tdiv 32)) (Int32.ofInt (y.tdiv 32))
    (wpeMods a.modsHeld) (if finger then 3 else 1))

private def stageMove (a : LiveApp) (sc sb : Nat) (x y : Int) : LiveApp :=
  let (wx, wy) := webStagePointDev sc sb x y
  enqueueWebInput a (.pointerMove (Int32.ofInt wx) (Int32.ofInt wy) (wpeMods a.modsHeld))

private def replayHover (a : LiveApp) (sc sb : Nat) : LiveApp := Id.run do
  let some (x, y) := a.pointerSub | return a
  let st := a.ui
  if !a.windowActive || a.grab.isSome || st.kitContextMenu.isSome || st.kitPalette.isOpen ||
      st.inlineRename.isSome || st.shellLayout.nearDivider a.pointerLogX ||
      a.pointerLogX < (st.shellLayout.effectiveSidebarWidthPx : Int) then return a
  return stageMove a sc sb x y

/-- Wayland counts bytes; the native controls store Unicode scalar offsets. Never
    split a scalar if an IME supplied an incomplete byte range. -/
private def dropImeBytes (chars : List Char) (bytes : Nat) : List Char :=
  match chars with
  | [] => []
  | c :: rest => if c.utf8Size > bytes then chars else dropImeBytes rest (bytes - c.utf8Size)

private def imeDelete (text : String) (cursor before after : Nat) : String × Nat :=
  let chars := text.toList
  let left := dropImeBytes (chars.take cursor).reverse before
  (String.ofList (left.reverse ++ dropImeBytes (chars.drop cursor) after), left.length)

private def routeEvent (rt : Runtime.RuntimeState LiveApp) (a : LiveApp) (ev : Event) :
    LiveApp × Damage :=
  let vp := rt.viewportDeviceRect
  let st := a.ui
  let (vw, vh) := currentViewportLogical rt
  let sbLogW : Int := st.shellLayout.effectiveSidebarWidthPx
  let sc := max 1 rt.wayland.scale120
  let sbDevW := stageSplitDev st.shellLayout rt.wayland.deviceBufferSize.1 sc
  let modalOpen := st.inlineRename.isSome || st.kitContextMenu.isSome || st.kitPalette.isOpen

  match ev with
  | .closeRequested =>
    (a, none)

  | .time ms =>
    let (a1, now) := advanceShellClock a ms.toNat
    ({ a1 with lastEventMs := now }, none)

  | .modifiers mods =>
    ({ a with modsHeld := mods }, none)

  | .windowFocus f =>
    let aBlur := { a with shellCtrl := a.shellCtrl.onBlurOrLeave, modsHeld := 0, webImeCaret := none, committedSyms := [] }
    let a0 := if f then a else cancelGesture aBlur
    let a1 := { a0 with windowActive := f }
    (replayHover a1 sc sbDevW, some vp)

  | .resize _ _ =>
    (a, some vp)

  | .scale newScale =>
    let probe : WebView.HybridInputSession := {
      grab := if a.stageGrab then some .webStage else if a.grab.isSome then some .sidebar else none
      held := (a.grab.map (·.held.map (·.toUInt32))).getD []
      activeScale120 := a.lastStageDevSize.2.2
    }
    let (probe', hadWebGrab) := probe.onScaleChange newScale
    let a0 := if hadWebGrab then
        match a.grab with
        | some g =>
          let (px, py) := a.pointerSub.getD (0, 0)
          let (wx, wy) := webStagePointDev sc sbDevW px py
          let mods := wpeMods a.modsHeld
          let released := g.held.foldl (fun acc btn =>
            let wvBtn : UInt32 := if btn == 0x111 then 3 else if btn == 0x112 then 2 else 1
            enqueueWebInput acc (.pointerButton (Int32.ofInt wx) (Int32.ofInt wy) wvBtn false mods)) a
          { released with grab := none }
        | none => { a with grab := none }
      else if probe'.grab.isNone && a.grab.isSome then { a with grab := none }
      else a
    (a0, some vp)

  | .pointerLeave =>
    -- Wayland continues motion outside the window under its implicit grab. A real
    -- leave ends that grab (e.g. a popup took it); don't leave DOM buttons held.
    let webButtons :=
      if st.shellLayout.resizingDivider then []
      else if a.stageGrab then (a.grab.map (·.held)).getD []
      else []
    let (px, py) := a.pointerSub.getD (0, 0)
    let (wx, wy) := webStagePointDev sc sbDevW px py
    let mods := wpeMods a.modsHeld
    let released := webButtons.foldl (fun acc btn =>
      let wvBtn : UInt32 := if btn == 0x111 then 3 else if btn == 0x112 then 2 else 1
      enqueueWebInput acc (.pointerButton (Int32.ofInt wx) (Int32.ofInt wy) wvBtn false mods)) a
    let a0 := cancelGesture { released with pointerSub := none, shellCtrl := a.shellCtrl.onBlurOrLeave }
    let a1 := if a.stageGrab && a.windowActive then
        enqueueWebInput (enqueueWebInput a0 (.focus false)) (.focus true)
      else enqueueWebInput a0 (.scroll 0 0 0 5)
    (a1, some vp)

  | .pointerMove x y =>
    let lx : Int := x / (subPerPx : Int)
    let ly : Int := y / (subPerPx : Int)
    let hov := hitTest rt.hitRegions x y
    let a0 := { a with pointerSub := some (x, y) }
    if a.stageGrab then (stageMove a0 sc sbDevW x y, none)
    else if let some cm := st.kitContextMenu then
      let cm' := ContextMenu.onPointerMove cm vw vh lx ly
      (refreshCaches { a0 with ui := { st with kitContextMenu := some cm', hoveredHitId := hov } }, some vp)
    else if st.shellLayout.resizingDivider then
      let (sh', changed) := st.shellLayout.onDividerDrag lx
      (refreshCaches { a0 with ui := { st with shellLayout := sh', hoveredHitId := hov } },
       if changed then some vp else none)
    else if a.grab.isSome || modalOpen || lx < sbLogW || st.shellLayout.nearDivider lx then
      let sbBoundsSub : Rect := ⟨0, pxToSub 35, pxToSub sbLogW.toNat, pxToSub (max 1 (vh.toNat - 35))⟩
      let sb' :=
        if !modalOpen && !st.shellLayout.resizingDivider && st.shellLayout.sidebarVisible then
          st.sidebarScrollbar.onPointerMoveInBounds sbBoundsSub x y
        else st.sidebarScrollbar.onPointerLeave
      let sbChanged := sb' != st.sidebarScrollbar
      let dmg : Damage := if hov != st.hoveredHitId || sbChanged then some vp else none
      let a1 := (advanceShellClock { a0 with ui := { st with hoveredHitId := hov, sidebarScrollbar := sb' } }
        a.lastEventMs).1
      let crossed := a.pointerLogX >= sbLogW && lx < sbLogW
      (if crossed then stageMove (enqueueWebInput a1 (.scroll 0 0 0 5)) sc sbDevW x y else a1, dmg)
    else
      let sb' := st.sidebarScrollbar.onPointerLeave
      let sbChanged := sb' != st.sidebarScrollbar
      let a1 := stageMove { a0 with ui := { st with hoveredHitId := none, sidebarScrollbar := sb' } } sc sbDevW x y
      (a1, if st.hoveredHitId.isSome || sbChanged then some vp else none)

  | .pointerButton x y btn down =>
    let upRoute :=
      if down then none
      else
        let aS := syncShellFlags a
        let (sUp, tgtUp) := aS.shellCtrl.routePointerUp
        if tgtUp == .swallowed then
          -- End the Wayland grab without delivering the release to the web stage.
          let lx : Int := x / (subPerPx : Int)
          let st := aS.ui
          let modalOpen := st.inlineRename.isSome || st.kitContextMenu.isSome || st.kitPalette.isOpen
          let native := modalOpen || lx < (st.shellLayout.effectiveSidebarWidthPx : Int) ||
            st.shellLayout.nearDivider lx
          let (_, grab) := routeButton a.grab (if native then .native else .stage) btn false
          some ({ aS with shellCtrl := sUp, pointerSub := some (x, y), grab }, none)
        else none
    if let some swallowed := upRoute then swallowed else
    let lx : Int := x / (subPerPx : Int)
    let ly : Int := y / (subPerPx : Int)
    let native := modalOpen || lx < sbLogW || st.shellLayout.nearDivider lx
    let (target, grab) := routeButton a.grab (if native then .native else .stage) btn down
    let a0 := { a with pointerSub := some (x, y), grab }
    if target.isNone then (a0, none)
    else if target == some .stage then
      let (wx, wy) := webStagePointDev sc sbDevW x y
      let wvBtn : UInt32 := if btn == 0x111 then 3 else if btn == 0x112 then 2 else 1
      let a1 := { a0 with ui := { st with webFocused := true } }
      (enqueueWebInput a1 (.pointerButton (Int32.ofInt wx) (Int32.ofInt wy) wvBtn down (wpeMods a0.modsHeld)), none)
    -- 1. Open Context Menu
    else if let some cm := st.kitContextMenu then
      if down then
        let (nextMenu?, activated?) := ContextMenu.onPointerClick cm vw vh lx ly
        let marked := if nextMenu?.isNone then markOutsideOverlayDismiss a0 else a0
        let aNext := refreshCaches { marked with ui := { st with kitContextMenu := nextMenu? } }
        match activated? with
        | some it => (executeContextMenuChoice aNext it, some vp)
        | none => (aNext, some vp)
      else (a0, none)
    -- 2. Open Command Palette
    else if st.kitPalette.isOpen then
      if btn == 0x110 && down then
        match hitTest rt.hitRegions x y with
        | some hid =>
          if hid >= paletteRowHitBase && hid < paletteRowHitBase + 50 then
            let filtered := st.kitPalette.filterItems a0.cachedPalette
            match filtered[hid - paletteRowHitBase]? with
            | some it => (executePaletteChoice a0 it, some vp)
            | none => (a0, none)
          else if hid == paletteCardHitId then
            (a0, none)
          else
            (refreshCaches { markOutsideOverlayDismiss a0 with ui := reduce st .closePalette }, some vp)
        | none =>
          (refreshCaches { markOutsideOverlayDismiss a0 with ui := reduce st .closePalette }, some vp)
      else (a0, none)
    -- 3. Active Inline Rename: click outside commits!
    else if let some ir := st.inlineRename then
      if down then
        let row := a0.cachedRows.find? (·.id == ir.rowId)
        let rowHit := row.bind fun r => rt.hitRegions.find? (·.1 == r.widgetId)
        match row, rowHit with
        | some r, some (_, rect) =>
          let hit := hitTest rt.hitRegions x y
          if btn == 0x110 && (hit == some inlineRenameHitId || hit == some r.widgetId) then
            let indent := if r.kind == .nav || r.kind == .footer then 0 else r.depth * 16
            let fieldHit := rt.hitRegions.find? (·.1 == inlineRenameHitId)
            let fieldX := match fieldHit with
              | some (_, fr) => fr.x / (subPerPx : Int)
              | none => rect.x / (subPerPx : Int) + 34 + (indent : Int)
            let innerW := InlineRenameState.renameFieldInnerWSub
              (InlineRenameState.sidebarRowRenameAvailWSub st.shellLayout.effectiveSidebarWidthPx r.depth)
            let next := ir.clickAtPx (lx - fieldX) 7 innerW
            ({ a0 with ui := { st with inlineRename := some next } }, if next != ir then some vp else none)
          else (commitInlineRename a0 ir.rowId ir.text, some vp)
        | _, _ => (commitInlineRename a0 ir.rowId ir.text, some vp)
      else (a0, none)
    -- 4. Resizable 220px Divider (`±4px` grab + double-click reset)
    else if btn == 0x110 && st.shellLayout.sidebarVisible &&
            (st.shellLayout.resizingDivider || st.shellLayout.nearDivider lx) then
      let (sh', consumed) := st.shellLayout.onDividerButton lx down a0.lastEventMs
      if consumed then
        (refreshCaches { a0 with ui := { st with shellLayout := sh' } }, some vp)
      else (a0, none)
    -- 5. Pointer inside Native Frosted Sidebar (`lx < sbLogW`)
    else if lx < sbLogW then
      let (spTap, tapConsumed) :=
        if btn == 0x110 && down then st.sidebarScroll.onPointerButtonDown true
        else if btn == 0x110 && !down then st.sidebarScroll.onPointerButtonUp true
        else (st.sidebarScroll, false)
      if tapConsumed then
        ({ a0 with ui := { st with sidebarScroll := spTap } }, if down then some vp else none)
      else
      let st := { st with sidebarScroll := spTap }
      let a0 := { a0 with ui := st }
      if btn == 0x111 && down then
        -- Right-click opens native adaptive Dark/Light `ContextMenu`!
        match hitTest rt.hitRegions x y with
        | some hid =>
          let paintedCount := if a0.paintedRows.isEmpty then a0.cachedRows.size else a0.paintedRows.size
          let rowIdx? : Option Nat :=
            if hid >= rowDisclosureHitBase + sidebarRowHitBase then some (hid - (rowDisclosureHitBase + sidebarRowHitBase))
            else if hid >= rowPlusHitBase + sidebarRowHitBase then some (hid - (rowPlusHitBase + sidebarRowHitBase))
            else if hid >= sidebarRowHitBase && hid < sidebarRowHitBase + paintedCount then some (hid - sidebarRowHitBase)
            else none
          match rowIdx?.bind (paintedSidebarRow? a0) with
          | some row =>
            if row.kind == SidebarRowKind.folder || row.kind == SidebarRowKind.item then
              let s1 := reduce st (.contextSelectTreeItem row.id)
              let cm := Ui.buildScribeContextMenu s1 row.id lx ly
              (refreshCaches { a0 with ui := reduce s1 (.openContextMenu cm) }, some vp)
            else (a0, none)
          | none =>
            let cm := Ui.buildScribeContextMenu st st.activeFolder lx ly
            (refreshCaches { a0 with ui := reduce st (.openContextMenu cm) }, some vp)
        | none => (a0, none)
      else if btn == 0x110 && down then
        match hitTest rt.hitRegions x y with
        | some hid =>
          if hid == topbarToggleHitId then
            (refreshCaches { a0 with ui := reduce st .toggleSidebar }, some vp)
          else if hid == topbarBackHitId then
            (focusWebCommand a0 "window.__SCRIBE_NAV_HISTORY__ && window.__SCRIBE_NAV_HISTORY__(-1);", some vp)
          else if hid == topbarForwardHitId then
            (focusWebCommand a0 "window.__SCRIBE_NAV_HISTORY__ && window.__SCRIBE_NAV_HISTORY__(1);", some vp)
          else if hid == topbarSearchHitId then
            (refreshCaches { a0 with ui := reduce st .openPalette }, some vp)
          else if hid == topbarNewHitId then
            (focusWebCommand a0 s!"window.__SCRIBE_NEW_NOTE__ && window.__SCRIBE_NEW_NOTE__({jsStringLiteral st.activeFolder});", some vp)
          else if hid >= rowPlusHitBase + sidebarRowHitBase && hid < rowDisclosureHitBase + sidebarRowHitBase then
            let rIdx := hid - (rowPlusHitBase + sidebarRowHitBase)
            match paintedSidebarRow? a0 rIdx with
            | some row =>
              if row.id == rowIdSectionNotes then
                (refreshCaches { a0 with ui := reduce st (.startInlineNewFolder "") }, some vp)
              else if row.kind == SidebarRowKind.folder then
                let s1 := reduce st (.expandFolder row.id)
                (enqueueBg (refreshCaches { a0 with ui := s1 }) (.createNote row.id "Untitled Note"), some vp)
              else (a0, none)
            | none => (a0, none)
          else if hid >= rowDisclosureHitBase + sidebarRowHitBase then
            let rIdx := hid - (rowDisclosureHitBase + sidebarRowHitBase)
            match paintedSidebarRow? a0 rIdx with
            | some row =>
              if row.kind == SidebarRowKind.folder then
                (refreshCaches { a0 with ui := reduce st (.toggleFolder row.id) }, some vp)
              else (a0, none)
            | none => (a0, none)
          else if hid >= sidebarRowHitBase &&
              hid < sidebarRowHitBase + (if a0.paintedRows.isEmpty then a0.cachedRows.size else a0.paintedRows.size) then
            let rIdx := hid - sidebarRowHitBase
            match paintedSidebarRow? a0 rIdx with
            | some row =>
              if row.id == rowIdNewNote then
                (focusWebCommand a0 s!"window.__SCRIBE_NEW_NOTE__ && window.__SCRIBE_NEW_NOTE__({jsStringLiteral st.activeFolder});", some vp)
              else if row.id == rowIdNewRecording then
                (focusWebCommand a0 s!"window.__SCRIBE_NEW_RECORDING__ && window.__SCRIBE_NEW_RECORDING__({jsStringLiteral st.activeFolder});", some vp)
              else if row.id == rowIdPhoneLive then
                (focusWebCommand a0 "window.__SCRIBE_OPEN_PHONE_LIVE__ && window.__SCRIBE_OPEN_PHONE_LIVE__();", some vp)
              else if row.id == rowIdSectionNotes then
                (refreshCaches { a0 with ui := { st with activeFolder := "" } }, some vp)
              else if row.id == rowIdFooterSync then
                let aSync := refreshCaches { a0 with ui := { st with syncBusy := true, syncStatusText := "Syncing Hindsight…" } }
                (enqueueBg aSync .triggerSync, some vp)
              else if row.kind == SidebarRowKind.folder || row.kind == SidebarRowKind.item then
                let shift := (a0.modsHeld &&& 1) != 0
                let cmdOrCtrl := (a0.modsHeld &&& 0x0A) != 0
                let isDbl := !shift && !cmdOrCtrl && a0.lastRowClickId == row.id &&
                  a0.lastRowClickMs > 0 && a0.lastEventMs - a0.lastRowClickMs <= 360
                if isDbl then
                  let curName := match findNodeByPath st.tree row.id with
                    | some n => if n.kind == NoteNodeKind.note then (fileExtensionLower n.name).1 else n.name
                    | none => row.title
                  (refreshCaches { a0 with ui := reduce st (.startInlineRename row.id curName), lastRowClickMs := 0 }, some vp)
                else if row.kind == SidebarRowKind.folder && !shift && !cmdOrCtrl then
                  let s1 := reduce (reduce st (.toggleFolder row.id)) (.selectTreeItem row.id false false)
                  (refreshCaches { a0 with ui := s1, lastRowClickId := row.id, lastRowClickMs := a0.lastEventMs }, some vp)
                else
                  let s1 := reduce st (.selectTreeItem row.id shift cmdOrCtrl)
                  let a1 := refreshCaches { a0 with ui := s1, lastRowClickId := row.id, lastRowClickMs := a0.lastEventMs }
                  let a2 := if !shift && !cmdOrCtrl && row.kind == SidebarRowKind.item then openNodeInWeb a1 row.id else a1
                  (a2, some vp)
              else (a0, none)
            | none => (a0, none)
          else (a0, none)
        | none => (a0, none)
      else (a0, none)
    else (replayHover a0 sc sbDevW, none)

  | .activate _ =>
    (a, none)

  | .scroll x _ dx dy =>
    let lx : Int := x / (subPerPx : Int)
    let finger := rt.wayland.axisSource == 1 || rt.wayland.axisSource == 2
    -- Inline rename is a modal for the wheel only (it swallows content scroll) and still commits
    -- on an outside click, so it is not stored in `shellCtrl.modalOpen`.
    let wheelShell := { (syncShellFlags a).shellCtrl with modalOpen := st.inlineRename.isSome }
    let wheelRoute := wheelShell.routeWheel
    if wheelRoute == .overlay && st.kitPalette.isOpen then
      let filtered := st.kitPalette.filterItems a.cachedPalette
      let kp0 := st.kitPalette.onScroll filtered.size dy
      -- One wheel detent is 1 logical px; `onScroll` only steps after 42px of remainder.
      -- `onScroll` steps only after `42px` of remainder. A discrete wheel detent arrives as one
      -- logical pixel (`|dy| = subPerPx`), far under that threshold, so nudge one row. Sub-pixel
      -- fragments and touchpad samples (`finger`) stay on `kp0` so `scrollRemainder` accumulates.
      let kp :=
        if kp0.selectedIdx != st.kitPalette.selectedIdx || finger || dy == 0 || filtered.isEmpty ||
            dy.natAbs >= pxToSub 42 then kp0
        else
          let cur := min st.kitPalette.selectedIdx (filtered.size - 1)
          let nudged := if dy > 0 then min (filtered.size - 1) (cur + 1) else cur - min cur 1
          { kp0 with selectedIdx := nudged, scrollRemainder := 0 }
      if kp == st.kitPalette then (a, none)
      else ({ a with ui := { st with kitPalette := kp } },
        if kp.selectedIdx == st.kitPalette.selectedIdx then none else some vp)
    else if wheelRoute != .content || st.shellLayout.resizingDivider then (a, none)
    else if lx < sbLogW && !a.stageGrab then
      let contentRowsH := a.cachedRows.size * 32 + 24
      let viewRowsH := max 120 (vh.toNat - 75)
      let limit := contentRowsH - min contentRowsH viewRowsH
      let sp0 := { st.sidebarScroll with limitPx := limit }
      -- Nothing to scroll: drop offset and coast but keep the configured touchpad / wheel gains.
      let sp1 := if limit == 0 then sp0.resetKeepingGain else sp0.applyScrollDelta dy a.lastEventMs finger
      let sb1 := st.sidebarScrollbar.onScrollMoved (sp1.offsetSub != st.sidebarScroll.offsetSub || dy != 0) a.lastEventMs
      let a0 := if a.scrollOwner == some .stage then enqueueWebInput a (.scroll 0 0 0 5) else a
      let aStamped := (advanceShellClock
        { a0 with ui := { st with sidebarScroll := sp1, sidebarScrollbar := sb1 },
                  scrollOwner := some .native, scrollRemainder := (0, 0) } a.lastEventMs).1
      (aStamped, some vp)
    else
      let sp := st.sidebarScroll.onScrollStop false a.lastEventMs
      (webScroll { a with ui := { st with sidebarScroll := sp } } dx dy finger, none)

  | .scrollStop isFinger =>
    -- A hold is an unconditional brake, even if the pointer has crossed surfaces.
    let lift := isFinger && !modalOpen
    let sp := st.sidebarScroll.onScrollStop (lift && a.scrollOwner == some .native) a.lastEventMs
    let a0 := { a with ui := { st with sidebarScroll := sp }, scrollOwner := none, scrollRemainder := (0, 0) }
    let a1 := if !lift || a.scrollOwner == some .stage then
        enqueueWebInput a0 (.scroll 0 0 (wpeMods a.modsHeld) (if lift then 7 else 5))
      else a0
    (a1, if sp.coasting then some vp else none)

  | .scrollTo _ off =>
    let contentRowsH := a.cachedRows.size * 32 + 24
    let viewRowsH := max 120 (vh.toNat - 75)
    let limit := contentRowsH - min contentRowsH viewRowsH
    let sp1 := st.sidebarScroll.setOffsetSub (limit * subPerPx) off
    let sb1 := st.sidebarScrollbar.onScrollMoved true a.lastEventMs
    ((advanceShellClock { a with ui := { st with sidebarScroll := sp1, sidebarScrollbar := sb1 } }
      a.lastEventMs).1, some vp)

  | .text utf8 =>
    if let some ir := st.inlineRename then
      (refreshCaches { a with ui := { st with inlineRename := some (ir.insertText utf8) } }, some vp)
    else if st.kitPalette.isOpen then
      (refreshCaches { a with ui := { st with kitPalette := st.kitPalette.insertText utf8 } }, some vp)
    else if st.webFocused && a.webImeCaret.isSome && forwardTextAsImeCommit utf8 then
      -- XKB emits key + text together. Replace only the immediately paired key
      -- before the queue is flushed; sending both inserts the character twice.
      let a0 := match a.pendingWeb.reverse with
        | .sendInput (.keysym sym true _) :: rest =>
          { a with pendingWeb := rest.reverse, committedSyms := sym :: a.committedSyms.erase sym }
        | _ => a
      (enqueueWebInput a0 (.imeCommit 0 0 utf8), none)
    else (a, none)

  | .preedit utf8 cb ce =>
    if let some ir := st.inlineRename then
      (refreshCaches { a with ui := { st with inlineRename := some (ir.setPreeditWithCaret utf8 cb ce) } }, some vp)
    else if st.kitPalette.isOpen then
      (refreshCaches { a with ui := { st with kitPalette := st.kitPalette.setPreeditWithCaret utf8 cb ce } }, some vp)
    else if st.webFocused && a.webImeCaret.isSome then
      (enqueueWebInput a (.imePreedit utf8 cb ce), none)
    else (a, none)

  | .imeBatch delBefore delAfter commit pre cb ce =>
    if let some ir := st.inlineRename then
      let ir2 := ir.applyImeBatchWithCaret delBefore delAfter commit pre cb ce
      (refreshCaches { a with ui := { st with inlineRename := some ir2 } }, some vp)
    else if st.kitPalette.isOpen then
      let p2 := st.kitPalette.applyImeBatchWithCaret delBefore delAfter commit pre cb ce
      (refreshCaches { a with ui := { st with kitPalette := p2 } }, some vp)
    else if st.webFocused && a.webImeCaret.isSome then
      let a1 := if delBefore > 0 || delAfter > 0 || !commit.isEmpty then
        enqueueWebInput a (.imeCommit delBefore delAfter commit)
      else a
      let a2 := enqueueWebInput a1 (.imePreedit pre cb ce)
      (a2, none)
    else (a, none)

  | .key sym mods state =>
    let effMods := if mods != 0 then mods else nextHeldMods a.modsHeld sym state
    let a0 := { a with modsHeld := nextHeldMods effMods sym state }
    let hasPreedit :=
      !st.kitPalette.preedit.isEmpty || (st.inlineRename.any fun ir => !ir.preedit.isEmpty)
    let (sKey, tgtKey) := (syncShellFlags a0).shellCtrl.routeKey (state != .released) (sym == 0xff1b) hasPreedit
    if state == .released then
      if tgtKey != .content then
        if a0.committedSyms.contains sym then
          ({ a0 with shellCtrl := sKey, committedSyms := a0.committedSyms.erase sym }, none)
        else ({ a0 with shellCtrl := sKey }, none)
      else if a0.committedSyms.contains sym then
        ({ a0 with committedSyms := a0.committedSyms.erase sym }, none)
      else if st.webFocused && !modalOpen then
        (enqueueWebInput a0 (.keysym sym false (wpeMods effMods)), none)
      else (a0, none)
    else if tgtKey == .swallowed then
      -- Escape peels exactly one shell layer: palette, then context menu. A preedit stays on the
      -- overlay (`routeKey` returns `.overlay`), and inline rename keeps its own Esc tier.
      let ui := { st with
        kitPalette := if sKey.paletteOpen then st.kitPalette else st.kitPalette.close
        kitContextMenu := if sKey.contextMenuOpen then st.kitContextMenu else none }
      (refreshCaches { a0 with shellCtrl := sKey, ui }, some vp)
    else
      let shift := (effMods &&& 1) != 0
      let primary := ((effMods &&& 2) != 0 || (effMods &&& 8) != 0) && (effMods &&& 4) == 0
      let lower := if 0x41 <= sym && sym <= 0x5a then sym + 0x20 else sym

      -- 1. Active Inline Rename captures all keys
      if let some ir := st.inlineRename then
        match ir.onKey sym effMods with
        | .editing ir' =>
          (refreshCaches { a0 with ui := { st with inlineRename := some ir' } }, some vp)
        | .commit rid newTitle =>
          (commitInlineRename a0 rid newTitle, some vp)
        | .cancel =>
          (refreshCaches { a0 with ui := reduce st .cancelInlineRename }, some vp)
      -- 2. Open Context Menu captures navigation keys
      else if let some cm := st.kitContextMenu then
        let (nextMenu?, activated?) := ContextMenu.onKey cm sym
        let aNext := refreshCaches { a0 with ui := { st with kitContextMenu := nextMenu? } }
        match activated? with
        | some it => (executeContextMenuChoice aNext it, some vp)
        | none => (aNext, some vp)
      -- 3. Command Palette (`Cmd+Shift+F` / open palette)
      else if st.kitPalette.isOpen || (primary && shift && lower == 0x66) then
        let filtered := st.kitPalette.filterItems a0.cachedPalette
        let pageStep := paletteMaxVisibleRows (max 1 ((rt.wayland.deviceBufferSize.2 * 120) / sc))
        let (pNext, activated?, _) := st.kitPalette.onKey filtered sym effMods (state == .repeated) pageStep
        let aNext := refreshCaches { a0 with ui := { st with kitPalette := pNext } }
        match activated? with
        | some it => (executePaletteChoice aNext it, some vp)
        | none => (aNext, some vp)
      -- 4. Global native chrome shortcuts (`Cmd+B` toggle sidebar, `Cmd+T` toggle Dark/Light theme, `F2` inline rename)
      else if primary && !shift && lower == 0x62 && !st.webFocused then
        (refreshCaches { a0 with ui := reduce st .toggleSidebar }, some vp)
      else if primary && !shift && lower == 0x74 then
        (syncThemeToWeb (refreshCaches { a0 with ui := reduce st .toggleTheme }), some vp)
      else if sym == 0xffbf && !st.webFocused && !st.activePath.isEmpty then -- F2
        let curName := match findNodeByPath st.tree st.activePath with
          | some n => if n.kind == NoteNodeKind.note then (fileExtensionLower n.name).1 else n.name
          | none => st.activePath
        (refreshCaches { a0 with ui := reduce st (.startInlineRename st.activePath curName) }, some vp)
      else if sym == 0xff1b && (!st.webFocused || st.selection.count > 1 || !st.selection.cutIds.isEmpty) then
        (refreshCaches { a0 with ui := reduce st .escape }, some vp)
      else if !st.webFocused && primary && !shift && lower == 0x78 && !st.selection.selected.isEmpty then -- Cmd+X
        (refreshCaches { a0 with ui := reduce st .markSelectionCut }, some vp)
      else if !st.webFocused && (sym == 0xffff || (primary && sym == 0xff08)) && !st.selection.selected.isEmpty then
        let targets := st.selection.selected
        (enqueueBg (refreshCaches { a0 with ui := reduce st .clearSelection }) (.deletePaths targets), some vp)
      -- A native selection must not send typing, arrows or undo to the previous note.
      -- Only application shortcuts may transfer keyboard ownership to the web UI.
      else if !st.webFocused && !(primary && ([0x2f, 0x6b, 0x66, 0x6e, 0x72, 0x69] : List UInt32).contains lower) &&
          !(primary && shift && lower == 0x64) then (a0, none)
      else
        (enqueueWebInput { a0 with ui := { st with webFocused := true } } (.keysym sym true (wpeMods effMods)), none)

  | _ => (a, none)

private def ownsWebFocus (a : LiveApp) : Bool :=
  a.windowActive && a.ui.webFocused && !a.ui.kitPalette.isOpen &&
    a.ui.inlineRename.isNone && a.ui.kitContextMenu.isNone

private def releaseStageGrabToWeb (rt : Runtime.RuntimeState LiveApp) (a : LiveApp) : LiveApp :=
  match a.grab with
  | some g =>
    if g.owner != .stage then { a with grab := none }
    else
      let sc := max 1 rt.wayland.scale120
      let sbDevW := stageSplitDev a.ui.shellLayout rt.wayland.deviceBufferSize.1 sc
      let (px, py) := a.pointerSub.getD (0, 0)
      let (wx, wy) := webStagePointDev sc sbDevW px py
      let mods := wpeMods a.modsHeld
      let released := g.held.foldl (fun acc btn =>
        let wvBtn : UInt32 := if btn == 0x111 then 3 else if btn == 0x112 then 2 else 1
        enqueueWebInput acc (.pointerButton (Int32.ofInt wx) (Int32.ofInt wy) wvBtn false mods)) a
      { released with grab := none }
  | none => a

/-- Keep the WPE view and keyboard routing in sync. Focus must precede the
    click or shortcut that transfers ownership, even in a batched event pump.
    When a native modal opens mid-drag (`Ctrl+Shift+F`, `ContextMenu`, `InlineRename`),
    revoke any active WPE stage grab with a synthesized button-up before blurring WPE. -/
private def handleEvent (rt : Runtime.RuntimeState LiveApp) (a : LiveApp) (ev : Event) :
    LiveApp × Damage :=
  let (next0, dmg) := routeEvent rt a ev
  let nextModal := next0.ui.inlineRename.isSome || next0.ui.kitContextMenu.isSome || next0.ui.kitPalette.isOpen
  let next := if nextModal && next0.stageGrab then releaseStageGrabToWeb rt next0 else next0
  if ownsWebFocus a == ownsWebFocus next then (next, dmg)
  else if ownsWebFocus next then
    let cmds := a.pendingWeb ++ [.sendInput (.focus true)] ++ next.pendingWeb.drop a.pendingWeb.length
    ({ next with pendingWeb := cmds }, dmg)
  else (enqueueWebInput next (.focus false), dmg)

private def handleWebMessage (a0 : LiveApp) (raw : String) : LiveApp × Bool :=
  match LeanUI.Json.parse raw with
  | .error _ => (a0, false)
  | .ok j =>
    let cmd := (extractJsonStringField j "command").getD ""
    if cmd == "__leanui_cursor" then
      let name := (extractJsonStringField j "args").getD "default"
      ({ a0 with webCursorShape := cssCursorToWaylandShape name }, false)
    else if cmd == "__leanui_ime" then
      match j.getObjVal? "args" with
      | .ok args =>
        let foc := (extractJsonIntField args "focus").getD 0
        let sess := (extractJsonIntField args "session").getD 0
        let cx := (extractJsonIntField args "x").getD 0
        let cy := (extractJsonIntField args "y").getD 0
        let cw := max 1 ((extractJsonIntField args "w").getD 2)
        let ch := max 1 ((extractJsonIntField args "h").getD 18)
        let caretOpt := if foc != 0 then some ⟨cx, cy, cw, ch⟩ else none
        ({ a0 with webImeCaret := caretOpt, webImeSession := sess.toNat }, false)
      | .error _ => (a0, false)
    else if cmd == "vault_changed" then
      let path := (extractJsonStringField j "reveal").getD ""
      let parents := (path.splitOn "/").dropLast
      let (_, ui) := parents.foldl (fun (baseDir, st) name =>
        let folder := if baseDir == "" then name else baseDir ++ "/" ++ name
        (folder, reduce st (.expandFolder folder))) ("", a0.ui)
      (enqueueBg (refreshCaches { a0 with ui }) .reloadVault, true)
    else if cmd == "writing_focus" then
      let enter := (extractJsonBoolField j "enabled").getD false
      let visible := a0.ui.shellLayout.sidebarVisible
      let saved := a0.focusSidebar.getD visible
      let ui := if visible == (!enter && saved) then a0.ui else reduce a0.ui .toggleSidebar
      (refreshCaches { a0 with ui, focusSidebar := if enter then some saved else none }, true)
    else if cmd == "toggle_sidebar" then
      (refreshCaches { a0 with ui := reduce a0.ui .toggleSidebar }, true)
    else if cmd == "scribe_state" then
      let p := (extractJsonStringField j "path").getD a0.ui.activePath
      let cb := (extractJsonBoolField j "canBack").getD a0.ui.canBack
      let cf := (extractJsonBoolField j "canForward").getD a0.ui.canForward
      let recNow := (extractJsonBoolField j "recording").getD a0.ui.recordingActive
      let phConn := (extractJsonBoolField j "phoneConnected").getD a0.ui.phoneConnected
      let changed := p != a0.ui.activePath || cb != a0.ui.canBack || cf != a0.ui.canForward ||
                     recNow != a0.ui.recordingActive || phConn != a0.ui.phoneConnected
      if !changed then (a0, false)
      else
        let nextSel :=
          if !p.isEmpty && a0.ui.selection.count <= 1 then a0.ui.selection.plainClick p
          else a0.ui.selection
        let nextUi := { a0.ui with
          activePath := p
          selection := nextSel
          canBack := cb
          canForward := cf
          recordingActive := recNow
          phoneConnected := phConn }
        (refreshCaches { a0 with ui := nextUi }, true)
    else if cmd == "__leanui_loaded" then
      (syncThemeToWeb a0, true)
    else
      (a0, false)

-- =============================================================================
-- 4. Self-Test (`--self-test`) & Real Headless WPE + Vulkan Golden (`--headless-golden`)
-- =============================================================================

def runSelfTest : IO UInt32 := do
  -- 1. Verify Editorial `LeanUI.Kit.Theme` tokens (`#131110` / `#FBFAF6`, `78%` `0xC7` / `86%` `0xDB` frosted sidebar)
  let darkT := kitTheme .dark true
  let lightT := kitTheme .light true
  if darkT.palette.canvas != 0x131110FF || darkT.palette.sidebar != 0x121313C7 then
    IO.eprintln "FAIL: Scribe Dark Editorial palette token mismatch"
    return 1
  if lightT.palette.canvas != 0xFBFAF6FF || lightT.palette.sidebar != 0xF6F6F4DB then
    IO.eprintln "FAIL: Scribe Light Editorial palette token mismatch"
    return 1
  if canonicalFonts.uiSans != "IBM Plex Sans" || canonicalFonts.editorialSerif != "Michelangelus" ||
     canonicalFonts.metricsMono != "Lilex" then
    IO.eprintln "FAIL: Scribe canonical 3-font triad mismatch"
    return 1

  -- 2. Verify curved tree rail annotation, Shift-click range selection, Cut dimming, InlineRename & Escape hierarchy!
  let st0 : ScribeState := {
    theme := .dark
    tree := Ui.curatedDemoTree
    expandedFolders := ["Research", "Voice Memos", "Journal"]
    activePath := "Research/variational-inference.md"
    selection := ({} : SelectionState String).plainClick "Research/variational-inference.md"
  }
  let rows := buildSidebarRows st0
  if rows.size < 10 || !rows.any (fun r => !r.ancestorRails.isEmpty || r.isLastSibling) then
    IO.eprintln "FAIL: SidebarTree curved rail annotation missing on nested ~/Notes tree"
    return 1
  let stShift := reduce st0 (.selectTreeItem "Research/formal-selection-spec.md" true false)
  if stShift.selection.count != 3 ||
     !stShift.selection.isSelected "Research/leanui-architecture.md" then
    IO.eprintln s!"FAIL: Shift-click range selection expected 3 notes, got {stShift.selection.count}"
    return 1
  let stCut := reduce stShift .markSelectionCut
  if !stCut.selection.isCut "Research/leanui-architecture.md" then
    IO.eprintln "FAIL: Cut dimming flag not set on selected notes"
    return 1
  let stRen := reduce stCut (.startInlineRename "Research/leanui-architecture.md" "leanui-architecture")
  let rename := refreshCaches { ui := stRen }
  let some renameRow := rename.cachedRows.find? (·.id == "Research/leanui-architecture.md") | return 1
  let renameRt : Runtime.RuntimeState LiveApp :=
    { app := rename, hitRegions := [
        (renameRow.widgetId, ⟨0, 0, pxToSub 220, pxToSub 30⟩),
        (inlineRenameHitId, ⟨pxToSub (34 + renameRow.depth * 16), 0, pxToSub 160, pxToSub 30⟩)] }
  let clickX := pxToSub (34 + renameRow.depth * 16 + 6 + 10)
  let clicked := (routeEvent renameRt rename (.pointerButton clickX (pxToSub 15) 0x110 true)).1
  unless clicked.ui.inlineRename.any (fun ir => ir.cursor == 2 && !ir.selectAll) && clicked.pendingBg.isEmpty do
    IO.eprintln "FAIL: click inside rename row did not place caret without committing"
    return 1
  let outside := (routeEvent renameRt rename (.pointerButton (pxToSub 250) (pxToSub 15) 0x110 true)).1
  let paletteApp := refreshCaches { ui := reduce st0 .openPalette }
  let wheelRt := { renameRt with wayland.axisSource := 0 }
  let scrolled := (routeEvent wheelRt paletteApp (.scroll 0 0 0 64)).1
  unless outside.ui.inlineRename.isNone && scrolled.ui.kitPalette.selectedIdx == 1 && scrolled.pendingWeb.isEmpty do
    IO.eprintln "FAIL: rename outside click or palette wheel routing"
    return 1
  let stEsc1 := reduce stRen .escape
  if stEsc1.inlineRename.isSome || stEsc1.selection.cutIds.isEmpty then
    IO.eprintln "FAIL: First Escape should cancel InlineRename while preserving selection"
    return 1
  let stEsc2 := reduce stEsc1 .escape
  if !stEsc2.selection.cutIds.isEmpty || stEsc2.selection.count > 1 then
    IO.eprintln "FAIL: Second Escape should clear Cut dimming and collapse multi-selection"
    return 1

  -- 3. Verify WPE markdown-editor input encoding (`ORB_WV_MOD_*` bits, device-px pointer, no doubled ASCII)
  if wpeMods 2 != 1 || wpeMods 1 != 2 || wpeMods 3 != 3 || wpeMods 0x0C != 0x0C then
    IO.eprintln "FAIL: LeanUI→WPE modifier translation (Ctrl+C/V/X/A/Z, Shift+Arrow selection)"
    return 1
  -- 1.6x (scale120=192), 220px sidebar → 352 device px; pointer at logical (400, 100)
  if webStagePointDev 192 352 (400 * 64) (100 * 64) != (288, 160) then
    IO.eprintln s!"FAIL: WPE stage pointer must be device px, got {webStagePointDev 192 352 (400 * 64) (100 * 64)}"
    return 1
  if forwardTextAsImeCommit "a" || !forwardTextAsImeCommit "é" then
    IO.eprintln "FAIL: ASCII text must not be re-sent as imeCommit (doubled characters)"
    return 1

  -- Replay the reducer, including motion over the native divider and an orphaned release.
  let input := fun (app : LiveApp) ev => (handleEvent { app } app ev).1
  let down := input { ui := { webFocused := true } } (.pointerButton (500*64) 640 0x110 true)
  let drag := input down (.pointerMove 64 640)
  let up := input drag (.pointerButton 64 640 0x110 false)
  let lost := input drag (.windowFocus false)
  let orphan := input lost (.pointerButton (500*64) 640 0x110 false)
  unless drag.stageGrab && up.grab.isNone && lost.grab.isNone &&
      orphan.pendingWeb.length == lost.pendingWeb.length &&
      (match up.pendingWeb with
       | [.sendInput (.pointerButton _ _ 1 true _), .sendInput (.pointerMove (-219) 10 _),
          .sendInput (.pointerButton (-219) 10 1 false _)] => true
       | _ => false) do
    IO.eprintln "FAIL: stage drag across sidebar or stale release after focus loss"
    return 1
  let divider := input {} (.pointerButton (220*64) 640 0x110 true)
  let resized := input (input divider (.pointerMove (300*64) 640)) (.pointerButton (300*64) 640 0x110 false)
  unless divider.ui.shellLayout.resizingDivider && !resized.ui.shellLayout.resizingDivider &&
      resized.pendingWeb.isEmpty && resized.grab.isNone do
    IO.eprintln "FAIL: native divider drag leaked into WebKit"
    return 1
  for sc in [120, 150, 180, 192, 210, 240] do
    let sb := 221 * sc / 120
    for x in [221*64, 340*64+1, 702*64+31, 1300*64+63] do
      let (wx, wy) := webStagePointDev sc sb x x
      let residual := x * (sc : Int) - (wx + sb) * 7680
      unless wx + sb == wy && residual.natAbs <= 3840 do
        IO.eprintln s!"FAIL: stage transform at scale120={sc}, x={x}"
        return 1

  let editing : LiveApp := { ui := { webFocused := true }, webImeCaret := some ⟨7, 9, 2, 20⟩ }
  let accent := input (input (input editing (.key 0xe9 0 .pressed)) (.text "é")) (.key 0xe9 0 .released)
  let ascii := input (input editing (.key 97 0 .pressed)) (.text "a")
  let composed := input editing (.imeBatch 0 0 "'" "" 0 0)
  unless (match accent.pendingWeb, ascii.pendingWeb, composed.pendingWeb with
    | [.sendInput (.imeCommit 0 0 "é")], [.sendInput (.keysym 97 true _)],
      [.sendInput (.imeCommit 0 0 "'") , .sendInput (.imePreedit "" 0 0)] => true
    | _, _, _ => false) do
    IO.eprintln "FAIL: duplicate layout keysym or missing composed ASCII"
    return 1
  let palette := input editing (.key 0x66 9 .pressed)
  let dismissed := input palette (.key 0xff1b 0 .pressed)
  unless (match dismissed.pendingWeb with
    | [.sendInput (.focus false), .sendInput (.focus true)] => true
    | _ => false) do
    IO.eprintln "FAIL: palette did not return WPE focus"
    return 1
  let sidebar := refreshCaches { editing with ui := { st0 with webFocused := true } }
  let clickHit := fun hid => (handleEvent { app := sidebar, hitRegions := [(hid, ⟨0, 0, 6400, 6400⟩)] }
    sidebar (.pointerButton 640 640 0x110 true)).1
  let some row := rows.find? (·.id == st0.activePath) | return 1
  let selected := clickHit row.widgetId
  let some folder := rows.find? (·.id == "Research") | return 1
  let collapsed := clickHit (rowDisclosureHitBase + folder.widgetId)
  unless !selected.ui.webFocused && (input selected (.key 97 0 .pressed)).pendingWeb.length == selected.pendingWeb.length &&
      (input selected (.key 0xffbf 0 .pressed)).ui.inlineRename.isSome &&
      (input selected (.key 0xffff 0 .pressed)).pendingBg.length == 1 &&
      (input selected (.key 0x78 2 .pressed)).ui.selection.isCut row.id &&
      !collapsed.ui.expandedFolders.contains folder.id do
    IO.eprintln "FAIL: sidebar disclosure or selected note keyboard ownership"
    return 1
  let native := input {} (.key 97 0 .pressed)
  let shortcut := input {} (.key 0x6b 8 .pressed)
  unless native.pendingWeb.isEmpty && !native.ui.webFocused && shortcut.ui.webFocused &&
      imeDelete "aé東京" 2 2 3 == ("a京", 1) && imeDelete "é" 1 1 0 == ("é", 1) do
    IO.eprintln "FAIL: sidebar keyboard isolation or byte-counted IME replacement"
    return 1
  let tiny := input {} (.scroll (500*64) 640 1 (-1))
  let endFlick := input (input tiny (.scroll (500*64) 640 1 (-1))) (.scrollStop true)
  let brake := input endFlick (.scrollStop false)
  let wheel := (handleEvent { app := {}, wayland := { axisSource := 0 } } {} (.scroll (500*64) 640 0 64)).1
  unless (match brake.pendingWeb, wheel.pendingWeb with
    | [.sendInput (.scroll 1 (-1) _ 3), .sendInput (.scroll 2 (-2) _ 3),
       .sendInput (.scroll 0 0 _ 7), .sendInput (.scroll 0 0 _ 5)],
      [.sendInput (.scroll 0 224 _ 1)] => true
    | _, _ => false) do
    IO.eprintln "FAIL: lost fractional scroll, wheel source, lift or hold brake"
    return 1

  -- Wave 6B: intra-batch collapse + stale painted row click & mid-drag modal open grab revoke
  let some childRow := rows.find? (·.id == "Research/variational-inference.md") | return 1
  let staleAfterCollapse := (handleEvent
    { app := collapsed, hitRegions := [(childRow.widgetId, ⟨0, 0, 6400, 6400⟩)] }
    collapsed (.pointerButton 640 640 0x110 true)).1
  let midDragModal := input drag (.key 0x66 3 .pressed)
  let moveOverModal := input midDragModal (.pointerMove (500*64) 640)
  unless staleAfterCollapse.pendingWeb.length == collapsed.pendingWeb.length &&
      midDragModal.ui.kitPalette.isOpen && midDragModal.grab.isNone &&
      moveOverModal.pendingWeb.length == midDragModal.pendingWeb.length do
    IO.eprintln "FAIL: intra-batch stale painted row click or mid-drag modal stage grab leaked"
    return 1

  -- 4. Verify `LeanUI.WebView` IPC / fallback contract
  WebView.selfTest

  IO.println s!"scribe-shell self-test ok (rows={rows.size}, editorialDark=#131110, editorialLight=#FBFAF6, lightSidebar=0xF6F6F4DB)"
  return 0

private def seedGoldenVault (notesDir : System.FilePath) : IO Unit := do
  IO.FS.createDirAll (notesDir / "Research")
  IO.FS.createDirAll (notesDir / "Voice Memos")
  IO.FS.createDirAll (notesDir / "Journal")

  let elboMd := String.intercalate "\n" [
    "---",
    "title: \"Variational Free Energy & ELBO\"",
    "---",
    "",
    "# Variational Free Energy & ELBO",
    "",
    "In amortized variational inference, we approximate an intractable posterior $p_\\theta(z \\mid x)$ with a tractable recognition family $q_\\phi(z \\mid x)$ by maximizing the **Evidence Lower Bound**:",
    "",
    "$$\\mathcal{L}(\\theta, \\phi; x) = \\mathbb{E}_{q_\\phi(z \\mid x)}\\!\\left[\\log p_\\theta(x, z) - \\log q_\\phi(z \\mid x)\\right] = \\log p_\\theta(x) - D_{\\mathrm{KL}}\\!\\left(q_\\phi(z \\mid x) \\,\\|\\, p_\\theta(z \\mid x)\\right)$$",
    "",
    "## Key Properties",
    "",
    "- **Tightness**: Equality holds if and only if $q_\\phi(z \\mid x) = p_\\theta(z \\mid x)$ almost everywhere.",
    "- **Reparameterization**: For $z = g_\\phi(\\epsilon, x)$ with $\\epsilon \\sim \\mathcal{N}(0, I)$, pathwise gradients exhibit low variance across high-dimensional latent spaces.",
    "- **Sovereign Sync**: Indexed locally in SQLite FTS5 and replicated incrementally to `memory.thomas.md`.",
    ""
  ]
  IO.FS.writeFile (notesDir / "Research" / "variational-inference.md") elboMd

  IO.FS.writeFile (notesDir / "Research" / "leanui-architecture.md")
    "# LeanUI v2 + WPE Zero-Copy DMA-BUF\n\nUnified frosted Vulkan sidebar chrome paired with WPE WebKit 2.54.3.\n"

  IO.FS.writeFile (notesDir / "Research" / "formal-selection-spec.md")
    "# SelectionSpec Contiguity Proofs\n\nZero-sorry Lean 4 proofs for Shift-click range & Cmd-click multi-selection.\n"

  let walkMd := String.intercalate "\n" [
    "---",
    "title: \"Morning Architecture Walk\"",
    "recorded_at: 2026-12-08_08-30-00",
    "duration_secs: 134.0",
    "---",
    "",
    "# Morning Architecture Walk",
    "",
    "**Thomas**: Let's unify Orb, Scribe, Folio Photos, and Fuji Bridge on top of `LeanUI.Kit` so every sidebar, font, context menu, and Shift-click multi-selection behaves identically in Dark and Light modes.",
    ""
  ]
  IO.FS.writeFile (notesDir / "Voice Memos" / "morning-architecture-walk.md") walkMd

  let kyotoMd := String.intercalate "\n" [
    "---",
    "title: \"Kyoto Rain & Film Recipes\"",
    "recorded_at: 2026-12-07_21-15-00",
    "duration_secs: 88.0",
    "---",
    "",
    "# Kyoto Rain & Film Recipes",
    "",
    "**Thomas**: Classic Neg at ISO 1600 with +2 Color in Gion.",
    ""
  ]
  IO.FS.writeFile (notesDir / "Voice Memos" / "kyoto-field-notes.md") kyotoMd

  IO.FS.writeFile (notesDir / "Journal" / "2026-12-08.md")
    "# December 8, 2026\n\nCrisp winter morning; migrating Scribe off GTK3 onto pure LeanUI.Kit + WPE.\n"

  IO.FS.writeFile (notesDir / "reading-list.md")
    "# Winter Reading & Papers\n\n- Dependent type theory & formal UI verification\n- Subpixel HarfBuzz glyph positioning\n"

/-- Render a deterministic headless golden PNG combining the native Vulkan `LeanUI.Kit` frosted
sidebar + modals with a REAL `leanui-webview-host` WPE WebKit 2.54.3 editorial canvas frame! -/
private def runHeadlessGolden (args : List String) (rcfg : Runtime.RuntimeConfig)
    (mode : ThemeMode) (outPath : System.FilePath) : IO UInt32 := do
  let logW := rcfg.width
  let logH := rcfg.height
  let sc := max 1 rcfg.scale120
  let devW := (logW * sc) / 120
  let devH := (logH * sc) / 120
  -- The golden renders on the CPU, so the live decision (`zeroCopyFits`) is false here; `--zero-copy`
  -- forces WebKit's DMA-BUF through the offscreen instanced pipeline as an import regression test.
  let zeroCopy := args.contains "--zero-copy"

  let mut st : ScribeState := {
    theme := mode
    tree := Ui.curatedDemoTree
    expandedFolders := ["Research", "Voice Memos", "Journal"]
    activePath := "Research/variational-inference.md"
    activeFolder := "Research"
    selection := ({} : SelectionState String).plainClick "Research/variational-inference.md"
    canBack := true
    canForward := false
    recordingActive := args.contains "--recording"
    recordingElapsed := if args.contains "--recording" then "00:42" else ""
    syncStatusText := "Hindsight · 7 synced"
  }

  if args.contains "--multi-select" || args.contains "--context-menu" then
    st := reduce st (.selectTreeItem "Research/formal-selection-spec.md" true false)
  if args.contains "--inline-rename" then
    st := reduce st (.startInlineRename "Research/leanui-architecture.md" "LeanUI v2 + WPE Hybrid")
  if args.contains "--context-menu" then
    let cm0 := Ui.buildScribeContextMenu st "Research/formal-selection-spec.md" 152 198
    st := { st with kitContextMenu := some { cm0 with hovered := some 5, subOpen := some 5, subHovered := some 2, inSub := true } }
  if args.contains "--palette" then
    st := reduce st .openPalette
    st := { st with kitPalette := { st.kitPalette with query := "Research", selectedIdx := 0 } }

  let (stageDevW, _) := stageSizeDev st.shellLayout devW devH sc

  -- Spawn ephemeral `scribe-locald` + headless `leanui-webview-host` to capture a REAL WPE frame!
  let nonce ← IO.monoNanosNow
  let tmpBase : System.FilePath := s!"/tmp/scribe-golden-{nonce % 1000000}"
  let tmpNotes := tmpBase / "notes"
  let tmpState := tmpBase / "state"
  seedGoldenVault tmpNotes
  IO.FS.createDirAll tmpState

  let port : Nat := 48100 + (nonce % 700)
  let uiDist := (← IO.getEnv "SCRIBE_UI_DIST").getD "/home/thomas/work/scribe/desktop/ui/dist"
  let localdBin := (← IO.getEnv "SCRIBE_LOCALD_BIN").getD "scribe-locald"
  let tStr := if mode.isDark then "dark" else "light"
  let initJs :=
    s!"window.__SCRIBE_NATIVE_SHELL__=true;window.__SCRIBE_INITIAL_THEME__=\"{tStr}\";" ++
    s!"document.addEventListener('DOMContentLoaded',()=>\{document.documentElement.dataset.nativeShell='true';document.documentElement.dataset.theme='{tStr}';});"

  let mut webImg : Option RasterImage := none
  -- A `--zero-copy` frame is imported by the offscreen GPU pipeline, so it must be rendered while
  -- the web view is still alive: its DMA-BUF fds belong to the host connection and die with it.
  let fonts ← KitFontBank.openDefault
  let renderGolden (s : ScribeState) (img : Option RasterImage) : IO Unit := do
    let rows := buildSidebarRows s
    let palItems := Ui.buildScribePaletteItems s
    let spec := Ui.buildFrameSpec s rows palItems img devW devH sc 10
    let imgs : ImageStore := match img with | some ri => #[ri] | none => #[]
    renderShellGoldenToPng fonts logW logH sc spec outPath (images := imgs)
    let importFailure ← LeanUI.Vk.takeDmabufImportFailure
    IO.println (s!"wrote golden {outPath} ({logW}x{logH}, theme={reprStr mode}, wpeFrame={img.isSome}, " ++
      s!"zeroCopy={zeroCopy}, importFailure={importFailure.getD "none"})")
  let daemonProc? ← try
    let p ← IO.Process.spawn {
      cmd := localdBin
      env := #[
        ("SCRIBE_PORT", some (toString port)),
        ("SCRIBE_DEFAULT_NOTES_DIR", some tmpNotes.toString),
        ("XDG_STATE_HOME", some tmpState.toString),
        ("SCRIBE_UI_DIST", some uiDist),
        ("SCRIBE_SYNC_INTERVAL_SECS", some "0")
      ]
      stdout := .null
      stderr := .null
    }
    pure (some p)
  catch _ =>
    pure none

  -- Wait up to 3.5s for `/api/health`
  if daemonProc?.isSome then
    for _ in [:35] do
      let (ok, _) ← curlJson "GET" s!"http://127.0.0.1:{port}/api/health"
      if ok then break
      IO.sleep 100

    -- Spawn `leanui-webview-host` via a tiny env-setting wrapper or current process env:
    -- Since `lean_ui_wvh_spawn` inherits `environ`, set `LEANUI_WEBVIEW_INIT_JS` via FFI/putenv?
    -- Even cleaner: we also call `WebView.evalJS` immediately on load AND `App.tsx` checks `?native=1&theme=light|dark` or `__SCRIBE_SET_THEME__`!
    let wv ← WebView.create stageDevW.toUInt32 devH.toUInt32 sc.toUInt32 zeroCopy
    try
      if (← WebView.backendInfo) != .software then
        WebView.loadURL wv s!"http://127.0.0.1:{port}/?native=1&theme={tStr}&open=Research/variational-inference.md"
        let mut sawLoaded := false
        for step in [:60] do
          let msgs ← WebView.pollMessages wv
          if msgs.any (fun m => (m.splitOn "__leanui_loaded").length > 1) then
            sawLoaded := true
          if sawLoaded then
            discard <| (WebView.evalJS wv (initJs ++
              s!"document.documentElement.dataset.nativeShell='true';" ++
              s!"window.__SCRIBE_SET_THEME__ && window.__SCRIBE_SET_THEME__('{tStr}');" ++
              s!"window.__SCRIBE_OPEN_PATH__ && window.__SCRIBE_OPEN_PATH__('Research/variational-inference.md','note');")).toBaseIO
            break
          if step > 0 then IO.sleep 80
        -- Pump frames across 1.2s so SolidJS + KaTeX + CSS variables settle into a crisp final buffer.
        -- A DMA-BUF frame stays the host's until it is released, and the host renders no more once
        -- ORB_WV_MAX_HELD are out, so hand the previous one back as soon as a newer one arrives.
        let mut heldId : Option UInt32 := none
        for _ in [:24] do
          IO.sleep 50
          discard <| WebView.pollMessages wv
          match (← WebView.acquireFrame wv) with
          | .none => pure ()
          | f =>
            if let some old := heldId then WebView.releaseFrame wv old
            heldId := match f with | .dmabuf id .. => some id | _ => none
            if let some ri := f.toRasterImage 1 then
              webImg := some ri
      renderGolden st webImg
    finally
      WebView.destroy wv

  if !daemonProc?.isSome then
    renderGolden st none
  fonts.close

  if let some proc := daemonProc? then
    discard <| (IO.Process.output { cmd := "kill", args := #[toString proc.pid] }).toBaseIO
  discard <| (IO.Process.output { cmd := "rm", args := #["-rf", tmpBase.toString] }).toBaseIO
  return 0

-- =============================================================================
-- 5. Main Entry Point
-- =============================================================================

def main (args : List String) : IO UInt32 := do
  if args.contains "--self-test" then
    return ← runSelfTest

  let baseCfg := Runtime.parseRuntimeArgs args
  let explicitTheme := args.contains "--light" || args.contains "--dark"
  let mode : ThemeMode ←
    if args.contains "--light" then pure .light
    else if args.contains "--dark" then pure .dark
    else detectSystemThemeMode .dark

  -- Keep auto: LeanUI tries instanced Vulkan + DMA-BUF, then CPU presentation.
  -- Forcing .present here rasterizes the entire web image on the CPU.
  let rcfg : Runtime.RuntimeConfig := {
    baseCfg with
    title := "Scribe"
    fontPattern := canonicalFonts.sansFontconfig
  }

  if let some outPath := rcfg.headlessGolden then
    return ← runHeadlessGolden args rcfg mode outPath

  -- Resolve `~/Notes` & `scribe-locald` URL
  let homeDir := (← IO.getEnv "HOME").getD "/tmp"
  let notesDir : System.FilePath := (← IO.getEnv "SCRIBE_DEFAULT_NOTES_DIR").getD (homeDir ++ "/Notes")
  let port : Nat := ((← IO.getEnv "SCRIBE_PORT").bind (·.toNat?)).getD 47921
  let tInitStr := if mode.isDark then "dark" else "light"
  let baseUiUrl := (← IO.getEnv "SCRIBE_UI_URL").getD s!"http://127.0.0.1:{port}/"
  let sep := if (baseUiUrl.splitOn "?").length > 1 then "&" else "?"
  let uiUrl := s!"{baseUiUrl}{sep}native=1&theme={tInitStr}"

  let initTree ← scanNotesDirectory notesDir
  let topFolders := (initTree.filter (·.kind == NoteNodeKind.folder)).take 4 |>.map (·.relPath)
  let firstLeaf := (collectAllLeaves initTree).head?.map (·.relPath) |>.getD ""
  let initUi : ScribeState := {
    webFocused := true
    theme := mode
    notesRootLabel := notesDir.toString
    tree := initTree
    expandedFolders := topFolders
    activePath := firstLeaf
    activeFolder := parentRelFolder firstLeaf
    selection := if firstLeaf.isEmpty then {} else ({} : SelectionState String).plainClick firstLeaf
  }

  let wl ← Wayland.openWindow "Scribe" "scribe" rcfg.width rcfg.height rcfg.scale120
  let (bw0, bh0) := wl.deviceBufferSize
  let (stageDev0, _) := stageSizeDev initUi.shellLayout bw0 bh0 wl.scale120

  let placeholder := refreshCaches { ui := initUi }
  -- The backend is only known once the runtime exists, so zero copy is decided from what the GPU
  -- session can actually import (`zeroCopyFits`) rather than from the requested mode.
  let rt0 ← Runtime.initRuntimeOn rcfg wl placeholder
  let wantZeroCopy := zeroCopyFits wl.hasLinuxDmabuf rt0.vulkan
  IO.eprintln s!"scribe: backend={repr rt0.vulkan.backend} zeroCopy={wantZeroCopy} fallback={rt0.vulkan.fallbackReason.getD "none"}"
  -- Cache only the native primitives, not textures, descriptors or the glyph atlas.
  -- Any native damage (including hover, resize, theme and overlays) rebuilds them.
  let chrome ← IO.mkRef (none : Option (Scene × Nat × Nat × Nat × Nat × Nat))

  let wvTask ← IO.asTask (prio := .dedicated) do
    WebView.create stageDev0.toUInt32 (max 1 bh0).toUInt32 wl.scale120.toUInt32 wantZeroCopy

  let fonts ← KitFontBank.openDefault
  let wv ← IO.ofExcept wvTask.get

  try
    WebView.loadURL wv uiUrl
    let wvFd ← WebView.fd wv
    let qRef ← IO.mkRef (#[] : Array BgUpdate)

    let rt ← Runtime.withProducerWake fun wakeFd notify => do
      -- Background theme & recording status watcher (never blocks render loop!)
      let _ ← IO.asTask do
        let mut lastMode := mode
        while true do
          IO.sleep 1500
          if !explicitTheme then
            let curMode ← detectSystemThemeMode lastMode
            if curMode != lastMode then
              lastMode := curMode
              pushUpdate qRef notify (.systemTheme curMode)
          let (okRec, recJson) ← curlJson "GET" s!"http://127.0.0.1:{port}/api/record/status"
          if okRec then
            if let .ok j := LeanUI.Json.parse recJson then
              let recAct := (extractJsonBoolField j "recording").getD false
              let elap := match extractJsonIntField j "elapsed_secs" with
                | some s => if s > 0 then formatDurationSecs (toString s) else ""
                | none => ""
              pushUpdate qRef notify (.recordingStatus recAct elap false false)

      let startApp := syncThemeToWeb { placeholder with
        wv := wv
        zeroCopyOn := wantZeroCopy
        paintedRows := placeholder.cachedRows
        lastStageDevSize := (stageDev0, max 1 bh0, wl.scale120) }
      let paintedRowsRef ← IO.mkRef startApp.cachedRows

      Runtime.runWindow { rt0 with app := startApp }
        handleEvent
        (fun rt => do
          let sc := max 1 rt.wayland.scale120
          let (bw, bh) := rt.wayland.deviceBufferSize
          let sb := rt.app.ui.shellLayout.effectiveSidebarWidthDev sc
          let stage : Rect := ⟨sb, 0, bw - sb, bh⟩
          if !rt.forceFullRepaint && sb > 0 && rt.damage == some stage then
            if let some img := rt.app.webImage then
              if let some (base, w, h, scale, iw, ih) ← chrome.get then
                if bw == w && bh == h && sc == scale && iw == img.width && ih == img.height then
                  if let some (.image 0 src dst radius _) := base.back? then
                    if dst.x == stage.x then
                      let scene := base.pop.push (.image 0 src dst radius img.generation)
                      return ((rt.atlas, 0, scene, rt.hitRegions, rt.focusableOrder), rt.scrollRegions)
          let sidebarDragActive := rt.activeScrollbarDrag.any (·.regionId == sidebarScrollId)
          let spec := Ui.buildFrameSpec rt.app.ui rt.app.cachedRows rt.app.cachedPalette
                        rt.app.webImage bw bh sc rt.app.spinnerPhase sidebarDragActive
          let (view, sbScrollRegions) ← composeAppShellSceneWithScroll (toTreeShaper fonts) rt.atlas bw bh sc spec
          paintedRowsRef.set rt.app.cachedRows
          chrome.set (if spec.contextMenu.isSome || spec.palette.isOpen then none else
            rt.app.webImage.map fun img => (view.2.2.1, bw, bh, sc, img.width, img.height))
          return (view, toScrollRegions sbScrollRegions))
        (pollFrame := fun rt => do
          let mut app := { rt.app with paintedRows := (← paintedRowsRef.get) }
          let mut dirty := false
          -- A new web frame only repaints the stage: the sidebar stays as it was.
          let mut webDirty := false
          let rawNow ← IO.monoMsNow
          let stepped := advanceShellClock app rawNow
          app := stepped.1
          let nowMs := stepped.2

          -- Hit regions reflect the last presented layout, including scroll and resize.
          -- Anchor native IME candidates to the actual field, not a fixed window point.
          let fieldId := if app.ui.kitPalette.isOpen then some paletteCardHitId else
            app.ui.inlineRename.bind fun ir => (app.cachedRows.find? (·.id == ir.rowId)).map (·.widgetId)
          let field := fieldId.bind fun id => (rt.hitRegions.find? (·.1 == id)).map fun (_, r) =>
            (⟨r.x / 64, r.y / 64, max 1 (r.w / 64), min 46 (max 1 (r.h / 64))⟩ : Rect)
          app := { app with nativeImeField := field }
          if let some (x, y) := app.pointerSub then
            if app.grab.isNone && app.pointerLogX < (app.ui.shellLayout.effectiveSidebarWidthPx : Int) then
              let hover := hitTest rt.hitRegions x y
              if hover != app.ui.hoveredHitId then
                app := { app with ui := { app.ui with hoveredHitId := hover } }
                dirty := true

          -- 1. Keep WPE viewport synced to `(devW - sbDevW, devH, scale120)`
          let sc := max 1 rt.wayland.scale120
          let (bw, bh) := rt.wayland.deviceBufferSize
          let sbDev := stageSplitDev app.ui.shellLayout bw sc
          let (stageDev, stageH) := stageSizeDev app.ui.shellLayout bw bh sc
          let desiredSize := (stageDev, stageH, sc)
          if desiredSize != app.lastStageDevSize then
            WebView.resize app.wv stageDev.toUInt32 stageH.toUInt32 sc.toUInt32
            app := replayHover { app with lastStageDevSize := desiredSize } sc sbDev
            dirty := true

          -- 2. Flush queued WebView commands (`execJS`, `sendInput`, `resize`)
          let webCmds := app.pendingWeb
          app := { app with pendingWeb := [] }
          for wc in webCmds do
            match wc with
            | .execJs js =>
              WebView.execJS app.wv
                ("document.documentElement.dataset.nativeShell='true';" ++ js)
            | .sendInput ev => WebView.sendInput app.wv ev
            | .resize w h s => WebView.resize app.wv w h s

          -- 3. Spawn queued background HTTP/filesystem mutations
          let bgCmds := app.pendingBg
          app := { app with pendingBg := [] }
          for bc in bgCmds do
            spawnBgCommand port notesDir bc qRef notify

          -- 4. Drain background updates
          let ups ← qRef.modifyGet fun q => (q, #[])
          for u in ups do
            match u with
            | .treeLoaded nodes openAfter reloadWeb =>
              let valid := visibleTreeOrder { app.ui with tree := nodes }
              let pruned := app.ui.selection.pruneToVisible valid
              let nextActive := openAfter.getD app.ui.activePath
              app := refreshCaches { app with ui := { app.ui with tree := nodes, selection := pruned, activePath := nextActive } }
              if reloadWeb then
                WebView.execJS app.wv "window.__SCRIBE_RELOAD_TREE__ && window.__SCRIBE_RELOAD_TREE__();"
              if let some target := openAfter then
                WebView.execJS app.wv
                  s!"window.__SCRIBE_OPEN_PATH__ && window.__SCRIBE_OPEN_PATH__({jsStringLiteral target}, 'note');"
              dirty := true
            | .recordingStatus recAct elap phConn phRec =>
              if recAct != app.ui.recordingActive || elap != app.ui.recordingElapsed then
                app := refreshCaches { app with ui := { app.ui with
                  recordingActive := recAct, recordingElapsed := elap,
                  phoneConnected := phConn || app.ui.phoneConnected,
                  phoneRecording := phRec } }
                dirty := true
            | .syncDone lbl =>
              app := refreshCaches { app with ui := { app.ui with syncBusy := false, syncStatusText := lbl } }
              dirty := true
            | .systemTheme m =>
              if m != app.ui.theme then
                app := refreshCaches { app with ui := { app.ui with theme := m } }
                let tStr := if m.isDark then "dark" else "light"
                WebView.execJS app.wv s!"window.__SCRIBE_SET_THEME__ && window.__SCRIBE_SET_THEME__('{tStr}');"
                dirty := true

          -- 5. Poll WPE messages & acquire latest DMA-BUF / SHM frame
          let msgs ← WebView.pollMessages app.wv
          for msg in msgs do
            let (aNext, msgDirty) := handleWebMessage app msg
            app := aNext
            if msgDirty then dirty := true
            if (msg.splitOn "__leanui_loaded").length > 1 then
              let tStr := if app.ui.theme.isDark then "dark" else "light"
              WebView.execJS app.wv
                s!"document.documentElement.dataset.nativeShell='true';window.__SCRIBE_SET_THEME__&&window.__SCRIBE_SET_THEME__('{tStr}');"

          -- Zero copy is a property of *this* renderer: if the backend fell back (DEVICE_LOST) or the
          -- driver refused a frame, stop asking for DMA-BUF frames and take shared-memory ones instead
          -- of leaving the note pane on the placeholder.
          if app.zeroCopyOn then
            let importFailure ← LeanUI.Vk.takeDmabufImportFailure
            if rt.vulkan.backend != .vkInstanced || importFailure.isSome then
              WebView.setZeroCopy app.wv false
              if let some id := app.webImageId then WebView.releaseFrame app.wv id
              for (fid, _) in app.retiring do WebView.releaseFrame app.wv fid
              app := { app with
                zeroCopyOn := false, webImage := none, webImageId := none, retiring := #[] }
              dirty := true
              let why := importFailure.map (fun f => s!", import: {f}") |>.getD ""
              IO.eprintln (s!"scribe: zero copy off (backend={repr rt.vulkan.backend}{why}); " ++
                "the web view now sends shared-memory frames")
              -- Ask the page for one repaint so a frame arrives without waiting for the next edit.
              WebView.execJS app.wv
                ("(()=>{const e=document.documentElement;e.style.transform='translateZ(0)';" ++
                "requestAnimationFrame(()=>{e.style.transform='';});})()")

          let (doneIds, keepIds) := app.retiring.partition fun (_, stamp) => rt.framesRendered >= stamp + 2
          for (fid, _) in doneIds do
            WebView.releaseFrame app.wv fid
          app := { app with retiring := keepIds }

          if !(app.webImage.isSome && rt.framesRendered == app.takenAtFrame) then
            match (← WebView.acquireFrame app.wv) with
            | .none => pure ()
            | f =>
              let nextGen := app.webGen + 1
              -- A DMA-BUF the host exported before it saw a downgrade has no pixels to draw here:
              -- hand it straight back instead of showing the placeholder.
              let unusable := match f with | .dmabuf .. => !app.zeroCopyOn | _ => false
              if unusable then
                if let .dmabuf id .. := f then WebView.releaseFrame app.wv id
              else if let some ri := f.toRasterImage nextGen then
                let retiring := match app.webImageId with
                  | some oldId => app.retiring.push (oldId, rt.framesRendered)
                  | none => app.retiring
                let newId := match f with | .dmabuf id .. => some id | _ => none
                app := { app with
                  webImage := some ri
                  webImageId := newId
                  webGen := nextGen
                  takenAtFrame := rt.framesRendered
                  retiring := retiring }
                webDirty := true

          -- 6. Step sidebar kinetic scroll coasting, overlay scrollbar fade & viewport-gated spinner
          app := { app with ui := { app.ui with nowMs := nowMs } }
          let (_, vhLog) := currentViewportLogical rt
          let viewRowsH := max 120 (vhLog.toNat - 75)
          let hasOverflow := app.cachedRows.size * 32 + 24 > viewRowsH
          let sbDrag := rt.activeScrollbarDrag.any (·.regionId == sidebarScrollId)
          if app.ui.sidebarScroll.coasting then
            let (sp', moved) := app.ui.sidebarScroll.stepCoastSub nowMs
            let sb' := app.ui.sidebarScrollbar.onScrollMoved moved nowMs
            app := { app with ui := { app.ui with sidebarScroll := sp', sidebarScrollbar := sb' } }
            if moved then dirty := true
          if shellFadeActive app hasOverflow sbDrag then
            dirty := true
          let thumbVisible := app.ui.sidebarScrollbar.opacity hasOverflow nowMs sbDrag > 0
          app := { app with prevThumbVisible := thumbVisible }
          if app.windowActive && hasVisibleRunningSidebarRow app.cachedRows app.ui.sidebarScroll.offsetPx viewRowsH then
            app := { app with spinnerPhase := (app.spinnerPhase + 1) % 60 }
            dirty := true

          let stageRect : Rect := ⟨sbDev, 0, stageDev, stageH⟩
          return (app, if dirty then some rt.viewportDeviceRect
                       else if webDirty then some stageRect else none))
        (hasProducer := fun _ => true)
        (wakeFd := some wakeFd)
        (workPending := fun a => !a.pendingBg.isEmpty || !a.pendingWeb.isEmpty)
        (animationVisible := fun rt =>
          let (_, vhLog) := currentViewportLogical rt
          let viewRowsH := max 120 (vhLog.toNat - 75)
          let hasOverflow := rt.app.cachedRows.size * 32 + 24 > viewRowsH
          let sbDrag := rt.activeScrollbarDrag.any (·.regionId == sidebarScrollId)
          shellFrameDue rt.app hasOverflow sbDrag viewRowsH)
        (animationPeriodMs := fun rt =>
          let (_, vhLog) := currentViewportLogical rt
          let viewRowsH := max 120 (vhLog.toNat - 75)
          let hasOverflow := rt.app.cachedRows.size * 32 + 24 > viewRowsH
          let sbDrag := rt.activeScrollbarDrag.any (·.regionId == sidebarScrollId)
          if rt.app.ui.sidebarScroll.coasting || shellFadeActive rt.app hasOverflow sbDrag then 16 else 83)
        (focusTraps := fun a =>
          if a.ui.kitContextMenu.isSome then [[]]
          else if a.ui.inlineRename.isSome then [[inlineRenameHitId]]
          else if a.ui.kitPalette.isOpen then
            [paletteCardHitId :: (List.range 64).map (paletteRowHitBase + ·)]
          else [])
        (imeSessionKey := fun a =>
          if a.ui.inlineRename.isSome then "scribe-inline-rename"
          else if a.ui.kitPalette.isOpen then "scribe-palette"
          else s!"scribe-web-{a.webImeSession}")
        (images := fun a => match a.webImage with | some ri => #[ri] | none => #[])
        (extraFd := wvFd)
        (cursorShape := fun rt =>
          let a := rt.app
          let (vw, vh) := currentViewportLogical rt
          if let some cm := a.ui.kitContextMenu then
            if (ContextMenu.hitTertiaryAt cm vw vh a.pointerLogX a.pointerLogY).isSome ||
               (ContextMenu.hitSecondaryAt cm vw vh a.pointerLogX a.pointerLogY).isSome ||
               (ContextMenu.hitPrimaryAt cm vw vh a.pointerLogX a.pointerLogY).isSome then some 4 else some 1
          else if a.ui.kitPalette.isOpen then
            if a.ui.hoveredHitId.any (fun h => h >= paletteRowHitBase) then some 4 else some 1
          else if a.stageGrab then some a.webCursorShape
          else if let some c := a.ui.shellLayout.cursorOverride a.pointerLogX then
            some c
          else if a.pointerLogX < (a.ui.shellLayout.effectiveSidebarWidthPx : Int) then
            if a.ui.hoveredHitId.isSome then some 4 else some 1
          else
            some a.webCursorShape)
        (externalTextFocus := fun a =>
          if a.ui.inlineRename.isSome || a.ui.kitPalette.isOpen then
            -- Keep text ownership during the first frame, before layout has hit regions.
            some (a.nativeImeField.getD ⟨max 0 a.pointerLogX, max 0 a.pointerLogY, 1, 1⟩)
          else if a.ui.webFocused then
            a.webImeCaret.map fun r =>
              { r with x := r.x + (a.ui.shellLayout.effectiveSidebarWidthPx : Int) }
          else none)

    Runtime.shutdownRuntime rt
    return 0
  finally
    WebView.destroy wv
    fonts.close

end ScribeDesktop

def main (args : List String) : IO UInt32 :=
  ScribeDesktop.main args
