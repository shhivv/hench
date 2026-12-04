/**
 * The markdown Hench writes in a text: bold, italic, strikethrough, code, links, lists, headings, quotes and code
 * blocks. Its replies stream in, so whatever isn't closed yet (a lone `**`, an unfinished link) stays as it was typed
 * rather than swallowing the rest of the message.
 */

export type Inline =
  | { kind: 'text'; text: string }
  | { kind: 'bold' | 'italic' | 'strike'; children: Inline[] }
  | { kind: 'code'; text: string }
  | { kind: 'link'; url: string; children: Inline[] };

export type ListItem = { marker: string; level: number; inlines: Inline[] };

export type Block =
  | { kind: 'paragraph' | 'heading' | 'quote'; inlines: Inline[] }
  | { kind: 'list'; ordered: boolean; items: ListItem[] }
  | { kind: 'code'; text: string };

const BULLET = /^(\s*)[-*•+]\s+(.*)$/;
const NUMBERED = /^(\s*)(\d{1,3})[.)]\s+(.*)$/;
const HEADING = /^#{1,6}\s+(.*?)\s*#*\s*$/;
const QUOTE = /^>\s?(.*)$/;
const FENCE = /^\s*```/;
const RULE = /^\s*([-*_])(\s*\1){2,}\s*$/;

/** The message as blocks, in order. */
export function parseMarkdown(source: string): Block[] {
  const lines = source.replace(/\r\n?/g, '\n').split('\n');
  const blocks: Block[] = [];
  let paragraph: string[] = [];
  let quote: string[] = [];
  let list: { ordered: boolean; items: { marker: string; level: number; text: string }[] } | null = null;

  const flush = () => {
    if (paragraph.length) blocks.push({ kind: 'paragraph', inlines: parseInline(paragraph.join('\n')) });
    if (quote.length) blocks.push({ kind: 'quote', inlines: parseInline(quote.join('\n')) });
    if (list) {
      blocks.push({
        kind: 'list',
        ordered: list.ordered,
        items: list.items.map((item) => ({ marker: item.marker, level: item.level, inlines: parseInline(item.text) })),
      });
    }
    paragraph = [];
    quote = [];
    list = null;
  };

  for (let index = 0; index < lines.length; index++) {
    const line = lines[index];
    if (FENCE.test(line)) {
      flush();
      const code: string[] = [];
      index++;
      // Unclosed (still streaming): the rest is the block.
      while (index < lines.length && !FENCE.test(lines[index])) code.push(lines[index++]);
      blocks.push({ kind: 'code', text: code.join('\n') });
      continue;
    }
    if (line.trim() === '') {
      flush();
      continue;
    }
    if (RULE.test(line)) {
      flush();
      continue;
    }
    const heading = HEADING.exec(line);
    if (heading) {
      flush();
      blocks.push({ kind: 'heading', inlines: parseInline(heading[1]) });
      continue;
    }
    const bullet = BULLET.exec(line);
    const numbered = bullet ? null : NUMBERED.exec(line);
    if (bullet || numbered) {
      const ordered = numbered !== null;
      if (!list || list.ordered !== ordered) {
        flush();
        list = { ordered, items: [] };
      }
      const indent = (bullet ?? numbered)![1].replace(/\t/g, '  ').length;
      list.items.push({
        marker: numbered ? `${numbered[2]}.` : '•',
        level: Math.min(Math.floor(indent / 2), 3),
        text: bullet ? bullet[2] : numbered![3],
      });
      continue;
    }
    const quoted = QUOTE.exec(line);
    if (quoted) {
      if (!quote.length) flush();
      quote.push(quoted[1]);
      continue;
    }
    if (list) {
      // A line under a list item, without its own marker, carries on that item.
      const items: { text: string }[] = list.items;
      items[items.length - 1].text += `\n${line.trim()}`;
      continue;
    }
    if (quote.length) flush();
    paragraph.push(line);
  }
  flush();
  return blocks;
}

const URL_START = /^(https?:\/\/|mailto:|tel:)/i;
/** Punctuation that ends a sentence rather than a bare link. */
const URL_TRAILING = /[.,;:!?'")\]]+$/;

/** The text of a line or paragraph as styled runs. */
export function parseInline(source: string): Inline[] {
  const out: Inline[] = [];
  let text = '';
  const push = (inline: Inline) => {
    if (text) out.push({ kind: 'text', text });
    text = '';
    out.push(inline);
  };

  let index = 0;
  while (index < source.length) {
    const rest = source.slice(index);
    const char = source[index];

    if (char === '\\' && index + 1 < source.length && /[\\`*_~[\]()#>-]/.test(source[index + 1])) {
      text += source[index + 1];
      index += 2;
      continue;
    }
    if (char === '`') {
      const end = source.indexOf('`', index + 1);
      if (end > index + 1) {
        push({ kind: 'code', text: source.slice(index + 1, end) });
        index = end + 1;
        continue;
      }
    }
    if (char === '[') {
      const link = /^\[([^\]\n]+)\]\(([^)\s]+)\)/.exec(rest);
      if (link && (URL_START.test(link[2]) || /^[\w.-]+\.[a-z]{2,}(\/|$)/i.test(link[2]))) {
        const url = URL_START.test(link[2]) ? link[2] : `https://${link[2]}`;
        push({ kind: 'link', url, children: parseInline(link[1]) });
        index += link[0].length;
        continue;
      }
    }
    if (URL_START.test(rest) && (index === 0 || /[\s(<]/.test(source[index - 1]))) {
      const raw = /^\S+/.exec(rest)![0].replace(URL_TRAILING, '');
      if (raw.length > 8) {
        push({ kind: 'link', url: raw, children: [{ kind: 'text', text: raw }] });
        index += raw.length;
        continue;
      }
    }
    const marker = rest.startsWith('**') ? '**' : rest.startsWith('__') ? '__' : rest.startsWith('~~') ? '~~' : null;
    if (marker) {
      const end = closing(source, index + 2, marker);
      if (end !== -1) {
        push({ kind: marker === '~~' ? 'strike' : 'bold', children: parseInline(source.slice(index + 2, end)) });
        index = end + 2;
        continue;
      }
    }
    if ((char === '*' || char === '_') && !marker) {
      // `_` only at a word's edges, so snake_case and file_names stay as they are.
      const opens = char === '*' || index === 0 || !/[\p{L}\p{N}]/u.test(source[index - 1]);
      const end = opens ? closing(source, index + 1, char) : -1;
      if (end !== -1 && (char === '*' || end + 1 >= source.length || !/[\p{L}\p{N}]/u.test(source[end + 1]))) {
        push({ kind: 'italic', children: parseInline(source.slice(index + 1, end)) });
        index = end + 1;
        continue;
      }
    }
    text += char;
    index++;
  }
  if (text) out.push({ kind: 'text', text });
  return out;
}

/** Where `marker` closes a span that starts at `from`: not right after it, nor after a space; -1 if it doesn't. */
function closing(source: string, from: number, marker: string): number {
  if (from >= source.length || /\s/.test(source[from])) return -1;
  let at = source.indexOf(marker, from + 1);
  while (at !== -1) {
    const single = marker.length === 1;
    // A single marker that is half of a double one (`*` in `**`) isn't its end.
    const doubled = single && (source[at + 1] === marker || source[at - 1] === marker);
    if (!/\s/.test(source[at - 1]) && !doubled) return at;
    at = source.indexOf(marker, at + marker.length);
  }
  return -1;
}

/** The message as plain text, for one-line previews and notifications: the words, without the symbols. */
export function plainText(source: string): string {
  const inline = (inlines: Inline[]): string =>
    inlines.map((run) => (run.kind === 'text' || run.kind === 'code' ? run.text : inline(run.children))).join('');
  return parseMarkdown(source)
    .map((block) => {
      switch (block.kind) {
        case 'code':
          return block.text;
        case 'list':
          return block.items.map((item) => `${item.marker} ${inline(item.inlines)}`).join('\n');
        default:
          return inline(block.inlines);
      }
    })
    .join('\n');
}
