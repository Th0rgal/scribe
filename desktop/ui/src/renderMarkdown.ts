import { renderKatexSafe } from "./katexRender";
import { extractMathSpans, splitFrontmatterOffset } from "./mathParser";
import "./preview.css";

function escapeHtml(text: string): string {
  return text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;").replaceAll("'", "&#39;");
}

function destination(raw: string, image: boolean): string | null {
  const url = raw.trim();
  if (!url || /[\x00-\x1f\x7f\\<>"`]/.test(url)) return null;
  if (/^https?:\/\//i.test(url)) {
    try { return new URL(url).href; } catch { return null; }
  }
  if (/^\/api\/file\//.test(url)) return url;
  if (!image) return /^(?:mailto:|tel:|#)/i.test(url) ? url : null;
  if (/^data:image\/(?:png|jpeg|gif|webp|avif);base64,[\w+/]+=*$/i.test(url)) return url;
  if (/^(?:\/|[^/]*:)/.test(url) || url.split("/").includes("..")) return null;
  return `/api/file/${url.replace(/^\.\//, "").split("/").map(encodeURIComponent).join("/")}`;
}

// Match source tokens only. Never run substitutions on generated HTML, especially
// on attributes. The private math marker is recognized only in text positions.
function inline(text: string, math: string[], depth = 0): string {
  if (depth > 8) return escapeHtml(text);
  const tokens = /\x00(\d+)\x00|(`+)(.+?)\2|\[\[([^\[\]]+)\]\]|(!?)\[([^\[\]]*)\]\(((?:[^()]|\([^()]*\))*)\)|(\*\*|~~|==|\*)(\S(?:.*?\S)?)\8/g;
  let html = "";
  let pos = 0;
  for (const match of text.matchAll(tokens)) {
    const [raw, index, ticks, code, wiki, bang, label, url, delimiter, content] = match;
    html += escapeHtml(text.slice(pos, match.index));
    pos = match.index! + raw.length;
    if (index !== undefined) {
      html += math[Number(index)];
    } else if (ticks) {
      html += `<code>${escapeHtml(code)}</code>`;
    } else if (wiki) {
      const [target, alias] = wiki.split("|", 2).map(part => part.trim());
      html += target ? `<button type="button" class="md-wiki" data-wiki="${escapeHtml(target)}">${escapeHtml(alias || target)}</button>` : escapeHtml(raw);
    } else if (url !== undefined) {
      const dest = destination(url, !!bang);
      if (!dest) html += escapeHtml(label);
      else if (bang) html += `<img class="md-img" src="${escapeHtml(dest)}" alt="${escapeHtml(label)}" loading="lazy" referrerpolicy="no-referrer" />`;
      else html += `<a href="${escapeHtml(dest)}" rel="noopener noreferrer"${dest.startsWith("#") ? "" : ' target="_blank"'}>${escapeHtml(label)}</a>`;
    } else {
      const tag = delimiter === "**" ? "strong" : delimiter === "*" ? "em" : delimiter === "~~" ? "del" : "mark";
      html += `<${tag}>${inline(content, math, depth + 1)}</${tag}>`;
    }
  }
  return html + escapeHtml(text.slice(pos));
}

function cells(line: string): string[] {
  const row = line.trim().replace(/^\||\|$/g, "");
  const parts = [""];
  for (const token of row.match(/`[^`]*`|\[\[[^\]]+\]\]|\\\||[^`[|\\]+|./g) ?? []) {
    if (token === "|") parts.push("");
    else parts[parts.length - 1] += token === "\\|" ? "|" : token;
  }
  return parts.map(part => part.trim());
}

const listItem = /^(\s*)(?:([-*+])|(\d{1,9})[.)])\s+(?:\[([ xX])\](?:\s+|$))?(.*)$/;

export function renderMarkdownWithKatex(md: string, keepBlankLines = false): string {
  // Reserve NUL for internal tokens, and make URI encoding safe for incomplete input.
  const source = md.replace(/\r\n?/g, "\n").replace(/[\x00\ud800-\udfff]/gu, "�");
  const { frontmatterOffset } = splitFrontmatterOffset(source);
  let cursor = frontmatterOffset;
  let text = "";
  const math: string[] = [];
  const extraLines = new Map<number, number>();
  for (const span of extractMathSpans(source)) {
    text += source.slice(cursor, span.rawStart) + `\x00${math.length}\x00`;
    const { html } = renderKatexSafe(span.tex, span.display);
    math.push(`<span class="katex-${span.display ? "display" : "inline"}-wrap">${html}</span>`);
    const breaks = span.raw.split("\n").length - 1;
    if (breaks) extraLines.set(span.index, breaks);
    cursor = span.rawEnd;
  }
  text += source.slice(cursor);
  let lineNumber = source.slice(0, frontmatterOffset).split("\n").length;
  const lines = text.split("\n");
  const numbers = lines.map(line => {
    const number = lineNumber++;
    if (extraLines.size) {
      for (const token of line.matchAll(/\x00(\d+)\x00/g)) lineNumber += extraLines.get(Number(token[1])) ?? 0;
    }
    return number;
  });
  const render = (s: string) => inline(s, math);
  const out: string[] = [];
  let i = 0;
  while (i < lines.length) {
    const line = lines[i];
    if (!line.trim()) {
      if (keepBlankLines || (i > 0 && i < lines.length - 1 && lines[i - 1].trim())) out.push('<div class="md-blank"><br/></div>');
      i++;
      continue;
    }
    const fence = /^ {0,3}(`{3,}|~{3,})(.*)$/.exec(line);
    if (fence) {
      const close = new RegExp(`^ {0,3}${fence[1][0]}{${fence[1].length},}\\s*$`);
      const start = ++i;
      while (i < lines.length && !close.test(lines[i])) i++;
      const code = lines.slice(start, i).join("\n");
      if (fence[2].trim() === "mermaid" && i < lines.length) {
        out.push(`<div class="mermaid-wrap" data-mermaid="${encodeURIComponent(code.trim())}"><div class="mermaid-loading">Rendering diagram…</div></div>`);
      } else out.push(`<pre><code>${escapeHtml(code)}</code></pre>`);
      i++;
      continue;
    }
    if (line.includes("|") && lines[i + 1]?.includes("|") && /^[\s:|-]+$/.test(lines[i + 1])) {
      const header = cells(line);
      const rules = cells(lines[i + 1]);
      if (rules.length === header.length && rules.every(rule => /^:?-+:?$/.test(rule))) {
        const row = (values: string[], tag: "th" | "td") => rules.map((rule, j) => {
          const align = !rule.endsWith(":") ? "left" : rule.startsWith(":") ? "center" : "right";
          return `<${tag} class="md-${align}">${render(values[j] ?? "")}</${tag}>`;
        }).join("");
        out.push(`<div class="md-table"><table><thead><tr>${row(header, "th")}</tr></thead><tbody>`);
        i += 2;
        while (lines[i]?.includes("|")) out.push(`<tr>${row(cells(lines[i++]), "td")}</tr>`);
        out.push("</tbody></table></div>");
        continue;
      }
    }
    let item = listItem.exec(line);
    if (item) {
      const tag = item[3] ? "ol" : "ul";
      out.push(item[3] ? `<ol start="${item[3]}">` : "<ul>");
      while (item && !!item[3] === (tag === "ol")) {
        const [, indent, , , check, body] = item;
        const task = check !== undefined;
        const checked = task && check !== " ";
        const action = keepBlankLines ? `data-task-line="${numbers[i]}"` : "disabled";
        const box = task ? `<input type="checkbox" aria-label="Toggle task" ${action}${checked ? " checked" : ""}/> ` : "";
        out.push(`<li class="md-li${task ? " md-task" : ""}${checked ? " md-done" : ""}" style="margin-inline-start:${Math.min(indent.length, 16)}ch">${box}${render(body)}</li>`);
        i++;
        item = i < lines.length ? listItem.exec(lines[i]) : null;
      }
      out.push(`</${tag}>`);
      continue;
    }
    const heading = /^(#{1,6})\s+(.+)$/.exec(line);
    if (heading) {
      const level = heading[1].length;
      out.push(`<h${level}>${render(heading[2])}</h${level}>`);
    } else if (/^\s*>/.test(line)) {
      out.push(`<blockquote>${render(line.replace(/^\s*> ?/, "")) || "<br/>"}</blockquote>`);
    } else if (/^\s*(?:-{3,}|\*{3,}|_{3,})\s*$/.test(line)) {
      out.push("<hr/>");
    } else out.push(`<div class="md-line">${render(line)}</div>`);
    i++;
  }
  return out.join("");
}
