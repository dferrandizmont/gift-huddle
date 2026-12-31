import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import { setTimeout as pause } from "node:timers/promises";

export function inventoryObjects(inventory) {
  if (inventory.version !== 1 || inventory.scriptName !== "gift-huddle-sync" || inventory.jurisdiction !== "eu" ||
      !/^[a-f0-9]{32}$/.test(inventory.accountId)) throw new Error("Invalid inventory metadata");
  const objects = [];
  const classes = ["ListV2Object", "RecoveryLocatorObject"];
  if (Object.hasOwn(inventory.namespaces ?? {}, "LimiterV2Object")) classes.push("LimiterV2Object");
  for (const className of classes) {
    const namespace = inventory.namespaces?.[className];
    if (!/^[a-f0-9]{32}$/.test(namespace?.namespaceId) || !Array.isArray(namespace?.ids)) throw new Error("Invalid namespace inventory");
    const seen = new Set();
    for (const id of namespace.ids) {
      if (typeof id !== "string" || !/^[a-f0-9]{64}$/.test(id) || seen.has(id)) throw new Error("Invalid or duplicate object ID");
      seen.add(id);
      objects.push({ className, id });
    }
  }
  return objects;
}

export async function run(objects, start = 0, fetcher = fetch, sleep = pause, log = console.log, { dryRun = false, inspect = false, limit } = {}) {
  if (!Number.isSafeInteger(start) || start < 0 || start > objects.length) throw new Error("Invalid start offset");
  if (inspect && (dryRun || start !== 0 || limit !== undefined)) throw new Error("Inspection requires the entire list inventory");
  if (dryRun) {
    const counts = { ListV2Object: 0, RecoveryLocatorObject: 0, LimiterV2Object: 0 };
    for (const { className } of objects) counts[className]++;
    log(`Dry run: ${objects.length} objects (${Object.entries(counts).map(([name, count]) => `${name}=${count}`).join(", ")})`);
    return;
  }
  if (inspect) objects = objects.filter(({ className }) => className === "ListV2Object");
  if (limit !== undefined && (!Number.isSafeInteger(limit) || limit < 1)) throw new Error("Invalid run limit");
  const end = limit === undefined ? objects.length : start + Math.min(limit, objects.length - start);
  const path = inspect ? "/inspect-retention" : "/apply-retention";
  let unreadable = 0;
  if (!inspect && start === end) log(`Completed ${start}/${objects.length}`);
  for (let offset = start; offset < end; offset += 20) {
    const batch = objects.slice(offset, Math.min(offset + 20, end));
    let applied = 0;
    try {
      const response = await fetcher(`http://127.0.0.1:8791${path}`, {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ objects: batch }), redirect: "error", signal: AbortSignal.timeout(120_000),
      });
      const result = await response.json();
      if (inspect) {
        if (!response.ok || result.failed || result.checked !== batch.length ||
            !Number.isSafeInteger(result.unreadable) || result.unreadable < 0 || result.unreadable > batch.length) throw new Error();
        unreadable += result.unreadable;
      } else {
        if (Number.isSafeInteger(result.applied) && result.applied >= 0 && result.applied <= batch.length) applied = result.applied;
        if (!response.ok || result.applied !== batch.length || result.failed) throw new Error();
      }
    } catch {
      if (inspect) throw new Error("Inspection incomplete. Repeat from the start using the same inventory.");
      throw new Error(`Stopped. Resume with start offset ${offset + applied} using the SAME inventory (an uncertain batch can safely be repeated).`);
    }
    if (!inspect) log(`Completed ${offset + batch.length}/${objects.length}`);
    if (offset + batch.length < end) await sleep(1000);
  }
  if (inspect) log(`Retention inspection: ${unreadable} unreadable states in ${objects.length} list objects`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const [file, ...args] = process.argv.slice(2);
    const dryRun = args.length === 1 && args[0] === "--dry-run";
    const inspect = args.length === 1 && args[0] === "--inspect";
    const offset = args[0] && /^\d+$/.test(args[0]) ? Number(args.shift()) : 0;
    const limit = args.length === 2 && args[0] === "--limit" && /^\d+$/.test(args[1]) ? Number(args[1]) : undefined;
    if (!file || (!dryRun && !inspect && args.length && limit === undefined)) {
      throw new Error("Usage: node maintenance/run-retention.mjs INVENTORY.json [--dry-run | --inspect | [START_OFFSET] [--limit N]]");
    }
    const objects = inventoryObjects(JSON.parse(await readFile(file, "utf8")));
    await run(objects, offset, undefined, undefined, undefined, { dryRun, inspect, limit });
  } catch (error) {
    // Only locally generated messages, never server exceptions or object identifiers.
    console.error(error instanceof SyntaxError ? "Invalid inventory JSON" : error.message);
    process.exitCode = 1;
  }
}
