import { describe, expect, it } from "vitest";
import { env } from "cloudflare:workers";
import { evictDurableObject, runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { b64u, call, json, newList, rand } from "./helpers";
import { decodeB64Url, sha256 } from "../src/encoding";
import { V2_GLOBAL_STORAGE_CEILING_BYTES, V2_MAX_MIGRATION_INVENTORY_BYTES, V2_STORAGE_BLOCK_BYTES } from "../src/limits";
import { canonicalJson, localMigrationDescriptor, migrationDigest, migrationSourceId,
  type MigrationInventory, type MigrationRequest, type MigrationRow } from "../src/v2-contract";

const utf8 = new TextEncoder();
const hash = "ab".repeat(32);
const signedMessage = (domain: string, value: object) => new Uint8Array(utf8.encode(`${domain}\0${canonicalJson(value)}`));
const fakeRg = (format: number, header: object, tail = 32) => {
  const aad = utf8.encode(canonicalJson(header));
  const bytes = new Uint8Array(5 + aad.length + tail);
  bytes.set([0x52, 0x47, format, aad.length >> 8, aad.length & 255]);
  bytes.set(aad, 5);
  return b64u(bytes);
};
const slot = (writer: string, revision: number, fill = 0, person = "nora") => {
  const ids = ["family", person, writer].map((s) => utf8.encode(s));
  const bytes = new Uint8Array(33 + ids.reduce((n, id) => n + 1 + id.length, 0) + 128 * 1024 + 92);
  bytes.set([0x47, 0x48, 0x53, 2]);
  new DataView(bytes.buffer).setUint32(12, revision);
  let at = 33;
  for (const id of ids) {
    bytes[at++] = id.length;
    bytes.set(id, at);
    at += id.length;
  }
  bytes[bytes.length - 1] = fill;
  return b64u(bytes);
};

async function actor(device: string, person: string, web = false) {
  const keys = await crypto.subtle.generateKey("Ed25519", true, ["sign", "verify"]) as CryptoKeyPair;
  const key = b64u(rand(32));
  const publicKey = b64u(new Uint8Array(await crypto.subtle.exportKey("raw", keys.publicKey) as ArrayBuffer));
  const x = b64u(rand(32));
  const sign = async (data: Uint8Array<ArrayBuffer>) => new Uint8Array(await crypto.subtle.sign("Ed25519", keys.privateKey, data));
  const makeRecord = async (n: number, nextPerson = person) => {
    const fields = { d: device, e: publicKey, l: "family", n, p: nextPerson, v: 2, x, ...(web ? { k: "web" } : {}) };
    const message = signedMessage("gift-huddle-device-v2", fields);
    const sig = await sign(message);
    return { record: { ...fields, sig: b64u(sig) }, digest: b64u(await sha256(Uint8Array.from([...message, ...sig]))) };
  };
  return { device, key, web, sign, makeRecord, ...await makeRecord(1) };
}
type Actor = Awaited<ReturnType<typeof actor>>;
async function declaration(by: Actor, target: Actor, kind: "vouch" | "revoke" = "vouch") {
  const fields = { br: by.digest, by: by.device, d: target.device, l: "family", v: 2,
    ...(kind === "vouch" ? { r: target.digest } : {}) };
  return { ...fields, sig: b64u(await by.sign(signedMessage(`gift-huddle-${kind}-v2`, fields))) };
}
type Manifest = {
  closed: boolean;
  common: MigrationRow | null;
  slots: MigrationRow[];
  cancelledInboxes: MigrationRow[];
  inventories: { inventory: MigrationInventory; sig: string; stale: boolean }[];
  requests: MigrationRequest[];
};

async function setup(...guests: Actor[]) {
  const host = await actor("aritz", "nora");
  const id = newList();
  const path = `/v2/lists/${id.syncId}`;
  const common = fakeRg(1, { at: "0", from: host.device, kind: "family", l: "family", v: 1 });
  let version = 0;
  const registry = { v: 2, l: "family", records: [host, ...guests].map((a) => a.record),
    vouches: await Promise.all(guests.map((a) => declaration(host, a))),
    revocations: [] as Awaited<ReturnType<typeof declaration>>[] };
  const snapshot = { common, registry, keyPackages: [], slots: [] as unknown[] };
  const request = (method: string, suffix: string, who = host, body?: unknown, match = version) =>
    call(method, path + suffix, { key: who.key, ip: id.ip, body, headers: { "If-Match": `"${match}"` } });
  const ok = async (res: Response, status = 200) => {
    expect(res.status, res.status === status ? undefined : await res.clone().text()).toBe(status);
    version = Number(res.headers.get("ETag")!.slice(1, -1));
    return json(res);
  };
  await ok(await request("PUT", "", host, { ...snapshot, deviceId: host.device }), 201);
  const approve = async (guest: Actor, withCheckpoint = false) => {
    const invite = await call("POST", path + "/invites", { key: host.key, body: { offer: { v: 2, host: { d: host.device }, c: b64u(rand(32)) } } });
    expect(invite.status).toBe(201);
    const { inviteId } = await json<{ inviteId: string }>(invite);
    const scoped = `/invites/${inviteId}`;
    const publicPath = `/v2${scoped}`;
    const answer = { v: 2, guest: guest.record, vouch: {} };
    expect((await call("POST", publicPath + "/answer", { body: {
      answer, serviceCredentialVerifier: b64u(await sha256(decodeB64Url(guest.key, 32)!)),
    } })).status).toBe(201);
    expect((await request("POST", scoped + "/reveal", host, { reveal: { v: 2, n: b64u(rand(32)) } })).status).toBe(200);
    const checkpointHash = async (part: string, text: string) =>
      b64u(await sha256(utf8.encode(`gift-huddle-pairing-checkpoint-${part}-v1\0${text}`)));
    const checkpoint = withCheckpoint ? {
      common: await checkpointHash("common", common),
      registry: await checkpointHash("registry", canonicalJson(registry)),
    } : undefined;
    await ok(await request("POST", scoped + "/approve", host, { package: { c: "opaque" }, role: guest.web ? "web" : "device", checkpoint }));
    return publicPath;
  };
  for (const guest of guests) {
    const publicPath = await approve(guest);
    expect((await call("DELETE", publicPath + "/checkpoint", { key: guest.key })).status).toBe(204);
    version = (await json<{ version: number }>(await request("GET", ""))).version;
  }
  const announce = async (who = host) => ok(await request("POST", "/capability", who, { commonFormat: 4 }));
  const inventory = async (who = host, revision = 1, entries: MigrationInventory["entries"] = []) => {
    const value: MigrationInventory = { v: 1, listId: "family", syncId: id.syncId, owner: who.device, ownerRecord: who.digest, revision, entries };
    return { inventory: value, sig: b64u(await who.sign(signedMessage("gift-huddle-legacy-inventory-v1", value))) };
  };
  const read = async (who = host) => {
    const res = await request("GET", "/migration", who);
    expect(res.status).toBe(200);
    expect(res.headers.get("ETag")).toBe(`"${version}"`);
    return json<Manifest>(res);
  };
  const assign = (source: Pick<MigrationRow, "sourceId" | "descriptor">, to: Actor, by = host) =>
    request("PUT", `/migration/requests/${source.sourceId}`, by, {
      sourceRevision: source.descriptor.revision, sourceSha256: source.descriptor.sha256, assignedTo: to.device, assignedRecord: to.digest,
    });
  const contribution = async (asked: MigrationRequest, who: Actor, ciphertextBytes = 17) => {
    const aad = utf8.encode(canonicalJson({ l: "family", sid: id.syncId, requestId: asked.requestId,
      sourceId: asked.sourceId, sourceRevision: asked.descriptor.revision, sourceSha256: asked.descriptor.sha256,
      from: who.device, fromRecord: who.digest, m: 0, kid: null, v: 1 }));
    const nonce = rand(12);
    const ct = new Uint8Array(ciphertextBytes);
    const domain = utf8.encode("gift-huddle-legacy-source-v1\0");
    const message = new Uint8Array(domain.length + aad.length + nonce.length + ct.length);
    message.set(domain); message.set(aad, domain.length); message.set(nonce, domain.length + aad.length);
    message.set(ct, domain.length + aad.length + nonce.length);
    return { aad: b64u(aad), nonce: b64u(nonce), ct: b64u(ct), sig: b64u(await who.sign(message)) };
  };
  const cut = (declare = true, tail?: number, match = version, who = host) =>
    request("PUT", "", who, { ...snapshot, common: fakeRg(4, { l: "family", m: 0, r: 1, s: "family", sid: id.syncId, v: 4, w: who.device }, tail),
      minCommonFormat: 4, ...(declare ? { migrationCoverage: `"${match}"` } : {}) }, match);
  return { id, path, host, get version() { return version; }, snapshot, registry, request, ok, approve, announce, inventory, read, assign, contribution, cut };
}

async function fails(res: Response, status: number, code: string) {
  expect(res.status, res.status === status ? undefined : await res.clone().text()).toBe(status);
  expect(await json(res)).toEqual({ error: code });
}

describe("legacy migration", () => {
  it("reports self-departure only to the credential that completed it", async () => {
    const departing = await actor("nora", "nora");
    const removed = await actor("leo", "leo");
    const h = await setup(departing, removed);
    await h.ok(await h.request("POST", "/revoke", departing, { deviceId: departing.device }));
    await h.ok(await h.request("POST", "/revoke", h.host, { deviceId: removed.device }));

    const receipt = await h.request("GET", "/migration", departing);
    expect(receipt.headers.get("X-GH-Self-Departure")).toBe("1");
    await fails(receipt, 403, "revoked");
    const refused = await h.request("GET", "/migration", removed);
    expect(refused.headers.get("X-GH-Self-Departure")).toBe("0");
    await fails(refused, 403, "revoked");
  });

  it.each([false, true])("can cut after approved invitations expire without acknowledgements (checkpoint: %s)", async (withCheckpoint) => {
    const installed = await actor("nora", "nora");
    const uncollected = await actor("leo", "leo");
    const h = await setup();
    for (const guest of [installed, uncollected]) {
      h.registry.records.push(guest.record);
      h.registry.vouches.push(await declaration(h.host, guest));
    }
    await h.ok(await h.request("PUT", "", h.host, h.snapshot));
    const collected = await h.approve(installed, withCheckpoint);
    const incomplete = await h.approve(uncollected, withCheckpoint);
    await h.announce();
    const before = h.version;
    await h.announce(uncollected);
    expect(h.version).toBe(before);
    expect((await call("GET", collected + "/result", { key: installed.key })).status).toBe(200);
    if (withCheckpoint) {
      expect((await call("GET", incomplete + "/result", { key: uncollected.key })).status).toBe(200);
      await h.announce(uncollected);
      expect(h.version).toBe(before);
      const downloaded = await call("GET", collected + "/checkpoint", { key: installed.key });
      expect(downloaded.status).toBe(200);
    }
    await fails(await h.cut(), 409, "common_format_unannounced");

    const ns = env.LISTS_V2.jurisdiction("eu");
    const stub = ns.get(ns.idFromName(h.id.syncId));
    await runInDurableObject(stub, (_object, state) => {
      state.storage.sql.exec("UPDATE invite SET expires_at = ?", Date.now() - 1);
    });
    expect(await runDurableObjectAlarm(stub)).toBe(true);
    expect((await call("DELETE", collected + "/checkpoint", { key: installed.key })).status).toBe(404);
    await fails(await h.cut(), 412, "precondition_failed");
    await h.ok(await h.request("GET", ""));
    expect(h.version).toBe(before + 1);
    await fails(await h.request("POST", "/capability", uncollected, { commonFormat: 4 }), 403, "revoked");
    await fails(await h.cut(), 409, "common_format_unannounced");

    await h.announce(installed);
    expect(h.version).toBe(before + 2);
    for (const guest of [h.host, installed]) {
      await h.ok(await h.request("PUT", "/migration/inventory", guest, await h.inventory(guest)));
    }
    await h.ok(await h.cut());
    expect((await h.read()).closed).toBe(true);
  });

  it("enforces signed inventories, CAS, size, quota at peak, and coverage before closing", async () => {
    const h = await setup();
    const inventoryPath = "/migration/inventory";
    await fails(await h.request("GET", "/migration"), 409, "common_format_too_old");
    await h.announce();
    await fails(await call("GET", h.path + "/migration", { key: h.host.key }), 428, "precondition_required");
    await fails(await h.cut(), 409, "migration_coverage_pending");
    const entry = { id: "local", kind: "edit", personId: "leo", revision: 1, sha256: hash };
    const inventory = await h.inventory(h.host, 1, [entry]);
    await fails(await h.request("PUT", inventoryPath, h.host, { ...inventory, sig: b64u(rand(64)) }), 403, "migration_bad_signature");
    const before = h.version;
    await h.ok(await h.request("PUT", inventoryPath, h.host, inventory));
    expect(h.version).toBe(before + 1);
    const stale = await h.request("PUT", inventoryPath, h.host, inventory, before);
    expect(stale.headers.get("ETag")).toBe(`"${h.version}"`);
    await fails(stale, 412, "precondition_failed");
    await h.ok(await h.request("PUT", inventoryPath, h.host, inventory));
    expect(h.version).toBe(before + 1);
    await fails(await h.request("PUT", inventoryPath, h.host, await h.inventory()), 409, "migration_inventory_revision");
    await fails(await h.cut(false), 409, "migration_coverage_pending");
    const descriptor = localMigrationDescriptor(inventory.inventory, entry);
    const sourceId = await migrationSourceId(descriptor);
    const assigned = await h.ok(await h.assign({ descriptor, sourceId }, h.host));
    const assignedVersion = h.version;
    expect(await h.ok(await h.assign({ descriptor, sourceId }, h.host))).toEqual(assigned);
    await fails(await h.cut(), 409, "migration_coverage_pending");
    const [asked] = (await h.read()).requests;
    const path = `/migration/sources/${sourceId}`;
    await fails(await h.request("PUT", path, h.host, await h.contribution(asked!, h.host, 2 * 1024 * 1024)), 413, "too_large");
    await fails(await h.request("PUT", path, h.host, await h.contribution(asked!, h.host, 1200 * 1024)), 413, "too_large");
    expect((await h.read()).requests[0]?.contributionSha256).toBeUndefined();
    const envelope = await h.contribution(asked!, h.host, 700 * 1024);
    const received = await h.ok(await h.request("PUT", path, h.host, envelope));
    expect(received).toMatchObject({ requestId: asked!.requestId, contributionSha256: await migrationDigest(utf8.encode(canonicalJson(envelope))) });
    expect(h.version).toBe(assignedVersion + 1);
    expect(await h.ok(await h.request("PUT", path, h.host, envelope))).toEqual(received);
    expect(await json(await h.request("GET", path))).toMatchObject({ requestId: asked!.requestId, envelope });
    await fails(await h.cut(true, 600 * 1024), 413, "too_large");
    expect((await h.read()).requests[0]?.contributionSha256).toBe(received.contributionSha256);
    await fails(await h.cut(true, undefined, assignedVersion), 412, "precondition_failed");
    await h.ok(await h.cut());
    expect(await h.read()).toEqual({ version: h.version, closed: true, common: null, slots: [], cancelledInboxes: [], inventories: [], requests: [] });
    await fails(await h.request("PUT", path, h.host, envelope), 409, "migration_closed");
  });

  it("keeps oversized inventory bytes out, stales the prior attestation and blocks another mobile's cut", async () => {
    const leo = await actor("leo", "leo");
    const h = await setup(leo);
    const inventoryPath = "/migration/inventory";
    await h.announce();
    await h.announce(leo);
    await h.ok(await h.request("PUT", inventoryPath, leo, await h.inventory(leo)));
    const entry = { id: "local", kind: "edit", personId: "leo", revision: 1, sha256: hash };
    const inventory = await h.inventory(h.host, 1, [entry]);
    await h.ok(await h.request("PUT", inventoryPath, h.host, inventory));
    const before = h.version;
    const descriptor = localMigrationDescriptor(inventory.inventory, entry);
    await h.ok(await h.assign({ descriptor, sourceId: await migrationSourceId(descriptor) }, h.host));

    const recovered = await h.inventory(h.host, 2, [entry]);
    const oversized = (match: number) => call("PUT", h.path + inventoryPath, { key: h.host.key,
      rawBody: JSON.stringify(recovered).padEnd(V2_MAX_MIGRATION_INVENTORY_BYTES + 1),
      headers: { "If-Match": `"${match}"` },
    });
    const currentHostInventory = async () => (await h.read()).inventories.find((r) => r.inventory.owner === h.host.device);
    await fails(await oversized(before), 412, "precondition_failed");
    expect(await currentHostInventory()).toEqual({ ...inventory, stale: false });
    const tooLarge = await oversized(h.version);
    expect(tooLarge.headers.get("ETag")).toBe(`"${h.version + 1}"`);
    await fails(tooLarge, 413, "too_large");
    await h.ok(await h.request("GET", ""));
    expect(await currentHostInventory()).toEqual({ ...inventory, stale: true });
    expect((await h.read()).requests).toEqual([]);
    await fails(await h.cut(true, undefined, h.version, leo), 409, "migration_coverage_pending");
    const repeat = await oversized(h.version);
    expect(repeat.headers.get("ETag")).toBe(`"${h.version}"`);
    await fails(repeat, 413, "too_large");
    await fails(await h.request("PUT", inventoryPath, h.host, inventory), 409, "migration_inventory_revision");
    await h.ok(await h.request("PUT", inventoryPath, h.host, recovered));
    expect(await currentHostInventory()).toEqual({ ...recovered, stale: false });
    await h.ok(await h.cut(true, undefined, h.version, leo));
  });

  it("stales a superseded inventory when storage refuses the next block", async () => {
    const leo = await actor("leo", "leo"), h = await setup(leo);
    const path = "/migration/inventory";
    await h.announce();
    await h.announce(leo);
    await h.ok(await h.request("PUT", path, leo, await h.inventory(leo)));
    const first = { id: "local", kind: "edit", personId: "leo", revision: 1, sha256: hash };
    const prior = await h.inventory(h.host, 1, [first]);
    await h.ok(await h.request("PUT", path, h.host, prior));
    const descriptor = localMigrationDescriptor(prior.inventory, first);
    await h.ok(await h.assign({ descriptor, sourceId: await migrationSourceId(descriptor) }, h.host));
    const ns = env.LISTS_V2, stub = ns.get(ns.idFromName(h.id.syncId));
    const lns = env.STORAGE_LEDGER, ledger = lns.get(lns.idFromName("v2:storage"));
    // Keep a valid small inventory while placing the persisted list immediately
    // below a block boundary. Storage is unavailable for any growth to block 2.
    await runInDurableObject(stub, (_o, ctx) => {
      const m = JSON.parse(ctx.storage.sql.exec<{ data: string }>("SELECT data FROM state").one().data);
      m.storedBytes = V2_STORAGE_BLOCK_BYTES - 64;
      ctx.storage.sql.exec("UPDATE state SET data = ?", JSON.stringify(m));
    });
    await evictDurableObject(stub);
    const occupied = await ledger.occupancy(), filler = b64u(rand(32));
    expect(await ledger.set(filler, V2_GLOBAL_STORAGE_CEILING_BYTES / V2_STORAGE_BLOCK_BYTES - occupied.reservedBytes / V2_STORAGE_BLOCK_BYTES)).toBe(true);
    const revised = await h.inventory(h.host, 2, Array.from({ length: 20 }, (_, n) => ({
      ...first, id: n === 0 ? first.id : `local${n}`, revision: 2,
    })));
    try {
      const result = await h.request("PUT", path, h.host, revised);
      const { headers } = result;
      await fails(result, 503, "storage_unavailable");
      await evictDurableObject(stub);
      await h.ok(await h.request("GET", ""));
      expect((await h.read()).inventories).toContainEqual({ ...prior, stale: true });
      expect(headers.get("ETag")).toBe(`"${h.version}"`);
      expect((await h.read()).requests).toEqual([]);
      await fails(await h.cut(true, undefined, h.version, leo), 409, "migration_coverage_pending");
    } finally { await ledger.set(filler, 0); }
    await h.ok(await h.request("PUT", path, h.host, revised));
    await h.ok(await h.cut(true, undefined, h.version, leo));
  });

  it("requires the assigned record, invalidates the old envelope on reassignment and exact source changes", async () => {
    const leo = await actor("leo", "leo");
    const h = await setup(leo);
    await h.announce();
    await h.announce(leo);
    const row = { personId: "nora", deviceId: leo.device, data: slot(leo.device, 1) };
    await h.ok(await h.request("PUT", "", leo, { ...h.snapshot, slots: [row] }));
    const [original] = (await h.read()).slots;
    expect(original?.descriptor.revision).toBe(1);
    const owner = await h.ok(await h.assign(original!, leo));
    const [oldRequest] = (await h.read(leo)).requests;
    const oldEnvelope = await h.contribution(oldRequest!, leo);
    const sourcePath = `/migration/sources/${original!.sourceId}`;
    await fails(await h.request("PUT", sourcePath, h.host, oldEnvelope), 403, "migration_not_authorized");
    await fails(await h.assign(original!, h.host), 403, "migration_not_authorized");
    const hostCopy = await h.inventory(h.host, 1, [{ id: "accepted", kind: "scopeCopy", personId: "nora", revision: 1, sha256: hash, originSourceId: original!.sourceId }]);
    await h.ok(await h.request("PUT", "/migration/inventory", h.host, hostCopy));
    await fails(await h.request("PUT", sourcePath, leo, oldEnvelope, Number(owner.version)), 412, "precondition_failed");
    await h.ok(await h.request("PUT", sourcePath, leo, oldEnvelope));
    const substitute = await h.ok(await h.assign(original!, h.host));
    expect(substitute.requestId).not.toBe(owner.requestId);
    await fails(await h.request("GET", sourcePath), 404, "not_found");
    await fails(await h.request("PUT", sourcePath, leo, oldEnvelope), 403, "migration_not_authorized");
    await h.ok(await h.assign(original!, leo));
    await fails(await h.request("PUT", sourcePath, leo, oldEnvelope), 409, "migration_request_changed");
    await h.ok(await h.request("PUT", "", leo, { ...h.snapshot, slots: [{ ...row, data: slot(leo.device, 1, 2) }] }));
    expect((await h.read()).requests).toEqual([]);
    await fails(await h.request("PUT", sourcePath, leo, oldEnvelope), 404, "not_found");

    await h.ok(await h.request("PUT", "/migration/inventory", leo, await h.inventory(leo)));
    const [current] = (await h.read()).slots;
    await h.ok(await h.assign(current!, leo));
    const next = await leo.makeRecord(2);
    h.registry.records.push(next.record);
    h.registry.vouches.push(await declaration(h.host, { ...leo, ...next }));
    await h.ok(await h.request("PUT", "", leo, h.snapshot));
    const after = await h.read();
    expect(after.requests).toEqual([]);
    expect(after.inventories.find((r) => r.inventory.owner === leo.device)?.stale).toBe(true);
    await fails(await h.cut(), 409, "migration_coverage_pending");
    await fails(await h.request("PUT", "/migration/inventory", leo, await h.inventory(leo, 2)), 403, "migration_bad_signature");
    await h.ok(await h.request("PUT", "/migration/inventory", leo, await h.inventory({ ...leo, ...next }, 2)));
    const [changed] = (await h.read()).slots;
    await h.ok(await h.assign(changed!, { ...leo, ...next }));
    await h.ok(await h.request("DELETE", `/migration/requests/${changed!.sourceId}`));
    const deleted = h.version;
    await h.ok(await h.request("DELETE", `/migration/requests/${changed!.sourceId}`));
    expect(h.version).toBe(deleted);
    await fails(await h.cut(false), 409, "migration_coverage_pending");
    await h.ok(await h.cut());
  });

  it("requires a current signed vouch and applies registry revocations to requests and incoming cuts", async () => {
    const leo = await actor("leo", "leo");
    const h = await setup(leo);
    const inventoryPath = "/migration/inventory";
    await h.announce();
    await h.announce(leo);
    const entry = { id: "local", kind: "edit", personId: "leo", revision: 1, sha256: hash };
    const inventory = await h.inventory(h.host, 1, [entry]);
    await h.ok(await h.request("PUT", inventoryPath, h.host, inventory));
    await h.ok(await h.request("PUT", inventoryPath, leo, await h.inventory(leo)));
    const descriptor = localMigrationDescriptor(inventory.inventory, entry);
    const source = { descriptor, sourceId: await migrationSourceId(descriptor) };
    await h.ok(await h.assign(source, h.host, leo));
    const [asked] = (await h.read()).requests;
    const sourcePath = `/migration/sources/${source.sourceId}`;
    await h.ok(await h.request("PUT", sourcePath, h.host, await h.contribution(asked!, h.host)));

    const next = { ...leo, ...await leo.makeRecord(2, "aritz") };
    h.registry.records.push(next.record);
    const approval = await declaration(h.host, next);
    h.registry.vouches.push({ ...approval, sig: b64u(rand(64)) });
    await fails(await h.cut(true, undefined, h.version, leo), 409, "migration_coverage_pending");
    expect((await h.read()).requests).toHaveLength(1);
    await h.ok(await h.request("PUT", "", leo, h.snapshot));
    await fails(await h.assign(source, h.host, leo), 403, "migration_not_authorized");
    await fails(await h.request("PUT", inventoryPath, leo, await h.inventory(next, 2)), 403, "migration_not_authorized");
    await fails(await h.request("GET", sourcePath), 404, "not_found");
    expect((await h.read()).inventories.find((r) => r.inventory.owner === leo.device)?.stale).toBe(true);

    h.registry.vouches[h.registry.vouches.length - 1] = approval;
    await h.ok(await h.request("PUT", "", h.host, h.snapshot));
    await h.ok(await h.request("PUT", inventoryPath, leo, await h.inventory(next, 2)));
    await h.ok(await h.assign(source, h.host, leo));
    const [current] = (await h.read()).requests;
    await h.ok(await h.request("PUT", sourcePath, h.host, await h.contribution(current!, h.host)));
    h.registry.revocations.push(await declaration(h.host, leo, "revoke"));
    await fails(await h.cut(), 409, "migration_coverage_pending");
    await h.ok(await h.request("PUT", "", h.host, h.snapshot));
    await fails(await h.assign(source, h.host, leo), 403, "migration_not_authorized");
    expect((await h.read()).requests).toEqual([]);
    expect((await h.read()).inventories.find((r) => r.inventory.owner === leo.device)?.stale).toBe(true);

    const otherFirstRecord = { ...h.host, ...await h.host.makeRecord(1, "aritz") };
    h.registry.records[0] = otherFirstRecord.record;
    await h.ok(await h.request("PUT", "", h.host, h.snapshot));
    await fails(await h.request("PUT", inventoryPath, h.host, await h.inventory(otherFirstRecord, 2)), 403, "migration_not_authorized");
  });

  it("keeps a published slot's writer record and adopted source through a person change and retirement", async () => {
    const leo = await actor("leo", "leo");
    const h = await setup(leo);
    await h.announce();
    await h.announce(leo);
    const slotChange = { personId: "aritz", deviceId: leo.device, data: slot(leo.device, 1, 0, "aritz") };
    await h.ok(await h.request("PUT", "", leo, { ...h.snapshot, slots: [slotChange] }));
    const [original] = (await h.read()).slots;
    expect(original?.descriptor.writerRecord).toBe(leo.digest);
    const adopted = await h.inventory(h.host, 1, [{ id: "adopted", kind: "scopeCopy", personId: "aritz",
      revision: 1, sha256: hash, originSourceId: original!.sourceId }]);
    await h.ok(await h.request("PUT", "/migration/inventory", h.host, adopted));

    const next = { ...leo, ...await leo.makeRecord(2, "nora") };
    h.registry.records.push(next.record);
    h.registry.vouches.push(await declaration(h.host, next));
    await h.ok(await h.request("PUT", "", leo, { ...h.snapshot, slots: [slotChange] }));
    expect((await h.read()).slots).toEqual([original]);
    const requested = await h.ok(await h.assign(original!, h.host));
    await h.ok(await h.request("POST", "/revoke", h.host, { deviceId: leo.device }));
    expect((await h.read()).slots).toEqual([{ ...original, retirementVersion: h.version }]);
    expect(await h.ok(await h.assign(original!, h.host))).toMatchObject({ requestId: requested.requestId });
  });

  it("limits a web to its own assignment and cancels revoked inboxes including a sponsor's contribution", async () => {
    const web = await actor("nora-web", "nora", true);
    const h = await setup(web);
    await h.announce();
    await h.announce(web);
    await h.ok(await h.request("PUT", "/migration/inventory", h.host, await h.inventory()));
    await h.ok(await h.request("PUT", "/migration/inventory", web, await h.inventory(web)));
    const ownInbox = `/slots/nora/${web.device}`;
    await h.ok(await h.request("PUT", ownInbox, web, { data: slot(web.device, 1) }));
    const [ownRow] = (await h.read()).slots;
    await fails(await h.assign(ownRow!, web), 403, "migration_not_authorized");
    await h.ok(await h.request("PUT", ownInbox, web, { data: null }));

    const inbox = `/slots/leo/${web.device}`;
    await h.ok(await h.request("PUT", inbox, web, { data: slot(web.device, 1, 0, "leo") }));
    const [row] = (await h.read()).slots;
    await fails(await h.assign(row!, web, web), 403, "forbidden_role");
    await fails(await h.cut(true, undefined, h.version, web), 403, "forbidden_role");
    await h.ok(await h.assign(row!, web));
    expect((await h.read(web)).requests).toHaveLength(1);
    await h.ok(await h.assign(row!, h.host));
    expect((await h.read(web)).requests).toEqual([]);
    const [asked] = (await h.read()).requests;
    const sourcePath = `/migration/sources/${row!.sourceId}`;
    const envelope = await h.contribution(asked!, h.host);
    await h.ok(await h.request("PUT", sourcePath, h.host, envelope));
    await fails(await h.request("GET", sourcePath, web), 403, "migration_not_authorized");
    const approval = h.registry.vouches.pop()!;
    await h.ok(await h.request("PUT", "", h.host, h.snapshot));
    expect((await h.read()).requests).toEqual([]);
    await fails(await h.assign(row!, h.host), 403, "migration_not_authorized");
    h.registry.vouches.push(approval);
    await h.ok(await h.request("PUT", "", h.host, h.snapshot));
    await h.ok(await h.assign(row!, h.host));
    const [newRequest] = (await h.read()).requests;
    const newEnvelope = await h.contribution(newRequest!, h.host);
    await h.ok(await h.request("PUT", sourcePath, h.host, newEnvelope));
    const previous = h.version;
    await h.ok(await h.request("POST", "/revoke", h.host, { deviceId: web.device }));
    expect(h.version).toBe(previous + 1);
    await fails(await h.request("GET", "/migration", web), 403, "revoked");
    await fails(await h.request("GET", inbox), 404, "not_found");
    await fails(await h.request("GET", sourcePath), 404, "not_found");
    await fails(await h.request("PUT", sourcePath, h.host, newEnvelope), 404, "not_found");
    const after = await h.read();
    expect(after.requests).toEqual([]);
    expect(after.slots).toEqual([]);
    expect(after.cancelledInboxes).toEqual([{ ...row, available: false, retirementVersion: h.version }]);
    expect(after.inventories.find((r) => r.inventory.owner === web.device)?.stale).toBe(true);
    await h.ok(await h.cut());
  });

  it("keeps the legacy capability response when a web is revoked between read and announce", async () => {
    const web = await actor("nora-web", "nora", true);
    const h = await setup(web);
    await h.ok(await h.request("GET", "", web));
    await h.ok(await h.request("POST", "/revoke", h.host, { deviceId: web.device }));
    for (const body of [{ slotCapacity: 2 }, { commonFormat: 2 }, { commonFormat: 2, renewalProtocol: 1 }]) {
      await fails(await h.request("POST", "/capability", web, body), 401, "unauthorized");
    }
    await fails(await h.request("POST", "/capability", web, { commonFormat: 4 }), 403, "revoked");
    await fails(await h.request("GET", "/migration", web), 403, "revoked");
  });
});
