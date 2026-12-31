import { DurableObject } from "cloudflare:workers";
import type { Env } from "./env";
import { dailyRows, ROW_DAY_MS, rowDay, type RowMigrationCharge } from "./daily-row-budget";

export type RowAddressSecret = { day: number; raw: Uint8Array<ArrayBuffer>; legacy?: true };
const ROW_ADDRESS_KEY = "rowAddressKey";
const LEGACY_ROW_ADDRESS_KEY = "rowAddressSecret";

/** Synchronous SQLite decision: concurrent calls cannot spend the same token. */
export class LimiterV2Object extends DurableObject<Env> {
  private rowAlarmDay?: number;

  /** One independent object per UTC day. main's alarm can erase only that key. */
  async rowAddressKey(day: number | null): Promise<RowAddressSecret | null> {
    return this.ctx.blockConcurrencyWhile(async () => {
      const saved = await this.retainAddressKey();
      if (saved) return (day === null ? saved.legacy : saved.day === day && !saved.legacy) ? saved : null;
      if (day !== rowDay()) return null;
      const key = { day, raw: crypto.getRandomValues(new Uint8Array(32)) };
      await this.storeAddressKey(key);
      return key;
    });
  }

  private async storeAddressKey(key: RowAddressSecret): Promise<void> {
    const storage = this.ctx.storage;
    await storage.setAlarm((key.day + 2) * ROW_DAY_MS);
    storage.transactionSync(() => {
      storage.kv.put(ROW_ADDRESS_KEY, key);
      if (key.legacy) storage.kv.delete(LEGACY_ROW_ADDRESS_KEY);
    });
  }

  private async retainAddressKey(): Promise<RowAddressSecret | null> {
    const storage = this.ctx.storage, day = rowDay();
    const saved = storage.kv.get<RowAddressSecret>(ROW_ADDRESS_KEY);
    if (saved) {
      if (saved.day > day) return null;
      if (saved.day < day - 1) {
        await storage.deleteAll();
        await storage.deleteAlarm();
        return null;
      }
      const expiry = (saved.day + 2) * ROW_DAY_MS;
      if (await storage.getAlarm() !== expiry) await storage.setAlarm(expiry);
      return saved;
    }
    const legacy = storage.kv.get<Uint8Array<ArrayBuffer>>(LEGACY_ROW_ADDRESS_KEY);
    if (!legacy) return null;
    // The undated key from the intermediate Worker receives one transition day.
    const key = { day: day - 1, raw: legacy, legacy: true } as const;
    await this.storeAddressKey(key);
    return key;
  }

  async rows(limit: number, amount = 0, migration?: RowMigrationCharge) {
    return this.ctx.blockConcurrencyWhile(async () => {
      const day = rowDay();
      if (migration && migration.day < day - 1) amount = 0;
      const migrationDay = amount > 0 ? migration?.day : undefined;
      if (day !== this.rowAlarmDay || migrationDay !== undefined) {
        await this.maintainDailyRows(day, amount > 0, false, migrationDay);
      }
      return dailyRows(this.ctx.storage, limit, amount, day, migration);
    });
  }

  /** Backfill alarms and remove expired rows during the local retention sweep. */
  async applyRetention(): Promise<void> {
    await this.ctx.blockConcurrencyWhile(async () => {
      if (this.hasAddressKey()) { await this.retainAddressKey(); return; }
      if (!await this.maintainDailyRows(rowDay())) await this.maintainCreation(Date.now());
    });
  }

  private hasAddressKey(): boolean {
    const kv = this.ctx.storage.kv;
    return kv.get(ROW_ADDRESS_KEY) !== undefined || kv.get(LEGACY_ROW_ADDRESS_KEY) !== undefined;
  }

  private async maintainDailyRows(day: number, charge = false, inAlarm = false, migrationDay?: number): Promise<boolean> {
    const storage = this.ctx.storage, sql = storage.sql;
    const exists = sql.exec("SELECT 1 FROM sqlite_master WHERE name = 'row_quota'").toArray().length > 0;
    const saved = exists ? sql.exec<{ day: number }>("SELECT day FROM row_quota WHERE id = 1").toArray()[0] : undefined;
    let receiptDay = migrationDay ?? -Infinity;
    if (sql.exec("SELECT 1 FROM sqlite_master WHERE name = 'row_migration_receipt'").toArray().length) {
      sql.exec("DELETE FROM row_migration_receipt WHERE day < ?", day - 1);
      const latest = sql.exec<{ day: number | null }>("SELECT MAX(day) AS day FROM row_migration_receipt").one().day;
      receiptDay = Math.max(receiptDay, latest ?? -Infinity);
    }
    // Keep an idempotency receipt until the sealed reference has expired. An
    // older Worker's alarm clears the entire object, so it must also wait.
    const alarmDay = Math.max(charge ? day : -Infinity, saved?.day ?? -Infinity, receiptDay + 1);
    if (alarmDay >= day) {
      const expiry = (alarmDay + 1) * ROW_DAY_MS;
      // Arm before creating the first row. If interrupted here, the alarm
      // simply finds an empty object. Rearm an early/in-flight alarm.
      if (inAlarm || await storage.getAlarm() !== expiry) await storage.setAlarm(expiry);
      this.rowAlarmDay = day;
    } else if (exists) {
      await storage.deleteAll();
      await storage.deleteAlarm();
      this.rowAlarmDay = undefined;
    }
    return exists;
  }
  async hit(limit: number, windowMs: number): Promise<{ ok: boolean; retryAfter: number }> {
    const sql = this.ctx.storage.sql;
    sql.exec("CREATE TABLE IF NOT EXISTS quota (id INTEGER PRIMARY KEY, start INTEGER, count INTEGER)");
    const now = Date.now();
    let w = sql.exec<{ start: number; count: number }>("SELECT start, count FROM quota WHERE id = 1").toArray()[0];
    const fresh = !w || now - w.start >= windowMs;
    if (fresh) w = { start: now, count: 0 };
    if (w!.count >= limit) return { ok: false, retryAfter: Math.max(1, Math.ceil((w!.start + windowMs - now) / 1000)) };
    sql.exec("INSERT OR REPLACE INTO quota VALUES (1, ?, ?)", w!.start, w!.count + 1);
    if (fresh) await this.ctx.storage.setAlarm(now + windowMs);
    return { ok: true, retryAfter: 0 };
  }
  async creation(hourly: number, daily: number, queryOnly = false): Promise<{ ok: boolean; retryAfter: number }> {
    return this.ctx.blockConcurrencyWhile(async () => {
      const storage = this.ctx.storage, sql = storage.sql, now = Date.now();
      if (queryOnly) {
        if (!sql.exec("SELECT 1 FROM sqlite_master WHERE name = 'creation'").toArray().length) return { ok: true, retryAfter: 0 };
      } else {
        sql.exec("CREATE TABLE IF NOT EXISTS creation (id INTEGER PRIMARY KEY, time INTEGER NOT NULL)");
      }
      const rows = sql.exec<{ id: number; time: number }>("SELECT id, time FROM creation ORDER BY time, id").toArray();
      const recent = rows.filter((r) => r.time > now - ROW_DAY_MS), hour = recent.filter((r) => r.time > now - 3600000);
      const until = Math.max(recent.length >= daily ? recent[0]!.time + ROW_DAY_MS : 0, hour.length >= hourly ? hour[0]!.time + 3600000 : 0);
      const decision = until > now
        ? { ok: false, retryAfter: Math.min(3600, Math.max(1, Math.ceil((until - now) / 1000))) }
        : { ok: true, retryAfter: 0 };
      if (queryOnly) return decision;
      const next = Math.max(recent.at(-1)?.time ?? 0, decision.ok ? now : 0) + ROW_DAY_MS;
      if (await storage.getAlarm() !== next) await storage.setAlarm(next);
      this.compactCreation(recent, recent.length !== rows.length);
      if (decision.ok) sql.exec("INSERT INTO creation VALUES (?, ?)", recent.length + 1, now);
      return decision;
    });
  }

  private async maintainCreation(now: number): Promise<boolean> {
    const storage = this.ctx.storage, sql = storage.sql;
    if (!sql.exec("SELECT 1 FROM sqlite_master WHERE name = 'creation'").toArray().length) return false;
    const rows = sql.exec<{ id: number; time: number }>("SELECT id, time FROM creation ORDER BY time, id").toArray();
    const next = (rows.at(-1)?.time ?? 0) + ROW_DAY_MS;
    if (next <= now) {
      await storage.deleteAll();
      await storage.deleteAlarm();
    } else {
      // main's alarm clears the whole object and its INSERT uses rows.length + 1.
      // Keep consecutive IDs and only arm for the last admission's expiry.
      if (await storage.getAlarm() !== next) await storage.setAlarm(next);
      const recent = rows.filter((row) => row.time > now - ROW_DAY_MS);
      this.compactCreation(recent, recent.length !== rows.length);
    }
    return true;
  }

  private compactCreation(rows: { id: number; time: number }[], prune = false): void {
    if (!prune && rows.every((row) => row.id >= 1 && row.id <= rows.length)) return;
    const storage = this.ctx.storage;
    storage.transactionSync(() => {
      storage.sql.exec("DELETE FROM creation");
      for (const [index, row] of rows.entries()) {
        row.id = index + 1;
        storage.sql.exec("INSERT INTO creation VALUES (?, ?)", row.id, row.time);
      }
    });
  }

  override async alarm(): Promise<void> {
    await this.ctx.blockConcurrencyWhile(async () => {
      if (this.hasAddressKey()) { await this.retainAddressKey(); return; }
      if (await this.maintainDailyRows(rowDay(), false, true)) return;
      if (!await this.maintainCreation(Date.now())) await this.ctx.storage.deleteAll();
    });
  }
}
