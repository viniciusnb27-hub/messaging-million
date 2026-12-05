import { describe, expect, it } from "vitest";
import { buildCsvReport, importInBatches } from "@/lib/eva/email-csv";

describe("email csv", () => {
  it("separa válidos, inválidos e duplicados", () => {
    const r = buildCsvReport([
      { email: "A@x.com", nome: "A" },
      { email: "a@x.com" },
      { email: "ruim" },
      { email: "" },
    ]);
    expect(r.valid).toHaveLength(1);
    expect(r.duplicates).toBe(1);
    expect(r.invalid.map((i) => i.line)).toEqual([4, 5]);
  });
  it("continua nos demais lotes quando um falha", async () => {
    const contacts = Array.from({ length: 600 }, (_, i) => ({
      email: `u${i}@x.com`,
      custom_vars: {},
    }));
    let call = 0;
    const progress: number[] = [];
    const r = await importInBatches(
      contacts,
      async (b) => {
        call += 1;
        if (call === 2) throw new Error("x");
        return { imported: b.length };
      },
      (d) => progress.push(d),
    );
    expect(r.imported).toBe(350);
    expect(r.failedBatches).toEqual([{ batch: 2, first: 251, last: 500 }]);
    expect(progress).toEqual([1, 2, 3]);
  });
});
