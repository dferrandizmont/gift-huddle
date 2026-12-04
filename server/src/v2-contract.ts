import { decodeB64Url, encodeB64Url, isB64UrlText, sha256 } from "./encoding";
import { err, type ApiResult } from "./http";
import {
  MAX_ENVELOPE_BYTES,
  MAX_ENVELOPE_CHARS,
  V2_ID_PATTERN,
  V2_MAX_PACKAGES,
  V2_MAX_PACKAGES_BYTES,
  V2_MAX_RECORDS,
  V2_MAX_REGISTRY_BYTES,
  V2_MAX_REVOCATIONS,
  V2_MAX_SLOT_BYTES,
  V2_MAX_SLOT_CHARS,
  V2_MAX_SLOTS,
  V2_MAX_VOUCHES,
  V2_MAX_MIGRATION_AAD_BYTES,
  V2_MAX_MIGRATION_SOURCE_BYTES,
} from "./limits";

export const object = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
export const identifier = (v: unknown): v is string => typeof v === "string" && V2_ID_PATTERN.test(v);
/** UTF-8 bytes of the JSON text of `v`. */
export const bytes = (v: unknown): number => new TextEncoder().encode(JSON.stringify(v) ?? "").length;
export const key32 = (v: unknown): v is string => typeof v === "string" && decodeB64Url(v, 32) !== null;
/**
 * Canonical JSON text (B7): keys sorted by UTF-16 code units and written as an
 * ordered list of pairs, never through an object (which would move integer-like
 * keys first), so it matches the app's `canonicalJsonText` byte for byte for
 * strings, booleans, null and safe integers.
 */
export function canonicalJson(v: unknown): string {
  if (Array.isArray(v)) return `[${v.map(canonicalJson).join(",")}]`;
  if (object(v)) return `{${Object.keys(v).sort().map((k) => `${JSON.stringify(k)}:${canonicalJson(v[k])}`).join(",")}}`;
  return JSON.stringify(v) ?? "null";
}

/** `data` is the base64url text of a sealed slot; `null` removes it. */
export type SlotChange = { personId: string; deviceId: string; data: string | null };
/** Creation only: inviteCopy gives an unpaired invitation copy a fixed 24 h TTL.
 * Omitted by older clients and for permanent sync/recovery copies. Approval or
 * recovery publication promotes the copy to ordinary list retention. */
export type Snapshot = { common: string; registry: Record<string, unknown>; keyPackages: unknown[]; slots: SlotChange[]; inviteCopy?: boolean };

export type Role = "device" | "web";
/** Service permissions and provenance, never signed registry trust. approvedBy
 * is absent on the creator and credentials stored before that field existed. */
export type V2Device = { deviceId: string; revoked: boolean; role: Role; approvedBy?: string; commonFormat?: number; slotCapacity?: number };

export function validateCommon(common: unknown): 400 | 413 | null {
  if (typeof common !== "string" || !isB64UrlText(common)) return 400;
  if (common.length > MAX_ENVELOPE_CHARS || Math.floor((common.length * 3) / 4) > MAX_ENVELOPE_BYTES) return 413;
  return null;
}

/** RG 3 is the interchange format and is never a common envelope. */
const COMMON_FORMATS = new Set([1, 2, 4]);
export const COMMON_FORMAT_FULL = 4;
export const V2_MAX_CAPABILITY_BODY_BYTES = 1024;
export type CommonMode = 0 | 1;
export const commonFormatValue = (v: unknown): v is number => typeof v === "number" && COMMON_FORMATS.has(v);

/** The version byte of an "RG" common envelope, or null when the text is not one. Decodes 3 bytes only. */
export function commonFormat(common: string): number | null {
  const head = decodeB64Url(common.length <= 4 ? common : common.slice(0, 4));
  if (!head || head.length < 3 || head[0] !== 0x52 || head[1] !== 0x47) return null;
  return head[2]!;
}

/** Only recognizable legacy envelopes establish the mode at cutover. */
export function legacyCommonMode(common: string): CommonMode | null {
  switch (commonFormat(common)) {
    case 1: return 0;
    case 2: return 1;
    default: return null;
  }
}

/**
 * The legacy floor of 1 accepts RG 1, RG 2 and opaque legacy text. RG 4 is
 * admitted only with floor 4, including the write that raises it.
 */
export function commonFormatError(common: string, min: number): ApiResult | null {
  // A stored minimum from a later server (a rollback of this code): refuse the
  // write without retiring the list, until the newer code is back.
  if (!commonFormatValue(min)) return err(409, "common_format_unsupported");
  const f = commonFormat(common);
  if (f !== null && !commonFormatValue(f)) return err(400, "common_format_unknown");
  if (f === COMMON_FORMAT_FULL && min !== COMMON_FORMAT_FULL) return err(409, "common_format_cutover_required");
  if (f === null) {
    if (min === 1) return null;
    return min === COMMON_FORMAT_FULL ? err(409, "common_format_too_old") : err(400, "common_format_unknown");
  }
  return f < min ? err(409, "common_format_too_old") : null;
}

const MAX_COMMON_HEADER_BYTES = 1024;
const COMMON_HEADER_PREFIX_BYTES = 5;
const COMMON_HEADER_CHARS = Math.ceil((COMMON_HEADER_PREFIX_BYTES + MAX_COMMON_HEADER_BYTES) / 3) * 4;
const SIMPLE_COMMON_KEYS = "l,m,r,s,sid,v,w";
const EPOCH_COMMON_KEYS = "ctx,e,kid,l,m,r,s,sid,v,w,wr";
export const migrationHash = (v: unknown): v is string => typeof v === "string" && /^[0-9a-f]{64}$/.test(v);
const familyHash = migrationHash;

/** Read the bounded RG 4 header. Authentication of the envelope stays with the clients. */
export function fullCommonMode(common: string, syncId: string): CommonMode | null {
  const head = decodeB64Url(common.slice(0, COMMON_HEADER_CHARS));
  if (!head || head.length < COMMON_HEADER_PREFIX_BYTES) return null;
  const length = (head[3]! << 8) | head[4]!;
  const end = COMMON_HEADER_PREFIX_BYTES + length;
  if (length === 0 || length > MAX_COMMON_HEADER_BYTES || head.length < end) return null;

  let raw: unknown;
  let text: string;
  try {
    text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(head.subarray(COMMON_HEADER_PREFIX_BYTES, end));
    raw = JSON.parse(text);
  } catch {
    return null;
  }
  if (!object(raw) || (raw.m !== 0 && raw.m !== 1) || raw.v !== COMMON_FORMAT_FULL || raw.s !== "family" ||
      raw.sid !== syncId || !identifier(raw.l) || !identifier(raw.w) ||
      typeof raw.r !== "number" || !Number.isSafeInteger(raw.r) || raw.r < 0) return null;
  const keys = Object.keys(raw).sort().join(",");
  const epoch = raw.m === 1;
  if (keys !== (epoch ? EPOCH_COMMON_KEYS : SIMPLE_COMMON_KEYS) ||
      (epoch && (typeof raw.e !== "number" || !Number.isInteger(raw.e) || raw.e < 1 || raw.e > 0xffffffff ||
        !familyHash(raw.ctx) || !familyHash(raw.kid) || !key32(raw.wr)))) return null;
  if (canonicalJson(raw) !== text || Math.floor(common.length * 3 / 4) < end + 12 + 16 + (epoch ? 64 : 0)) return null;
  return raw.m;
}

/** The RG 4 common is the only mutable data channel after the cut. */
export function legacySlotError(format: unknown): ApiResult {
  if (format === undefined || format === 1 || format === 2) return err(409, "common_format_too_old");
  if (format === COMMON_FORMAT_FULL) return err(409, "legacy_slot_closed");
  return err(400, "common_format_unknown");
}

/**
 * A format as stored in the state row: any safe integer from 1. The upper bound
 * applies only to what arrives through the API, so rolling the Worker back to
 * an older version never retires a list that a newer one raised.
 */
export const storedCommonFormat = (v: unknown): v is number => Number.isSafeInteger(v) && (v as number) >= 1;

/** "GHS" + format 2 (`protected_envelope.dart`). */
const SLOT_MAGIC = [0x47, 0x48, 0x53, 0x02];
/** Magic + version, epoch, revision, policy, policy revision and kid. */
const SLOT_FIXED_HEADER = 4 + 4 + 8 + 1 + 8 + 8;
/**
 * What follows the header in every slot: nonce (12), the fixed 128 KiB of
 * ciphertext (`kSlotPlainBytes`), GCM tag (16) and Ed25519 signature (64).
 */
export const SLOT_BODY_BYTES = 12 + 128 * 1024 + 16 + 64;
/** Revisions are below 2^53: the high word of each uint64 is at most 0x1FFFFF. */
const MAX_HIGH_WORD = 0x1fffff;

/**
 * Reads only the header of a slot (ids, the policy flags and the range of both
 * revisions), never the signature or the ciphertext: the server binds the
 * resource name to what the slot says and refuses what no phone could parse
 * (`SealedSlot.parse`), so one malformed slot cannot stop the family's sync.
 */
export function slotIds(slot: Uint8Array): { personId: string; writer: string; headerBytes: number } | null {
  const header = migrationSlotHeader(slot);
  if (!header) return null;
  const { personId, writer, headerBytes } = header;
  return { personId, writer, headerBytes };
}

export function migrationSlotHeader(slot: Uint8Array) {
  if (slot.length < SLOT_FIXED_HEADER + 3) return null;
  for (let i = 0; i < SLOT_MAGIC.length; i++) if (slot[i] !== SLOT_MAGIC[i]) return null;
  const view = new DataView(slot.buffer, slot.byteOffset, slot.byteLength);
  if (view.getUint32(8) > MAX_HIGH_WORD || slot[16]! > 1 || view.getUint32(17) > MAX_HIGH_WORD) return null;
  const ids: string[] = [];
  let at = SLOT_FIXED_HEADER;
  for (let k = 0; k < 3; k++) {
    const n = slot[at++]!;
    if (n === 0 || at + n > slot.length) return null;
    const id = String.fromCharCode(...slot.subarray(at, at + n));
    if (!identifier(id)) return null;
    ids.push(id);
    at += n;
  }
  return {
    personId: ids[1]!, writer: ids[2]!, headerBytes: at,
    epoch: view.getUint32(4),
    revision: view.getUint32(8) * 0x100000000 + view.getUint32(12),
    kid: hex(slot.subarray(25, 33)),
  };
}

/** Stored 1.0.10 envelopes were shape-checked as base64url without checking
 * unused trailing bits. Their manifest commits to the decoded bytes. */
export function migrationLegacyBytes(text: string): Uint8Array | null {
  if (!isB64UrlText(text)) return null;
  try {
    const binary = atob(text.replaceAll("-", "+").replaceAll("_", "/"));
    const raw = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) raw[i] = binary.charCodeAt(i);
    return raw;
  } catch {
    return null;
  }
}

const utf8 = new TextEncoder();
export const hex = (raw: Uint8Array) => Array.from(raw, (b) => b.toString(16).padStart(2, "0")).join("");
export const migrationDigest = async (raw: Uint8Array) => hex(await sha256(raw));
export const migrationSourceId = (descriptor: object) => migrationDigest(utf8.encode(canonicalJson(descriptor)));
export const migrationRevision = (v: unknown): v is number => typeof v === "number" && Number.isSafeInteger(v) && v >= 0;
const exactFields = (v: object, fields: string) => Object.keys(v).sort().join(",") === fields;
const inventoryDomain = "gift-huddle-legacy-inventory-v1";
const sourceDomain = "gift-huddle-legacy-source-v1";
const localKinds = new Set(["edit", "scopeCopy", "overflow", "webQueue"]);

export type MigrationEntry = {
  id: string; kind: string; personId: string; revision: number; sha256: string; originSourceId?: string;
};
export type MigrationInventory = {
  v: 1; listId: string; syncId: string; owner: string; ownerRecord: string; revision: number; entries: MigrationEntry[];
};
export type MigrationDescriptor = {
  listId: string; syncId: string; kind: string; revision: number; sha256: string;
  format?: number; personId?: string; writer?: string; writerRecord?: string | null; epoch?: number; kid?: string;
  owner?: string; ownerRecord?: string; id?: string; originSourceId?: string;
};
export type MigrationRow = { descriptor: MigrationDescriptor; sourceId: string; version: number; available: boolean; retirementVersion?: number };
export type MigrationRequest = {
  sourceId: string; requestId: string; descriptor: MigrationDescriptor;
  requestedBy: string; requestedByRecord: string; assignedTo: string; assignedRecord: string; contributionSha256?: string;
};

export function migrationInventory(raw: unknown): MigrationInventory | null {
  if (!object(raw) || !exactFields(raw, "entries,listId,owner,ownerRecord,revision,syncId,v") ||
      raw.v !== 1 || !identifier(raw.listId) || !identifier(raw.syncId) || !identifier(raw.owner) ||
      !key32(raw.ownerRecord) || !migrationRevision(raw.revision) || !Array.isArray(raw.entries)) return null;
  const seen = new Set<string>();
  for (const e of raw.entries) {
    if (!object(e) || !exactFields(e, "originSourceId" in e ? "id,kind,originSourceId,personId,revision,sha256" : "id,kind,personId,revision,sha256") ||
        !identifier(e.id) || !identifier(e.personId) || !localKinds.has(e.kind as string) ||
        !migrationRevision(e.revision) || !migrationHash(e.sha256) ||
        ("originSourceId" in e && !migrationHash(e.originSourceId)) || seen.has(e.id)) return null;
    seen.add(e.id);
  }
  return raw as unknown as MigrationInventory;
}

export const localMigrationDescriptor = (inventory: MigrationInventory, entry: MigrationEntry): MigrationDescriptor => ({
  listId: inventory.listId, syncId: inventory.syncId, owner: inventory.owner, ownerRecord: inventory.ownerRecord, ...entry,
});

export async function verifyMigrationSignature(key: string, sig: Uint8Array, message: Uint8Array): Promise<boolean> {
  try {
    const publicKey = await crypto.subtle.importKey("raw", decodeB64Url(key, 32)!, "Ed25519", false, ["verify"]);
    return await crypto.subtle.verify("Ed25519", publicKey, sig, message);
  } catch {
    return false;
  }
}

const domainJson = (domain: string, fields: object) => utf8.encode(`${domain}\0${canonicalJson(fields)}`);
export const migrationInventoryMessage = (inventory: MigrationInventory) => domainJson(inventoryDomain, inventory);

export type MigrationRecord = { id: string; person: string | null; digest: string; seq: number; key: string };
export async function migrationRecord(raw: Record<string, unknown>, listId: string, role: Role, key: string): Promise<MigrationRecord | null> {
  const { sig, ...fields } = raw;
  const signature = typeof sig === "string" ? decodeB64Url(sig, 64) : null;
  if (!signature || !exactFields(fields, role === "web" ? "d,e,k,l,n,p,v,x" : "d,e,l,n,p,v,x") ||
      fields.l !== listId || fields.v !== 2 || fields.e !== key || !key32(fields.x) ||
      (role === "web" && fields.k !== "web") || !identifier(fields.d) ||
      (fields.p !== null && !identifier(fields.p)) || !migrationRevision(fields.n) || fields.n < 1 || fields.n > 16) return null;
  const message = domainJson("gift-huddle-device-v2", fields);
  if (!await verifyMigrationSignature(key, signature, message)) return null;
  return { id: fields.d, person: fields.p, seq: fields.n, key, digest: encodeB64Url(await sha256(joinBytes(message, signature))) };
}

export async function migrationRegistryDeclaration(raw: unknown, listId: string, records: ReadonlyMap<string, MigrationRecord>,
  isMobile: (id: string) => boolean, kind: "vouch" | "revoke") {
  if (!object(raw)) return null;
  const { sig, ...fields } = raw;
  const signature = typeof sig === "string" && decodeB64Url(sig, 64);
  if (!signature || !exactFields(fields, kind === "vouch" ? "br,by,d,l,r,v" : "br,by,d,l,v") ||
      fields.l !== listId || fields.v !== 2 || !identifier(fields.d) || !identifier(fields.by) ||
      !key32(fields.br) || fields.d === fields.by) return null;
  const signer = records.get(fields.br);
  const target = key32(fields.r) ? records.get(fields.r) : undefined;
  if (!signer || signer.id !== fields.by || !isMobile(signer.id) ||
      (kind === "vouch" && target?.id !== fields.d) ||
      !await verifyMigrationSignature(signer.key, signature, domainJson(`gift-huddle-${kind}-v2`, fields))) return null;
  return { signer, deviceId: fields.d, record: target?.digest };
}

function joinBytes(...parts: Uint8Array[]): Uint8Array<ArrayBuffer> {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const part of parts) { out.set(part, at); at += part.length; }
  return out;
}

export function migrationEnvelope(body: Record<string, unknown>) {
  if (!exactFields(body, "aad,ct,nonce,sig") || typeof body.aad !== "string" || typeof body.ct !== "string" ||
      typeof body.nonce !== "string" || typeof body.sig !== "string") return null;
  if (Math.floor(body.aad.length * 3 / 4) > V2_MAX_MIGRATION_AAD_BYTES ||
      Math.floor(body.ct.length * 3 / 4) + Math.floor(body.aad.length * 3 / 4) + 12 + 64 > V2_MAX_MIGRATION_SOURCE_BYTES) return 413;
  const aad = decodeB64Url(body.aad), nonce = decodeB64Url(body.nonce, 12);
  const ct = decodeB64Url(body.ct), sig = decodeB64Url(body.sig, 64);
  if (!aad || !nonce || !ct || ct.length <= 16 || !sig) return null;
  try {
    const text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(aad);
    const fields: unknown = JSON.parse(text);
    if (!object(fields) || !exactFields(fields, "from,fromRecord,kid,l,m,requestId,sid,sourceId,sourceRevision,sourceSha256,v") ||
        fields.v !== 1 || (fields.m === 0 ? fields.kid !== null : fields.m !== 1 || !migrationHash(fields.kid)) ||
        canonicalJson(fields) !== text) return null;
    return { fields, sig, message: joinBytes(utf8.encode(`${sourceDomain}\0`), aad, nonce, ct) };
  } catch {
    return null;
  }
}

/** RG 1 has no signed writer revision. Its exact bytes are identified by their hash. */
export function migrationCommonHeader(raw: Uint8Array): { listId: string; format: number; revision: number; writer?: string } | null {
  if (raw[0] !== 0x52 || raw[1] !== 0x47 || !commonFormatValue(raw[2])) return null;
  const end = 5 + ((raw[3]! << 8) | raw[4]!);
  if (end <= 5 || end + 28 > raw.length) return null;
  try {
    const fields: unknown = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(raw.subarray(5, end)));
    if (!object(fields) || !identifier(fields.l) || (raw[2] !== 1 && !migrationRevision(fields.r))) return null;
    return { listId: fields.l, format: raw[2], revision: raw[2] === 1 ? 0 : fields.r as number,
      ...(raw[2] !== 1 && identifier(fields.w) ? { writer: fields.w } : {}) };
  } catch {
    return null;
  }
}

export function migrationStoredCommonHeader(text: string) {
  const prefix = decodeB64Url(text.slice(0, 8));
  if (!prefix || prefix.length < 5) return null;
  const end = 5 + ((prefix[3]! << 8) | prefix[4]!);
  const raw = migrationLegacyBytes(text.slice(0, Math.ceil((end + 28) / 3) * 4));
  return raw && migrationCommonHeader(raw);
}

/**
 * Shape and bounds of a v2 snapshot. Counts are checked before anything is
 * measured or decoded, and nothing looks at signatures (they stay on the phones).
 * Returns the HTTP status to answer, or null when it is acceptable.
 */
export function validateSnapshot(b: Record<string, unknown>): 400 | 413 | null {
  if (!Array.isArray(b.slots)) return 400;
  if (b.slots.length > V2_MAX_SLOTS) return 413;
  const r = b.registry;
  if (!object(r) || !Array.isArray(r.records) || !Array.isArray(r.vouches) || !Array.isArray(r.revocations)) return 400;
  if (r.records.length > V2_MAX_RECORDS || r.vouches.length > V2_MAX_VOUCHES || r.revocations.length > V2_MAX_REVOCATIONS) return 413;
  if (r.records.some((record) => object(record) && "k" in record && record.k !== "web")) return 400;
  if (!Array.isArray(b.keyPackages)) return 400;
  if (b.keyPackages.length > V2_MAX_PACKAGES) return 413;
  const commonError = validateCommon(b.common);
  if (commonError) return commonError;
  const seen = new Set<string>();
  for (const s of b.slots) {
    if (!object(s) || !identifier(s.personId) || !identifier(s.deviceId)) return 400;
    if (s.data !== null && typeof s.data !== "string") return 400;
    const k = `${s.personId}/${s.deviceId}`;
    if (seen.has(k)) return 400;
    seen.add(k);
    if (typeof s.data === "string" && s.data.length > V2_MAX_SLOT_CHARS) return 413;
  }
  if (bytes(r) > V2_MAX_REGISTRY_BYTES || bytes(b.keyPackages) > V2_MAX_PACKAGES_BYTES) return 413;
  for (const s of b.slots as SlotChange[]) {
    const invalid = validateSlotData(s);
    if (invalid) return invalid;
  }
  return null;
}

/**
 * The data of one slot change, already shaped as a [SlotChange]: base64url
 * text of exactly one sealed slot whose header names the same person and
 * writer as the resource. `null` (removal) is always acceptable here.
 */
export function validateSlotData(s: SlotChange): 400 | 413 | null {
  if (s.data === null) return null;
  if (typeof s.data !== "string") return 400;
  if (s.data.length > V2_MAX_SLOT_CHARS) return 413;
  if (!isB64UrlText(s.data)) return 400;
  if (Math.floor((s.data.length * 3) / 4) > V2_MAX_SLOT_BYTES) return 413;
  // Only the header is decoded (CPU per request is scarce on the free plan).
  const head = decodeB64Url(s.data.length <= SLOT_HEADER_CHARS ? s.data : s.data.slice(0, SLOT_HEADER_CHARS));
  const ids = head && slotIds(head);
  if (!ids || ids.personId !== s.personId || ids.writer !== s.deviceId) return 400;
  // The exact size, from the text length alone (the body is never decoded).
  if (Math.floor((s.data.length * 3) / 4) !== ids.headerBytes + SLOT_BODY_BYTES) return 400;
  return null;
}

/** Base64url characters that always cover the longest header (420 bytes); a multiple of 4. */
const SLOT_HEADER_CHARS = 560;

export type V2Route = {
  resource: "list" | "common" | "capability" | "guard" | "ws" | "revoke" | "invites" | "slot" | "invite" | "reveal" | "approve" | "offer" | "answer" | "withdraw" | "result" | "checkpoint" | "renewal" | "recoveries" | "recovery" | "recoveryClaim" | "recoveryRotation" | "recoveryCommit" |
    "migration" | "migrationInventory" | "migrationRequest" | "migrationSource";
  action?: "prepare" | "commit" | "cancel" | "open" | "resume";
  methods: string[];
  syncId?: string;
  recoveryId?: string;
  recoveryOperation?: string;
  inviteId?: string;
  personId?: string;
  deviceId?: string;
  sourceId?: string;
  logOperation?: string;
  logHead?: string;
  logAfter?: number;
};

const id16 = (v: string | undefined): v is string => v !== undefined && decodeB64Url(v, 16) !== null;

/** The single v2 route map, shared by dispatch and CORS; never touches bindings. */
export function matchV2(path: string): V2Route | null {
  const p = path.split("/");
  if (p[0] === "" && p[1] === "v2" && p[2] === "recoveries" && key32(p[3])) {
    if (p.length === 4) return { recoveryId: p[3], resource: "recovery", methods: ["GET"] };
    if (p.length === 5 && p[4] === "claim") return { recoveryId: p[3], resource: "recoveryClaim", methods: ["POST"] };
    return null;
  }
  if (p[0] !== "" || p[1] !== "v2" || !id16(p[3])) return null;
  if (p[2] === "invites") {
    if (p.length !== 5) return null;
    if (p[4] === "offer" || p[4] === "result") return { inviteId: p[3], resource: p[4], methods: ["GET"] };
    if (p[4] === "checkpoint") return { inviteId: p[3], resource: "checkpoint", methods: ["GET", "DELETE"] };
    if (p[4] === "answer" || p[4] === "withdraw") return { inviteId: p[3], resource: p[4], methods: ["POST"] };
    return null;
  }
  if (p[2] !== "lists") return null;
  const syncId = p[3];
  if (p[4] === "migration") {
    if (p.length === 5) return { syncId, resource: "migration", methods: ["GET"] };
    if (p.length === 6 && p[5] === "inventory") return { syncId, resource: "migrationInventory", methods: ["PUT"] };
    if (p.length === 7 && migrationHash(p[6])) {
      if (p[5] === "requests") return { syncId, sourceId: p[6], resource: "migrationRequest", methods: ["PUT", "DELETE"] };
      if (p[5] === "sources") return { syncId, sourceId: p[6], resource: "migrationSource", methods: ["GET", "PUT"] };
    }
    return null;
  }
  if (p[4] === "recoveries") {
    if (p.length === 5) return { syncId, resource: "recoveries", methods: ["GET"] };
    if (!key32(p[5])) return null;
    const recoveryId = p[5];
    if (p.length === 6) return { syncId, recoveryId, resource: "recovery", methods: ["PUT", "DELETE"] };
    if (p.length === 7 && p[6] === "rotation") return { syncId, recoveryId, resource: "recoveryRotation", methods: ["POST"] };
    if (p.length === 9 && p[6] === "rotation" && id16(p[7]) && p[8] === "commit") return { syncId, recoveryId, recoveryOperation: p[7], resource: "recoveryCommit", methods: ["POST"] };
    return null;
  }
  if (p.length === 4) return { syncId, resource: "list", methods: ["GET", "PUT", "DELETE"] };
  if (p.length === 9 && p[4] === "renewal" && p[5] === "log" && id16(p[6]) && key32(p[7]) && /^(0|[1-9][0-9]{0,5})$/.test(p[8]!)) return { syncId, resource: "renewal", logOperation: p[6], logHead: p[7], logAfter: Number(p[8]), methods: ["GET"] };
  if (p.length === 5) {
    if (p[4] === "renewal") return { syncId, resource: "renewal", methods: ["GET", "PUT"] };
    if (p[4] === "common") return { syncId, resource: "common", methods: ["PUT"] };
    if (p[4] === "ws") return { syncId, resource: "ws", methods: ["GET"] };
    if (p[4] === "revoke" || p[4] === "invites" || p[4] === "capability") return { syncId, resource: p[4], methods: ["POST"] };
    return null;
  }
  if (p[4] === "guards" && p.length === 7 && identifier(p[5])) {
    const action = p[6];
    if (action === "prepare" || action === "commit" || action === "cancel" || action === "open" || action === "resume") {
      return { syncId, resource: "guard", deviceId: p[5], action, methods: [action === "prepare" ? "PUT" : "POST"] };
    }
  }
  if (p[4] === "slots" && p.length === 7 && identifier(p[5]) && identifier(p[6])) {
    // PUT: only a web, for its own inbox slot (1.0.6, ADR 0009).
    return { syncId, resource: "slot", personId: p[5], deviceId: p[6], methods: ["GET", "PUT"] };
  }
  if (p[4] === "invites" && id16(p[5])) {
    if (p.length === 6) return { syncId, inviteId: p[5], resource: "invite", methods: ["GET", "DELETE"] };
    if (p.length === 7 && (p[6] === "reveal" || p[6] === "approve")) return { syncId, inviteId: p[5], resource: p[6], methods: ["POST"] };
  }
  return null;
}
