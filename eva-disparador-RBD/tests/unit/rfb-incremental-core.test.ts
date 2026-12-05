import { describe, expect, it } from "vitest";
import {
  canonicalRecord,
  decideManifest,
  diffRecords,
  normalizeCnpj,
  recordHash,
  ReleaseLedger,
} from "../../scripts/rfb-incremental/lib/core";

describe("RFB incremental core", () => {
  it("normalizes legacy and alphanumeric CNPJ as 14-position text", () => {
    expect(normalizeCnpj("12.345.678/0001-99")).toBe("12345678000199");
    expect(normalizeCnpj("00.000.000/E08G-12")).toBe("00000000E08G12");
    expect(() => normalizeCnpj("AB12")).toThrow("invalid_cnpj_format");
    expect(() => normalizeCnpj("00000000E08GAB")).toThrow("invalid_cnpj_format");
  });
  it("canonicalizes and hashes independent of key order and undefined fields", () => {
    expect(canonicalRecord({ cnpj: "12.345.678/0001-99", b: 2, a: 1 })).toBe(
      canonicalRecord({ a: 1, cnpj: "12345678000199", b: 2 }),
    );
    expect(recordHash({ cnpj: "12345678000199", a: 1, ignored: undefined })).toBe(
      recordHash({ a: 1, cnpj: "12345678000199" }),
    );
  });
  it("diffs records and never deletes missing records", () => {
    const result = diffRecords(
      [
        { cnpj: "12345678000199", a: 1 },
        { cnpj: "12345678000270", a: 1 },
      ],
      [
        { cnpj: "12345678000199", a: 2 },
        { cnpj: "00000000E08G12", a: 1 },
      ],
      { maxChangeRatio: 1 },
    );
    expect(result.counts).toEqual({ new: 1, changed: 1, unchanged: 0, missing: 1 });
    expect(result.changes.find((x) => x.kind === "missing")?.previous).toBeTruthy();
  });
  it("fails closed on anomalous volume, shrink and duplicate keys", () => {
    const previous = [
      { cnpj: "12345678000199", a: 1 },
      { cnpj: "12345678000270", a: 1 },
    ];
    expect(
      diffRecords(previous, [{ cnpj: "12345678000199", a: 1 }], {
        maxChangeRatio: 0.2,
      }).accepted,
    ).toBe(false);
    expect(() => diffRecords(previous, [...previous, previous[0]])).toThrow("duplicate_cnpj");
  });
  it("makes completed releases idempotent and failed releases retryable", () => {
    const ledger = new ReleaseLedger();
    expect(ledger.begin("r1")).toBe(true);
    expect(ledger.begin("r1")).toBe(false);
    ledger.fail("r1");
    expect(ledger.begin("r1")).toBe(true);
    ledger.complete("r1");
    expect(ledger.begin("r1")).toBe(false);
  });
  it("decides manifest using checksum then trustworthy metadata", () => {
    expect(
      decideManifest({ name: "x", size: 2, sha256: "aa" }, { name: "x", size: 3, sha256: "AA" }),
    ).toBe("unchanged");
    expect(decideManifest({ name: "x", size: 2 }, { name: "x", size: 2 })).toBe("changed");
  });
});
