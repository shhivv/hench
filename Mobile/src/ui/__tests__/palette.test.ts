import source from '../../../../design/palette.json';
import { palette } from '../palette';
import { usePalette } from '../theme';

describe('the palette', () => {
  it('is design/palette.json, the colours the Mac app is generated from too', () => {
    // Fails if palette.ts was edited by hand or not generated again: run node Scripts/palette.mjs.
    const expected = Object.fromEntries(Object.entries(source.colors).map(([name, { hex }]) => [name, hex]));
    expect(palette).toEqual(expected);
  });

  it('dresses the iPhone app in black and white', () => {
    const colors = usePalette();
    expect(colors.scheme).toBe('dark');
    expect(colors.background).toBe(palette.background);
    expect(colors.label).toBe(palette.text);
    expect(colors.accent).toBe(palette.accent);
    expect(colors.onAccent).toBe(palette.onAccent);
    expect(colors.myBubble).toBe(palette.myBubble);
    expect(colors.incoming).toBe(palette.henchBubble);
  });
});
