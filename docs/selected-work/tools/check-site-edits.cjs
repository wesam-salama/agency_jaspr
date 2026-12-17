const assert = require('node:assert/strict');
const { chromium } = require('/Users/wesamsalama/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules/playwright');

const origin = process.env.SITE_EDITS_ORIGIN || 'http://127.0.0.1:8766';
const locales = [
  { path: '', language: 'en', direction: 'ltr', footer: 'Every line leads to a conversation' },
  { path: 'ar/', language: 'ar', direction: 'rtl', footer: 'كل خط يقود إلى حوار' },
  { path: 'fr/', language: 'fr', direction: 'ltr', footer: 'Chaque trait mène à une conversation' },
];

async function load(page, locale) {
  const response = await page.goto(`${origin}/${locale.path}`, { waitUntil: 'networkidle' });
  assert.equal(response.status(), 200, `${locale.language} homepage`);
  assert.equal(await page.locator('html').getAttribute('lang'), locale.language);
  assert.equal(await page.locator('html').getAttribute('dir'), locale.direction);
  assert((await page.locator('#siteFooter .footer-copy').innerText()).includes(locale.footer), `${locale.language} footer`);
  assert.equal(await page.locator('#processTrack > li').count(), 6, `${locale.language} process steps`);
  const overflow = await page.evaluate(() => Math.max(document.body.scrollWidth, document.documentElement.scrollWidth) - innerWidth);
  assert.equal(overflow, 0, `${locale.language} horizontal page overflow`);
  const logos = await page.locator('.logo img').evaluateAll(images => images.map(image => {
    const box = image.getBoundingClientRect();
    return { width: box.width, height: box.height, ratio: box.width / box.height };
  }));
  assert(logos.length >= 1 && logos.every(logo => logo.width > 0 && Math.abs(logo.ratio - 116 / 30) < 0.04), `${locale.language} logo ratio`);
}

async function processRail(page, locale) {
  const rail = page.locator('#processTrack');
  await page.locator('#process').scrollIntoViewIfNeeded();
  await page.waitForTimeout(200);
  const enhanced = await page.evaluate(() => document.body.classList.contains('process-scroll'));
  if (!enhanced) {
    assert.equal(await rail.evaluate(element => getComputedStyle(element).display), 'block', `${locale.language}: dense copy uses the vertical fallback`);
    const readable = await rail.locator('.process-step').evaluateAll(rows => rows.every(row => row.scrollHeight <= row.clientHeight + 1));
    assert(readable, `${locale.language}: vertical fallback keeps all step content readable`);
    return;
  }
  const geometry = await page.evaluate(() => {
    const stage = document.querySelector('#timelineStage');
    const timeline = document.querySelector('#timelineEl');
    const track = document.querySelector('#processTrack');
    const top = stage.getBoundingClientRect().top + scrollY;
    const headerHeight = Number.parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--header-height')) || 72;
    const horizontalPerStep = timeline.clientWidth;
    const verticalPerStep = Math.min(horizontalPerStep * 0.25, 36);
    const stepCount = track.querySelectorAll('.process-step').length - 1;
    return {
      top,
      horizontalDistance: horizontalPerStep * stepCount,
      distance: verticalPerStep * stepCount,
      stageHeight: stage.getBoundingClientRect().height,
      timelineHeight: timeline.clientHeight,
      timelineTop: timeline.getBoundingClientRect().top,
      expectedTimelineTop: (headerHeight + innerHeight - timeline.clientHeight) / 2,
    };
  });
  assert(geometry.distance > 0, `${locale.language}: process track overflows horizontally (${JSON.stringify(geometry)})`);
  assert(geometry.stageHeight >= geometry.timelineHeight + geometry.distance - 2, 'page scroll is pinned for the full rail');
  assert(geometry.distance <= geometry.horizontalDistance, `${locale.language}: vertical travel never exceeds the old panel-width mapping`);
  assert(Math.abs(geometry.timelineTop - geometry.expectedTimelineTop) < 3, `${locale.language}: compact panel is balanced below the header`);
  const settledOffsets = [];
  for (let index = 0; index < 6; index++) {
    const fraction = index / 5;
    await page.evaluate(({ top, distance, fraction }) => scrollTo({ top: top + distance * fraction, behavior: 'instant' }), { ...geometry, fraction });
    await page.waitForFunction(expected => {
      const timeline = document.querySelector('#timelineEl').getBoundingClientRect();
      const rows = [...document.querySelectorAll('#processTrack .process-step')];
      const activeIndex = rows.findIndex(row => row.getAttribute('aria-current') === 'step');
      if (activeIndex !== expected) return false;
      const bounds = rows[expected].getBoundingClientRect();
      return Math.abs(bounds.left - timeline.left) < 3 && Math.abs(timeline.right - bounds.right) < 3;
    }, index);
    await page.waitForTimeout(120);
    const state = await rail.evaluate(element => {
      const rows = [...element.querySelectorAll('.process-step')];
      const current = rows.findIndex(row => row.getAttribute('aria-current') === 'step');
      const panel = rows[current];
      const timeline = document.querySelector('#timelineEl').getBoundingClientRect();
      const bounds = panel.getBoundingClientRect();
      return {
        current,
        transform: getComputedStyle(element).transform,
        left: bounds.left - timeline.left,
        right: timeline.right - bounds.right,
        clipped: panel.scrollHeight > panel.clientHeight + 1,
        completedMarkers: document.querySelectorAll('.process-progress-step.is-complete').length,
      };
    });
    settledOffsets.push(state.transform);
    assert.equal(state.current, index, `${locale.language}: scroll settles on step ${index + 1}`);
    assert(Math.abs(state.left) < 4 && Math.abs(state.right) < 4, `${locale.language}: step ${index + 1} fully fits the panel (${JSON.stringify(state)})`);
    assert.equal(state.clipped, false, `${locale.language}: step ${index + 1} content is not clipped`);
    assert.equal(state.completedMarkers, index, `${locale.language}: progress marker advances in order`);
  }
  assert.notEqual(settledOffsets[0], settledOffsets[2], 'rail advances horizontally with page scroll');
  assert.notEqual(settledOffsets[2], settledOffsets[5], 'rail reaches the final step');

  await page.evaluate(({ top, distance }) => scrollTo({ top: top + distance * 0.27, behavior: 'instant' }), geometry);
  await page.waitForTimeout(600);
  const snapped = await page.evaluate(({ top, distance }) => ({
    active: [...document.querySelectorAll('#processTrack .process-step')].findIndex(row => row.getAttribute('aria-current') === 'step'),
    offset: scrollY - top,
    expected: distance / 5,
  }), geometry);
  assert.equal(snapped.active, 1, `${locale.language}: partial scroll settles on the nearest complete step`);
  assert(Math.abs(snapped.offset - snapped.expected) < 4, `${locale.language}: scroll settles at the step boundary`);

  await rail.focus();
  assert.equal(await page.evaluate(() => document.activeElement.id), 'processTrack', 'process rail receives keyboard focus');
  await rail.press('Home');
  await page.waitForFunction(() => [...document.querySelectorAll('#processTrack .process-step')].findIndex(row => row.getAttribute('aria-current') === 'step') === 0);
  const startScroll = await page.evaluate(() => scrollY);
  await rail.press('End');
  await page.waitForFunction(() => [...document.querySelectorAll('#processTrack .process-step')].findIndex(row => row.getAttribute('aria-current') === 'step') === 5);
  const endScroll = await page.evaluate(() => scrollY);
  assert(endScroll > startScroll, 'End key reaches final step');
  await rail.press(locale.direction === 'rtl' ? 'ArrowRight' : 'ArrowLeft');
  await page.waitForFunction(() => [...document.querySelectorAll('#processTrack .process-step')].findIndex(row => row.getAttribute('aria-current') === 'step') === 4);
  const reverseScroll = await page.evaluate(() => scrollY);
  assert(reverseScroll < endScroll, 'keyboard can reverse the rail');
  const panel = await page.locator('#timelineEl').boundingBox();
  await page.mouse.move(panel.x + panel.width / 2, panel.y + panel.height / 2);
  const beforeTrackpad = await page.evaluate(() => ({ scrollY, transform: getComputedStyle(document.querySelector('#processTrack')).transform }));
  await page.mouse.wheel(0, 20);
  await page.waitForFunction(start => scrollY > start + 4, beforeTrackpad.scrollY);
  const duringTrackpad = await page.evaluate(() => getComputedStyle(document.querySelector('#processTrack')).transform);
  assert.notEqual(duringTrackpad, beforeTrackpad.transform, `${locale.language}: rail follows a small real wheel movement`);
  await page.mouse.wheel(0, 10);
  const stepSixOffset = geometry.top + geometry.distance;
  await page.waitForFunction(target => {
    const current = [...document.querySelectorAll('#processTrack .process-step')].findIndex(row => row.getAttribute('aria-current') === 'step');
    return current === 5 && Math.abs(scrollY - target) < 3;
  }, stepSixOffset);

  await page.mouse.wheel(0, -30);
  const stepFiveOffset = geometry.top + geometry.distance * 4 / 5;
  await page.waitForFunction(target => {
    const current = [...document.querySelectorAll('#processTrack .process-step')].findIndex(row => row.getAttribute('aria-current') === 'step');
    return current === 4 && Math.abs(scrollY - target) < 3;
  }, stepFiveOffset);
  await page.waitForTimeout(220);

  await page.mouse.wheel(0, 36);
  await page.waitForFunction(target => {
    const current = [...document.querySelectorAll('#processTrack .process-step')].findIndex(row => row.getAttribute('aria-current') === 'step');
    return current === 5 && Math.abs(scrollY - target) < 3;
  }, stepSixOffset);

  const beforeRelease = await page.evaluate(() => scrollY);
  await page.mouse.wheel(0, 60);
  await page.waitForFunction(y => scrollY > y + 2, beforeRelease);
  await page.waitForTimeout(100);
  const afterRail = await page.locator('#engagement').evaluate(element => ({ top: element.getBoundingClientRect().top, height: innerHeight }));
  assert(afterRail.top < afterRail.height, `vertical scroll continues after the final step (${JSON.stringify(afterRail)})`);
}

async function cases(page) {
  await page.locator('#work').scrollIntoViewIfNeeded();
  await page.locator('[data-case="Sift Coffee"]').click();
  await page.waitForFunction(() => !document.querySelector('#caseModal').hidden && document.querySelector('#cmTitle').textContent === 'Sift Coffee');
  const sift = await page.locator('#cmBody').innerText();
  assert.match(sift, /Good coffee, simple choices/);
  assert.match(sift, /Home coffee enthusiasts/);
  assert.match(sift, /SVG artwork sources/);
  assert.doesNotMatch(sift, /\bself-initiated\b|\beditable artwork\b|\bEPS\b|\bdielines\b|\bprint-ready\b/i);
  await page.locator('#cmClose').click();

  await page.locator('[data-case="Form Architecture"]').click();
  await page.waitForFunction(() => !document.querySelector('#caseModal').hidden && document.querySelector('#cmTitle').textContent === 'Form Architecture');
  const video = page.locator('#cmBody video');
  await video.waitFor();
  assert.equal(await video.getAttribute('controls'), '');
  assert.equal(await video.getAttribute('playsinline'), '');
  assert.equal(await video.getAttribute('aria-label'), 'Walkthrough video for Form Architecture');
  assert((await video.getAttribute('poster')).includes('project-desktop.webp'));
  assert((await video.locator('source').getAttribute('src')).includes('form-walkthrough.mp4'));
  assert((await video.evaluate(element => element.textContent.trim())).length > 0, 'video has a text fallback');
  await page.waitForFunction(() => document.querySelector('#cmBody video')?.duration > 0);
  assert(await video.evaluate(element => Number.isFinite(element.duration)));
}

async function main() {
  const browser = await chromium.launch({ headless: true, executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' });
  try {
    for (const locale of locales) {
      const context = await browser.newContext({ viewport: { width: 390, height: 844 }, reducedMotion: 'no-preference' });
      const page = await context.newPage();
      page.setDefaultTimeout(12000);
      await load(page, locale);
      await processRail(page, locale);
      if (locale.language === 'en') {
        await cases(page);
      }
      await page.setViewportSize({ width: 1440, height: 900 });
      await load(page, locale);
      if (locale.language === 'en') await processRail(page, locale);
      await page.setViewportSize({ width: 390, height: 568 });
      await load(page, locale);
      assert.equal(await page.evaluate(() => document.body.classList.contains('process-scroll')), false, `${locale.language}: short screens use the vertical list`);
      assert.equal(await page.locator('#processTrack').evaluate(element => getComputedStyle(element).display), 'block');
      await context.close();
    }

    const reducedContext = await browser.newContext({ viewport: { width: 390, height: 844 }, reducedMotion: 'reduce' });
    const reducedPage = await reducedContext.newPage();
    await load(reducedPage, locales[0]);
    await reducedPage.locator('#process').scrollIntoViewIfNeeded();
    await reducedPage.waitForTimeout(100);
    assert.equal(await reducedPage.evaluate(() => document.body.classList.contains('process-scroll')), false, 'reduced motion keeps a vertical list');
    assert.equal(await reducedPage.locator('#processTrack').evaluate(element => getComputedStyle(element).display), 'block');
    await reducedContext.close();

    const noScriptContext = await browser.newContext({ viewport: { width: 390, height: 844 } });
    const noScriptPage = await noScriptContext.newPage();
    await noScriptPage.route('**/*.js', route => route.abort());
    await load(noScriptPage, locales[0]);
    assert.equal(await noScriptPage.evaluate(() => document.body.classList.contains('process-scroll')), false, 'no-script keeps a vertical list');
    assert.equal(await noScriptPage.locator('#processTrack').evaluate(element => getComputedStyle(element).display), 'block');
    await noScriptContext.close();
  } finally {
    await browser.close();
  }
  console.log('Process redesign browser checks passed (EN/AR/FR, mobile/desktop/short-height, native wheel tracking, six settled steps, full panel content, RTL keyboard reversal, scroll release, reduced motion, no-script).');
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
