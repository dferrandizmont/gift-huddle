// Recorrido de fluidez (22-12): conduce la demo de perfil «GH Perf» como una persona y mide cada paso.
//   node tool/perf/recorrido.mjs <serial> <salida.json> [vueltas=3] [paso,paso…]
//   CPU=<paso> además guarda las funciones que más ocupan el hilo de la interfaz en ese paso.
//   BUILDS=<paso> cuenta los widgets reconstruidos en ese paso (sus tiempos no valen: la cuenta los infla).
//   node tool/perf/recorrido.mjs --tabla antes.json despues.json
// La build (una por versión que se compare) y su instalación, en lib/dev/README.md. Reserva el móvil con
// device-lock.sh antes; solo toca es.gifthuddle.android.perf.
import fs from 'node:fs';
import { execFileSync } from 'node:child_process';

const APP = 'es.gifthuddle.android.perf';
const ACTIVITY = `${APP}/com.dferrandizmont.regalos.MainActivity`;
const BUDGET = 1000 / 120;
const pct = (a, q) => (a.length ? a[Math.min(a.length - 1, Math.floor(q * a.length))] : 0);
const sum = (a) => a.reduce((x, y) => x + y, 0);

/** Junta los fotogramas de todas las vueltas de un paso. */
function stats(runs) {
  const col = (i) => runs.flatMap((r) => r.frames.map((f) => f[i] / 1000)).sort((a, b) => a - b);
  const b = col(1); const r = col(2);
  const tap = runs.map((x) => x.tapMs).filter((x) => x != null).sort((x, y) => x - y);
  const data = runs.map((x) => x.dataMs).filter((x) => x != null).sort((x, y) => x - y);
  const worst = runs.map((x) => Math.max(0, ...x.frames.map((f) => Math.max(f[1], f[2]) / 1000))).sort((x, y) => x - y);
  return {
    frames: b.length / runs.length,
    b50: pct(b, .5), b90: pct(b, .9), b99: pct(b, .99), bmax: b.at(-1) ?? 0,
    r50: pct(r, .5), r90: pct(r, .9), r99: pct(r, .99), rmax: r.at(-1) ?? 0,
    slow: sum(runs.map((x) => x.frames.filter((f) => Math.max(f[1], f[2]) / 1000 > BUDGET).length)) / runs.length,
    worst: pct(worst, .5), tap: pct(tap, .5), data: pct(data, .5),
  };
}

if (process.argv[2] === '--tabla') {
  const [a, b] = process.argv.slice(3).map((f) => JSON.parse(fs.readFileSync(f, 'utf8')));
  const n = (x) => x.toFixed(1);
  const p = (k) => (s) => `${n(s[`${k}90`])} / ${n(s[`${k}99`])}`;
  console.log('| Paso | Build p90 / p99 | Raster p90 / p99 | Peor fotograma | Lentos por vuelta | Toque → fotograma | Toque → datos |\n|---|---|---|---|---|---|---|');
  for (const step of Object.keys(a.steps)) {
    if (!b.steps[step]) continue;
    const x = stats(a.steps[step]); const y = stats(b.steps[step]);
    const cell = (f) => `${f(x)} → ${f(y)}`;
    console.log(`| ${step} | ${cell(p('b'))} | ${cell(p('r'))} | ${cell((s) => n(s.worst))} | ${cell((s) => n(s.slow))} | ${cell((s) => (s.tap ? n(s.tap) : '–'))} | ${cell((s) => (s.data ? n(s.data) : '–'))} |`);
  }
  console.log(`| arranque en frío (ms) | ${pct([...a.cold].sort((x, y) => x - y), .5)} → ${pct([...b.cold].sort((x, y) => x - y), .5)} | | | | |`);
  process.exit(0);
}

const [serial, out, rounds = '3', only = ''] = process.argv.slice(2);
const adb = (...args) => execFileSync('adb', ['-s', serial, ...args], { encoding: 'utf8', timeout: 60000 });
const sh = (cmd) => adb('shell', cmd);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

let ws; let iso; let seq = 0; const pending = new Map();
const call = (method, params = {}) => new Promise((res, rej) => {
  const id = String(++seq);
  pending.set(id, { res, rej });
  ws.send(JSON.stringify({ jsonrpc: '2.0', id, method, params }));
});
const ext = (name, params = {}) => call(name, { isolateId: iso, ...params });

async function launch() {
  sh(`am force-stop ${APP}`);
  adb('logcat', '-c');
  await sleep(700);
  const total = Number(/TotalTime: (\d+)/.exec(sh(`am start -W -n ${ACTIVITY}${process.env.CPU ? ' --ez enable-dart-profiling true' : ''}`))?.[1]);
  let port;
  for (let i = 0; i < 240 && !port; i++) {
    port = /VM service is listening on http:\/\/127\.0\.0\.1:(\d+)(\/\S*)/.exec(sh('logcat -d -s flutter:I'));
    if (!port) await sleep(250);
  }
  if (!port) throw new Error('la app no publica su VM service');
  const local = adb('forward', 'tcp:0', `tcp:${port[1]}`).trim();
  ws?.close();
  ws = new WebSocket(`ws://127.0.0.1:${local}${port[2]}ws`);
  ws.onmessage = (m) => {
    const d = JSON.parse(m.data); const p = pending.get(d.id);
    if (!p) return;
    pending.delete(d.id);
    if (d.error) p.rej(new Error(JSON.stringify(d.error))); else p.res(d.result);
  };
  await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
  const vm = await call('getVM');
  iso = (vm.isolates.find((i) => i.name.includes('main')) ?? vm.isolates[0]).id;
  return { total, local };
}

async function find(text, { contains = false, tries = 40, pick = 0 } = {}) {
  for (let i = 0; i < tries; i++) {
    try {
      const { hits } = await ext('ext.gh.find', { text, contains: contains ? '1' : '0' });
      if (hits.length > 0) return hits.at(pick).map(Math.round);
    } catch (e) { if (i === tries - 1) throw e; }
    await sleep(250);
  }
  throw new Error(`no se ve «${text}»`);
}

const steps = {};
const failures = [];
async function step(name, act, settle = 1000) {
  const cpu = (process.env.CPU ?? '').split(',').includes(name);
  const builds = process.env.BUILDS === name;
  if (builds) {
    await ext('ext.flutter.profileWidgetBuilds', { enabled: 'true' });
    await call('setVMTimelineFlags', { recordedStreams: ['Dart'] });
    await call('clearVMTimeline');
  }
  if (cpu) { await call('setFlag', { name: 'profiler', value: 'true' }); await call('clearCpuSamples', { isolateId: iso }); }
  const { now: startedAt } = await ext('ext.gh.start');
  await act();
  await sleep(settle);
  const res = await ext('ext.gh.stop');
  if (cpu) await saveCpu(name, startedAt, (await call('getVMTimelineMicros')).timestamp);
  if (builds) {
    const { traceEvents } = await call('getVMTimeline');
    await call('setVMTimelineFlags', { recordedStreams: [] });
    await ext('ext.flutter.profileWidgetBuilds', { enabled: 'false' });
    const count = {};
    for (const e of traceEvents) if (e.ph === 'B' || e.ph === 'X') count[e.name] = (count[e.name] ?? 0) + 1;
    console.log(`--- widgets reconstruidos en «${name}»`);
    for (const [k, v] of Object.entries(count).sort((x, y) => y[1] - x[1]).slice(0, 40)) console.log(String(v).padStart(7), k);
  }
  const up = res.pointers.filter(([, down]) => !down).map(([at]) => at).at(-1);
  const first = up == null ? null : res.frames.find((f) => f[0] >= up);
  // Del toque a la pantalla con los datos nuevos: el primer fotograma tras la última emisión de la familia pintada.
  const data = Object.entries(res.lastAt ?? {}).find(([k]) => k.includes('<FamilyState?>'))?.[1];
  const painted = name === 'marcar un regalo' && data > up ? res.frames.find((f) => f[0] >= data) : null;
  (steps[name] ??= []).push({
    frames: res.frames, tapMs: first ? (first[4] - up) / 1000 : null, dataMs: painted ? (painted[4] - up) / 1000 : null, providers: res.providers,
  });
}

async function saveCpu(name, from, to) {
  const self = {}; const incl = {}; let samples = 0; let ms = 1;
  // A trozos: entera, la respuesta no cabe en un mensaje del WebSocket.
  for (let at = from; at < to; at += 250000) {
    const s = await call('getCpuSamples', { isolateId: iso, timeOriginMicros: at, timeExtentMicros: 250000 });
    const names = s.functions.map(({ function: fn, resolvedUrl }) => `${fn.owner?.name ? `${fn.owner.name}.` : ''}${fn.name}  ${(resolvedUrl ?? '').split('/').at(-1)}`);
    ms = s.samplePeriod / 1000;
    samples += s.samples.length;
    for (const x of s.samples) {
      self[names[x.stack[0]]] = (self[names[x.stack[0]]] ?? 0) + 1;
      for (const n of new Set(x.stack.map((i) => names[i]))) incl[n] = (incl[n] ?? 0) + 1;
    }
  }
  const top = (m, k) => Object.entries(m).sort((x, y) => y[1] - x[1]).slice(0, k).map(([n, c]) => `${(c * ms).toFixed(1).padStart(8)} ms  ${n}`).join('\n');
  fs.writeFileSync(`${out}.${name.replace(/\W+/g, '_')}.cpu.txt`, `muestras ${samples} · ${ms} ms\n--- propio\n${top(self, 60)}\n--- total\n${top(incl, 250)}\n`);
}

const tap = ([x, y]) => sh(`input tap ${x} ${y}`);
const back = () => sh('input keyevent 4');
const want = (name) => !only || only.split(',').includes(name);
const guard = async (name, fn) => {
  if (!want(name)) return;
  try { await fn(); } catch (e) { failures.push(`${name}: ${e.message}`); console.error(`!! ${name}: ${e.message}`); }
};

const cold = [];
const size = /(\d+)x(\d+)/.exec(sh('wm size').split('\n').filter(Boolean).at(-1));
const W = Number(size[1]); const H = Number(size[2]); const X = Math.round(W / 2);
const fling = (dir, times = 1) => {
  const [from, to] = dir === 'down' ? [0.75, 0.3] : [0.5, 0.86];
  sh(Array(times).fill(`input swipe ${X} ${Math.round(H * from)} ${X} ${Math.round(H * to)} 90; sleep 0.5`).join('; '));
};

for (let round = 0; round < Number(rounds); round++) {
  const { total, local } = await launch();
  cold.push(total);
  const digits = [];
  for (const d of ['2', '4', '6', '8']) digits.push(await find(d));
  await sleep(800);
  await step('desbloqueo con PIN', async () => {
    sh(digits.map(([x, y]) => `input tap ${x} ${y}`).join('; '));
  }, 1800);
  await find('Reparto');
  await guard('desplazar Personas', () => step('desplazar Personas', async () => { fling('down', 2); fling('up', 2); }, 700));
  await guard('sincronización en Personas', () => step('sincronización en Personas', async () => { await ext('ext.gh.sync'); }, 900));
  const nora = await find('Nora');
  await step('abrir una lista', async () => tap(nora));
  await find('Presupuesto', { contains: true, tries: 8 }).catch(() => {});
  await guard('volver de la lista', async () => {
    await step('volver de la lista', async () => back());
    tap(await find('Nora')); await sleep(1200);
  });
  await guard('desplazar la lista', () => step('desplazar la lista', async () => { fling('down', 3); fling('up', 3); }, 700));
  await guard('sincronización al desplazar', () => step('sincronización al desplazar', async () => {
    const syncs = (async () => { for (let i = 0; i < 4; i++) { await ext('ext.gh.sync'); await sleep(350); } })();
    await new Promise((res) => setTimeout(res, 50));
    fling('down', 2); fling('up', 3);
    await syncs;
  }, 700));
  fling('up', 3);
  await guard('marcar un regalo', async () => {
    const [, y] = await find('Abrigo azul', { contains: true });
    await step('marcar un regalo', async () => tap([Math.round(W * 0.065), y]), 1500);
  });
  await guard('abrir el editor', async () => {
    const row = await find('Abrigo azul', { contains: true });
    await step('abrir el editor', async () => tap(row), 1200);
    await step('cerrar el editor', async () => back(), 900);
  });
  await guard('ir a Reparto', async () => {
    const tab = await find('Reparto', { pick: -1 });
    await step('ir a Reparto', async () => tap(tab), 1200);
  });
  await guard('abrir Presupuesto', async () => {
    const tab = await find('Ocasiones', { pick: -1 });
    await step('ir a Ocasiones', async () => tap(tab), 1200);
    const card = await find('Presupuesto de la casa', { contains: true });
    await step('abrir Presupuesto', async () => tap(card), 1200);
    back(); await sleep(900);
  });
  await guard('abrir una ocasión', async () => {
    const card = await find('Reyes', { contains: true });
    await step('abrir una ocasión', async () => tap(card), 1300);
    await step('desplazar la ocasión', async () => { fling('down', 3); fling('up', 2); }, 700);
  });
  adb('forward', '--remove', `tcp:${local}`);
}
sh(`am force-stop ${APP}`);
fs.writeFileSync(out, JSON.stringify({ cold, steps, failures }));
const f = (x) => x.toFixed(1).padStart(7);
console.log(`arranque en frío: ${cold.join(', ')} ms`);
console.log('paso'.padEnd(30), 'fotogr.', 'b50 b90 b99 bmax | r50 r90 r99 rmax | lentos peor toque datos');
for (const [name, runs] of Object.entries(steps)) {
  const s = stats(runs);
  console.log(name.padEnd(30), f(s.frames), f(s.b50), f(s.b90), f(s.b99), f(s.bmax), '|', f(s.r50), f(s.r90), f(s.r99), f(s.rmax), '|', f(s.slow), f(s.worst), f(s.tap), f(s.data));
}
for (const [name, runs] of Object.entries(steps)) {
  const all = {};
  for (const r of runs) for (const [k, v] of Object.entries(r.providers)) all[k] = (all[k] ?? 0) + v / runs.length;
  const top = Object.entries(all).sort((x, y) => y[1] - x[1]).slice(0, 6).map(([k, v]) => `${k.slice(0, 70)}×${v.toFixed(1)}`);
  if (top.length) console.log(`  ${name}: ${top.join('  ')}`);
}
if (failures.length) console.log('FALLOS\n' + failures.join('\n'));
process.exit(0);
