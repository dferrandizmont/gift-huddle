// Pruebas de la lógica pura del service worker (web/sw.js) y del generador del
// manifiesto (tool/sw_manifest.mjs). Sin navegador:
//
//   cd app && node --test tool/sw_test.mjs
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { cpSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';

import {
  buildManifest,
  coreFile,
  servedPath,
  shellFile,
} from './sw_manifest.mjs';

const app = join(dirname(fileURLToPath(import.meta.url)), '..');
const sw = createRequire(import.meta.url)(join(app, 'web', 'sw.js'));
const sha = (text) => createHash('sha256').update(text).digest('hex');
const ORIGIN = 'https://web.gifthuddle.app';

function manifest(files, buildId = 'B1') {
  return { buildId, files };
}
const entry = (path, extra = {}) => ({
  path,
  size: 10,
  sha256: sha(path),
  ...(path === '/' ? { core: true } : {}),
  ...extra,
});

test('the security headers match web/_headers', () => {
  const headers = readFileSync(join(app, 'web', '_headers'), 'utf8');
  const global = headers.split(/\r?\n\r?\n/)[0];
  for (const [name, value] of Object.entries(sw.SECURITY_HEADERS)) {
    const line = global
      .split(/\r?\n/)
      .map((l) => l.trim())
      .find((l) => l.toLowerCase().startsWith(`${name}:`));
    assert.ok(line, `missing ${name} in _headers`);
    assert.equal(line.slice(name.length + 1).trim(), value, name);
  }
});

test('_headers revalidates sw.js and sw-manifest.json', () => {
  const headers = readFileSync(join(app, 'web', '_headers'), 'utf8');
  assert.match(headers, /\/sw\.js\r?\n\s+Cache-Control: no-cache/);
  assert.match(headers, /\/sw-manifest\.json\r?\n\s+Cache-Control: no-cache/);
});

test('routes: only same-origin GET, network-only files and other origins untouched', () => {
  const route = (url, extra = {}) =>
    sw.routeFor({ url, method: 'GET', mode: 'cors', origin: ORIGIN, ...extra });
  assert.equal(route(`${ORIGIN}/w`, { mode: 'navigate' }), 'navigate');
  assert.equal(route(`${ORIGIN}/regalo/x`, { mode: 'navigate' }), 'navigate');
  assert.equal(route(`${ORIGIN}/main.dart.wasm`), 'shell');
  assert.equal(route(`${ORIGIN}/fallback-fonts/notosans/v1/a.woff2`), 'font');
  for (const path of ['/sw.js', '/sw-manifest.json', '/build.json', '/version.json']) {
    assert.equal(route(`${ORIGIN}${path}`), 'ignore', path);
    assert.equal(route(`${ORIGIN}${path}`, { mode: 'navigate' }), 'ignore', path);
  }
  assert.equal(route('https://sync.gifthuddle.app/v2/lists/x'), 'ignore');
  assert.equal(route('https://sync-gh.mainshai.com/v2/lists/x'), 'ignore');
  assert.equal(route('wss://sync.gifthuddle.app/v2/socket'), 'ignore');
  assert.equal(route(`${ORIGIN}/main.dart.js`, { method: 'HEAD' }), 'ignore');
  assert.equal(route(`${ORIGIN}/main.dart.js`, { method: 'POST' }), 'ignore');
  assert.equal(route(`${ORIGIN}/main.dart.js?v=2`), 'ignore');
  assert.equal(route(`${ORIGIN}/__gh/complete`), 'ignore');
});

test('manifest validation', () => {
  const good = manifest([entry('/'), entry('/main.dart.wasm')]);
  assert.equal(sw.manifestError(good, 'B1'), null);
  assert.equal(sw.manifestError(good, 'B2'), 'buildId mismatch');
  assert.equal(sw.manifestError(manifest([entry('/main.dart.wasm')]), 'B1'), 'no index');
  assert.equal(sw.manifestError(manifest([entry('/'), entry('/')]), 'B1'), 'duplicate path');
  assert.equal(sw.manifestError(manifest([entry('/'), entry('/sw.js')]), 'B1'), 'reserved path');
  assert.equal(sw.manifestError(manifest([entry('/'), entry('/build.json')]), 'B1'), 'reserved path');
  assert.equal(sw.manifestError(manifest([entry('/'), entry('/__gh/x')]), 'B1'), 'reserved path');
  assert.equal(sw.manifestError(manifest([entry('/'), entry('/../x')]), 'B1'), 'bad path');
  assert.equal(sw.manifestError(manifest([entry('/'), entry('//evil.example/x')]), 'B1'), 'bad path');
  assert.equal(sw.manifestError(manifest([entry('/'), entry('https://x/y')]), 'B1'), 'bad path');
  assert.equal(
    sw.manifestError(manifest([entry('/'), entry('/a.js', { sha256: 'zz' })]), 'B1'),
    'bad sha256',
  );
  assert.equal(sw.manifestError(manifest([entry('/', { core: false })]), 'B1'), 'index must be core');
  assert.equal(sw.manifestError(manifest([entry('/'), entry('/a.js', { core: 'y' })]), 'B1'), 'bad core');
  assert.equal(sw.manifestError(null, 'B1'), 'not an object');
});

test('storage: keeps 50 MB free for the vault', () => {
  const mb = 1024 * 1024;
  assert.equal(sw.hasRoomFor({ quota: 200 * mb, usage: 50 * mb }, 90 * mb), true);
  assert.equal(sw.hasRoomFor({ quota: 200 * mb, usage: 50 * mb }, 110 * mb), false);
  assert.equal(sw.hasRoomFor(null, 999 * mb), true);
  assert.equal(sw.hasRoomFor({ quota: 0 }, 999 * mb), true);
});

test('only real files are cached: no HTML except index, no redirects', () => {
  const res = (type, init = {}) =>
    new Response('x', { status: 200, headers: { 'content-type': type }, ...init });
  assert.equal(sw.acceptableResponse('/', res('text/html; charset=utf-8')), true);
  assert.equal(sw.acceptableResponse('/main.dart.wasm', res('application/wasm')), true);
  assert.equal(sw.acceptableResponse('/main.dart.wasm', res('text/html')), false);
  assert.equal(sw.acceptableResponse('/', res('application/json')), false);
  assert.equal(
    sw.acceptableResponse('/a.js', new Response('x', { status: 404, headers: { 'content-type': 'text/javascript' } })),
    false,
  );
});

test('headers are repaired: COOP/COEP/CORP/CSP and application/wasm', () => {
  const bare = new Headers({ 'content-type': 'application/octet-stream' });
  assert.equal(sw.needsRepair('/main.dart.wasm', bare), true);
  const fixed = sw.repairHeaders('/main.dart.wasm', bare);
  assert.equal(fixed.get('content-type'), 'application/wasm');
  assert.equal(fixed.get('cross-origin-embedder-policy'), 'require-corp');
  assert.equal(fixed.get('cross-origin-opener-policy'), 'same-origin');
  assert.equal(sw.needsRepair('/main.dart.wasm', fixed), false);
  const index = sw.repairHeaders('/', new Headers());
  assert.match(index.get('content-type'), /^text\/html/);
  assert.match(index.get('content-security-policy'), /default-src 'none'/);
  // What the server sent is kept.
  const kept = sw.repairHeaders('/a.js', new Headers({ 'content-type': 'text/javascript', 'x-a': '1' }));
  assert.equal(kept.get('x-a'), '1');
  assert.equal(kept.get('content-type'), 'text/javascript');
});

test('font cache: woff2 200 only, capped by bytes and entries, oldest first', () => {
  const font = new Response('x', { status: 200, headers: { 'content-type': 'font/woff2' } });
  assert.equal(sw.fontCacheable(font, 100), true);
  assert.equal(sw.fontCacheable(font, sw.FONT_CACHE_MAX_BYTES + 1), false);
  const html = new Response('x', { status: 200, headers: { 'content-type': 'text/html' } });
  assert.equal(sw.fontCacheable(html, 100), false);

  const mb = 1024 * 1024;
  const entries = [
    { key: 'a', size: 3 * mb },
    { key: 'b', size: 3 * mb },
    { key: 'c', size: 1 * mb },
  ];
  assert.deepEqual(sw.fontsToEvict(entries, 1 * mb), []);
  assert.deepEqual(sw.fontsToEvict(entries, 2 * mb), ['a']);
  assert.deepEqual(sw.fontsToEvict(entries, 7 * mb), ['a', 'b']);
  assert.deepEqual(sw.fontsToEvict(entries, 7.5 * mb), ['a', 'b', 'c']);
  const many = Array.from({ length: sw.FONT_CACHE_MAX_ENTRIES }, (_, i) => ({ key: i, size: 1 }));
  assert.deepEqual(sw.fontsToEvict(many, 1), [0]);
});

test('activation drops other versions, shell and fonts, nothing else', () => {
  assert.deepEqual(
    sw.staleCaches(
      ['gh-web-A', 'gh-web-B', 'gh-fonts-A', 'gh-fonts-B', 'gh-fonts-v1', 'other'],
      'B',
    ),
    ['gh-web-A', 'gh-fonts-A', 'gh-fonts-v1'],
  );
  assert.equal(sw.FONT_CACHE, `${sw.FONT_PREFIX}${sw.BUILD_ID}`);
});

test('a cached copy is only reused if its bytes match the manifest', async () => {
  const body = 'wasm bytes';
  const file = { path: '/main.dart.wasm', size: body.length, sha256: sha(body) };
  const stored = (text, hash = file.sha256) =>
    new Response(text, {
      status: 200,
      headers: { 'content-type': 'application/wasm', 'x-gh-sha256': hash },
    });
  const ok = await sw.verified(stored(body), file);
  assert.ok(ok);
  assert.equal(await ok.text(), body);
  assert.equal(ok.headers.get('cross-origin-embedder-policy'), 'require-corp');
  // The stored hash header claims a match, but the bytes were tampered with.
  assert.equal(await sw.verified(stored('wasm BYTES'), file), null);
  assert.equal(await sw.verified(stored('short'), file), null);
  assert.equal(await sw.verified(undefined, file), null);
});

test('sha256Hex', async () => {
  assert.equal(await sw.sha256Hex(new TextEncoder().encode('abc')), sha('abc'));
});

test('generator: what goes into the precache', () => {
  for (const rel of [
    'index.html',
    'flutter_bootstrap.js',
    'flutter.js',
    'main.dart.wasm',
    'main.dart.mjs',
    'main.dart.js',
    'manifest.json',
    'favicon.png',
    'icons/Icon-192.png',
    'assets/FontManifest.json',
    'assets/assets/fonts/inter/Inter-Regular.ttf',
    'canvaskit/skwasm.wasm',
    'canvaskit/chromium/canvaskit.wasm',
  ]) {
    assert.equal(shellFile(rel), true, rel);
  }
  for (const rel of [
    'fallback-fonts/notosans/v1/a.woff2',
    'build.json',
    'version.json',
    'sw.js',
    'sw-manifest.json',
    '_headers',
    'flutter_service_worker.js',
    'flutter.js.map',
    'canvaskit/skwasm.js.symbols',
  ]) {
    assert.equal(shellFile(rel), false, rel);
  }
  assert.equal(servedPath('index.html'), '/');
  assert.equal(servedPath('canvaskit/skwasm.wasm'), '/canvaskit/skwasm.wasm');
});

test('only the core and what this browser used are required', () => {
  const m = manifest([
    entry('/'),
    entry('/flutter_bootstrap.js', { core: true }),
    entry('/main.dart.wasm', { size: 100 }),
    entry('/main.dart.js', { size: 200 }),
    entry('/canvaskit/skwasm.wasm', { size: 50 }),
    entry('/canvaskit/canvaskit.wasm', { size: 300 }),
  ]);
  assert.equal(sw.requiredFiles(m, []), null, 'no list: nothing promised offline');
  assert.equal(sw.requiredFiles(m, ['/', '/flutter_bootstrap.js']), null, 'no engine yet');
  const chrome = sw.requiredFiles(m, ['/main.dart.wasm', '/canvaskit/skwasm.wasm', '/other.js']);
  assert.deepEqual(
    chrome.map((f) => f.path),
    ['/', '/flutter_bootstrap.js', '/main.dart.wasm', '/canvaskit/skwasm.wasm'],
  );
  assert.equal(sw.bytesOf(chrome), 170);
});

test('the used list from the page is cleaned against the manifest', () => {
  const m = manifest([entry('/'), entry('/main.dart.wasm'), entry('/canvaskit/skwasm.wasm')]);
  assert.deepEqual(
    sw.usedPaths(
      ['/main.dart.wasm', '/main.dart.wasm', '/sw.js', 'https://evil/x', 42, null, '/canvaskit/skwasm.wasm'],
      m,
    ),
    ['/main.dart.wasm', '/canvaskit/skwasm.wasm'],
  );
  assert.deepEqual(sw.usedPaths('nope', m), []);
  const many = manifest(
    [entry('/')].concat(Array.from({ length: 400 }, (_, i) => entry(`/f${i}.js`))),
  );
  assert.equal(sw.usedPaths(many.files.map((f) => f.path), many).length, sw.USED_MAX);
});

test('generator: the core is what any browser needs to start', () => {
  for (const path of [
    '/',
    '/flutter_bootstrap.js',
    '/flutter.js',
    '/manifest.json',
    '/favicon.png',
    '/icons/Icon-192.png',
    '/assets/AssetManifest.bin',
    '/assets/FontManifest.json',
    '/assets/assets/fonts/inter/Inter-Regular.ttf',
    '/assets/fonts/MaterialIcons-Regular.otf',
  ]) {
    assert.equal(coreFile(path), true, path);
  }
  for (const path of [
    '/main.dart.wasm',
    '/main.dart.mjs',
    '/main.dart.js',
    '/canvaskit/skwasm.wasm',
    '/canvaskit/chromium/canvaskit.wasm',
    '/assets/NOTICES',
    '/assets/assets/fonts/inter/LICENSE.txt',
    '/assets/web/fallback-fonts/OFL-Noto-CJK.txt',
  ]) {
    assert.equal(coreFile(path), false, path);
  }
  const built = buildManifest('B', [
    { rel: 'index.html', size: 1, sha256: sha('i') },
    { rel: 'main.dart.wasm', size: 5, sha256: sha('w') },
  ]);
  assert.equal(built.coreBytes, 1);
  assert.equal(built.totalBytes, 6);
  assert.equal(built.files.find((f) => f.path === '/').core, true);
  assert.equal(built.files.find((f) => f.path === '/main.dart.wasm').core, false);
  assert.equal(sw.manifestError(built, 'B'), null);
});

test('generator end to end: manifest, stamped sw.js, kill switch', () => {
  const dir = mkdtempSync(join(tmpdir(), 'gh-sw-'));
  try {
    const out = join(dir, 'web');
    mkdirSync(join(out, 'canvaskit'), { recursive: true });
    mkdirSync(join(out, 'fallback-fonts'), { recursive: true });
    cpSync(join(app, 'web', 'sw.js'), join(out, 'sw.js'));
    cpSync(join(app, 'web', 'flutter_bootstrap.js'), join(out, 'flutter_bootstrap.js'));
    writeFileSync(join(out, 'index.html'), '<!DOCTYPE html>');
    writeFileSync(join(out, 'canvaskit', 'skwasm.wasm'), 'wasm');
    writeFileSync(join(out, 'fallback-fonts', 'a.woff2'), 'font');
    writeFileSync(join(out, 'build.json'), '{"id": "X"}');
    const tool = join(app, 'tool', 'sw_manifest.mjs');
    execFileSync(process.execPath, [tool, out, 'X+1'], { stdio: 'pipe' });

    const written = JSON.parse(readFileSync(join(out, 'sw-manifest.json'), 'utf8'));
    assert.equal(written.buildId, 'X+1');
    assert.deepEqual(
      written.files.map((f) => f.path),
      ['/', '/canvaskit/skwasm.wasm', '/flutter_bootstrap.js'],
    );
    assert.equal(written.files[0].sha256, sha('<!DOCTYPE html>'));
    assert.equal(sw.manifestError(written, 'X+1'), null);
    const stamped = readFileSync(join(out, 'sw.js'), 'utf8');
    assert.ok(stamped.includes(`const BUILD_ID = "X+1";`));

    cpSync(join(app, 'web', 'sw.js'), join(out, 'sw.js'));
    execFileSync(process.execPath, [tool, out, 'X+2', '--kill'], { stdio: 'pipe' });
    const kill = JSON.parse(readFileSync(join(out, 'sw-manifest.json'), 'utf8'));
    assert.equal(kill.kill, true);
    assert.ok(
      readFileSync(join(out, 'flutter_bootstrap.js'), 'utf8').includes('const ghServiceWorker = false;'),
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the unstamped sw.js retires itself instead of installing', () => {
  assert.equal(sw.BUILD_ID, '__GH_BUILD_ID__');
  const source = readFileSync(join(app, 'web', 'sw.js'), 'utf8');
  assert.match(
    source,
    /if \(BUILD_ID\.startsWith\('__'\)\) \{[^}]*await retire\(\);[^}]*throw new Error\('unstamped service worker'\);/,
  );
});

test('only same-origin pages can send messages (skipWaiting, used list)', () => {
  const source = readFileSync(join(app, 'web', 'sw.js'), 'utf8');
  assert.match(
    source,
    /if \(event\.origin !== self\.location\.origin \|\| !event\.source\) return;\s*const data = event\.data;[\s\S]*data\.type === 'GH_SKIP_WAITING'[\s\S]*data\.type === 'GH_USED'/,
  );
});

// --- F2: the version is only promised offline with its program and boot set ---

/** A cache with the few methods the service worker uses. */
function fakeCache(entries = {}) {
  const store = new Map(Object.entries(entries));
  return {
    async match(key) {
      return store.get(key) || null;
    },
    async put(key, response) {
      store.set(key, response);
    },
    async delete(key) {
      return store.delete(key);
    },
  };
}

const jsonEntry = (value) =>
  new Response(JSON.stringify(value), { headers: { 'content-type': 'application/json' } });

test('a used list without the app program is not enough to promise offline', () => {
  const m = manifest([
    entry('/'),
    entry('/flutter_bootstrap.js', { core: true }),
    entry('/main.dart.wasm', { size: 100 }),
    entry('/canvaskit/skwasm.wasm', { size: 50 }),
  ]);
  // An engine file arrived late; the program did not.
  assert.equal(
    sw.requiredFiles(m, ['/canvaskit/skwasm.wasm'], ['/main.dart.wasm']),
    null,
    'no program: nothing promised offline',
  );
  assert.deepEqual(
    sw
      .requiredFiles(m, ['/main.dart.wasm', '/canvaskit/skwasm.wasm'], ['/main.dart.wasm'])
      .map((f) => f.path),
    ['/', '/flutter_bootstrap.js', '/main.dart.wasm', '/canvaskit/skwasm.wasm'],
  );
});

test('the boot report from the page names the program and is cleaned', () => {
  const m = manifest([entry('/'), entry('/main.dart.wasm'), entry('/canvaskit/skwasm.wasm')]);
  assert.deepEqual(
    sw.bootReport(
      {
        program: ['/main.dart.wasm'],
        paths: ['/main.dart.wasm', '/nope', '/canvaskit/skwasm.wasm', '/canvaskit/skwasm.wasm'],
      },
      m,
    ),
    { program: ['/main.dart.wasm'], paths: ['/main.dart.wasm', '/canvaskit/skwasm.wasm'] },
  );
  assert.equal(sw.bootReport({ program: [], paths: ['/main.dart.wasm'] }, m), null, 'no program');
  assert.equal(sw.bootReport({ program: ['/other.wasm'], paths: [] }, m), null, 'unknown program');
  assert.equal(sw.bootReport(null, m), null);
  assert.equal(sw.bootReport({ paths: ['/main.dart.wasm'] }, m), null);

  const boot = sw.bootReport(
    { program: ['/main.dart.wasm'], paths: ['/canvaskit/skwasm.wasm', '/nope'] },
    m,
  );
  assert.deepEqual(
    sw.bootRequirements(m, boot).map((f) => f.path),
    ['/', '/main.dart.wasm', '/canvaskit/skwasm.wasm'],
  );
  assert.equal(sw.bootRequirements(m, null), null, 'no boot report: nothing promised');
});

test('the marker needs the program and the boot files, each with its hash', async () => {
  const m = manifest([
    entry('/'),
    entry('/flutter_bootstrap.js', { core: true }),
    entry('/main.dart.wasm', { size: 100 }),
    entry('/canvaskit/skwasm.wasm', { size: 50 }),
  ]);
  const byPath = new Map(m.files.map((file) => [file.path, file]));
  const stored = (path, hash = byPath.get(path).sha256) =>
    new Response('x', { status: 200, headers: { 'x-gh-sha256': hash } });
  const boot = { program: ['/main.dart.wasm'], paths: ['/main.dart.wasm', '/canvaskit/skwasm.wasm'] };
  const full = {
    [sw.BOOT_KEY]: jsonEntry(boot),
    '/': stored('/'),
    '/flutter_bootstrap.js': stored('/flutter_bootstrap.js'),
    '/main.dart.wasm': stored('/main.dart.wasm'),
    '/canvaskit/skwasm.wasm': stored('/canvaskit/skwasm.wasm'),
  };

  // The engine file arrived; the program did not. Nothing is promised.
  const late = fakeCache({
    [sw.BOOT_KEY]: jsonEntry(boot),
    '/': stored('/'),
    '/flutter_bootstrap.js': stored('/flutter_bootstrap.js'),
    '/canvaskit/skwasm.wasm': stored('/canvaskit/skwasm.wasm'),
  });
  assert.equal(await sw.markIfComplete(late, m), false);
  assert.equal(await late.match(sw.COMPLETE_KEY), null);

  // Everything is there with the hash of the manifest: the marker goes last.
  const complete = fakeCache(full);
  assert.equal(await sw.markIfComplete(complete, m), true);
  assert.equal(await (await complete.match(sw.COMPLETE_KEY)).text(), sw.BUILD_ID);

  // A stored copy whose hash is not the one of the manifest does not count.
  const tampered = fakeCache({ ...full, '/main.dart.wasm': stored('/main.dart.wasm', sha('other')) });
  assert.equal(await sw.markIfComplete(tampered, m), false);
  assert.equal(await tampered.match(sw.COMPLETE_KEY), null);

  // Without a boot report nothing is promised, and an older marker is dropped.
  const inherited = fakeCache({
    '/': stored('/'),
    '/flutter_bootstrap.js': stored('/flutter_bootstrap.js'),
    '/main.dart.wasm': stored('/main.dart.wasm'),
    '/canvaskit/skwasm.wasm': stored('/canvaskit/skwasm.wasm'),
    [sw.COMPLETE_KEY]: new Response(sw.BUILD_ID),
  });
  assert.equal(await sw.markIfComplete(inherited, m), false);
  assert.equal(await inherited.match(sw.COMPLETE_KEY), null);
});

test('the page reports its boot set after the first frame and watches late resources', async () => {
  const buildConfig = {
    builds: [
      {
        compileTarget: 'dart2wasm',
        renderer: 'skwasm',
        mainWasmPath: 'main.dart.wasm',
        jsSupportRuntimePath: 'main.dart.mjs',
      },
    ],
  };
  const source = readFileSync(join(app, 'web', 'flutter_bootstrap.js'), 'utf8')
    .replace(
      '{{flutter_js}}',
      'var _flutter = { loader: { load: function (options) { globalThis.__ghLoad = options; } } };',
    )
    .replace('{{flutter_build_config}}', `_flutter.buildConfig = ${JSON.stringify(buildConfig)};`);

  const timers = [];
  const messages = [];
  const entries = [
    { name: `${ORIGIN}/main.dart.mjs` },
    { name: `${ORIGIN}/main.dart.wasm` },
    { name: `${ORIGIN}/canvaskit/skwasm.wasm` },
    { name: 'https://sync.gifthuddle.app/v2/lists/x' },
    { name: `${ORIGIN}/flutter.js?v=2` },
  ];
  let observer = null;
  const sandbox = {
    URL,
    setTimeout: (fn) => timers.push(fn),
    requestAnimationFrame: (fn) => fn(),
    performance: { getEntriesByType: () => entries, setResourceTimingBufferSize: () => {} },
    PerformanceObserver: class {
      constructor(callback) {
        observer = callback;
      }
      observe() {}
    },
    document: { readyState: 'complete', baseURI: `${ORIGIN}/` },
    location: { href: `${ORIGIN}/w`, origin: ORIGIN },
    isSecureContext: true,
    caches: { keys: async () => [] },
    navigator: {
      serviceWorker: {
        getRegistrations: async () => [],
        register: async () => ({}),
        ready: Promise.resolve({ active: { postMessage: (message) => messages.push(message) } }),
      },
    },
  };
  sandbox.window = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(source, sandbox);
  const tick = async () => {
    for (let i = 0; i < 5; i += 1) await new Promise((resolve) => setImmediate(resolve));
  };

  // The registration is deferred after `load`.
  timers.shift()();
  await tick();
  assert.ok(messages.some((m) => m.type === 'GH_USED'), 'no inventory after registering');

  // Flutter draws its first frame.
  await sandbox.__ghLoad.onEntrypointLoaded({
    initializeEngine: () => Promise.resolve({ runApp: () => Promise.resolve() }),
  });
  await tick();
  const boot = messages.find((m) => m.type === 'GH_BOOT');
  assert.ok(boot, 'no boot report after the first frame');
  assert.deepEqual(Array.from(boot.program), ['/main.dart.wasm', '/main.dart.mjs']);
  assert.ok(boot.paths.includes('/canvaskit/skwasm.wasm'));
  assert.ok(!boot.paths.some((path) => path.includes('?') || path.startsWith('/v2/')));

  // A resource that only arrives later still reaches the service worker.
  observer({ getEntries: () => [{ name: `${ORIGIN}/assets/NOTICES` }] });
  timers.shift()();
  await tick();
  const late = messages.filter((m) => m.type === 'GH_USED').pop();
  assert.ok(late.paths.includes('/assets/NOTICES'), 'a late resource was not reported');
});

// --- F2: the whole service worker with its listeners, without a browser ---

/** Cache Storage with the few methods the service worker uses. */
function cacheStorage() {
  const stores = new Map();
  return {
    stores,
    async open(name) {
      if (!stores.has(name)) stores.set(name, new Map());
      const entries = stores.get(name);
      return {
        async match(key) {
          const hit = entries.get(String(key));
          return hit
            ? new Response(hit.body.slice(0), { status: 200, headers: hit.headers })
            : undefined;
        },
        async put(key, response) {
          entries.set(String(key), {
            body: await response.arrayBuffer(),
            headers: new Headers(response.headers),
          });
        },
        async delete(key) {
          return entries.delete(String(key));
        },
      };
    },
    async keys() {
      return Array.from(stores.keys());
    },
    async delete(name) {
      return stores.delete(name);
    },
  };
}

/** What is stored at [key] of the cache [name], or `undefined`. */
function stored(storage, name, key) {
  const hit = storage.stores.get(name)?.get(key);
  return hit ? new Response(hit.body.slice(0), { status: 200, headers: hit.headers }) : undefined;
}

/** The build id written in the complete marker of `gh-web-<buildId>`, or `null`. */
async function markerOf(storage, buildId) {
  const marker = stored(storage, `gh-web-${buildId}`, sw.COMPLETE_KEY);
  return marker ? marker.text() : null;
}

/** A build of the web: the files the network serves, by path. */
function webBuild(id, extra = {}) {
  const files = {
    '/': `<!DOCTYPE html><title>${id}</title>`,
    '/flutter_bootstrap.js': 'bootstrap',
    '/flutter.js': 'loader',
    '/main.dart.wasm': `program ${id}`,
    '/main.dart.mjs': `support ${id}`,
    '/canvaskit/skwasm.js': 'skwasm js',
    '/canvaskit/skwasm.wasm': 'skwasm wasm',
    ...extra,
  };
  const core = new Set(['/', '/flutter_bootstrap.js', '/flutter.js']);
  const manifest = {
    buildId: id,
    files: Object.entries(files).map(([path, body]) => ({
      path,
      size: Buffer.byteLength(body),
      sha256: sha(body),
      core: core.has(path),
    })),
  };
  assert.equal(sw.manifestError(manifest, id), null);
  return { id, files, manifest };
}

/** The boot report of a page that loaded the whole build. */
const bootReportOf = (build) => ({
  type: 'GH_BOOT',
  program: ['/main.dart.wasm', '/main.dart.mjs'],
  paths: Object.keys(build.files),
});

const message = (data) => ({ origin: ORIGIN, source: {}, data });
const navigate = (path) => ({
  request: { url: `${ORIGIN}${path}`, method: 'GET', mode: 'navigate' },
});
const resource = (path) => ({
  request: { url: `${ORIGIN}${path}`, method: 'GET', mode: 'cors' },
});

const contentTypeOf = (path) =>
  path === '/'
    ? 'text/html; charset=utf-8'
    : path.endsWith('.wasm')
      ? 'application/wasm'
      : path.endsWith('.js') || path.endsWith('.mjs')
        ? 'text/javascript'
        : 'application/octet-stream';

/**
 * Runs web/sw.js as a service worker over [storage]. The network serves the
 * build `state.deployed`; `state.offline` cuts it. Returns `fire(type, event)`,
 * which runs the listeners of that event and resolves with what they answered
 * (`respondWith`).
 */
function worker(builds, storage, state) {
  const source = readFileSync(join(app, 'web', 'sw.js'), 'utf8').replace(
    "'__GH_BUILD_ID__'",
    JSON.stringify(state.buildId),
  );
  const listeners = {};
  class ServiceWorkerGlobalScope {}
  const self = new ServiceWorkerGlobalScope();
  Object.assign(self, {
    location: { origin: ORIGIN },
    registration: { unregister: async () => {} },
    addEventListener: (type, listener) => (listeners[type] ||= []).push(listener),
    skipWaiting: () => {},
  });
  const sandbox = {
    ServiceWorkerGlobalScope,
    self,
    caches: storage,
    navigator: {
      storage: { estimate: async () => state.estimate || { quota: 1e10, usage: 0 } },
    },
    fetch: async (request) => {
      const url = new URL(typeof request === 'string' ? request : request.url, ORIGIN);
      if (state.offline) throw new TypeError('Failed to fetch');
      const deployed = builds[state.deployed];
      if (url.pathname === '/sw-manifest.json') {
        return new Response(JSON.stringify(deployed.manifest), {
          headers: { 'content-type': 'application/json' },
        });
      }
      const body = deployed.files[url.pathname];
      if (body === undefined) {
        return new Response('missing', { status: 404, headers: { 'content-type': 'text/plain' } });
      }
      return new Response(body, { headers: { 'content-type': contentTypeOf(url.pathname) } });
    },
    crypto: globalThis.crypto,
    Response,
    Headers,
    URL,
    // The deadline of a navigation never fires: the tests only cut the network.
    setTimeout: () => 0,
    console,
  };
  vm.createContext(sandbox);
  vm.runInContext(source, sandbox);
  return async (type, event = {}) => {
    const pending = [];
    const answered = [];
    for (const listener of listeners[type] || []) {
      listener({
        ...event,
        waitUntil: (promise) => pending.push(promise),
        respondWith: (promise) => answered.push(promise),
      });
    }
    await Promise.all(pending);
    return answered;
  };
}

test('first visit: nothing is promised until the page draws its first frame', async () => {
  const builds = { B1: webBuild('B1') };
  const storage = cacheStorage();
  const state = { buildId: 'B1', deployed: 'B1' };
  const fire = worker(builds, storage, state);

  await fire('install');
  await fire('activate');
  // An engine file arrived; the page has not drawn its first frame yet.
  await fire('message', message({ type: 'GH_USED', paths: ['/canvaskit/skwasm.wasm'] }));
  assert.equal(await markerOf(storage, 'B1'), null, 'promised before the first frame');
  state.offline = true;
  await assert.rejects((await fire('fetch', navigate('/w')))[0], 'opened without the program');

  // Flutter drew its first frame: now the version is complete.
  state.offline = false;
  await fire('message', message(bootReportOf(builds.B1)));
  assert.equal(await markerOf(storage, 'B1'), 'B1');
  assert.ok(stored(storage, 'gh-web-B1', '/main.dart.wasm'), 'the program is not stored');
  assert.ok(stored(storage, 'gh-web-B1', '/canvaskit/skwasm.wasm'), 'the engine is not stored');

  // Without network the shell and the program come from the cache.
  state.offline = true;
  const page = await (await fire('fetch', navigate('/w')))[0];
  assert.equal(await page.text(), builds.B1.files['/']);
  const program = await (await fire('fetch', resource('/main.dart.wasm')))[0];
  assert.equal(await program.text(), builds.B1.files['/main.dart.wasm']);
  assert.equal(program.headers.get('cross-origin-embedder-policy'), 'require-corp');
});

test('an engine file without the program never promises offline', async () => {
  const builds = { B1: webBuild('B1') };
  const storage = cacheStorage();
  const state = { buildId: 'B1', deployed: 'B1' };
  const fire = worker(builds, storage, state);

  await fire('install');
  await fire('activate');
  const engine = ['/canvaskit/skwasm.wasm', '/canvaskit/skwasm.js'];
  await fire('message', message({ type: 'GH_USED', paths: engine }));
  await fire('message', message({ type: 'GH_BOOT', program: [], paths: engine }));
  assert.equal(await markerOf(storage, 'B1'), null);
  assert.equal(stored(storage, 'gh-web-B1', sw.BOOT_KEY), undefined, 'kept a useless report');

  state.offline = true;
  await assert.rejects((await fire('fetch', navigate('/w')))[0]);
  await assert.rejects((await fire('fetch', resource('/main.dart.wasm')))[0]);
});

test('no room for the boot set: nothing is promised', async () => {
  const mb = 1024 * 1024;
  const builds = { B1: webBuild('B1', { '/main.dart.wasm': 'x'.repeat(11 * mb) }) };
  const storage = cacheStorage();
  const state = {
    buildId: 'B1',
    deployed: 'B1',
    estimate: { quota: 200 * mb, usage: 140 * mb },
  };
  const fire = worker(builds, storage, state);

  await fire('install');
  await fire('activate');
  await fire('message', message(bootReportOf(builds.B1)));
  assert.equal(await markerOf(storage, 'B1'), null);
  assert.equal(stored(storage, 'gh-web-B1', '/main.dart.wasm'), undefined);
  assert.ok(stored(storage, 'gh-web-B1', '/'), 'the core is gone');
});

test('an update over a version without boot reports is complete when it installs', async () => {
  const builds = { B1: webBuild('B1'), B2: webBuild('B2') };
  const storage = cacheStorage();
  const one = worker(builds, storage, { buildId: 'B1', deployed: 'B1' });
  await one('install');
  await one('activate');
  await one('message', message(bootReportOf(builds.B1)));
  // What the web published before the reports left behind.
  storage.stores.get('gh-web-B1').delete(sw.BOOT_KEY);

  const state = { buildId: 'B2', deployed: 'B2' };
  const two = worker(builds, storage, state);
  await two('install');
  assert.equal(await markerOf(storage, 'B2'), 'B2', 'the update would never be ready');
  await two('activate');
  assert.equal(storage.stores.has('gh-web-B1'), false, 'versions must not mix');
  state.offline = true;
  const page = await (await two('fetch', navigate('/w')))[0];
  assert.equal(await page.text(), builds.B2.files['/']);
});

test('a used list without the program gives no report', () => {
  assert.equal(sw.bootFromUsed(['/canvaskit/skwasm.wasm']), null);
  assert.deepEqual(sw.bootFromUsed(['/main.dart.wasm', '/x']).program, ['/main.dart.wasm']);
});

test('an update that inherits the report of the previous version is complete when it installs', async () => {
  const builds = { B1: webBuild('B1'), B2: webBuild('B2') };
  const storage = cacheStorage();

  const one = worker(builds, storage, { buildId: 'B1', deployed: 'B1' });
  await one('install');
  await one('activate');
  await one('message', message(bootReportOf(builds.B1)));
  assert.equal(await markerOf(storage, 'B1'), 'B1');

  const state = { buildId: 'B2', deployed: 'B2' };
  const two = worker(builds, storage, state);
  await two('install');
  assert.equal(await markerOf(storage, 'B2'), 'B2', 'the new version waits for its own page');
  await two('activate');
  assert.equal(storage.stores.has('gh-web-B1'), false, 'the previous cache was not dropped');

  state.offline = true;
  const page = await (await two('fetch', navigate('/w')))[0];
  assert.equal(await page.text(), builds.B2.files['/']);
  const program = await (await two('fetch', resource('/main.dart.wasm')))[0];
  assert.equal(await program.text(), builds.B2.files['/main.dart.wasm']);
});
