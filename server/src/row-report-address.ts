import { rowDay } from "./daily-row-budget";
import { decodeB64Url, encodeB64Url } from "./encoding";
import type { LimiterV2Object } from "./limiter-v2-object";
import { V2_ROW_REPORT_KEYS } from "./limits";

type Namespace = DurableObjectNamespace<LimiterV2Object>;
type Cipher = { day: number; key: CryptoKey };
let cache: { day: number; keys: Map<number | null, Cipher | null> } | undefined;

async function reportCipher(ns: Namespace, index: number | null): Promise<Cipher | null> {
  const day = rowDay();
  // An undated intermediate key can stand in for yesterday during upgrade.
  if (index === null && await reportCipher(ns, day - 1)) return null;
  if (cache?.day !== day) cache = { day, keys: new Map() };
  const keys = cache.keys, existing = keys.get(index);
  if (existing !== undefined) return existing;
  const base = "v2:row-address-secret", name = index === null ? base : `${base}:${index}`;
  const requested = await ns.get(ns.idFromName(name)).rowAddressKey(index);
  const cipher = requested && {
    day: requested.day,
    key: await crypto.subtle.importKey("raw", requested.raw, "AES-GCM", false, ["encrypt", "decrypt"]),
  };
  if (cipher || index !== day) keys.set(index, cipher);
  return cipher;
}

function referenceParts(reference: string) {
  const match = /^(i:|w:)(?:(\d{1,8})\.)?([\w-]{80})$/.exec(reference);
  if (!match) return null;
  const day = match[2] === undefined ? undefined : Number(match[2]);
  if (day !== undefined && day !== rowDay() && day !== rowDay() - 1) return null;
  const token = decodeB64Url(match[3]!, 60);
  return token && { kind: match[1]!, day, token };
}

export const isSealedRowReference = (reference: string) => reference.startsWith("i:") || reference.startsWith("w:");

/** Seals the existing counter's address, scoped to this list and quota type. */
export class RowReportAddresses {
  private readonly decoded = new Map<string, { day: number; address: string }>();

  constructor(private readonly list: string) {}

  private parameters(kind: string, iv: Uint8Array<ArrayBuffer>, day?: number) {
    const binding = day === undefined ? kind : `${kind}${day}`;
    return { name: "AES-GCM", iv, additionalData: new TextEncoder().encode(`${this.list}:${binding}`) };
  }

  private remember(reference: string, day: number, address: string): void {
    if (this.decoded.size >= V2_ROW_REPORT_KEYS) this.decoded.clear();
    this.decoded.set(reference, { day, address });
  }

  async address(ns: Namespace, reference: string): Promise<string | null> {
    const parts = referenceParts(reference);
    if (!parts) return null;
    const saved = this.decoded.get(reference);
    if (saved && saved.day >= rowDay() - 1 && saved.day <= rowDay()) return saved.address;
    const { kind, day, token } = parts;
    const cipher = await reportCipher(ns, day ?? null);
    if (!cipher) return null;
    let plaintext: ArrayBuffer;
    try {
      plaintext = await crypto.subtle.decrypt(this.parameters(kind, token.slice(0, 12), day), cipher.key, token.slice(12));
    } catch (e) {
      if (e instanceof DOMException && e.name === "OperationError") return null;
      throw e;
    }
    const address = Array.from(new Uint8Array(plaintext), (byte) => byte.toString(16).padStart(2, "0")).join("");
    this.remember(reference, cipher.day, address);
    return address;
  }

  current(reference: string): boolean {
    return referenceParts(reference)?.day === rowDay();
  }

  async reference(ns: Namespace, name: string, existing?: string[]): Promise<string>;
  async reference(ns: Namespace, name: string, existing: string[], create: boolean): Promise<string | null>;
  async reference(ns: Namespace, name: string, existing: string[] = [], create = true): Promise<string | null> {
    const address = ns.idFromName(name).toString();
    const kind = name.startsWith("v2:rows48:") ? "w:" : "i:";
    for (const reference of existing) {
      if (reference.startsWith(kind) && await this.address(ns, reference) === address) return reference;
    }
    if (!create) return null;
    const day = rowDay(), cipher = await reportCipher(ns, day);
    if (!cipher) throw new Error("Missing current row address key");
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const bytes = Uint8Array.from(address.match(/../g)!, (pair) => Number.parseInt(pair, 16));
    const sealed = new Uint8Array(await crypto.subtle.encrypt(this.parameters(kind, iv, day), cipher.key, bytes));
    const token = new Uint8Array(iv.length + sealed.length);
    token.set(iv);
    token.set(sealed, iv.length);
    const reference = `${kind}${day}.${encodeB64Url(token)}`;
    this.remember(reference, day, address);
    return reference;
  }
}
