import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { createReadStream } from 'node:fs';
import { mkdtemp, readFile, rm, stat } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { extname, resolve, sep } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { once } from 'node:events';

const root = resolve('build/web');
const types = { '.html': 'text/html', '.js': 'application/javascript', '.wasm': 'application/wasm', '.json': 'application/json' };
const requests = new Set();
const server = createServer(async ({ url }, response) => {
  try {
    const pathname = new URL(url, 'http://localhost').pathname;
    requests.add(pathname);
    const file = resolve(root, pathname === '/' ? 'index.html' : `.${decodeURIComponent(pathname)}`);
    if (!file.startsWith(root + sep) || !(await stat(file)).isFile()) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, { 'Content-Type': types[extname(file)] ?? 'application/octet-stream' });
    createReadStream(file).pipe(response);
  } catch {
    response.writeHead(404).end();
  }
});

async function until(predicate, description, milliseconds = 25000) {
  const deadline = Date.now() + milliseconds;
  while (Date.now() < deadline) {
    const value = await predicate();
    if (value) return value;
    await delay(200);
  }
  throw new Error(description);
}

const profile = await mkdtemp(resolve(tmpdir(), 'momentum-ci-chrome-'));
server.listen(0, '127.0.0.1');
await once(server, 'listening');
const chrome = spawn(process.env.CHROME_EXECUTABLE ?? 'google-chrome', [
  '--headless', '--no-first-run', '--no-default-browser-check', '--remote-debugging-port=0',
  `--user-data-dir=${profile}`, 'about:blank',
], { stdio: 'ignore' });
const exited = new Promise(resolveExit => {
  chrome.once('exit', resolveExit);
  chrome.once('error', resolveExit);
});
let socket;
try {
  const port = await Promise.race([
    until(async () => {
      try {
        return Number((await readFile(resolve(profile, 'DevToolsActivePort'), 'utf8')).split('\n')[0]);
      } catch (error) {
        if (error.code !== 'ENOENT') throw error;
      }
    }, 'Chrome did not open its DevTools endpoint', 12000),
    exited.then(() => { throw new Error('Chrome process exited before smoke validation'); }),
  ]);
  const pages = await (await fetch(`http://127.0.0.1:${port}/json/list`, { signal: AbortSignal.timeout(5000) })).json();
  socket = new WebSocket(pages.find(page => page.type === 'page').webSocketDebuggerUrl);
  await Promise.race([once(socket, 'open'), delay(5000).then(() => { throw new Error('Chrome DevTools connection timed out'); })]);
  let id = 0;
  const errors = [];
  const pending = new Map();
  socket.addEventListener('message', ({ data }) => {
    const message = JSON.parse(data);
    if (message.method === 'Runtime.exceptionThrown') errors.push(message.params.exceptionDetails.text);
    if (message.method === 'Runtime.consoleAPICalled' && message.params.args.some(
      argument => /Momentum: (framework|unexpected application) error/.test(argument.value ?? ''),
    )) errors.push('Momentum reported an application error');
    if (pending.has(message.id)) pending.get(message.id)(message);
  });

  async function command(method, params = {}) {
    const request = ++id;
    const timer = AbortSignal.timeout(5000);
    try {
      return await new Promise((resolveResult, reject) => {
        timer.addEventListener('abort', () => reject(new Error(`${method} timed out`)), { once: true });
        pending.set(request, message => message.error ? reject(new Error(method)) : resolveResult(message.result));
        socket.send(JSON.stringify({ id: request, method, params }));
      });
    } finally {
      pending.delete(request);
    }
  }

  await command('Runtime.enable');
  await command('Page.enable');
  await command('Page.addScriptToEvaluateOnNewDocument', {
    source: 'addEventListener("flutter-first-frame", () => window.momentumRendered = true)',
  });
  const origin = `http://127.0.0.1:${server.address().port}`;
  const navigation = await command('Page.navigate', { url: origin });
  if (navigation.errorText) throw new Error('Chrome could not navigate to the build');
  const start = performance.now();
  let state;
  let rendered = false;
  try {
    await until(async () => {
      const value = await command('Runtime.evaluate', {
        expression: '({ready: document.readyState, frame: window.momentumRendered === true, view: document.querySelector("flutter-view") !== null})',
        returnByValue: true,
      });
      state = value.result.value;
      return state?.frame && state.view;
    }, 'Flutter Web did not render its first frame');
    rendered = true;
  } finally {
    if (!rendered) console.error({ state, requests: [...requests], errors });
  }
  if (errors.length) throw new Error(`Chrome reported ${errors.length} application error(s)`);
  console.log(`Flutter Web rendered in ${Math.round(performance.now() - start)} ms`);
} finally {
  socket?.close();
  chrome.kill();
  await Promise.race([exited, delay(3000)]);
  server.close();
  await rm(profile, { recursive: true, force: true, maxRetries: 4, retryDelay: 250 });
}
