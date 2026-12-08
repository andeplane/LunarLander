// Bakes the web game's procedural Apollo LRV (src/rover/RoverModel.ts) into
// native/Sources/QuietMoonAssets/GameData/rover.json for the Metal renderer.
// The model draws to canvases, so it is built in headless Chromium:
//   npx vite --port 5179 &   (from the repository root)
//   node native/scripts/bake-rover.cjs
const { writeFileSync } = require('node:fs');
const { chromium } = require('playwright');

(async () => {
  const browser = await chromium.launch({
    args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader'],
  });
  const page = await browser.newPage();
  page.on('console', (m) => console.log('page:', m.text()));
  page.on('pageerror', (e) => console.log('page error:', e.message));
  await page.goto('http://localhost:5179/native/scripts/rover-bake/index.html');
  await page.waitForFunction(() => window.rover, null, { timeout: 120000 });
  const rover = await page.evaluate(() => JSON.stringify(window.rover));
  await browser.close();
  const path = 'native/Sources/QuietMoonAssets/GameData/rover.json';
  writeFileSync(path, rover);
  console.log(`${(rover.length / 1e6).toFixed(2)} MB -> ${path}`);
})();
