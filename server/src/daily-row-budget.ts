export const ROW_DAY_MS = 86_400_000;
export const rowDay = () => Math.floor(Date.now() / ROW_DAY_MS);
export const rowRetryAfter = () => Math.min(3600, Math.max(1, Math.ceil(((rowDay() + 1) * ROW_DAY_MS - Date.now()) / 1000)));

export type RowStatus = { day: number; remaining: number; exhausted: boolean };
export type RowMigrationCharge = { id: string; day: number };
export type RowReport = RowStatus & { pending: number; checkedAt: number; reportedAt: number; usedAt: number; migrationCharge?: RowMigrationCharge };
export type RowReports = { day: number; keys: Record<string, RowReport> };
export type StoredRowReports = RowReports & { privateKeys?: RowReports["keys"] };

// main walks every entry in keys as a counter name. It preserves the other
// fields when saving its own reports, so sealed addresses stay out of that loop.
export function unpackRowReports(reports: StoredRowReports | undefined): RowReports | undefined {
  if (!reports) return;
  return { day: reports.day, keys: { ...reports.privateKeys, ...reports.keys } };
}

export function packRowReports(reports: RowReports): StoredRowReports {
  const keys: RowReports["keys"] = {}, privateKeys: RowReports["keys"] = {};
  for (const [reference, entry] of Object.entries(reports.keys)) {
    (reference.startsWith("i:") || reference.startsWith("w:") ? privateKeys : keys)[reference] = entry;
  }
  return Object.keys(privateKeys).length ? { day: reports.day, keys, privateKeys } : { day: reports.day, keys };
}

/** Queries never create a schema or write a row. Reports charge actual rows,
 * including an admitted mutation that crosses the daily limit. */
export function dailyRows(storage: DurableObjectStorage, limit: number, amount = 0, day = rowDay(), migration?: RowMigrationCharge): RowStatus {
  if (!Number.isSafeInteger(amount) || amount < 0) throw new Error("Invalid row report");
  const sql = storage.sql;
  const exists = sql.exec("SELECT 1 FROM sqlite_master WHERE name = 'row_quota'").toArray().length > 0;
  if (!exists && !amount) return { day, remaining: limit, exhausted: false };
  if (!exists) sql.exec("CREATE TABLE row_quota (id INTEGER PRIMARY KEY, day INTEGER NOT NULL, written INTEGER NOT NULL)");
  return storage.transactionSync(() => {
    const row = sql.exec<{ day: number; written: number }>("SELECT day, written FROM row_quota WHERE id = 1").toArray()[0];
    if (amount && migration) {
      sql.exec("CREATE TABLE IF NOT EXISTS row_migration_receipt (id TEXT PRIMARY KEY, day INTEGER NOT NULL) WITHOUT ROWID");
      if (!sql.exec("INSERT OR IGNORE INTO row_migration_receipt VALUES (?, ?)", migration.id, migration.day).rowsWritten) amount = 0;
    }
    const written = (row?.day === day ? row.written : 0) + amount;
    if (amount) sql.exec("INSERT INTO row_quota VALUES (1, ?, ?) ON CONFLICT(id) DO UPDATE SET day = excluded.day, written = excluded.written", day, written);
    return { day, remaining: Math.max(0, limit - written), exhausted: written >= limit };
  });
}
