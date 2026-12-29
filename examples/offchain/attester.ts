// One step of an attester (SPEC.md, "Keeping it current"): check a declaration at its source, then confirm (or renew), dispute,
// revoke or do nothing. Any provider can run one; the source is whatever it checks against (a payments platform, a host, …).

import { type Account, type Address, type Chain, type Transport, type WalletClient, keccak256, parseAbi } from "viem";
import { type Declaration, type Identity, TAG } from "./rule";

const REPUTATION_REGISTRY = parseAbi([
  "function giveFeedback(uint256 agentId, int128 value, uint8 valueDecimals, string tag1, string tag2, string endpoint, string feedbackURI, bytes32 feedbackHash)",
  "function revokeFeedback(uint256 agentId, uint64 feedbackIndex)",
]);

/** What the source says about a declaration's account and assets. `unknown`: it could not be checked (e.g. the source is down). */
export type Check = "verified" | "suspended" | "deleted" | "address-rotated" | "mismatch" | "other" | "unknown";
export type DisputeReason = Exclude<Check, "verified" | "unknown">;

export type Source = { method: string; check(d: Declaration): Promise<Check> };

/** This attester's latest feedback on the declaration, from its own records. Null: none yet. */
export type Mine = { index: bigint; revoked: boolean } & ({ value: 100; expiresAt: Date } | { value: 0 }) | null;

export type Action =
  | { kind: "confirm" }
  | { kind: "dispute"; reason: DisputeReason }
  | { kind: "revoke"; index: bigint }
  | { kind: "none" };

/** The next action, given what the source says now and what this attester said last. */
export function next(check: Check, mine: Mine, now: Date, renewWithinMs: number): Action {
  const live = mine && !mine.revoked ? mine : null;
  const msLeft = live?.value === 100 ? live.expiresAt.getTime() - now.getTime() : 0;
  if (check === "verified") return msLeft > renewWithinMs ? { kind: "none" } : { kind: "confirm" };
  if (check === "unknown") return live?.value === 100 && msLeft <= 0 ? { kind: "revoke", index: live.index } : { kind: "none" };
  return live?.value === 0 ? { kind: "none" } : { kind: "dispute", reason: check };
}

/** The attestation file (SPEC.md, "Attestation file"). */
export function attestationFile(
  idn: Identity,
  attester: Address,
  d: Declaration,
  a: { value: 100 | 0; reason: "verified" | DisputeReason; method: string; now: Date; expiresAt?: Date },
): string {
  if (idn.agentId > BigInt(Number.MAX_SAFE_INTEGER)) throw new Error("agentId does not fit a JSON number");
  const caip10 = (x: string) => `eip155:${idn.chainId}:${x.toLowerCase()}`;
  return JSON.stringify({
    agentRegistry: caip10(idn.identityRegistry),
    agentId: Number(idn.agentId),
    clientAddress: caip10(attester),
    createdAt: a.now.toISOString(),
    value: a.value,
    valueDecimals: 0,
    tag1: TAG,
    tag2: d.id,
    attestation: { checkedAt: a.now.toISOString(), expiresAt: a.expiresAt?.toISOString(), method: a.method, reason: a.reason },
    fundingDestination: { account: d.account, assets: d.assets },
  });
}

/** Checks the declaration and sends the next action. `publish` stores the file (e.g. on IPFS) and returns its URI. */
export async function step(
  wallet: WalletClient<Transport, Chain, Account>,
  reputation: Address,
  idn: Identity,
  d: Declaration,
  source: Source,
  mine: Mine,
  o: { ttlMs: number; renewWithinMs: number; publish: (bytes: Uint8Array) => Promise<string>; now?: Date },
): Promise<Action> {
  const now = o.now ?? new Date();
  const action = next(await source.check(d), mine, now, o.renewWithinMs);
  if (action.kind === "revoke") {
    await wallet.writeContract({ address: reputation, abi: REPUTATION_REGISTRY, functionName: "revokeFeedback", args: [idn.agentId, action.index] });
  } else if (action.kind !== "none") {
    const value = action.kind === "confirm" ? 100 : 0;
    const reason = action.kind === "confirm" ? "verified" : action.reason;
    const expiresAt = action.kind === "confirm" ? new Date(now.getTime() + o.ttlMs) : undefined;
    const bytes = new TextEncoder().encode(attestationFile(idn, wallet.account.address, d, { value, reason, method: source.method, now, expiresAt }));
    const uri = await o.publish(bytes);
    await wallet.writeContract({
      address: reputation,
      abi: REPUTATION_REGISTRY,
      functionName: "giveFeedback",
      args: [idn.agentId, BigInt(value), 0, TAG, d.id, "", uri, keccak256(bytes)],
    });
  }
  return action;
}
