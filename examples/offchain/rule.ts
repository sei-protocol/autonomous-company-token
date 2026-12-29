// The off-chain verification rule (SPEC.md, "Verification (off chain)") as pure functions: no RPC, no fetching.

import { type Address, type Hex, decodeAbiParameters, keccak256 } from "viem";

export const INDEX_KEY = "funding-destinations";
export const KEY_PREFIX = "funding-destination:";
export const TAG = "funding-destination";
/** The metadata key an identity sets (to any non-empty value) to endorse a token. */
export const endorsementKey = (chainId: number, token: Address) => `token:eip155:${chainId}:${token.toLowerCase()}`;

export type Declaration = { label: string; account: string; assets: string[]; id: Hex };

/** Where the declarations and feedback live: the identity `identity()` names. */
export type Identity = { chainId: number; identityRegistry: Address; agentId: bigint };

/** An attester's latest feedback with `tag1 = TAG` and `tag2 = id`, revoked included, and its file when it has one. */
export type Feedback = {
  attester: Address;
  index: bigint;
  value: bigint;
  decimals: number;
  revoked: boolean;
  file?: { bytes: Uint8Array; hash: Hex }; // fetched from feedbackURI; hash is the on-chain feedbackHash
};

export type Statement = { kind: "confirm" | "dispute" | "none"; why: string };

export type Verdict = { attested: boolean; confirmedBy: Address[]; disputedBy: Address[]; why: string };

/** Decodes a `funding-destination:<label>` value. Null if it does not decode or is not well formed. */
export function declaration(label: string, value: Hex): Declaration | null {
  try {
    const [account, assets] = decodeAbiParameters([{ type: "string" }, { type: "string[]" }], value);
    return wellFormed(account, assets) ? { label, account, assets: [...assets], id: keccak256(value) } : null;
  } catch {
    return null;
  }
}

/** At least one asset, each on the account's chain (FundingDestinations.wellFormed). */
export function wellFormed(account: string, assets: readonly string[]): boolean {
  const cut = account.lastIndexOf(":");
  if (assets.length === 0 || cut < 1) return false;
  const prefix = `${account.slice(0, cut)}/`;
  return assets.every((a) => a.length > prefix.length && a.startsWith(prefix));
}

/** What an attester's latest feedback says about the declaration, at `now`. */
export function statement(f: Feedback, d: Declaration, idn: Identity, now: Date): Statement {
  if (f.revoked) return { kind: "none", why: "revoked" };
  if (f.value === 0n) return { kind: "dispute", why: "disputed" };
  if (f.value !== 100n || f.decimals !== 0) return { kind: "none", why: "not a confirm" };
  const problem = fileProblem(f, d, idn, now);
  return problem ? { kind: "none", why: problem } : { kind: "confirm", why: "confirmed" };
}

/** Why a confirm's file does not back it, or null if it does. */
export function fileProblem(f: Feedback, d: Declaration, idn: Identity, now: Date): string | null {
  if (!f.file) return "no file";
  if (keccak256(f.file.bytes) !== f.file.hash.toLowerCase()) return "file does not match feedbackHash";
  let j: any;
  try {
    j = JSON.parse(new TextDecoder().decode(f.file.bytes));
  } catch {
    return "file is not JSON";
  }
  const caip10 = (a: string) => `eip155:${idn.chainId}:${a.toLowerCase()}`;
  const same =
    String(j?.agentRegistry).toLowerCase() === caip10(idn.identityRegistry) &&
    String(j?.agentId) === idn.agentId.toString() &&
    String(j?.clientAddress).toLowerCase() === caip10(f.attester) &&
    j?.value === 100 &&
    j?.valueDecimals === 0 &&
    j?.tag1 === TAG &&
    j?.tag2 === d.id;
  if (!same) return "file does not match the feedback";
  const dest = j.fundingDestination;
  if (dest?.account !== d.account || JSON.stringify(dest?.assets) !== JSON.stringify(d.assets)) {
    return "file does not match the declaration";
  }
  const a = j.attestation;
  if (a?.reason !== "verified") return "file does not say verified";
  const checked = utc(a?.checkedAt);
  const expires = utc(a?.expiresAt);
  if (checked === null || expires === null || checked > now.getTime() || checked >= expires) {
    return "file has no valid checkedAt and expiresAt";
  }
  if (expires <= now.getTime()) return "expired";
  return null;
}

/** Milliseconds of a real ISO 8601 date and time in UTC ("…Z"); null otherwise (not a date, or one like 25:00 or Feb 30 that
 *  would roll over), so every reader reads the same instant. */
function utc(s: unknown): number | null {
  if (typeof s !== "string" || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$/.test(s)) return null;
  const t = Date.parse(s);
  return Number.isNaN(t) || new Date(t).toISOString().slice(0, 19) !== s.slice(0, 19) ? null : t;
}

/** Attested: at least one trusted attester confirms and none disputes. `latest`: the trusted attesters' latest feedback only. */
export function verdict(d: Declaration, latest: Feedback[], idn: Identity, now: Date): Verdict {
  const confirmedBy: Address[] = [];
  const disputedBy: Address[] = [];
  const notes: string[] = [];
  for (const f of latest) {
    const s = statement(f, d, idn, now);
    if (s.kind === "confirm") confirmedBy.push(f.attester);
    else if (s.kind === "dispute") disputedBy.push(f.attester);
    else notes.push(`${f.attester}: ${s.why}`);
  }
  if (disputedBy.length) return { attested: false, confirmedBy, disputedBy, why: `disputed by ${disputedBy.join(", ")}` };
  if (!confirmedBy.length) {
    return { attested: false, confirmedBy, disputedBy, why: notes.length ? `no confirm (${notes.join("; ")})` : "no confirm" };
  }
  return { attested: true, confirmedBy, disputedBy, why: `confirmed by ${confirmedBy.join(", ")}` };
}
