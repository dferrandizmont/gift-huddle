// Perfilado (27-11): conecta al VM service de una build de perfil (adb forward del puerto que sale en logcat)
// y graba la línea de tiempo: `node vmtrace.mjs ws://127.0.0.1:PUERTO/TOKEN=/ws frames 10 salida.json`
// (BUILDS=1 añade las reconstrucciones de widgets) o `... mem` para el heap.
// node vmtrace.mjs <ws-uri> <mode> [seconds] [outfile]
// mode: frames  -> graba timeline N s (Embedder,Dart,GC) + builds de widgets, resume fotogramas
//       mem     -> uso de memoria por isolate y top clases del heap
import fs from 'node:fs';
const [uri, mode = 'frames', secs = '12', out = 'trace.json'] = process.argv.slice(2);
const ws = new WebSocket(uri);
let id = 0; const pend = new Map();
const call = (method, params = {}) => new Promise((res, rej) => {
  const i = String(++id); pend.set(i, { res, rej });
  ws.send(JSON.stringify({ jsonrpc: '2.0', id: i, method, params }));
});
ws.onmessage = (m) => { const d = JSON.parse(m.data); const p = pend.get(d.id); if (p) { pend.delete(d.id); d.error ? p.rej(new Error(JSON.stringify(d.error))) : p.res(d.result); } };
const pct = (a, q) => a.length ? a[Math.min(a.length - 1, Math.floor(q * a.length))] : 0;
ws.onopen = async () => {
  try {
    const vm = await call('getVM');
    const iso = vm.isolates.find((i) => i.name.includes('main')) ?? vm.isolates[0];
    if (mode === 'mem') {
      const mu = await call('getMemoryUsage', { isolateId: iso.id });
      console.log('heapUsage MB', (mu.heapUsage / 1e6).toFixed(1), 'heapCapacity MB', (mu.heapCapacity / 1e6).toFixed(1), 'external MB', (mu.externalUsage / 1e6).toFixed(1));
      const ap = await call('getAllocationProfile', { isolateId: iso.id, gc: true });
      const rows = ap.members.map((m) => ({ c: m.class.name, b: (m.bytesCurrent ?? 0), n: (m.instancesCurrent ?? 0) })).sort((a, b) => b.b - a.b).slice(0, 25);
      for (const r of rows) console.log(String((r.b / 1024).toFixed(0)).padStart(8), 'KB', String(r.n).padStart(8), r.c);
      process.exit(0);
    }
    if (process.env.BUILDS === '1') {
      try { await call('ext.flutter.profileWidgetBuilds', { isolateId: iso.id, enabled: 'true' }); } catch (e) { console.error('profileWidgetBuilds', e.message); }
    }
    await call('setVMTimelineFlags', { recordedStreams: ['Embedder', 'Dart', 'GC'] });
    await call('clearVMTimeline');
    console.error(`grabando ${secs}s… (lanza los gestos ahora)`);
    await new Promise((r) => setTimeout(r, Number(secs) * 1000));
    const tl = await call('getVMTimeline');
    await call('setVMTimelineFlags', { recordedStreams: [] });
    if (process.env.BUILDS === '1') { try { await call('ext.flutter.profileWidgetBuilds', { isolateId: iso.id, enabled: 'false' }); } catch {} }
    fs.writeFileSync(out, JSON.stringify(tl.traceEvents));
    // Duraciones de eventos completos (X) o B/E emparejados por nombre+hilo
    const ev = tl.traceEvents; const open = new Map(); const dur = {};
    const add = (n, d) => (dur[n] ??= []).push(d / 1000);
    for (const e of ev) {
      if (e.ph === 'X') add(e.name, e.dur);
      else if (e.ph === 'B') { const k = e.tid + '|' + e.name; (open.get(k) ?? open.set(k, []).get(k)).push(e.ts); }
      else if (e.ph === 'E') { const k = e.tid + '|' + e.name; const s = open.get(k)?.pop(); if (s != null) add(e.name, e.ts - s); }
    }
    const show = ['Animator::BeginFrame', 'Frame', 'Build', 'Layout', 'Paint', 'Compositing', 'Semantics', 'GPURasterizer::Draw', 'Rasterizer::DoDraw', 'CollectNewGeneration', 'CollectOldGeneration', 'StartConcurrentMark', 'Finalize'];
    const report = (n) => { const a = (dur[n] ?? []).sort((x, y) => x - y); if (!a.length) return; const over = a.filter((x) => x > 8.33).length; console.log(n.padEnd(26), 'n', String(a.length).padStart(5), 'p50', pct(a, .5).toFixed(2), 'p90', pct(a, .9).toFixed(2), 'p99', pct(a, .99).toFixed(2), 'max', a[a.length - 1].toFixed(2), '>8.3ms', over); };
    for (const n of show) report(n);
    // Widgets reconstruidos (eventos de build por clase), top 30 por tiempo total
    const skip = new Set(show.concat(['VSYNC', 'Animate', 'Flush']));
    const tot = Object.entries(dur).filter(([n]) => !skip.has(n) && /^[A-Z_][A-Za-z0-9_<>,]*$/.test(n)).map(([n, a]) => [n, a.length, a.reduce((s, x) => s + x, 0)]).sort((a, b) => b[2] - a[2]).slice(0, 30);
    console.log('--- top eventos (n, ms totales)');
    for (const [n, c, t] of tot) console.log(String(c).padStart(6), t.toFixed(1).padStart(9), n);
    process.exit(0);
  } catch (e) { console.error(e); process.exit(1); }
};
