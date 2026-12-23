// Fluidez de la web: conduce la demo (300 regalos, 8 personas) en un Chromium sin ventana y mide cada paso.
//   node tool/perf/web.mjs pasos <carpeta de build/> <salida.json> [vueltas=3] [paso,paso…]
//   node tool/perf/web.mjs arranque <carpeta de build/> <salida.json> [vueltas=3]
//   node tool/perf/web.mjs tabla antes.json despues.json
//   VIEW=390x844 cambia la ventana (3440x1300). CPU=<paso> guarda el perfil de ese paso. SHOTS=<carpeta> hace capturas.
// La build de los pasos (`DEMO_PERF=true`) y la del arranque (la de producción), en lib/dev/README.md.
// Usa el Chromium de Playwright (CHROME=<ruta> para otro) con un perfil nuevo en la carpeta temporal: nunca el del usuario.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const appDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const [mode, ...args] = process.argv.slice(2);
const [W, H] = (process.env.VIEW ?? '3440x1300').split('x').map(Number);
const touch = W < 700;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const pct = (a, q) => (a.length ? a[Math.min(a.length - 1, Math.floor(q * a.length))] : 0);
const sorted = (a) => [...a].sort((x, y) => x - y);
const median = (a) => pct(sorted(a), .5);
const n1 = (x) => x.toFixed(1);

// --- Tablas ----------------------------------------------------------------

function stats(runs) {
  const col = (k) => sorted(runs.flatMap((r) => r.frames.map((f) => f[k])));
  const cpu = col('cpu'); const wall = col('build');
  const per = (f) => runs.map(f);
  return {
    frames: median(per((r) => r.frames.length)),
    cpu50: pct(cpu, .5), cpu90: pct(cpu, .9),
    worst: median(per((r) => Math.max(0, ...r.frames.map((f) => f.cpu)))),
    wall90: pct(wall, .9),
    raster90: pct(col('raster'), .9),
    slow: median(per((r) => r.frames.filter((f) => f.cpu > 1000 / 60).length)),
    long: median(per((r) => r.long)),
    main: median(per((r) => r.main)),
    paint: median(per((r) => r.paint).filter((x) => x != null)),
    paints: per((r) => r.paint).filter((x) => x != null),
    mains: per((r) => r.main),
  };
}

if (mode === 'tabla') {
  const [a, b] = args.map((f) => JSON.parse(fs.readFileSync(f, 'utf8')));
  if (a.starts) {
    console.log('| Arranque (ms, mediana) | Antes | Después |\n|---|---|---|');
    for (const [key, runs] of Object.entries(a.starts)) {
      for (const k of Object.keys(runs[0])) {
        console.log(`| ${key} · ${k} | ${Math.round(median(runs.map((r) => r[k])))} | ${Math.round(median((b.starts[key] ?? []).map((r) => r[k])))} |`);
      }
    }
  } else {
    console.log('| Paso | CPU por fotograma p50 / p90 (ms) | Peor fotograma (ms CPU) | Fotogramas > 16,7 ms | CPU total del hilo (ms) | Clic → pintado (ms) |\n|---|---|---|---|---|---|');
    for (const step of Object.keys(a.steps)) {
      if (!b.steps[step]) continue;
      const x = stats(a.steps[step]); const y = stats(b.steps[step]);
      const cell = (f) => `${f(x)} → ${f(y)}`;
      console.log(`| ${step} | ${cell((s) => `${n1(s.cpu50)} / ${n1(s.cpu90)}`)} | ${cell((s) => n1(s.worst))} | ${cell((s) => s.slow)} | ${cell((s) => Math.round(s.main))} | ${x.paint ? cell((s) => Math.round(s.paint)) : '–'} |`);
    }
  }
  process.exit(0);
}

/** La CPU de la máquina durante [ms], en %: con el PC cargado las medidas no se pueden comparar. */
async function load(ms = 2000) {
  const read = () => os.cpus().reduce(([idle, all], { times: t }) => [idle + t.idle, all + t.user + t.nice + t.sys + t.idle + t.irq], [0, 0]);
  const a = read(); await sleep(ms); const b = read();
  return Math.round(100 * (1 - (b[0] - a[0]) / (b[1] - a[1])));
}
const loads = [];

// --- Servidor y navegador ----------------------------------------------------

const [dir, out, rounds = '3', only = ''] = args;
const children = [];
const profiles = [];

async function serve() {
  const child = spawn(process.execPath, [path.join(appDir, 'tool/serve_web.mjs'), '--dir', dir, '--port', process.env.PORT ?? '8797', '--br'], { stdio: ['ignore', 'pipe', 'inherit'] });
  children.push(child);
  return new Promise((resolve, reject) => {
    child.on('exit', (code) => reject(new Error(`el servidor salió con ${code}`)));
    child.stdout.on('data', (d) => { const m = /at (http:\S+)/.exec(String(d)); if (m) resolve(m[1]); });
  });
}

function chromePath() {
  if (process.env.CHROME) return process.env.CHROME;
  const base = path.join(os.homedir(), 'AppData/Local/ms-playwright');
  const newest = fs.readdirSync(base).filter((d) => /^chromium-\d+$/.test(d)).sort((a, b) => Number(b.slice(9)) - Number(a.slice(9)))[0];
  return path.join(base, newest, 'chrome-win64/chrome.exe');
}

async function browser() {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'gh-perf-'));
  profiles.push(profile);
  const child = spawn(chromePath(), [
    '--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profile}`, `--window-size=${W},${H}`, '--lang=es',
    '--no-first-run', '--no-default-browser-check', '--disable-background-networking', '--disable-extensions',
    '--disable-backgrounding-occluded-windows', '--disable-renderer-backgrounding', 'about:blank',
  ], { stdio: ['ignore', 'ignore', 'pipe'] });
  children.push(child);
  const url = await new Promise((resolve, reject) => {
    let text = '';
    child.on('exit', (code) => reject(new Error(`Chromium salió con ${code}\n${text}`)));
    child.stderr.on('data', (d) => { text += d; const m = /DevTools listening on (ws:\S+)/.exec(text); if (m) resolve(m[1]); });
  });
  const cdp = await connect(url);
  const { targetInfos } = await cdp.send('Target.getTargets');
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId: targetInfos.find((t) => t.type === 'page').targetId, flatten: true });
  const page = {
    send: (method, params) => cdp.send(method, params, sessionId),
    on: (method, fn) => cdp.listeners.push([method, sessionId, fn]),
  };
  await page.send('Page.enable'); await page.send('Runtime.enable'); await page.send('Network.enable');
  await page.send('Emulation.setDeviceMetricsOverride', { width: W, height: H, deviceScaleFactor: touch ? 3 : 1, mobile: touch });
  if (touch) await page.send('Emulation.setTouchEmulationEnabled', { enabled: true });
  page.on('Runtime.exceptionThrown', (e) => console.error('!! página:', e.exceptionDetails.exception?.description ?? e.exceptionDetails.text));
  page.on('Runtime.consoleAPICalled', (e) => { if (e.type === 'error') console.error('!! consola:', e.args.map((a) => a.value ?? a.description).join(' ')); });
  page.eval = async (expression) => {
    const r = await page.send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
    return r.result.value;
  };
  page.close = async () => { await cdp.send('Browser.close').catch(() => {}); await sleep(500); };
  page.root = cdp;
  return page;
}

async function connect(url) {
  const ws = new WebSocket(url);
  await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
  const pending = new Map(); const listeners = []; let seq = 0;
  ws.onmessage = (m) => {
    const d = JSON.parse(m.data);
    if (d.id) { const p = pending.get(d.id); pending.delete(d.id); if (d.error) p.rej(new Error(`${p.method}: ${d.error.message}`)); else p.res(d.result); return; }
    for (const [method, session, fn] of listeners) if (method === d.method && (!session || session === d.sessionId)) fn(d.params);
  };
  let closed = false;
  ws.onclose = () => { closed = true; for (const p of pending.values()) p.rej(new Error('navegador cerrado')); pending.clear(); };
  return {
    listeners,
    send: (method, params = {}, sessionId) => new Promise((res, rej) => {
      if (closed) { rej(new Error('navegador cerrado')); return; }
      const id = ++seq; pending.set(id, { res, rej, method });
      ws.send(JSON.stringify({ id, method, params, sessionId }));
    }),
  };
}

// --- Arranque -----------------------------------------------------------------

/** Una red de casa: 40 ms de ida y vuelta y 50 Mb/s (NET=rtt,megabits para otra). */
const [rtt, mbps] = (process.env.NET ?? '40,50').split(',').map(Number);

async function start(base) {
  const starts = {};
  // El servidor comprime cada fichero la primera vez que se pide: se calienta antes de medir.
  for (const { path: p } of JSON.parse(fs.readFileSync(path.resolve(appDir, dir, 'sw-manifest.json'), 'utf8')).files) {
    if (!/canvaskit\/(?!skwasm\.)|main\.dart\.js$/.test(p)) await (await fetch(new URL(p, base), { headers: { 'accept-encoding': 'br' } })).arrayBuffer();
  }
  for (let round = 0; round < Number(rounds); round++) {
    const page = await browser();
    await page.send('Page.addScriptToEvaluateOnNewDocument', { source: `
      addEventListener('flutter-first-frame', () => { window.__first = performance.now(); });
      const cs = WebAssembly.compileStreaming; window.__wasm = [];
      WebAssembly.compileStreaming = async (r, o) => { const res = await r; const at = performance.now(); const m = await cs.call(WebAssembly, res, o); window.__wasm.push([new URL(res.url).pathname, at, performance.now()]); return m; };` });
    await page.send('Network.emulateNetworkConditions', { offline: false, latency: rtt, downloadThroughput: mbps * 125000, uploadThroughput: mbps * 125000 });
    for (const visit of ['primera visita', 'segunda visita']) {
      if (visit === 'segunda visita') {
        // La primera deja instalado el service worker (3 s tras cargar, y a los 15 s la lista de lo usado).
        await page.eval(`(async () => { for (let i = 0; i < 80; i++) { for (const n of await caches.keys()) if (n.startsWith('gh-web-') && await (await caches.open(n)).match('/__gh/complete')) return true; await new Promise((r) => setTimeout(r, 500)); } return false; })()`)
          .then((ok) => { if (!ok) console.error('!! el service worker no completó su caché'); });
        await page.send('Page.navigate', { url: 'about:blank' });
        await sleep(500);
      }
      const loaded = page.send('Page.navigate', { url: base });
      await loaded;
      for (let i = 0; i < 1200 && !(await page.eval('!!window.__first').catch(() => false)); i++) await sleep(50);
      await sleep(400);
      const r = await page.eval(`(() => {
        const res = performance.getEntriesByType('resource').map((e) => [new URL(e.name).pathname, e.startTime, e.responseEnd, e.transferSize]);
        const nav = performance.getEntriesByType('navigation')[0];
        return { first: window.__first, wasm: window.__wasm, res, html: nav.responseEnd, sw: nav.workerStart ? nav.fetchStart - nav.workerStart : 0 };
      })()`);
      const end = (re) => Math.max(0, ...r.res.filter(([p]) => re.test(p)).map(([, , e]) => e));
      const begin = (re) => Math.min(...r.res.filter(([p]) => re.test(p)).map(([, s]) => s));
      const net = r.res.filter(([, s, , size]) => s < r.first && size > 0);
      const row = {
        'primer fotograma': r.first,
        'HTML': r.html,
        'wasm de la app: empieza a bajar': begin(/main\.dart\.wasm$/),
        'wasm de la app: compilado': Math.max(...r.wasm.filter(([p]) => /main\.dart/.test(p)).map(([, , e]) => e)),
        'motor: compilado': Math.max(...r.wasm.filter(([p]) => /skwasm/.test(p)).map(([, , e]) => e)),
        'fuentes: empiezan': begin(/\.ttf$/),
        'fuentes: acaban': end(/\.ttf$/),
        'KB por la red': net.reduce((t, [, , , size]) => t + size, 0) / 1024,
        'peticiones': net.length,
      };
      (starts[visit] ??= []).push(row);
      console.log(visit, round + 1, Object.entries(row).map(([k, v]) => `${k} ${Math.round(v)}`).join(' · '));
      if (process.env.SHOTS) await shot(page, `arranque-${visit}`);
      if (process.env.WATERFALL) for (const [p, s, e, size] of r.res) console.log(`   ${String(Math.round(s)).padStart(6)} ${String(Math.round(e)).padStart(6)} ${String(size).padStart(9)} ${p}`);
    }
    await page.close();
  }
  loads.push(await load());
  console.log(`CPU del PC antes y después: ${loads.join(' % → ')} %`);
  fs.writeFileSync(out, JSON.stringify({ starts, loads }));
}

async function shot(page, name) {
  const { data } = await page.send('Page.captureScreenshot', { format: 'png' });
  fs.mkdirSync(process.env.SHOTS, { recursive: true });
  fs.writeFileSync(path.join(process.env.SHOTS, `${name.replace(/[^\p{L}\d]+/gu, '-')}.png`), Buffer.from(data, 'base64'));
}

// --- Pasos --------------------------------------------------------------------

async function run(base) {
  const steps = {}; const failures = []; let gpu;
  const want = (name) => !only || only.split(',').some((o) => name.includes(o));
  for (let round = 0; round < Number(rounds); round++) {
    const page = await browser();
    gpu ??= (await page.root.send('SystemInfo.getInfo')).gpu.devices[0]?.deviceString;
    await page.send('Page.addScriptToEvaluateOnNewDocument', { source: `
      window.__up = null; addEventListener('pointerup', () => { window.__up = performance.now(); }, true);` });
    await page.send('Page.navigate', { url: base });
    for (let i = 0; i < 600 && !(await page.eval('typeof ghFind === "function"').catch(() => false)); i++) await sleep(100);
    await sleep(3000);

    const find = async (text, { contains = false, tries = 30, pick = 0, optional = false } = {}) => {
      for (let i = 0; i < tries; i++) {
        const hits = JSON.parse(await page.eval(`ghFind(${JSON.stringify(text)}, ${contains})`));
        if (hits.length) return hits.at(pick);
        await sleep(100);
      }
      if (optional) return null;
      throw new Error(`no se ve «${text}»`);
    };
    const mouse = (type, [x, y], extra = {}) => page.send('Input.dispatchMouseEvent', { type, x, y, ...extra });
    const click = async (at) => {
      if (touch) {
        await page.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: at[0], y: at[1] }] });
        await page.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
        return;
      }
      await mouse('mouseMoved', at);
      await mouse('mousePressed', at, { button: 'left', buttons: 1, clickCount: 1 });
      await mouse('mouseReleased', at, { button: 'left', clickCount: 1 });
    };
    /** Desplaza [px] desde [at] en [ticks] pasos de 16 ms (rueda o dedo). */
    const scroll = async (at, px, ticks = 40) => {
      if (touch) {
        await page.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: at[0], y: at[1] }] });
        for (let i = 1; i <= ticks; i++) { await page.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: at[0], y: at[1] - (px * i) / ticks }] }); await sleep(12); }
        await page.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
        return;
      }
      for (let i = 0; i < ticks; i++) { await mouse('mouseWheel', at, { deltaX: 0, deltaY: px / ticks }); await sleep(12); }
    };
    const key = async (k, code = k, vk = 0) => { await page.send('Input.dispatchKeyEvent', { type: 'keyDown', key: k, code, windowsVirtualKeyCode: vk }); await page.send('Input.dispatchKeyEvent', { type: 'keyUp', key: k, code, windowsVirtualKeyCode: vk }); };
    const escape = () => key('Escape', 'Escape', 27);

    const step = async (name, act, settle = 900) => {
      if (!want(name)) { await act(); await sleep(settle); return; }
      const cpu = (process.env.CPU ?? '').split(',').includes(name);
      const events = []; let done;
      const collect = (p) => events.push(...p.value);
      const complete = () => done();
      if (!cpu) { page.on('Tracing.dataCollected', collect); page.on('Tracing.tracingComplete', complete); }
      await page.eval('ghFrames(); window.__up = null; window.__longs = []; window.__po?.disconnect(); window.__po = new PerformanceObserver((l) => { for (const e of l.getEntries()) window.__longs.push(e.duration); }); __po.observe({ entryTypes: ["longtask"] }); 0');
      if (cpu) { await page.send('Profiler.enable'); await page.send('Profiler.setSamplingInterval', { interval: Number(process.env.CPU_US ?? 1000) }); await page.send('Profiler.start'); } else {
        await page.send('Tracing.start', { transferMode: 'ReportEvents', traceConfig: { includedCategories: ['devtools.timeline', 'toplevel', 'blink.user_timing'] } });
      }
      let failed;
      try { await act(); await sleep(settle); } catch (e) { failed = e; }
      if (cpu) {
        const { profile } = await page.send('Profiler.stop');
        saveCpu(name, profile);
        await page.send('Profiler.disable');
        if (failed) throw failed;
        return;
      }
      const ended = new Promise((r) => { done = r; });
      await page.send('Tracing.end'); await ended;
      if (failed) throw failed;
      page.root.listeners.splice(page.root.listeners.findIndex((l) => l[2] === collect), 2);
      const flutter = JSON.parse(await page.eval('ghFrames()'));
      const { up, longs } = await page.eval('({ up: window.__up, longs: window.__longs })');
      const mainTid = events.find((e) => e.name === 'FireAnimationFrame');
      const own = events.filter((e) => mainTid && e.pid === mainTid.pid && e.tid === mainTid.tid && e.ph === 'X');
      const raf = own.filter((e) => e.name === 'FireAnimationFrame').map((e) => ({ cpu: (e.tdur ?? e.dur) / 1000, build: e.dur / 1000 }));
      const tasks = own.filter((e) => /RunTask$/.test(e.name));
      // Los fotogramas de Flutter (con trabajo de verdad); los vacíos del bucle no cuentan.
      const frames = raf.filter((f) => f.build > 0.3);
      flutter.slice(-frames.length).forEach((f, i) => { if (frames[i]) frames[i].raster = f[2] / 1000; });
      for (const f of frames) f.raster ??= 0;
      const first = up == null ? null : flutter.find((f) => f[0] >= up * 1000);
      (steps[name] ??= []).push({
        frames, long: longs.length, longMs: longs.reduce((a, b) => a + b, 0),
        main: tasks.reduce((t, e) => t + (e.tdur ?? e.dur), 0) / 1000,
        paint: first && !/^(desplazar|sincr)/.test(name) ? first[3] / 1000 - up : null,
      });
      if (process.env.SHOTS && round === 0) await shot(page, name);
    };
    const guard = async (name, fn) => {
      try { await fn(); } catch (e) { failures.push(`${round + 1} · ${name}: ${e.message}`); console.error(`!! ${name}: ${e.message}`); if (process.env.SHOTS) await shot(page, `fallo-${name}`); }
    };
    const tools = { page, find, click, mouse, scroll, key, escape, step, guard, sleep };
    if (process.env.SHOTS && round === 0) await shot(page, 'inicio');
    if (touch) await phone(tools); else await desktop(tools);
    await page.close();
  }
  loads.push(await load());
  fs.writeFileSync(out, JSON.stringify({ view: `${W}x${H}`, gpu, steps, failures, loads }));
  console.log(`${W}x${H} · ${gpu} · CPU del PC antes y después: ${loads.join(' % → ')} %`);
  console.log('paso'.padEnd(34), 'fotogr. | cpu50 cpu90  peor lentos | build90 raster90 | largas | hilo (cada vuelta) | clic → pintado');
  for (const [name, runs] of Object.entries(steps)) {
    const s = stats(runs); const p = (x) => n1(x).padStart(6);
    console.log(name.padEnd(34), String(s.frames).padStart(5), ' |', p(s.cpu50), p(s.cpu90), p(s.worst), String(s.slow).padStart(4), '|', p(s.wall90), p(s.raster90), '|', String(s.long).padStart(3), '|', s.mains.map((x) => Math.round(x)).join(' '), '|', s.paints.map((x) => Math.round(x)).join(' '));
  }
  if (failures.length) console.log('FALLOS\n' + failures.join('\n'));
}

/** Las funciones que más ocupan el hilo principal (necesita `--no-strip-wasm`). */
function saveCpu(name, profile) {
  const byId = new Map(profile.nodes.map((x) => [x.id, x]));
  const parent = new Map(); for (const x of profile.nodes) for (const c of x.children ?? []) parent.set(c, x.id);
  const label = (x) => `${x.callFrame.functionName || '(anónima)'}`;
  const self = {}; const total = {};
  profile.samples.forEach((id, i) => {
    const ms = profile.timeDeltas[i] / 1000; const seen = new Set();
    self[label(byId.get(id))] = (self[label(byId.get(id))] ?? 0) + ms;
    for (let at = id; at; at = parent.get(at)) { const l = label(byId.get(at)); if (!seen.has(l)) { seen.add(l); total[l] = (total[l] ?? 0) + ms; } }
  });
  const top = (m, k) => Object.entries(m).sort((a, b) => b[1] - a[1]).slice(0, k).map(([f, ms]) => `${n1(ms).padStart(8)} ms  ${f}`).join('\n');
  fs.writeFileSync(`${out}.${name.replace(/[^\p{L}\d]+/gu, '_')}.cpu.txt`, `--- propio\n${top(self, 70)}\n--- total\n${top(total, 260)}\n--- de la app\n${top(Object.fromEntries(Object.entries(total).filter(([f]) => /^_?[A-Z]\w*\.(build|didUpdateWidget|didChangeDependencies|initState|performLayout\w*|paint)$|\/app\/lib\//.test(f))), 120)}\n`);
}

async function desktop({ page, find, click, mouse, scroll, key, escape, step, guard, sleep }) {
  const today = await find('Hoy');
  await click(today); await sleep(1500);
  await guard('cambiar de vista', async () => {
    const occasions = await find('Ocasiones');
    await step('abrir Ocasiones', () => click(occasions), 1300);
    await step('volver al tablero', () => click(today), 1300);
  });
  const lane = [W * 0.3, H * 0.6];
  await guard('desplazar un carril', async () => {
    await mouse('mouseMoved', lane);
    await step('desplazar un carril', async () => { await scroll(lane, 1500); await scroll(lane, -1500); }, 500);
  });
  await guard('pasar el ratón', () => step('pasar el ratón', async () => {
    for (let i = 0; i < 60; i++) { await mouse('mouseMoved', [W * (0.15 + i * 0.012), H * (0.35 + 0.5 * Math.abs(Math.sin(i / 6)))]); await sleep(12); }
  }, 400));
  await guard('sincronización al desplazar', () => step('sincronización al desplazar', async () => {
    await Promise.all([(async () => { for (let i = 0; i < 4; i++) { await page.eval('ghSync()'); await sleep(250); } })(), (async () => { await scroll(lane, 1200); await scroll(lane, -1200); })()]);
  }, 700));
  await guard('marcar un regalo', async () => {
    // La casilla está a la izquierda del título.
    const title = await page.eval(`JSON.parse(ghBox('Entradas de teatro de color verde oliva', 0))`);
    await step('marcar un regalo', () => click([title[0] - 22 * title[2], title[1]]), 1600);
  });
  await guard('arrastrar a otro carril', async () => {
    const [x, y] = await find('Auriculares inalámbricos');
    await step('arrastrar a otro carril', async () => {
      await mouse('mouseMoved', [x, y]); await mouse('mousePressed', [x, y], { button: 'left', buttons: 1, clickCount: 1 });
      for (let i = 1; i <= 45; i++) { await mouse('mouseMoved', [x + (W * 0.2 * i) / 45, y + 2 * i], { button: 'left', buttons: 1 }); await sleep(12); }
      await mouse('mouseReleased', [x + W * 0.2, y + 90], { button: 'left', clickCount: 1 });
    }, 1500);
  });
  await guard('editor', async () => {
    const row = await find('Juego de mesa');
    await step('abrir el editor', () => click(row), 1200);
    await step('cerrar el editor', () => escape(), 900);
    await click(today); await sleep(800);
  });
  await guard('persona', async () => {
    const person = await find('Marc');
    await step('abrir una persona', () => click(person), 1200);
    const other = await find('Carla');
    await step('cambiar de persona', () => click(other), 1200);
    await step('desplazar la persona', async () => { await scroll(lane, 2000); await scroll(lane, -2000); }, 500);
  });
  await guard('Reparto', async () => {
    const tab = await find('Reparto');
    await step('abrir Reparto', () => click(tab), 1300);
    const cell = await find('10'); // una celda con diez regalos
    await step('abrir una celda de Reparto', () => click(cell), 1200);
    await step('cerrar una celda de Reparto', () => escape(), 900);
  });
  await guard('buscar', async () => {
    await click(today); await sleep(900);
    const search = (await find('Buscar', { contains: true, optional: true, tries: 5 }));
    if (!search) throw new Error('sin buscador');
    await step('abrir la búsqueda', () => click(search), 1200);
    await step('escribir en la búsqueda', async () => { for (const c of 'mochila') { await page.send('Input.insertText', { text: c }); await sleep(90); } }, 700);
    await escape(); await sleep(400); await escape(); await sleep(400);
    await click(today); await sleep(900);
  });
  await guard('cambiar el tamaño', async () => {
    await step('cambiar el tamaño', async () => {
      for (let i = 0; i <= 24; i++) {
        const w = Math.round(W - (W * 0.35) * Math.sin((Math.PI * i) / 24));
        await page.send('Emulation.setDeviceMetricsOverride', { width: w, height: H, deviceScaleFactor: 1, mobile: false }); await sleep(16);
      }
    }, 700);
  });
  await pin({ page, step, guard });
}

/** Lo que hace el PIN (derivar la clave, abrir la caja y leerla), con sus tiempos y si ocupa el hilo. */
async function pin({ page, step, guard }) {
  await guard('desbloquear con el PIN', async () => {
    await page.eval('ghUnlock()'); // la primera vez prepara la caja
    let last;
    await step('desbloquear con el PIN', async () => { last = await page.eval('ghUnlock()'); }, 200);
    console.log('PIN (ms):', last);
  });
}

async function phone({ page, find, click, scroll, escape, step, guard, sleep }) {
  const middle = [W * 0.5, H * 0.7];
  await guard('desplazar Personas', () => step('desplazar Personas', async () => { await scroll(middle, 450, 14); await sleep(300); await scroll([W * 0.5, H * 0.35], -450, 14); }, 900));
  await guard('lista', async () => {
    const person = await find('Marc', { pick: 0 });
    await step('abrir una lista', () => click(person), 1200);
    await step('desplazar la lista', async () => { for (let i = 0; i < 4; i++) { await scroll(middle, 450, 14); await sleep(250); } for (let i = 0; i < 4; i++) { await scroll([W * 0.5, H * 0.35], -450, 14); await sleep(250); } }, 900);
    await step('sincronización al desplazar', async () => {
      await Promise.all([(async () => { for (let i = 0; i < 4; i++) { await page.eval('ghSync()'); await sleep(300); } })(), (async () => { for (let i = 0; i < 2; i++) { await scroll(middle, 450, 14); await sleep(200); } for (let i = 0; i < 3; i++) { await scroll([W * 0.5, H * 0.35], -450, 14); await sleep(200); } })()]);
    }, 900);
    await guard('marcar un regalo', async () => {
      const box = await page.eval(`JSON.parse(ghBox('Entradas de teatro de color verde oliva', 0))`);
      await step('marcar un regalo', () => click([box[0] - 22, box[1]]), 1600);
    });
    await guard('editor', async () => {
      const row = await find('Entradas de teatro');
      await step('abrir el editor', () => click(row), 1300);
      await step('cerrar el editor', () => escape(), 1000);
    });
  });
  await guard('Reparto', async () => { const tab = await find('Reparto', { pick: -1 }); await step('abrir Reparto', () => click(tab), 1300); });
  await guard('Ocasiones', async () => { const tab = await find('Ocasiones', { pick: -1 }); await step('abrir Ocasiones', () => click(tab), 1300); });
  await pin({ page, step, guard });
}

for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => process.exit(143));
process.on('exit', () => { for (const c of children) if (c.exitCode == null) c.kill(); });
try {
  const base = await serve();
  loads.push(await load());
  if (loads[0] > Number(process.env.MAX_CPU ?? 70)) throw new Error(`el PC está al ${loads[0]} % de CPU: la medida no valdría (MAX_CPU=<%> para otro tope)`);
  if (mode === 'arranque') await start(base); else await run(base);
} finally {
  for (const c of children) if (c.exitCode == null) c.kill();
  await sleep(800);
  for (const p of profiles) fs.rmSync(p, { recursive: true, force: true, maxRetries: 5 });
}
process.exit(0);
