import { isolateHistory } from "@codemirror/commands";
import { syntaxTree } from "@codemirror/language";
import { EditorSelection, Prec, type EditorState, type Extension, type SelectionRange } from "@codemirror/state";
import { EditorView, keymap } from "@codemirror/view";

export type Action = "paragraph" | "h1" | "h2" | "h3" | "bold" | "italic" | "strike" | "code" |
  "link" | "image" | "bullet" | "number" | "task" | "quote" | "table" | "math" | "mermaid" |
  "fence" | "highlight" | "wiki";

const prefixes = {
  paragraph: "", h1: "# ", h2: "## ", h3: "### ", quote: "> ",
  bullet: "- ", number: "1. ", task: "- [ ] ",
};
type LineAction = keyof typeof prefixes;

function prefix(text: string) {
  const indent = text.match(/^\s*/)![0].length;
  const mark = text.slice(indent).match(/^(?:#{1,6}(?:\s+|$)|> ?|(?:[-+*]|\d+[.)])\s+(?:\[[ xX]\](?:\s+|$))?)/)?.[0] ?? "";
  const action: LineAction | undefined = !mark ? "paragraph" : mark.startsWith(">") ? "quote" :
    mark.startsWith("#") ? (["h1", "h2", "h3"] as const)[mark.trim().length - 1] :
    mark.includes("[") ? "task" : /^\d/.test(mark) ? "number" : "bullet";
  return { indent, mark, action };
}

function lines(state: EditorState, range: SelectionRange) {
  const first = state.doc.lineAt(range.from).number;
  // Selecting through a newline doesn't include the next line.
  const last = state.doc.lineAt(Math.max(range.from, range.to - 1)).number;
  const result = [];
  for (let i = first; i <= last; i++) {
    const line = state.doc.line(i);
    if (first === last || line.text.trim()) result.push({ line, ...prefix(line.text) });
  }
  return result;
}

function lineEdit(state: EditorState, action: LineAction) {
  const seen = new Set<number>();
  const edits = [];
  for (const range of state.selection.ranges) {
    const rows = lines(state, range);
    const remove = rows.every(row => row.action === action);
    let index = 1;
    for (const { line, indent, mark, action: current } of rows) {
      if (seen.has(line.number)) continue;
      seen.add(line.number);
      const from = line.from + indent;
      const insert = remove ? "" : action === "number" ? `${index++}. ` :
        current === action ? mark : prefixes[action];
      if (insert !== mark) edits.push({ from, to: from + mark.length, insert });
    }
  }
  const changes = state.changes(edits);
  return { changes, selection: state.selection.map(changes, 1) };
}

const marks: Partial<Record<Action, string>> = {
  bold: "**", italic: "*", code: "`", strike: "~~", highlight: "==", math: "$", wiki: "[[",
};
const nodes: Record<string, Action> = {
  StrongEmphasis: "bold", Emphasis: "italic", Strikethrough: "strike", InlineCode: "code",
  Link: "link", Image: "image", FencedCode: "fence", Table: "table",
};

type Span = { from: number; to: number; start: number; end: number };

// Track both the complete markup and its editable body. A caret inside a
// parsed span can toggle it off without having to select the delimiters.
function spans(state: EditorState, range: SelectionRange) {
  const result = new Map<Action, Span>();
  const { from, to } = range;
  const tree = syntaxTree(state);
  for (let node = tree.resolveInner(from, 1); node; node = node.parent!) {
    let action = nodes[node.name];
    if (!action || node.to < to || result.has(action)) continue;
    let start = node.firstChild?.to ?? node.from;
    let end = node.lastChild?.from ?? node.to;
    if (action === "link" || action === "image") {
      const close = node.getChildren("LinkMark")[1];
      if (!close || state.sliceDoc(close.to, close.to + 1) !== "(") continue;
      end = close.from;
    } else if (action === "fence") {
      const info = node.getChild("CodeInfo");
      if (info && state.sliceDoc(info.from, info.to).trim() === "mermaid") action = "mermaid";
      start = state.doc.lineAt(node.from).to + 1;
      if (node.lastChild?.name !== "CodeMark") continue;
      end = Math.max(start, end - 1);
    }
    result.set(action, { from: node.from, to: node.to, start, end });
  }

  // Scribe-specific delimiters aren't all part of the Markdown grammar.
  const line = state.doc.lineAt(from);
  if (!result.has("code") && !result.has("fence") && !result.has("mermaid")) {
    for (const match of line.text.matchAll(/\[\[[^\]]*\]\]|==.+?==|(?<![\\$])\$[^$\n]+\$(?!\$)/g)) {
      const left = line.from + match.index;
      const right = left + match[0].length;
      if (left > from || right < to || from === right) continue;
      const action = match[0][0] === "$" ? "math" : match[0][0] === "=" ? "highlight" : "wiki";
      const width = marks[action]!.length;
      result.set(action, { from: left, to: right, start: left + width, end: right - width });
    }
  }
  if (from >= 3 && state.sliceDoc(from - 3, from) === "$$\n" && state.sliceDoc(to, to + 3) === "\n$$") {
    result.set("math", { from: from - 3, to: to + 3, start: from, end: to });
  }
  // Also recognize freshly inserted empty pairs and multiline selections.
  for (const [key, open] of Object.entries(marks)) {
    const action = key as Action;
    if (result.has(action) || from < open.length) continue;
    const close = action === "wiki" ? "]]" : open;
    const left = from - open.length, right = to + close.length;
    if (state.sliceDoc(left, from) !== open || state.sliceDoc(to, right) !== close) continue;
    if (action === "italic" && state.sliceDoc(left - 1, left) === "*" && state.sliceDoc(right, right + 1) === "*") continue;
    result.set(action, { from: left, to: right, start: from, end: to });
  }
  return result;
}

export function activeFormats(view: EditorView): Set<Action> {
  const { state } = view;
  const range = state.selection.main;
  const active = new Set(spans(state, range).keys());
  const rows = lines(state, range);
  const first = rows[0]?.action;
  if (first && rows.every(row => row.action === first)) active.add(first);
  return active;
}

function editRange(state: EditorState, range: SelectionRange, action: Action, url?: string) {
  const { from, to } = range;
  const text = state.sliceDoc(from, to);
  const select = (a: number, b: number) => range.anchor > range.head ? EditorSelection.range(b, a) : EditorSelection.range(a, b);
  function replace(insert: string, offset: number, length = 0) {
    return { changes: { from, to, insert }, range: select(from + offset, from + offset + length) };
  }
  const existing = spans(state, range).get(action);
  if (existing && action !== "table" && !url) {
    const { from: left, to: right, start, end } = existing;
    const map = (pos: number) => left + Math.max(0, Math.min(pos, end) - start);
    // Delete only delimiters: multiple cursors may share the same span.
    return { changes: [{ from: left, to: start }, { from: end, to: right }], range: select(map(from), map(to)) };
  }
  if (action === "image" || action === "link") {
    const open = action === "image" ? "![" : "[";
    const label = text || (action === "image" ? "alt text" : "link text");
    const target = url ?? "https://";
    const insert = `${open}${label}](${target})`;
    return !text || url ? replace(insert, open.length, label.length) : replace(insert, open.length + label.length + 2, target.length);
  }
  if (action === "table" || action === "mermaid" || action === "fence" || (action === "math" && text.includes("\n"))) {
    const before = from > state.doc.lineAt(from).from ? "\n" : "";
    const after = to < state.doc.lineAt(to).to ? "\n" : "";
    if (action === "table") {
      const cell = text.replace(/\n/g, "<br>").replaceAll("|", "\\|") || "Column 1";
      return replace(`${before}| ${cell} | Column 2 |\n| --- | --- |\n|  |  |${after}`, before.length + 2, cell.length);
    }
    const fence = action === "math" ? "$$" : ticks(text, 3);
    const open = before + fence + (action === "mermaid" ? "mermaid" : "") + "\n";
    const body = text || (action === "mermaid" ? "graph TD\n  A --> B" : "");
    return replace(open + body + "\n" + fence + after, open.length, body.length);
  }
  const mark = action === "code" ? ticks(text, 1) : marks[action]!;
  const pad = action === "code" && /^`|`$/.test(text) ? " " : "";
  const close = action === "wiki" ? "]]" : mark;
  return replace(mark + pad + text + pad + close, mark.length + pad.length, text.length);
}

function ticks(text: string, minimum: number) {
  for (const match of text.matchAll(/`+/g)) minimum = Math.max(minimum, match[0].length + 1);
  return "`".repeat(minimum);
}

function apply(view: EditorView, action: Action, url?: string) {
  const { state } = view;
  if (state.readOnly) return;
  const edit = action in prefixes ? lineEdit(state, action as LineAction) :
    state.changeByRange(range => editRange(state, range, action, url));
  view.dispatch({ ...edit, annotations: isolateHistory.of("full"), userEvent: url ? "input.paste" : "input.format", scrollIntoView: true });
}

export function format(view: EditorView, action: Action): void {
  apply(view, action);
  view.focus();
}

const shortcuts: [string, Action][] = [
  ["Mod-b", "bold"], ["Mod-Shift-i", "italic"], ["Mod-Shift-x", "strike"], ["Mod-e", "code"],
  ["Mod-Shift-k", "link"], ["Mod-Shift-h", "highlight"], ["Mod-Shift-7", "number"],
  ["Mod-Shift-8", "bullet"], ["Mod-Shift-9", "task"], ["Mod-Shift-.", "quote"],
  ["Mod-Alt-0", "paragraph"], ["Mod-Alt-1", "h1"], ["Mod-Alt-2", "h2"], ["Mod-Alt-3", "h3"],
];

// Leave Enter and Backspace to lang-markdown's list/quote keymap.
export const formatKeys: Extension = Prec.high([
  keymap.of(shortcuts.map(([key, action]) => ({ key, run(view) {
    if (view.state.readOnly) return false;
    format(view, action);
    return true;
  } }))),
  EditorView.domEventHandlers({
    paste(event, view) {
      const { state } = view;
      if (state.readOnly || state.selection.ranges.some(range => range.empty)) return false;
      const url = event.clipboardData?.getData("text/plain").trim();
      if (!url || !/^https?:\/\/[^\s<>]+$/i.test(url) || !URL.canParse(url)) return false;
      apply(view, "link", url.replaceAll("(", "%28").replaceAll(")", "%29"));
      return true;
    },
  }),
]);
