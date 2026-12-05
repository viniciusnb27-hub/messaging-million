import { describe, expect, it } from "vitest";
import { toLocalMember, validateSeller } from "../src/pages/TeamPage";

describe("TeamPage seller form", () => {
  it("requires the operational fields before creating a seller", () => {
    expect(validateSeller({ name: "", email: "invalid", team: "", supervisor: "" })).toEqual({
      name: "Informe o nome completo.",
      email: "Informe um e-mail válido.",
      team: "Selecione uma equipe.",
      supervisor: "Selecione um supervisor.",
    });
  });

  it("accepts a complete seller form", () => {
    expect(
      validateSeller({
        name: "Maria de Souza",
        email: "maria@example.com",
        team: "Equipe Principal",
        supervisor: "supervisor-1",
      }),
    ).toEqual({});
  });

  it("assigns a supervisor without changing access or portfolio history", () => {
    const member = toLocalMember(
      {
        id: "seller-1",
        name: "Maria de Souza",
        role: "Vendedor",
        team: "Equipe Principal",
        referral: "DEMO01",
        sales: 12,
        status: "ATIVO",
      },
      "supervisor-1",
    );

    expect(member.supervisorId).toBe("supervisor-1");
    expect(member.status).toBe("ATIVO");
    expect(member.sales).toBe(12);
  });
});
