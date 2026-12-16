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

-- Expand phone imports even outside the initial four, but respect later collapses.
private def withNewPhoneFolders (oldTree nodes : List NoteNode) (expanded : List String) : List String :=
  let folders := nodes.filter (·.kind == .folder)
  let kept := expanded.filter fun p => (findNodeByPath nodes p).any (·.kind == .folder)
  let added := folders.filter fun n => n.name.toLower.contains "phone" &&
    !(findNodeByPath oldTree n.relPath).any (·.kind == .folder) && !kept.contains n.relPath
  kept ++ added.map (·.relPath)

inductive BgCommand where
  | reloadVault
  | createNote (folder title : String)
  | createFolder (relPath : String)
  | renamePath (oldRel newRel : String)
  | movePaths (paths : List String) (destFolder : String)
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
    | .triggerSync =>
      let (ok, _) ← curlJson "POST" s!"{base}/api/sync" (some "{}")
      let tree ← scanNotesDirectory notesDir
      pushUpdate qRef notify (.treeLoaded tree none true)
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
  deriving Inhabited

/-- Zero copy needs both ends: the compositor must offer `zwp_linux_dmabuf_v1` frames *and* the
    renderer must be able to import another process's buffer as a sampled texture. The Phase 1
    (`present`) and CPU backends draw pixels only, so a DMA-BUF frame shows up there as the flat
    placeholder box — which is what turned the note pane into a blank `#C8D2E6` rectangle. -/
private def zeroCopyFits (hostHasDmabuf : Bool) (vk : Vulkan.VulkanContext) : Bool :=
  hostHasDmabuf && vk.backend == .vkInstanced && vk.canImportDmabuf

private def refreshCaches (a : LiveApp) : LiveApp :=
  { a with
    cachedRows := buildSidebarRows a.ui
    cachedPalette := Ui.buildScribePaletteItems a.ui }

private def LiveApp.pointerLogX (a : LiveApp) : Int := (a.pointerSub.getD (0, 0)).1 / subPerPx
private def LiveApp.pointerLogY (a : LiveApp) : Int := (a.pointerSub.getD (0, 0)).2 / subPerPx

private def LiveApp.stageGrab (a : LiveApp) : Bool := a.grab.any (·.owner == .stage)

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

-- The editor owns the save queue. It must drain writes before DELETE, not after.
private def deleteInWeb (a : LiveApp) (targets : List String) : LiveApp :=
  let paths := (LeanUI.Json.arr (targets.toArray.map LeanUI.Json.str)).compress
  enqueueJs (refreshCaches { a with ui := reduce a.ui .clearSelection })
    s!"window.__SCRIBE_DELETE_PATHS__ && window.__SCRIBE_DELETE_PATHS__({paths});"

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
    else deleteInWeb a targets
  else a

private def currentViewportLogical (rt : Runtime.RuntimeState LiveApp) : Int × Int :=
  let sc := max 1 rt.wayland.scale120
  let (bw, bh) := rt.wayland.deviceBufferSize
  (max 360 (((bw * 120) / sc : Nat) : Int), max 240 (((bh * 120) / sc : Nat) : Int))

private def cancelGesture (a : LiveApp) : LiveApp :=
  let st := a.ui
  let sp := st.sidebarScroll.onScrollStop false a.lastEventMs
  let layout := { st.shellLayout with resizingDivider := false }
  let ui := { st with hoveredHitId := none, sidebarScroll := sp, shellLayout := layout }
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
  let sbDevW := st.shellLayout.effectiveSidebarWidthDev sc
  let modalOpen := st.inlineRename.isSome || st.kitContextMenu.isSome || st.kitPalette.isOpen

  match ev with
  | .closeRequested =>
    (a, none)

  | .time ms =>
    ({ a with lastEventMs := ms.toNat }, none)

  | .modifiers mods =>
    ({ a with modsHeld := mods }, none)

  | .windowFocus f =>
    let a0 := if f then a else cancelGesture { a with modsHeld := 0, webImeCaret := none, committedSyms := [] }
    let a1 := { a0 with windowActive := f }
    (replayHover a1 sc sbDevW, some vp)

  | .resize _ _ | .scale _ =>
    (a, some vp)

  | .pointerLeave =>
    -- Wayland continues motion outside the window under its implicit grab. A real
    -- leave ends that grab (e.g. a popup took it); don't leave DOM buttons held.
    let a0 := cancelGesture { a with pointerSub := none }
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
      let dmg : Damage := if hov != st.hoveredHitId then some vp else none
      let a1 := { a0 with ui := { st with hoveredHitId := hov } }
      let crossed := a.pointerLogX >= sbLogW && lx < sbLogW
      (if crossed then stageMove (enqueueWebInput a1 (.scroll 0 0 0 5)) sc sbDevW x y else a1, dmg)
    else
      let a1 := stageMove { a0 with ui := { st with hoveredHitId := none } } sc sbDevW x y
      (a1, if st.hoveredHitId.isSome then some vp else none)

  | .pointerButton x y btn down =>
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
        let aNext := refreshCaches { a0 with ui := { st with kitContextMenu := nextMenu? } }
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
            (refreshCaches { a0 with ui := reduce st .closePalette }, some vp)
        | none =>
          (refreshCaches { a0 with ui := reduce st .closePalette }, some vp)
      else (a0, none)
    -- 3. Active Inline Rename: click outside commits!
    else if let some ir := st.inlineRename then
      if down then
        let aCommitted := commitInlineRename a0 ir.rowId ir.text
        (aCommitted, some vp)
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
      if btn == 0x111 && down then
        -- Right-click opens native adaptive Dark/Light `ContextMenu`!
        match hitTest rt.hitRegions x y with
        | some hid =>
          let rowIdx? : Option Nat :=
            if hid >= rowDisclosureHitBase + sidebarRowHitBase then some (hid - (rowDisclosureHitBase + sidebarRowHitBase))
            else if hid >= rowPlusHitBase + sidebarRowHitBase then some (hid - (rowPlusHitBase + sidebarRowHitBase))
            else if hid >= sidebarRowHitBase && hid < sidebarRowHitBase + a0.cachedRows.size then some (hid - sidebarRowHitBase)
            else none
          match rowIdx?.bind (a0.cachedRows[·]?) with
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
            match a0.cachedRows[rIdx]? with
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
            match a0.cachedRows[rIdx]? with
            | some row =>
              if row.kind == SidebarRowKind.folder then
                (refreshCaches { a0 with ui := reduce st (.toggleFolder row.id) }, some vp)
              else (a0, none)
            | none => (a0, none)
          else if hid >= sidebarRowHitBase && hid < sidebarRowHitBase + a0.cachedRows.size then
            let rIdx := hid - sidebarRowHitBase
            match a0.cachedRows[rIdx]? with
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
    if modalOpen || st.shellLayout.resizingDivider then (a, none)
    else if lx < sbLogW && !a.stageGrab then
      let contentRowsH := a.cachedRows.size * 32 + 24
      let viewRowsH := max 120 (vh.toNat - 75)
      let limit := contentRowsH - min contentRowsH viewRowsH
      let sp0 := { st.sidebarScroll with limitPx := limit }
      let sp1 := sp0.applyScrollDelta dy a.lastEventMs finger
      let a0 := if a.scrollOwner == some .stage then enqueueWebInput a (.scroll 0 0 0 5) else a
      ({ a0 with ui := { st with sidebarScroll := sp1 }, scrollOwner := some .native, scrollRemainder := (0, 0) }, some vp)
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
    ({ a with ui := { st with sidebarScroll := { st.sidebarScroll with offsetPx := off / 64 } } }, some vp)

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
      (refreshCaches { a with ui := { st with inlineRename := some (ir.setPreedit utf8) } }, some vp)
    else if st.kitPalette.isOpen then
      (refreshCaches { a with ui := { st with kitPalette := st.kitPalette.setPreedit utf8 } }, some vp)
    else if st.webFocused && a.webImeCaret.isSome then
      (enqueueWebInput a (.imePreedit utf8 cb ce), none)
    else (a, none)

  | .imeBatch delBefore delAfter commit pre cb ce =>
    if let some ir := st.inlineRename then
      let (text, cursor) := imeDelete ir.text ir.cursor delBefore delAfter
      let ir1 := ({ ir with text, cursor } : InlineRenameState).insertText commit
      let ir2 := ir1.setPreedit pre
      (refreshCaches { a with ui := { st with inlineRename := some ir2 } }, some vp)
    else if st.kitPalette.isOpen then
      let p := st.kitPalette
      let (query, _) := imeDelete p.query p.query.length delBefore delAfter
      let p1 := ({ p with query } : PaletteState).insertText commit
      let p2 := p1.setPreedit pre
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
    if state == .released then
      if a0.committedSyms.contains sym then
        ({ a0 with committedSyms := a0.committedSyms.erase sym }, none)
      else if st.webFocused && !modalOpen then
        (enqueueWebInput a0 (.keysym sym false (wpeMods effMods)), none)
      else (a0, none)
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
        let (pNext, activated?, _) := st.kitPalette.onKey filtered sym effMods (state == .repeated)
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
        (deleteInWeb a0 targets, some vp)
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

/-- Keep the WPE view and keyboard routing in sync. Focus must precede the
    click or shortcut that transfers ownership, even in a batched event pump. -/
private def handleEvent (rt : Runtime.RuntimeState LiveApp) (a : LiveApp) (ev : Event) :
    LiveApp × Damage :=
  let (next, dmg) := routeEvent rt a ev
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
      (enqueueBg a0 .reloadVault, true)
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
  let phone : NoteNode := {
    kind := .folder, name := "phone", relPath := "phone",
    children := [{ name := "id.md", relPath := "phone/id.md", title := "Downloaded title" }] }
  let expanded := withNewPhoneFolders [] [phone] []
  let rows := buildSidebarRows { tree := [phone], expandedFolders := expanded }
  unless rows.any (fun row => row.title == "Downloaded title") &&
      (withNewPhoneFolders [phone] [phone] []).isEmpty do
    IO.eprintln "FAIL: phone imports should reveal titles without undoing a later collapse"
    return 1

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
      (match (input selected (.key 0xffff 0 .pressed)).pendingWeb.getLast? with
       | some (.execJs js) => js.contains "__SCRIBE_DELETE_PATHS__" && js.contains row.id
       | _ => false) &&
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

  let sbDevW := st.shellLayout.effectiveSidebarWidthDev sc
  let stageDevW := max 1 (devW - min devW sbDevW)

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
    expandedFolders := withNewPhoneFolders [] initTree topFolders
    activePath := firstLeaf
    activeFolder := parentRelFolder firstLeaf
    selection := if firstLeaf.isEmpty then {} else ({} : SelectionState String).plainClick firstLeaf
  }

  let wl ← Wayland.openWindow "Scribe" "scribe" rcfg.width rcfg.height rcfg.scale120
  let (bw0, bh0) := wl.deviceBufferSize
  let sbDev0 := initUi.shellLayout.effectiveSidebarWidthDev wl.scale120
  let stageDev0 := max 1 (bw0 - min bw0 sbDev0)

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
        let mut lastSync := none
        let mut ticks := 0
        while true do
          IO.sleep 1500
          if ticks % 3 == 0 then
            let (ok, health) ← curlJson "GET" s!"http://127.0.0.1:{port}/api/health"
            if ok then
              if let .ok j := LeanUI.Json.parse health then
                if let .ok sync := j.getObjVal? "last_sync" then
                  if let .ok stamp := sync.getObjVal? "synced_at" then
                    -- Include the first stamp: downloads may finish during WebView startup.
                    if stamp != .null && some stamp != lastSync then
                      lastSync := some stamp
                      let tree ← scanNotesDirectory notesDir
                      pushUpdate qRef notify (.treeLoaded tree none true)
          ticks := ticks + 1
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
        lastStageDevSize := (stageDev0, max 1 bh0, wl.scale120) }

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
                      return ((rt.atlas, 0, scene, rt.hitRegions, rt.focusableOrder), [])
          let spec := Ui.buildFrameSpec rt.app.ui rt.app.cachedRows rt.app.cachedPalette
                        rt.app.webImage bw bh sc rt.app.spinnerPhase
          let view ← composeAppShellScene (toTreeShaper fonts) rt.atlas bw bh sc spec
          chrome.set (if spec.contextMenu.isSome || spec.palette.isOpen then none else
            rt.app.webImage.map fun img => (view.2.2.1, bw, bh, sc, img.width, img.height))
          return (view, []))
        (pollFrame := fun rt => do
          let mut app := rt.app
          let mut dirty := false
          -- A new web frame only repaints the stage: the sidebar stays as it was.
          let mut webDirty := false
          let nowMs ← IO.monoMsNow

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
          let sbDev := app.ui.shellLayout.effectiveSidebarWidthDev sc
          let stageDev := max 1 (bw - min bw sbDev)
          let desiredSize := (stageDev, max 1 bh, sc)
          if desiredSize != app.lastStageDevSize then
            WebView.resize app.wv stageDev.toUInt32 (max 1 bh).toUInt32 sc.toUInt32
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
              let expanded := withNewPhoneFolders app.ui.tree nodes app.ui.expandedFolders
              let next := { app.ui with tree := nodes, expandedFolders := expanded }
              let pruned := next.selection.pruneToVisible (visibleTreeOrder next)
              let active := openAfter.getD next.activePath
              let nextActive := if (findNodeByPath nodes active).isSome then active else ""
              let folder := if (findNodeByPath nodes next.activeFolder).isSome then next.activeFolder else ""
              app := refreshCaches { app with ui := { next with selection := pruned, activePath := nextActive, activeFolder := folder } }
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

          -- 6. Step sidebar kinetic scroll coasting & spinner animation
          if app.ui.sidebarScroll.coasting then
            let (sp', moved) := app.ui.sidebarScroll.stepCoast nowMs
            app := { app with ui := { app.ui with sidebarScroll := sp' } }
            if moved then dirty := true
          if app.ui.recordingActive || app.ui.phoneRecording || app.ui.syncBusy then
            app := { app with spinnerPhase := (app.spinnerPhase + 1) % 60 }
            dirty := true

          let stageRect : Rect := ⟨(min bw sbDev : Nat), 0, stageDev, max 1 bh⟩
          return (app, if dirty then some rt.viewportDeviceRect
                       else if webDirty then some stageRect else none))
        (hasProducer := fun _ => true)
        (wakeFd := some wakeFd)
        (workPending := fun a => !a.pendingBg.isEmpty || !a.pendingWeb.isEmpty)
        (animationVisible := fun rt =>
          rt.app.ui.sidebarScroll.coasting || rt.app.ui.recordingActive ||
          rt.app.ui.phoneRecording || rt.app.ui.syncBusy)
        (animationPeriodMs := fun rt => if rt.app.ui.sidebarScroll.coasting then 16 else 83)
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
