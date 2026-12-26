import { once } from 'node:events';
import { createReadStream } from 'node:fs';
import { stat, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { cpus, release, totalmem } from 'node:os';
import { extname, resolve, sep } from 'node:path';
import { chromium } from 'playwright-core';

const [build, output] = process.argv.slice(2);
if (!build || !output || process.argv.length !== 4) {
  throw new Error('Usage: node tool/ci/web/storage_performance.mjs WEB_BUILD OUTPUT_JSON');
}
const root = resolve(build);
const mime = {
  '.html': 'text/html',
  '.js': 'application/javascript',
  '.wasm': 'application/wasm',
  '.json': 'application/json',
};
const server = createServer(async (request, response) => {
  try {
    const url = new URL(request.url, 'http://127.0.0.1');
    const path = resolve(root, url.pathname === '/' ? 'index.html' : `.${decodeURIComponent(url.pathname)}`);
    if (request.method !== 'GET' || !path.startsWith(root + sep) || !(await stat(path)).isFile()) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, { 'Content-Type': mime[extname(path)] ?? 'application/octet-stream' });
    const file = createReadStream(path);
    file.on('error', () => response.destroy());
    response.on('close', () => file.destroy());
    file.pipe(response);
  } catch {
    if (response.headersSent) response.destroy();
    else response.writeHead(404).end();
  }
});

let browser;
try {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const origin = `http://127.0.0.1:${server.address().port}`;
  browser = await chromium.launch({
    channel: process.env.CHROME_EXECUTABLE ? undefined : 'chrome',
    executablePath: process.env.CHROME_EXECUTABLE,
  });
  const page = await browser.newPage();
  const endpoint = `${origin}/__momentum_fixture_result`;
  await page.route('**/*', async route => {
    const { origin: requestOrigin } = new URL(route.request().url());
    if (route.request().url() === endpoint) await route.fulfill({ status: 204 });
    else if (requestOrigin === origin) await route.continue();
    else await route.abort();
  });
  const result = page.waitForRequest(
    request => request.url() === endpoint && request.method() === 'POST',
    { timeout: 300_000 },
  );
  const [, request] = await Promise.all([page.goto(origin), result]);
  const evidence = request.postDataJSON();
  if (evidence.error) throw new Error(evidence.error);
  if (evidence.build_mode !== 'release' && evidence.build_mode !== 'profile') {
    throw new Error('Expected a profile or release result.');
  }
  evidence.host = {
    os: process.platform,
    version: release(),
    arch: process.arch,
    model: cpus()[0]?.model,
    logicalCpus: cpus().length,
    totalMemoryBytes: totalmem(),
    browserVersion: browser.version(),
  };
  await writeFile(output, `${JSON.stringify(evidence, null, 2)}\n`, { flag: 'wx' });
  console.log(`Wrote synthetic IndexedDB samples to ${output}`);
} finally {
  await browser?.close();
  server.close();
}
