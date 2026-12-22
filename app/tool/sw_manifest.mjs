#!/usr/bin/env node
// Prepara el service worker de una compilación web (ADR 0014).
//
//   node tool/sw_manifest.mjs <carpeta de salida> <buildId> [--kill]
//
// Lo llama tool/build_web.sh después de `flutter build web`:
// 1. Escribe `sw-manifest.json`: `buildId`, la lista de ficheros que necesita
//    la carcasa para arrancar sin red, con tamaño y SHA-256, y cuáles son el
//    núcleo (`core`, se guardan siempre); del resto, cada navegador guarda solo
//    lo que usa.
// 2. Pone el `buildId` en `sw.js` (cada compilación cambia sus bytes, así que
//    el navegador instala la versión nueva).
// Con `--kill` (o GH_SW_KILL=1 en build_web.sh) prepara la retirada de
// emergencia: manifiesto `{"kill": true}` y `flutter_bootstrap.js` sin
// registrar el service worker (y dando de baja el que haya).
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT_FILES = new Set([
  'index.html',
  'flutter_bootstrap.js',
  'flutter.js',
  'main.dart.wasm',
  'main.dart.mjs',
  'main.dart.js',
  'manifest.json',
  'favicon.png',
]);

/**
 * Si un fichero de la compilación (ruta relativa con `/`) entra en la
 * precaché. Fuera: fallback-fonts (bajo demanda, con tope, en el propio SW),
 * los que van siempre por red, símbolos y mapas.
 */
export function shellFile(rel) {
  if (rel.endsWith('.symbols') || rel.endsWith('.map')) return false;
  if (ROOT_FILES.has(rel)) return true;
  return (
    rel.startsWith('icons/') ||
    rel.startsWith('assets/') ||
    rel.startsWith('canvaskit/')
  );
}

/** La ruta que pide el navegador: index.html se sirve como `/`. */
export function servedPath(rel) {
  return rel === 'index.html' ? '/' : `/${rel}`;
}

/**
 * El núcleo, que se precachea siempre: lo que necesita cualquier navegador
 * para arrancar. El resto (main.dart.*, canvaskit/**, NOTICES y licencias) se
 * guarda solo si ese navegador lo usa.
 */
export function coreFile(path) {
  if (['/', '/flutter_bootstrap.js', '/flutter.js', '/manifest.json', '/favicon.png'].includes(path)) {
    return true;
  }
  if (path.startsWith('/icons/')) return true;
  if (!path.startsWith('/assets/')) return false;
  if (path === '/assets/NOTICES' || path.startsWith('/assets/web/')) return false;
  return !/(LICENSE|\.txt)$/.test(path) || path.endsWith('bip39-english.txt');
}

/** El manifiesto a partir de `{ rel, size, sha256 }`. */
export function buildManifest(buildId, files) {
  const entries = files
    .filter((file) => shellFile(file.rel))
    .map((file) => {
      const path = servedPath(file.rel);
      return { path, size: file.size, sha256: file.sha256, core: coreFile(path) };
    })
    .sort((a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));
  const sum = (list) => list.reduce((total, file) => total + file.size, 0);
  return {
    buildId,
    coreBytes: sum(entries.filter((file) => file.core)),
    totalBytes: sum(entries),
    files: entries,
  };
}

function walk(dir, base = dir, out = []) {
  for (const name of readdirSync(dir)) {
    const full = join(dir, name);
    const stat = statSync(full);
    if (stat.isDirectory()) {
      walk(full, base, out);
    } else {
      out.push({ full, rel: relative(base, full).split(sep).join('/'), size: stat.size });
    }
  }
  return out;
}

const PLACEHOLDER = "'__GH_BUILD_ID__'";
const BOOTSTRAP_FLAG = 'const ghServiceWorker = true;';

function main(argv) {
  const args = argv.filter((arg) => arg !== '--kill');
  const kill = args.length !== argv.length;
  const [out, buildId] = args;
  if (!out || !buildId) {
    console.error('uso: node tool/sw_manifest.mjs <carpeta> <buildId> [--kill]');
    process.exit(2);
  }

  const swPath = join(out, 'sw.js');
  const sw = readFileSync(swPath, 'utf8');
  if (!sw.includes(PLACEHOLDER)) {
    console.error('sw_manifest: sw.js sin el marcador de BUILD_ID');
    process.exit(1);
  }
  writeFileSync(swPath, sw.replace(PLACEHOLDER, JSON.stringify(buildId)));

  if (kill) {
    const bootPath = join(out, 'flutter_bootstrap.js');
    const boot = readFileSync(bootPath, 'utf8');
    if (!boot.includes(BOOTSTRAP_FLAG)) {
      console.error('sw_manifest: flutter_bootstrap.js sin el interruptor del service worker');
      process.exit(1);
    }
    writeFileSync(bootPath, boot.replace(BOOTSTRAP_FLAG, 'const ghServiceWorker = false;'));
    writeFileSync(join(out, 'sw-manifest.json'), `${JSON.stringify({ buildId, kill: true, files: [] })}\n`);
    console.log('sw_manifest: RETIRADA (kill) preparada; flutter_bootstrap.js no registra el service worker');
    return;
  }

  const files = walk(out).map((file) => ({
    rel: file.rel,
    size: file.size,
    sha256: createHash('sha256').update(readFileSync(file.full)).digest('hex'),
  }));
  const manifest = buildManifest(buildId, files);
  if (!manifest.files.some((file) => file.path === '/')) {
    console.error('sw_manifest: falta index.html');
    process.exit(1);
  }
  writeFileSync(join(out, 'sw-manifest.json'), `${JSON.stringify(manifest, null, 1)}\n`);
  const mb = (bytes) => (bytes / 1024 / 1024).toFixed(1);
  const core = manifest.files.filter((file) => file.core).length;
  console.log(
    `sw_manifest: ${manifest.files.length} ficheros (${mb(manifest.totalBytes)} MB); ` +
      `núcleo siempre: ${core} (${mb(manifest.coreBytes)} MB); el motor, solo lo que use cada navegador`,
  );
}

if (process.argv[1] && fileURLToPath(import.meta.url) === resolve(process.argv[1])) {
  main(process.argv.slice(2));
}
