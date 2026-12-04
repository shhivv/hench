import { parseInline, parseMarkdown, plainText } from '../markdown';

describe('markdown in a text from Hench', () => {
  it('styles words: bold, italic, strikethrough, code and links', () => {
    expect(parseInline('Your **flight** is *on time*, not ~~late~~: `BA 117` at [ba.com](https://ba.com).')).toEqual([
      { kind: 'text', text: 'Your ' },
      { kind: 'bold', children: [{ kind: 'text', text: 'flight' }] },
      { kind: 'text', text: ' is ' },
      { kind: 'italic', children: [{ kind: 'text', text: 'on time' }] },
      { kind: 'text', text: ', not ' },
      { kind: 'strike', children: [{ kind: 'text', text: 'late' }] },
      { kind: 'text', text: ': ' },
      { kind: 'code', text: 'BA 117' },
      { kind: 'text', text: ' at ' },
      { kind: 'link', url: 'https://ba.com', children: [{ kind: 'text', text: 'ba.com' }] },
      { kind: 'text', text: '.' },
    ]);
  });

  it('makes a bare link tappable, without the full stop after it', () => {
    expect(parseInline('See https://example.com/a?b=1.')).toEqual([
      { kind: 'text', text: 'See ' },
      { kind: 'link', url: 'https://example.com/a?b=1', children: [{ kind: 'text', text: 'https://example.com/a?b=1' }] },
      { kind: 'text', text: '.' },
    ]);
  });

  it('leaves what is still being typed, and snake_case, as written', () => {
    expect(parseInline('It costs **£4')).toEqual([{ kind: 'text', text: 'It costs **£4' }]);
    expect(parseInline('a * b * c')).toEqual([{ kind: 'text', text: 'a * b * c' }]);
    expect(parseInline('open my_notes_file.md')).toEqual([{ kind: 'text', text: 'open my_notes_file.md' }]);
    expect(parseInline('see [the page](')).toEqual([{ kind: 'text', text: 'see [the page](' }]);
  });

  it('reads lists, headings, quotes and code blocks', () => {
    const blocks = parseMarkdown('# Today\nTwo things:\n- Pick up the **suit**\n- Call Sam\n  about Friday\n\n1. One\n2. Two\n\n> quoted\n\n```\nlet x = 1\n```');
    expect(blocks.map((block) => block.kind)).toEqual(['heading', 'paragraph', 'list', 'list', 'quote', 'code']);
    const bullets = blocks[2];
    expect(bullets.kind === 'list' && bullets.items.map((item) => item.marker)).toEqual(['•', '•']);
    expect(bullets.kind === 'list' && bullets.items[1].inlines).toEqual([{ kind: 'text', text: 'Call Sam\nabout Friday' }]);
    const numbered = blocks[3];
    expect(numbered.kind === 'list' && numbered.ordered && numbered.items.map((item) => item.marker)).toEqual(['1.', '2.']);
    expect(blocks[5]).toEqual({ kind: 'code', text: 'let x = 1' });
  });

  it('keeps a code block that is still streaming', () => {
    expect(parseMarkdown('Here:\n```\nline one')).toEqual([
      { kind: 'paragraph', inlines: [{ kind: 'text', text: 'Here:' }] },
      { kind: 'code', text: 'line one' },
    ]);
  });

  it('gives plain words for previews and copying', () => {
    expect(plainText('**Booked**: [table](https://x.com) at *8*\n- one\n- two')).toBe('Booked: table at 8\n• one\n• two');
  });
});
