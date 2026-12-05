import { describe, expect, it } from "vitest";
import {
  normalizePatientPlanSelection,
  PATIENT_PLAN_OPTIONS,
} from "../../src/lib/patient-plan-selection";

const holder = "52998224725";
const dependentA = "11144477735";
const dependentB = "39053344705";
const dependentC = "93541134780";

describe("patient plan selection", () => {
  it("exposes the owner-selected display prices and dependent limits", () => {
    expect(PATIENT_PLAN_OPTIONS.filter((item) => !item.company && !item.familyExtra)).toEqual([
      expect.objectContaining({
        planCode: "INDIVIDUAL",
        amountCents: 3990,
        totalLives: 1,
        dependentSlots: 0,
      }),
      expect.objectContaining({
        planCode: "DUAL",
        amountCents: 5990,
        totalLives: 2,
        dependentSlots: 1,
      }),
      expect.objectContaining({
        planCode: "FAMILY",
        label: "Plano titular + até 2 dependentes",
        amountCents: 8990,
        totalLives: 3,
        dependentSlots: 2,
      }),
    ]);
  });

  it("adds R$ 19,00 per extra person on top of the Familiar", () => {
    expect(PATIENT_PLAN_OPTIONS.filter((item) => item.familyExtra)).toEqual([
      expect.objectContaining({
        planCode: "FAMILY_PLUS_1",
        amountCents: 10890,
        totalLives: 4,
        dependentSlots: 3,
      }),
      expect.objectContaining({
        planCode: "FAMILY_PLUS_2",
        amountCents: 12790,
        totalLives: 5,
        dependentSlots: 4,
      }),
    ]);
    expect(
      normalizePatientPlanSelection("FAMILY_PLUS_2", [
        "11144477735",
        "39053344705",
        "87748248800",
        "12345678909",
      ]).dependentCpfs,
    ).toHaveLength(4);
  });
  it("normalizes CPF punctuation and returns only the API selection", () => {
    expect(normalizePatientPlanSelection("DUAL", ["111.444.777-35"], "529.982.247-25")).toEqual({
      planCode: "DUAL",
      dependentCpfs: [dependentA],
      dependentPhones: [],
    });
  });

  it("accepts the exact dependent count for each plan", () => {
    expect(normalizePatientPlanSelection("INDIVIDUAL", [], holder).dependentCpfs).toEqual([]);
    expect(normalizePatientPlanSelection("FAMILY", [dependentA], holder)).toEqual({
      planCode: "FAMILY",
      dependentCpfs: [dependentA],
      dependentPhones: [],
    });
    expect(normalizePatientPlanSelection("FAMILY", [dependentA, dependentB], holder)).toEqual({
      planCode: "FAMILY",
      dependentCpfs: [dependentA, dependentB],
      dependentPhones: [],
    });
  });

  it("ignores blank fields while preserving available family slots", () => {
    expect(normalizePatientPlanSelection("FAMILY", ["", dependentA, "   "], holder)).toEqual({
      planCode: "FAMILY",
      dependentCpfs: [dependentA],
      dependentPhones: [],
    });
  });

  it("rejects invalid, repeated, duplicate and holder CPF values", () => {
    for (const cpf of ["11111111111", "123", "52998224724"])
      expect(() => normalizePatientPlanSelection("DUAL", [cpf], holder)).toThrow(/CPF/);
    expect(() => normalizePatientPlanSelection("FAMILY", [dependentA, dependentA], holder)).toThrow(
      "Dependentes duplicados.",
    );
    expect(() => normalizePatientPlanSelection("DUAL", [holder], holder)).toThrow(
      "O titular não pode ser dependente.",
    );
  });

  it("never accepts a client-supplied price or wrong plan count", () => {
    expect(() => normalizePatientPlanSelection("INDIVIDUAL", [dependentA])).toThrow(
      "Quantidade de dependentes inválida para este plano.",
    );
    expect(() =>
      normalizePatientPlanSelection("FAMILY", [dependentA, dependentB, dependentC, holder]),
    ).toThrow("Quantidade de dependentes inválida para este plano.");
    expect(() => normalizePatientPlanSelection("NOT_A_PLAN" as "INDIVIDUAL", [], holder)).toThrow(
      "Plano inválido.",
    );
  });

  it("sells Empresa 1 a 4 vidas at R$ 39,90 per life with the buyer as life 1", () => {
    expect(PATIENT_PLAN_OPTIONS.filter((item) => item.company)).toEqual(
      [1, 2, 3, 4].map((lives) =>
        expect.objectContaining({
          planCode: `COMPANY_${lives}`,
          amountCents: 3990 * lives,
          totalLives: lives,
          dependentSlots: lives - 1,
        }),
      ),
    );
    expect(
      normalizePatientPlanSelection("COMPANY_2", ["111.444.777-35"], holder, {
        cnpj: "11.222.333/0001-81",
        name: "  Padaria Exemplo Ltda ",
      }),
    ).toEqual({
      planCode: "COMPANY_2",
      dependentCpfs: [dependentA],
      dependentPhones: [],
      company: { cnpj: "11222333000181", name: "Padaria Exemplo Ltda" },
    });
  });

  it("requires a valid CNPJ, a company name and every employee CPF for Empresa", () => {
    const company = { cnpj: "11222333000181", name: "Padaria Exemplo Ltda" };
    expect(() => normalizePatientPlanSelection("COMPANY_3", [dependentA], holder, company)).toThrow(
      "Informe o CPF de cada funcionário.",
    );
    expect(() => normalizePatientPlanSelection("COMPANY_1", [], holder)).toThrow(
      "Informe o CNPJ e a razão social.",
    );
    expect(() =>
      normalizePatientPlanSelection("COMPANY_1", [], holder, {
        ...company,
        cnpj: "11222333000182",
      }),
    ).toThrow("CNPJ inválido.");
    expect(() =>
      normalizePatientPlanSelection("COMPANY_1", [], holder, { ...company, name: "ab" }),
    ).toThrow("Razão social inválida.");
    expect(() => normalizePatientPlanSelection("INDIVIDUAL", [], holder, company)).toThrow(
      "Plano inválido.",
    );
  });

  it("rejects non-string, alphabetic and oversized CPF inputs while allowing blank slots", () => {
    expect(() => normalizePatientPlanSelection("DUAL", [null], holder)).toThrow("CPF inválido.");
    expect(() => normalizePatientPlanSelection("DUAL", ["abc"], holder)).toThrow("CPF inválido.");
    expect(() => normalizePatientPlanSelection("DUAL", ["1".repeat(21)], holder)).toThrow(
      "CPF inválido.",
    );
    expect(normalizePatientPlanSelection("DUAL", ["  ", dependentA], holder)).toEqual({
      planCode: "DUAL",
      dependentCpfs: [dependentA],
      dependentPhones: [],
    });
  });
  describe("dependent mobile phone (dependente exige CPF e celular)", () => {
    const phoneA = "(41) 99234-5678";
    const phoneB = "11 98765-4321";

    it("returns each dependent phone in the same order as the CPFs, as DDD + 9 digits", () => {
      expect(
        normalizePatientPlanSelection("FAMILY", [dependentA, dependentB], holder, undefined, [
          phoneA,
          phoneB,
        ]),
      ).toEqual({
        planCode: "FAMILY",
        dependentCpfs: [dependentA, dependentB],
        dependentPhones: ["41992345678", "11987654321"],
      });
    });

    it("accepts +55, a missing 9 and the same phone for holder and dependent", () => {
      const result = normalizePatientPlanSelection(
        "FAMILY",
        [dependentA, dependentB],
        holder,
        undefined,
        ["+55 41 99234-5678", "41 9234-5678"],
      );
      expect(result.dependentPhones).toEqual(["41992345678", "41992345678"]);
    });

    it("keeps blank slots out and aligns the phone by slot", () => {
      expect(
        normalizePatientPlanSelection("FAMILY", ["", dependentA], holder, undefined, ["", phoneA])
          .dependentPhones,
      ).toEqual(["41992345678"]);
    });

    it("refuses a CPF without a phone, a landline and a phone without a CPF", () => {
      expect(() =>
        normalizePatientPlanSelection("DUAL", [dependentA], holder, undefined, []),
      ).toThrow(/celular do dependente/);
      expect(() =>
        normalizePatientPlanSelection("DUAL", [dependentA], holder, undefined, ["   "]),
      ).toThrow(/celular do dependente/);
      expect(() =>
        normalizePatientPlanSelection("DUAL", [dependentA], holder, undefined, ["(41) 3234-5678"]),
      ).toThrow("Celular do dependente inválido: use DDD e um celular (começa com 9).");
      expect(() =>
        normalizePatientPlanSelection("DUAL", [""], holder, undefined, [phoneA]),
      ).toThrow("Informe o CPF do dependente que tem celular preenchido.");
    });

    it("requires the phone of every employee of Empresa too", () => {
      const company = { cnpj: "11222333000181", name: "Padaria Exemplo Ltda" };
      expect(() =>
        normalizePatientPlanSelection("COMPANY_2", [dependentA], holder, company, []),
      ).toThrow(/celular do dependente/);
      expect(
        normalizePatientPlanSelection("COMPANY_2", [dependentA], holder, company, [phoneA])
          .dependentPhones,
      ).toEqual(["41992345678"]);
    });
  });
});
