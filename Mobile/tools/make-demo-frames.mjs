#!/usr/bin/env node
// Writes src/link/demoFrames.ts: the mock Mac's window pictures (tools/frames) that the in-app demo shows, as base64
// JPEG. Run again after changing a frame: node tools/make-demo-frames.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const names = fs
  .readdirSync(path.join(here, 'frames'))
  .filter((name) => /^(mail|safari)-.*\.jpg$/.test(name))
  .sort();
const lines = names.map((name) => {
  const data = fs.readFileSync(path.join(here, 'frames', name)).toString('base64');
  return `  '${name.replace(/\.jpg$/, '')}': '${data}',`;
});
const out = `// Made by tools/make-demo-frames.mjs from tools/frames: don't edit.
// Pictures of the windows the demo's Hench works in (Mail and Safari, with made-up people and a made-up shop).

export const DEMO_FRAMES: Record<string, string> = {
${lines.join('\n')}
};
`;
fs.writeFileSync(path.join(here, '..', 'src', 'link', 'demoFrames.ts'), out);
console.log(`Wrote ${names.length} frames, ${Math.round(out.length / 1024)} KB`);
