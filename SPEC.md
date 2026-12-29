---
title: Token Identity and Attested Funding
description: A token names the identity it belongs to; the identity declares where its funding goes; anyone attests those destinations.
status: Draft
type: Standards Track
category: ERC
requires: 20, 165, 8004
---

## Abstract

1. **Who a token belongs to.** The token names an identity (`identity()`), and the identity endorses it; ERC-8004 agents are the
   first scheme.
2. **Where that identity's funding goes.** The identity declares each funding destination (an account on any chain and the assets
   it accepts) in its ERC-8004 record. **Anyone** may attest it with ERC-8004 feedback; readers choose which attesters they trust.

The token enforces nothing. It stays a plain ERC-20 plus one view.

## Motivation

Tokens increasingly fund a business or an agent. A reader cannot tell which token belongs to whom, where its money is meant to go,
or whether that destination really belongs to the business.

- **The destination is often elsewhere:** on another chain, or a payment platform's deposit address reached by bridge. One address
  on the token's chain cannot describe it.
- **The destination often cannot sign.** A deposit address or a forwarding contract cannot prove itself the way ERC-8004's
  `agentWallet` requires. Someone else has to vouch for it.

ERC-8004 already provides identities and public, revocable, reviewer-filtered feedback. This standard uses both.

## Specification

The key words "MUST", "MUST NOT", "SHOULD", "SHOULD NOT" and "MAY" are to be interpreted as described in RFC 2119 and RFC 8174.

### 1. Token identity

```solidity
interface ITokenIdentity is IERC165 {
    event IdentityUpdated(bytes4 indexed scheme, bytes id);
    function identity() external view returns (bytes4 scheme, bytes memory id);
}
```

- A compliant token MUST implement ERC-20 and ERC-165 and report `type(ITokenIdentity).interfaceId`.
- `identity()` MUST NOT revert. `scheme` says how to read `id`; each scheme has one canonical encoding.
- The token MUST emit `IdentityUpdated` when an identity is set or changed. It SHOULD never change, or only after a documented delay.

| Scheme | Value | `id` |
| --- | --- | --- |
| None | `0x00000000` | empty |
| ERC-8004 agent | `bytes4(uint32(8004))` = `0x00001f44` | `abi.encode(uint256 chainId, address identityRegistry, uint256 agentId)` |

A reader that does not know a scheme treats the token as having none.

**Endorsement.** Anyone can deploy a token naming any identity, so the link counts only once the identity endorses the token, by
setting the metadata key `token:eip155:<chainId>:<token>` (lowercase hex) to any non-empty value. A reader MUST NOT treat a token as
the identity's unless it is endorsed.

**Tokens that cannot implement the interface.** `TokenIdentityRegistry` holds the same link. It has no owner and SHOULD be deployed
at the same address on every chain. An entry can be set by the token itself, its ERC-173 `owner()`, its AccessControl
`DEFAULT_ADMIN_ROLE`, or `ADMIN_ROLE` with no execution delay in its AccessManager `authority()`; any of them can overwrite the
entry. Readers ask the token first.

### 2. Declared and attested funding destinations (ERC-8004)

A **destination** is an **account** (CAIP-10, e.g. `eip155:8453:<lowercase address>`, on any chain) and the **assets** it accepts
(CAIP-19, e.g. `eip155:8453/erc20:<lowercase address>`). Assets MUST be on the account's chain; there MUST be at least one.

**Declaring.** The identity's owner (or an approved operator) declares each destination under its own ERC-8004 metadata key and lists the labels:

```
key:   "funding-destination:<label>"      e.g. "funding-destination:payments"
value: abi.encode(string account, string[] assets)

key:   "funding-destinations"
value: abi.encode(string[] labels)       only listed labels count
```

**Attesting.** Any address MAY attest a destination with ERC-8004 feedback to the identity:

| `giveFeedback` field | Value |
| --- | --- |
| `value` | `100`: confirms the account belongs to the identity and accepts those assets; `0`: disputes it |
| `valueDecimals` | `0` |
| `tag1` | `"funding-destination"` |
| `tag2` | the declaration's id: `keccak256(value)` of its metadata value, as lowercase 0x-prefixed 64-digit hex |
| `feedbackURI`, `feedbackHash` | the attestation file (below) and `keccak256` of its exact bytes, even for content-addressed URIs: MUST on a confirm, SHOULD on a dispute |

Because `tag2` hashes the exact declaration, an attestation covers the account and its assets; any edit needs a new attestation.

**Attestation file.** ERC-8004's feedback file (its required fields, plus `tag1` and `tag2`), with:

```jsonc
{
  "attestation": {
    "checkedAt": "2026-12-09T00:00:00Z", // when the attester last checked (ISO 8601 date and time, UTC, ending in Z)
    "expiresAt": "2026-12-16T00:00:00Z", // when a confirm stops counting; MUST on a confirm
    "method": "example-platform-api/v1", // how it was checked; free-form
    "reason": "verified"                 // below
  },
  "fundingDestination": { "account": "eip155:8453:0x…", "assets": ["eip155:8453/erc20:0x…"] } // as declared
}
```

`attestation` is the same for any claim made this way; the other object is the claim's own. Other claims (e.g. that the identity's
operator passed KYC) MAY reuse `attestation` under their own `tag1`. `reason` is `verified` on a confirm; on a dispute, one of
`suspended` (the account exists but must not be paid now), `deleted`, `address-rotated` (the identity was moved to another account),
`mismatch` (not the identity's account, or it does not accept those assets) or `other`.

**Keeping it current.** Feedback cannot be edited: an attester changes its statement with new feedback (its latest counts) or by
revoking. Attesters re-check off chain and:

- **renew** a confirm with a new one before `expiresAt`, and confirm again if a disputed declaration holds again;
- **dispute** a declaration that stopped holding (suspended, deleted, rotated), not only revoke, so that re-declaring the same value
  later does not revive the confirm;
- **revoke** when they no longer vouch either way;
- while they cannot check (e.g. the platform is down), do nothing until `expiresAt`, then revoke (contracts cannot see it).

The file MUST be retrievable before its feedback is given: a renewal whose file cannot be fetched replaces a good confirm.

After a rotation the identity declares the new account and attesters confirm the new declaration; payers hold in between.

**Which registries.** A reader MUST read declarations from the Identity Registry `identity()` names, and feedback from a Reputation
Registry it trusts on that chain (the canonical deployment) whose `getIdentityRegistry()` is that Identity Registry. A reader MUST NOT take a Reputation Registry
address from the token or the identity: anyone can deploy one that returns invented feedback.

**Verification (off chain).** An attester's **statement** about a declaration is its latest feedback to the identity with that
`tag1` and `tag2`, revoked included (highest `feedbackIndex`). An unrevoked value `0` disputes, with or without a file. An unrevoked
`(100, 0)` confirms only if its attestation file was fetched, matches `feedbackHash`, agrees with the feedback (`agentRegistry`,
`agentId`, `clientAddress`, `value`, `valueDecimals`, `tag1`, `tag2`) and the declaration (`account`, `assets`), says `verified`, and `checkedAt` ≤ now < `expiresAt`.
Anything else is no statement. For a reader's trusted attesters, the destination under `label` is **attested** when:

1. `funding-destinations` lists `label`, and `funding-destination:<label>` holds a well-formed declaration;
2. at least one trusted attester confirms and none disputes.

Readers MAY also refuse confirms older (by `checkedAt`) than a limit of their own.

**Contracts.** ERC-8004 stores neither the file nor a time, so a contract cannot tell whether a destination is attested. A contract
MUST NOT start paying a destination, or switch to one, because of an on-chain read. It MAY stop paying on bad news it can read (the
label unlisted, the declaration's id changed, a trusted attester's latest feedback for the id revoked or disputing); a stopped
contract resumes only as it starts, after an off-chain check. On chain, `readAllFeedback` returns every renewal (unbounded), and
with no attesters given, everyone's feedback: pass only trusted attesters. A contract that pays a destination SHOULD fix the
account and its id at setup, change them only after a delay, and let each payee claim what it is owed (`FeeSplitterVault` in
`examples/`).

`FundingDestinations` (in `src/`) gives the keys, the encoding, the id and a well-formedness check (`wellFormed`).

## Rationale

- **No funding address on the token.** One address on the token's chain cannot describe a destination elsewhere, or several, and a
  second copy drifts from the identity's record. The token says who; the identity says where.
- **The identity declares; anyone attests; readers choose.** The declaration keeps consent with the identity. Restricting attesters
  would make this standard pick winners.
- **ERC-8004 feedback, not a new registry.** Public, revocable, filtered by reviewer, and it stores on chain the two fields that
  matter: `tag2` (which declaration) and `value` (confirm or dispute). The identity is already in ERC-8004, so attestations sit
  beside it rather than in a second system.
- **Attested by hash, one key per destination.** The attestation covers the assets as well as the account, any edit invalidates it,
  and each destination has its own attesters.
- **Off chain decides; contracts only stop.** Expiry, file checks and choosing attesters need data and judgment a contract does not
  have, and most destinations are on another chain anyway. Bad news needs neither: failing closed is always safe.
- **Funding flows are out of scope.** A token cannot enforce where its fees go. This standard says who a token belongs to and
  where that identity's funding should go; how funds get there, and how to index them, is left to applications.
- **Prior work.** Launchpads (Clanker, Flaunch, Zora) already route trading fees to creators, but nothing says whose a destination
  is. EAS attests arbitrary claims, and ERC-7572 links a contract to metadata. This standard ties a token, its identity and its
  funding destinations together.

## Reference code

- [`src/`](src): `ITokenIdentity`, the ERC-8004 calls used (`IERC8004`), `FundingDestinations` and `TokenIdentityRegistry`.
- [`examples/`](examples), not part of the standard: `ExampleToken`, `FeeSplitterVault` (splits a token's fees; a share can pay the
  identity's destination), `LpFeeLocker` (locked LP fees, paid to the vault), `ExampleLauncher`.
- [`examples/offchain/`](examples/offchain), not part of the standard: the off-chain verification rule and a payer's forward-or-hold
  check in TypeScript, an attester's renew/dispute/revoke step, and the attestation file's JSON Schema with samples.
- [`test/TokenIdentity.t.sol`](test/TokenIdentity.t.sol) checks the stored-fields part of the rule against a mock ERC-8004.

## Walkthrough

1. The identity registers in ERC-8004.
2. Its owner declares each funding destination and lists the labels.
3. Attesters check each declaration (e.g. that a deposit address belongs to the business's platform account), confirm it with a
   file that expires, renew it, and dispute it when it stops holding.
4. A launcher deploys the token with `identity()`, and fee earners that pay the destinations. The identity endorses the token.
5. A reader (off chain) goes token → `identity()` → endorsement → declared destinations → statements of attesters it trusts →
   files, and pays only an attested destination.

## Security considerations

- **Attesters are chosen by the reader.** Anyone can attest anything, including the identity's owner from another key. A reader
  SHOULD NOT accept attestations from unknown addresses.
- **Stale and revived attestations.** Expiry lives only in the file, so on-chain reads lag until attesters revoke; hence contracts
  only stop. An owner who re-declares an earlier value revives on-chain confirms never revoked; disputing what stopped holding
  prevents it.
- **Missing files.** A confirm whose file cannot be fetched is no statement off chain; attesters SHOULD host files durably (e.g.
  IPFS).
- **Rotation.** Deposit addresses change. Payers SHOULD re-check a destination before paying, not only at setup.
- **Shared accounts.** An account that receives for many parties (e.g. an omnibus address told apart by memo) cannot be attested
  for one identity; don't declare one.
- **Malformed values.** A declaration or index that does not decode makes `abi.decode` revert; on-chain readers SHOULD guard it.
- **Identity transfer.** ERC-8004 keeps metadata other than `agentWallet` across a transfer, so declarations and endorsements survive
  a sale. Readers that care SHOULD check when the owner changed.
- **Wrong assets.** A destination may lose an asset it does not accept. Payers MUST send only an attested asset.
- **An attested destination is not a payment.** It says where funding should go, not that any was sent.
- **ERC-8004 is a draft.** The calls used here may change with it.

## Copyright

Copyright and related rights waived via [CC0](https://creativecommons.org/publicdomain/zero/1.0/).
