import { For, Show, createEffect, createMemo, createSignal, onCleanup } from "solid-js";
import { Compartment, StateEffect } from "@codemirror/state";
import { EditorView, ViewPlugin, type ViewUpdate } from "@codemirror/view";
import { format, activeFormats, type Action } from "./format";
import "./editor-tools.css";

interface EditorToolsProps {
  view: EditorView;
  onAI: (prompt: string) => void;
  onExtract: () => void;
  onRecord: () => void;
}

const labels = {
  paragraph: "Paragraph", h1: "Heading 1", h2: "Heading 2", h3: "Heading 3",
  bullet: "Bulleted list", number: "Numbered list", task: "Task list", quote: "Quote",
  table: "Table", fence: "Code block", math: "Math", mermaid: "Mermaid diagram",
  image: "Image", link: "Link", wiki: "Wiki link", bold: "Bold", italic: "Italic",
  strike: "Strikethrough", code: "Inline code", highlight: "Highlight",
  copilot: "Ask Copilot", extract: "Extract to new note", record: "New recording",
  improve: "Improve writing", grammar: "Fix spelling and grammar", shorten: "Make shorter",
  summarize: "Summarize", explain: "Explain", expand: "Expand", translate: "Translate · EN / FR",
} satisfies Record<Action | "copilot" | "record" | "extract" | keyof typeof prompts, string>;
const prompts = {
  improve: "Improve the clarity and flow of this text while preserving its meaning and tone:",
  grammar: "Correct spelling and grammar in this text without changing its meaning:",
  shorten: "Make this text more concise while keeping the main points:",
  summarize: "Summarize the key points of this text:",
  explain: "Explain this text in plain language:",
  expand: "Expand this text with more detail, preserving its tone:",
  translate: "Translate this text into English, or into French if already in English:",
};
type Command = keyof typeof labels;
type Menu = "slash" | "structure" | "ai";
const hints: Partial<Record<Action, string>> = {
  bold: '⌘B', italic: '⌘⇧I', strike: '⌘⇧X', code: '⌘E', link: '⌘⇧K', highlight: '⌘⇧H',
  paragraph: '⌘⌥0', h1: '⌘⌥1', h2: '⌘⌥2', h3: '⌘⌥3', task: '⌘⇧9', number: '⌘⇧7', bullet: '⌘⇧8',
};
const structure: Action[] = ["paragraph", "h1", "h2", "h3", "bullet", "number", "task", "quote"];
const inline: Action[] = ["bold", "italic", "strike", "highlight", "code", "link"];
const commands: Command[] = [...structure, "table", "fence", "math", "mermaid", "image", "wiki", ...inline, "copilot", "record"];
const ai: Command[] = ["copilot", ...Object.keys(prompts) as (keyof typeof prompts)[]];
const aliases: Partial<Record<Command, string>> = {
  task: "todo to-do checkbox", bullet: "unordered", number: "ordered", paragraph: "text",
  math: "latex equation", mermaid: "flowchart", copilot: "ai", wiki: "note", fence: "snippet",
};
const paths = {
  plus: "M5 12h14M12 5v14", down: "M6 9l6 6 6-6", check: "M4 12l5 5L20 6",
  paragraph: "M12 20V4h7M16 4v16M12 4H9a4 4 0 0 0 0 8h3",
  h1: "M3 5v14M13 5v14M3 12h10M17 13l3-2v8", h2: "M3 5v14M13 5v14M3 12h10M16 13a2.5 2.5 0 1 1 4 2l-4 4h5",
  h3: "M3 5v14M13 5v14M3 12h10M16 11h5l-3 3a2.5 2.5 0 1 1-1.5 4",
  bullet: "M9 6h12M9 12h12M9 18h12M3 6h1M3 12h1M3 18h1",
  number: "M10 7h11M10 17h11M3 5l2-1v6M3 15a2 2 0 1 1 3 2l-3 3h4",
  task: "M20 12v7H4V4h11M9 10l3 3 9-9", quote: "M4 6h6v6l-4 6M4 6v6h6M14 6h6v6l-4 6M14 6v6h6",
  table: "M3 4h18v16H3zM3 9h18M3 14h18M10 9v11", fence: "M3 4h18v16H3zM9 9l-3 3 3 3M15 9l3 3-3 3",
  math: "M19 7V4H5l8 8-8 8h14v-3", mermaid: "M9 3h6v5H9zM3 16h6v5H3zM15 16h6v5h-6zM12 8v4M6 16v-4h12v4",
  image: "M3 4h18v16H3zM3 17l5-5 4 4 4-5 5 5M8 8h1", wiki: "M8 4H4v16h4M11 7H8v10h3M16 4h4v16h-4M13 7h3v10h-3",
  bold: "M7 4h6a4 4 0 0 1 0 8H7zm0 8h7a4 4 0 0 1 0 8H7z", italic: "M10 4h9M5 20h9M15 4 9 20",
  strike: "M17 7C16 2 6 3 7 8M4 12h16M17 15c1 6-10 7-11 2", code: "M7 7l-5 5 5 5M17 7l5 5-5 5M14 4l-4 16",
  highlight: "M6 13l10-10 5 5-10 10zM7 14l-4 4h5l2-1M3 21h18",
  link: "M10 14l4-4M8 11l-3 3a4 4 0 0 0 5 5l3-3M11 8l3-3a4 4 0 0 1 5 5l-3 3",
  copilot: "M10 4c1 6 2 7 8 8-6 1-7 2-8 8-1-6-2-7-8-8 6-1 7-2 8-8zM19 2v6M16 5h6",
  extract: "M12 5H4v15h15v-8M11 13 21 3M14 3h7v7", record: "M9 6a3 3 0 0 1 6 0v5a3 3 0 0 1-6 0zM5 10a7 7 0 0 0 14 0M12 17v4M9 21h6",
};
function Icon(props: { name: Command | keyof typeof paths }) {
  return <svg aria-hidden="true" viewBox="0 0 24 24" width="17" height="17" fill="none" stroke="currentColor"
    stroke-width={props.name === "bold" ? 2.8 : 1.8} stroke-linecap="round" stroke-linejoin="round">
    <path d={paths[props.name as keyof typeof paths] ?? paths.copilot} />
  </svg>;
}

export function EditorTools(props: EditorToolsProps) {
  let layer!: HTMLDivElement;
  const [menu, setMenu] = createSignal<Menu>();
  const [query, setQuery] = createSignal("");
  const [index, setIndex] = createSignal(0);
  const [selection, setSelection] = createSignal(false);
  const [plus, setPlus] = createSignal(false);
  const [active, setActive] = createSignal(new Set<Action>());
  const [manual, setManual] = createSignal(false);
  const items = createMemo(() => {
    if (menu() === "structure") return structure;
    if (menu() === "ai") return ai;
    const q = query().trim().toLowerCase();
    return commands.filter(id => `${id} ${labels[id]} ${aliases[id] ?? ""}`.toLowerCase().includes(q));
  });
  let slash = -1;
  let dragging = false, dismissed = false, frame = 0;
  function close() {
    slash = -1;
    setMenu(undefined);
    setManual(false);
    setQuery("");
    setIndex(0);
    schedule();
  }
  function open(kind: Menu) {
    close();
    props.view.focus();
    setSelection(false);
    setPlus(false);
    setManual(kind === "slash");
    setMenu(kind);
    if (kind === "slash") requestAnimationFrame(() => {
      if (manual()) layer.querySelector("input")?.focus({ preventScroll: true });
    });
  }
  function choose(id: Command) {
    const view = props.view;
    const start = slash, token = `/${query()}`;
    close();
    view.focus();
    if (start >= 0) {
      const end = view.state.selection.main.head;
      if (view.state.sliceDoc(start, end) !== token) return;
      view.dispatch({ changes: { from: start, to: end }, selection: { anchor: start }, userEvent: "delete" });
    }
    if (id === "extract") props.onExtract();
    else if (id === "record") props.onRecord();
    else if (id === "copilot") props.onAI("");
    else if (id in prompts) props.onAI(prompts[id as keyof typeof prompts]);
    else format(view, id as Action);
  }
  function schedule() {
    if (!frame) frame = requestAnimationFrame(position);
  }
  function position() {
    frame = 0;
    const view = props.view;
    if (dragging || view.composing) return;
    const range = view.state.selection.main;
    const focused = view.hasFocus || layer.contains(document.activeElement);
    const caret = focused && !view.state.readOnly ? view.coordsAtPos(range.head, !range.empty && range.head === range.to ? -1 : 1) : null;
    const bounds = view.scrollDOM.getBoundingClientRect();
    if (!caret || caret.bottom <= bounds.top || caret.top >= bounds.bottom || !bounds.width) {
      setSelection(false);
      setPlus(false);
      if (menu()) close();
      return;
    }
    const origin = layer.getBoundingClientRect();
    const inset = parseFloat(getComputedStyle(view.contentDOM).paddingLeft) || 0;
    const left = Math.max(bounds.left, 0), right = Math.min(bounds.right, window.innerWidth);
    const top = Math.max(bounds.top, 0) + 4, bottom = Math.min(bounds.bottom, window.innerHeight) - 4;
    const gutter = left + Math.max(0, inset - 29);
    setPlus(range.empty && !menu() && view.hasFocus && inset >= 18);
    setSelection(!range.empty && !dismissed && !menu());
    const add = layer.querySelector<HTMLElement>(".et-plus");
    if (add) {
      add.style.left = `${gutter - origin.left}px`;
      add.style.top = `${(caret.top + caret.bottom) / 2 - origin.top}px`;
      add.style.width = `${Math.min(23, inset - 1)}px`;
    }
    const popup = layer.querySelector<HTMLElement>(".et-popup");
    if (!popup) return;
    const above = caret.top - top - 7, below = bottom - caret.bottom - 7;
    popup.style.maxWidth = `${Math.max(0, right - left - 12)}px`;
    popup.style.maxHeight = `${Math.max(0, above, below)}px`;
    const { offsetWidth: width, offsetHeight: height } = popup;
    const preferAbove = !range.empty && (range.head < range.anchor || view.state.doc.lineAt(range.from).number === view.state.doc.lineAt(range.to).number);
    const up = preferAbove ? above >= height || above > below : below < height && above > below;
    const x = manual() ? gutter : caret.left - (range.empty ? 0 : width / 2);
    popup.style.left = `${Math.max(left + 6, Math.min(x, right - width - 6)) - origin.left}px`;
    popup.style.top = `${(up ? caret.top - height - 7 : caret.bottom + 7) - origin.top}px`;
    popup.style.visibility = "visible";
  }
  function keydown(event: KeyboardEvent) {
    if (event.isComposing || event.ctrlKey || event.metaKey || event.altKey) return;
    if (event.key === "Escape" && (menu() || selection())) {
      if (!menu()) dismissed = true;
      close();
      props.view.focus();
    } else if (!menu() || !items().length) return;
    else if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      const count = items().length;
      setIndex(i => (i + (event.key === "ArrowDown" ? 1 : -1) + count) % count);
      layer.querySelector('[aria-selected="true"]')?.scrollIntoView({ block: "nearest" });
    } else if (event.key === "Enter" || event.key === "Tab") choose(items()[index()]);
    else return;
    event.preventDefault();
    event.stopPropagation();
  }

  createEffect(() => {
    const view = props.view;
    const slot = new Compartment();
    let disposed = false;
    // Loading a different note replaces the entire CodeMirror state, including local extensions.
    const listener = ViewPlugin.define(() => ({
      update(update: ViewUpdate) {
        if (update.selectionSet || update.docChanged) {
          dismissed = false;
          const { state } = update;
          const { head, empty } = state.selection.main;
          const typing = update.transactions.some(t => t.isUserEvent("input.type") || t.isUserEvent("delete.backward"));
          const lineStart = state.doc.lineAt(head).from;
          const match = typing && empty && head === state.doc.lineAt(head).to && head - lineStart < 60 && state.selection.ranges.length === 1 &&
            state.sliceDoc(lineStart, head).match(/^\s*\/([\w-]*)$/);
          if (match && (slash === head - match[1].length - 1 || (!match[1] && update.transactions.some(t => t.isUserEvent("input.type"))))) {
            slash = head - match[1].length - 1;
            setManual(false);
            setQuery(match[1]);
            setIndex(0);
            setMenu("slash");
          } else if (menu()) close();
          if (!empty && !dragging) setActive(activeFormats(view));
        }
        if (update.geometryChanged || update.viewportChanged || update.focusChanged || update.docChanged || update.selectionSet) schedule();
      },
      destroy() { queueMicrotask(attach); },
    }));
    function attach() {
      if (disposed || slot.get(view.state)) return;
      close();
      view.dispatch({ effects: StateEffect.appendConfig.of(slot.of(listener)) });
    }
    function down(e: PointerEvent) {
      if (layer.contains(e.target as Node)) return;
      dragging = view.contentDOM.contains(e.target as Node);
      setSelection(false);
      setPlus(false);
      close();
    }
    function release() {
      if (!dragging) return;
      dragging = false;
      dismissed = false;
      if (!view.state.selection.main.empty) setActive(activeFormats(view));
      schedule();
    }
    let restoreFocus = false;
    function cancel(event: Event) {
      if (dragging) {
        // CodeMirror stops its edge-scroll timer on a no-buttons document move.
        // Don't synthesize mouseup (which can change the selection) or bubble to window.
        view.contentDOM.ownerDocument.dispatchEvent(new MouseEvent('mousemove', { buttons: 0 }));
      }
      dragging = false;
      dismissed = true;
      const hadFocus = layer.contains(document.activeElement);
      setSelection(false);
      setPlus(false);
      close();
      if (event.type !== 'pointercancel') restoreFocus ||= hadFocus;
      else if (hadFocus) view.focus();
    }
    function windowFocus(event: Event) {
      if (!(event instanceof CustomEvent)) return;
      if (event.detail === false) cancel(event);
      else if (event.detail === true) resume();
    }
    function resume() {
      if (restoreFocus && document.activeElement === document.body) view.focus();
      restoreFocus = false;
      schedule();
    }
    const resize = new ResizeObserver(schedule);
    resize.observe(view.scrollDOM);
    resize.observe(view.contentDOM);
    attach();
    if (!view.state.selection.main.empty) setActive(activeFormats(view));
    document.addEventListener("pointerdown", down, true);
    window.addEventListener("pointerup", release, true);
    window.addEventListener("pointercancel", cancel, true);
    window.addEventListener("blur", cancel);
    window.addEventListener("orb:window-focus", windowFocus);
    window.addEventListener("focus", resume);
    window.addEventListener("resize", schedule);
    view.scrollDOM.addEventListener("scroll", schedule);
    view.contentDOM.addEventListener("compositionend", schedule);
    view.contentDOM.addEventListener("keydown", keydown, true);
    layer.addEventListener("keydown", keydown, true);
    layer.addEventListener("focusout", schedule);
    onCleanup(() => {
      disposed = true;
      resize.disconnect();
      document.removeEventListener("pointerdown", down, true);
      window.removeEventListener("pointerup", release, true);
      window.removeEventListener("pointercancel", cancel, true);
      window.removeEventListener("blur", cancel);
      window.removeEventListener("orb:window-focus", windowFocus);
      window.removeEventListener("focus", resume);
      window.removeEventListener("resize", schedule);
      view.scrollDOM.removeEventListener("scroll", schedule);
      view.contentDOM.removeEventListener("compositionend", schedule);
      view.contentDOM.removeEventListener("keydown", keydown, true);
      layer.removeEventListener("keydown", keydown, true);
      layer.removeEventListener("focusout", schedule);
      if (slot.get(view.state)) view.dispatch({ effects: slot.reconfigure([]) });
      cancelAnimationFrame(frame);
      frame = 0;
    });
  });

  return <div class="et-layer" ref={layer} onMouseDown={e => { if (!(e.target instanceof HTMLInputElement)) e.preventDefault(); }}>
    <Show when={plus()}>
      <button type="button" class="et-plus" title="Insert block (/)" aria-label="Insert block" onClick={() => open("slash")}><Icon name="plus" /></button>
    </Show>
    <Show when={selection()}>
      <div class="et-popup et-selection" role="toolbar" aria-label="Format selection">
        <button type="button" data-action="structure" aria-label="Text style" title="Text style and lists" onClick={() => open("structure")}>
          <Icon name={structure.find(id => active().has(id)) ?? "paragraph"} /><Icon name="down" />
        </button>
        <i />
        <For each={inline}>{id => <button type="button" data-action={id} title={`${labels[id]} (${hints[id]})`} aria-label={labels[id]}
          aria-pressed={active().has(id)} onClick={() => choose(id)}><Icon name={id} /></button>}</For>
        <i />
        <button type="button" data-action="extract" title={labels.extract} aria-label={labels.extract} onClick={() => choose("extract")}><Icon name="extract" /></button>
        <button type="button" data-action="ai" title="AI writing tools" aria-label="AI writing tools" onClick={() => open("ai")}><Icon name="copilot" />AI</button>
      </div>
    </Show>
    <Show when={menu()}>
      <div class="et-popup et-menu" data-menu={menu()}>
        <Show when={manual()} fallback={<div class="et-caption">{menu() === "ai" ? "Writing tools" : menu() === "structure" ? "Text style" : "Insert"}</div>}>
          <input aria-label="Filter commands" placeholder="Filter commands…" onInput={e => { setQuery(e.currentTarget.value); setIndex(0); schedule(); }} />
        </Show>
        <div role="listbox" aria-label="Editor commands">
          <For each={items()} fallback={<div class="et-caption">No matching commands</div>}>{(id, i) =>
            <button type="button" role="option" data-action={id} aria-selected={i() === index()} tabIndex={-1}
              onPointerMove={() => setIndex(i())} onClick={() => choose(id)}>
              <Icon name={id} />{labels[id]}
              <Show when={hints[id as Action] && !(menu() === 'structure' && active().has(id as Action))}><kbd>{hints[id as Action]}</kbd></Show>
              <Show when={menu() === "structure" && active().has(id as Action)}><Icon name="check" /></Show>
            </button>}
          </For>
        </div>
      </div>
    </Show>
  </div>;
}
