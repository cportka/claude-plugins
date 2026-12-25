// Re-record cascade.chromium.json: what a real Chromium computes for every element of cascade.html.
// Only needed when cascade.html changes. Needs Playwright (npm i playwright); CI never runs this.
//   node tests/a11y/record.mjs
import { writeFileSync } from 'node:fs';
import { chromium } from 'playwright';

const page_url = new URL('./cascade.html', import.meta.url).href;
const browser = await chromium.launch();
const out = { recorded_with: `Chromium ${browser.version()}`, fields: 'tag color background size weight shown opacity', views: {} };
for (const [name, options] of Object.entries({
  desktop: { viewport: { width: 1280, height: 800 }, colorScheme: 'light' },
  phone: { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, colorScheme: 'light' },
  dark: { viewport: { width: 1280, height: 800 }, colorScheme: 'dark' },
})) {
  const page = await (await browser.newContext(options)).newPage();
  await page.goto(page_url);
  const rows = await page.evaluate(() => {
    const ctx = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true });
    const hex = (c) => {
      ctx.clearRect(0, 0, 1, 1); ctx.fillStyle = '#000'; ctx.fillStyle = c; ctx.fillRect(0, 0, 1, 1);
      return [...ctx.getImageData(0, 0, 1, 1).data].map((v) => v.toString(16).padStart(2, '0')).join('');
    };
    return [...document.querySelectorAll('html, body, body *')].filter((e) => !['SCRIPT', 'OPTION'].includes(e.tagName)).map((e) => {
      const s = getComputedStyle(e);
      return [e.tagName.toLowerCase(), hex(s.color), hex(s.backgroundColor), +parseFloat(s.fontSize).toFixed(2), +s.fontWeight,
        e.checkVisibility() ? 1 : 0, +(+s.opacity).toFixed(3)].join(' ');
    });
  });
  // The first view is stored whole; the others only where they differ from it.
  const base = out.views.desktop;
  out.views[name] = base ? Object.fromEntries(rows.map((r, i) => [i, r]).filter(([i, r]) => r !== base[i])) : rows;
}
await browser.close();
writeFileSync(new URL('./cascade.chromium.json', import.meta.url), JSON.stringify(out, null, 0).replace(/","/g, '",\n"') + '\n');
console.log(out.recorded_with, out.views.desktop.length, 'elements;', Object.keys(out.views.phone).length, 'differ on a phone,', Object.keys(out.views.dark).length, 'in dark mode');
