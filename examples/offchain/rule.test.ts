import { describe, expect, test } from "bun:test";
import Ajv2020 from "ajv/dist/2020";
import { type Address, encodeAbiParameters, keccak256 } from "viem";
import { attestationFile, next } from "./attester";
import { type Feedback, type Identity, declaration, endorsementKey, statement, verdict, wellFormed } from "./rule";
import confirmSample from "./samples/confirm.json";
import disputeSample from "./samples/dispute.json";
import schema from "./attestation.schema.json";

const idn: Identity = { chainId: 1329, identityRegistry: "0x0000000000000000000000000000000000008004", agentId: 22n };
const attester: Address = "0x2222222222222222222222222222222222222222";
const other: Address = "0x3333333333333333333333333333333333333333";
const usdc = "eip155:8453/erc20:0x833589fcd6edb6e08f4c7c32d4f71b54bda02913";
const value = encodeAbiParameters([{ type: "string" }, { type: "string[]" }], ["eip155:8453:0x1111111111111111111111111111111111111111", [usdc]]);
const d = declaration("payments", value)!;
const now = new Date("2026-12-10T00:00:00Z");

const withFile = (json: unknown, f: Partial<Feedback> = {}): Feedback => {
  const bytes = new TextEncoder().encode(JSON.stringify(json));
  return { attester, index: 1n, value: 100n, decimals: 0, revoked: false, file: { bytes, hash: keccak256(bytes) }, ...f };
};

describe("declarations", () => {
  test("decode, id, well formed", () => {
    expect(d.id).toBe(keccak256(value));
    expect(d.id).toBe(confirmSample.tag2 as `0x${string}`);
    expect(wellFormed("eip155:8453:0x11", [usdc])).toBe(true);
    expect(wellFormed("eip155:8453:0x11", [])).toBe(false);
    expect(wellFormed("eip155:1:0x11", [usdc])).toBe(false);
    expect(declaration("x", "0x1234")).toBeNull();
  });

  test("endorsement key", () => {
    expect(endorsementKey(1329, "0xAbCdEf0000000000000000000000000000000001")).toBe(
      "token:eip155:1329:0xabcdef0000000000000000000000000000000001",
    );
  });
});

describe("statements", () => {
  test("the sample confirm confirms, until it expires or is revoked", () => {
    expect(statement(withFile(confirmSample), d, idn, now).kind).toBe("confirm");
    expect(statement(withFile(confirmSample), d, idn, new Date("2026-12-16T00:00:00Z")).why).toBe("expired");
    expect(statement(withFile(confirmSample, { revoked: true }), d, idn, now).kind).toBe("none");
  });

  test("a confirm needs a file that matches its hash, the feedback and the declaration", () => {
    expect(statement(withFile(confirmSample, { file: undefined }), d, idn, now).why).toBe("no file");
    const f = withFile(confirmSample);
    expect(statement({ ...f, file: { ...f.file!, hash: keccak256("0x00") } }, d, idn, now).why).toBe("file does not match feedbackHash");
    expect(statement(withFile(confirmSample, { attester: other }), d, idn, now).why).toBe("file does not match the feedback");
    const moved = { ...confirmSample, fundingDestination: { ...confirmSample.fundingDestination, account: "eip155:8453:0x9" } };
    expect(statement(withFile(moved), d, idn, now).why).toBe("file does not match the declaration");
  });

  test("times are UTC, checkedAt is not in the future or after expiresAt", () => {
    const at = (checkedAt: string, expiresAt: string) => ({ ...confirmSample, attestation: { ...confirmSample.attestation, checkedAt, expiresAt } });
    const bad = "file has no valid checkedAt and expiresAt";
    expect(statement(withFile(at("2026-12-09T00:00:00", "2026-12-16T00:00:00Z")), d, idn, now).why).toBe(bad);
    expect(statement(withFile(at("2026-12-11T00:00:00Z", "2026-12-16T00:00:00Z")), d, idn, now).why).toBe(bad);
    expect(statement(withFile(at("2026-12-09T00:00:00Z", "2026-12-09T00:00:00Z")), d, idn, now).why).toBe(bad);
    // Not real dates: never "a confirm that never expires", never a rolled-over instant.
    expect(statement(withFile(at("2026-12-09T00:00:00Z", "2026-12-16T99:00:00Z")), d, idn, now).why).toBe(bad);
    expect(statement(withFile(at("2026-12-09T00:00:00Z", "2027-02-30T00:00:00Z")), d, idn, now).why).toBe(bad);
    expect(statement(withFile(at("2026-12-09T00:00:00Z", "2026-12-15T24:00:00Z")), d, idn, now).why).toBe(bad);
    expect(statement(withFile(at("2026-12-09T00:00:00.5Z", "2026-12-16T00:00:00.123Z")), d, idn, now).kind).toBe("confirm");
  });

  test("a dispute counts with or without its file", () => {
    expect(statement(withFile(disputeSample, { value: 0n }), d, idn, now).kind).toBe("dispute");
    expect(statement({ attester, index: 2n, value: 0n, decimals: 0, revoked: false }, d, idn, now).kind).toBe("dispute");
  });
});

describe("verdict", () => {
  test("one confirm and no dispute", () => {
    expect(verdict(d, [withFile(confirmSample)], idn, now).attested).toBe(true);
    expect(verdict(d, [], idn, now).attested).toBe(false);
    const dispute: Feedback = { attester: other, index: 1n, value: 0n, decimals: 0, revoked: false };
    const v = verdict(d, [withFile(confirmSample), dispute], idn, now);
    expect(v.attested).toBe(false);
    expect(v.disputedBy).toEqual([other]);
  });
});

describe("attester", () => {
  const day = 86_400_000;
  const confirmed = (expiresAt: Date) => ({ index: 1n, value: 100 as const, revoked: false, expiresAt });

  test("confirm, renew near expiry, otherwise leave it", () => {
    expect(next("verified", null, now, day)).toEqual({ kind: "confirm" });
    expect(next("verified", confirmed(new Date(now.getTime() + 5 * day)), now, day)).toEqual({ kind: "none" });
    expect(next("verified", confirmed(new Date(now.getTime() + day / 2)), now, day)).toEqual({ kind: "confirm" });
  });

  test("dispute what stopped holding, once", () => {
    expect(next("address-rotated", confirmed(new Date(now.getTime() + 5 * day)), now, day)).toEqual({ kind: "dispute", reason: "address-rotated" });
    expect(next("suspended", { index: 2n, value: 0, revoked: false }, now, day)).toEqual({ kind: "none" });
    expect(next("verified", { index: 2n, value: 0, revoked: false }, now, day)).toEqual({ kind: "confirm" });
  });

  test("when it cannot check: nothing, then revoke once the confirm lapsed", () => {
    expect(next("unknown", confirmed(new Date(now.getTime() + day)), now, day)).toEqual({ kind: "none" });
    expect(next("unknown", confirmed(new Date(now.getTime() - 1)), now, day)).toEqual({ kind: "revoke", index: 1n });
  });

  test("its files are what readers accept", () => {
    const file = attestationFile(idn, attester, d, {
      value: 100,
      reason: "verified",
      method: "example-platform-api/v1",
      now: new Date("2026-12-09T00:00:00Z"),
      expiresAt: new Date("2026-12-16T00:00:00Z"),
    });
    expect(statement(withFile(JSON.parse(file)), d, idn, now).kind).toBe("confirm");
  });
});

describe("schema", () => {
  const valid = new Ajv2020().compile(schema);

  test("the samples and the attester's files match it", () => {
    expect(valid(confirmSample)).toBe(true);
    expect(valid(disputeSample)).toBe(true);
    const file = attestationFile(idn, attester, d, { value: 0, reason: "suspended", method: "m", now });
    expect(valid(JSON.parse(file))).toBe(true);
  });

  test("a confirm needs expiresAt and verified; times are UTC", () => {
    const { expiresAt, ...noExpiry } = confirmSample.attestation;
    expect(valid({ ...confirmSample, attestation: noExpiry })).toBe(false);
    expect(valid({ ...confirmSample, attestation: { ...confirmSample.attestation, reason: "suspended" } })).toBe(false);
    expect(valid({ ...disputeSample, attestation: { ...disputeSample.attestation, reason: "verified" } })).toBe(false);
    expect(valid({ ...confirmSample, createdAt: "2026-12-09T00:00:00" })).toBe(false);
  });
});
