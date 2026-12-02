// Renders Resources/Icon/kiku-icon.svg into the PNG sizes of Resources/AppIcon.iconset.
// Only needed after editing the SVG; build-app.sh uses the committed PNGs.
//
//   npm i -D playwright && npx playwright install chromium   (once)
//   node scripts/render-icon.mjs
import { createRequire } from 'node:module';
import { readFileSync, mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

// Loaded via require so a globally installed Playwright is found as well as a local one.
const { chromium } = createRequire(import.meta.url)('playwright');

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const svg = readFileSync(join(root, 'Resources/Icon/kiku-icon.svg'), 'utf8');
const out = join(root, 'Resources/AppIcon.iconset');
mkdirSync(out, { recursive: true });

// iconutil's required file names → pixel size
const targets = [
  ['icon_16x16.png', 16], ['icon_16x16@2x.png', 32],
  ['icon_32x32.png', 32], ['icon_32x32@2x.png', 64],
  ['icon_128x128.png', 128], ['icon_128x128@2x.png', 256],
  ['icon_256x256.png', 256], ['icon_256x256@2x.png', 512],
  ['icon_512x512.png', 512], ['icon_512x512@2x.png', 1024],
];

const browser = await chromium.launch();
const page = await browser.newPage({ deviceScaleFactor: 1 });
for (const [name, px] of targets) {
  await page.setViewportSize({ width: px, height: px });
  await page.setContent(
    `<html><body style="margin:0;background:transparent">` +
    svg.replace('<svg ', `<svg style="display:block;width:${px}px;height:${px}px" `) +
    `</body></html>`);
  await page.screenshot({ path: join(out, name), omitBackground: true, clip: { x: 0, y: 0, width: px, height: px } });
  console.log('wrote', name);
}
await browser.close();
