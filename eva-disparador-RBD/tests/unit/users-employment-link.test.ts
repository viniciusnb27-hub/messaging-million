import { describe, expect, it } from "vitest";
import {
  commissionDivergence,
  describeHistoryEntry,
  employmentRpcArgs,
  formatCnpj,
  isValidCnpj,
  moduleSeals,
  normalizeCommissionType,
  parseWorkList,
  validateEmploymentDraft,
  workErrorMessage,
  type WorkUser,
} from "@/lib/eva/users-employment-link";

const user = (over: Partial<WorkUser> = {}): WorkUser => ({
  userId: "u1",
  name: "Ana",
  email: "ana@x.com",
  role: "seller",
  active: true,
  hasSellerProfile: true,
  sellerActive: true,
  workMode: "internal",
  fieldEnabled: false,
  commissionEmploymentType: null,
  employment: null,
  ...over,
});
const employment = (type: "CLT" | "PJ" | "MEI") => ({
  type,
  startedAt: "2026-01-02",
  cnpj: null,
  updatedAt: null,
  updatedBy: null,
  updatedByName: null,
});

describe("users-employment-link", () => {
  it("valida e formata CNPJ", () => {
    expect(isValidCnpj("11.222.333/0001-81")).toBe(true);
    expect(isValidCnpj("11111111111111")).toBe(false);
    expect(isValidCnpj("123")).toBe(false);
    expect(formatCnpj("11222333000181")).toBe("11.222.333/0001-81");
    expect(formatCnpj("112")).toBe("11.2");
  });

  it("normaliza o tipo da comissão e acusa divergência", () => {
    expect(normalizeCommissionType("pj_home_office")).toBe("PJ");
    const base = { employment: employment("PJ") };
    expect(
      commissionDivergence(user({ ...base, commissionEmploymentType: "PJ_HOME_OFFICE" })),
    ).toBeNull();
    expect(commissionDivergence(user({ ...base, commissionEmploymentType: "clt" }))).toBe("CLT");
    expect(commissionDivergence(user({ commissionEmploymentType: "CLT" }))).toBeNull();
  });

  it("valida o rascunho do vínculo", () => {
    expect(validateEmploymentDraft({ type: "", startedAt: "", cnpj: "" })).toMatch(/vínculo/);
    expect(validateEmploymentDraft({ type: "CLT", startedAt: "", cnpj: "" })).toMatch(/data/);
    expect(validateEmploymentDraft({ type: "PJ", startedAt: "2026-01-02", cnpj: "12" })).toMatch(
      /CNPJ/,
    );
    expect(validateEmploymentDraft({ type: "MEI", startedAt: "2026-01-02", cnpj: "" })).toBeNull();
  });

  it("CLT não manda CNPJ; PJ manda só dígitos", () => {
    const cnpj = "11.222.333/0001-81";
    expect(
      employmentRpcArgs("e", "u", { type: "CLT", startedAt: "2026-01-02", cnpj }).p_cnpj,
    ).toBeNull();
    expect(employmentRpcArgs("e", "u", { type: "PJ", startedAt: "2026-01-02", cnpj }).p_cnpj).toBe(
      "11222333000181",
    );
  });

  it("monta os selos convivendo", () => {
    const label = (r: string) => r;
    const names = (u: WorkUser) => moduleSeals(u, label).map((s) => s.label);
    expect(names(user())).toEqual(["seller", "Vendedor interno"]);
    expect(names(user({ workMode: "home_office" }))).toContain("Home office");
    expect(names(user({ workMode: "field", fieldEnabled: true }))).toEqual(["seller", "PAP"]);
    expect(names(user({ hasSellerProfile: false, workMode: null }))).toHaveLength(1);
  });

  it("traduz erros pela dica", () => {
    expect(workErrorMessage({ hint: "c_level_only" }, "x")).toBe("Só a Diretoria altera");
    expect(workErrorMessage({ hint: "seller_profile_missing" }, "x")).toMatch(/perfil de vendedor/);
    expect(workErrorMessage({ hint: "employment_link_missing" }, "x")).toBe(
      "Marque o vínculo (CLT, PJ ou MEI) antes de ligar o PAP.",
    );
    expect(workErrorMessage({ message: "boom" }, "fallback")).toBe("fallback");
  });

  it("lê a lista e descreve o histórico", () => {
    const list = parseWorkList({
      empresaId: "e",
      canEdit: true,
      users: [
        {
          userId: "u1",
          hasSellerProfile: true,
          employment: { type: "CLT", startedAt: "2026-01-02" },
        },
      ],
    });
    expect(list?.users[0].employment?.type).toBe("CLT");
    expect(parseWorkList({})).toBeNull();
    expect(
      describeHistoryEntry({
        id: "1",
        kind: "field_mode",
        before: { workMode: "internal" },
        after: { workMode: "field" },
        reason: null,
        actorName: null,
        createdAt: null,
      }),
    ).toBe("PAP: desligado → ligado");
  });
});
