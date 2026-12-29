[![Autonomous Company Tokens](images/og.png)](https://openact.so)

# Autonomous Company Tokens

*Sei Research*

The autonomous economy is arriving. Agents are acquiring customers and generating revenue all without humans in the loop. We expect
an unprecedented wave of company formation as intelligence becomes a commodity, leaving access to capital as the only constraint.
Public token markets offer a path to autonomous financing, from token issuance to settlement in a company's treasury. Yet ERC-20
alone establishes no verifiable link between a token and a company.

We propose Autonomous Company Tokens (ACTs) for the identification and funding of autonomous companies. The ACT standard extends
ERC-20 with `identity()`, which references the company's [ERC-8004](https://eips.ethereum.org/EIPS/eip-8004) identity. That
identity can be attributed to the token. The company declares its funding destinations and the assets it accepts. Third parties
attest to these declarations via ERC-8004 feedback, even for deposit addresses the company cannot sign from. A hash binds each
attestation to the declared account and assets. The accompanying utilities direct a portion of the token's trading fees to the
company following off-chain verification of its funding destination.

At sufficiently low operating costs, an autonomous company could finance its entire operation through the attention it attracts
and no humans in the loop. The company can in turn fund token buybacks. We believe ACTs provide a missing component of the agent
economy. ACT v1 is the first of several planned releases.

```solidity
interface ITokenIdentity is IERC165 {
    event IdentityUpdated(bytes4 indexed scheme, bytes id);
    function identity() external view returns (bytes4 scheme, bytes memory id);
}
```

## How it works

1. **The token names its identity** with `identity()`, and the identity endorses the token.
2. **The identity lists its funding destinations** in its ERC-8004 metadata: an account on any chain (e.g. a payment platform's
   deposit address) and the assets it accepts.
3. **Anyone attests them** with ERC-8004 feedback (`tag1 = "funding-destination"`, 100 confirms, 0 disputes). `tag2` is the
   declaration's hash, so any edit of the account or assets needs a new attestation. Each confirm is backed by a file that expires
   (`checkedAt`, `expiresAt`, `method`, `reason`; see [`samples/confirm.json`](examples/offchain/samples/confirm.json)).
   Attesters re-check off chain: renew, dispute what stopped holding (account suspended or deleted, address rotated), revoke what
   lapsed. Readers choose which attesters they trust.
4. **Whether a destination is attested is an off-chain check** (file, hash, expiry). Contracts cannot see expiry, so they never
   start paying from an on-chain read; they may only stop on bad news (a trusted attester's revoke or dispute, a changed
   declaration, a destination no longer listed).

## Trading fees to the business

The examples show one way to send a token's trading fees to its identity's destination:

- `LpFeeLocker` holds the token's LP positions forever and sends their fees to a `FeeSplitterVault`.
- The vault splits them; a share pays the destination (or a forwarder to it), fixed at launch and changed only after a delay.
- A payer (e.g. a keeper forwarding to a deposit address on another chain) runs the off-chain check before each payment:
  forward if attested, otherwise hold. `examples/offchain/should-forward.ts` does this.

## Trust model

- **Identity owner** endorses the token and declares destinations, and can change either; a changed destination needs new
  attestations.
- **Attesters** vouch that a destination belongs to the company. Nothing proves it on chain; readers choose whom to trust.
- **Payer** (e.g. a keeper) forwards only after a fresh off-chain check, and holds otherwise.
- **Vault admin** can change the fee split, applied after a delay (1 hour to 30 days) that holders can see.
- **Payment platform** holds what reaches its deposit address, like any custodial account.

## Layout

- [`SPEC.md`](SPEC.md): the standard, *Token Identity and Attested Funding* (draft).
- [`src/`](src): the interface, the destination helpers and the token identity registry.
- [`examples/`](examples): a token, the fee-splitting vault, the LP locker and a launcher. Not part of the standard.
- [`examples/offchain/`](examples/offchain): the off-chain check, an attester step, and the attestation file's JSON Schema with samples, in TypeScript.

## Build and test

Requires [Foundry](https://getfoundry.sh) and, for the off-chain example, [Bun](https://bun.sh).

```sh
git clone --recurse-submodules https://github.com/sei-protocol/autonomous-company-token.git
cd autonomous-company-token
forge test
cd examples/offchain && bun install && bun test
```

## Status

ACT v1. The spec is a draft, as ERC-8004 still is. Not audited yet.

## Authors

Ben Marsh (Sei Research, University of Portsmouth) and Alejandro Ranchal-Pedrosa (Sei Research).

## License

The code is licensed under [Apache-2.0](LICENSE). The specification ([`SPEC.md`](SPEC.md)) is released under
[CC0](https://creativecommons.org/publicdomain/zero/1.0/).
