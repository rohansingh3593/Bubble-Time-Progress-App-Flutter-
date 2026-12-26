import { spawn } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { closeSync, createReadStream, existsSync, lstatSync, mkdirSync, openSync, readFileSync, realpathSync, statSync, watch, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { basename, dirname, extname, isAbsolute, join, relative, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { crc32 } from 'node:zlib';

const root = realpathSync(fileURLToPath(new URL('../', import.meta.url)));
const [mode = 'run', chrome, option, force] = process.argv.slice(2);
const appRoot = dirname(root);
const artifacts = join(appRoot, 'artifacts');
const logs = join(artifacts, 'logs');
const reports = join(artifacts, 'reports');
const screenshots = join(artifacts, 'screenshots');
const workspace = join(artifacts, 'workspace');
const cfg = readJson(join(artifacts, 'config', 'local_test_config.json'));
const backupRoot = join(artifacts, 'backups');
const state = join(artifacts, 'storage', 'chrome');
const profile = join(state, 'profile');
const marks = join(state, 'owner.json');
const activePort = join(profile, 'DevToolsActivePort');
let site = join(workspace, 'chrome-app');
const origin = 'http://127.0.0.1:48207';
const stamp = new Date().toISOString().replace(/[-:]/g, '').replace('T', '-').replace('.', '-').replace('Z', '');
const bootSession = randomUUID();
const bootPath = '/__momentum_qa__';
const boot = origin + bootPath + '?session=' + bootSession;
const qaMarker = 'momentum-local-qa-owner';

function readJson(path) {
  return JSON.parse(readFileSync(path, 'utf8').replace(/^\uFEFF/, ''));
}

function writeJson(path, value) {
  writeFileSync(safe(path), JSON.stringify(value, null, 2) + '\n', { flag: 'wx' });
}

function safe(path) {
  const full = resolve(path);
  const normalized = full.toLowerCase();
  const qa = root.toLowerCase();
  const output = artifacts.toLowerCase();
  const inArtifacts = normalized === output || normalized.startsWith(output + '\\');
  if (!inArtifacts && normalized !== qa && !normalized.startsWith(qa + '\\')) {
    throw new Error('Path is outside the QA workspace and artifact folder');
  }
  const boundary = (inArtifacts ? dirname(artifacts) : root).toLowerCase();
  for (let current = full; current.toLowerCase() !== boundary; current = dirname(current)) {
    if (existsSync(current) && (lstatSync(current).isSymbolicLink() || realpathSync(current).toLowerCase() !== current.toLowerCase())) {
      throw new Error('Refusing a linked QA path: ' + current);
    }
  }
  return full;
}

function sha(bytes) {
  return createHash('sha256').update(bytes).digest('hex');
}

function observeSource() {
  const folders = ['lib', 'web', 'assets', 'native'];
  const manifests = ['pubspec.yaml', 'pubspec.lock'];
  const manifestHash = name => {
    try { return sha(readFileSync(join(appRoot, name))); }
    catch (error) { if (error.code === 'ENOENT') return null; throw error; }
  };
  const hashes = new Map(manifests.map(name => [name, manifestHash(name)]));
  const changed = { time: 0, dependencies: false };
  const watchers = new Map();
  const mark = (dependency = false) => {
    changed.time = Date.now();
    changed.dependencies ||= dependency;
  };
  const attach = name => {
    watchers.get(name)?.close();
    watchers.delete(name);
    const path = join(appRoot, name);
    if (!existsSync(path)) return;
    try {
      const watcher = watch(path, { recursive: true }, () => mark());
      watcher.on('error', error => console.error(`Watching ${name} failed: ${error.message}`));
      watchers.set(name, watcher);
    } catch (error) {
      if (error.code !== 'ENOENT') throw error;
    }
  };
  const rootWatcher = watch(appRoot, (event, name) => {
    if (manifests.includes(name)) {
      const hash = manifestHash(name);
      if (hash !== hashes.get(name)) { hashes.set(name, hash); mark(true); }
    }
    if (event === 'rename' && folders.includes(name)) {
      mark();
      attach(name);
    }
  });
  folders.forEach(attach);
  return { changed, close() { rootWatcher.close(); watchers.forEach(watcher => watcher.close()); } };
}

async function buildWeb(output, { rebuild = false, dependencies = false } = {}) {
  const args = ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File',
    join(root, 'scripts', 'run_chrome.ps1'), '-BuildOnly', output];
  if (rebuild) args.push('-Rebuild');
  if (dependencies) args.push('-RefreshDependencies');
  const worker = spawn(option, args, { windowsHide: true, stdio: ['ignore', 'inherit', 'inherit'] });
  return new Promise((resolveBuild, rejectBuild) => {
    worker.once('error', rejectBuild);
    worker.once('close', code => resolveBuild(code === 0));
  });
}

async function followSource(cdp, browser, changed) {
  let output = 'chrome-watch-b';
  while (browser.exitCode === null && browser.signalCode === null) {
    await delay(350);
    if (!changed.time || Date.now() - changed.time < 750) continue;
    if (browser.exitCode !== null || browser.signalCode !== null) return;
    const dependencies = changed.dependencies;
    changed.time = 0;
    changed.dependencies = false;
    console.log('Source changes detected. Rebuilding the local Chrome app...');
    if (!await buildWeb(output, { rebuild: true, dependencies })) {
      changed.dependencies ||= dependencies;
      console.error('The rebuild failed. Chrome is still running the last successful build. Save another edit to retry.');
      continue;
    }
    if (browser.exitCode !== null || browser.signalCode !== null) return;
    site = safe(join(workspace, output));
    output = output === 'chrome-watch-a' ? 'chrome-watch-b' : 'chrome-watch-a';
    await cdp.send('Page.reload', { ignoreCache: true });
    console.log('Chrome reloaded the updated local build.');
  }
}

function loadBaseline() {
  const lock = readFileSync(join(dirname(root), 'pubspec.lock'), 'utf8');
  const hive = lock.match(/^  hive:\r?\n([\s\S]+?)(?=^  \S|^\S|(?![\s\S]))/m);
  if (!hive || !/^\s+version: "2\.2\.3"\s*$/m.test(hive[1])) {
    throw new Error('The Hive browser transfer is pinned to Hive 2.2.3.');
  }
  const saved = safe(join(artifacts, 'baseline'));
  const baseline = existsSync(saved) ? saved : join(root, 'storage', 'baseline');
  const definition = readJson(safe(join(baseline, 'baseline.json')));
  const bytes = readFileSync(safe(join(baseline, 'tasksbox.hive')));
  if (definition.commit !== cfg.fixture_id || definition.databaseSha256.toLowerCase() !== sha(bytes)) {
    throw new Error('The baseline Hive file failed its pinned checksum.');
  }

  // Keep the original adapter-encoded values intact. The VM frame wrapper
  // carries length, key and CRC; Hive 2.2.3's web backend uses an ArrayBuffer
  // with the 0x90A9 prefix and the same encoded value.
  const current = new Map();
  for (let offset = 0; offset < bytes.length;) {
    if (offset + 10 > bytes.length) throw new Error('Truncated Hive frame.');
    const size = bytes.readUInt32LE(offset);
    const end = offset + size;
    const valueEnd = end - 4;
    if (size < 10 || end > bytes.length || crc32(bytes.subarray(offset, valueEnd)) !== bytes.readUInt32LE(valueEnd)) {
      throw new Error('Malformed Hive frame at ' + offset);
    }
    const keyLength = bytes[offset + 5];
    const start = offset + 6 + keyLength;
    if (bytes[offset + 4] !== 1 || !keyLength || start > valueEnd) {
      throw new Error('Unexpected key in the Momentum fixture box.');
    }
    const key = new TextDecoder('utf-8', { fatal: true }).decode(bytes.subarray(offset + 6, start));
    if (start === valueEnd) current.delete(key);
    else current.set(key, [key, 'buffer', Buffer.concat([Buffer.from([0x90, 0xA9]), bytes.subarray(start, valueEnd)]).toString('base64')]);
    offset = end;
  }
  if (!current.has('__meta_schema_version__') || !current.has('__meta_user_profile__')) {
    throw new Error('No verified Momentum schema and QA profile records were found.');
  }
  return { hash: sha(bytes), rows: [...current.values()] };
}

function profileOwner() {
  mkdirSync(safe(state), { recursive: true });
  safe(profile);
  if (!existsSync(marks)) {
    if (existsSync(profile)) throw new Error('The Chrome profile has no QA ownership record.');
    writeJson(marks, { id: randomUUID(), origin, commit: cfg.fixture_id });
  }
  const owner = readJson(safe(marks));
  if (owner.origin !== origin || owner.commit !== cfg.fixture_id || !/^[0-9a-f-]{36}$/.test(owner.id)) {
    throw new Error('The Chrome profile ownership record is invalid.');
  }
  return owner;
}

const mime = {
  '.css': 'text/css; charset=utf-8',
  '.html': 'text/html; charset=utf-8',
  '.ico': 'image/x-icon',
  '.js': 'text/javascript; charset=utf-8',
  '.json': 'application/json',
  '.png': 'image/png',
  '.wasm': 'application/wasm',
};
const headers = {
  'Cache-Control': 'no-store',
  'X-Content-Type-Options': 'nosniff',
  'Content-Security-Policy': "default-src 'self'; connect-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; script-src 'self' 'wasm-unsafe-eval' blob:; worker-src 'self' blob:; font-src 'self' data: blob:; object-src 'none'; base-uri 'self'; frame-ancestors 'none'",
};

function serve(request, response) {
  try {
    if (request.headers.host !== '127.0.0.1:48207' || !['GET', 'HEAD'].includes(request.method)) {
      response.writeHead(403, headers).end();
      return;
    }
    const url = new URL(request.url, origin);
    const path = decodeURIComponent(url.pathname);
    if (path === bootPath) {
      if (url.href !== boot) {
        response.writeHead(404, headers).end();
        return;
      }
      const page = '<!doctype html><meta charset="utf-8"><title>Momentum Local QA</title>' +
        '<meta name="momentum-qa-session" content="' + bootSession + '">' +
        '<p>Opening Momentum...</p>';
      response.writeHead(200, { ...headers, 'Content-Type': mime['.html'] })
        .end(request.method === 'HEAD' ? undefined : page);
      return;
    }
    const filename = safe(resolve(site, '.' + (path === '/' ? '/index.html' : path)));
    const within = relative(site, filename);
    if (within.startsWith('..') || isAbsolute(within) || !existsSync(filename) || !statSync(filename).isFile()) {
      response.writeHead(404, headers).end();
      return;
    }
    response.writeHead(200, { ...headers, 'Content-Type': mime[extname(filename)] ?? 'application/octet-stream' });
    if (request.method === 'HEAD') response.end();
    else createReadStream(filename).pipe(response);
  } catch {
    response.writeHead(400, headers).end();
  }
}

class Protocol {
  constructor(socket) {
    this.socket = socket;
    this.sequence = 0;
    this.pending = new Map();
    this.messages = [];
    this.responses = [];
    socket.addEventListener('close', () => {
      for (const entry of this.pending.values()) {
        clearTimeout(entry.timer);
        entry.reject(new Error('The Chrome debugging connection closed.'));
      }
      this.pending.clear();
    });
    socket.addEventListener('message', ({ data }) => {
      const packet = JSON.parse(data);
      if (packet.id) {
        const entry = this.pending.get(packet.id);
        if (entry) {
          this.pending.delete(packet.id);
          clearTimeout(entry.timer);
          if (packet.error) entry.reject(new Error(packet.error.message));
          else entry.resolve(packet.result);
        }
      } else if (packet.method === 'Log.entryAdded' || packet.method === 'Runtime.exceptionThrown') {
        this.messages.push(packet.params);
      } else if (packet.method === 'Network.responseReceived') {
        this.responses.push(packet.params.response.url);
      }
    });
  }

  static async connect(url) {
    const socket = new WebSocket(url);
    await new Promise((resolveOpen, rejectOpen) => {
      const timer = setTimeout(() => { socket.close(); rejectOpen(new Error('Chrome debugging connection timed out.')); }, 6000);
      socket.addEventListener('open', () => { clearTimeout(timer); resolveOpen(); }, { once: true });
      socket.addEventListener('error', () => { clearTimeout(timer); rejectOpen(new Error('Could not connect to the QA Chrome tab.')); }, { once: true });
    });
    return new Protocol(socket);
  }

  send(method, params = {}) {
    const id = ++this.sequence;
    return new Promise((resolveReply, rejectReply) => {
      const timer = setTimeout(() => { this.pending.delete(id); rejectReply(new Error(method + ' timed out')); }, 12000);
      this.pending.set(id, { resolve: resolveReply, reject: rejectReply, timer });
      this.socket.send(JSON.stringify({ id, method, params }));
    });
  }

  async evaluate(expression) {
    const reply = await this.send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (reply.exceptionDetails) {
      throw new Error(reply.exceptionDetails.exception?.description ?? reply.exceptionDetails.text);
    }
    return reply.result.value;
  }
}

function databaseOperation(operation, markerKey, owner, expectedPage, expectedSession, rows) {
  if (location.href !== expectedPage ||
      document.querySelector('meta[name="momentum-qa-session"]')?.content !== expectedSession) {
    throw new Error('The verified QA page changed before Chrome storage could be opened.');
  }
  const previous = localStorage.getItem(markerKey);
  if (previous && previous !== owner) throw new Error('Unexpected profile owner.');

  return new Promise((resolveOperation, rejectOperation) => {
    const request = indexedDB.open('tasksbox', 1);
    request.onblocked = () => rejectOperation(new Error('Close other QA tabs before changing the database.'));
    request.onerror = () => rejectOperation(request.error);
    request.onupgradeneeded = () => request.result.createObjectStore('box');
    request.onsuccess = () => {
      const db = request.result;
      const writes = operation === 'initialize' || operation === 'replace';
      let tx;
      let error;
      let result;
      try {
        if (db.objectStoreNames.length !== 1 || !db.objectStoreNames.contains('box')) {
          throw new Error('Unexpected Hive IndexedDB store.');
        }
        tx = db.transaction('box', writes ? 'readwrite' : 'readonly');
        tx.onabort = () => { db.close(); rejectOperation(error ?? tx.error ?? new Error('IndexedDB transaction aborted.')); };
        tx.oncomplete = () => {
          db.close();
          try {
            if (writes) localStorage.setItem(markerKey, owner);
            resolveOperation(result);
          } catch (cause) { rejectOperation(cause); }
        };
        const store = tx.objectStore('box');
        const keys = store.getAllKeys();
        const values = store.getAll();
        values.onsuccess = () => {
          try {
            const stored = values.result.map((value, i) => {
              if (!(value instanceof ArrayBuffer)) {
                if (!Array.isArray(value)) throw new Error('Unexpected value in Momentum Box<List>.');
                return [keys.result[i], 'plain', value];
              }
              const bytes = new Uint8Array(value);
              let binary = '';
              for (let j = 0; j < bytes.length; j += 4096) {
                binary += String.fromCharCode(...bytes.subarray(j, j + 4096));
              }
              return [keys.result[i], 'buffer', btoa(binary)];
            });
            if (operation === 'inspect') {
              if (previous !== owner) throw new Error('This Chrome database has not been seeded by the QA launcher.');
              result = stored;
              return;
            }
            if (operation === 'initialize' && stored.length) {
              if (previous !== owner) {
                const expected = new Map(rows.map(row => [row[0], JSON.stringify(row)]));
                if (stored.length !== rows.length || stored.some(row => expected.get(row[0]) !== JSON.stringify(row))) {
                  throw new Error('Refusing to seed a non-empty, unowned Chrome database.');
                }
              }
              result = { seeded: false, keys: stored.length };
              return;
            }
            if (operation === 'replace') {
              if (previous !== owner) throw new Error('Refusing to replace an unowned Chrome database.');
              store.clear();
            }
            for (const [key, format, value] of rows) {
              store.add(format === 'buffer' ? Uint8Array.from(atob(value), ch => ch.charCodeAt(0)).buffer : value, key);
            }
            result = { seeded: true, keys: rows.length };
          } catch (cause) { error = cause; tx.abort(); }
        };
      } catch (cause) {
        db.close();
        rejectOperation(cause);
      }
    };
  });
}

async function waitForTab(launched, child) {
  const deadline = Date.now() + 30000;
  while (Date.now() < deadline && child.exitCode === null) {
    try {
      if (statSync(activePort).mtimeMs >= launched - 1000) {
        const [port] = readFileSync(safe(activePort), 'utf8').trim().split(/\r?\n/);
        if (/^\d{2,5}$/.test(port)) {
          const targets = await fetch('http://127.0.0.1:' + port + '/json/list', { signal: AbortSignal.timeout(1500) }).then(r => r.json());
          const tab = targets.find(t => t.type === 'page' && t.url === boot);
          if (tab && tab.webSocketDebuggerUrl.startsWith('ws://127.0.0.1:' + port + '/devtools/page/')) {
            return Protocol.connect(tab.webSocketDebuggerUrl);
          }
        }
      }
    } catch (error) {
      if (Date.now() >= deadline - 500) throw error;
    }
    await delay(250);
  }
  throw new Error('Could not find the boot tab in the dedicated Chrome profile.');
}

async function waitForBootPage(cdp) {
  await cdp.send('Network.setBypassServiceWorker', { bypass: true });
  const navigation = await cdp.send('Page.navigate', { url: boot });
  if (navigation.errorText) {
    throw new Error('Chrome could not navigate to the QA server. ' + navigation.errorText);
  }

  const deadline = Date.now() + 12000;
  let page;
  while (Date.now() < deadline) {
    try {
      page = await cdp.evaluate(`({
        url: location.href,
        state: document.readyState,
        session: document.querySelector('meta[name="momentum-qa-session"]')?.content ?? null
      })`);
    } catch (error) {
      if (!/context.*(destroyed|not found)|cannot find context|inspected target navigated/i.test(error.message)) {
        throw error;
      }
    }
    if (page?.url === boot && page.session === bootSession && page.state !== 'loading') return;
    await delay(150);
  }
  const lastPage = page?.url ? new URL(page.url) : null;
  const location = lastPage ? lastPage.protocol + '//' + lastPage.host + lastPage.pathname : 'no document';
  throw new Error('Chrome did not load the verified QA page. Last browser location was ' + location + '.');
}

function assertRows(rows) {
  if (!Array.isArray(rows) || !rows.length || rows.length > 100000) throw new Error('Invalid Chrome Hive snapshot.');
  const seen = new Set();
  for (const [key, format, value] of rows) {
    if ((typeof key !== 'string' && (!Number.isSafeInteger(key) || key < 0)) || seen.has(key) ||
      !((format === 'plain' && Array.isArray(value)) ||
        (format === 'buffer' && typeof value === 'string' && /^[A-Za-z0-9+/]+={0,2}$/.test(value) && value.length % 4 === 0))) {
      throw new Error('Invalid Chrome Hive snapshot entry.');
    }
    seen.add(key);
  }
}

function saveBackup(rows) {
  assertRows(rows);
  const name = 'chrome-' + stamp + '-' + randomUUID().slice(0, 8);
  const folder = safe(join(backupRoot, name));
  mkdirSync(safe(backupRoot), { recursive: true });
  mkdirSync(folder);
  writeJson(join(folder, 'indexeddb.json'), { platform: 'chrome', origin, commit: cfg.fixture_id, checksum: sha(JSON.stringify(rows)), rows });
  return name;
}

function readBackup(name) {
  if (!/^chrome-\d{8}-\d{6}-\d{3}-[0-9a-f]{8}$/.test(name ?? '')) {
    throw new Error('Supply an exact Chrome backup folder name.');
  }
  const saved = safe(join(backupRoot, name));
  const folder = existsSync(saved) ? saved : join(root, 'backups', name);
  const file = readJson(safe(join(folder, 'indexeddb.json')));
  assertRows(file.rows);
  if (file.origin !== origin || file.platform !== 'chrome' || file.commit !== cfg.fixture_id ||
      file.checksum !== sha(JSON.stringify(file.rows))) {
    throw new Error('The Chrome backup identity or checksum differs.');
  }
  return file.rows;
}

async function checkApp(cdp, initial, rows) {
  const fixture = readJson(safe(join(artifacts, 'test_data', 'tasks.json')));
  const names = [...new Set(fixture.map(row => row.task))];
  const usingSource = rows.filter(row => typeof row[0] === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(row[0])).length;
  for (const domain of ['Log', 'Runtime', 'Network', 'Accessibility', 'Page']) await cdp.send(domain + '.enable');
  await cdp.send('Page.navigate', { url: origin + '/' });
  let observed = [];
  let labels = [];
  for (let attempt = 0; attempt < 24; attempt++) {
    await delay(750);
    await cdp.evaluate('Boolean(document.querySelector("flt-semantics-placeholder")?.click())');
    const tree = await cdp.send('Accessibility.getFullAXTree');
    labels = [...new Set(tree.nodes.map(node => node.name?.value).filter(value => typeof value === 'string' && value))];
    observed = names.filter(name => labels.some(label => label.includes(name)));
    if (observed.length && labels.some(label => label.includes('Today'))) break;
  }
  const errors = labels.filter(label => label.includes('Momentum storage') || label.includes('could not open or back up'));
  const shot = await cdp.send('Page.captureScreenshot', { format: 'png' });
  const screenshot = 'chrome-' + stamp + '.png';
  mkdirSync(safe(screenshots), { recursive: true });
  writeFileSync(safe(join(screenshots, screenshot)), Buffer.from(shot.data, 'base64'), { flag: 'wx' });
  writeJson(join(logs, 'chrome-console-' + stamp + '.json'), cdp.messages);
  const outside = [...new Set(cdp.responses.filter(url => /^https?:/.test(url) && new URL(url).origin !== origin))];
  const pass = errors.length === 0 && observed.length > 0 && outside.length === 0;
  const report = {
    result: pass ? 'PASS' : 'FAIL',
    origin, baselineSha256: initial.hash, storedKeys: rows.length, taskDateBuckets: usingSource,
    dateInUi: labels.find(label => /Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday/.test(label)),
    visibleSeedTitles: observed, storageErrors: errors, externalHttpResponses: outside,
    screenshot, accessibilityLabels: labels,
  };
  writeJson(join(reports, 'chrome-check-' + stamp + '.json'), report);
  if (!pass) throw new Error('Chrome UI verification did not confirm seeded titles. See the screenshot and report.');
  console.log('Chrome stock UI displayed: ' + observed.join('; '));
}

async function auditBuild(baseline) {
  const server = createServer(serve);
  await new Promise((resolveListen, rejectListen) => {
    server.once('error', rejectListen);
    server.listen(48207, '127.0.0.1', resolveListen);
  });
  try {
    const [index, app, bootPage, wrongSession, missing] = await Promise.all([
      fetch(origin + '/'), fetch(origin + '/main.dart.js'), fetch(boot),
      fetch(origin + bootPath + '?session=invalid'), fetch(origin + '/no-qa-file'),
    ]);
    if (index.status !== 200 || !(await index.text()).includes('flutter_bootstrap.js') ||
        !index.headers.get('content-security-policy')?.includes("connect-src 'self'") ||
        bootPage.status !== 200 ||
        !(await bootPage.text()).includes('name="momentum-qa-session" content="' + bootSession + '"') ||
        wrongSession.status !== 404 || missing.status !== 404 || app.status !== 200 ||
        sha(Buffer.from(await app.arrayBuffer())) !== sha(readFileSync(join(site, 'main.dart.js')))) {
      throw new Error('The local web build or isolation headers differ.');
    }
    const report = {
      result: 'PASS', origin, verifiedBaselineSha256: baseline.hash, hiveKeys: baseline.rows.length,
      taskDateBuckets: baseline.rows.filter(row => /^\d{4}-\d{2}-\d{2}$/.test(row[0])).length,
      javascriptServedUnmodified: true, loopbackOnly: true, externalContentPolicy: "connect-src 'self'",
      bootPageSessionVerified: true, browserStartupVerified: false,
    };
    writeJson(join(reports, 'chrome-audit-' + stamp + '.json'), report);
    console.log(JSON.stringify(report, null, 2));
  } finally {
    server.close();
    server.closeAllConnections();
  }
}

async function main() {
  if (process.platform !== 'win32' || !['run', 'watch', 'check', 'audit', 'backup', 'reset', 'restore'].includes(mode) ||
      !chrome || basename(chrome).toLowerCase() !== 'chrome.exe' || !existsSync(chrome) ||
      typeof WebSocket !== 'function' || typeof crc32 !== 'function') {
    throw new Error('Use the Chrome QA launcher with Google Chrome and Node.js 22.15 or newer.');
  }
  const baseline = loadBaseline();
  if (mode !== 'watch' && !existsSync(safe(join(site, 'main.dart.js')))) throw new Error('Build the isolated Flutter web app first.');
  if (mode === 'audit' || mode === 'check') mkdirSync(safe(reports), { recursive: true });
  if (mode === 'audit') { await auditBuild(baseline); return; }
  mkdirSync(safe(logs), { recursive: true });
  const owner = profileOwner();
  const server = createServer(serve);
  await new Promise((resolveListen, rejectListen) => {
    server.once('error', rejectListen);
    server.listen(48207, '127.0.0.1', resolveListen);
  });
  const browserLog = openSync(safe(join(logs, 'chrome-browser-' + stamp + '.log')), 'wx');
  let child;
  let cdp;
  let source;
  let close = Promise.resolve();
  try {
    if (mode === 'watch') {
      source = observeSource();
      const output = 'chrome-watch-a';
      if (!await buildWeb(output, { rebuild: force === 'rebuild' })) throw new Error('The first Chrome watch build failed.');
      site = safe(join(workspace, output));
    }
    const visible = mode === 'run' || mode === 'watch';
    const args = [
      '--user-data-dir=' + profile, '--remote-debugging-port=0', '--remote-debugging-address=127.0.0.1',
      '--no-first-run', '--no-default-browser-check', '--disable-background-networking', '--disable-background-mode',
      '--disable-sync', '--disable-component-update', '--disable-extensions', '--force-renderer-accessibility',
      '--proxy-server=http://127.0.0.1:9', '--proxy-bypass-list=127.0.0.1',
      '--enable-logging=stderr', '--window-size=1280,950',
      ...(visible ? ['--app=' + boot] : ['--headless', boot]),
    ];
    const launched = Date.now();
    child = spawn(chrome, args, { windowsHide: !visible, stdio: ['ignore', browserLog, browserLog] });
    close = new Promise(resolveClose => { child.once('close', resolveClose); child.once('error', resolveClose); });
    cdp = await waitForTab(launched, child);
    await waitForBootPage(cdp);
    const database = (operation, entries = []) => cdp.evaluate(
      '(' + databaseOperation.toString() + ')(...' +
      JSON.stringify([operation, qaMarker, owner.id, boot, bootSession, entries]) + ')',
    );
    if (mode === 'backup') {
      console.log('Saved ' + saveBackup(await database('inspect')));
    } else if (mode === 'reset' || mode === 'restore') {
      const snapshot = mode === 'reset' ? baseline.rows : readBackup(option);
      const previous = saveBackup(await database('inspect'));
      await database('replace', snapshot);
      const actual = new Map((await database('inspect')).map(row => [row[0], JSON.stringify(row)]));
      if (actual.size !== snapshot.length || snapshot.some(row => actual.get(row[0]) !== JSON.stringify(row))) {
        throw new Error('Chrome post-restore verification failed. Previous QA data is in ' + previous);
      }
      console.log('Verified the replaced Chrome database. The previous database is in ' + previous);
    } else {
      const seeded = await database('initialize', baseline.rows);
      const stored = await database('inspect');
      if (seeded.seeded) {
        const actual = new Map(stored.map(row => [row[0], JSON.stringify(row)]));
        if (actual.size !== baseline.rows.length || baseline.rows.some(row => actual.get(row[0]) !== JSON.stringify(row))) {
          throw new Error('Chrome IndexedDB does not match the checked Hive baseline.');
        }
      }
      console.log((seeded.seeded ? 'Imported' : 'Preserved') + ' ' + seeded.keys + ' Hive keys in the QA profile.');
      if (mode === 'check') await checkApp(cdp, baseline, stored);
      else {
        await cdp.send('Page.navigate', { url: origin + '/' });
        console.log('Momentum Chrome QA is open at ' + origin + '. Close the QA window to end the session.');
        if (source) {
          console.log('Watching the local Flutter code, assets, and dependency files for changes.');
          await followSource(cdp, child, source.changed);
        } else await close;
      }
    }
  } finally {
    source?.close();
    if (child?.pid && child.exitCode === null) {
      if (cdp) {
        try { await Promise.race([cdp.send('Browser.close'), delay(2000)]); } catch { /* Browser can close before replying. */ }
      }
      if (child.exitCode === null) await Promise.race([close, delay(2500)]);
      if (child.exitCode === null) child.kill();
    }
    cdp?.socket.close();
    closeSync(browserLog);
    server.close();
    server.closeAllConnections();
  }
}

main().catch(error => { console.error(error.message); process.exitCode = 1; });
