import { once } from 'node:events';
import { createReadStream } from 'node:fs';
import { mkdir, stat } from 'node:fs/promises';
import { createServer } from 'node:http';
import { extname, resolve, sep } from 'node:path';
import { chromium } from 'playwright-core';

const root = resolve('build/web');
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
  const page = await browser.newPage();
  const errors = [];
  page.on('pageerror', error => errors.push(error.name));
  page.on('console', message => {
    if (message.text().startsWith('momentum.recovery ') &&
        /"severity":"(unexpected|fatal)"/.test(message.text())) {
      errors.push(message.text());
    }
  });
  await page.addInitScript(() => {
    window.addEventListener('flutter-first-frame', () => { window.momentumRendered = true; });
  });
  const start = performance.now();
  try {
    const response = await page.goto(`http://127.0.0.1:${server.address().port}`, { timeout: 15000 });
    if (!response?.ok()) throw new Error(`Web build returned HTTP ${response?.status()}`);
    await page.waitForFunction(() => window.momentumRendered && document.querySelector('flutter-view'), undefined, {
      timeout: 25000,
    });
    if (errors.length) throw new Error(`Browser reported application errors (${errors.join(', ')})`);
    const memory = await page.evaluate(() => performance.memory?.usedJSHeapSize);
    console.log(JSON.stringify({
      chrome: browser.version(),
      firstFrameMs: Math.round(performance.now() - start),
      usedJSHeapBytes: memory,
    }));
  } catch (error) {
    await mkdir('ci-results/web', { recursive: true });
    await page.screenshot({ path: 'ci-results/web/failure.png', timeout: 4000 }).catch(() => {});
    throw error;
  }
} finally {
  try {
    await browser?.close();
  } finally {
    server.close();
  }
}
