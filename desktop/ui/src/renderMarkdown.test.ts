// @vitest-environment jsdom
import { expect, it } from "vitest";
import { renderMarkdownWithKatex } from "./renderMarkdown";

function preview(md: string, note = false) {
  const root = document.createElement("article");
  root.innerHTML = renderMarkdownWithKatex(md, note);
  return root;
}

it("uses original task lines after frontmatter, math and code, only for editable notes", () => {
  const md = "---\r\ntitle: Test\r\n---\r\n\r\n$$\na+b\n$$\n```\n- [ ] literal\n```\n- [X] done\n- [ ] todo";
  const note = preview(md, true);
  expect([...note.querySelectorAll<HTMLInputElement>("input")].map(box => [box.dataset.taskLine, box.checked])).toEqual([["11", true], ["12", false]]);
  expect(note.querySelectorAll(".md-blank")).toHaveLength(1);
  expect(preview(md).querySelectorAll("input:disabled:not([data-task-line])")).toHaveLength(2);
});

it("keeps markup out of attributes and rejects unsafe protocols", () => {
  const root = preview(`<script>bad()</script> [bad](javascript:alert(1)) ![bad](data:text/html,hi)
![a\" onerror=\"bad](./a b.png) [[x\" autofocus onfocus=\"bad|Open]] [go](https://example.org/?a=1&b=2)`);
  expect(root.querySelector("script, [onerror], [onfocus], [autofocus]")).toBeNull();
  expect(root.querySelectorAll("img")).toHaveLength(1);
  expect(root.querySelector("img")?.getAttribute("src")).toBe("/api/file/a%20b.png");
  expect(root.querySelector("[data-wiki]")?.textContent).toBe("Open");
  expect(root.querySelectorAll("a")).toHaveLength(1);
  expect(root.querySelector("a")?.href).toBe("https://example.org/?a=1&b=2");
});

it("renders formatting alongside math without interpreting literal code or diagram text", () => {
  const root = preview("# **Title** $x$\n> ~~old~~ ==new==\n3. `**plain**`\n\nA | B\n---|---:\n[[note|alias]] | *value*\n\n```mermaid\nA --> B\n```");
  for (const selector of ["h1 strong", "h1 .katex", "blockquote del", "blockquote mark", "ol[start='3'] li", "td [data-wiki='note']", "td.md-right em"]) {
    expect(root.querySelector(selector), selector).not.toBeNull();
  }
  expect(root.querySelector("code")?.textContent).toBe("**plain**");
  expect(decodeURIComponent(root.querySelector<HTMLElement>(".mermaid-wrap")!.dataset.mermaid!)).toBe("A --> B");
});
