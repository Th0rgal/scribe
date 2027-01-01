import { For, Show, createEffect, createMemo, createSignal, onCleanup, onMount } from "solid-js";
import mermaid from "mermaid";
import { isolateHistory } from "@codemirror/commands";
import "./copilot.css";
import { renderMarkdownWithKatex } from "./renderMarkdown";
import { EditorTools } from "./EditorTools";
import { liveMode, livePreview } from "./LivePreview";
import "./writing.css";
import { MarkdownEditor, type MarkdownEditorApi } from "./MarkdownEditor";

mermaid.initialize({ startOnLoad: false, theme: "dark", securityLevel: "strict" });

interface CopilotRange {
  context: number;
  revision: number;
  from: number;
  to: number;
  text: string;
}

interface CopilotMsg {
  role: "user" | "assistant";
  content: string;
  context: number;
  selection?: CopilotRange;
  tools?: string[];
  error?: boolean;
}

const copilotToolLabels: Record<string, string> = {
  note_read_current: "Read the target note",
  note_edit_current: "Requested a text edit",
  note_replace_current: "Requested a full rewrite",
  note_create: "Requested a new note",
  note_search: "Searched local notes",
  hindsight_recall: "Queried Hindsight memory",
  phone_live_read: "Read the live phone transcript",
};

interface NoteMeta {
  rel_path: string;
  title: string;
  preview: string;
  updated_at: number;
  is_voice: boolean;
  audio_rel_path: string | null;
  synced: boolean;
}

type FileKind = "image" | "pdf" | "audio" | "video" | "text" | "binary";

interface TreeNode {
  type: "folder" | "note" | "file";
  name: string;
  rel_path: string;
  children?: TreeNode[];
  // note fields
  title?: string;
  preview?: string;
  updated_at?: number;
  is_voice?: boolean;
  audio_rel_path?: string | null;
  synced?: boolean;
  // file fields
  kind?: FileKind;
  size?: number;
}

function encodeFilePath(relPath: string): string {
  return relPath.split("/").map(encodeURIComponent).join("/");
}

function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function escapeHtml(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

function stripFrontmatter(md: string): string {
  return md.replace(/^---\r?\n[\s\S]*?\r?\n---\r?\n*/, "");
}

function detectSpeakers(md: string): string[] {
  const body = stripFrontmatter(md);
  const found = new Set<string>();
  const patterns = [
    /\*\*([A-Za-zÀ-ÿ0-9 _-]{2,28})\*\*:/g,
    /\*\*([A-Za-zÀ-ÿ0-9 _-]{2,28}):\*\*/g,
    /^\[[0-9:]+\]\s*\*\*([A-Za-zÀ-ÿ0-9 _-]{2,28})\*\*:/gm,
    /\[((?:Speaker|Locuteur)\s*\d+)\]/gi,
  ];
  for (const pat of patterns) {
    let m: RegExpExecArray | null;
    while ((m = pat.exec(body)) !== null) {
      const name = m[1].trim();
      if (name && !/^(id|title|date|recorded_at|duration|duration_secs|speakers|engine|audio_file|sync|tags|http|https)$/i.test(name)) {
        found.add(name);
      }
    }
  }
  return Array.from(found);
}

function formatTimer(secs: number): string {
  const m = Math.floor(secs / 60);
  const s = Math.floor(secs % 60);
  return `${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}`;
}

export function App() {
  const [treeNodes, setTreeNodes] = createSignal<TreeNode[]>([]);
  const [expandedFolders, setExpandedFolders] = createSignal<Record<string, boolean>>({});
  const [activeFolder, setActiveFolder] = createSignal<string>("");
  const [canvasView, setCanvasView] = createSignal<"note" | "file" | "new-note" | "new-recording" | "phone-live">("note");
  const [selectedFile, setSelectedFile] = createSignal<TreeNode | null>(null);
  const [selectedFileText, setSelectedFileText] = createSignal<string>("");
  const [imgZoom, setImgZoom] = createSignal(false);
  const [dragOverRail, setDragOverRail] = createSignal(false);
  const [searchOpen, setSearchOpen] = createSignal(false);
  const [searchQuery, setSearchQuery] = createSignal("");
  const [searchIdx, setSearchIdx] = createSignal(0);
  const [newNoteFolder, setNewNoteFolder] = createSignal("");
  const [newNoteDraft, setNewNoteDraft] = createSignal("");
  const [recFolder, setRecFolder] = createSignal("");
  const [recStarting, setRecStarting] = createSignal(false);
  const [recError, setRecError] = createSignal("");
  const [savedRecording, setSavedRecording] = createSignal("");
  const [recSource, setRecSource] = createSignal<"desktop" | "phone">("desktop");
  const [folderMenuOpen, setFolderMenuOpen] = createSignal(false);
  const [navHistory, setNavHistory] = createSignal<Array<{ kind: "note" | "file"; path: string }>>([]);
  const [navIndex, setNavIndex] = createSignal(-1);
  const [query, setQuery] = createSignal("");
  const [currentPath, setCurrentPath] = createSignal<string | null>(null);
  const [currentIsVoice, setCurrentIsVoice] = createSignal(false);
  const [markdown, setMarkdown] = createSignal("");
  const [audioPath, setAudioPath] = createSignal<string | null>(null);
  const [syncText, setSyncText] = createSignal("● Hindsight: thomas/scribe");
  const [mode, setMode] = createSignal<"preview" | "edit">("preview");
  const [sidebarOpen, setSidebarOpen] = createSignal(true);
  const [copilotOpen, setCopilotOpen] = createSignal(false);
  const [copilotWidth, setCopilotWidth] = createSignal(360);
  const [copilotResizing, setCopilotResizing] = createSignal(false);
  const [copilotMsgs, setCopilotMsgs] = createSignal<CopilotMsg[]>([]);
  const [copilotInput, setCopilotInput] = createSignal("");
  const [copilotBusy, setCopilotBusy] = createSignal(false);
  const [copilotUndo, setCopilotUndo] = createSignal<{ path: string; token?: string }>();
  const [shareLabel, setShareLabel] = createSignal("Share");
  async function shareNote() {
    const text = mode() === "edit" && editorApi ? editorApi.getDoc() : markdown();
    try {
      if (navigator.share) await navigator.share({ title: title(), text });
      else {
        await navigator.clipboard.writeText(text);
        setShareLabel("Copied");
      }
    } catch (error) {
      if ((error as Error).name !== "AbortError") setShareLabel("Share failed");
    }
    window.setTimeout(() => setShareLabel("Share"), 2200);
  }
  const [copilotNotice, setCopilotNotice] = createSignal("");
  const [selectionOnly, setSelectionOnly] = createSignal(false);
  const [copilotReview, setCopilotReview] = createSignal<{ target: CopilotRange; message: CopilotMsg }>();
  const [copilotContext, setCopilotContext] = createSignal(0);
  const copilotRevisions = new WeakMap<object, number>();
  let nextRevision = 0;
  const detectInitialTheme = (): "dark" | "light" => {
    const injected = (window as unknown as Record<string, unknown>).__SCRIBE_SYSTEM_THEME__;
    if (injected === "light" || injected === "dark") return injected;
    const attr = document.documentElement.dataset.theme;
    if (attr === "light" || attr === "dark") return attr;
    if (typeof window !== "undefined" && window.matchMedia?.("(prefers-color-scheme: light)").matches) {
      return "light";
    }
    return "dark";
  };
  const [theme, setTheme] = createSignal<"dark" | "light">(detectInitialTheme());

  // Desktop voice recorder (Mic + System Audio / Google Meet)
  const [recMic, setRecMic] = createSignal(true);
  const [recSys, setRecSys] = createSignal(true);
  const [isRecording, setIsRecording] = createSignal(false);
  const [isTranscribing, setIsTranscribing] = createSignal(false);
  const [recElapsed, setRecElapsed] = createSignal(0);

  // Connected USB phone live stream + remote control
  const [phoneConnected, setPhoneConnected] = createSignal(false);
  const [phoneRecording, setPhoneRecording] = createSignal(false);
  const [phonePaused, setPhonePaused] = createSignal(false);
  const [phoneStatus, setPhoneStatus] = createSignal("");
  const [phoneMarkdown, setPhoneMarkdown] = createSignal("");
  const [viewingPhoneLive, setViewingPhoneLive] = createSignal(false);

  // Right-click context menu & Orb-parity Shift/Cmd/Ctrl multi-selection for sidebar rows
  const [ctxMenu, setCtxMenu] = createSignal<{ x: number; y: number; node: TreeNode } | null>(null);
  const [ctxMoveOpen, setCtxMoveOpen] = createSignal(false);
  const [multiSelected, setMultiSelected] = createSignal<string[]>([]);
  const [anchorTarget, setAnchorTarget] = createSignal<string | null>(null);
  const [cutTargets, setCutTargets] = createSignal<string[]>([]);

  // Quick speaker relabel for current recording
  const [relabelSource, setRelabelSource] = createSignal<string | null>(null);
  const [relabelTarget, setRelabelTarget] = createSignal("");

  let saveTimer: number | undefined;
  let recTimer: number | undefined;
  let searchInputRef: HTMLInputElement | undefined;
  let newNoteInputRef: HTMLInputElement | undefined;
  // The editor document lives in CodeMirror; `markdown()` is only refreshed on
  // load/save so keystrokes never re-render Solid state or the preview.
  let editorApi: MarkdownEditorApi | undefined;
  let pendingSavePath: string | null = null;
  let copilotInputRef: HTMLTextAreaElement | undefined;
  createEffect(() => {
    copilotInput(); copilotOpen(); copilotWidth();
    const input = copilotInputRef;
    if (!input) return;
    input.style.height = 'auto';
    input.style.height = `${input.scrollHeight}px`;
  });
  let copilotMessagesRef: HTMLDivElement | undefined;
  let fileInputRef: HTMLInputElement | undefined;
  let importTargetFolder = "";
  let mermaidCounter = 0;

  createEffect(() => {
    const t = theme();
    document.documentElement.dataset.theme = t;
    mermaid.initialize({ startOnLoad: false, theme: t === "dark" ? "dark" : "default", securityLevel: "strict" });
  });

  function renderMermaidDiagrams() {
    requestAnimationFrame(() => {
      const nodes = document.querySelectorAll<HTMLElement>(".mermaid-wrap[data-mermaid]:not([data-rendered])");
      nodes.forEach(async (el) => {
        el.dataset.rendered = "1";
        const code = decodeURIComponent(el.dataset.mermaid || "");
        if (!code) return;
        try {
          const id = `mmd_${Date.now()}_${++mermaidCounter}`;
          const { svg } = await mermaid.render(id, code);
          el.innerHTML = svg;
        } catch (err) {
          el.innerHTML = `<pre class="mermaid-err"><code>${escapeHtml(code)}</code></pre>`;
        }
      });
    });
  }

  createEffect(() => {
    previewHtml();
    copilotMsgs();
    copilotBusy();
    mode();
    renderMermaidDiagrams();
    requestAnimationFrame(() => {
      if (copilotMessagesRef) {
        copilotMessagesRef.scrollTop = copilotMessagesRef.scrollHeight;
      }
    });
  });

  function collectFolders(nodes: TreeNode[]): string[] {
    const out: string[] = [];
    for (const n of nodes) {
      if (n.type === "folder") {
        out.push(n.rel_path);
        if (n.children) out.push(...collectFolders(n.children));
      }
    }
    return out;
  }

  function flattenItems(nodes: TreeNode[]): TreeNode[] {
    const out: TreeNode[] = [];
    for (const n of nodes) {
      if (n.type === "folder") {
        if (n.children) out.push(...flattenItems(n.children));
      } else {
        out.push(n);
      }
    }
    return out;
  }

  const allFolders = createMemo(() => collectFolders(treeNodes()));
  const allItems = createMemo(() => flattenItems(treeNodes()));
  // The sidebar may be filtered. Keep the last complete tree for @ completion.
  const [noteIndex, setNoteIndex] = createSignal<TreeNode[]>([]);
  const [chatTarget, setChatTarget] = createSignal('');
  const [mention, setMention] = createSignal<{ start: number; end: number; query: string }>();
  const [highlight, setHighlight] = createSignal(0);
  const matches = createMemo(() => {
    const token = mention();
    if (!token || selectionOnly()) return [];
    const q = token.query.toLowerCase();
    const notes = query() ? noteIndex() : allItems();
    return notes.filter(n => n.type === 'note' &&
      [n.title, n.rel_path].some(s => s?.toLowerCase().includes(q)))
      .sort((a, b) => Number(!!b.title?.toLowerCase().startsWith(q)) - Number(!!a.title?.toLowerCase().startsWith(q)))
      .slice(0, 8);
  });
  function pickNote() {
    const input = copilotInputRef;
    if (!input) return;
    input.focus();
    const at = input.selectionStart;
    setHighlight(0);
    setMention({ start: at, end: at, query: '' });
  }
  function updateMention(input: HTMLTextAreaElement) {
    const end = input.selectionStart ?? 0;
    const match = input.value.slice(0, end).match(/(?:^|\s)@([^@\n]*)$/);
    setHighlight(0);
    setMention(match && end === input.selectionEnd && !selectionOnly()
      ? { start: end - match[1].length - 1, end, query: match[1] } : undefined);
  }
  function tagNote(note: TreeNode) {
    const token = mention();
    if (!token) return;
    setChatTarget(note.rel_path);
    setCopilotInput(copilotInput().slice(0, token.start) + copilotInput().slice(token.end));
    setMention(undefined);
    copilotInputRef?.focus();
    copilotInputRef?.setSelectionRange(token.start, token.start);
  }
  function promptKey(e: KeyboardEvent) {
    if (e.isComposing || (e.shiftKey && e.key === 'Enter')) return;
    const list = matches();
    if (mention() && e.key === 'Escape') {
      e.preventDefault(); e.stopPropagation(); setMention(undefined);
    } else if (list.length && (e.key === 'ArrowDown' || e.key === 'ArrowUp')) {
      e.preventDefault();
      const i = (highlight() + (e.key === 'ArrowDown' ? 1 : -1) + list.length) % list.length;
      setHighlight(i);
      document.getElementById(`cp-note-${i}`)?.scrollIntoView({ block: 'nearest' });
    } else if (list.length && (e.key === 'Enter' || e.key === 'Tab')) {
      e.preventDefault();
      if (!e.repeat) tagNote(list[highlight()] ?? list[0]);
    } else if (e.key === 'Enter') {
      e.preventDefault();
      if (!e.repeat) void sendCopilot();
    }
  }
  const searchResults = createMemo(() => {
    const q = searchQuery().trim().toLowerCase();
    const items = allItems();
    if (!q) return items.slice(0, 24);
    return items
      .filter((it) => {
        const hay = `${it.title || ""} ${it.name} ${it.rel_path} ${it.preview || ""}`.toLowerCase();
        return hay.includes(q);
      })
      .slice(0, 30);
  });

  function findFirstNote(nodes: TreeNode[]): TreeNode | null {
    for (const n of nodes) {
      if (n.type === "note") return n;
      if (n.type === "folder" && n.children) {
        const found = findFirstNote(n.children);
        if (found) return found;
      }
    }
    return null;
  }

  const filteredTree = createMemo(() => treeNodes());

  const visibleSelectablePaths = createMemo(() => {
    const exp = expandedFolders();
    const hasQuery = Boolean(query().trim());
    const out: string[] = [];
    const walk = (nodes: TreeNode[]) => {
      for (const n of nodes) {
        if (n.type === "folder") {
          if (exp[n.rel_path] || hasQuery) {
            walk(n.children || []);
          }
        } else {
          out.push(n.rel_path);
        }
      }
    };
    walk(filteredTree());
    return out;
  });

  createEffect(() => {
    const valid = new Set(allItems().map((it) => it.rel_path));
    setMultiSelected((prev) => (prev.length === 0 ? prev : prev.filter((p) => valid.has(p))));
    setCutTargets((prev) => (prev.length === 0 ? prev : prev.filter((p) => valid.has(p))));
  });

  // Only render the (expensive) KaTeX/markdown preview when it is visible.
  const previewHtml = createMemo(() => {
    if (viewingPhoneLive()) return renderMarkdownWithKatex(phoneMarkdown());
    if (mode() !== "preview") return "";
    return renderMarkdownWithKatex(markdown(), true);
  });
  const detectedSpeakers = createMemo(() => (currentIsVoice() ? detectSpeakers(markdown()) : []));

  function pushNav(kind: "note" | "file", path: string) {
    const hist = navHistory().slice(0, navIndex() + 1);
    const last = hist[hist.length - 1];
    if (last && last.kind === kind && last.path === path) return;
    hist.push({ kind, path });
    setNavHistory(hist);
    setNavIndex(hist.length - 1);
  }

  function navigateHistory(delta: -1 | 1) {
    const nextIdx = navIndex() + delta;
    const hist = navHistory();
    if (nextIdx < 0 || nextIdx >= hist.length) return;
    setNavIndex(nextIdx);
    const entry = hist[nextIdx];
    if (entry.kind === "note") {
      openNote(entry.path, false);
    } else {
      const node = allItems().find((n) => n.rel_path === entry.path);
      if (node) openFile(node, false);
    }
  }

  function openSearchOverlay() {
    setSearchOpen(true);
    setSearchQuery("");
    setSearchIdx(0);
    requestAnimationFrame(() => searchInputRef?.focus());
  }

  const [extractedText, setExtractedText] = createSignal('');
  function openNewNoteComposer(folder = activeFolder()) {
    setExtractedText('');
    setViewingPhoneLive(false);
    setSelectedFile(null);
    setNewNoteFolder(folder);
    setNewNoteDraft("");
    setCanvasView("new-note");
    requestAnimationFrame(() => newNoteInputRef?.focus());
  }

  function openNewRecordingStudio(folder = activeFolder()) {
    setViewingPhoneLive(false);
    setSelectedFile(null);
    if (!isRecording() && !recStarting() && !isTranscribing()) setRecFolder(folder);
    setCanvasView("new-recording");
  }

  async function submitNewNoteComposer() {
    const raw = newNoteDraft().trim();
    const lines = raw.split(/\r?\n/);
    const firstLine = (lines[0] || "").replace(/^#+\s*/, "").trim();
    const title = firstLine || "Untitled Note";
    const folder = newNoteFolder();
    const res = await fetch("/api/notes", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ title, folder }),
    });
    if (res.ok) {
      const note = await res.json();
      if (lines.length > 1 || extractedText()) {
        const body = `# ${title}\n\n${extractedText() || lines.slice(1).join("\n").trim()}\n`;
        await fetch("/api/note", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ rel_path: note.rel_path, markdown: body }),
        });
      }
      if (folder) setExpandedFolders((prev) => ({ ...prev, [folder]: true }));
      await fetchNotes();
      await openNote(note.rel_path);
      setMode("edit");
      requestAnimationFrame(() => editorApi?.focus());
    }
  }

  const [editor, setEditor] = createSignal<MarkdownEditorApi>();
  const [raw, setRaw] = createSignal(false);
  const [focusMode, setFocusMode] = createSignal(false);
  const [quiet, setQuiet] = createSignal(false);
  const [stats, setStats] = createSignal(false);
  let options: HTMLDetailsElement | undefined;
  const title = createMemo(() => stripFrontmatter(markdown()).match(/^#\s+(.+)$/m)?.[1]?.trim()
    || currentPath()?.split('/').pop()?.replace(/\.md$/i, '') || 'Untitled');
  const wordCount = createMemo(() => (stats() || focusMode())
    ? stripFrontmatter(markdown()).match(/[\p{L}\p{N}]+(?:['’\-][\p{L}\p{N}]+)*/gu)?.length ?? 0 : 0);
  function toggleFocus() {
    const enabled = !focusMode();
    setFocusMode(enabled);
    setQuiet(enabled);
    postToNativeShell({ command: 'writing_focus', enabled });
    if (mode() === 'edit') editorApi?.focus();
  }
  createEffect(() => {
    if (canvasView() !== 'note' && focusMode()) toggleFocus();
  });
  const showingSource = () => mode() === 'edit' && raw();
  function toggleRaw() {
    setRaw(!showingSource());
    if (mode() === 'preview') toggleMode();
    else editorApi?.focus();
  }
  createEffect(() => {
    const view = editor()?.view;
    if (view) view.dispatch({ effects: liveMode.reconfigure(raw() ? [] : livePreview) });
  });
  function extractSelection() {
    const state = editorApi?.view.state;
    if (!state || state.selection.main.empty) return;
    const {from, to} = state.selection.main;
    openNewNoteComposer();
    setExtractedText(state.sliceDoc(from, to));
  }
  function previewClick(event: MouseEvent) {
    const target = event.target as HTMLElement;
    const wiki = target.closest<HTMLElement>('[data-wiki]')?.dataset.wiki;
    if (wiki) {
      event.preventDefault();
      const note = allItems().find(n => n.type === 'note' && [n.title,n.rel_path,n.name,n.name.replace(/\.md$/i,'')].includes(wiki));
      if (note) void openNote(note.rel_path);
      else { openSearchOverlay(); setSearchQuery(wiki); }
      return;
    }
    const number = Number(target.closest<HTMLElement>('[data-task-line]')?.dataset.taskLine);
    const view = editorApi?.view;
    if (!view || viewingPhoneLive() || !Number.isInteger(number) || number < 1 || number > view.state.doc.lines) return;
    const line = view.state.doc.line(number);
    const match = /^(?:\s*>\s*)*\s*(?:[-*+]|\d+[.)])\s+\[([ xX])\]/.exec(line.text);
    if (!match) return;
    const from = line.from + match[0].length - 2;
    view.dispatch({changes: {from, to: from + 1, insert: match[1] === ' ' ? 'x' : ' '}, userEvent: 'input'});
    void flushSave();
  }

  let workspace: HTMLElement | undefined;
  function toggleMode() {
    const next = mode() === "preview" ? "edit" : "preview";
    const pane = workspace;
    const editor = editorApi;
    const from = next === "edit" ? pane : editor?.scroller;
    const to = next === "edit" ? editor?.scroller : pane;
    // The preview and CodeMirror scroll independently. Preserve reading progress
    // even when a formula or a diagram makes their document heights differ.
    const progress = from ? from.scrollTop / Math.max(1, from.scrollHeight - from.clientHeight) : 0;
    if (next === "preview") void flushSave();
    setMode(next);
    if (pane) pane.scrollTop = 0;
    requestAnimationFrame(() => {
      if (mode() !== next || pane !== workspace || editor !== editorApi) return;
      if (next === "edit") editor?.focus();
      if (to) to.scrollTop = progress * (to.scrollHeight - to.clientHeight);
    });
  }

  function toggleFolder(relPath: string) {
    setExpandedFolders((prev) => ({ ...prev, [relPath]: !prev[relPath] }));
    setActiveFolder(relPath);
  }

    async function fetchNotes(q = query()) {
    try {
      const res = await fetch(`/api/tree?q=${encodeURIComponent(q)}`);
      if (!res.ok) return;
      const data = await res.json();
      const nodes: TreeNode[] = data.nodes || [];
      if (!q) setNoteIndex(flattenItems(nodes));
      setTreeNodes(nodes);
      if (!currentPath() && !selectedFile()) {
        const requestedOpen = new URLSearchParams(window.location.search).get("open");
        if (requestedOpen) {
          await openNote(requestedOpen);
        } else {
          const first = findFirstNote(nodes);
          if (first) openNote(first.rel_path);
        }
      }
    } catch {
      // offline
    }
  }

  async function pollPhoneLive() {
    try {
      const res = await fetch("/api/phone/live");
      if (!res.ok) return;
      const d = await res.json();
      if (!d.connected) {
        setPhoneConnected(false);
        return;
      }
      const wasRec = phoneRecording();
      setPhoneConnected(true);
      setPhoneRecording(Boolean(d.recording));
      setPhonePaused(Boolean(d.paused));
      setPhoneStatus(d.status || (d.recording ? "Recording on phone" : "Phone ready"));
      const lines: string[] = [
        `# 📱 Phone Live (${d.paused ? "Paused" : d.recording ? "Recording" : "Ready"})`,
        "",
      ];
      for (const seg of d.segments || []) {
        lines.push(`**${seg.speaker}**: ${seg.text}`);
        if (seg.translated) lines.push(`*→ ${seg.translated}*`);
        lines.push("");
      }
      if (d.partial) {
        lines.push(`*… ${d.partial}*`);
        if (d.partial_translation) lines.push(`*→ ${d.partial_translation}*`);
      }
      setPhoneMarkdown(lines.join("\n"));
      if (d.recording && !wasRec) {
        setViewingPhoneLive(true);
        setMode("preview");
      }
    } catch {
      setPhoneConnected(false);
    }
  }

  async function sendPhoneControl(action: "start" | "pause" | "resume" | "stop") {
    await fetch("/api/phone/control", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ action }),
    });
    if (action === "start") {
      setViewingPhoneLive(true);
      setMode("preview");
    }
    setTimeout(pollPhoneLive, 350);
  }

  async function openNote(relPath: string, recordHistory = true) {
    // Persist edits to the note we are leaving before the editor is reused
    // (awaited so a reload of the same note can't read stale content).
    await flushSave();
    setViewingPhoneLive(false);
    setSelectedFile(null);
    setCanvasView("note");
    const res = await fetch(`/api/note?path=${encodeURIComponent(relPath)}`);
    if (!res.ok) return;
    const note = await res.json();
    const sameNote = currentPath() === note.rel_path;
    setCurrentPath(note.rel_path);
    setCurrentIsVoice(Boolean(note.is_voice));
    setMarkdown(note.markdown || "");
    editorApi?.load(note.markdown || "", sameNote);
    setAudioPath(note.audio_rel_path || null);
    setRelabelSource(null);
    const parentDir = relPath.includes("/") ? relPath.slice(0, relPath.lastIndexOf("/")) : "";
    setActiveFolder(parentDir);
    if (recordHistory) pushNav("note", note.rel_path);
  }

  async function openFile(node: TreeNode, recordHistory = true) {
    setViewingPhoneLive(false);
    setSelectedFile(node);
    setCanvasView("file");
    setImgZoom(false);
    setSelectedFileText("");
    const parentDir = node.rel_path.includes("/") ? node.rel_path.slice(0, node.rel_path.lastIndexOf("/")) : "";
    setActiveFolder(parentDir);
    if (recordHistory) pushNav("file", node.rel_path);
    if (node.kind === "text") {
      try {
        const res = await fetch(`/api/file/${encodeFilePath(node.rel_path)}`);
        if (res.ok) setSelectedFileText(await res.text());
      } catch {
        setSelectedFileText("(Failed to load file)");
      }
    }
  }

  async function createFolder(parentFolder = activeFolder()) {
    const label = parentFolder ? `New subfolder in "${parentFolder}":` : "New folder name:";
    const name = window.prompt(label);
    if (!name || !name.trim()) return;
    const clean = name.trim().replace(/^\/+|\/+$/g, "");
    const rel = parentFolder ? `${parentFolder}/${clean}` : clean;
    const res = await fetch("/api/folder", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ rel_path: rel }),
    });
    if (res.ok) {
      setExpandedFolders((prev) => ({ ...prev, ...(parentFolder ? { [parentFolder]: true } : {}), [rel]: true }));
      setActiveFolder(rel);
      await fetchNotes();
    }
  }

  async function importFiles(files: FileList | File[], folder = activeFolder()) {
    const arr = Array.from(files);
    let lastNode: TreeNode | null = null;
    for (const file of arr) {
      const res = await fetch(
        `/api/import?name=${encodeURIComponent(file.name)}&folder=${encodeURIComponent(folder)}`,
        { method: "POST", body: file }
      );
      if (res.ok) {
        lastNode = await res.json();
      }
    }
    if (folder) {
      setExpandedFolders((prev) => ({ ...prev, [folder]: true }));
    }
    await fetchNotes();
    if (lastNode) {
      if (lastNode.type === "note") await openNote(lastNode.rel_path);
      else await openFile(lastNode);
    }
  }

  function triggerImportPicker(folder = activeFolder()) {
    importTargetFolder = folder;
    fileInputRef?.click();
  }

  async function renameNode(node: TreeNode) {
    const parent = node.rel_path.includes("/") ? node.rel_path.slice(0, node.rel_path.lastIndexOf("/")) : "";
    const nextName = window.prompt(`Rename "${node.name}" to:`, node.name);
    if (!nextName || !nextName.trim() || nextName.trim() === node.name) return;
    const newRel = parent ? `${parent}/${nextName.trim()}` : nextName.trim();
    const res = await fetch("/api/rename", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ old_path: node.rel_path, new_path: newRel }),
    });
    if (res.ok) {
      if (currentPath() === node.rel_path) setCurrentPath(newRel);
      if (selectedFile()?.rel_path === node.rel_path) setSelectedFile({ ...node, name: nextName.trim(), rel_path: newRel });
      await fetchNotes();
    }
  }

  function insertFileIntoNote(node: TreeNode) {
    const url = `/api/file/${encodeFilePath(node.rel_path)}`;
    const snippet = node.kind === "image" ? `\n![${node.name}](${url})\n` : `\n[${node.name}](${url})\n`;
    setSelectedFile(null);
    setMode("edit");
    requestAnimationFrame(() => insertSnippet(snippet));
  }

  function scheduleSave() {
    const p = currentPath();
    if (!p) return;
    pendingSavePath = p;
    clearTimeout(saveTimer);
    saveTimer = window.setTimeout(flushSave, 450);
  }

  /** Write the pending edit (if any) to the note it was made in, right now. */
  function flushSave(): Promise<void> {
    clearTimeout(saveTimer);
    saveTimer = undefined;
    const p = pendingSavePath;
    if (!p || !editorApi) return Promise.resolve();
    pendingSavePath = null;
    const md = editorApi.getDoc();
    if (currentPath() === p) setMarkdown(md);
    return saveNote(p, md);
  }

  // Any switch to preview (toolbar, shortcut, phone live…) renders the latest text.
  createEffect(() => {
    if (mode() === "preview") void flushSave();
  });

  function discardPendingSave(relPath: string) {
    if (pendingSavePath && (pendingSavePath === relPath || pendingSavePath.startsWith(`${relPath}/`))) {
      clearTimeout(saveTimer);
      pendingSavePath = null;
    }
  }

  function patchTreeNote(nodes: TreeNode[], note: TreeNode): TreeNode[] {
    let changed = false;
    const next = nodes.map((n) => {
      if (n.type === "note" && n.rel_path === note.rel_path) {
        changed = true;
        return { ...n, title: note.title, preview: note.preview, updated_at: note.updated_at, synced: note.synced };
      }
      if (n.children) {
        const kids = patchTreeNote(n.children, note);
        if (kids !== n.children) {
          changed = true;
          return { ...n, children: kids };
        }
      }
      return n;
    });
    return changed ? next : nodes;
  }

  async function saveNote(relPath: string, md: string) {
    setSyncText("○ Syncing to thomas/scribe...");
    try {
      const res = await fetch("/api/note", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ rel_path: relPath, markdown: md }),
      });
      if (res.ok) {
        const note = await res.json();
        setSyncText("● Saved · syncing to thomas/scribe");
        // Update just this row (title/preview) instead of reloading the whole tree.
        setTreeNodes((prev) => patchTreeNote(prev, { ...note, type: "note", name: note.rel_path.split("/").pop() }));
      } else {
        setSyncText("✕ Save failed");
      }
    } catch {
      setSyncText("✕ Save failed (offline)");
    }
  }

  async function createNote(folder = activeFolder()) {
    const res = await fetch("/api/notes", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ title: "Untitled Note", folder }),
    });
    if (res.ok) {
      const note = await res.json();
      if (folder) setExpandedFolders((prev) => ({ ...prev, [folder]: true }));
      await fetchNotes();
      await openNote(note.rel_path);
      setMode("edit");
      requestAnimationFrame(() => editorApi?.focus());
    }
  }

  async function triggerSync() {
    setSyncText("↻ Syncing thomas/scribe...");
    const res = await fetch("/api/sync", { method: "POST", body: "{}" });
    if (res.ok) {
      const d = await res.json();
      setSyncText(`● ${d.bank}/${d.folder} (↑${d.synced} ↓${d.pulled ?? 0})`);
      fetchNotes();
    }
  }

  async function deleteNoteByPath(relPath: string) {
    discardPendingSave(relPath);
    await fetch(`/api/path?path=${encodeURIComponent(relPath)}`, { method: "DELETE" });
    if (currentPath() === relPath || (currentPath() || "").startsWith(`${relPath}/`)) {
      setCurrentPath(null);
      setCurrentIsVoice(false);
      setMarkdown("");
      editorApi?.load("");
      setAudioPath(null);
    }
    if (selectedFile()?.rel_path === relPath || (selectedFile()?.rel_path || "").startsWith(`${relPath}/`)) {
      setSelectedFile(null);
    }
    if (activeFolder() === relPath) setActiveFolder("");
    await fetchNotes();
  }

  async function deleteSelectedPaths(paths: string[]) {
    if (paths.length === 0) return;
    for (const relPath of paths) {
      discardPendingSave(relPath);
      await fetch(`/api/path?path=${encodeURIComponent(relPath)}`, { method: "DELETE" });
      if (currentPath() === relPath || (currentPath() || "").startsWith(`${relPath}/`)) {
        setCurrentPath(null);
        setCurrentIsVoice(false);
        setMarkdown("");
        editorApi?.load("");
        setAudioPath(null);
      }
      if (selectedFile()?.rel_path === relPath || (selectedFile()?.rel_path || "").startsWith(`${relPath}/`)) {
        setSelectedFile(null);
      }
      if (activeFolder() === relPath) setActiveFolder("");
    }
    setMultiSelected([]);
    setCutTargets((prev) => prev.filter((p) => !paths.includes(p)));
    await fetchNotes();
  }

  async function movePathsToFolder(paths: string[], destFolder: string) {
    if (paths.length === 0) return;
    const cleanDest = destFolder.replace(/^\/+|\/+$/g, "");
    for (const oldRel of paths) {
      const baseName = oldRel.includes("/") ? oldRel.slice(oldRel.lastIndexOf("/") + 1) : oldRel;
      const newRel = cleanDest ? `${cleanDest}/${baseName}` : baseName;
      if (newRel === oldRel) continue;
      const res = await fetch("/api/rename", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ old_path: oldRel, new_path: newRel }),
      });
      if (res.ok) {
        if (currentPath() === oldRel) setCurrentPath(newRel);
        if (selectedFile()?.rel_path === oldRel) {
          const cur = selectedFile()!;
          setSelectedFile({ ...cur, rel_path: newRel });
        }
      }
    }
    if (cleanDest) {
      setExpandedFolders((prev) => ({ ...prev, [cleanDest]: true }));
    }
    setMultiSelected([]);
    setCutTargets([]);
    await fetchNotes();
  }

  function handleTreeLeafClick(e: MouseEvent, node: TreeNode) {
    setCtxMenu(null);
    setCtxMoveOpen(false);
    const primary = selectedFile()?.rel_path ?? currentPath();
    const isShift = e.shiftKey;
    const isToggle = e.metaKey || e.ctrlKey;

    if (isShift) {
      e.preventDefault();
      const visible = visibleSelectablePaths();
      const rowIdx = visible.indexOf(node.rel_path);
      if (rowIdx === -1) return;
      const anchor = anchorTarget() ?? primary;
      const foundAnchorIdx = anchor ? visible.indexOf(anchor) : -1;
      const anchorIdx = foundAnchorIdx >= 0 ? foundAnchorIdx : rowIdx;
      const lo = Math.min(anchorIdx, rowIdx);
      const hi = Math.max(anchorIdx, rowIdx);
      const next = isToggle ? [...multiSelected()] : [];
      for (let i = lo; i <= hi; i++) {
        const p = visible[i];
        if (p && !next.includes(p)) next.push(p);
      }
      setMultiSelected(next);
      setAnchorTarget(anchor ?? node.rel_path);
      return;
    }

    if (isToggle) {
      e.preventDefault();
      const cur = multiSelected();
      const base = cur.length > 0 ? cur : primary ? [primary] : [];
      const next = base.includes(node.rel_path)
        ? base.filter((p) => p !== node.rel_path)
        : [...base, node.rel_path];
      setMultiSelected(next);
      setAnchorTarget(node.rel_path);
      return;
    }

    setMultiSelected([]);
    setAnchorTarget(node.rel_path);
    if (node.type === "note") openNote(node.rel_path);
    else openFile(node);
  }

  async function toggleRecording() {
    if (isTranscribing() || recStarting()) return;
    setRecError("");
    if (!isRecording()) {
      if (!recMic() && !recSys()) return;
      setRecStarting(true);
      try {
        const res = await fetch("/api/record/start", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ mic: recMic(), system_audio: recSys() }),
        });
        const status = await res.json();
        if (!res.ok || !status.recording) throw new Error(status.error || "Recorder unavailable");
        setIsRecording(true);
        setRecElapsed(Math.floor(status.elapsed_secs || 0));
        clearInterval(recTimer);
        recTimer = window.setInterval(() => setRecElapsed((s) => s + 1), 1000);
      } catch (error) {
        setRecError(`Could not start recording: ${error}`);
      } finally {
        setRecStarting(false);
      }
    } else {
      clearInterval(recTimer);
      setIsRecording(false);
      setIsTranscribing(true);
      let saved = "";
      try {
        const res = await fetch("/api/record/stop", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ folder: recFolder() }),
        });
        const note = await res.json();
        if (!res.ok || !note.rel_path) throw new Error(note.error || "Missing recording path");
        saved = note.rel_path;
        setSavedRecording(saved);
        postToNativeShell({ command: "vault_changed", reveal: saved });
        const parts = saved.split("/").slice(0, -1);
        setExpandedFolders(prev => ({ ...prev, ...Object.fromEntries(parts.map((_, i) => [parts.slice(0, i + 1).join("/"), true])) }));
        await openNote(saved);
        if (currentPath() !== saved) throw new Error("Could not open recording");
        setMode("preview");
        await fetchNotes();
      } catch (error) {
        setRecError(saved ? `Saved locally · ${saved}. ${error}` : `Recording save not confirmed: ${error}`);
      } finally {
        setIsTranscribing(false);
      }
    }
  }

  createEffect(() => {
    currentPath(); canvasView(); viewingPhoneLive();
    setCopilotContext(n => n + 1);
    setChatTarget('');
    setMention(undefined);
    setCopilotReview(undefined);
    setCopilotNotice("");
  });

  function copilotRange(): CopilotRange | undefined {
    const state = editorApi?.view.state;
    if (!state || state.readOnly || !currentPath() || viewingPhoneLive() || canvasView() !== "note" ||
        mode() !== "edit" || state.selection.ranges.length !== 1) return;
    const { from, to } = state.selection.main;
    // Remember document identity without retaining entire notes in the transcript.
    const revision = copilotRevisions.get(state.doc) ?? ++nextRevision;
    copilotRevisions.set(state.doc, revision);
    return { context: copilotContext(), revision, from, to, text: state.sliceDoc(from, to) };
  }

  function matchesRange(target: CopilotRange, now = copilotRange()) {
    return now && now.context === target.context && now.revision === target.revision &&
      now.from === target.from && now.to === target.to && now.text === target.text;
  }

  function askSelection(prompt: string) {
    setCopilotOpen(true);
    // A slash command has no passage. Don't silently widen the scope of
    // an existing read-only draft, or of an explicit selection action.
    if (prompt || copilotRange()?.text.trim()) setSelectionOnly(true);
    else if (!copilotInput()) setSelectionOnly(false);
    if (copilotBusy()) return setCopilotNotice("Wait for the current reply, then try again.");
    if (!prompt.trim()) {
      requestAnimationFrame(() => copilotInputRef?.focus());
      return;
    }
    void sendCopilot(prompt, true);
  }

  async function sendCopilot(prompt = copilotInput(), only = selectionOnly()) {
    const q = prompt.trim();
    if (!q || copilotBusy()) return;
    const selection = only ? copilotRange() : undefined;
    if (only && !selection?.text.trim()) return setCopilotNotice("Select text in Edit mode first.");
    const context = copilotContext();
    const target = only ? '' : chatTarget();
    const path = target || (viewingPhoneLive() || canvasView() !== 'note' ? null : currentPath());
    const content = target ? `${q}\n\n@${target}` : q;
    const doc = editorApi?.view.state.doc;
    const next: CopilotMsg[] = [...copilotMsgs(), { role: "user", content, context, selection }];
    setMention(undefined);
    setCopilotMsgs(next);
    if (prompt === copilotInput()) setCopilotInput("");
    setCopilotNotice("");
    setCopilotReview(undefined);
    setCopilotBusy(true);
    try {
      if (!only) await flushSave();
      if (context !== copilotContext()) throw new Error("Note changed before sending.");
      const res = await fetch(only ? "/api/copilot/selection" : "/api/copilot/chat", {
        method: "POST", redirect: "error",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(only ? { prompt: q, selection: selection!.text } : {
          messages: next.filter(m => !m.selection && !m.error && m.context === context)
            .map(({ role, content }) => ({ role, content })),
          current_path: path,
        }),
      });
      if (only && [404, 405, 501].includes(res.status)) throw new Error("Update the daemon for read-only selection prompts.");
      const data = await res.json();
      if (!res.ok) throw new Error(data.error || data.reply || `Request failed (${res.status})`);
      if (only && (data.readonly !== true || data.updated_path || data.created_path || data.tool_calls?.length || !data.reply?.trim()))
        throw new Error("Read-only reply unavailable. Update the daemon.");
      setCopilotMsgs([...next, { role: "assistant", content: data.reply || "Done.", context, selection, tools: data.tool_calls }]);
      if (only) {
        if (!matchesRange(selection!)) setCopilotNotice("Selection changed. Copy the reply or ask again.");
        return;
      }
      if (data.updated_path) setCopilotUndo({ path: data.updated_path, token: data.undo_token });
      if (data.updated_path || data.created_path) {
        await fetchNotes();
        if (context === copilotContext() && doc === editorApi?.view.state.doc) {
          await openNote(data.created_path || data.updated_path, !!data.created_path);
        } else setCopilotNotice("Copilot changed a note on disk. Your current editor was left untouched.");
      }
    } catch (e) {
      setCopilotMsgs([...next, { role: "assistant", content: String(e), context, selection, error: true }]);
    } finally {
      setCopilotBusy(false);
    }
  }

  async function undoCopilotEdit() {
    const edit = copilotUndo();
    if (!edit || copilotBusy() || edit.path !== currentPath()) return;
    const context = copilotContext();
    const doc = editorApi?.view.state.doc;
    setCopilotBusy(true);
    try {
      await flushSave();
      if (context !== copilotContext() || doc !== editorApi?.view.state.doc) return;
      const res = await fetch("/api/copilot/undo", { method: "POST", body: JSON.stringify({ token: edit.token }) });
      const d = await res.json();
      if (!res.ok || !d.ok) throw new Error(d.error || "Undo failed.");
      setCopilotUndo(undefined);
      if (context === copilotContext() && doc === editorApi?.view.state.doc && edit.path === d.rel_path)
        await openNote(edit.path, false);
    } catch (e) { setCopilotNotice(String(e)); }
    finally { setCopilotBusy(false); }
  }

  async function copyCopilot(text: string) {
    try { await navigator.clipboard.writeText(text); setCopilotNotice("Copied Markdown."); }
    catch { setCopilotNotice("Clipboard unavailable. Select the reply and copy manually."); }
  }

  function applyCopilot(message: CopilotMsg, action: "insert" | "review" | "confirm") {
    const range = copilotRange();
    const review = copilotReview();
    setCopilotReview(undefined);
    if (!range || !editorApi) return setCopilotNotice("Open the note in Edit mode first.");
    if (message.context !== range.context || (message.selection && !matchesRange(message.selection, range)) ||
        (action === "confirm" && (review?.message !== message || !matchesRange(review.target, range))))
      return setCopilotNotice("Note or selection changed. Copy the reply or ask again.");
    if (action === "review") {
      if (!range.text) return setCopilotNotice("Select the text to replace first.");
      setCopilotNotice("");
      setCopilotReview({ target: range, message });
      return;
    }
    const insert = message.content.replace(/\r\n?/g, "\n");
    const from = action === "insert" ? range.to : range.from;
    editorApi.view.dispatch({ changes: { from, to: range.to, insert }, selection: { anchor: from + insert.length },
      annotations: isolateHistory.of("full"), userEvent: "input.copilot", scrollIntoView: true });
    editorApi.focus();
    setCopilotNotice("Applied. Use the editor’s Undo to revert.");
  }

  function insertSnippet(snippet: string) {
    // Goes through CodeMirror as a normal edit, so Ctrl+Z undoes it.
    editorApi?.insert(snippet);
  }

  function closeCopilot() {
    setCopilotReview(undefined);
    setCopilotOpen(false);
    if (canvasView() === 'note' && mode() === 'edit') editorApi?.focus();
  }

  function toggleCopilot() {
    if (copilotOpen() && !focusMode()) return closeCopilot();
    if (focusMode()) toggleFocus();
    setCopilotOpen(true);
    requestAnimationFrame(() => copilotInputRef?.focus());
  }

  async function applySpeakerLabel() {
    const fromLabel = relabelSource();
    const toLabel = relabelTarget().trim();
    if (!fromLabel || !toLabel) return;
    const res = await fetch("/api/voiceprints/apply", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        from_label: fromLabel,
        to_label: toLabel,
        rel_path: currentPath(),
      }),
    });
    if (res.ok) {
      setRelabelSource(null);
      setRelabelTarget("");
      const cur = currentPath();
      if (cur) await openNote(cur);
      await fetchNotes();
    }
  }

  const postToNativeShell = (payload: Record<string, unknown>) => {
    try {
      const wk = (window as unknown as {
        webkit?: { messageHandlers?: { leanuiNative?: { postMessage?: (m: string) => void } } };
      }).webkit;
      wk?.messageHandlers?.leanuiNative?.postMessage?.(JSON.stringify(payload));
    } catch {
      // running standalone in browser
    }
  };

  createEffect(() => {
    postToNativeShell({
      command: "scribe_state",
      path: selectedFile()?.rel_path || currentPath() || "",
      view: canvasView(),
      canBack: navIndex() > 0,
      canForward: navIndex() >= 0 && navIndex() + 1 < navHistory().length,
      recording: isRecording() || phoneRecording(),
      phoneConnected: phoneConnected(),
      theme: theme(),
    });
  });

  onMount(() => {
    const win = window as unknown as Record<string, unknown>;
    const params = new URLSearchParams(window.location.search);
    if (win.__SCRIBE_NATIVE_SHELL__ || params.get("native") === "1") {
      document.documentElement.dataset.nativeShell = "true";
    }
    const urlTheme = params.get("theme");
    if (urlTheme === "light" || urlTheme === "dark") {
      setTheme(urlTheme);
    } else if (win.__SCRIBE_INITIAL_THEME__ === "light" || win.__SCRIBE_INITIAL_THEME__ === "dark") {
      setTheme(win.__SCRIBE_INITIAL_THEME__ as "dark" | "light");
    }
    win.__SCRIBE_SET_THEME__ = (t: "dark" | "light") => setTheme(t);
    const mq = window.matchMedia?.("(prefers-color-scheme: light)");
    const onSchemeChange = (e: MediaQueryListEvent) => setTheme(e.matches ? "light" : "dark");
    mq?.addEventListener?.("change", onSchemeChange);
    onCleanup(() => mq?.removeEventListener?.("change", onSchemeChange));
    win.__SCRIBE_NEW_NOTE__ = (folder?: string) => openNewNoteComposer(typeof folder === "string" ? folder : activeFolder());
    win.__SCRIBE_NEW_RECORDING__ = (folder?: string) => openNewRecordingStudio(typeof folder === "string" ? folder : activeFolder());
    win.__SCRIBE_IMPORT_PICKER__ = (folder?: string) => triggerImportPicker(typeof folder === "string" ? folder : activeFolder());
    win.__SCRIBE_OPEN_PHONE_LIVE__ = () => {
      setViewingPhoneLive(true);
      setSelectedFile(null);
      setCanvasView("phone-live");
      setMode("preview");
    };
    win.__SCRIBE_NAV_HISTORY__ = (delta: -1 | 1) => navigateHistory(delta);
    win.__SCRIBE_RELOAD_TREE__ = async () => {
      await fetchNotes(query());
      const cur = currentPath();
      if (cur && canvasView() === "note") {
        await openNote(cur, false);
      }
    };
    win.__SCRIBE_OPEN_PATH__ = async (relPath: string, kind?: "note" | "file") => {
      if (!relPath) return;
      if (kind === "note" || (!kind && relPath.toLowerCase().endsWith(".md"))) {
        await openNote(relPath, true);
        return;
      }
      let target = allItems().find((n) => n.rel_path === relPath);
      if (!target) {
        await fetchNotes("");
        target = allItems().find((n) => n.rel_path === relPath);
      }
      if (target) {
        if (target.type === "note") await openNote(target.rel_path, true);
        else await openFile(target, true);
      } else {
        await openNote(relPath, true);
      }
    };
    win.__SCRIBE_TOGGLE_MODE__ = toggleMode;
    const toggleSidebar = () => {
      if (document.documentElement.dataset.nativeShell === "true") {
        postToNativeShell({ command: "toggle_sidebar" });
      } else {
        setSidebarOpen((v) => !v);
      }
    };
    win.__SCRIBE_TOGGLE_SIDEBAR__ = toggleSidebar;
    win.__SCRIBE_TOGGLE_COPILOT__ = toggleCopilot;
    win.__SCRIBE_OPEN_SEARCH__ = openSearchOverlay;
    win.__SCRIBE_FOCUS_SEARCH__ = openSearchOverlay;
    win.__SCRIBE_FILTER__ = (q: string) => {
      setQuery(q);
      fetchNotes(q);
    };

    const closeOptions = (e: Event) => {
      if (options?.open && !options.contains(e.target as Node)) options.open = false;
    };
    document.addEventListener('pointerdown', closeOptions, true);
    onCleanup(() => document.removeEventListener('pointerdown', closeOptions, true));
    // Capture before CodeMirror's Mod-/ comment binding can consume the key.
    const focusShortcut = (e: KeyboardEvent) => {
      if (e.defaultPrevented || e.isComposing || !(e.ctrlKey || e.metaKey) || canvasView() !== 'note') return;
      if (e.key === '/' && !e.altKey && currentPath() && !viewingPhoneLive()) {
        e.preventDefault();
        e.stopPropagation();
        if (!e.repeat) toggleRaw();
      } else if (e.shiftKey && e.key.toLowerCase() === 'd') {
        e.preventDefault();
        e.stopPropagation();
        if (!e.repeat) toggleFocus();
      }
    };
    window.addEventListener('keydown', focusShortcut, true);
    onCleanup(() => window.removeEventListener('keydown', focusShortcut, true));
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.defaultPrevented || e.isComposing) return;
      if (e.key === 'Escape' && e.target instanceof Element && e.target.closest('.copilot-pane')) {
        e.preventDefault();
        if (copilotReview()) { setCopilotReview(undefined); copilotInputRef?.focus(); }
        else closeCopilot();
        return;
      }
      if (e.key === 'Escape' && options?.open) { options.open = false; return; }
      if (e.key === 'Escape' && focusMode() && !searchOpen()) {
        e.preventDefault(); toggleFocus(); return;
      }
      if (e.key === "Escape" && searchOpen()) {
        e.preventDefault();
        setSearchOpen(false);
        return;
      }
      if (e.key === "Escape" && (ctxMenu() || multiSelected().length > 0 || cutTargets().length > 0)) {
        e.preventDefault();
        setCtxMenu(null);
        setCtxMoveOpen(false);
        setMultiSelected([]);
        setCutTargets([]);
        return;
      }
      // CodeMirror already handled this key (e.g. Ctrl+F opens its in-note search).
      if (e.defaultPrevented) return;
      const mod = e.metaKey || e.ctrlKey;
      if (mod && e.key.toLowerCase() === "b") {
        e.preventDefault();
        if (focusMode()) toggleFocus();
        else toggleSidebar();
      } else if (mod && e.key.toLowerCase() === "k") {
        e.preventDefault();
        toggleCopilot();
      } else if (mod && e.key.toLowerCase() === "f") {
        e.preventDefault();
        openSearchOverlay();
      } else if (mod && e.key.toLowerCase() === "n") {
        e.preventDefault();
        openNewNoteComposer();
      } else if (mod && e.key.toLowerCase() === "r") {
        e.preventDefault();
        openNewRecordingStudio();
      } else if (mod && e.key.toLowerCase() === "i") {
        e.preventDefault();
        triggerImportPicker(activeFolder());
      }
    };
    // A background pull can finish after the native sidebar's startup scan.
    // Refresh only the indexes so an open draft and its undo history survive.
    let revision = 0;
    const syncTimer = window.setInterval(async () => {
      try {
        const response = await fetch("/api/health");
        if (!response.ok) return;
        const next = (await response.json()).tree_revision;
        if (typeof next !== "number" || next === revision) return;
        revision = next;
        postToNativeShell({ command: "vault_changed" });
        await fetchNotes();
      } catch { /* daemon restarting */ }
    }, 5000);
    const phoneTimer = window.setInterval(pollPhoneLive, 1000);
    window.addEventListener("keydown", onKeyDown);
    const onBeforeUnload = () => void flushSave();
    window.addEventListener("beforeunload", onBeforeUnload);
    onCleanup(() => {
      window.removeEventListener("beforeunload", onBeforeUnload);
      window.removeEventListener("keydown", onKeyDown);
      clearInterval(recTimer);
      clearInterval(phoneTimer);
      clearInterval(syncTimer);
    });

    fetchNotes();
    pollPhoneLive();
  });

  function NodeIcon(props: { node: TreeNode; expanded?: boolean }) {
    if (props.node.type === "folder") {
      return (
        <span class={"tree-icon folder-icon" + (props.expanded ? " open" : "")}>
          <Show
            when={props.expanded}
            fallback={
              <svg width="15" height="15" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round">
                <path d="M2 4.5C2 3.67 2.67 3 3.5 3H6.1L7.5 4.5H12.5C13.33 4.5 14 5.17 14 6V11.5C14 12.33 13.33 13 12.5 13H3.5C2.67 13 2 12.33 2 11.5V4.5Z" />
              </svg>
            }
          >
            <svg width="15" height="15" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round">
              <path d="M2 4.5C2 3.67 2.67 3 3.5 3H6.1L7.5 4.5H12.5C13.33 4.5 14 5.17 14 6V6.8H3.8L2.2 12.2C2.07 11.98 2 11.75 2 11.5V4.5Z" />
              <path d="M2.4 12.4L3.8 7H14L12.7 12.2C12.56 12.67 12.13 13 11.64 13H3.3C2.8 13 2.38 12.75 2.4 12.4Z" />
            </svg>
          </Show>
        </span>
      );
    }
    if (props.node.type === "note") {
      if (props.node.is_voice) {
        return (
          <span class="tree-icon voice-icon">
            <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round">
              <line x1="3" y1="6.5" x2="3" y2="9.5" />
              <line x1="6.3" y1="4" x2="6.3" y2="12" />
              <line x1="9.7" y1="2.8" x2="9.7" y2="13.2" />
              <line x1="13" y1="6" x2="13" y2="10" />
            </svg>
          </span>
        );
      }
      return (
        <span class="tree-icon note-icon">
          <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round">
            <path d="M4 2.5H9.5L12.5 5.5V13.5H4V2.5Z" />
            <path d="M9.5 2.5V5.5H12.5" />
            <line x1="6" y1="8.2" x2="10.5" y2="8.2" />
            <line x1="6" y1="10.8" x2="9.2" y2="10.8" />
          </svg>
        </span>
      );
    }
    if (props.node.kind === "image") {
      return (
        <span class="tree-icon img-icon">
          <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round">
            <rect x="2.5" y="3" width="11" height="10" rx="1.6" />
            <circle cx="6" cy="6.5" r="1" />
            <path d="M3 11.5L6.5 8.2L9 10.5L11 8.8L13.5 11.5" />
          </svg>
        </span>
      );
    }
    if (props.node.kind === "pdf") {
      return (
        <span class="tree-icon pdf-icon">
          <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round">
            <path d="M4 2.5H9.5L12.5 5.5V13.5H4V2.5Z" />
            <path d="M9.5 2.5V5.5H12.5" />
            <path d="M6 10.5C6.8 9.2 8.2 7.8 9.8 7.8C10.5 7.8 10.8 8.3 10.3 8.9C9.7 9.5 7.8 9.6 6.2 10.5" />
          </svg>
        </span>
      );
    }
    return (
      <span class="tree-icon file-icon">
        <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round">
          <path d="M4 2.5H9.5L12.5 5.5V13.5H4V2.5Z" />
          <path d="M9.5 2.5V5.5H12.5" />
        </svg>
      </span>
    );
  }

  function TreeBranch(props: { nodes: TreeNode[]; depth: number }) {
    return (
      <div class={props.depth > 0 ? "orb-tree-children" : "orb-tree-root"}>
        <For each={props.nodes}>
          {(node) => {
            const isOpen = () => Boolean(expandedFolders()[node.rel_path] || query().trim());
            return (
              <div class={"orb-tree-node" + (props.depth > 0 ? " has-branch" : "")}>
                <Show
                  when={node.type === "folder"}
                  fallback={
                    <div
                      class={
                        "orb-tree-row" +
                        ((node.type === "note" && !selectedFile() && node.rel_path === currentPath()) ||
                        (node.type === "file" && selectedFile()?.rel_path === node.rel_path)
                          ? " active"
                          : "") +
                        (multiSelected().includes(node.rel_path) ? " multi-selected" : "") +
                        (cutTargets().includes(node.rel_path) ? " is-cut" : "")
                      }
                      onMouseDown={(e) => {
                        if (e.shiftKey) e.preventDefault();
                      }}
                      onClick={(e) => handleTreeLeafClick(e, node)}
                      onContextMenu={(e) => {
                        e.preventDefault();
                        if (multiSelected().length > 0 && !multiSelected().includes(node.rel_path)) {
                          setMultiSelected([]);
                        }
                        setCtxMoveOpen(false);
                        setCtxMenu({ x: e.clientX, y: e.clientY, node });
                      }}
                    >
                      <NodeIcon node={node} />
                      <span class="tree-label">{node.title || node.name}</span>
                    </div>
                  }
                >
                  <div
                    class={"orb-tree-row folder-row" + (activeFolder() === node.rel_path ? " folder-active" : "")}
                    onClick={(e) => {
                      setCtxMenu(null);
                      setCtxMoveOpen(false);
                      if (!e.shiftKey && !e.metaKey && !e.ctrlKey && multiSelected().length > 0) {
                        setMultiSelected([]);
                      }
                      toggleFolder(node.rel_path);
                    }}
                    onContextMenu={(e) => {
                      e.preventDefault();
                      setCtxMoveOpen(false);
                      setCtxMenu({ x: e.clientX, y: e.clientY, node });
                    }}
                  >
                    <NodeIcon node={node} expanded={isOpen()} />
                    <span class="tree-label">{node.name}</span>
                    <button
                      class="orb-folder-add"
                      title={`New note in ${node.name}`}
                      onClick={(e) => {
                        e.stopPropagation();
                        openNewNoteComposer(node.rel_path);
                      }}
                    >
                      +
                    </button>
                  </div>
                  <Show when={isOpen() && (node.children || []).length > 0}>
                    <TreeBranch nodes={node.children || []} depth={props.depth + 1} />
                  </Show>
                </Show>
              </div>
            );
          }}
        </For>
      </div>
    );
  }

  function FolderPicker(props: { value: string; onChange: (v: string) => void }) {
    return (
      <div class="orb-dropdown" onClick={(e) => e.stopPropagation()}>
        <button
          class="orb-dropdown-trigger"
          onClick={() => setFolderMenuOpen((v) => !v)}
        >
          <svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4">
            <path d="M2 4.5C2 3.67 2.67 3 3.5 3H6.2L7.6 4.5H12.5C13.33 4.5 14 5.17 14 6V11.5C14 12.33 13.33 13 12.5 13H3.5C2.67 13 2 12.33 2 11.5V4.5Z" />
          </svg>
          <span>{props.value || "Notes"}</span>
          <span class="orb-dropdown-caret">⌄</span>
        </button>
        <Show when={folderMenuOpen()}>
          <div class="orb-dropdown-menu">
            <button
              class={"orb-dropdown-item" + (props.value === "" ? " active" : "")}
              onClick={() => {
                props.onChange("");
                setFolderMenuOpen(false);
              }}
            >
              <span>Notes (Root)</span>
            </button>
            <For each={allFolders()}>
              {(f) => (
                <button
                  class={"orb-dropdown-item" + (props.value === f ? " active" : "")}
                  onClick={() => {
                    props.onChange(f);
                    setFolderMenuOpen(false);
                  }}
                >
                  <span>{f}</span>
                </button>
              )}
            </For>
          </div>
        </Show>
      </div>
    );
  }

  return (
    <div
      class="scribe-shell" classList={{writing: focusMode(), quiet: quiet()}}
      onPointerMove={() => { if (quiet()) setQuiet(false); }}
      onClick={() => {
        setCtxMenu(null);
        setFolderMenuOpen(false);
      }}
    >
      <input
        ref={fileInputRef}
        type="file"
        multiple
        style="display:none;"
        onChange={(e) => {
          const files = e.currentTarget.files;
          if (files && files.length > 0) {
            importFiles(files, importTargetFolder);
          }
          e.currentTarget.value = "";
        }}
      />
      <Show when={sidebarOpen() && !focusMode()}>
      <aside
        class={"note-rail" + (dragOverRail() ? " drag-over" : "")}
        onDragOver={(e) => {
          e.preventDefault();
          setDragOverRail(true);
        }}
        onDragLeave={() => setDragOverRail(false)}
        onDrop={(e) => {
          e.preventDefault();
          setDragOverRail(false);
          if (e.dataTransfer?.files && e.dataTransfer.files.length > 0) {
            importFiles(e.dataTransfer.files, activeFolder());
          }
        }}
      >
        <div class="orb-rail-topbar">
          <div class="orb-rail-top-group">
            <button class="orb-icon-btn" onClick={() => setSidebarOpen(false)} title="Hide Sidebar (⌘B)">
              <svg width="15" height="15" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35">
                <rect x="2" y="2.5" width="12" height="11" rx="2" />
                <line x1="6" y1="2.5" x2="6" y2="13.5" />
              </svg>
            </button>
            <button class="orb-icon-btn" onClick={openSearchOverlay} title="Search (⌘⇧F)">
              <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.45">
                <circle cx="7" cy="7" r="4.5" />
                <line x1="10.4" y1="10.4" x2="13.8" y2="13.8" />
              </svg>
            </button>
          </div>
          <div class="orb-rail-top-group">
            <button
              class="orb-icon-btn"
              disabled={navIndex() <= 0}
              onClick={() => navigateHistory(-1)}
              title="Back"
            >
              ←
            </button>
            <button
              class="orb-icon-btn"
              disabled={navIndex() >= navHistory().length - 1}
              onClick={() => navigateHistory(1)}
              title="Forward"
            >
              →
            </button>
          </div>
        </div>

        <nav class="orb-rail-nav">
          <button
            class={"orb-nav-row" + (canvasView() === "new-note" ? " active" : "")}
            onClick={() => openNewNoteComposer(activeFolder())}
          >
            <span class="orb-nav-icon">
              <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4">
                <path d="M11.5 2.5L13.5 4.5L5.5 12.5H3.5V10.5L11.5 2.5Z" />
              </svg>
            </span>
            <span class="orb-nav-label">New Note</span>
            <span class="orb-nav-kbd">⌘N</span>
          </button>
          <button
            class={"orb-nav-row" + (canvasView() === "new-recording" || isRecording() ? " active" : "")}
            onClick={() => openNewRecordingStudio(activeFolder())}
          >
            <span class={"orb-nav-icon" + (isRecording() ? " live-dot" : "")}>
              <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4">
                <rect x="6" y="2" width="4" height="7" rx="2" />
                <path d="M3.5 7.5C3.5 10 5.5 12 8 12C10.5 12 12.5 10 12.5 7.5" />
                <line x1="8" y1="12" x2="8" y2="14.2" />
              </svg>
            </span>
            <span class="orb-nav-label">
              {isRecording() ? `Recording · ${formatTimer(recElapsed())}` : "New Recording"}
            </span>
            <span class="orb-nav-kbd">⌘R</span>
          </button>
          <button
            class="orb-nav-row"
            onClick={() => triggerImportPicker(activeFolder())}
          >
            <span class="orb-nav-icon">
              <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4">
                <path d="M8 10.5V3M5 5.8L8 2.8L11 5.8" />
                <path d="M2.5 10.5V12.5C2.5 13.05 2.95 13.5 3.5 13.5H12.5C13.05 13.5 13.5 13.05 13.5 12.5V10.5" />
              </svg>
            </span>
            <span class="orb-nav-label">Import File</span>
            <span class="orb-nav-kbd">⌘I</span>
          </button>
          <Show when={phoneConnected()}>
            <button
              class={"orb-nav-row" + (viewingPhoneLive() ? " active" : "")}
              onClick={() => {
                setViewingPhoneLive(true);
                setSelectedFile(null);
                setCanvasView("phone-live");
                setMode("preview");
              }}
            >
              <span class={"orb-nav-icon" + (phoneRecording() ? " live-dot" : "")}>●</span>
              <span class="orb-nav-label">
                Phone Live {phoneRecording() ? (phonePaused() ? "· Paused" : "· Live") : ""}
              </span>
            </button>
          </Show>
        </nav>

        <div class="orb-section-header">
          <span
            class="orb-section-title"
            title="Click to select root directory"
            onClick={() => setActiveFolder("")}
          >
            Notes
          </span>
          <button class="orb-icon-btn" onClick={() => createFolder("")} title="New Folder">+</button>
        </div>

        <div class="note-list">
          <TreeBranch nodes={filteredTree()} depth={0} />
        </div>

        <div class="orb-rail-footer">
          <button class="orb-footer-btn" onClick={triggerSync} title="Sync with Hindsight">
            <span class="orb-footer-sync-dot">↻</span>
            <span class="orb-footer-text">{syncText().replace(/^[●○↻]\s*/, "")}</span>
          </button>
          <button
            class="orb-icon-btn"
            onClick={() => setTheme(theme() === "dark" ? "light" : "dark")}
            title="Toggle Theme"
          >
            ◐
          </button>
        </div>
      </aside>
      </Show>

      <main class="canvas">
        <header class="canvas-bar">
          <div style="display:flex;align-items:center;gap:8px;min-width:0;">
            <Show when={!sidebarOpen()}>
              <button class="orb-icon-btn" onClick={() => setSidebarOpen(true)} title="Show Sidebar (⌘B)">
                <svg width="15" height="15" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35">
                  <rect x="2" y="2.5" width="12" height="11" rx="2" />
                  <line x1="6" y1="2.5" x2="6" y2="13.5" />
                </svg>
              </button>
            </Show>
            <Show when={canvasView() === 'note' && currentPath()} fallback={
            <span class="note-path">
              {canvasView() === "new-note"
                ? "New Note"
                : canvasView() === "new-recording"
                  ? isRecording() ? "Live Recording" : "New Recording"
                  : canvasView() === "phone-live"
                    ? "Phone Live"
                    : selectedFile()?.rel_path || currentPath() || "No file selected"}
            </span>}>
              <nav class="note-crumb" title={currentPath() || ''}>
                <button onClick={() => { openSearchOverlay(); setSearchQuery(currentPath()?.split('/').slice(0,-1).join('/') || ''); }}>
                  {currentPath()?.split('/').at(-2) || 'Notes'}
                </button><span>/</span><strong>{title()}</strong>
              </nav>
            </Show>
          </div>
          <div class="mode-tabs">
            <Show when={canvasView() === "note" && currentPath()}>
              <button class="mode-btn" onClick={shareNote} title={typeof navigator.share === "function" ? "Share Markdown" : "Copy Markdown to clipboard"}>
                <svg width="16" height="16" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M10 12V2m-4 4 4-4 4 4M5 9H3v8h14V9h-2"/></svg>
                <span>{shareLabel()}</span>
              </button>
            </Show>
            <Show when={canvasView() === "note" || canvasView() === "phone-live"}>
              <button
                class={"mode-btn" + (copilotOpen() ? " active" : "")}
                onClick={toggleCopilot}
                title="Toggle Scribe Copilot (⌘K)"
              >
                <svg width="16" height="16" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.4"><path d="M9 3Q9 11 1 11Q9 11 9 19Q9 11 17 11Q9 11 9 3ZM16 1V7M13 4H19"/></svg>
                <span>Copilot</span>
              </button>
              <button class="mode-btn" onClick={toggleMode} title={mode() === 'preview' ? 'Edit' : 'Preview'} aria-label={mode() === 'preview' ? 'Edit' : 'Preview'}>
                <svg width="17" height="17" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round">
                  <path d={mode() === 'preview' ? 'M3 17l1-4L15 2l3 3L7 16zM12 5l3 3' : 'M1 10Q10 -3 19 10Q10 23 1 10ZM13 10a3 3 0 1 1-6 0a3 3 0 1 1 6 0'}/>
                </svg>
              </button>
              <Show when={canvasView() === 'note' && currentPath()}>
                <details class="note-options" ref={options}>
                  <summary title="Note options" aria-label="Note options">···</summary>
                  <div onClick={() => { if (options) options.open = false; }}>
                    <button onClick={toggleRaw} aria-keyshortcuts="Meta+/ Control+/">{showingSource() ? 'Live preview' : 'Raw Markdown'} <kbd>⌘/</kbd></button>
                    <button onClick={toggleFocus}>{focusMode() ? 'Exit focus' : 'Focus mode'} <kbd>⌘⇧D</kbd></button>
                    <button onClick={() => setStats(!stats())}>{stats() ? 'Hide' : 'Show'} statistics</button>
                    <button class="danger" onClick={() => deleteNoteByPath(currentPath()!)}>Delete note…</button>
                  </div>
                </details>
              </Show>
            </Show>
            <Show when={canvasView() === "file" && selectedFile()}>
              {(f) => (
                <>
                  <Show when={currentPath()}>
                    <button
                      class="mode-btn"
                      onClick={() => insertFileIntoNote(f())}
                      title="Insert embed link into open note"
                    >
                      Insert in Note
                    </button>
                  </Show>
                  <button class="icon-btn danger" onClick={() => deleteNoteByPath(f().rel_path)} title="Delete File">
                    Delete
                  </button>
                </>
              )}
            </Show>
          </div>
        </header>

        <Show when={recError()}>
          <div class="recording-card" role="alert"><div class="recording-top">
            <span>{recError()}</span><button class="icon-btn" onClick={() => setRecError("")}>Dismiss</button>
          </div></div>
        </Show>
        <Show when={canvasView() === "new-note"}>
          <section class="orb-composer-stage">
            <div class="orb-composer-wrap">
              <div class="orb-composer-meta">
                <FolderPicker value={newNoteFolder()} onChange={setNewNoteFolder} />
                <button class="orb-meta-btn" onClick={() => createFolder(newNoteFolder())}>+ Folder</button>
              </div>
              <form
                class="orb-composer-row"
                onSubmit={(e) => {
                  e.preventDefault();
                  submitNewNoteComposer();
                }}
              >
                <input
                  ref={newNoteInputRef}
                  type="text"
                  class="orb-composer-title-input"
                  placeholder="Note title..."
                  value={newNoteDraft()}
                  onInput={(e) => setNewNoteDraft(e.currentTarget.value)}
                />
                <button type="submit" class="orb-primary-btn">Create</button>
              </form>
              <Show when={extractedText()}><blockquote style="white-space:pre-wrap;max-height:30vh;overflow:auto">{extractedText()}</blockquote></Show>
            </div>
          </section>
        </Show>

        <Show when={canvasView() === "new-recording"}>
          <section class="orb-composer-stage">
            <Show
              when={isRecording() || isTranscribing()}
              fallback={
                <div class="orb-composer-wrap">
                  <div class="orb-composer-meta">
                    <FolderPicker value={recFolder()} onChange={setRecFolder} />
                    <button
                      class={"orb-meta-btn" + (recSource() === "desktop" ? " active" : "")}
                      onClick={() => setRecSource("desktop")}
                    >
                      Desktop
                    </button>
                    <Show when={phoneConnected()}>
                      <button
                        class={"orb-meta-btn" + (recSource() === "phone" ? " active" : "")}
                        onClick={() => setRecSource("phone")}
                      >
                        Phone USB
                      </button>
                    </Show>
                  </div>
                  <div class="orb-composer-card">
                    <div class="rec-studio-inputs">
                      <Show
                        when={recSource() === "desktop"}
                        fallback={
                          <div class="rec-studio-desc">
                            Record live on your USB-connected Razr with real-time streaming &amp; speaker diarization.
                          </div>
                        }
                      >
                        <button
                          class={"rec-input-pill" + (recMic() ? " on" : "")}
                          onClick={() => setRecMic(!recMic())}
                        >
                          <span class="rec-pill-dot" />
                          Microphone
                        </button>
                        <button
                          class={"rec-input-pill" + (recSys() ? " on" : "")}
                          onClick={() => setRecSys(!recSys())}
                        >
                          <span class="rec-pill-dot" />
                          PC Audio / Meet
                        </button>
                      </Show>
                    </div>
                    <div class="orb-composer-footer">
                      <span class="orb-composer-hint">ElevenLabs Scribe · Auto-diarization</span>
                      <button
                        class="orb-record-btn"
                        disabled={recSource() === "desktop" && !recMic() && !recSys()}
                        onClick={() => {
                          if (recSource() === "phone") {
                            sendPhoneControl("start");
                            setCanvasView("phone-live");
                          } else {
                            toggleRecording();
                          }
                        }}
                      >
                        <span class="orb-rec-dot" />
                        Start recording
                      </button>
                    </div>
                  </div>
                </div>
              }
            >
              <div class="live-rec-studio">
                <div class="live-rec-badge">
                  <span class={"live-rec-dot" + (isTranscribing() ? " amber" : "")} />
                  <span>{isTranscribing() ? "Transcribing & diarizing…" : "Recording"}</span>
                </div>
                <div class="live-rec-timer">{formatTimer(recElapsed())}</div>
                <div class="live-rec-wave" aria-hidden="true">
                  <span /><span /><span /><span /><span /><span /><span /><span /><span /><span /><span /><span />
                </div>
                <div class="live-rec-chips">
                  <Show when={recMic()}><span class="live-rec-chip">Mic</span></Show>
                  <Show when={recSys()}><span class="live-rec-chip">PC Audio</span></Show>
                  <Show when={recFolder()}><span class="live-rec-chip">{recFolder()}</span></Show>
                </div>
                <button
                  class="orb-stop-btn"
                  disabled={isTranscribing()}
                  onClick={toggleRecording}
                >
                  {isTranscribing() ? "Processing…" : "■ Stop & Save"}
                </button>
              </div>
            </Show>
          </section>
        </Show>

        <Show when={canvasView() === "note" || canvasView() === "phone-live" || canvasView() === "file"}>
        <Show
          when={selectedFile()}
          fallback={
            <>
              <Show when={audioPath() || detectedSpeakers().length > 0}>
                <div class="recording-card">
                  <Show when={savedRecording() && savedRecording() === currentPath()}>
                    <span role="status" class="orb-composer-hint">Saved locally · {savedRecording()}</span>
                  </Show>
                  <Show when={audioPath()}>
                    {(ap) => <audio controls src={`/api/audio/${encodeFilePath(ap())}`} />}
                  </Show>
                  <Show when={detectedSpeakers().length > 0}>
                    <div class="speaker-row">
                      <span class="speaker-row-label">Speakers:</span>
                      <For each={detectedSpeakers()}>
                        {(spk) => (
                          <button
                            class={"speaker-chip" + (relabelSource() === spk ? " active" : "")}
                            onClick={() => {
                              setRelabelSource(spk);
                              setRelabelTarget(spk);
                            }}
                            title="Click to rename speaker in this recording"
                          >
                            {spk}
                          </button>
                        )}
                      </For>
                    </div>
                  </Show>
                  <Show when={relabelSource()}>
                    {(src) => (
                      <div class="relabel-bar">
                        <span>Rename <strong>{src()}</strong> to:</span>
                        <input
                          type="text"
                          value={relabelTarget()}
                          onInput={(e) => setRelabelTarget(e.currentTarget.value)}
                          onKeyDown={(e) => e.key === "Enter" && applySpeakerLabel()}
                          placeholder="Speaker name..."
                        />
                        <button class="icon-btn primary" onClick={applySpeakerLabel}>Apply</button>
                        <button class="icon-btn" onClick={() => setRelabelSource(null)}>Cancel</button>
                      </div>
                    )}
                  </Show>
                </div>
              </Show>

              <Show when={mode() === 'edit' && !!currentPath() && editor()}>
                {api => <EditorTools view={api().view} onExtract={extractSelection}
                  onAI={prompt => { if (focusMode()) toggleFocus(); askSelection(prompt); }}
                  onRecord={() => openNewRecordingStudio()} />}
              </Show>

              <section ref={workspace} class={`workspace mode-${mode()}`}>
                <MarkdownEditor
                  initialDoc={markdown()}
                  placeholder="Write in Markdown & LaTeX ($E = mc^2$)..."
                  onReady={(api) => {
                    editorApi = api;
                    setEditor(api);
                  }}
                  onChange={() => { if (focusMode()) setQuiet(true); scheduleSave(); }}
                  onBlur={() => void flushSave()}
                  onDispose={() => {
                    void flushSave();
                    setEditor(undefined);
                    editorApi = undefined;
                  }}
                />
                <article class="preview" onClick={previewClick} innerHTML={previewHtml()} />
              </section>
            </>
          }
        >
          {(f) => (
            <section class="file-viewer">
              <Show when={f().kind === "image"}>
                <div class={"image-viewer-wrap" + (imgZoom() ? " zoomed" : "")} onClick={() => setImgZoom(!imgZoom())}>
                  <img
                    class="image-viewer"
                    src={`/api/file/${encodeFilePath(f().rel_path)}`}
                    alt={f().name}
                  />
                </div>
              </Show>
              <Show when={f().kind === "pdf"}>
                <iframe
                  class="pdf-viewer"
                  src={`/api/file/${encodeFilePath(f().rel_path)}`}
                  title={f().name}
                />
              </Show>
              <Show when={f().kind === "video"}>
                <div class="media-viewer-wrap">
                  <video class="video-viewer" controls src={`/api/file/${encodeFilePath(f().rel_path)}`} />
                </div>
              </Show>
              <Show when={f().kind === "audio"}>
                <div class="media-viewer-wrap">
                  <div class="file-card">
                    <div class="file-card-name">{f().name}</div>
                    <audio controls src={`/api/file/${encodeFilePath(f().rel_path)}`} />
                  </div>
                </div>
              </Show>
              <Show when={f().kind === "text"}>
                <pre class="text-viewer">{selectedFileText()}</pre>
              </Show>
              <Show when={f().kind === "binary"}>
                <div class="media-viewer-wrap">
                  <div class="file-card">
                    <div class="file-card-name">{f().name}</div>
                    <div class="file-card-meta">{formatBytes(f().size || 0)}</div>
                    <a
                      class="mode-btn"
                      href={`/api/file/${encodeFilePath(f().rel_path)}`}
                      download={f().name}
                    >
                      Download
                    </a>
                  </div>
                </div>
              </Show>
            </section>
          )}
        </Show>
        </Show>
        <Show when={canvasView() === 'note' && (stats() || focusMode())}>
          <div class="writing-stats">{wordCount()} words · {Math.ceil(wordCount()/220)} min read</div>
        </Show>
      </main>

      <Show when={copilotOpen() && !focusMode()}>
        <div
          class={"copilot-resize-handle" + (copilotResizing() ? " dragging" : "")}
          onMouseDown={(e) => {
            e.preventDefault();
            setCopilotResizing(true);
            const onMove = (ev: MouseEvent) => {
              const next = Math.max(260, Math.min(720, window.innerWidth - ev.clientX));
              setCopilotWidth(next);
            };
            const onUp = () => {
              setCopilotResizing(false);
              window.removeEventListener("mousemove", onMove);
              window.removeEventListener("mouseup", onUp);
            };
            window.addEventListener("mousemove", onMove);
            window.addEventListener("mouseup", onUp);
          }}
        />
        <aside class="copilot-pane editorial" aria-label="Scribe Copilot" style={`width: ${copilotWidth()}px;`}>
          <div class="copilot-header">
            <span>Copilot</span>
            <div>
              <Show when={copilotUndo()?.path === currentPath() && !viewingPhoneLive()}>
                <button disabled={copilotBusy()} onClick={undoCopilotEdit} title="Undo last tool edit">Undo tool edit</button>
              </Show>
              <button aria-label="Close Copilot" onClick={closeCopilot}>✕</button>
            </div>
          </div>
          <div class="copilot-messages" ref={copilotMessagesRef}>
            <Show when={copilotMsgs().length === 0}>
              <div class="cp-intro">
                <Show when={selectionOnly()} fallback={<span>Type @ to reference a note</span>}>
                  <button onClick={() => askSelection("Explain this passage.")}>Explain selection</button>
                  <button onClick={() => askSelection("Rewrite more concisely.")}>Make concise</button>
                </Show>
              </div>
            </Show>
            <For each={copilotMsgs()}>
              {(m) => (
                <div class={`copilot-msg ${m.role}`}>
                  <Show when={m.selection && m.role === "user"}>
                    <details><summary>Selection only · read-only</summary><pre>{m.selection?.text}</pre></details>
                  </Show>
                  <Show when={m.tools?.length}>
                    <details>
                      <summary>Tool calls · {m.tools?.length}</summary>
                      <ol><For each={m.tools}>{t => <li>{copilotToolLabels[t] || "Tool request"}<code>{t}</code></li>}</For></ol>
                    </details>
                  </Show>
                  <Show when={!m.selection && !m.error && m.role === "assistant"} fallback={<div class="copilot-msg-body cp-plain">{m.content}</div>}>
                    <div class="copilot-msg-body" innerHTML={renderMarkdownWithKatex(m.content)} />
                  </Show>
                  <Show when={m.role === "assistant" && !m.error}>
                    <div class="cp-actions">
                      <button onClick={() => copyCopilot(m.content)}>Copy</button>
                      <Show when={m.context === copilotContext()} fallback={<small>Earlier note</small>}>
                        <button disabled={copilotBusy()} title="Insert at cursor or after selection" onClick={() => applyCopilot(m, "insert")}>Insert</button>
                        <button disabled={copilotBusy()} onClick={() => applyCopilot(m, "review")}>Replace selection…</button>
                      </Show>
                    </div>
                  </Show>
                </div>
              )}
            </For>
            <Show when={copilotBusy()}>
              <div class="copilot-thinking">
                <span class="thinking-dots"><span /><span /><span /></span>
                <span>Thinking…</span>
              </div>
            </Show>
          </div>
          <Show when={copilotReview()}>{review => (
            <section class="cp-review" aria-label="Review replacement">
              − Selected text<pre class="before">{review().target.text}</pre>
              + Replacement<pre class="after">{review().message.content}</pre>
              <button onClick={() => setCopilotReview(undefined)}>Cancel</button>
              <button disabled={copilotBusy()} onClick={() => applyCopilot(review().message, "confirm")}>Confirm replacement</button>
            </section>
          )}</Show>
          <Show when={copilotNotice()}><div role="status" class="cp-status">{copilotNotice()}</div></Show>
          <Show when={!selectionOnly() && chatTarget()}>
            <button class="cp-target" title={`Remove target: ${chatTarget()}`} aria-label={`Remove target: ${chatTarget()}`}
              onClick={() => { setChatTarget(''); copilotInputRef?.focus(); }}>
              <span>@{chatTarget()}</span> ×
            </button>
          </Show>
          <div class="cp-composer">
            <Show when={mention() && !selectionOnly()}>
              <div id="cp-notes" class="cp-notes" role="listbox" aria-label="Tag a note" onMouseDown={e => e.preventDefault()}>
                <For each={matches()} fallback={<small>No matching notes</small>}>{(note, i) => (
                  <button type="button" role="option" tabindex="-1" id={`cp-note-${i()}`} aria-selected={highlight() === i()}
                    title={note.rel_path} onClick={() => tagNote(note)}>
                    <span>{note.title || note.name}</span><small>{note.rel_path}</small>
                  </button>
                )}</For>
              </div>
            </Show>
            <div class="copilot-input-row">
              <Show when={!selectionOnly()}>
                <button class="cp-icon cp-add" aria-label="Tag a note" title="Tag a note (@)" onMouseDown={e => e.preventDefault()} onClick={pickNote}>
                  <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M10 3v14M3 10h14" /></svg>
                </button>
              </Show>
              <textarea
                rows={1} ref={copilotInputRef}
                aria-autocomplete="list" aria-controls="cp-notes"
                aria-activedescendant={matches().length ? `cp-note-${highlight()}` : undefined}
                aria-label="Copilot prompt"
                placeholder={selectionOnly() ? "Ask about selection…" : "Ask Copilot…"}
                value={copilotInput()}
                onInput={e => { setCopilotInput(e.currentTarget.value); updateMention(e.currentTarget); }}
                onClick={e => updateMention(e.currentTarget)}
                onBlur={() => setMention(undefined)}
                onKeyUp={e => { if (['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(e.key)) updateMention(e.currentTarget); }}
                onKeyDown={promptKey}
              />
              <Show when={!selectionOnly()}>
                <button class="cp-icon" aria-label="Open recording studio" title="Open recording studio" onClick={() => openNewRecordingStudio()}>
                  <svg viewBox="0 0 20 20" aria-hidden="true"><rect x="7" y="1.5" width="6" height="11" rx="3" fill="currentColor" stroke="none"/><path d="M4 9a6 6 0 0 0 12 0M10 15v3"/></svg>
                </button>
              </Show>
              <button class="orb-send-btn cp-icon" aria-label="Send message" title="Send (Enter) · New line (Shift+Enter)" disabled={copilotBusy() || !copilotInput().trim()} onClick={() => sendCopilot()}>
                <Show when={!copilotBusy()} fallback="…">
                  <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M10 17V3M3.5 9.5 10 3l6.5 6.5" /></svg>
                </Show>
              </button>
            </div>
            <div class="cp-scope">
              <button aria-pressed={!selectionOnly()} onClick={() => { setSelectionOnly(false); copilotInputRef?.focus(); }}>Chat</button>
              <span>·</span>
              <button aria-pressed={selectionOnly()} onClick={() => { setSelectionOnly(true); copilotInputRef?.focus(); }}>Selection</button>
              <span>·</span><span>{selectionOnly() ? 'Read-only' : 'Can edit'}</span>
            </div>
          </div>
        </aside>
      </Show>

      <Show when={searchOpen()}>
        <div class="search-overlay-backdrop" onClick={() => setSearchOpen(false)}>
          <div class="search-overlay-modal" onClick={(e) => e.stopPropagation()}>
            <div class="search-overlay-input-row">
              <svg width="15" height="15" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5">
                <circle cx="7" cy="7" r="4.5" />
                <line x1="10.4" y1="10.4" x2="13.8" y2="13.8" />
              </svg>
              <input
                ref={searchInputRef}
                type="text"
                placeholder="Search notes, recordings, images, PDFs..."
                value={searchQuery()}
                onInput={(e) => {
                  setSearchQuery(e.currentTarget.value);
                  setSearchIdx(0);
                }}
                onKeyDown={(e) => {
                  const list = searchResults();
                  if (e.key === "ArrowDown") {
                    e.preventDefault();
                    setSearchIdx((i) => Math.min(i + 1, Math.max(0, list.length - 1)));
                  } else if (e.key === "ArrowUp") {
                    e.preventDefault();
                    setSearchIdx((i) => Math.max(0, i - 1));
                  } else if (e.key === "Enter" && list[searchIdx()]) {
                    e.preventDefault();
                    const item = list[searchIdx()];
                    setSearchOpen(false);
                    if (item.type === "note") openNote(item.rel_path);
                    else openFile(item);
                  } else if (e.key === "Escape") {
                    e.preventDefault();
                    setSearchOpen(false);
                  }
                }}
              />
              <kbd class="kbd-hint">ESC</kbd>
            </div>
            <div class="search-overlay-list">
              <Show when={searchResults().length === 0}>
                <div class="vp-empty">No matching notes or files</div>
              </Show>
              <For each={searchResults()}>
                {(item, idx) => (
                  <button
                    class={"search-overlay-item" + (idx() === searchIdx() ? " active" : "")}
                    onMouseEnter={() => setSearchIdx(idx())}
                    onClick={() => {
                      setSearchOpen(false);
                      if (item.type === "note") openNote(item.rel_path);
                      else openFile(item);
                    }}
                  >
                    <span class="search-overlay-title">{item.title || item.name}</span>
                    <span class="search-overlay-path">{item.rel_path}</span>
                  </button>
                )}
              </For>
            </div>
          </div>
        </div>
      </Show>

      <Show when={ctxMenu()}>
        {(m) => {
          const isBulk = () =>
            m().node.type !== "folder" &&
            multiSelected().length > 1 &&
            multiSelected().includes(m().node.rel_path);
          return (
            <div
              class="ctx-menu"
              style={`left: ${m().x}px; top: ${m().y}px;`}
              onClick={(e) => e.stopPropagation()}
            >
              <Show
                when={isBulk()}
                fallback={
                  <>
                    <Show when={m().node.type === "folder"}>
                      <Show when={cutTargets().length > 0}>
                        <button
                          class="ctx-item"
                          onClick={async () => {
                            const dir = m().node.rel_path;
                            const targets = [...cutTargets()];
                            setCtxMenu(null);
                            await movePathsToFolder(targets, dir);
                          }}
                        >
                          Paste {cutTargets().length} here
                        </button>
                        <div class="ctx-sep" />
                      </Show>
                      <button
                        class="ctx-item"
                        onClick={() => {
                          const dir = m().node.rel_path;
                          setCtxMenu(null);
                          createNote(dir);
                        }}
                      >
                        New Note here
                      </button>
                      <button
                        class="ctx-item"
                        onClick={() => {
                          const dir = m().node.rel_path;
                          setCtxMenu(null);
                          createFolder(dir);
                        }}
                      >
                        New Subfolder
                      </button>
                      <button
                        class="ctx-item"
                        onClick={() => {
                          const dir = m().node.rel_path;
                          setCtxMenu(null);
                          triggerImportPicker(dir);
                        }}
                      >
                        Import File here
                      </button>
                      <div class="ctx-sep" />
                    </Show>
                    <Show when={m().node.type === "note"}>
                      <button
                        class="ctx-item"
                        onClick={async () => {
                          const p = m().node.rel_path;
                          setCtxMenu(null);
                          await openNote(p);
                          setMode("edit");
                        }}
                      >
                        Edit
                      </button>
                    </Show>
                    <Show when={m().node.type === "file" && currentPath()}>
                      <button
                        class="ctx-item"
                        onClick={() => {
                          const node = m().node;
                          setCtxMenu(null);
                          insertFileIntoNote(node);
                        }}
                      >
                        Insert in Note
                      </button>
                    </Show>
                    <Show when={m().node.type !== "folder"}>
                      <button
                        class="ctx-item"
                        onClick={() => setCtxMoveOpen((v) => !v)}
                      >
                        Move to ▸
                      </button>
                      <Show when={ctxMoveOpen()}>
                        <div class="ctx-submenu">
                          <button
                            class="ctx-item"
                            onClick={async () => {
                              const p = m().node.rel_path;
                              setCtxMenu(null);
                              setCtxMoveOpen(false);
                              await movePathsToFolder([p], "");
                            }}
                          >
                            Notes (Root)
                          </button>
                          <For each={allFolders()}>
                            {(f) => (
                              <button
                                class="ctx-item"
                                onClick={async () => {
                                  const p = m().node.rel_path;
                                  setCtxMenu(null);
                                  setCtxMoveOpen(false);
                                  await movePathsToFolder([p], f);
                                }}
                              >
                                {f}
                              </button>
                            )}
                          </For>
                        </div>
                      </Show>
                      <button
                        class="ctx-item"
                        onClick={() => {
                          const p = m().node.rel_path;
                          setCutTargets([p]);
                          setCtxMenu(null);
                        }}
                      >
                        Cut
                      </button>
                    </Show>
                    <button
                      class="ctx-item"
                      onClick={() => {
                        const node = m().node;
                        setCtxMenu(null);
                        renameNode(node);
                      }}
                    >
                      Rename
                    </button>
                    <div class="ctx-sep" />
                    <button
                      class="ctx-item danger"
                      onClick={async () => {
                        const p = m().node.rel_path;
                        setCtxMenu(null);
                        await deleteNoteByPath(p);
                      }}
                    >
                      Delete
                    </button>
                  </>
                }
              >
                <button
                  class="ctx-item"
                  onClick={() => setCtxMoveOpen((v) => !v)}
                >
                  Move {multiSelected().length} to ▸
                </button>
                <Show when={ctxMoveOpen()}>
                  <div class="ctx-submenu">
                    <button
                      class="ctx-item"
                      onClick={async () => {
                        const sel = [...multiSelected()];
                        setCtxMenu(null);
                        setCtxMoveOpen(false);
                        await movePathsToFolder(sel, "");
                      }}
                    >
                      Notes (Root)
                    </button>
                    <For each={allFolders()}>
                      {(f) => (
                        <button
                          class="ctx-item"
                          onClick={async () => {
                            const sel = [...multiSelected()];
                            setCtxMenu(null);
                            setCtxMoveOpen(false);
                            await movePathsToFolder(sel, f);
                          }}
                        >
                          {f}
                        </button>
                      )}
                    </For>
                  </div>
                </Show>
                <button
                  class="ctx-item"
                  onClick={() => {
                    setCutTargets([...multiSelected()]);
                    setCtxMenu(null);
                  }}
                >
                  Cut {multiSelected().length}
                </button>
                <button
                  class="ctx-item"
                  onClick={() => {
                    setMultiSelected([]);
                    setCtxMenu(null);
                  }}
                >
                  Clear selection
                </button>
                <div class="ctx-sep" />
                <button
                  class="ctx-item danger"
                  onClick={async () => {
                    const sel = [...multiSelected()];
                    setCtxMenu(null);
                    await deleteSelectedPaths(sel);
                  }}
                >
                  Delete {multiSelected().length}
                </button>
              </Show>
            </div>
          );
        }}
      </Show>
    </div>
  );
}
