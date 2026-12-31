import { env } from "cloudflare:workers";
import { evictDurableObject, runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { afterEach, expect, it, vi } from "vitest";
import { LIST_TTL_MS, V2_CLIENT_ROWS_PER_DAY, V2_GLOBAL_STORAGE_CEILING_BYTES, V2_NEW_LISTS_PER_DAY, V2_NEW_LISTS_PER_DAY_48, V2_ROW_REPORT_KEYS, V2_STORAGE_BLOCK_BYTES } from "../src/limits";
import { RowReportAddresses } from "../src/row-report-address";
import { clientKey, clientKey48 } from "../src/ip";
import { routeV2 } from "../src/v2-router";
import { b64u, call, newList, rand } from "./helpers";

const DAY = 86_400_000;
const HOUR = 3_600_000;
const key = () => b64u(rand(32));
const ns = env.LIMITER_V2;
const limiter = (name: string) => ns.get(ns.idFromName(name));
const list = (sid: string) => env.LISTS_V2.get(env.LISTS_V2.idFromName(sid));
const ledger = env.STORAGE_LEDGER.get(env.STORAGE_LEDGER.idFromName("v2:storage"));
const globalCreation = env.CREATION_BUDGET.get(env.CREATION_BUDGET.idFromName("v2:new-lists"));
const counts = (stub: typeof globalCreation | ReturnType<typeof limiter>) => runInDurableObject(stub, (_o, ctx) =>
  ctx.storage.sql.exec("SELECT 1 FROM sqlite_master WHERE name = 'creation'").toArray().length
    ? ctx.storage.sql.exec("SELECT time FROM creation").toArray().length : 0);

function creation(ip?: string) {
  const id = newList(), path = `/v2/lists/${id.syncId}`;
  if (ip) id.ip = ip;
  const body = { deviceId: "aritz", common: "AAAA", registry: { v: 2, l: "family", records: [{ d: "aritz", e: key() }], vouches: [], revocations: [] }, keyPackages: [], slots: [] };
  const put = () => call("PUT", path, { key: id.key, ip: id.ip, headers: { "If-Match": '"0"' }, body });
  return { ...id, path, body, put, stub: list(id.syncId) };
}
const read = (stub: ReturnType<typeof list>) => runInDurableObject(stub, (_o, ctx) =>
  JSON.parse(ctx.storage.sql.exec<{ data: string }>("SELECT data FROM state WHERE id = 1").one().data));
const edit = (stub: ReturnType<typeof list>, change: (m: any) => void) => runInDurableObject(stub, (_o, ctx) => {
  const m = JSON.parse(ctx.storage.sql.exec<{ data: string }>("SELECT data FROM state WHERE id = 1").one().data);
  change(m);
  ctx.storage.sql.exec("UPDATE state SET data = ? WHERE id = 1", JSON.stringify(m));
});
const rowWrite = (id: ReturnType<typeof creation>, ip = id.ip) => call("PUT", `${id.path}/common`, {
  key: id.key, ip, headers: { "If-Match": '"1"' }, body: { common: "BBBB" },
});
afterEach(() => { vi.restoreAllMocks(); vi.useRealTimers(); });

const emptyStorage = (stub: ReturnType<typeof list>) => runInDurableObject(stub, async (_o, { storage }) => ({
  keys: (await storage.list()).size, alarm: await storage.getAlarm(),
  tables: storage.sql.exec("SELECT name FROM sqlite_master WHERE type = 'table' AND substr(name, 1, 4) <> '_cf_'").toArray(),
}));

it.each(["IPv4", "/56", "/48"] as const)("rejects an exhausted %s creation without ledger writes or residual storage", async (scope) => {
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(Date.now() + DAY);
  const id = creation(scope === "IPv4" ? undefined : scope === "/56" ? "2001:db8:21:1200::1" : "2001:db8:22:1200::1");
  const quota = limiter(scope === "/48" ? `v2:new48:${clientKey48(id.ip)}` : `v2:new:${clientKey(id.ip)}`);
  const cap = scope === "/48" ? V2_NEW_LISTS_PER_DAY_48 : V2_NEW_LISTS_PER_DAY;
  for (let n = 0; n < cap; n++) expect((await quota.creation(cap, cap)).ok).toBe(true);
  vi.setSystemTime(Date.now() + HOUR + 1);

  let written = 0;
  await runInDurableObject(ledger, (_o, { storage }) => {
    const sql = storage.sql, exec = sql.exec.bind(sql);
    vi.spyOn(sql, "exec").mockImplementation((query, ...args) => {
      const cursor = exec(query, ...args);
      written += cursor.rowsWritten;
      return cursor;
    });
  });
  const response = await id.put();
  expect(response.status).toBe(429);
  expect(Number(response.headers.get("Retry-After"))).toBeGreaterThan(0);
  expect.soft(written).toBe(0);
  expect(await emptyStorage(id.stub)).toEqual({ keys: 0, alarm: null, tables: [] });
  expect(await counts(globalCreation)).toBe(0);
});

it("admits only one of two concurrent creations for the last network slot", async () => {
  const first = creation(), second = creation(first.ip), quota = limiter(`v2:new:${first.ip}`);
  for (let n = 1; n < V2_NEW_LISTS_PER_DAY; n++) expect((await quota.creation(V2_NEW_LISTS_PER_DAY, V2_NEW_LISTS_PER_DAY)).ok).toBe(true);
  let successfulQueries = 0, releaseQueries!: () => void;
  const bothQueried = new Promise<void>((resolve) => { releaseQueries = resolve; });
  await runInDurableObject(quota, (obj) => {
    const proto: typeof obj = Object.getPrototypeOf(obj), original = proto.creation;
    vi.spyOn(proto, "creation").mockImplementation(async function (this: typeof obj, ...args) {
      const result = await original.apply(this, args);
      if (this === obj && args[2] && result.ok) {
        if (++successfulQueries === 2) releaseQueries();
        await bothQueried;
      }
      return result;
    });
  });
  const results = await Promise.all([first.put(), second.put()]);
  expect(successfulQueries).toBe(2);
  expect(results.map(({ status }) => status).sort()).toEqual([201, 429]);
  const rejected = results[0]!.status === 429 ? first : second;
  expect(await emptyStorage(rejected.stub)).toEqual({ keys: 0, alarm: null, tables: [] });
  expect(await counts(quota)).toBe(V2_NEW_LISTS_PER_DAY);
  expect(await counts(globalCreation)).toBe(1);
});

it("keeps an unresolved reservation on a rejected creation until the ledger releases it", async () => {
  const id = creation(), quota = limiter(`v2:new:${id.ip}`);
  for (let n = 0; n < V2_NEW_LISTS_PER_DAY; n++) expect((await quota.creation(V2_NEW_LISTS_PER_DAY, V2_NEW_LISTS_PER_DAY)).ok).toBe(true);
  expect(await ledger.set(id.stub.id.toString(), 1)).toBe(true);
  await runInDurableObject(id.stub, (_o, { storage }) => storage.put("storageLedger", { blocks: 0, pending: true }));
  await runInDurableObject(ledger, (obj) => {
    const proto: typeof obj = Object.getPrototypeOf(obj), original = proto.set;
    vi.spyOn(proto, "set").mockImplementation(function (this: typeof obj, ...args) {
      if (args[0] === id.stub.id.toString() && args[1] === 0) throw new Error("Release unavailable");
      return original.apply(this, args);
    });
  });
  expect((await id.put()).status).toBe(429);
  expect((await ledger.occupancy()).reservedBytes).toBe(V2_STORAGE_BLOCK_BYTES);
  await runInDurableObject(id.stub, async (_o, { storage }) => {
    expect(await storage.get("storageLedger")).toEqual({ blocks: 0, pending: true });
    expect(await storage.getAlarm()).not.toBeNull();
  });
  vi.restoreAllMocks();
  await evictDurableObject(id.stub);
  expect(await runDurableObjectAlarm(id.stub)).toBe(true);
  expect((await ledger.occupancy()).reservedBytes).toBe(0);
  expect(await emptyStorage(id.stub)).toEqual({ keys: 0, alarm: null, tables: [] });
});

it.each(["storage", "counter"] as const)("retries a creation during a %s outage without consuming admissions", async (failure) => {
  vi.useFakeTimers({ toFake: ["Date"] });
  const id = creation(), quota = limiter(`v2:new:${id.ip}`);
  // The platform's traffic limiter uses real elapsed time. The fixture
  // advances request windows without waiting 12 hours on the test machine.
  const put = () => routeV2(new Request(`https://sync.test${id.path}`, {
    method: "PUT", headers: { Authorization: `Bearer ${id.key}`, "CF-Connecting-IP": id.ip, "If-Match": '"0"', "Content-Type": "application/json" },
    body: JSON.stringify(id.body),
  }), { ...env, CREATE_IP_LIMITER: { limit: async () => ({ success: true }) } });
  const global = await counts(globalCreation);
  const filler = key();
  if (failure === "storage") expect(await ledger.set(filler, V2_GLOBAL_STORAGE_CEILING_BYTES / V2_STORAGE_BLOCK_BYTES)).toBe(true);
  else await runInDurableObject(limiter(`v2:rows:${id.ip}`), (obj) => {
    const proto: typeof obj = Object.getPrototypeOf(obj), original = proto.rows;
    vi.spyOn(proto, "rows").mockImplementation(function (this: typeof obj, ...args) {
      return this === obj ? Promise.reject(new Error("Unavailable")) : original.apply(this, args);
    });
  });
  try {
    for (let n = 0; n < 12; n++) {
      vi.setSystemTime(Date.now() + HOUR + 100);
      const response = await put(), retry = Number(response.headers.get("Retry-After"));
      expect(response.status).toBe(503);
      expect(retry).toBeGreaterThanOrEqual(30);
      expect(retry).toBeLessThanOrEqual(60);
    }
    expect(await counts(quota)).toBe(0);
    expect(await counts(globalCreation)).toBe(global);
  } finally {
    vi.restoreAllMocks();
    if (failure === "storage") await ledger.set(filler, 0);
  }
  await evictDurableObject(id.stub);
  await evictDurableObject(quota);
  expect((await put()).status).toBe(201);
  expect(await counts(quota)).toBe(1);
  expect(await counts(globalCreation)).toBe(global + 1);
});

it.each(["request", "alarm", "maintenance"] as const)("keeps a historically active list through %s at the old hour boundary", async (wake) => {
  vi.useFakeTimers({ toFake: ["Date"] });
  const start = Math.floor(Date.now() / DAY) * DAY;
  vi.setSystemTime(start + 605 * 60_000);
  const id = creation();
  expect((await id.put()).status).toBe(201);
  await edit(id.stub, (m) => {
    m.lastAccess = start + 11 * HOUR;
    m.credentials[0].lastRequest = start + 12 * HOUR;
  });
  await evictDurableObject(id.stub);
  vi.setSystemTime(start + LIST_TTL_MS + 11 * HOUR + 60_000);
  if (wake === "request") expect((await call("GET", id.path, { key: id.key })).status).toBe(200);
  else if (wake === "alarm") expect(await runDurableObjectAlarm(id.stub)).toBe(true);
  else await id.stub.applyRetention();
  const saved = await read(id.stub);
  expect(saved.version).toBe(1);
  if (wake !== "request") {
    expect(saved.lastAccess).toBe(start + 12 * HOUR);
    expect(await runInDurableObject(id.stub, (_o, ctx) => ctx.storage.getAlarm())).toBe(start + LIST_TTL_MS + 12 * HOUR);
  }
});

it.each([false, true])("keeps the previous SQLite recovery statements valid after restart (intermediate schema: %s)", async (intermediate) => {
  const id = creation(), rid = key(), reservationId = key();
  expect((await id.put()).status).toBe(201);
  const deadline = Date.now() + LIST_TTL_MS;
  await runInDurableObject(id.stub, (obj, ctx) => {
    if (intermediate) {
      ctx.storage.sql.exec("CREATE TABLE recovery_release (rid TEXT PRIMARY KEY, sid TEXT NOT NULL, token TEXT NOT NULL, action TEXT NOT NULL, retired_until INTEGER) WITHOUT ROWID");
      ctx.storage.sql.exec("INSERT INTO recovery_release VALUES (?, ?, ?, ?, ?)", rid, id.syncId, reservationId, "retire", deadline);
      return;
    }
    const queue = obj as unknown as { queueRecoveryLocator(sid: string, row: object, pending?: boolean): void };
    queue.queueRecoveryLocator(id.syncId, { rid, reservationId, state: "intention" }, true);
  });
  await evictDurableObject(id.stub);
  if (intermediate) {
    await id.stub.applyRetention();
    await evictDurableObject(id.stub);
  }
  await runInDurableObject(id.stub, (_o, ctx) => {
    const sql = ctx.storage.sql;
    if (intermediate) expect(sql.exec("SELECT * FROM recovery_release_deadline").one()).toEqual({ rid, retired_until: deadline });
    // Schema and writes from main's queueRecoveryLocator and drainRecoveryReleases.
    sql.exec("CREATE TABLE IF NOT EXISTS recovery_release (rid TEXT PRIMARY KEY, sid TEXT NOT NULL, token TEXT NOT NULL, action TEXT NOT NULL) WITHOUT ROWID");
    const queue = (action: string) => sql.exec("INSERT INTO recovery_release VALUES (?, ?, ?, ?) ON CONFLICT(rid) DO UPDATE SET action = CASE WHEN action = 'retire' THEN action ELSE excluded.action END", rid, id.syncId, reservationId, action);
    queue("pending"); queue("confirm"); queue("retire"); queue("confirm");
    expect(sql.exec("SELECT * FROM recovery_release").one()).toEqual({ rid, sid: id.syncId, token: reservationId, action: "retire" });
    sql.exec("DELETE FROM recovery_release WHERE rid = ?", rid);
    sql.exec("DROP TABLE recovery_release");
    if (intermediate) expect(sql.exec("SELECT * FROM recovery_release_deadline").toArray()).toEqual([]);
  });
  await evictDurableObject(id.stub);
  expect((await call("DELETE", id.path, { key: id.key, headers: { "If-Match": '"1"' } })).status).toBe(204);
});

it.each([false, true])("keeps live admissions with main's alarm and INSERT (new alarm already ran: %s)", async (ranAlarm) => {
  vi.useFakeTimers({ toFake: ["Date"] });
  const now = Date.now(), counter = limiter(`v2:new:${newList().ip}`);
  expect((await counter.creation(12, 12)).ok).toBe(true);
  vi.setSystemTime(now + 60_000);
  expect((await counter.creation(12, 12)).ok).toBe(true);
  vi.setSystemTime(now + DAY);
  if (ranAlarm) expect(await runDurableObjectAlarm(counter)).toBe(true);
  await evictDurableObject(counter);
  await runInDurableObject(counter, async (_o, ctx) => {
    const alarm = await ctx.storage.getAlarm();
    if (alarm !== null && alarm <= Date.now()) await ctx.storage.deleteAll(); // main's alarm
    const sql = ctx.storage.sql;
    const rows = sql.exec<{ id: number; time: number }>("SELECT id, time FROM creation ORDER BY time, id").toArray();
    expect(rows.filter((row) => row.time > Date.now() - DAY)).toHaveLength(1);
    const expired = rows.find((row) => row.time <= Date.now() - DAY);
    sql.exec("INSERT INTO creation VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET time = excluded.time", expired?.id ?? rows.length + 1, Date.now());
  });
  await evictDurableObject(counter);
  expect((await counter.creation(12, 2)).ok).toBe(false);
});

it.each([false, true])("keeps private debt across main's state reads and forward migration again (IPv6: %s)", async (ipv6) => {
  vi.useFakeTimers({ toFake: ["Date"] });
  const day = Math.floor(Date.now() / DAY) + 1;
  vi.setSystemTime(day * DAY + HOUR);
  const id = creation(ipv6 ? "2001:db8:20:1200::1" : undefined);
  expect((await id.put()).status).toBe(201);
  const names = [`v2:rows:${clientKey(id.ip)}`, ...(ipv6 ? [`v2:rows48:${clientKey48(id.ip)}`] : [])];
  const before = await read(id.stub);
  expect(Object.keys(before.rowReports.keys)).toEqual(["global"]);
  const pending = Object.values(before.rowReports.privateKeys) as { pending: number }[];
  expect(pending).toHaveLength(names.length);
  await evictDurableObject(id.stub);
  await runInDurableObject(id.stub, (_o, ctx) => {
    const sql = ctx.storage.sql;
    const m = JSON.parse(sql.exec<{ data: string }>("SELECT data FROM state WHERE id = 1").one().data);
    // main only routes the keys record. Its next state write preserves the rest
    // of rowReports and may add new legacy counter names with pending amounts.
    expect(Object.keys(m.rowReports.keys).filter((key) => key !== "global")).toEqual([]);
    for (const name of names) {
      m.rowReports.keys[name] = { day, remaining: 100, exhausted: false, pending: 7, checkedAt: Date.now(), reportedAt: Date.now(), usedAt: Date.now() };
    }
    sql.exec("UPDATE state SET data = ? WHERE id = 1", JSON.stringify(m));
  });
  await evictDurableObject(id.stub);
  vi.setSystemTime((day + 1) * DAY + HOUR);
  expect((await call("GET", id.path, { key: id.key })).status).toBe(200);
  for (const name of names) {
    const billed = await runInDurableObject(limiter(name), (_obj, ctx) =>
      ctx.storage.sql.exec<{ written: number }>("SELECT written FROM row_quota WHERE id = 1").one().written);
    expect(billed).toBe(pending[0]!.pending + 7);
  }
  expect(Object.keys((await read(id.stub)).rowReports.keys)).toEqual(["global"]);
});

it("settles the oldest excess report when reopening two caches from rollback", async () => {
  const id = creation(), now = Date.now(), day = Math.floor(now / DAY);
  expect((await id.put()).status).toBe(201);
  const olderNetworks = Array.from({ length: V2_ROW_REPORT_KEYS - 1 }, () => `v2:rows:${newList().ip}`);
  await edit(id.stub, (m) => {
    for (const [i, name] of olderNetworks.entries()) {
      m.rowReports.keys[name] = { day, remaining: 100, exhausted: false, pending: 7, checkedAt: now, reportedAt: now, usedAt: now - 60_000 - i };
    }
  });
  await evictDurableObject(id.stub);
  await id.stub.applyRetention();
  const reports = (await read(id.stub)).rowReports;
  expect(Object.keys(reports.keys)).toEqual(["global"]);
  expect(Object.keys(reports.privateKeys)).toHaveLength(V2_ROW_REPORT_KEYS - 1);
  expect(await runInDurableObject(limiter(olderNetworks.at(-1)!), (_o, ctx) =>
    ctx.storage.sql.exec<{ written: number }>("SELECT written FROM row_quota WHERE id = 1").one().written)).toBe(7);
});

it.each(["maintenance", "PUT", "lost reply", "lost reply across midnight"] as const)("does not bill an excess rollback report twice after %s", async (retry) => {
  vi.useFakeTimers({ toFake: ["Date"] });
  const day = Math.floor(Date.now() / DAY) + 1, now = day * DAY + HOUR;
  vi.setSystemTime(now);
  const id = creation();
  expect((await id.put()).status).toBe(201);
  const ips = Array.from({ length: V2_ROW_REPORT_KEYS }, () => newList().ip);
  const first = limiter(`v2:rows:${ips[0]}`), second = limiter(`v2:rows:${ips[1]}`);
  await first.rows(V2_CLIENT_ROWS_PER_DAY, V2_CLIENT_ROWS_PER_DAY - 30);
  await edit(id.stub, (m) => {
    for (const [index, ip] of ips.entries()) {
      m.rowReports.keys[`v2:rows:${ip}`] = {
        day, remaining: 100, exhausted: false, pending: 20,
        checkedAt: now, reportedAt: now, usedAt: now - 60_000 + index,
      };
    }
  });
  const lostReply = retry.startsWith("lost reply");
  const failing = lostReply ? first : second;
  await runInDurableObject(failing, (obj) => {
    const proto: typeof obj = Object.getPrototypeOf(obj), original = proto.rows;
    vi.spyOn(proto, "rows").mockImplementation(async function (this: typeof obj, ...args) {
      if (this !== obj || !args[1]) return original.apply(this, args);
      if (lostReply) await original.apply(this, args);
      throw new Error("Quota RPC failed");
    });
  });
  await evictDurableObject(id.stub);
  if (retry === "PUT") expect((await rowWrite(id, ips[0])).status).toBe(503);
  else {
    const maintenance = (env as unknown as { MAINTENANCE: Fetcher }).MAINTENANCE;
    const response = await maintenance.fetch("http://127.0.0.1:8791/apply-retention", {
      method: "POST", headers: { Host: "127.0.0.1:8791", "Content-Type": "application/json" },
      body: JSON.stringify({ objects: [{ className: "ListV2Object", id: id.stub.id.toString() }] }),
    });
    expect(response.status).toBe(503);
  }
  const billed = async (stub: typeof first) => runInDurableObject(stub, (_o, { storage }) =>
    storage.sql.exec<{ written: number }>("SELECT written FROM row_quota WHERE id = 1").one().written);
  expect.soft(await billed(first)).toBe(V2_CLIENT_ROWS_PER_DAY - 10);
  vi.restoreAllMocks();
  await evictDurableObject(id.stub);
  await evictDurableObject(first);
  if (!lostReply) await evictDurableObject(second);
  if (retry === "lost reply across midnight") vi.setSystemTime(now + DAY);
  if (retry !== "PUT") await id.stub.applyRetention();
  expect.soft((await rowWrite(id, ips[0])).status).toBe(200);
  expect((await first.rows(V2_CLIENT_ROWS_PER_DAY)).remaining).toBe(retry === "lost reply across midnight" ? V2_CLIENT_ROWS_PER_DAY : 10);
  expect(await billed(second)).toBe(20);
  if (retry === "lost reply across midnight") {
    vi.setSystemTime(now + 2 * DAY);
    expect(await runDurableObjectAlarm(first)).toBe(true);
    await runInDurableObject(first, async (_o, { storage }) => {
      expect(storage.sql.exec("SELECT name FROM sqlite_master WHERE name LIKE 'row_%'").toArray()).toEqual([]);
      expect(await storage.getAlarm()).toBeNull();
    });
  }
});

it("opens only today's and yesterday's reference after both warm and cold starts", async () => {
  vi.useFakeTimers({ toFake: ["Date"] });
  const today = Math.floor(Date.now() / DAY) * DAY + DAY;
  vi.setSystemTime(today);
  const scope = key(), address = new RowReportAddresses(scope), name = `v2:rows:${newList().ip}`;
  const ref = await address.reference(ns, name);
  vi.setSystemTime(today + DAY);
  expect(await address.address(ns, ref)).toBe(ns.idFromName(name).toString());
  expect(await new RowReportAddresses(scope).address(ns, ref)).toBe(ns.idFromName(name).toString());
  expect(await new RowReportAddresses(key()).address(ns, ref)).toBeNull();
  vi.setSystemTime(today + 2 * DAY);
  expect(await address.address(ns, ref)).toBeNull();
  const keeper = limiter(`v2:row-address-secret:${today / DAY}`);
  await evictDurableObject(keeper);
  expect(await keeper.rowAddressKey(today / DAY)).toBeNull();
});

it("keeps the newer key when main dispatches the older key's expiry alarm", async () => {
  vi.useFakeTimers({ toFake: ["Date"] });
  const day = Math.floor(Date.now() / DAY) + 4, scope = key(), name = `v2:rows:${newList().ip}`;
  vi.setSystemTime((day - 1) * DAY + HOUR);
  const older = await new RowReportAddresses(scope).reference(ns, name);
  vi.setSystemTime(day * DAY + HOUR);
  const newer = await new RowReportAddresses(scope).reference(ns, name);
  const dated = limiter(`v2:row-address-secret:${day - 1}`);
  const alarm = (stub: typeof dated) => runInDurableObject(stub, (_obj, ctx) => ctx.storage.getAlarm());
  const keeper = await alarm(dated) === null ? limiter("v2:row-address-secret") : dated;
  expect(await alarm(keeper)).toBe((day + 1) * DAY);
  vi.setSystemTime((day + 1) * DAY);
  await runInDurableObject(keeper, async (_obj, ctx) => {
    await ctx.storage.deleteAll(); // main's alarm
    await ctx.storage.deleteAlarm();
  });
  const reopened = new RowReportAddresses(scope);
  expect(await reopened.address(ns, older)).toBeNull();
  expect(await reopened.address(ns, newer)).toBe(ns.idFromName(name).toString());
});

it("continues writing after finding an invalid stored reference", async () => {
  const id = creation();
  expect((await id.put()).status).toBe(201);
  await edit(id.stub, (m) => {
    const source = m.rowReports.privateKeys ?? m.rowReports.keys;
    const existing = Object.keys(source).find((key) => key.startsWith("i:"))!;
    source["i:invalid"] = source[existing];
    delete source[existing];
  });
  await evictDurableObject(id.stub);
  expect((await rowWrite(id)).status).toBe(200);
  expect(JSON.stringify(await read(id.stub))).not.toContain("i:invalid");
});

it.each(["request", "maintenance"] as const)("keeps accounting-format growth out of the storage ledger on %s", async (wake) => {
  const id = creation(), day = Math.floor(Date.now() / DAY), filler = key();
  expect((await id.put()).status).toBe(201);
  await edit(id.stub, (m) => {
    m.storedBytes = V2_STORAGE_BLOCK_BYTES - 16;
    m.rowReports = { day, keys: { [`v2:rows:${id.ip}`]: {
      day, remaining: 100, exhausted: false, pending: 0, checkedAt: Date.now(), reportedAt: Date.now(), usedAt: Date.now(),
    } } };
  });
  await evictDurableObject(id.stub);
  const full = await ledger.occupancy();
  expect(await ledger.set(filler, (full.ceilingBytes - full.reservedBytes) / V2_STORAGE_BLOCK_BYTES)).toBe(true);
  try {
    if (wake === "maintenance") await id.stub.applyRetention();
    else expect((await call("GET", id.path, { key: id.key })).status).toBe(200);
    expect((await ledger.occupancy()).reservedBytes).toBe(full.ceilingBytes);
    expect(JSON.stringify(await read(id.stub))).not.toContain(id.ip);
    expect((await call("PUT", `${id.path}/common`, { key: id.key, ip: id.ip, headers: { "If-Match": '"1"' },
      body: { common: "A".repeat(4096) } })).status).toBe(503);
  } finally { await ledger.set(filler, 0); }
});

it.each(["delete", "resume"] as const)("keeps historical data readable during a cold reference-keeper outage (%s)", async (finish) => {
  vi.useFakeTimers({ toFake: ["Date"] });
  const day = Math.floor(Date.now() / DAY) + 1, id = creation();
  vi.setSystemTime(day * DAY + HOUR);
  expect((await id.put()).status).toBe(201);
  await edit(id.stub, (m) => {
    m.rowReports = { day, keys: { [`v2:rows:${id.ip}`]: {
      day, remaining: 100, exhausted: false, pending: 17, checkedAt: Date.now(), reportedAt: Date.now(), usedAt: Date.now(),
    } } };
  });
  await evictDurableObject(id.stub);
  vi.setSystemTime((day + 1) * DAY + HOUR);
  const keeper = limiter(`v2:row-address-secret:${day + 1}`);
  await runInDurableObject(keeper, (obj) => {
    vi.spyOn(Object.getPrototypeOf(obj) as typeof obj, "rowAddressKey").mockRejectedValue(new Error("Keeper unavailable"));
  });
  await evictDurableObject(keeper);
  try {
    expect((await call("GET", id.path, { key: id.key })).status).toBe(200);
    expect((await rowWrite(id)).status).toBe(503);
    expect(await runDurableObjectAlarm(id.stub)).toBe(true);
    expect(JSON.stringify(await read(id.stub))).toContain('"pending":17');
    if (finish === "delete") {
      expect((await call("DELETE", id.path, { key: id.key, headers: { "If-Match": '"1"' } })).status).toBe(204);
      expect(await read(id.stub)).toEqual({ retired: true });
    }
  } finally { vi.restoreAllMocks(); }
  if (finish === "resume") {
    await evictDurableObject(id.stub);
    expect((await rowWrite(id)).status).toBe(200);
    const written = await runInDurableObject(limiter(`v2:rows:${id.ip}`), (_o, ctx) =>
      ctx.storage.sql.exec<{ written: number }>("SELECT written FROM row_quota WHERE id = 1").one().written);
    expect(written).toBe(17);
  }
});

it("caches exhausted counters even before a new network has a persisted reference", async () => {
  const id = creation(), ip = newList().ip, counter = limiter(`v2:rows:${ip}`);
  expect((await id.put()).status).toBe(201);
  await counter.rows(V2_CLIENT_ROWS_PER_DAY, V2_CLIENT_ROWS_PER_DAY);
  let queries = 0;
  await runInDurableObject(counter, (obj) => {
    const proto: typeof obj = Object.getPrototypeOf(obj), original = proto.rows;
    vi.spyOn(proto, "rows").mockImplementation(function (this: typeof obj, ...args) {
      if (this === obj) queries++;
      return original.apply(this, args);
    });
  });
  for (let n = 0; n < 4; n++) expect((await rowWrite(id, ip)).status).toBe(429);
  expect(queries).toBe(1);
});

it("keeps an existing retirement deadline amid delayed releases", async () => {
  const registry = env.RECOVERIES_V2;
  const locator = registry.get(registry.newUniqueId());
  const active = newList(), earlier = newList(), token = key();
  const until = Date.now() + LIST_TTL_MS;
  expect(await locator.reserve(active.syncId, token)).toBe(true);
  await locator.retire(active.syncId, token, until);
  await locator.retire(earlier.syncId, key(), until - HOUR);
  expect(await runInDurableObject(locator, (_o, ctx) => ctx.storage.getAlarm())).toBe(until);
});
