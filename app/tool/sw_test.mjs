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
