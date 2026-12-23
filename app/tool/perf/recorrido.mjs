// Recorrido de fluidez (22-12): conduce la demo de perfil «GH Perf» como una persona y mide cada paso.
//   node tool/perf/recorrido.mjs <serial> <salida.json> [vueltas=3] [paso,paso…]
//   CPU=<paso> además guarda las funciones que más ocupan el hilo de la interfaz en ese paso.
//   BUILDS=<paso> cuenta los widgets reconstruidos en ese paso (sus tiempos no valen: la cuenta los infla).
//   RASTER=<paso> suma los eventos del hilo de pintura del motor en ese paso (capas, atlas de letras, trazados…).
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
  const raster = (process.env.RASTER ?? '').split(',').includes(name);
  if (raster) {
    await call('setVMTimelineFlags', { recordedStreams: ['Embedder'] });
    await call('clearVMTimeline');
  }
  if (cpu) { await call('setFlag', { name: 'profiler', value: 'true' }); await call('clearCpuSamples', { isolateId: iso }); }
  const { now: startedAt } = await ext('ext.gh.start');
  await act();
  await sleep(settle);
  const res = await ext('ext.gh.stop');
  if (cpu) await saveCpu(name, startedAt, (await call('getVMTimelineMicros')).timestamp);
  if (raster) {
    const { traceEvents } = await call('getVMTimeline');
    await call('setVMTimelineFlags', { recordedStreams: [] });
    saveRaster(name, traceEvents);
  }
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

function saveRaster(name, events) {
  const open = {}; const sums = {}; const frames = []; const names = {};
  for (const e of events) if (e.name === 'thread_name') names[e.tid] = e.args.name;
  const tid = Object.keys(names).find((k) => names[k].includes('raster'));
  for (const e of events.filter((x) => String(x.tid) === tid && 'BEX'.includes(x.ph)).sort((x, y) => x.ts - y.ts)) {
    const stack = (open[e.tid] ??= []);
    if (e.ph === 'B') { stack.push(e); continue; }
    const b = e.ph === 'X' ? e : stack.pop();
    if (!b) continue;
    const ms = (e.ph === 'X' ? e.dur : e.ts - b.ts) / 1000;
    const s = (sums[b.name] ??= { n: 0, ms: 0, max: 0 });
    s.n++; s.ms += ms; s.max = Math.max(s.max, ms);
    if (b.name === 'GPURasterizer::Draw') frames.push(ms);
  }
  console.log(`--- raster en «${name}» (${frames.length} fotogramas)`);
  for (const [k, v] of Object.entries(sums).sort((x, y) => y[1].ms - x[1].ms).slice(0, 30)) console.log(`${v.ms.toFixed(1).padStart(8)} ms ×${String(v.n).padEnd(6)} máx ${v.max.toFixed(1).padStart(5)}  ${k}`);
  fs.writeFileSync(`${out}.${name.replace(/\W+/g, '_')}.raster.json`, JSON.stringify(events));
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
    // Siempre una idea sin tocar, para que el paso sea el mismo en cada vuelta. Cada una gasta una idea de las que se
    // ven: antes de medir una versión, `pm clear` de «GH Perf» y un arranque, que vuelve a sembrar.
    const [, y] = await find('Idea', { contains: true });
    await step('marcar un regalo', async () => tap([Math.round(W * 0.065), y]), 1500);
  });
  await guard('abrir el editor', async () => {
    const [, y] = await find('azul', { contains: true }); // en el centro: el primer hallazgo es la casilla
    await step('abrir el editor', async () => tap([X, y]), 1200);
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
  // Lo de abajo (22-12, segunda vuelta) va al final para que lo de arriba se compare con las medidas de antes.
  const top = async () => { for (let i = 0; i < 3 && !(await ext('ext.gh.find', { text: 'Ajustes', contains: '0' })).hits.length; i++) { back(); await sleep(900); } };
  await guard('Reparto por dentro', async () => {
    await top();
    tap(await find('Reparto', { pick: -1 })); await sleep(1200);
    await step('filtrar Reparto', async () => tap(await find('Navidad')), 1200);
    await step('desplazar Reparto', async () => { fling('down', 2); fling('up', 2); }, 700);
    await step('Reparto por ocasión', async () => tap(await find('Por ocasión')), 1800);
    await step('filtrar por ocasión', async () => tap(await find('Tió')), 1200);
    await step('desplazar por ocasión', async () => { fling('down', 2); fling('up', 2); }, 700);
    await step('volver a la rejilla', async () => tap(await find('Rejilla')), 1800);
    tap(await find('Todas')); await sleep(1200);
    const spot = await find('Nosotros para Aritz', { contains: true });
    await step('abrir una celda', async () => tap(spot), 1200);
    await step('cerrar la celda', async () => back(), 900);
  });
  await guard('ir a Ajustes', async () => {
    await top();
    const tab = await find('Ajustes', { pick: -1 });
    await step('ir a Ajustes', async () => tap(tab), 1200);
  });
  await guard('carrusel', async () => {
    await top();
    for (let i = 0; i < 2; i++) { tap(await find('Personas', { pick: -1 })); await sleep(900); } // la segunda vuelve a la lista de personas
    fling('up', 1);
    const [, y] = await find('comprados', { contains: true });
    await step('carrusel de ocasiones', async () => {
      const to = (a, b) => `input swipe ${Math.round(W * a)} ${y} ${Math.round(W * b)} ${y} 90; sleep 0.6`;
      sh([to(.8, .2), to(.8, .2), to(.2, .8), to(.2, .8)].join('; '));
    }, 700);
  });
  await guard('buscar', async () => {
    const lens = await find('Buscar regalos');
    await step('abrir el buscador', async () => tap(lens), 1300);
    await step('escribir en el buscador', async () => { for (const c of 'azul') { sh(`input text ${c}`); await sleep(120); } }, 900);
    await step('desplazar la búsqueda', async () => { fling('down', 1); fling('up', 1); }, 700);
    const cancel = await find('Cancelar');
    await step('cerrar el buscador', async () => tap(cancel), 1200);
  });
  await guard('editor con teclado', async () => {
    tap(await find('Nora')); await sleep(1300);
    tap([X, (await find('azul', { contains: true }))[1]]); await sleep(1300);
    const [, y] = await find('Editar regalo'); // el campo del título queda justo debajo
    await step('teclado en el editor', async () => tap([X, y + 202]), 1200);
    await step('escribir en el editor', async () => { for (const c of 'xyz') { sh(`input text ${c}`); await sleep(120); } }, 600);
    await step('desplazar el editor', async () => { fling('down', 1); fling('up', 1); }, 700);
    back(); await sleep(700);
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
