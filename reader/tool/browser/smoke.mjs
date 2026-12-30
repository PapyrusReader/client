import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { readFile, mkdir, mkdtemp, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, extname, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';
import { checkFormats } from './formats.mjs';
import { checkMobileEpubScroll } from './epub_scroll.mjs';

const reader = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const dist = resolve(reader, 'example/build/web');
await readFile(resolve(dist, 'index.html')); // Build the example first.
const types = { '.html': 'text/html', '.js': 'text/javascript', '.json': 'application/json',
  '.wasm': 'application/wasm', '.ttf': 'font/ttf', '.png': 'image/png', '.svg': 'image/svg+xml' };
const server = createServer(async (request, response) => {
  const path = resolve(dist, `.${decodeURIComponent(new URL(request.url, 'http://local').pathname)}`);
  if (path !== dist && !path.startsWith(dist + sep)) { response.writeHead(403).end(); return; }
  try {
    const file = path === dist ? resolve(dist, 'index.html') : path;
    const bytes = await readFile(file);
    response.writeHead(200, { 'Content-Type': types[extname(file)] ?? 'application/octet-stream' });
    response.end(bytes);
  } catch { response.writeHead(404).end(); }
});
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const origin = `http://127.0.0.1:${server.address().port}`;
const browser = await chromium.launch({ executablePath: process.env.PAPYRUS_CHROME_EXECUTABLE });
const temp = await mkdtemp(resolve(tmpdir(), 'papyrus-reader-'));
try {
  const page = await browser.newPage({ viewport: { width: 1280, height: 850 } });
  page.setDefaultTimeout(5000);
  const errors = [];
  let workersClosed = 0;
  page.on('pageerror', error => errors.push(error.message));
  page.on('worker', worker => worker.on('close', () => workersClosed++));
  await page.goto(origin);
  await page.locator('flt-semantics-placeholder').evaluate(element => element.click());

  // Exercise the actual packaged Worker protocol independently of Flutter's
  // widget-test fake clock and mock asset channel.
  const protocol = await page.evaluate(async () => {
    const script = await (await fetch('assets/packages/papyrus_reader/assets/epub_worker')).text();
    const url = URL.createObjectURL(new Blob([script], { type: 'text/javascript' }));
    const worker = new Worker(url);
    URL.revokeObjectURL(url);
    let id = 0;
    const pending = new Map();
    worker.onmessage = event => {
      const message = JSON.parse(event.data);
      pending.get(message.id)(message);
      pending.delete(message.id);
    };
    const request = (command, argument) => new Promise((resolve, reject) => {
      const key = ++id;
      const timeout = setTimeout(() => {
        pending.delete(key);
        reject(new Error(`Worker ${command} timed out`));
      }, 15000);
      pending.set(key, message => { clearTimeout(timeout); resolve(message); });
      if (argument instanceof Uint8Array) worker.postMessage({ id: key, command, bytes: argument }, [argument.buffer]);
      else worker.postMessage({ id: key, command, argument });
    });
    const bytes = new Uint8Array(await (await fetch('assets/assets/reading_lab.epub')).arrayBuffer());
    try {
      worker.postMessage(null);
      const malformed = await request('chapter', 'invalid');
      const opened = await request('open', bytes);
      const chapter = await request('chapter', 0);
      const invalid = await request('open', new Uint8Array([1, 2, 3]));
      return { count: opened.result.count, blocks: chapter.result.blocks.length, error: invalid.error, malformed: malformed.error };
    } finally { worker.terminate(); }
  });
  assert.equal(protocol.malformed, 'invalidDocument');
  assert.equal(protocol.count, 2);
  assert.ok(protocol.blocks > 20);
  assert.equal(protocol.error, 'invalidDocument');

  // Flutter routes pointer events through its canvas even when a Slider's empty
  // semantics overlay is above the control in the DOM. Exercise actual pointer
  // input; Playwright's DOM-only receives-events check rejects these controls.
  const click = async (control) => {
    await control.waitFor({ state: 'visible' });
    await settle();
    assert.ok(await control.isEnabled(), 'Control must be enabled');
    let bounds = await control.boundingBox();
    assert.ok(bounds, 'Control must have visible bounds');
    const viewport = page.viewportSize();
    if (bounds.y < 0 || bounds.y + bounds.height > viewport.height ||
        bounds.x < 0 || bounds.x + bounds.width > viewport.width) {
      await control.scrollIntoViewIfNeeded();
      await settle();
      bounds = await control.boundingBox();
      assert.ok(bounds, 'Scrolled control must have visible bounds');
    }
    await page.mouse.click(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2);
  };

  const settle = () => page.evaluate(() => new Promise((resolve, reject) => {
    const deadline = performance.now() + 5000;
    let previous;
    let stableFrames = 0;
    const tick = () => {
      const geometry = [...document.querySelectorAll('flt-semantics')].map(element => {
        const rect = element.getBoundingClientRect();
        return [element.textContent, rect.x, rect.y, rect.width, rect.height];
      });
      const current = JSON.stringify(geometry);
      stableFrames = current === previous ? stableFrames + 1 : 0;
      previous = current;
      if (stableFrames >= 3) return resolve();
      if (performance.now() >= deadline) return reject(new Error('Reader semantics did not settle within 5 seconds'));
      requestAnimationFrame(tick);
    };
    requestAnimationFrame(tick);
  }));
  const tapPage = async () => {
    const { width, height } = page.viewportSize();
    await page.mouse.click(width / 2, height / 2);
    await settle();
  };
  const assertControlsHidden = async () => {
    for (const name of ['Back', 'Reading settings', 'Table of contents', 'Next', 'Previous']) {
      await page.getByRole('button', { name, exact: true }).waitFor({state: 'hidden', timeout: 5000});
      assert.equal(await page.getByRole('button', { name, exact: true }).count(), 0,
        `${name} must be hidden in focus mode`);
    }
    assert.equal(await page.getByRole('button', { name: 'Show controls', exact: true }).count(), 0);
  };
  const hideControls = async () => {
    await tapPage();
    await assertControlsHidden();
  };
  const showInitialControls = async ready => {
    await ready.waitFor();
    await settle();
    await assertControlsHidden();
    await tapPage();
    await page.getByRole('button', { name: 'Next', exact: true }).waitFor();
  };

  const openSettings = async () => {
    const overflow = page.getByRole('button', { name: 'More reader actions', exact: true });
    if (await overflow.isVisible()) {
      await click(overflow);
      await click(page.getByRole('button', { name: 'Reading settings', exact: true }));
    } else {
      await click(page.getByRole('button', { name: 'Reading settings', exact: true }));
    }
    await page.getByRole('button', { name: 'Close panel', exact: true }).waitFor();
    await settle();
  };
  const closeSettings = async () => {
    const close = page.getByRole('button', { name: 'Close panel', exact: true });
    await click(close);
    await close.waitFor({ state: 'hidden' });
    await settle();
  };
  const backToLibrary = async () => {
    await click(page.getByRole('button', { name: 'Back', exact: true }));
    await page.getByRole('button', { name: 'Open a book', exact: true }).waitFor();
    await settle();
  };
  const appearance = async name => {
    await click(page.getByRole('button', { name: /Page appearance/ }));
    const option = page.getByRole('menuitem', { name, exact: true });
    await click(option);
    await option.waitFor({ state: 'hidden' });
    await page.getByRole('button', { name: new RegExp(`${name}.*Page appearance|Page appearance.*${name}`, 's') }).waitFor();
    await settle();
  };
  const select = async (current, target) => {
    await click(page.getByRole('button', { name: new RegExp(current) }));
    const option = page.getByRole('menuitem', { name: target, exact: true });
    await option.waitFor();
    await click(option);
    await option.waitFor({ state: 'hidden' });
    await page.getByRole('button', { name: new RegExp(target) }).waitFor();
    await settle();
  };

  await click(page.getByRole('button', { name: 'Explore layouts', exact: true }));
  await showInitialControls(page.getByText('At the Gate', { exact: true }).first());
  await page.waitForFunction(() => document.body.innerText.includes('Passage 1.'));
  await click(page.getByRole('button', { name: 'Next', exact: true }));
  await page.waitForFunction(() => {
    const text = document.body.innerText;
    return !text.includes('Passage 1. Reading') && /Passage \d+\. Reading/.test(text);
  });
  assert.ok(!await page.locator('body').innerText().then(text => text.includes('After the Rain')),
    'Next must turn a page before crossing chapters');

  const screenshot = async name => {
    if (!process.env.PAPYRUS_SCREENSHOT_DIR) return;
    const folder = resolve(process.env.PAPYRUS_SCREENSHOT_DIR);
    await mkdir(folder, { recursive: true });
    await page.screenshot({ path: resolve(folder, `${name}.png`) });
  };
  await settle();
  const passage = /Passage (\d+)\. Reading/.exec(await page.locator('body').innerText());
  assert.ok(passage, 'The next spread must contain readable paragraphs');
  const paragraph = page.getByText(`Passage ${passage[1]}. Reading should feel calm on a small phone and a wide desktop. ` +
    'A page turn keeps its place, while emphasis and meaning remain part of the story. ' +
    'Resize the window or change the typeface to try reflow.', { exact: true }).first();
  const beforeWheel = await paragraph.boundingBox();
  const location = page.getByRole('group', { name: /^Chapter \d+ of/ }).first();
  const beforeWheelLocation = await location.getAttribute('aria-label');
  await page.mouse.move(160, 300);
  await page.mouse.wheel(0, 1);
  await page.waitForFunction(previous =>
    document.querySelector('[aria-label^="Chapter "]')?.getAttribute('aria-label') !== previous,
  beforeWheelLocation);
  await page.mouse.wheel(0, -1);
  await page.waitForFunction(previous =>
    document.querySelector('[aria-label^="Chapter "]')?.getAttribute('aria-label') === previous,
  beforeWheelLocation);
  await settle();
  const afterWheel = await paragraph.boundingBox();
  assert.ok(beforeWheel && afterWheel && Math.abs(beforeWheel.y - afterWheel.y) < 1,
    'A wheel turn and reversal must restore the same page geometry');
  await openSettings();
  const animation = page.getByRole('switch', { name: /Page turn animation/ });
  await click(animation);
  await settle();
  assert.equal(await animation.isChecked(), false);
  await screenshot('desktop-instant-turns');
  await click(animation);
  await settle();
  assert.equal(await animation.isChecked(), true);
  await closeSettings();
  await screenshot('desktop');
  await hideControls();
  const focusedParagraph = await paragraph.boundingBox();
  assert.ok(focusedParagraph && focusedParagraph.y < 850 &&
    focusedParagraph.y + focusedParagraph.height > 0,
    'Overlay controls must keep the current EPUB paragraph visible');
  assert.ok(Math.abs(focusedParagraph.y - beforeWheel.y) < 1, 'Hiding overlays must not move text');
  await screenshot('desktop-focus');
  await page.keyboard.press('Escape');
  await page.getByRole('button', { name: 'Reading settings', exact: true }).waitFor();
  await settle();
  await page.setViewportSize({ width: 390, height: 844 });
  await settle();
  await openSettings();
  await screenshot('mobile-settings');
  await page.mouse.move(190, 650);
  await page.mouse.wheel(0, 600);
  await settle();
  await appearance('Night');
  await closeSettings();
  await screenshot('mobile-night');
  await hideControls();
  await screenshot('mobile-focus');
  await tapPage();
  await page.getByRole('button', { name: 'Back', exact: true }).waitFor();
  await settle();
  await page.setViewportSize({ width: 700, height: 360 });
  await settle();
  await screenshot('landscape');
  await backToLibrary();

  // File-picker integration lets the example review real documents, including
  // malformed files. Loading errors must keep Back reachable.
  const openFile = async path => {
    const chooser = page.waitForEvent('filechooser');
    await page.getByRole('button', { name: 'Open a book', exact: true }).waitFor();
    await settle();
    await click(page.getByRole('button', { name: 'Open a book', exact: true }));
    await (await chooser).setFiles(path);
  };
  await openFile(resolve(reader, 'example/assets/reading_lab.epub'));
  await showInitialControls(page.getByText('At the Gate', { exact: true }).first());
  const progressSlider = page.getByRole('group', { name: /^Reading progress/ });
  const progressBounds = await progressSlider.boundingBox();
  assert.ok(progressBounds, 'Reading progress must remain interactive');
  const progressY = progressBounds.y + progressBounds.height / 2;
  for (const fraction of [0.8, 0.15, 0.9, 1]) {
    await page.mouse.move(progressBounds.x + progressBounds.width / 2, progressY);
    await page.mouse.down();
    await page.mouse.move(progressBounds.x + progressBounds.width * fraction, progressY, { steps: 3 });
    await page.mouse.up();
  }
  await page.waitForFunction(() => document.querySelector('[aria-label^="Chapter 2 of 2"]'));
  await backToLibrary();
  const invalid = resolve(temp, 'invalid.epub');
  await writeFile(invalid, Buffer.from([1, 2, 3]));
  await openFile(invalid);
  await page.getByRole('button', { name: 'Try again', exact: true }).waitFor();
  await backToLibrary();
  assert.ok(workersClosed >= 3, 'Document workers must close with their sessions');

  // Crossing chapters must retain keyboard focus in focus mode without pointer refocus.
  await page.setViewportSize({ width: 1280, height: 850 });
  await click(page.getByRole('button', { name: 'Read EPUB', exact: true }));
  await page.getByText('At the Gate', { exact: true }).first().waitFor();
  await settle();
  await assertControlsHidden();
  for (let turn = 0; turn < 3; turn++) {
    await page.keyboard.press('ArrowRight');
    await page.getByText('After the Rain', { exact: true }).first().waitFor();
    await settle();
    await page.keyboard.press('ArrowLeft');
    await page.getByText('At the Gate', { exact: true }).first().waitFor();
    await settle();
  }
  await page.keyboard.press('Escape');
  await page.getByRole('button', { name: 'Back', exact: true }).waitFor();
  await settle();
  await backToLibrary();
  const continuousBook = resolve(temp, 'continuous-scroll.epub');
  await writeFile(continuousBook, await readFile(resolve(reader, 'example/assets/reading_lab.epub')));
  await openFile(continuousBook);
  await showInitialControls(page.getByText('At the Gate', { exact: true }).first());
  await openSettings();
  await select('Paginated', 'Continuous scroll');
  await closeSettings();
  await screenshot('epub-continuous-initial');
  const continuousParagraph = page.getByText(/^At the Gate/).first();
  let paragraphBounds = await continuousParagraph.boundingBox();
  assert.ok(paragraphBounds);
  for (const x of [20, 1260]) {
    await page.mouse.move(x, 450);
    await page.mouse.wheel(0, 60);
    await page.waitForTimeout(250);
    await settle();
    const moved = await continuousParagraph.boundingBox();
    assert.ok(moved && moved.y + moved.height < paragraphBounds.y + paragraphBounds.height,
      'Wheel input in either outer margin must scroll the EPUB text');
    paragraphBounds = moved;
  }
  await screenshot('epub-continuous-full-width');
  await page.mouse.wheel(0, 100000);
  await settle();
  await page.waitForTimeout(150);
  await page.mouse.wheel(0, 1);
  await page.getByRole('group', { name: /^Chapter 2 of 2/ }).first().waitFor();
  await settle();
  await page.mouse.wheel(0, -1);
  await page.getByRole('group', { name: /^Chapter 1 of 2/ }).first().waitFor();
  await settle();
  await page.mouse.wheel(0, 1);
  await page.getByRole('group', { name: /^Chapter 2 of 2/ }).first().waitFor();
  await settle();
  await backToLibrary();
  await page.setViewportSize({ width: 700, height: 360 });

  await click(page.getByRole('button', { name: 'Read PDF', exact: true }));
  await showInitialControls(page.getByText('Page 1 of 3.', { exact: true }));
  await settle();
  await screenshot('pdf-initial');
  await page.getByText('Page 1 of 3.', { exact: true }).waitFor();
  await settle();
  await click(page.getByRole('button', { name: 'Next', exact: true }));
  await page.getByText('Page 2 of 3.', { exact: true }).waitFor();
  await settle();
  await screenshot('pdf');
  await hideControls();
  await page.getByText('Page 2 of 3.', { exact: true }).waitFor();
  await screenshot('pdf-focus');
  await page.keyboard.press('ArrowRight');
  await page.getByText('Page 3 of 3.', { exact: true }).waitFor();
  await settle();
  await page.keyboard.press('ArrowLeft');
  await page.getByText('Page 2 of 3.', { exact: true }).waitFor();
  await settle();
  await tapPage();
  await page.getByRole('button', { name: 'Back', exact: true }).waitFor();
  await settle();
  await page.getByText('Page 2 of 3.', { exact: true }).waitFor();
  await backToLibrary();
  await click(page.getByRole('button', { name: 'Read PDF', exact: true }));
  await showInitialControls(page.getByText('Page 2 of 3.', { exact: true }));
  await page.getByText('Page 2 of 3.', { exact: true }).waitFor();
  await settle();
  await openSettings();
  assert.equal(await page.getByLabel('Typeface', { exact: false }).count(), 0,
    'PDF must not advertise reflowable font controls');

  await closeSettings();
  await page.setViewportSize({ width: 1280, height: 850 });
  await settle();
  await openSettings();
  await screenshot('pdf-wide-settings');
  await page.getByRole('button', { name: /Single/ }).waitFor();
  await appearance('Night');
  await screenshot('pdf-night-single');
  const pdfPage = () => page.getByRole('group', { name: 'Page 2', exact: true });
  const singleBefore = await pdfPage().boundingBox();
  assert.ok(singleBefore && singleBefore.x >= 0 && singleBefore.x + singleBefore.width <= 1280,
    'Single PDF page must fit the full viewport beneath the settings overlay');
  await select('Single', 'Double');
  await screenshot('pdf-night-double');
  await select('Double', 'Single');
  const singleAfter = await pdfPage().boundingBox();
  assert.ok(singleAfter && Math.abs(singleBefore.width - singleAfter.width) < 1,
    'Returning to Single must refit instead of retaining spread zoom');
  await appearance('Light');
  const lightBounds = await pdfPage().boundingBox();
  assert.ok(lightBounds && Math.abs(singleAfter.width - lightBounds.width) < 1,
    'Appearance changes must retain the PDF scale');
  await screenshot('pdf-light-single');
  await closeSettings();
  await page.mouse.move(450, 350);
  await page.mouse.wheel(0, 180);
  await settle();
  assert.ok(await page.getByText('Page 2 of 3.', { exact: true }).isVisible(),
    'A small PDF wheel movement must not turn the page');
  for (let sample = 0; sample < 6; sample++) {
    await page.mouse.wheel(0, 80);
    await page.waitForTimeout(16);
  }
  await page.getByText('Page 3 of 3.', { exact: true }).waitFor();
  await settle();
  for (let sample = 0; sample < 8; sample++) {
    await page.mouse.wheel(0, -80);
    await page.waitForTimeout(16);
  }
  await page.getByText('Page 2 of 3.', { exact: true }).waitFor();
  await settle();
  await openSettings();
  await select('Paginated', 'Continuous scroll');
  await closeSettings();
  // The page semantics group is clipped to the viewport; measure actual text
  // inside it to distinguish scrolling from a stationary viewport container.
  const pdfText = () => page.getByText('Page 2 of 3.', { exact: true });
  const continuousBefore = await pdfText().boundingBox();
  await page.mouse.move(450, 350);
  await page.mouse.wheel(0, -100);
  await pdfText().waitForFunction((element, previousY) =>
    element.getBoundingClientRect().y > previousY + 5, continuousBefore.y);
  await settle();
  const continuousAfter = await pdfText().boundingBox();
  assert.ok(continuousBefore && continuousAfter && continuousAfter.y > continuousBefore.y + 5,
    'Continuous PDF mode must move within the page rather than snapping to the next page');
  await page.getByText('Page 2 of 3.', { exact: true }).waitFor();
  await screenshot('pdf-continuous');
  await openSettings();
  const scrollSingle = await pdfText().boundingBox();
  await select('Single', 'Double');
  await select('Double', 'Single');
  await appearance('Night');
  const scrollNight = await pdfText().boundingBox();
  assert.ok(scrollSingle && scrollNight && Math.abs(scrollSingle.width - scrollNight.width) < 1,
    'Continuous Single must refit after column changes and preserve scale on Night');
  await screenshot('pdf-continuous-night');
  await page.mouse.move(450, 350);
  await page.mouse.wheel(180, 0);
  await settle();
  const scrollHorizontal = await pdfText().boundingBox();
  assert.ok(scrollHorizontal && Math.abs(scrollHorizontal.x - scrollNight.x) < 1,
    'A width-fitted continuous page must not require horizontal scrolling');

  // Inspect opened popup routes under the opposite app/reader appearance.
  // Closed dropdown text alone cannot detect a stale host canvas color.
  await closeSettings();
  await backToLibrary();
  await click(page.getByRole('button', { name: 'Use dark theme', exact: true }));
  // Flutter may repeat the accessible name while the hovered tooltip is visible.
  await page.getByRole('button', { name: /^Use light theme\b/ }).waitFor();
  await settle();
  await click(page.getByRole('button', { name: 'Read EPUB', exact: true }));
  await showInitialControls(page.getByText('At the Gate', { exact: true }).first());
  await settle();
  await openSettings();
  await appearance('Light');
  await click(page.getByRole('button', { name: /Reading mode/ }));
  await page.getByRole('menuitem', { name: 'Continuous scroll', exact: true }).waitFor();
  await settle();
  await screenshot('dark-app-light-reader-menu');
  await click(page.getByRole('menuitem', { name: 'Continuous scroll', exact: true }));
  await page.getByRole('menuitem', { name: 'Continuous scroll', exact: true }).waitFor({ state: 'hidden' });
  await page.getByRole('button', { name: /Continuous scroll/ }).waitFor();
  await settle();
  await click(page.getByRole('button', { name: /Typeface/ }));
  await page.getByRole('menuitem', { name: 'Sans serif', exact: true }).waitFor();
  await settle();
  await screenshot('dark-app-light-reader-typeface');
  await click(page.getByRole('menuitem', { name: 'Sans serif', exact: true }));
  await page.getByRole('menuitem', { name: 'Sans serif', exact: true }).waitFor({ state: 'hidden' });
  await page.getByRole('button', { name: /Sans serif/ }).waitFor();
  await settle();
  await appearance('Night');
  await click(page.getByRole('button', { name: /Reading mode/ }));
  await page.getByRole('menuitem', { name: 'Paginated', exact: true }).waitFor();
  await settle();
  await screenshot('dark-app-night-reader-menu');
  await click(page.getByRole('menuitem', { name: 'Paginated', exact: true }));
  await page.getByRole('menuitem', { name: 'Paginated', exact: true }).waitFor({ state: 'hidden' });
  await page.getByRole('button', { name: /Paginated/ }).waitFor();
  await settle();
  await closeSettings();
  await backToLibrary();
  await page.getByRole('button', { name: 'Use light theme', exact: true }).waitFor();
  assert.deepEqual(errors, []);
  await checkMobileEpubScroll(browser, origin);
  await checkFormats(browser, origin, reader);
  console.log('Browser checks passed: worker protocol, focus mode and chapter keyboard focus, responsive settings, local files, cleanup, PDF pagination/scroll, column/appearance refitting and opened menus under opposite app themes.');
} finally {
  await browser.close();
  await rm(temp, { recursive: true, force: true });
  await new Promise(resolve => server.close(resolve));
}
