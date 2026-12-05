import { describe, expect, it } from "vitest";
import {
  describeDuplicateTaxReference,
  describeTaxReferenceError,
  findTaxReferenceOnDate,
  pickCurrentTaxReference,
} from "@/lib/eva/franchise-reference-errors";
import type { FranchiseTaxReference } from "@/lib/eva/revenda-client";

const ref = (id: string, effectiveFrom: string, rateBps = 1550): FranchiseTaxReference => ({
  id,
  version: `v-${id}`,
  taxRegime: "SIMPLES_NACIONAL",
  regimeDetail: "Anexo V, faixa 1",
  rateBps,
  effectiveFrom,
});

describe("alíquota de referência: motivos em português", () => {
  it("traduz o código de alíquota repetida (a causa real do 409 em produção)", () => {
    expect(describeTaxReferenceError(new Error("tax_reference_already_exists"))).toMatch(
      /Já existe uma alíquota aprovada com essa data de início/,
    );
  });

  it("traduz permissão, dados inválidos e sessão, sem texto técnico", () => {
    expect(describeTaxReferenceError(new Error("revenda_owner_required"))).toMatch(/dono/);
    expect(describeTaxReferenceError(new Error("tax_reference_invalid_input"))).toMatch(/Confira/);
    expect(describeTaxReferenceError(new Error("JWT expired"))).toMatch(/sessão expirou/);
    const unknown = describeTaxReferenceError(new Error("boom_internal_code"));
    expect(unknown).not.toMatch(/boom/);
    // Códigos da LSX também saem em português (mapa único da Revenda).
    for (const code of [
      "lsx_reference_invalid_input",
      "lsx_reference_tier_overlap",
      "lsx_reference_immutable",
      "lsx_reference_idempotency_conflict",
      "tax_reference_already_exists",
    ]) {
      const text = describeTaxReferenceError(new Error(code));
      expect(text).not.toMatch(/_/);
      expect(text).toMatch(/[a-z]/);
    }
  });

  it("acha a alíquota com a mesma data e diz qual é, antes de ir ao servidor", () => {
    const list = [ref("a", "2026-10-16"), ref("b", "2026-10-01")];
    const dup = findTaxReferenceOnDate(list, "2026-10-01");
    expect(dup?.id).toBe("b");
    expect(describeDuplicateTaxReference(dup!)).toBe(
      "Já existe uma alíquota de 15,5% aprovada com início em 01/10/2026. Escolha outra data de início para registrar uma nova alíquota.",
    );
    expect(findTaxReferenceOnDate(list, "2026-11-01")).toBeNull();
  });

  it("em vigor é a mais recente que já começou; futura fica de fora", () => {
    const list = [ref("f", "2026-12-01", 1700), ref("a", "2026-10-16"), ref("b", "2026-10-01")];
    expect(pickCurrentTaxReference(list, "2026-10-26")?.id).toBe("a");
    expect(pickCurrentTaxReference(list, "2026-09-01")).toBeNull();
    expect(pickCurrentTaxReference(undefined, "2026-10-26")).toBeNull();
  });
});
