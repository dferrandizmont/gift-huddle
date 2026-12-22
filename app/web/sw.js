/*
 * Gift Huddle: service worker propio de web.gifthuddle.app (ADR 0014, opción C).
 *
 * Para qué: que un navegador que ya abrió la web pueda volver a abrirla aunque
 * no llegue a web.gifthuddle.app (bloqueos de IPs durante el fútbol). Guarda la
 * carcasa de la versión instalada en Cache Storage y la sirve si la red no
 * contesta. Nada más:
 *
 * - Solo GET del mismo origen. La API (sync.gifthuddle.app, sync-gh.mainshai.com,
 *   WebSocket) y cualquier otro origen no pasan por aquí.
 * - build.json, version.json, sw.js y sw-manifest.json van siempre por red.
 * - Una caché por compilación, `gh-web-<buildId>`, con la lista y las huellas
 *   SHA-256 de `sw-manifest.json` (lo escribe tool/sw_manifest.mjs al compilar).
 *   Si algo no cuadra, la instalación falla y sigue la versión anterior.
 * - Solo lo que usa este navegador: el núcleo (`core` en el manifiesto) siempre;
 *   del motor, las rutas que la página dice haber cargado (mensaje GH_USED) o
 *   que pide estando controlada. La lista (`/__gh/used`) pasa a la versión
 *   siguiente. La marca de completa (`/__gh/complete`) significa «núcleo y
 *   usadas guardados»; sin lista no hay marca y no se promete nada sin red.
 * - Sin skipWaiting() automático: lo pide la página (mensaje GH_SKIP_WAITING)
 *   cuando el aviso de versión nueva decide recargar.
 * - Retirada de emergencia: `"kill": true` en sw-manifest.json borra las cachés
 *   `gh-*` y da de baja el service worker. Nunca toca IndexedDB.
 *
 * JS plano, sin dependencias. Las funciones puras se exportan para las pruebas
 * de Node (tool/sw_test.mjs); los oyentes solo se instalan dentro de un
 * service worker.
 */
'use strict';

// tool/sw_manifest.mjs lo sustituye por el id de build.json. Sin sustituir, la
// instalación falla (compilaciones hechas sin tool/build_web.sh).
const BUILD_ID = '__GH_BUILD_ID__';

const CACHE_PREFIX = 'gh-web-';
const FONT_PREFIX = 'gh-fonts-';
// Por versión: las fuentes (sin huella en el manifiesto) no sobreviven a un
// despliegue nuevo.
const FONT_CACHE = FONT_PREFIX + BUILD_ID;
const COMPLETE_KEY = '/__gh/complete';
const MANIFEST_KEY = '/__gh/manifest';
const USED_KEY = '/__gh/used';
const USED_MAX = 300;
const NAV_TIMEOUT_MS = 4000;
const MIN_FREE_BYTES = 50 * 1024 * 1024;
const FONT_CACHE_MAX_BYTES = 8 * 1024 * 1024;
const FONT_CACHE_MAX_ENTRIES = 200;
const DOWNLOAD_CONCURRENCY = 4;
const HASH_HEADER = 'x-gh-sha256';
const SIZE_HEADER = 'x-gh-size';

/** Siempre por red, nunca en caché. */
const NETWORK_ONLY = new Set([
  '/sw.js',
  '/sw-manifest.json',
  '/build.json',
  '/version.json',
]);

/**
 * Las cabeceras de seguridad de app/web/_headers (tool/sw_test.mjs comprueba
 * que coinciden). Sin COOP/COEP la página deja de estar crossOriginIsolated y
 * skwasm no arranca: si una respuesta guardada las pierde, se rehace con estas.
 */
const SECURITY_HEADERS = {
  'content-security-policy':
    "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self'; connect-src 'self' https://sync.gifthuddle.app wss://sync.gifthuddle.app https://sync-gh.mainshai.com wss://sync-gh.mainshai.com; worker-src 'self' blob:; manifest-src 'self'; base-uri 'self'; form-action 'none'; frame-ancestors 'none'; object-src 'none'",
  'cross-origin-opener-policy': 'same-origin',
  'cross-origin-embedder-policy': 'require-corp',
  'cross-origin-resource-policy': 'same-origin',
  'x-content-type-options': 'nosniff',
};

const CONTENT_TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript',
  '.mjs': 'text/javascript',
  '.wasm': 'application/wasm',
  '.json': 'application/json',
  '.png': 'image/png',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
  '.woff2': 'font/woff2',
  '.txt': 'text/plain; charset=utf-8',
};

function cacheNameFor(buildId) {
  return CACHE_PREFIX + buildId;
}

function extensionOf(path) {
  const slash = path.lastIndexOf('/');
  const dot = path.lastIndexOf('.');
  return dot > slash ? path.slice(dot).toLowerCase() : '';
}

/** El content-type que debería tener [path]; `/` es index.html. */
function contentTypeFor(path) {
  if (path === '/') return CONTENT_TYPES['.html'];
  return CONTENT_TYPES[extensionOf(path)] || 'application/octet-stream';
}

function mediaType(contentType) {
  return (contentType || '').split(';')[0].trim().toLowerCase();
}

/**
 * `null` si el manifiesto es válido para [buildId]; si no, por qué.
 * Rutas absolutas del propio origen, sin `..`, sin repetir y nunca de las que
 * van siempre por red.
 */
function manifestError(manifest, buildId) {
  if (!manifest || typeof manifest !== 'object') return 'not an object';
  if (manifest.buildId !== buildId) return 'buildId mismatch';
  if (!Array.isArray(manifest.files) || manifest.files.length === 0) {
    return 'no files';
  }
  const seen = new Set();
  let hasIndex = false;
  for (const file of manifest.files) {
    if (!file || typeof file !== 'object') return 'bad entry';
    const { path, sha256, size } = file;
    if (typeof path !== 'string' || !path.startsWith('/') || path.startsWith('//')) {
      return 'bad path';
    }
    if (path.includes('..') || path.includes('?') || path.includes('#')) {
      return 'bad path';
    }
    if (NETWORK_ONLY.has(path) || path.startsWith('/__gh/')) return 'reserved path';
    if (seen.has(path)) return 'duplicate path';
    seen.add(path);
    if (typeof sha256 !== 'string' || !/^[0-9a-f]{64}$/.test(sha256)) {
      return 'bad sha256';
    }
    if (!Number.isInteger(size) || size < 0) return 'bad size';
    if (file.core !== undefined && typeof file.core !== 'boolean') return 'bad core';
    if (path === '/') {
      if (!file.core) return 'index must be core';
      hasIndex = true;
    }
  }
  return hasIndex ? null : 'no index';
}

/** Bytes de [files]. */
function bytesOf(files) {
  return files.reduce((total, file) => total + file.size, 0);
}

/**
 * Lo que tiene que estar en la caché de la versión para darla por completa:
 * el núcleo (`core`) y las rutas que este navegador usa ([used]) que estén en
 * el manifiesto. Sin rutas usadas no hay motor: `null` (no se promete nada
 * sin conexión).
 */
function requiredFiles(manifest, used) {
  const usedSet = new Set(used);
  const engine = manifest.files.filter((file) => !file.core && usedSet.has(file.path));
  if (engine.length === 0) return null;
  return manifest.files.filter((file) => file.core).concat(engine);
}

/**
 * La lista de rutas usadas que manda la página, limpia: solo cadenas que son
 * rutas del manifiesto, sin repetir y como mucho USED_MAX.
 */
function usedPaths(list, manifest) {
  if (!Array.isArray(list)) return [];
  const known = new Set(manifest.files.map((file) => file.path));
  const out = [];
  for (const path of list) {
    if (typeof path !== 'string' || !known.has(path) || out.includes(path)) continue;
    out.push(path);
    if (out.length >= USED_MAX) break;
  }
  return out;
}

/**
 * Si caben [bytes] más dejando al menos MIN_FREE_BYTES libres para la caja de
 * IndexedDB. Sin estimación (navegador sin storage.estimate), sí.
 */
function hasRoomFor(estimate, bytes) {
  if (!estimate || typeof estimate.quota !== 'number' || estimate.quota <= 0) {
    return true;
  }
  const usage = typeof estimate.usage === 'number' ? estimate.usage : 0;
  return estimate.quota - usage - bytes >= MIN_FREE_BYTES;
}

/**
 * Si una respuesta de red vale para guardarla como [path]: 200 del propio
 * origen, sin redirecciones, y nunca HTML salvo index.html (el alojamiento SPA
 * devuelve index.html con 200 cuando falta un fichero).
 */
function acceptableResponse(path, response) {
  if (!response || response.status !== 200 || response.redirected) return false;
  if (response.type && response.type !== 'basic' && response.type !== 'default') {
    return false;
  }
  const type = mediaType(response.headers.get('content-type'));
  if (path === '/') return type === 'text/html';
  return type !== 'text/html';
}

/** Si a [headers] le falta alguna cabecera que necesita la carcasa. */
function needsRepair(path, headers) {
  for (const name of Object.keys(SECURITY_HEADERS)) {
    if (!headers.get(name)) return true;
  }
  const type = mediaType(headers.get('content-type'));
  if (!type) return true;
  if (extensionOf(path) === '.wasm' && type !== 'application/wasm') return true;
  return false;
}

/** Copia de [headers] con lo que falte puesto (y wasm siempre como wasm). */
function repairHeaders(path, headers) {
  const out = new Headers(headers);
  for (const [name, value] of Object.entries(SECURITY_HEADERS)) {
    if (!out.get(name)) out.set(name, value);
  }
  const type = mediaType(out.get('content-type'));
  if (!type || (extensionOf(path) === '.wasm' && type !== 'application/wasm')) {
    out.set('content-type', contentTypeFor(path));
  }
  return out;
}

/**
 * Qué hacer con una petición: 'ignore' (no se toca: red normal), 'navigate',
 * 'shell' (de la versión instalada) o 'font' (fuentes de reserva bajo demanda).
 */
function routeFor({ url, method, mode, origin }) {
  if (method !== 'GET') return 'ignore';
  let parsed;
  try {
    parsed = new URL(url);
  } catch (_) {
    return 'ignore';
  }
  if (parsed.origin !== origin) return 'ignore';
  const path = parsed.pathname;
  if (NETWORK_ONLY.has(path) || path.startsWith('/__gh/')) return 'ignore';
  if (mode === 'navigate') return 'navigate';
  if (parsed.search) return 'ignore';
  if (path.startsWith('/fallback-fonts/')) return 'font';
  return 'shell';
}

/** Si una fuente de reserva se puede guardar. */
function fontCacheable(response, size) {
  if (!response || response.status !== 200 || response.redirected) return false;
  if (mediaType(response.headers.get('content-type')) !== 'font/woff2') return false;
  return Number.isInteger(size) && size > 0 && size <= FONT_CACHE_MAX_BYTES;
}

/**
 * Qué fuentes borrar (las más antiguas primero) para que quepa una nueva de
 * [incoming] bytes sin pasar de FONT_CACHE_MAX_BYTES ni FONT_CACHE_MAX_ENTRIES.
 * [entries] va de la más antigua a la más nueva: `{ key, size }`.
 */
function fontsToEvict(entries, incoming) {
  let bytes = entries.reduce((total, entry) => total + entry.size, 0);
  let count = entries.length;
  const evict = [];
  for (const entry of entries) {
    if (bytes + incoming <= FONT_CACHE_MAX_BYTES && count + 1 <= FONT_CACHE_MAX_ENTRIES) {
      break;
    }
    evict.push(entry.key);
    bytes -= entry.size;
    count -= 1;
  }
  return evict;
}

/**
 * Cachés propias que sobran al activar [buildId]: las de otras versiones, de
 * carcasa (`gh-web-*`) y de fuentes (`gh-fonts-*`).
 */
function staleCaches(names, buildId) {
  const keep = new Set([CACHE_PREFIX + buildId, FONT_PREFIX + buildId]);
  return names.filter(
    (name) =>
      (name.startsWith(CACHE_PREFIX) || name.startsWith(FONT_PREFIX)) && !keep.has(name),
  );
}

/**
 * La respuesta guardada [response] rehecha si sus bytes cuadran en tamaño y
 * SHA-256 con [file]; si no, `null`. Nunca se fía de cabeceras guardadas.
 */
async function verified(response, file) {
  if (!response) return null;
  try {
    const body = await response.arrayBuffer();
    if (body.byteLength !== file.size || (await sha256Hex(body)) !== file.sha256) {
      return null;
    }
    const headers = repairHeaders(file.path, response.headers);
    headers.set(HASH_HEADER, file.sha256);
    return new Response(body, { status: 200, headers });
  } catch (_) {
    return null;
  }
}

async function sha256Hex(buffer) {
  const digest = await crypto.subtle.digest('SHA-256', buffer);
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('');
}

// ---------------------------------------------------------------------------
// Service worker
// ---------------------------------------------------------------------------

/** Borra las cachés propias y se da de baja. IndexedDB no se toca. */
async function retire() {
  for (const name of await caches.keys()) {
    if (name.startsWith(CACHE_PREFIX) || name.startsWith(FONT_PREFIX)) {
      await caches.delete(name);
    }
  }
  await self.registration.unregister();
}

async function isComplete(cache) {
  const marker = await cache.match(COMPLETE_KEY);
  return !!marker && (await marker.text()) === BUILD_ID;
}

/** Descarga [file], comprueba la huella y la deja como respuesta para guardar. */
async function download(file) {
  // Primero revalidando (304 de la caché HTTP si no cambió); si la huella no
  // cuadra, una vez más saltándose la caché HTTP.
  for (const mode of ['no-cache', 'reload']) {
    const response = await fetch(file.path, {
      cache: mode,
      credentials: 'same-origin',
      redirect: 'error',
    });
    if (!acceptableResponse(file.path, response)) {
      throw new Error(`unexpected response for ${file.path}`);
    }
    const body = await response.arrayBuffer();
    if (body.byteLength === file.size && (await sha256Hex(body)) === file.sha256) {
      const headers = repairHeaders(file.path, response.headers);
      headers.set(HASH_HEADER, file.sha256);
      return new Response(body, { status: 200, headers });
    }
  }
  throw new Error(`hash mismatch for ${file.path}`);
}

async function precacheOne(cache, previous, file) {
  // Lo ya guardado (de un intento anterior o de otra versión) se comprueba
  // byte a byte contra el manifiesto; si no cuadra, se baja de la red.
  if (await verified(await cache.match(file.path), file)) return;
  for (const old of previous) {
    const copy = await verified(await old.match(file.path), file);
    if (copy) {
      await cache.put(file.path, copy);
      return;
    }
  }
  await cache.put(file.path, await download(file));
}

async function precacheAll(cache, previous, files) {
  const queue = files.slice();
  const worker = async () => {
    for (let file = queue.shift(); file; file = queue.shift()) {
      await precacheOne(cache, previous, file);
    }
  };
  await Promise.all(Array.from({ length: DOWNLOAD_CONCURRENCY }, worker));
}

async function readJson(cache, key) {
  const stored = await cache.match(key);
  if (!stored) return null;
  try {
    return await stored.json();
  } catch (_) {
    return null;
  }
}

function jsonResponse(value) {
  return new Response(JSON.stringify(value), {
    headers: { 'content-type': 'application/json' },
  });
}

async function roomFor(bytes) {
  if (!(navigator.storage && navigator.storage.estimate)) return true;
  const estimate = await navigator.storage.estimate().catch(() => null);
  return hasRoomFor(estimate, bytes);
}

/**
 * Pone la marca de completa si el núcleo y las rutas usadas están todos en
 * la caché (cada uno se guardó tras comprobar su huella). La marca va la
 * última.
 */
async function markIfComplete(cache, manifest) {
  const used = (await readJson(cache, USED_KEY)) || [];
  const required = requiredFiles(manifest, used);
  if (!required) return false;
  for (const file of required) {
    const hit = await cache.match(file.path);
    if (!hit || hit.headers.get(HASH_HEADER) !== file.sha256) return false;
  }
  await cache.put(
    COMPLETE_KEY,
    new Response(BUILD_ID, { headers: { 'content-type': 'text/plain' } }),
  );
  return true;
}

async function install() {
  if (BUILD_ID.startsWith('__')) {
    // Un despliegue sin tool/build_web.sh actúa como retirada.
    await retire();
    throw new Error('unstamped service worker');
  }
  const response = await fetch('/sw-manifest.json', {
    cache: 'no-store',
    credentials: 'same-origin',
    redirect: 'error',
  });
  if (!response.ok) throw new Error('no manifest');
  const manifest = await response.json();
  if (manifest && manifest.kill === true) {
    await retire();
    throw new Error('retired');
  }
  const error = manifestError(manifest, BUILD_ID);
  if (error) throw new Error(`bad manifest: ${error}`);

  const name = cacheNameFor(BUILD_ID);
  const cache = await caches.open(name);
  if (await isComplete(cache)) return;
  const previous = [];
  let inherited = [];
  for (const other of await caches.keys()) {
    if (!other.startsWith(CACHE_PREFIX) || other === name) continue;
    const old = await caches.open(other);
    previous.push(old);
    inherited = inherited.concat((await readJson(old, USED_KEY)) || []);
  }
  // Lo que ya usaba este navegador en la versión anterior (su motor), si
  // sigue en el manifiesto nuevo; si no hay lista, solo el núcleo.
  const used = usedPaths(inherited, manifest);
  const files = requiredFiles(manifest, used) || manifest.files.filter((f) => f.core);
  if (!(await roomFor(bytesOf(files)))) throw new Error('not enough storage');
  try {
    await precacheAll(cache, previous, files);
    await cache.put(MANIFEST_KEY, jsonResponse(manifest));
    await cache.put(USED_KEY, jsonResponse(used));
    await markIfComplete(cache, manifest);
  } catch (error) {
    await caches.delete(name);
    throw error;
  }
}

async function activate() {
  for (const name of staleCaches(await caches.keys(), BUILD_ID)) {
    await caches.delete(name);
  }
}

let manifestCache = null;

/** El manifiesto de esta versión, guardado al instalar. */
async function ownManifest(cache) {
  if (manifestCache) return manifestCache;
  const manifest = await readJson(cache, MANIFEST_KEY);
  if (manifest && !manifestError(manifest, BUILD_ID)) manifestCache = manifest;
  return manifestCache;
}

// Las altas en la lista de usadas van de una en una.
let usedQueue = Promise.resolve();

/**
 * Añade [paths] a las rutas usadas, guarda las que falten (con su huella) y
 * pone la marca si ya está todo. Si una no se puede guardar, no hay marca.
 */
function addUsed(paths, response) {
  usedQueue = usedQueue
    .then(async () => {
      const cache = await caches.open(cacheNameFor(BUILD_ID));
      const manifest = await ownManifest(cache);
      if (!manifest) return;
      const before = (await readJson(cache, USED_KEY)) || [];
      const used = usedPaths(before.concat(paths), manifest);
      const byPath = new Map(manifest.files.map((file) => [file.path, file]));
      const missing = [];
      for (const path of used) {
        const hit = await cache.match(path);
        if (!hit || hit.headers.get(HASH_HEADER) !== byPath.get(path).sha256) {
          missing.push(byPath.get(path));
        }
      }
      const index = response ? missing.findIndex((file) => file.path === paths[0]) : -1;
      if (index >= 0) {
        // Bajo demanda: la respuesta que ya llegó, si cuadra su huella.
        const copy = await verified(response, missing[index]);
        if (copy) {
          await cache.put(missing[index].path, copy);
          missing.splice(index, 1);
        }
      }
      if (missing.length > 0) {
        if (!(await roomFor(bytesOf(missing)))) return;
        await precacheAll(cache, [], missing);
      }
      await cache.put(USED_KEY, jsonResponse(used));
      await markIfComplete(cache, manifest);
    })
    .catch(() => {});
  return usedQueue;
}

function fromCache(path, response) {
  if (!needsRepair(path, response.headers)) return response;
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers: repairHeaders(path, response.headers),
  });
}

async function shell(event, path) {
  const cache = await caches.open(cacheNameFor(BUILD_ID));
  const hit = await cache.match(path);
  if (hit) return fromCache(path, hit);
  const response = await fetch(event.request);
  const manifest = await ownManifest(cache);
  if (
    manifest &&
    manifest.files.some((file) => file.path === path) &&
    acceptableResponse(path, response)
  ) {
    event.waitUntil(addUsed([path], response.clone()));
  }
  return response;
}

async function navigate(event) {
  const cache = await caches.open(cacheNameFor(BUILD_ID));
  const cached = (await isComplete(cache)) ? await cache.match('/') : null;
  if (!cached) return fetch(event.request);
  const network = fetch(event.request).then((response) => {
    // Una redirección de navegación llega opaca y vale tal cual.
    if (response.ok || response.type === 'opaqueredirect') return response;
    throw new Error(`status ${response.status}`);
  });
  const timeout = new Promise((_, reject) => {
    setTimeout(() => reject(new Error('timeout')), NAV_TIMEOUT_MS);
  });
  try {
    return await Promise.race([network, timeout]);
  } catch (_) {
    network.catch(() => {});
    return fromCache('/', cached);
  }
}

let fontQueue = Promise.resolve();

async function storeFont(path, response) {
  const body = await response.arrayBuffer();
  if (!fontCacheable(response, body.byteLength)) return;
  const cache = await caches.open(FONT_CACHE);
  const entries = [];
  for (const request of await cache.keys()) {
    const stored = await cache.match(request);
    const size = Number(stored && stored.headers.get(SIZE_HEADER)) || 0;
    entries.push({ key: request, size });
  }
  for (const key of fontsToEvict(entries, body.byteLength)) await cache.delete(key);
  const headers = repairHeaders(path, response.headers);
  headers.set(SIZE_HEADER, String(body.byteLength));
  await cache.put(path, new Response(body, { status: 200, headers }));
}

async function font(event, path) {
  const cache = await caches.open(FONT_CACHE);
  const hit = await cache.match(path);
  if (hit) return fromCache(path, hit);
  const response = await fetch(event.request);
  if (response.status === 200 && !response.redirected) {
    const copy = response.clone();
    fontQueue = fontQueue.then(() => storeFont(path, copy)).catch(() => {});
    event.waitUntil(fontQueue);
  }
  return response;
}

if (
  typeof ServiceWorkerGlobalScope !== 'undefined' &&
  self instanceof ServiceWorkerGlobalScope
) {
  self.addEventListener('install', (event) => event.waitUntil(install()));
  self.addEventListener('activate', (event) => event.waitUntil(activate()));
  self.addEventListener('message', (event) => {
    if (event.origin !== self.location.origin || !event.source) return;
    const data = event.data;
    if (!data || typeof data !== 'object') return;
    if (data.type === 'GH_SKIP_WAITING') self.skipWaiting();
    if (data.type === 'GH_USED' && Array.isArray(data.paths)) {
      event.waitUntil(addUsed(data.paths.slice(0, USED_MAX)));
    }
  });
  self.addEventListener('fetch', (event) => {
    const request = event.request;
    const route = routeFor({
      url: request.url,
      method: request.method,
      mode: request.mode,
      origin: self.location.origin,
    });
    if (route === 'ignore') return;
    const path = new URL(request.url).pathname;
    if (route === 'navigate') {
      event.respondWith(navigate(event));
    } else if (route === 'font') {
      event.respondWith(font(event, path).catch(() => fetch(request)));
    } else {
      event.respondWith(shell(event, path).catch(() => fetch(request)));
    }
  });
}

if (typeof module === 'object' && module.exports) {
  module.exports = {
    BUILD_ID,
    CACHE_PREFIX,
    FONT_CACHE,
    FONT_PREFIX,
    FONT_CACHE_MAX_BYTES,
    FONT_CACHE_MAX_ENTRIES,
    MIN_FREE_BYTES,
    NETWORK_ONLY,
    SECURITY_HEADERS,
    acceptableResponse,
    cacheNameFor,
    contentTypeFor,
    fontCacheable,
    fontsToEvict,
    hasRoomFor,
    manifestError,
    needsRepair,
    USED_MAX,
    bytesOf,
    requiredFiles,
    usedPaths,
    repairHeaders,
    routeFor,
    sha256Hex,
    staleCaches,
    verified,
  };
}
