import { once } from 'node:events';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { extname, resolve, sep } from 'node:path';
import { chromium } from 'playwright-core';

const [build, output] = process.argv.slice(2);
if (!build || !output) throw new Error('Usage: node tool/ci/web/ui_audit.mjs WEB_BUILD OUTPUT');
const root = resolve(build);
await mkdir(output, { recursive: true });
const mime = {
  '.html': 'text/html', '.js': 'application/javascript', '.wasm': 'application/wasm',
  '.json': 'application/json', '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp',
};
const server = createServer(async ({ url }, response) => {
  try {
    const path = decodeURIComponent(new URL(url, 'http://127.0.0.1').pathname);
    const file = resolve(root, path === '/' ? 'index.html' : `.${path}`);
    if (!file.startsWith(root + sep)) return response.writeHead(404).end();
    const data = await readFile(file);
    response.writeHead(200, { 'Content-Type': mime[extname(file)] ?? 'application/octet-stream' }).end(data);
  } catch {
    response.writeHead(404).end();
  }
});
const width = Number(process.env.MOMENTUM_AUDIT_WIDTH ?? 390);
const height = Number(process.env.MOMENTUM_AUDIT_HEIGHT ?? 844);
const shellOnly = process.env.MOMENTUM_AUDIT_SHELL_ONLY === '1';
const auditJourneys = process.env.MOMENTUM_AUDIT_JOURNEYS === '1';
const expectTypedCommand = process.env.MOMENTUM_AUDIT_EXPECT_TYPED === '1';
const captures = [];
const issues = [];
const journeys = [];
let browser;

try {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const origin = `http://127.0.0.1:${server.address().port}`;
  const executablePath = process.env.CHROME_EXECUTABLE;
  browser = await chromium.launch({ channel: executablePath ? undefined : 'chrome', executablePath });
  const context = await browser.newContext({ viewport: { width, height }, serviceWorkers: 'block' });
  await context.route('**/*', route => new URL(route.request().url()).origin === origin
    ? route.continue() : route.abort());
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  page.on('pageerror', error => issues.push({ screen: 'browser', error: error.name || 'page error' }));
  await page.addInitScript(() => {
    window.momentumBlockedFonts = 0;
    window.addEventListener('error', event => {
      const message = String(event.error);
      if (message.startsWith('Exception: Failed to load font with url https://fonts.gstatic.com/') &&
          message.includes('ClientException: Failed to fetch')) {
        window.momentumBlockedFonts++;
        event.preventDefault();
      }
    });
  });

  async function start() {
    const response = await page.goto(origin, { timeout: 25000 });
    if (!response?.ok()) throw new Error('Could not load the local Momentum release.');
    const semantics = page.locator('flt-semantics-placeholder');
    const add = page.getByRole('button', { name: 'Add task', exact: true });
    await Promise.race([
      add.waitFor({ timeout: 25000 }),
      semantics.waitFor({ state: 'attached', timeout: 25000 }),
    ]);
    if (await semantics.count()) await semantics.evaluate(node => node.click());
    await add.waitFor({ timeout: 25000 });
  }
  async function capture(screen) {
    await page.mouse.move(2, 2);
    await page.waitForTimeout(350);
    const file = `${screen}.jpg`;
    await page.screenshot({ path: resolve(output, file), quality: 88 });
    const outline = await page.locator('body').ariaSnapshot();
    captures.push({ screen, file, outline });
    return outline;
  }
  async function run(screen, action) {
    try {
      await action();
      await capture(screen);
    } catch (error) {
      issues.push({ screen, error: error.message.split('\n')[0] });
      await page.screenshot({ path: resolve(output, `${screen}-diagnostic.jpg`), quality: 80 }).catch(() => {});
    }
  }
  const tab = name => page.getByRole('tab', { name, exact: true }).click();
  const search = () => page.getByRole('textbox', { name: 'Find a feature' });
  const activeInput = () => page.locator('textarea:focus, input:focus');
  async function type(locator, value) {
    await locator.click();
    await activeInput().waitFor({ state: 'attached' });
    await page.keyboard.press('ControlOrMeta+A');
    await page.keyboard.type(value, { delay: 20 });
  }
  async function openFeature(name) {
    await tab('More');
    await type(search(), name);
    await page.getByRole('button', { name: new RegExp(`^${name} `) }).first().click();
    await search().waitFor({ state: 'hidden' });
  }
  async function verifyJourney(name, steps, action) {
    try {
      await action();
      journeys.push({ name, steps, result: 'pass' });
    } catch (error) {
      journeys.push({ name, steps, result: 'fail' });
      issues.push({ screen: name, error: error.message.split('\n')[0] });
      await page.screenshot({ path: resolve(output, `${name}-diagnostic.jpg`), quality: 80 }).catch(() => {});
    }
  }
  async function capturePlan() {
    await tab('Plan');
    for (const period of ['Day', 'Week', 'Month', 'Year']) {
      await run(`plan-${period.toLowerCase()}`, async () => {
        await page.getByRole('checkbox', {
          name: `Show ${period.toLowerCase()} calendar ${period}`, exact: true,
        }).click();
      });
    }
  }

  await start();
  // The Today marker can appear before CanvasKit has painted the wallpaper.
  await page.waitForLoadState('networkidle', { timeout: 25000 });
  if (shellOnly) {
    await capture('today-empty');
  } else {
    await capture('today-empty');
    if (expectTypedCommand) {
      await page.getByRole('button', { name: 'Type a command', exact: true }).waitFor();
    }
    await page.getByRole('button', { name: 'Add task', exact: true }).click();
    await capture('task-form');
    if (expectTypedCommand) {
      await page.getByRole('alertdialog').getByRole('button', { name: 'Type a command' }).waitFor();
    }
    await run('today-populated', async () => {
      await type(page.getByRole('textbox', { name: 'Task Name *', exact: true }), 'Review the project notes');
      await page.getByRole('alertdialog').getByRole('button', { name: 'Add Task', exact: true }).click();
      await page.getByRole('alertdialog').waitFor({ state: 'hidden' });
      if (!(await page.locator('body').ariaSnapshot()).includes('Review the project notes')) {
        throw new Error('The synthetic task did not appear on Today.');
      }
    });

    await start();
    await capturePlan();
    await run('progress', async () => {
      await tab('Progress');
      await page.getByRole('heading', { name: 'Progress', exact: true }).waitFor();
    });
    await run('more', async () => { await tab('More'); await search().waitFor(); });
    await run('more-empty-search', async () => { await type(search(), 'no matching feature'); });

    for (const [screen, name] of [
      ['tasks', 'Tasks'], ['streak', 'Routines and streaks'], ['instructions', 'Instructions'],
      ['typed-command', 'Type a command'], ['magic-todo', 'Magic Todo'], ['journal', 'Journal'],
      ['journey', 'Journey'], ['motivation', 'Motivation'], ['log-earn', 'Log & Earn'],
      ['goals', 'Reward goals'], ['reward-budget', 'Reward budget'], ['settings', 'Settings'],
    ]) {
      await run(screen, async () => {
        await start();
        await openFeature(name);
      });
    }

    if (auditJourneys) {
      await verifyJourney('weekly-productivity', 2, async () => {
        await start();
        await tab('Progress');
        const weekly = page.getByRole('checkbox', { name: 'Weekly', exact: true });
        await weekly.click();
        await page.getByRole('checkbox', { name: 'Weekly', exact: true, checked: true }).waitFor();
      });
      await verifyJourney('journal-save-reopen', 7, async () => {
        await start();
        const journal = page.getByRole('button', { name: 'Reflect on today', exact: true });
        await journal.click();
        const reflection = 'Reviewed the plan and set aside time for reflection.';
        await type(page.getByRole('textbox', { name: 'Your reflection' }), reflection);
        await page.getByRole('button', { name: 'Save reflection', exact: true }).click();
        await page.getByRole('button', { name: 'Save reflection', exact: true }).waitFor();
        await start();
        await openFeature('Journal');
        await page.getByRole('button', { name: 'Delete entry', exact: true }).waitFor();
        await page.getByRole('textbox', { name: 'Your reflection' }).click();
        await page.waitForFunction(expected => {
          let editor = document.activeElement;
          while (editor?.shadowRoot?.activeElement) editor = editor.shadowRoot.activeElement;
          return editor instanceof HTMLTextAreaElement && editor.value.trim() === expected;
        }, reflection);
      });
      await verifyJourney('change-appearance', 9, async () => {
        await start();
        await openFeature('Settings');
        await page.getByRole('button', { name: /^Theme (Dark|Gamified|Calm|Minimal)$/ }).click();
        const choice = { name: 'Light', exact: true };
        await page.getByRole('button', choice)
          .or(page.getByRole('option', choice))
          .or(page.getByRole('menuitem', choice)).click();
        await page.getByRole('button', { name: 'Theme Light', exact: true }).waitFor();
        await start();
        await openFeature('Settings');
        await page.getByRole('button', { name: 'Theme Light', exact: true }).waitFor();
      });
    }

    await run('profile', async () => {
      await start();
      await openFeature('Routines and streaks');
      await page.getByRole('button', { name: 'Profile and milestones', exact: true }).click();
      const edit = page.getByRole('button', { name: 'Edit username', exact: true });
      await edit.click();
      const username = page.getByRole('textbox', { name: 'Username', exact: true });
      await type(username, 'Momentum QA');
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await username.waitFor({ state: 'hidden' });
      const position = await edit.boundingBox();
      if (position) {
        await page.mouse.move(width / 2, height / 2);
        await page.mouse.wheel(0, position.y - height / 3);
      }
      if (!(await page.locator('body').ariaSnapshot()).includes('Momentum QA')) {
        throw new Error('The synthetic profile name did not appear.');
      }
    });
  }

  await writeFile(resolve(output, 'manifest.json'), `${JSON.stringify({
    browser: browser.version(), viewport: { width, height },
    source: process.env.MOMENTUM_BUILD_COMMIT ?? null,
    sourceState: process.env.MOMENTUM_SOURCE_STATE ?? 'checkout',
    dataset: 'Fresh IndexedDB in a loopback-only context with one synthetic task',
    captures, journeys, issues,
  }, null, 2)}\n`);
  console.log(`Captured ${captures.length} views. Recorded ${issues.length} issues.`);
  if (issues.length) process.exitCode = 1;
} finally {
  await browser?.close();
  server.close();
}
