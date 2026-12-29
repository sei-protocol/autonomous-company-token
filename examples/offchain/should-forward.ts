// A payer's check before forwarding a token's fees: forward or hold, with the reason, for each declared destination.
//
//   TOKEN=0x… RPC_URL=… REPUTATION=0x… FROM_BLOCK=… ATTESTERS=0x…,0x… bun should-forward.ts
//   optional: IDENTITY_RPC_URL (if the identity is on another chain), TOKEN_IDENTITY_REGISTRY, IPFS_GATEWAY

import { type Address, type PublicClient, createPublicClient, http } from "viem";
import { type ReadOptions, destinations, endorsed, identityOf, latestFeedback } from "./read";
import { verdict } from "./rule";

export type Decision = { label: string; account?: string; assets?: string[]; forward: boolean; why: string };

export async function shouldForward(
  tokenClient: PublicClient,
  identityClient: PublicClient,
  token: Address,
  attesters: Address[],
  o: ReadOptions & { tokenIdentityRegistry?: Address; now?: Date },
): Promise<Decision[]> {
  const idn = await identityOf(tokenClient, token, o.tokenIdentityRegistry);
  if (!idn) return [{ label: "*", forward: false, why: "the token names no ERC-8004 identity" }];
  if ((await identityClient.getChainId()) !== idn.chainId) throw new Error(`the identity is on chain ${idn.chainId}`);
  if (!(await endorsed(identityClient, idn, await tokenClient.getChainId(), token))) {
    return [{ label: "*", forward: false, why: "the identity does not endorse the token" }];
  }

  const declared = await destinations(identityClient, idn);
  if (!declared) return [{ label: "*", forward: false, why: "the identity declares no destinations" }];
  const out: Decision[] = [];
  for (const { label, declaration: d } of declared) {
    if (!d) {
      out.push({ label, forward: false, why: "declaration missing or not well formed" });
      continue;
    }
    const v = verdict(d, await latestFeedback(identityClient, idn, attesters, d, o), idn, o.now ?? new Date());
    // Forward only attested assets to an attested account, and check again before each payment, not only at setup.
    out.push({ label, account: d.account, assets: d.assets, forward: v.attested, why: v.why });
  }
  return out;
}

if (import.meta.main) {
  const env = (k: string) => process.env[k] || undefined;
  const need = (k: string) => env(k) ?? (console.error(`${k} is required`), process.exit(1));
  const tokenClient = createPublicClient({ transport: http(need("RPC_URL")) });
  const identityClient = env("IDENTITY_RPC_URL") ? createPublicClient({ transport: http(env("IDENTITY_RPC_URL")) }) : tokenClient;
  const gateway = env("IPFS_GATEWAY") ?? "https://ipfs.io";
  const decisions = await shouldForward(
    tokenClient,
    identityClient,
    need("TOKEN") as Address,
    need("ATTESTERS").split(",").map((a) => a.trim()) as Address[],
    {
      reputation: need("REPUTATION") as Address,
      fromBlock: BigInt(need("FROM_BLOCK")),
      tokenIdentityRegistry: env("TOKEN_IDENTITY_REGISTRY") as Address | undefined,
      // Only trusted attesters' files are fetched: https or ipfs, 10 s, 64 KB.
      fetchFile: async (uri) => {
        const url = uri.startsWith("ipfs://") ? `${gateway}/ipfs/${uri.slice(7)}` : uri;
        if (!url.startsWith("https://")) throw new Error(`not https or ipfs: ${uri}`);
        const res = await fetch(url, { signal: AbortSignal.timeout(10_000) });
        const bytes = new Uint8Array(await res.arrayBuffer());
        if (!res.ok || bytes.length > 65_536) throw new Error(`${res.status} ${uri}`);
        return bytes;
      },
    },
  );
  for (const d of decisions) console.log(`${d.forward ? "forward" : "hold   "}  ${d.label}  ${d.account ?? ""}  ${d.why}`);
}
