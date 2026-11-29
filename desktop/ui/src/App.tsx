import { For, Show, createEffect, createMemo, createSignal, onCleanup, onMount } from "solid-js";
import mermaid from "mermaid";
import { extractMathSpans } from "./mathParser";
import { renderKatexSafe } from "./katexRender";

mermaid.initialize({ startOnLoad: false, theme: "dark", securityLevel: "strict" });

interface CopilotMsg {
  role: "user" | "assistant";
  content: string;
  tools?: string[];
}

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

function renderMarkdownWithKatex(md: string): string {
  const clean = stripFrontmatter(md);
  const spans = extractMathSpans(clean);
  let out = "";
  let cursor = 0;
  for (const sp of spans) {
    out += formatPlainMarkdown(clean.slice(cursor, sp.rawStart));
    const rendered = renderKatexSafe(sp.tex, sp.display);
    out += sp.display
      ? `<div class="katex-display-wrap">${rendered.html}</div>`
      : `<span class="katex-inline-wrap">${rendered.html}</span>`;
    cursor = sp.rawEnd;
  }
  out += formatPlainMarkdown(clean.slice(cursor));
  return out;
}

function formatPlainMarkdown(chunk: string): string {
  let html = escapeHtml(chunk);
  html = html.replace(/```mermaid\n([\s\S]*?)```/g, (_, code) => `<div class="mermaid-wrap"><div class="mermaid">${code}</div></div>`);
  html = html.replace(/```[\w-]*\n([\s\S]*?)```/g, (_, code) => `<pre><code>${code}</code></pre>`);
  html = html.replace(/`([^`]+)`/g, "<code>$1</code>");
  html = html.replace(/!\[([^\]]*)\]\(([^)]+)\)/g, (_, alt, rawUrl) => {
    const u = rawUrl.trim();
    const src = /^(https?:|data:|\/api\/)/.test(u) ? u : `/api/file/${encodeFilePath(u.replace(/^\.\//, ""))}`;
    return `<img class="md-img" src="${src}" alt="${alt}" />`;
  });
  html = html.replace(/^### (.+)$/gm, "<h3>$1</h3>");
  html = html.replace(/^## (.+)$/gm, "<h2>$1</h2>");
  html = html.replace(/^# (.+)$/gm, "<h1>$1</h1>");
  html = html.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
  html = html.replace(/\*([^*]+)\*/g, "<em>$1</em>");
  html = html.replace(/^- \[x\] (.+)$/gm, "<div>☑ $1</div>");
  html = html.replace(/^- \[ \] (.+)$/gm, "<div>☐ $1</div>");
  html = html.replace(/^- (.+)$/gm, "<div>• $1</div>");
  html = html.replace(/\n\n+/g, "<br/><br/>").replace(/\n/g, "<br/>");
  return html;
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
  const [selectedFile, setSelectedFile] = createSignal<TreeNode | null>(null);
  const [selectedFileText, setSelectedFileText] = createSignal<string>("");
  const [imgZoom, setImgZoom] = createSignal(false);
  const [dragOverRail, setDragOverRail] = createSignal(false);
  const [query, setQuery] = createSignal("");
  const [filterKind, setFilterKind] = createSignal<"all" | "notes" | "recordings" | "files">("all");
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
  const [canUndoCopilot, setCanUndoCopilot] = createSignal(false);
  const [theme, setTheme] = createSignal<"dark" | "light">("dark");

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

  // Right-click context menu for sidebar folders, notes & files
  const [ctxMenu, setCtxMenu] = createSignal<{ x: number; y: number; node: TreeNode } | null>(null);

  // Quick speaker relabel for current recording
  const [relabelSource, setRelabelSource] = createSignal<string | null>(null);
  const [relabelTarget, setRelabelTarget] = createSignal("");

  let saveTimer: number | undefined;
  let recTimer: number | undefined;
  let searchInputRef: HTMLInputElement | undefined;
  let editorRef: HTMLTextAreaElement | undefined;
  let copilotInputRef: HTMLInputElement | undefined;
  let fileInputRef: HTMLInputElement | undefined;
  let importTargetFolder = "";

  createEffect(() => {
    const t = theme();
    document.documentElement.dataset.theme = t;
    mermaid.initialize({ startOnLoad: false, theme: t === "dark" ? "dark" : "default", securityLevel: "strict" });
  });

  function renderMermaidDiagrams() {
    requestAnimationFrame(() => {
      const nodes = document.querySelectorAll<HTMLElement>(".mermaid:not([data-processed])");
      if (nodes.length > 0) {
        mermaid.run({ nodes }).catch(() => {});
      }
    });
  }

  createEffect(() => {
    previewHtml();
    copilotMsgs();
    mode();
    renderMermaidDiagrams();
  });

  function filterTree(nodes: TreeNode[], k: "all" | "notes" | "recordings" | "files"): TreeNode[] {
    const out: TreeNode[] = [];
    for (const n of nodes) {
      if (n.type === "folder") {
        const kids = filterTree(n.children || [], k);
        if (k === "all" || kids.length > 0) {
          out.push({ ...n, children: kids });
        }
      } else if (n.type === "note") {
        if (k === "all" || (k === "recordings" && n.is_voice) || (k === "notes" && !n.is_voice)) {
          out.push(n);
        }
      } else if (n.type === "file") {
        if (k === "all" || k === "files") {
          out.push(n);
        }
      }
    }
    return out;
  }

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

  const filteredTree = createMemo(() => filterTree(treeNodes(), filterKind()));

  const previewHtml = createMemo(() =>
    renderMarkdownWithKatex(viewingPhoneLive() ? phoneMarkdown() : markdown())
  );
  const detectedSpeakers = createMemo(() => (currentIsVoice() ? detectSpeakers(markdown()) : []));

  function toggleMode() {
    const next = mode() === "preview" ? "edit" : "preview";
    setMode(next);
    if (next === "edit") {
      requestAnimationFrame(() => editorRef?.focus());
    }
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
      setTreeNodes(nodes);
      if (!currentPath() && !selectedFile()) {
        const first = findFirstNote(nodes);
        if (first) openNote(first.rel_path);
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

  async function openNote(relPath: string) {
    setViewingPhoneLive(false);
    setSelectedFile(null);
    const res = await fetch(`/api/note?path=${encodeURIComponent(relPath)}`);
    if (!res.ok) return;
    const note = await res.json();
    setCurrentPath(note.rel_path);
    setCurrentIsVoice(Boolean(note.is_voice));
    setMarkdown(note.markdown || "");
    setAudioPath(note.audio_rel_path || null);
    setRelabelSource(null);
    const parentDir = relPath.includes("/") ? relPath.slice(0, relPath.lastIndexOf("/")) : "";
    setActiveFolder(parentDir);
  }

  async function openFile(node: TreeNode) {
    setViewingPhoneLive(false);
    setSelectedFile(node);
    setImgZoom(false);
    setSelectedFileText("");
    const parentDir = node.rel_path.includes("/") ? node.rel_path.slice(0, node.rel_path.lastIndexOf("/")) : "";
    setActiveFolder(parentDir);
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

  async function saveCurrent(md: string) {
    const p = currentPath();
    if (!p) return;
    setSyncText("○ Syncing to thomas/scribe...");
    const res = await fetch("/api/note", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ rel_path: p, markdown: md }),
    });
    if (res.ok) {
      setSyncText("● Synced to thomas/scribe");
      fetchNotes();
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
      requestAnimationFrame(() => editorRef?.focus());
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
    await fetch(`/api/path?path=${encodeURIComponent(relPath)}`, { method: "DELETE" });
    if (currentPath() === relPath || (currentPath() || "").startsWith(`${relPath}/`)) {
      setCurrentPath(null);
      setCurrentIsVoice(false);
      setMarkdown("");
      setAudioPath(null);
    }
    if (selectedFile()?.rel_path === relPath || (selectedFile()?.rel_path || "").startsWith(`${relPath}/`)) {
      setSelectedFile(null);
    }
    if (activeFolder() === relPath) setActiveFolder("");
    await fetchNotes();
  }

  async function toggleRecording() {
    if (isTranscribing()) return;
    if (!isRecording()) {
      if (!recMic() && !recSys()) return;
      const res = await fetch("/api/record/start", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ mic: recMic(), system_audio: recSys() }),
      });
      if (res.ok) {
        setIsRecording(true);
        setRecElapsed(0);
        clearInterval(recTimer);
        recTimer = window.setInterval(() => setRecElapsed((s) => s + 1), 1000);
      }
    } else {
      clearInterval(recTimer);
      setIsRecording(false);
      setIsTranscribing(true);
      setSyncText("↻ Transcribing & diarizing...");
      try {
        const res = await fetch("/api/record/stop", { method: "POST", body: "{}" });
        if (res.ok) {
          const note = await res.json();
          await fetchNotes();
          await openNote(note.rel_path);
          setMode("preview");
          setSyncText("● Recording saved & synced");
        }
      } finally {
        setIsTranscribing(false);
      }
    }
  }

  async function sendCopilot() {
    const q = copilotInput().trim();
    if (!q || copilotBusy()) return;
    const nextMsgs: CopilotMsg[] = [...copilotMsgs(), { role: "user", content: q }];
    setCopilotMsgs(nextMsgs);
    setCopilotInput("");
    setCopilotBusy(true);
    try {
      const res = await fetch("/api/copilot/chat", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          messages: nextMsgs.map((m) => ({ role: m.role, content: m.content })),
          current_path: viewingPhoneLive() ? null : currentPath(),
        }),
      });
      const data = await res.json();
      setCopilotMsgs([
        ...nextMsgs,
        { role: "assistant", content: data.reply || "Done.", tools: data.tool_calls || [] },
      ]);
      if (data.created_path) {
        await fetchNotes();
        await openNote(data.created_path);
      } else if (data.updated_path) {
        setCanUndoCopilot(true);
        await fetchNotes();
        await openNote(data.updated_path);
      }
    } catch (e) {
      setCopilotMsgs([...nextMsgs, { role: "assistant", content: `Error: ${e}` }]);
    } finally {
      setCopilotBusy(false);
    }
  }

  async function undoCopilotEdit() {
    const res = await fetch("/api/copilot/undo", { method: "POST", body: "{}" });
    if (res.ok) {
      const d = await res.json();
      if (d.ok && d.rel_path) {
        setCanUndoCopilot(false);
        await openNote(d.rel_path);
      }
    }
  }

  function insertSnippet(snippet: string) {
    const el = editorRef;
    if (!el) return;
    const start = el.selectionStart ?? markdown().length;
    const end = el.selectionEnd ?? start;
    const cur = markdown();
    const next = cur.slice(0, start) + snippet + cur.slice(end);
    setMarkdown(next);
    clearTimeout(saveTimer);
    saveTimer = window.setTimeout(() => saveCurrent(next), 450);
    requestAnimationFrame(() => {
      el.focus();
      const pos = start + snippet.length;
      el.setSelectionRange(pos, pos);
    });
  }

  function toggleCopilot() {
    const next = !copilotOpen();
    setCopilotOpen(next);
    if (next) requestAnimationFrame(() => copilotInputRef?.focus());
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

  onMount(() => {
    (window as unknown as Record<string, unknown>).__SCRIBE_SET_THEME__ = (t: "dark" | "light") => setTheme(t);
    (window as unknown as Record<string, unknown>).__SCRIBE_NEW_NOTE__ = createNote;
    (window as unknown as Record<string, unknown>).__SCRIBE_TOGGLE_MODE__ = toggleMode;
    (window as unknown as Record<string, unknown>).__SCRIBE_TOGGLE_SIDEBAR__ = () => setSidebarOpen((v) => !v);
    (window as unknown as Record<string, unknown>).__SCRIBE_TOGGLE_COPILOT__ = toggleCopilot;
    (window as unknown as Record<string, unknown>).__SCRIBE_FOCUS_SEARCH__ = () => {
      setSidebarOpen(true);
      requestAnimationFrame(() => searchInputRef?.focus());
    };
    (window as unknown as Record<string, unknown>).__SCRIBE_FILTER__ = (q: string) => {
      setQuery(q);
      fetchNotes(q);
    };

    const onKeyDown = (e: KeyboardEvent) => {
      const mod = e.metaKey || e.ctrlKey;
      if (mod && e.key === "/") {
        e.preventDefault();
        toggleMode();
      } else if (mod && e.key.toLowerCase() === "b") {
        e.preventDefault();
        setSidebarOpen((v) => !v);
      } else if (mod && e.key.toLowerCase() === "k") {
        e.preventDefault();
        toggleCopilot();
      } else if (mod && e.key.toLowerCase() === "f") {
        e.preventDefault();
        setSidebarOpen(true);
        requestAnimationFrame(() => searchInputRef?.focus());
      } else if (mod && e.key.toLowerCase() === "n") {
        e.preventDefault();
        createNote();
      }
    };
    const phoneTimer = window.setInterval(pollPhoneLive, 1000);
    window.addEventListener("keydown", onKeyDown);
    onCleanup(() => {
      window.removeEventListener("keydown", onKeyDown);
      clearInterval(recTimer);
      clearInterval(phoneTimer);
    });

    fetchNotes();
    pollPhoneLive();
  });

  function fileBadge(kind?: FileKind): string {
    switch (kind) {
      case "image": return "IMG";
      case "pdf": return "PDF";
      case "audio": return "AUD";
      case "video": return "VID";
      case "text": return "TXT";
      default: return "FILE";
    }
  }

  function TreeBranch(props: { nodes: TreeNode[]; depth: number }) {
    return (
      <For each={props.nodes}>
        {(node) => (
          <Show
            when={node.type === "folder"}
            fallback={
              <Show
                when={node.type === "note"}
                fallback={
                  <div
                    class={"tree-row file-row" + (selectedFile()?.rel_path === node.rel_path ? " active" : "")}
                    style={`padding-left: ${10 + props.depth * 14}px;`}
                    onClick={() => {
                      setCtxMenu(null);
                      openFile(node);
                    }}
                    onContextMenu={(e) => {
                      e.preventDefault();
                      setCtxMenu({ x: e.clientX, y: e.clientY, node });
                    }}
                  >
                    <span class={`file-badge kind-${node.kind || "binary"}`}>{fileBadge(node.kind)}</span>
                    <span class="tree-label">{node.name}</span>
                  </div>
                }
              >
                <div
                  class={"tree-row note-row" + (!selectedFile() && node.rel_path === currentPath() ? " active" : "")}
                  style={`padding-left: ${10 + props.depth * 14}px;`}
                  onClick={() => {
                    setCtxMenu(null);
                    openNote(node.rel_path);
                  }}
                  onContextMenu={(e) => {
                    e.preventDefault();
                    setCtxMenu({ x: e.clientX, y: e.clientY, node });
                  }}
                >
                  <div class="tree-note-head">
                    <span class="tree-label">{node.title || node.name}</span>
                    <Show when={node.is_voice}>
                      <span class="file-badge kind-audio">REC</span>
                    </Show>
                  </div>
                  <div class="tree-note-sub">
                    <span class="tree-preview">{node.preview || "Empty note"}</span>
                  </div>
                </div>
              </Show>
            }
          >
            <div class="tree-folder-group">
              <div
                class={"tree-row folder-row" + (activeFolder() === node.rel_path ? " folder-active" : "")}
                style={`padding-left: ${8 + props.depth * 14}px;`}
                onClick={() => {
                  setCtxMenu(null);
                  toggleFolder(node.rel_path);
                }}
                onContextMenu={(e) => {
                  e.preventDefault();
                  setCtxMenu({ x: e.clientX, y: e.clientY, node });
                }}
              >
                <span class="tree-chevron">{expandedFolders()[node.rel_path] || query().trim() ? "▾" : "▸"}</span>
                <span class="tree-folder-icon">
                  <svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4">
                    <path d="M2 4.5C2 3.67 2.67 3 3.5 3H6.2L7.6 4.5H12.5C13.33 4.5 14 5.17 14 6V11.5C14 12.33 13.33 13 12.5 13H3.5C2.67 13 2 12.33 2 11.5V4.5Z" />
                  </svg>
                </span>
                <span class="tree-label">{node.name}</span>
                <span class="tree-count">{(node.children || []).length}</span>
              </div>
              <Show when={expandedFolders()[node.rel_path] || query().trim()}>
                <TreeBranch nodes={node.children || []} depth={props.depth + 1} />
              </Show>
            </div>
          </Show>
        )}
      </For>
    );
  }

  return (
    <div class="scribe-shell" onClick={() => setCtxMenu(null)}>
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
      <Show when={sidebarOpen()}>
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
        <div class="rail-header">
          <span
            class="rail-title"
            style="cursor:pointer;"
            title="Click to select root directory"
            onClick={() => setActiveFolder("")}
          >
            Scribe
          </span>
          <div class="rail-actions">
            <button class="icon-btn" onClick={() => createNote(activeFolder())} title="New Note (⌘N)">+</button>
            <button class="icon-btn" onClick={() => createFolder(activeFolder())} title="New Folder / Subfolder">
              <svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5">
                <path d="M2 4.5C2 3.67 2.67 3 3.5 3H6.2L7.6 4.5H12.5C13.33 4.5 14 5.17 14 6V11.5C14 12.33 13.33 13 12.5 13H3.5C2.67 13 2 12.33 2 11.5V4.5Z" />
                <path d="M8 7V10.5M6.25 8.75H9.75" />
              </svg>
            </button>
            <button class="icon-btn" onClick={() => triggerImportPicker(activeFolder())} title="Import Image, PDF, or File">↑</button>
            <button class="icon-btn" onClick={triggerSync} title="Two-Way Sync">↻</button>
            <button class="icon-btn" onClick={() => setTheme(theme() === "dark" ? "light" : "dark")} title="Toggle Theme">◐</button>
          </div>
        </div>

        <div class="rail-search">
          <input
            ref={searchInputRef}
            type="search"
            placeholder="Search notes, folders & files..."
            value={query()}
            onInput={(e) => {
              const v = e.currentTarget.value;
              setQuery(v);
              fetchNotes(v);
            }}
          />
        </div>

        <div class="rail-filters">
          <button class={"filter-pill" + (filterKind() === "all" ? " active" : "")} onClick={() => setFilterKind("all")}>All</button>
          <button class={"filter-pill" + (filterKind() === "notes" ? " active" : "")} onClick={() => setFilterKind("notes")}>Notes</button>
          <button class={"filter-pill" + (filterKind() === "recordings" ? " active" : "")} onClick={() => setFilterKind("recordings")}>Audio</button>
          <button class={"filter-pill" + (filterKind() === "files" ? " active" : "")} onClick={() => setFilterKind("files")}>Files</button>
        </div>

        <div class="note-list">
          <Show when={phoneConnected()}>
            <div
              class={"note-item" + (viewingPhoneLive() ? " active" : "")}
              onClick={() => {
                setViewingPhoneLive(true);
                setSelectedFile(null);
                setMode("preview");
              }}
            >
              <div class="note-item-title">
                📱 Phone Live {phoneRecording() ? (phonePaused() ? "· Paused" : "· ● Live") : "· Connected"}
              </div>
              <div class="note-item-preview">{phoneStatus()}</div>
              <div class="rec-toggles" style="margin-top: 6px;" onClick={(e) => e.stopPropagation()}>
                <Show
                  when={phoneRecording()}
                  fallback={
                    <button class="rec-toggle on" onClick={() => sendPhoneControl("start")}>● Start</button>
                  }
                >
                  <button
                    class="rec-toggle on"
                    onClick={() => sendPhoneControl(phonePaused() ? "resume" : "pause")}
                  >
                    {phonePaused() ? "▶ Resume" : "❚❚ Pause"}
                  </button>
                  <button class="rec-toggle" onClick={() => sendPhoneControl("stop")}>■ Stop</button>
                </Show>
              </div>
            </div>
          </Show>
          <TreeBranch nodes={filteredTree()} depth={0} />
        </div>

        <div class="rec-bar">
          <div class="rec-toggles">
            <button
              class={"rec-toggle" + (recMic() ? " on" : "")}
              disabled={isRecording()}
              onClick={() => setRecMic(!recMic())}
              title="Toggle microphone capture"
            >
              {recMic() ? "🎙 Mic: On" : "🎙 Mic: Off"}
            </button>
            <button
              class={"rec-toggle" + (recSys() ? " on" : "")}
              disabled={isRecording()}
              onClick={() => setRecSys(!recSys())}
              title="Toggle PC / Google Meet audio capture"
            >
              {recSys() ? "🔊 PC Audio: On" : "🔊 PC Audio: Off"}
            </button>
          </div>
          <button
            class={"rec-btn" + (isRecording() ? " recording" : "")}
            disabled={isTranscribing() || (!recMic() && !recSys())}
            onClick={toggleRecording}
          >
            {isTranscribing()
              ? "↻ Diarizing..."
              : isRecording()
                ? `■ Stop (${formatTimer(recElapsed())})`
                : "● Record Audio"}
          </button>
        </div>

        <div class="sync-footer">{syncText()}</div>
      </aside>
      </Show>

      <main class="canvas">
        <header class="canvas-bar">
          <span class="note-path">{selectedFile()?.rel_path || currentPath() || "No file selected"}</span>
          <div class="mode-tabs">
            <Show
              when={selectedFile()}
              fallback={
                <>
                  <button
                    class={"mode-btn" + (copilotOpen() ? " active" : "")}
                    onClick={toggleCopilot}
                    title="Toggle Scribe Copilot (⌘K)"
                  >
                    Copilot
                    <kbd class="kbd-hint">⌘K</kbd>
                  </button>
                  <button
                    class={"mode-btn" + (mode() === "edit" ? " active" : "")}
                    onClick={toggleMode}
                    title="Toggle rendered preview and editable Markdown (⌘/)"
                  >
                    {mode() === "preview" ? "Edit" : "Preview"}
                    <kbd class="kbd-hint">⌘/</kbd>
                  </button>
                  <Show when={currentPath()}>
                    {(p) => (
                      <button class="icon-btn danger" onClick={() => deleteNoteByPath(p())} title="Delete Note">
                        Delete
                      </button>
                    )}
                  </Show>
                </>
              }
            >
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

        <Show
          when={selectedFile()}
          fallback={
            <>
              <Show when={audioPath() || detectedSpeakers().length > 0}>
                <div class="recording-card">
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

              <Show when={mode() === "edit" && currentPath()}>
                <div class="md-toolbar">
                  <button class="icon-btn" onClick={() => insertSnippet("# ")}>H1</button>
                  <button class="icon-btn" onClick={() => insertSnippet("## ")}>H2</button>
                  <button class="icon-btn" onClick={() => insertSnippet("**bold**")}>B</button>
                  <button class="icon-btn" onClick={() => insertSnippet("`code`")}>Code</button>
                  <button class="icon-btn" onClick={() => insertSnippet("$$\nE = mc^2\n$$\n")}>Math</button>
                  <button class="icon-btn" onClick={() => insertSnippet("```mermaid\nflowchart LR\n  A[Start] --> B[End]\n```\n")}>Mermaid</button>
                </div>
              </Show>

              <section class={`workspace mode-${mode()}`}>
                <textarea
                  ref={editorRef}
                  class="editor"
                  value={markdown()}
                  placeholder="Write in Markdown & LaTeX ($E = mc^2$)..."
                  onInput={(e) => {
                    const v = e.currentTarget.value;
                    setMarkdown(v);
                    clearTimeout(saveTimer);
                    saveTimer = window.setTimeout(() => saveCurrent(v), 450);
                  }}
                />
                <article class="preview" innerHTML={previewHtml()} />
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
      </main>

      <Show when={copilotOpen()}>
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
        <aside class="copilot-pane" style={`width: ${copilotWidth()}px;`}>
          <div class="copilot-header">
            <span>Scribe Copilot · builtin/assistant</span>
            <div style="display:flex;gap:4px;">
              <Show when={canUndoCopilot()}>
                <button class="icon-btn" onClick={undoCopilotEdit} title="Undo last Copilot edit">↶ Undo</button>
              </Show>
              <button class="icon-btn" onClick={() => setCopilotOpen(false)}>✕</button>
            </div>
          </div>
          <div class="copilot-messages">
            <Show when={copilotMsgs().length === 0}>
              <div class="vp-empty">
                Ask about this note, your live phone class, Hindsight memory, or ask to edit / create notes with Mermaid diagrams.
              </div>
            </Show>
            <For each={copilotMsgs()}>
              {(m) => (
                <div class={`copilot-msg ${m.role}`}>
                  <Show when={m.tools && m.tools.length > 0}>
                    <div class="copilot-tools">
                      <For each={m.tools}>{(t) => <span class="copilot-tool-chip">{t}</span>}</For>
                    </div>
                  </Show>
                  <div innerHTML={renderMarkdownWithKatex(m.content)} />
                </div>
              )}
            </For>
          </div>
          <div class="copilot-input-row">
            <input
              ref={copilotInputRef}
              type="text"
              placeholder="Ask or edit this note..."
              value={copilotInput()}
              onInput={(e) => setCopilotInput(e.currentTarget.value)}
              onKeyDown={(e) => e.key === "Enter" && sendCopilot()}
            />
            <button class="icon-btn primary" disabled={copilotBusy()} onClick={sendCopilot}>
              {copilotBusy() ? "…" : "Send"}
            </button>
          </div>
        </aside>
      </Show>

      <Show when={ctxMenu()}>
        {(m) => (
          <div
            class="ctx-menu"
            style={`left: ${m().x}px; top: ${m().y}px;`}
            onClick={(e) => e.stopPropagation()}
          >
            <Show when={m().node.type === "folder"}>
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
          </div>
        )}
      </Show>
    </div>
  );
}
