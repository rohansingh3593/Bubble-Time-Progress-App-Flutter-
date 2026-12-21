import { createHash } from 'node:crypto';
import { once } from 'node:events';
import { createReadStream } from 'node:fs';
import { mkdir, readFile, stat } from 'node:fs/promises';
import { createServer } from 'node:http';
import { cpus, release, totalmem } from 'node:os';
import { extname, resolve, sep } from 'node:path';
import { chromium } from 'playwright-core';
import { measureNavigation, navigationViewport } from './navigation_soak.mjs';

const root = resolve(process.env.MOMENTUM_WEB_BUILD ?? 'build/web');
const navigationSoak = process.env.MOMENTUM_WEB_NAVIGATION_SOAK === '1';
const trials = navigationSoak ? 1 : sampleCount('MOMENTUM_WEB_TRIALS', 1, 1);
const warmups = navigationSoak ? 0 : sampleCount('MOMENTUM_WEB_WARMUPS', 0, 0);
const cycles = navigationSoak ? sampleCount('MOMENTUM_SOAK_CYCLES', 35, 1, 1200) : 0;
const cyclePeriodMs = Number(process.env.MOMENTUM_SOAK_PERIOD_MS ?? 1800);
if (navigationSoak && (!Number.isSafeInteger(cyclePeriodMs) || cyclePeriodMs < 0)) {
  throw new Error('MOMENTUM_SOAK_PERIOD_MS must be a nonnegative integer.');
}

function sampleCount(name, fallback, minimum, maximum = 100) {
  const count = Number(process.env[name] ?? fallback);
  if (!Number.isInteger(count) || count < minimum || count > maximum) {
    throw new Error(`${name} must be an integer between ${minimum} and ${maximum}.`);
  }
  return count;
}
const types = {
  '.html': 'text/html',
  '.js': 'application/javascript',
  '.wasm': 'application/wasm',
  '.json': 'application/json',
};
const server = createServer(async ({ url }, response) => {
  try {
    const pathname = new URL(url, 'http://localhost').pathname;
    const file = resolve(root, pathname === '/' ? 'index.html' : `.${decodeURIComponent(pathname)}`);
    if (!file.startsWith(root + sep) || !(await stat(file)).isFile()) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, { 'Content-Type': types[extname(file)] ?? 'application/octet-stream' });
    await new Promise((done, fail) => {
      const stream = createReadStream(file);
      stream.once('error', fail);
      response.once('close', done);
      stream.pipe(response);
    });
  } catch {
    if (response.headersSent) response.destroy();
    else response.writeHead(404).end();
  }
});

async function measureLaunch(page, load, errors) {
  errors.length = 0;
  const response = await load();
  if (!response?.ok()) throw new Error(`Web build returned HTTP ${response?.status()}`);
  await page.waitForFunction(() => window.momentumFirstFrame !== undefined && document.querySelector('flutter-view'),
    undefined, { timeout: 25000 });
  // Flutter enables its accessibility tree through this control. A storage
  // loading frame can precede the Today screen and its navigation controls.
  const semantics = page.locator('flt-semantics-placeholder');
  if (await semantics.count()) await semantics.evaluate(node => node.click());
  await page.getByRole('button', { name: 'Add task', exact: true }).waitFor({ timeout: 25000 });
  if (errors.length) throw new Error(`Browser reported application errors (${errors.join(', ')})`);
  return page.evaluate(() => ({
    firstFrameMs: window.momentumFirstFrame,
    todayReadyMs: performance.now(),
    usedJSHeapBytes: performance.memory?.usedJSHeapSize ?? null,
    blockedFontErrors: window.momentumBlockedFontErrors,
  }));
}

function summarize(rows) {
  const statistics = {};
  for (const key of Object.keys(rows[0])) {
    const values = rows.map(row => row[key]).filter(value => value !== null).sort((a, b) => a - b);
    if (values.length === 0) continue;
    const middle = Math.floor(values.length / 2);
    statistics[key] = {
      median: (values[Math.floor((values.length - 1) / 2)] + values[middle]) / 2,
      p95: values[Math.ceil(values.length * 0.95) - 1],
      max: values.at(-1),
    };
  }
  return statistics;
}

let browser;
try {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const executablePath = process.env.CHROME_EXECUTABLE;
  browser = await chromium.launch({
    channel: executablePath ? undefined : 'chrome',
    executablePath,
    timeout: 20000,
  });
  const origin = `http://127.0.0.1:${server.address().port}`;
  const freshContext = [];
  const sameContextReload = [];
  let navigation;
  for (let trial = -warmups; trial < trials; trial++) {
    const context = await browser.newContext({
      serviceWorkers: 'block',
      ...(navigationSoak ? { viewport: navigationViewport } : {}),
    });
    // Route interception also disables HTTP cache. A reload still reuses the
    // browser context and its newly-created IndexedDB storage.
    await context.route('**/*', route => new URL(route.request().url()).origin === origin
      ? route.continue() : route.abort());
    const page = await context.newPage();
    const errors = [];
    page.on('pageerror', error => errors.push(error.name || 'unknown error'));
    page.on('console', message => {
      if (message.text().startsWith('momentum.recovery ') &&
          /"severity":"(unexpected|fatal)"/.test(message.text())) {
        errors.push('application recovery diagnostic');
      }
    });
    await page.addInitScript(() => {
      window.momentumBlockedFontErrors = 0;
      window.addEventListener('error', event => {
        // The offline fixture intentionally blocks Google Fonts. Record the
        // known fallback error and leave unrelated browser errors visible.
        const message = String(event.error);
        if (message.startsWith('Exception: Failed to load font with url https://fonts.gstatic.com/') &&
            message.includes('ClientException: Failed to fetch')) {
          window.momentumBlockedFontErrors++;
          event.preventDefault();
        }
      });
      window.addEventListener('flutter-first-frame', () => { window.momentumFirstFrame = performance.now(); },
        { once: true });
    });
    try {
      const fresh = await measureLaunch(page, () => page.goto(origin, { timeout: 15000 }), errors);
      if (navigationSoak) {
        freshContext.push(fresh);
        navigation = await measureNavigation(context, page, errors, { cycles, cyclePeriodMs, summarize });
        continue;
      }
      const reload = await measureLaunch(page, () => page.reload({ timeout: 15000 }), errors);
      if (trial >= 0) {
        freshContext.push(fresh);
        sameContextReload.push(reload);
      }
    } catch (error) {
      await mkdir('ci-results/web', { recursive: true });
      await page.screenshot({ path: 'ci-results/web/failure.png', timeout: 4000 }).catch(() => {});
      throw error;
    } finally {
      await context.close();
    }
  }
  console.log(JSON.stringify({
    environment: {
      chrome: browser.version(), os: `${process.platform} ${release()}`, arch: process.arch,
      cpu: cpus()[0]?.model, logicalCpus: cpus().length, memoryBytes: totalmem(),
      commit: process.env.MOMENTUM_BUILD_COMMIT ?? process.env.GITHUB_SHA ?? null,
      sourceState: process.env.MOMENTUM_SOURCE_STATE ?? 'committed', buildMode: 'release',
      flutter: process.env.FLUTTER_VERSION ?? null,
      dart: process.env.DART_VERSION ?? null,
      network: 'loopback only, HTTP cache and service worker disabled', datasetTasks: 0,
      trials, warmups,
    },
    freshContext: { samples: freshContext, summary: summarize(freshContext) },
    ...(navigationSoak ? {
      jsBuildSha256: createHash('sha256').update(await readFile(resolve(root, 'main.dart.js'))).digest('hex'),
      navigation,
    } : { sameContextReload: { samples: sameContextReload, summary: summarize(sameContextReload) } }),
  }, null, 2));
} finally {
  try {
    await browser?.close();
  } finally {
    server.close();
  }
}
