// The chain reads behind the rule: token -> identity -> endorsement -> declarations -> trusted attesters' latest feedback and files.

import {
  type Address,
  type Hex,
  type PublicClient,
  decodeAbiParameters,
  parseAbi,
  parseAbiItem,
  toFunctionSelector,
} from "viem";
import { type Declaration, type Feedback, type Identity, INDEX_KEY, KEY_PREFIX, TAG, declaration, endorsementKey } from "./rule";

const TOKEN = parseAbi([
  "function supportsInterface(bytes4 interfaceId) view returns (bool)",
  "function identity() view returns (bytes4 scheme, bytes id)",
]);
const TOKEN_IDENTITY_REGISTRY = parseAbi(["function identityOf(address token) view returns (bytes4 scheme, bytes id)"]);
const IDENTITY_REGISTRY = parseAbi(["function getMetadata(uint256 agentId, string metadataKey) view returns (bytes)"]);
const REPUTATION_REGISTRY = parseAbi([
  "function getIdentityRegistry() view returns (address)",
  "function readAllFeedback(uint256 agentId, address[] clientAddresses, string tag1, string tag2, bool includeRevoked) view returns (address[] clients, uint64[] feedbackIndexes, int128[] values, uint8[] valueDecimals, string[] tag1s, string[] tag2s, bool[] revokedStatuses)",
]);
const NEW_FEEDBACK = parseAbiItem(
  "event NewFeedback(uint256 indexed agentId, address indexed clientAddress, uint64 feedbackIndex, int128 value, uint8 valueDecimals, string indexed indexedTag1, string tag1, string tag2, string endpoint, string feedbackURI, bytes32 feedbackHash)",
);

const ERC8004 = "0x00001f44";
/** type(ITokenIdentity).interfaceId: its one function's selector. */
const ITOKEN_IDENTITY = toFunctionSelector("identity()");

/** The token's ERC-8004 identity: the token first, then a TokenIdentityRegistry if given. Null: none, or another scheme. */
export async function identityOf(client: PublicClient, token: Address, tokenIdentityRegistry?: Address): Promise<Identity | null> {
  const supported = await client
    .readContract({ address: token, abi: TOKEN, functionName: "supportsInterface", args: [ITOKEN_IDENTITY] })
    .catch(() => false);
  let scheme: Hex;
  let id: Hex;
  if (supported) {
    [scheme, id] = await client.readContract({ address: token, abi: TOKEN, functionName: "identity" });
  } else if (tokenIdentityRegistry) {
    [scheme, id] = await client.readContract({
      address: tokenIdentityRegistry,
      abi: TOKEN_IDENTITY_REGISTRY,
      functionName: "identityOf",
      args: [token],
    });
  } else {
    return null;
  }
  if (scheme.toLowerCase() !== ERC8004) return null;
  const [chainId, identityRegistry, agentId] = decodeAbiParameters(
    [{ type: "uint256" }, { type: "address" }, { type: "uint256" }],
    id,
  );
  return { chainId: Number(chainId), identityRegistry, agentId };
}

/** Whether the identity endorses the token (on `tokenChainId`). `client` is on the identity's chain. */
export async function endorsed(client: PublicClient, idn: Identity, tokenChainId: number, token: Address): Promise<boolean> {
  const value = await client.readContract({
    address: idn.identityRegistry,
    abi: IDENTITY_REGISTRY,
    functionName: "getMetadata",
    args: [idn.agentId, endorsementKey(tokenChainId, token)],
  });
  return value !== "0x";
}

/**
 * The listed labels and their declarations (null: missing, undecodable or not well formed). Null if there is no index, or it does
 * not decode. `client` is on the identity's chain.
 */
export async function destinations(
  client: PublicClient,
  idn: Identity,
): Promise<{ label: string; declaration: Declaration | null }[] | null> {
  const get = (key: string) =>
    client.readContract({ address: idn.identityRegistry, abi: IDENTITY_REGISTRY, functionName: "getMetadata", args: [idn.agentId, key] });
  let labels: readonly string[];
  try {
    [labels] = decodeAbiParameters([{ type: "string[]" }], await get(INDEX_KEY));
  } catch {
    return null;
  }
  return Promise.all(labels.map(async (label) => ({ label, declaration: declaration(label, await get(KEY_PREFIX + label)) })));
}

export type ReadOptions = {
  /** The Reputation Registry the reader trusts on the identity's chain. Never one named by the token or the identity. */
  reputation: Address;
  /** Where to look for NewFeedback logs from (e.g. the registry's deployment block). A range-limited RPC needs an indexer. */
  fromBlock: bigint;
  /** Fetches a trusted attester's feedbackURI (https, or ipfs through a gateway). */
  fetchFile: (uri: string) => Promise<Uint8Array>;
};

/**
 * Each trusted attester's latest feedback on a declaration, revoked included, with the file of each unrevoked confirm.
 */
export async function latestFeedback(
  client: PublicClient,
  idn: Identity,
  attesters: Address[],
  d: Declaration,
  o: ReadOptions,
): Promise<Feedback[]> {
  if (attesters.length === 0) return []; // an empty list would return everyone's feedback
  const registry = await client.readContract({ address: o.reputation, abi: REPUTATION_REGISTRY, functionName: "getIdentityRegistry" });
  if (registry.toLowerCase() !== idn.identityRegistry.toLowerCase()) throw new Error("reputation registry serves another identity registry");

  const [clients, indexes, values, decimals, , , revoked] = await client.readContract({
    address: o.reputation,
    abi: REPUTATION_REGISTRY,
    functionName: "readAllFeedback",
    args: [idn.agentId, attesters, TAG, d.id, true],
  });
  const latest = new Map<string, Feedback>();
  clients.forEach((attester, i) => {
    const prev = latest.get(attester.toLowerCase());
    if (!prev || indexes[i] > prev.index) {
      latest.set(attester.toLowerCase(), { attester, index: indexes[i], value: values[i], decimals: decimals[i], revoked: revoked[i] });
    }
  });

  for (const f of latest.values()) {
    if (f.revoked || f.value !== 100n) continue;
    const logs = await client.getLogs({
      address: o.reputation,
      event: NEW_FEEDBACK,
      args: { agentId: idn.agentId, clientAddress: f.attester, indexedTag1: TAG },
      fromBlock: o.fromBlock,
    });
    const log = logs.find((l) => l.args.feedbackIndex === f.index);
    if (log?.args.feedbackURI && log.args.feedbackHash) {
      const bytes = await o.fetchFile(log.args.feedbackURI).catch(() => undefined);
      if (bytes) f.file = { bytes, hash: log.args.feedbackHash };
    }
  }
  return [...latest.values()];
}
