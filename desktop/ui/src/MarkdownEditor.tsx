import { onCleanup, onMount } from "solid-js";
import { Annotation, EditorState, type Extension } from "@codemirror/state";
import {
  EditorView,
  ViewPlugin,
  type ViewUpdate,
  drawSelection,
  dropCursor,
  highlightActiveLine,
  highlightSpecialChars,
  keymap,
  placeholder,
  rectangularSelection,
} from "@codemirror/view";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { markdown, markdownLanguage } from "@codemirror/lang-markdown";
import { HighlightStyle, bracketMatching, indentOnInput, syntaxHighlighting } from "@codemirror/language";
import { highlightSelectionMatches, search, searchKeymap } from "@codemirror/search";
import { tags as t } from "@lezer/highlight";
import { liveMode, livePreview } from "./LivePreview";
import { formatKeys } from "./format";

// Shortcuts the app (or the native Scribe shell) owns globally: toggle mode,
// import picker. CodeMirror's defaults would otherwise swallow them.
const RESERVED_KEYS = new Set(["Mod-/", "Mod-i"]);

/** Marks transactions that mirror the file on disk (not user edits). */
const externalLoad = Annotation.define<boolean>();

const editorTheme = EditorView.theme({
  "&": {
    height: "100%",
    color: "var(--fg)",
    backgroundColor: "transparent",
    fontSize: "var(--note-size)",
  },
  "&.cm-focused": { outline: "none" },
  ".cm-scroller": {
    fontFamily: "var(--note-font)",
    lineHeight: "var(--note-leading)",
    overflow: "auto",
  },
  ".cm-content": {
    padding: "var(--note-top) var(--note-inset) 40vh",
    caretColor: "var(--fg-strong)",
    width: "100%",
    minWidth: "0",
  },
  ".cm-line": { padding: "0" },
  ".cm-cursor, .cm-dropCursor": { borderLeftColor: "var(--fg-strong)", borderLeftWidth: "2px" },
  "& .cm-cursorLayer": { animation: "none !important" },
  "&.cm-blinkOff .cm-cursorLayer": { visibility: "hidden" },
  "&.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground, .cm-selectionBackground, .cm-content ::selection":
    { backgroundColor: "color-mix(in srgb, var(--blue) 28%, transparent)" },
  ".cm-activeLine": { backgroundColor: "var(--surface-hover)" },
  ".cm-selectionMatch": { backgroundColor: "color-mix(in srgb, var(--amber) 22%, transparent)" },
  "&.cm-focused .cm-matchingBracket": {
    backgroundColor: "color-mix(in srgb, var(--blue) 22%, transparent)",
    outline: "none",
  },
  ".cm-placeholder": { color: "var(--fg-subtle)" },
  ".cm-searchMatch": {
    backgroundColor: "color-mix(in srgb, var(--amber) 30%, transparent)",
    outline: "1px solid color-mix(in srgb, var(--amber) 60%, transparent)",
  },
  ".cm-searchMatch.cm-searchMatch-selected": { backgroundColor: "color-mix(in srgb, var(--blue) 35%, transparent)" },
  ".cm-panels": {
    backgroundColor: "var(--surface-card)",
    color: "var(--fg)",
    fontFamily: '"IBM Plex Sans", -apple-system, BlinkMacSystemFont, sans-serif',
  },
  ".cm-panels.cm-panels-bottom": { borderTop: "1px solid var(--border)" },
  ".cm-panels.cm-panels-top": { borderBottom: "1px solid var(--border)" },
  ".cm-panel.cm-search": { padding: "6px 10px" },
  ".cm-panel.cm-search input, .cm-panel.cm-search button": {
    fontFamily: "inherit",
    fontSize: "12px",
    color: "var(--fg)",
    backgroundColor: "var(--bg)",
    border: "1px solid var(--border)",
    borderRadius: "6px",
    backgroundImage: "none",
  },
  ".cm-panel.cm-search label": { fontSize: "12px", color: "var(--fg-muted)" },
  ".cm-textfield": { padding: "3px 6px" },
  ".cm-button": { padding: "3px 8px" },
});

const markdownHighlight = HighlightStyle.define([
  ...[t.heading1, t.heading2, t.heading3].map((tag, i) => ({
    tag, fontWeight: "500", fontSize: ["1.9em", "1.45em", "1.2em"][i],
    lineHeight: "1.25", letterSpacing: "-0.015em", color: "var(--fg-strong)",
  })),
  { tag: [t.heading4, t.heading5, t.heading6], fontWeight: "700", color: "var(--fg-strong)" },
  { tag: t.strong, fontWeight: "700", color: "var(--fg-strong)" },
  { tag: t.emphasis, fontStyle: "italic" },
  { tag: t.strikethrough, textDecoration: "line-through" },
  { tag: [t.link, t.url], color: "var(--blue)" },
  { tag: t.monospace, fontFamily: '"Lilex", ui-monospace, monospace', fontSize: "0.9em", color: "var(--green)" },
  { tag: t.quote, color: "var(--fg-muted)", fontStyle: "italic" },
  { tag: [t.processingInstruction, t.meta, t.contentSeparator, t.labelName], color: "var(--fg-subtle)" },
  { tag: t.list, color: "var(--fg)" },
  { tag: [t.keyword, t.operator], color: "var(--blue)" },
  { tag: [t.string, t.special(t.string)], color: "var(--green)" },
  { tag: [t.comment], color: "var(--fg-subtle)", fontStyle: "italic" },
  { tag: [t.number, t.bool, t.atom], color: "var(--amber)" },
]);

const BLINK_MS = 600;

/** Blinks the cursor layer with a timer: on for BLINK_MS, off for BLINK_MS,
 * solid again right after any selection change or focus, idle when blurred. */
const timerCursorBlink = ViewPlugin.fromClass(
  class {
    timer = 0;
    readonly windowFocus = () => this.restart();
    constructor(readonly view: EditorView) {
      window.addEventListener('orb:window-focus', this.windowFocus);
      this.restart();
    }
    update(u: ViewUpdate) {
      if (u.selectionSet || u.focusChanged || u.docChanged) this.restart();
    }
    restart() {
      clearInterval(this.timer);
      this.timer = 0;
      const dom = this.view.dom;
      const inactive = document.documentElement.dataset.windowFocused === 'false';
      dom.classList.toggle("cm-blinkOff", inactive);
      if (inactive || !this.view.hasFocus) return;
      this.timer = window.setInterval(() => dom.classList.toggle("cm-blinkOff"), BLINK_MS);
    }
    destroy() {
      window.removeEventListener('orb:window-focus', this.windowFocus);
      clearInterval(this.timer);
      this.view.dom.classList.remove("cm-blinkOff");
    }
  }
);

/** Imperative handle the app uses instead of a reactive `value` prop: the
 * document lives in CodeMirror, so typing never re-renders Solid state. */
export interface MarkdownEditorApi {
  /** Show `doc`. A different note gets a fresh state (new undo history,
   * cursor at top); a reload of the same note is applied as a minimal edit
   * so the cursor and undo history survive. */
  load(doc: string, sameNote?: boolean): void;
  readonly view: EditorView;
  readonly scroller: HTMLElement;
  getDoc(): string;
  /** Insert at the selection as a normal undoable edit. */
  insert(snippet: string): void;
  focus(): void;
}

export interface MarkdownEditorProps {
  initialDoc: string;
  placeholder?: string;
  onReady: (api: MarkdownEditorApi) => void;
  /** Called on every edit (cheap: no document serialisation). */
  onChange: () => void;
  /** Called when the editor loses focus, used to flush pending saves. */
  onBlur?: () => void;
  /** Called just before the view is destroyed. */
  onDispose?: () => void;
}

export function editorExtensions(props: Pick<MarkdownEditorProps, "placeholder" | "onChange" | "onBlur">): Extension[] {
  const keys = [...defaultKeymap, ...historyKeymap, ...searchKeymap].filter(
    (b) => !b.key || !RESERVED_KEYS.has(b.key)
  );
  return [
    highlightSpecialChars(),
    history(),
    // CodeMirror's CSS blink animation makes WPE WebKit render frames nonstop
    // (every vblank in Scribe, thousands per second unthrottled), which keeps
    // the whole web -> Lean pipeline busy and makes selection feel slow. The
    // cursor blinks from a timer instead: two repaints per period.
    drawSelection({ cursorBlinkRate: 0 }),
    timerCursorBlink,
    dropCursor(),
    EditorState.allowMultipleSelections.of(true),
    indentOnInput(),
    bracketMatching(),
    rectangularSelection(),
    highlightActiveLine(),
    highlightSelectionMatches(),
    search({ top: true }),
    markdown({ base: markdownLanguage }),
    liveMode.of(livePreview),
    formatKeys,
    syntaxHighlighting(markdownHighlight),
    EditorView.lineWrapping,
    editorTheme,
    placeholder(props.placeholder ?? ""),
    keymap.of([...keys, indentWithTab]),
    EditorView.updateListener.of((u) => {
      // Content reloaded from disk is already saved; only user edits schedule a save.
      if (u.docChanged && !u.transactions.some((tr) => tr.annotation(externalLoad))) props.onChange();
    }),
    EditorView.domEventHandlers({
      blur: () => {
        props.onBlur?.();
        return false;
      },
    }),
  ];
}

export function MarkdownEditor(props: MarkdownEditorProps) {
  let host: HTMLDivElement | undefined;
  let view: EditorView | undefined;

  onMount(() => {
    const extensions = editorExtensions(props);
    const v = new EditorView({ state: EditorState.create({ doc: props.initialDoc, extensions }), parent: host! });
    view = v;
    props.onReady({
      load(doc, sameNote = false) {
        const cur = v.state.doc.toString();
        if (sameNote) {
          if (cur === doc) return;
          let start = 0;
          const max = Math.min(cur.length, doc.length);
          while (start < max && cur.charCodeAt(start) === doc.charCodeAt(start)) start++;
          let endCur = cur.length;
          let endDoc = doc.length;
          while (endCur > start && endDoc > start && cur.charCodeAt(endCur - 1) === doc.charCodeAt(endDoc - 1)) {
            endCur--;
            endDoc--;
          }
          v.dispatch({ changes: { from: start, to: endCur, insert: doc.slice(start, endDoc) }, annotations: externalLoad.of(true) });
          return;
        }
        const mode = liveMode.get(v.state) ?? livePreview;
        v.setState(EditorState.create({ doc, extensions }));
        if (mode !== livePreview) v.dispatch({ effects: liveMode.reconfigure(mode) });
      },
      view: v,
      scroller: v.scrollDOM,
      getDoc: () => v.state.doc.toString(),
      insert(snippet) {
        const range = v.state.selection.main;
        v.dispatch({
          changes: { from: range.from, to: range.to, insert: snippet },
          selection: { anchor: range.from + snippet.length },
          scrollIntoView: true,
          userEvent: "input.paste",
        });
        v.focus();
      },
      focus: () => v.focus(),
    });
  });

  onCleanup(() => {
    if (view) {
      props.onDispose?.();
      view.destroy();
      view = undefined;
    }
  });

  return <div ref={host} class="editor" />;
}
