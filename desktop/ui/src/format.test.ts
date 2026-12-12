// @vitest-environment jsdom
import { describe, expect, it } from 'vitest';
import { EditorView } from '@codemirror/view';
import { markdown, markdownLanguage } from '@codemirror/lang-markdown';
import { history, undo } from '@codemirror/commands';
import { activeFormats, format, formatKeys } from './format';

function selected(doc: string) {
  return new EditorView({doc, selection: {anchor: 0, head: doc.length}, parent: document.body,
    extensions: [history(), markdown({base: markdownLanguage}), formatKeys]});
}

describe('selection tools', () => {
  it('toggles emphasis without replacing text and keeps undo independent', () => {
    const view = selected('some words');
    try {
      format(view, 'bold');
      expect(view.state.doc.toString()).toBe('**some words**');
      expect(activeFormats(view).has('bold')).toBe(true);
      format(view, 'bold');
      expect(view.state.doc.toString()).toBe('some words');
      undo(view);
      expect(view.state.doc.toString()).toBe('**some words**');
    } finally { view.destroy(); }
  });
  it('converts whole lines into tasks or numbered items', () => {
    const view = selected('One\nTwo\nThree');
    try {
      format(view, 'task');
      expect(view.state.doc.toString()).toBe('- [ ] One\n- [ ] Two\n- [ ] Three');
      format(view, 'number');
      expect(view.state.doc.toString()).toBe('1. One\n2. Two\n3. Three');
    } finally { view.destroy(); }
  });
});
