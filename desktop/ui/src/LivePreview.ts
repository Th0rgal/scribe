import { syntaxTree } from "@codemirror/language";
import mermaid from 'mermaid';
import { Compartment, EditorState, type Extension, type Range } from "@codemirror/state";
import { Decoration, EditorView, ViewPlugin, WidgetType, type ViewUpdate } from "@codemirror/view";
import { renderKatexSafe } from "./katexRender";
import { extractMathSpans } from "./mathParser";

export const liveMode = new Compartment();

class TaskBox extends WidgetType {
  constructor(readonly checked: boolean) { super(); }
  eq(other: TaskBox) { return this.checked === other.checked; }
  toDOM(view: EditorView) {
    const box = view.dom.ownerDocument.createElement("input");
    box.type = "checkbox";
    box.className = "cm-live-task";
    box.checked = this.checked;
    box.disabled = view.state.readOnly || !view.state.facet(EditorView.editable);
    box.setAttribute("aria-label", "Task complete");
    box.onmousedown = event => event.preventDefault();
    box.onchange = () => {
      if (view.state.readOnly || !view.state.facet(EditorView.editable)) return;
      // Widgets can be reused after edits above them. Resolve the current position.
      const from = view.posAtDOM(box);
      if (!/^\[[ xX]\]$/.test(view.state.sliceDoc(from, from + 3))) return;
      view.dispatch({
        changes: { from: from + 1, to: from + 2, insert: box.checked ? "x" : " " },
        userEvent: "input.task",
      });
    };
    return box;
  }
}

class Bullet extends WidgetType {
  toDOM(view: EditorView) {
    const el = view.dom.ownerDocument.createElement("span");
    el.className = "cm-live-bullet";
    el.textContent = "•";
    return el;
  }
  ignoreEvent() { return false; }
}

class Formula extends WidgetType {
  constructor(readonly tex: string, readonly display: boolean) { super(); }
  eq(other: Formula) { return this.tex === other.tex && this.display === other.display; }
  ignoreEvent() { return false; }
  toDOM(view: EditorView) {
    const el = view.dom.ownerDocument.createElement("span");
    el.className = this.display ? "cm-live-display" : "cm-live-math";
    const result = renderKatexSafe(this.tex, this.display);
    el.innerHTML = result.html;
    if (result.error) el.title = result.error;
    return el;
  }
}

// Keep the source editable; diagrams are expensive, so only render one on demand.
class Diagram extends WidgetType {
  constructor(readonly source: string) { super(); }
  eq(other: Diagram) { return this.source === other.source; }
  toDOM(view: EditorView) {
    const details = document.createElement('details');
    details.className = 'cm-live-diagram';
    const summary = document.createElement('summary');
    summary.textContent = 'Preview diagram';
    const output = document.createElement('span');
    details.append(summary, output);
    details.ontoggle = async () => {
      view.requestMeasure();
      if (!details.open || output.childNodes.length) return;
      output.textContent = 'Rendering…';
      try {
        if (!details.isConnected) return;
        const { svg } = await mermaid.render(`scribeDiagram${++diagramId}`, this.source);
        output.innerHTML = svg;
      } catch { output.textContent = 'Check the Mermaid syntax.'; }
      if (details.isConnected) view.requestMeasure();
    };
    return details;
  }
}
let diagramId = 0;

const hidden = Decoration.replace({});
const bullet = Decoration.replace({ widget: new Bullet() });
const codeLine = Decoration.line({ class: "cm-live-code" });
const quoteLine = Decoration.line({ class: "cm-live-quote" });
const inlineCode = Decoration.mark({ class: "cm-live-inline" });
const link = Decoration.mark({ class: "cm-live-link" });

// Expand each cursor/selection to complete source lines. Moving within a line
// needn't touch the preview, and rectangular selections retain all their ranges.
function editingLines(state: EditorState) {
  return state.selection.ranges.map(r => ({
    from: state.doc.lineAt(r.from).from, to: state.doc.lineAt(r.to).to,
  }));
}

function preview(view: EditorView, editing: ReturnType<typeof editingLines>) {
  const { state } = view;
  const { doc } = state;
  const tree = syntaxTree(state);
  const ranges: Range<Decoration>[] = [];
  const active = (from: number, to: number) => editing.some(r => r.from <= to && r.to >= from);

  for (const { from, to } of view.visibleRanges) {
    // ViewPlugin replacements must never cover a line break. Preserve native
    // line geometry and source positions even for multiline display equations.
    function replace(start: number, end: number, deco = hidden) {
      if (start < from || end > to || start >= end || active(start, end)) return;
      while (start < end) {
        const stop = Math.min(end, doc.lineAt(start).to);
        if (stop > start) ranges.push(deco.range(start, stop));
        start = stop + 1;
        deco = hidden;
      }
    }

    const math: { start: number; end: number }[] = [];
    const fullySelected = editing.some(r => r.from <= from && r.to >= to);
    const text = fullySelected ? "" : state.sliceDoc(from, to);
    if (/\$|\\[[(]/.test(text)) {
      for (const span of extractMathSpans(text)) {
        const start = from + span.rawStart, end = from + span.rawEnd;
        if (active(start, end)) continue;
        // A visible range can start inside a fence, past its opening marker.
        const node = tree.resolveInner(start, 1);
        let excluded = false;
        for (let n: typeof node | null = node; n; n = n.parent) {
          if (/^(FencedCode|CodeBlock|InlineCode|URL|LinkTitle|LinkLabel|HTMLBlock|HTMLTag)$/.test(n.name)) {
            excluded = true;
            break;
          }
        }
        if (excluded) continue;
        math.push({ start, end });
        replace(start, end, Decoration.replace({ widget: new Formula(span.tex, span.display) }));
      }
    }

    // Highlight and note references are Scribe extensions, not CommonMark nodes.
    for (const match of text.matchAll(/==([^=\n]+)==|\[\[([^\]\n]+)\]\]/g)) {
      const start = from + match.index, end = start + match[0].length;
      if (math.some(m => start < m.end && end > m.start)) continue;
      const node = tree.resolveInner(start, 1);
      if (node.name !== 'Paragraph' && !node.name.startsWith('ATXHeading')) continue;
      ranges.push((match[1] ? Decoration.mark({ class: 'cm-live-highlight' }) : link).range(start + 2, end - 2));
      if (!active(start, end)) {
        replace(start, start + 2);
        replace(end - 2, end);
      }
    }

    let formula = 0;
    tree.iterate({ from, to, enter(ref) {
      const { name, from: start, to: end } = ref;
      if (end <= from || start >= to) return false;
      while (formula < math.length && math[formula].end <= start) formula++;
      if (formula < math.length && start >= math[formula].start && end <= math[formula].end) return false;

      // The editor's Markdown HighlightStyle already supplies heading sizes,
      // strong/emphasis, strike, quote and monospace typography in both modes.
      switch (name) {
        case "HeaderMark": {
          const line = doc.lineAt(start);
          const space = start === ref.node.parent?.from && end < line.to && /[ \t]/.test(state.sliceDoc(end, end + 1));
          replace(start, end + (space ? 1 : 0));
          break;
        }
        case "EmphasisMark":
        case "StrikethroughMark":
        case "CodeMark":
        case "CodeInfo":
          replace(start, end);
          break;
        case "InlineCode":
          ranges.push(inlineCode.range(start, end));
          break;
        case "FencedCode":
        case "CodeBlock": {
          if (name === 'FencedCode' && start >= from && start < to && end - start < 50000 && !active(start, end)) {
            const first = doc.lineAt(start);
            const lastLine = doc.lineAt(end);
            if (/^\s*```mermaid\s*$/.test(first.text) && /^\s*```\s*$/.test(lastLine.text)) {
              const source = state.sliceDoc(first.to + 1, lastLine.from);
              ranges.push(Decoration.widget({ widget: new Diagram(source), side: -1 }).range(start));
            }
          }
          const last = Math.min(end, to);
          for (let pos = doc.lineAt(Math.max(start, from)).from; pos <= last;) {
            if (pos >= from) ranges.push(codeLine.range(pos));
            pos = doc.lineAt(pos).to + 1;
          }
          break;
        }
        case "QuoteMark": {
          const line = doc.lineAt(start);
          if (line.from >= from) ranges.push(quoteLine.range(line.from));
          replace(start, end + (state.sliceDoc(end, end + 1) === " " ? 1 : 0));
          break;
        }
        case "ListMark": {
          const mark = ref.node;
          if (mark.parent?.parent?.name !== "BulletList") break;
          const next = mark.nextSibling;
          if (next?.name === "Task" && next.from <= doc.lineAt(start).to) replace(start, next.from);
          else replace(start, end, bullet);
          break;
        }
        case "TaskMarker":
          replace(start, end, Decoration.replace({ widget: new TaskBox(state.sliceDoc(start + 1, start + 2) !== " ") }));
          break;
        case "Link":
        case "Autolink": {
          const [open, close] = ref.node.getChildren("LinkMark");
          if (!open || !close || close.from <= open.to) break;
          ranges.push(link.range(open.to, close.from));
          if (start >= from && end <= to && !active(start, end)) {
            replace(start, open.to);
            replace(close.from, end);
          }
          break;
        }
      }
    } });
  }
  return Decoration.set(ranges, true);
}

const decorations = ViewPlugin.fromClass(class {
  editing: ReturnType<typeof editingLines>;
  decorations: ReturnType<typeof preview>;
  // Revealing a wrapped URL under the pointer moves subsequent lines before
  // CodeMirror can hit-test them. Freeze the editing lines, not the viewport:
  // autoscroll still needs decorations for newly visible text.
  pointer: number | null = null;
  down = (event: PointerEvent) => {
    if (event.isPrimary && event.button === 0) this.pointer = event.pointerId;
  };
  release = (event: Event) => {
    if (event instanceof CustomEvent && event.detail !== false) return;
    if (this.pointer === null || ('pointerId' in event && event.pointerId !== this.pointer)) return;
    this.pointer = null;
    // Reconcile even if mouseup itself doesn't change the selection.
    this.view.dispatch({});
  };
  constructor(readonly view: EditorView) {
    this.editing = editingLines(view.state);
    this.decorations = preview(view, this.editing);
    view.contentDOM.addEventListener('pointerdown', this.down, true);
    const win = view.contentDOM.ownerDocument.defaultView!;
    for (const name of ['pointerup', 'pointercancel', 'dragend']) win.addEventListener(name, this.release, true);
    // Element blur during initial focus transfer must not thaw a new drag.
    win.addEventListener('blur', this.release);
    win.addEventListener('orb:window-focus', this.release);
  }
  destroy() {
    this.view.contentDOM.removeEventListener('pointerdown', this.down, true);
    const win = this.view.contentDOM.ownerDocument.defaultView!;
    for (const name of ['pointerup', 'pointercancel', 'dragend']) win.removeEventListener(name, this.release, true);
    win.removeEventListener('blur', this.release);
    win.removeEventListener('orb:window-focus', this.release);
  }
  update(update: ViewUpdate) {
    if (update.docChanged) this.pointer = null;
    const next = this.pointer === null ? editingLines(update.state) : this.editing;
    if (update.docChanged || update.viewportChanged || syntaxTree(update.startState) !== syntaxTree(update.state)
      || next.length !== this.editing.length || next.some((r, i) => r.from !== this.editing[i].from || r.to !== this.editing[i].to)) {
      this.editing = next;
      this.decorations = preview(update.view, next);
    }
  }
}, { decorations: plugin => plugin.decorations });

export const livePreview: Extension = [decorations, EditorView.baseTheme({
  ".cm-live-link": { color: "var(--blue)", textDecoration: "underline", textUnderlineOffset: "0.15em" },
  ".cm-live-highlight": { backgroundColor: "color-mix(in srgb, var(--amber) 24%, transparent)" },
  ".cm-live-bullet": { color: "var(--fg-muted)" },
  ".cm-live-task": { margin: "0", verticalAlign: "middle", accentColor: "var(--green)", cursor: "pointer" },
  ".cm-line.cm-live-quote": { borderLeft: "3px solid var(--border-specular)", paddingLeft: "0.8em" },
  ".cm-live-inline": { backgroundColor: "var(--surface-hover)", borderRadius: "5px", padding: "2px 5px" },
  ".cm-line.cm-live-code": {
    backgroundColor: "var(--surface-card)", padding: "0 14px", fontFamily: '"Lilex", ui-monospace, monospace',
  },
  ".cm-live-display": { display: "inline-block", width: "100%", verticalAlign: "middle", overflowX: "auto" },
  ".cm-live-display .katex-display": { margin: "0.25em 0" },
})];
