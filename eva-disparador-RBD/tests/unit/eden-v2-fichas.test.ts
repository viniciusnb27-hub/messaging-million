import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import {
  GENERATED_PATH,
  readFichas,
  renderGeneratedModule,
  sellerFichas,
  validateFichas,
} from "../../scripts/eden-v2/fichas.mjs";

const root = join(__dirname, "..", "..");
const fichas = readFichas(root);

describe("Éden v2 fichas", () => {
  it("have valid headers and C-Level approval when vigente", () => {
    expect(fichas.length).toBeGreaterThan(0);
    expect(validateFichas(fichas)).toEqual([]);
  });

  it("keep internal sheets out of the seller text", () => {
    const ids = sellerFichas(fichas).map((f) => f.meta.id);
    expect(ids).not.toContain("tele-contrato-lsx");
    expect(ids).not.toContain("tele-publico-disparo");
    expect(ids).toContain("venda-quem-vende");
  });

  it("never sell plan prices by hand nor old promotions", () => {
    for (const f of sellerFichas(fichas)) {
      expect(f.body, f.file).not.toMatch(/R\$\s?(39|59|89|99),90\s*\/?\s*m[eê]s/i);
      expect(f.body, f.file).not.toMatch(/de R\$\s?\d+[.,]?\d*\s+por\s+R\$/i);
      expect(f.body, f.file).not.toMatch(/7 dias gr[aá]tis/i);
    }
  });

  it("generated seller module is up to date (run scripts/eden-v2/build-vendedora.mjs)", () => {
    const current = readFileSync(join(root, GENERATED_PATH), "utf8").replace(/\r\n/g, "\n");
    expect(current).toBe(renderGeneratedModule(fichas));
  });
});
