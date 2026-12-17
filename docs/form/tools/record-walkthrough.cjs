const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { chromium } = require('/Users/wesamsalama/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules/playwright');

const origin = process.env.FORM_DEMO_ORIGIN || 'http://127.0.0.1:8765';
const route = `${origin}/assets/selected-work/form/site/`;
const output = path.resolve(__dirname, '../../../web/assets/selected-work/form/form-walkthrough.mp4');
let capturing = false;
let browser;
let context;

(async () => {
  const captureDir = fs.mkdtempSync(path.join(os.tmpdir(), 'form-walkthrough-'));
  let frameCount = 0;
  browser = await chromium.launch({
    executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    headless: true,
    args: ['--no-sandbox'],
  });
  context = await browser.newContext({
    viewport: { width: 1280, height: 720 },
    deviceScaleFactor: 1,
  });
  const page = await context.newPage();
  async function captureFrames() {
    capturing = true;
    while (capturing) {
      const frame = path.join(captureDir, `${String(frameCount++).padStart(5, '0')}.jpg`);
      await page.screenshot({ path: frame, type: 'jpeg', quality: 86 });
      await new Promise(resolve => setTimeout(resolve, 1000 / 24));
    }
  }
  await page.goto(`${route}index.html?lang=en#home`, { waitUntil: 'networkidle' });
  await page.evaluate(() => document.fonts.ready);
  const capture = captureFrames();
  await page.waitForTimeout(1800);

  await page.locator('.hero-image a[aria-label]').click();
  await page.locator('.project-title-row').waitFor({ state: 'visible' });
  await page.waitForTimeout(1800);
  await page.locator('.story-section').first().scrollIntoViewIfNeeded();
  await page.waitForTimeout(1400);

  await page.goto(`${route}editor.html`, { waitUntil: 'networkidle' });
  await page.waitForSelector('#project-nav button');
  await page.evaluate(() => document.fonts.ready);
  await page.waitForTimeout(1400);
  await page.locator('#project-nav button').first().click();
  await page.waitForTimeout(1000);
  await page.locator('#preview').click();
  await page.locator('#preview-panel:not([hidden])').waitFor({ state: 'visible' });
  await page.waitForTimeout(2400);

  capturing = false;
  await capture;
  await context.close();
  await browser.close();
  fs.mkdirSync(path.dirname(output), { recursive: true });
  execFileSync('ffmpeg', [
    '-y', '-framerate', '24', '-i', path.join(captureDir, '%05d.jpg'),
    '-an', '-c:v', 'libx264', '-crf', '25', '-preset', 'medium', '-pix_fmt', 'yuv420p',
    '-movflags', '+faststart', output,
  ], { stdio: 'ignore' });
  process.stdout.write(JSON.stringify({ recording: output, frames: frameCount, route }));
})().catch(error => {
  capturing = false;
  context?.close().catch(() => {});
  browser?.close().catch(() => {});
  console.error(error);
  process.exitCode = 1;
});
