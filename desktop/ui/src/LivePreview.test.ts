// @vitest-environment jsdom
import { describe, expect, it } from 'vitest';
import { EditorView } from '@codemirror/view';
import { markdown, markdownLanguage } from '@codemirror/lang-markdown';
import { history, undo } from '@codemirror/commands';
import { liveMode, livePreview } from './LivePreview';

describe('live Markdown', () => {
  it('reveals source on the active line and never changes the file when switching modes', () => {
    const doc = '# Title\n\nSome **words** and `code`\n\n==important==\n\n- [ ] Read';
    const view = new EditorView({ doc, parent: document.body, extensions: [history(), markdown({base: markdownLanguage}), liveMode.of(livePreview)] });
    try {
      expect(view.contentDOM.textContent).toContain('Some words and code');
      expect(view.contentDOM.querySelector('.cm-live-highlight')?.textContent).toBe('important');
      view.dispatch({selection: {anchor: doc.indexOf('words')}});
      expect(view.contentDOM.textContent).toContain('**words**');
      expect(view.contentDOM.textContent).not.toContain('# Title');
      const checkbox = view.contentDOM.querySelector<HTMLInputElement>('.cm-live-task');
      expect(checkbox).toBeTruthy();
      checkbox!.click();
      expect(view.state.doc.toString()).toBe(doc.replace('[ ]', '[x]'));
      view.dispatch({effects: liveMode.reconfigure([])});
      expect(view.contentDOM.textContent).toContain('- [x] Read');
      expect(undo(view)).toBe(true);
      expect(view.state.doc.toString()).toBe(doc);
    } finally { view.destroy(); }
  });
});
