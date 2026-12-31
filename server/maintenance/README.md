# Operator maintenance

Storage occupancy and selective purge use this same private session and are
documented in [the server README](../README.md#operator-storage-occupancy-and-selective-purge).

## Shared maintenance rules

Every route, including `GET /storage-occupancy` and `POST /inspect-retention`,
requires the exact `Host: 127.0.0.1:8791` and rejects any `Origin` header.
Run the CLI against the configured loopback address and port.

Selective purge requires at least 30 days of inactivity. Windows starting
before the 2026-11-20 UTC release cutoff, including `1970-01-01`, require
`--include-legacy` at preview and again at apply. The flag allows lists
without a recorded creation timestamp to be considered. The CLI previews
by default and requires `--apply` to retire any reviewed candidates.
Lists with any recovery record that has yet to be retired are excluded.
Each plan shows `storedBytes`, `hasRecovery` (always `false`), and
`pendingInvites` (the count of unexpired invitations awaiting approval).
The list rechecks these fields and recovery eligibility under its lock before
retirement. Generate a fresh preview for plans made before these fields were
added.

The 30-day minimum can retire a family's server-side list when they use one
mobile and open the app only on special dates. Their local data is not deleted,
but that server list is removed and sync ends. Prefer purge windows of 120 days
or more unless storage occupancy is above 50% and a shorter window is needed.

`wrangler dev --remote` may rewrite the `Host` header sent to the maintenance
Worker. If the exact loopback `Host` check then returns 403, document the issue;
do not relax the host control.

## One-time retention sweep

Run **once after deploying the sync Worker with `applyRetention()`**. Nothing
here has been run against production. No application route, cron, new Durable
Object namespace or migration is added. Do not publish a maintenance route.

`wrangler.toml` binds only existing classes in `gift-huddle-sync`.
The sweep selects each namespace with `.jurisdiction("eu")` before `idFromString`;
these are **Durable Object IDs from the API**, not sync IDs/recovery IDs and not
names to pass to `idFromName`. Wrong namespace/jurisdiction IDs are rejected by
the platform. The maintenance HTTP handler belongs only to this separate
unrouted Worker, used through the operator's authenticated remote dev session.
The sync service exposes no HTTP route for the sweep.

## Effect and limits

- Old undated list retirement markers receive a fixed deadline of wake time +
  400 days. Dated markers keep their deadline, even if the alarm was missing.
  Expired markers are erased; lists are never revived.
- Retired recovery locators are rebuilt with only state and retention deadlines.
  Old undated ones get the same 400 days; dated ones keep their deadline.
- Old revoked writers that still have encrypted secret-gift blocks receive a
  fixed 30-day grace from this wake. Existing graces are never extended.
- Live list alarms use the original activity and fixed invitation deadlines.
  When old metadata rounded the list's hour down, the sweep recovers the
  already-recorded activity hour. It issues no client request, writes no new
  activity, sends no notification and drains no live release queue. The list
  alarm performs ordinary expiry. The sweep itself never retires a list with
  live metadata. **A state row the Worker cannot read is retired and its
  server-side content is erased.** The retirement marker stays for 400 days.
- Historical network references are moved out of the legacy report queue.
  Expired or unreadable sealed references are removed. A failed quota service
  leaves unsettled reports available for retry on the next alarm or request.
- Current objects retain their data and deadlines; empty objects stay empty.
  Repeating any call after a timeout is safe. Normal alarms perform the later
  deletion. New objects created after the inventory already use current rules.

## Maintainer's exact procedure

Use a trusted terminal. Keep the inventory outside this checkout and shared
folders; it contains object identifiers, never credentials or ciphertext. Use a
private directory/Windows ACL (POSIX output mode is 0600). Do not paste tokens
into commands, files, terminal output or tickets.

1. Deploy the reviewed `gift-huddle-sync` version through the normal authorized
   release procedure. Confirm the account and the **existing namespace IDs** for
   `ListV2Object` and `RecoveryLocatorObject` in that script. Include
   `LimiterV2Object` to sweep historical daily IP counters. Do not use a preview,
   v1 or another account's namespace. Use the remote dev session in step 4
   for maintenance. The only maintenance deployment is the authorized,
   unrouted Worker in the fallback procedure below.
2. The maintainer supplies `CLOUDFLARE_API_TOKEN` in the process environment through
   their usual secure mechanism. Listing needs account-scoped Workers Scripts
   read access. From `server/`, run with the applicable IDs and a private
   absolute output path:

   ```sh
   node scripts/list-do-objects.mjs ACCOUNT_ID LISTS_NAMESPACE_ID RECOVERIES_NAMESPACE_ID /private/path/retention-objects.json LIMITERS_NAMESPACE_ID
   ```

   This uses only paginated `GET /accounts/:account/workers/durable_objects/namespaces/:ns/objects`
   with `limit=1000` and `result_info.cursors.after` (also accepts the legacy
   `result_info.cursor`). It includes objects without stored data, deduplicates
   IDs and detects a repeating cursor. The final limiter ID is optional for
   older inventories and sweeps limited to lists and recovery locators.
   There are no automatic retries. All
   listings must finish before output is created; an existing file is never
   overwritten. On failure, fix API access/network first and choose a new output
   path if a file was partially written by the filesystem. No sweep has started.
3. Before opening the listener, run the local count.

   ```sh
   node maintenance/run-retention.mjs /private/path/retention-objects.json --dry-run
   ```

   Expect `Dry run: N objects (ListV2Object=L, RecoveryLocatorObject=R, LimiterV2Object=I)`.
   The command reads the inventory and prints counts. It opens no connection
   and writes no file. Match the counts and namespace IDs to the intended
   account, script and EU jurisdiction. Keep the file unchanged for the rest
   of the run. The inventory is a read-only enumeration taken at one point
   during ongoing operation.
4. Authenticate Wrangler for the same account using the maintainer's normal secure
   mechanism (a read-only listing token alone cannot create a remote dev
   session). From `server/`, start this separate Worker:

   ```sh
   pnpm exec wrangler dev --config maintenance/wrangler.toml --remote --ip 127.0.0.1 --port 8791
   ```

   Expect Wrangler to listen on `127.0.0.1:8791` with the four external
   bindings. From the second terminal, check the read-only ledger route:

   ```sh
   curl --fail-with-body http://127.0.0.1:8791/storage-occupancy
   ```

   Expect HTTP 200 and JSON with `reservedBytes`, `ceilingBytes`, `percent`
   and `alert`. If it fails, stop and follow the fallback below.
   No token is a Worker variable or request body. Keep Wrangler's authenticated
   preview/session credentials private. `workers_dev=false`,
   `preview_urls=false`, empty routes and no scheduled trigger prevent a
   published maintenance endpoint. The fallback keeps the relay local and
   deploys only the unrouted maintenance Worker.

   For the rehearsal, count unreadable list states before applying any item.

   ```sh
   node maintenance/run-retention.mjs /private/path/retention-objects.json --inspect
   ```

   Expect `Retention inspection: U unreadable states in L list objects`.
   The command uses the same inventory and listener, sends only list IDs,
   and reads state without touching data, counters, activity or alarms.
   The count covers list rows this version cannot read. It excludes empty
   objects and retirement markers, old or current. The sweep keeps the
   content of those rows, but an ordinary request or alarm still retires
   them. Record the count and investigate anything other than 0 before
   step 5. The inventory and inspection can differ from the
   eventual sweep as requests and alarms continue to run.
5. From `server/` in the second terminal, apply a single item first. For an
   empty inventory skip directly to completion.

   ```sh
   node maintenance/run-retention.mjs /private/path/retention-objects.json 0 --limit 1
   ```

   Expect `Completed 1/N`. Continue from offset 1.

   ```sh
   node maintenance/run-retention.mjs /private/path/retention-objects.json 1
   ```

   The entire inventory is validated before the first request. Each request
   contains at most 20 IDs. RPCs run sequentially with 250 ms between groups of
   five; the local invoker waits one second between requests. Counts/offsets
   alone are printed, never IDs or remote exceptions. Other paths/methods,
   non-JSON requests, oversized bodies and invalid batches are rejected. There
   is no CORS handler. The invoker only contacts `127.0.0.1:8791`.
6. To pause, press Ctrl+C in the runner terminal. Use the last `Completed X/N`
   as the next offset, or 0 if no batch completed. If the runner reports
   `Stopped. Resume with start offset X`, use that offset. After addressing
   the failure, reuse the **same unchanged inventory**.

   ```sh
   node maintenance/run-retention.mjs /private/path/retention-objects.json START_OFFSET
   ```

   Offset order is lists, recovery locators, then limiters, keeping the order
   from the inventory in each group. If the response was lost, the offset points to the start of the uncertain
   batch, so some calls repeat without extending any deadline. Offset 0 also
   safely repeats the entire sweep. Do not regenerate/reorder the inventory
   when resuming. Record the final `Completed N/N` count in the release record
   (an empty inventory needs no RPC). This records RPC completion, not that all
   30/400-day alarms have already fired.
7. Stop the dev session with Ctrl+C, remove the token from the terminal's
   environment using the maintainer's secure mechanism, and delete the private
   inventory when the completion record has been retained. Leave no background
   dev process. Nothing needs disabling in the production sync Worker.

## Wrangler compatibility and verification

The repository pins **Wrangler 4.159.0**. Its external DO bindings support
`script_name`; native DO RPC is available at compatibility date 2026-10-01.
`test/retention.test.ts` calls the actual maintenance Worker in a separate
workerd isolate with bindings to the application's classes and exercises both
RPCs by enumerated ID. It also tests legacy/no-alarm rows, deadlines,
minimization, idempotence, current/empty objects, batch validation, pauses and
partial failure. Workerd's lack of EU jurisdiction storage is adapted only in
test code; production never falls back to an unrestricted namespace.

This verifies cross-script RPC locally, **not a live Cloudflare remote dev
session**. Plain `wrangler dev --local` does not operate on production objects;
in this pinned version the DO binding schema does not accept `remote=true`.
Do not silently replace `--remote` with local mode or add that flag to bindings.
If remote preview rewrites the host or rejects the external DO calls, stop it
with Ctrl+C and retain the inventory and offset. With explicit operational
authorization, deploy this same **unrouted** Worker and reach it through a
remote service binding from a local-only relay. External DO RPC then runs in
the normal deployed runtime. The sync service and DOs gain no new routes.

1. Deploy the unrouted Worker from `server/`.

   ```sh
   pnpm exec wrangler deploy --config maintenance/wrangler.toml
   ```

   Expect `gift-huddle-retention-maintenance` in the same account with the
   four external bindings and no HTTP triggers. If it has an older route in
   the account, stop before invoking it.
2. In a private scratch directory outside the checkout, create these two files.
   The relay requires a local request and forwards to a fixed host and private
   service binding.

   `relay.toml`

   ```toml
   name = "gift-huddle-retention-relay"
   main = "relay.mjs"
   compatibility_date = "2026-10-01"
   workers_dev = false
   preview_urls = false
   routes = []

   [[services]]
   binding = "MAINTENANCE"
   service = "gift-huddle-retention-maintenance"
   remote = true
   ```

   `relay.mjs`

   ```js
   export default {
     fetch(request, env) {
       const host = "127.0.0.1:8791";
       if (request.headers.get("Host") !== host || request.headers.has("Origin")) {
         return new Response(null, { status: 403 });
       }
       const headers = new Headers(request.headers);
       headers.set("Host", host);
       return env.MAINTENANCE.fetch(new Request(
         `http://${host}${new URL(request.url).pathname}`,
         { method: request.method, headers, body: request.body, redirect: "error" },
       ));
     },
   };
   ```

3. Start the relay from `server/` and check its ledger access.

   ```sh
   pnpm exec wrangler dev --config /private/path/relay.toml --ip 127.0.0.1 --port 8791
   curl --fail-with-body http://127.0.0.1:8791/storage-occupancy
   ```

   Run `curl` in the second terminal. Expect the same HTTP 200 and ledger
   fields. Here `remote = true` belongs to the **service** binding. The relay
   stays in local dev. Stop if the ledger check fails. Resume with the same
   inventory and offset from step 6. Run `--inspect` to check the read-only
   list RPC or repeat the rehearsal. Use `--limit 1` first when applying.
4. At `Completed N/N`, stop the relay and remove the temporary deployed Worker.

   ```sh
   pnpm exec wrangler delete --config maintenance/wrangler.toml --name gift-huddle-retention-maintenance
   ```

   Expect confirmation for that exact Worker. Remove the relay files and
   follow step 7 for the inventory. Neither remote procedure has been exercised
   against Cloudflare in this checkout.

## Rollback and local checks

The previous Worker on `main` can reopen the four-column recovery queue and
the compact admission counters. If an intermediate Worker had written the
five-column queue or armed the first admission's expiry, finish the sweep
before rolling back so dormant objects receive those repairs. On `main`,
sealed list reports remain separate from its counter names. Return to this
version while the keys are still valid to settle those reports. Writes on
`main` can record network addresses again and the next sweep or request on
this version migrates them.

Run the local checks from `server/`.

```sh
pnpm exec vitest run test/retention.test.ts
node --test scripts/maintenance.spec.mjs
pnpm typecheck
```
