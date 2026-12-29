# Off-chain example (not part of the standard)

The off-chain side of [`SPEC.md`](../../SPEC.md) in TypeScript ([viem](https://viem.sh)):

- `rule.ts`: the verification rule, as pure functions (declarations, statements, files, expiry, the verdict).
- `read.ts`: the chain reads: token → `identity()` → endorsement → declared destinations → trusted attesters' latest feedback and files.
- `should-forward.ts`: a payer's check before forwarding a token's fees: forward or hold, with the reason, per destination.
- `attester.ts`: one attester step: check a declaration at its source, then confirm (or renew), dispute, revoke or do nothing.
- `attestation.schema.json` and `samples/`: the attestation file (JSON Schema, checked against the samples in the tests).

Contracts cannot run this rule (ERC-8004 stores neither the file nor a time): they may only stop paying on bad news (SPEC.md,
"Contracts").

```sh
bun install && bun test
TOKEN=0x… RPC_URL=… REPUTATION=0x… FROM_BLOCK=… ATTESTERS=0x…,0x… bun should-forward.ts
```
