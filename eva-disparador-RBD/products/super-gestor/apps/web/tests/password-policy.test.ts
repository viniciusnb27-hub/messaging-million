import { describe, expect, it } from "vitest";
import { passwordProblem, setPasswordRedirectUrl } from "../src/lib/password-policy";

describe("password policy", () => {
  it("exige tamanho mínimo", () => {
    expect(passwordProblem("abc1", "abc1")).toMatch(/8 caracteres/);
  });

  it("exige letras e números", () => {
    expect(passwordProblem("somenteletras", "somenteletras")).toMatch(/letras e números/);
    expect(passwordProblem("12345678", "12345678")).toMatch(/letras e números/);
  });

  it("exige confirmação igual", () => {
    expect(passwordProblem("senhaForte1", "senhaForte2")).toMatch(/não são iguais/);
  });

  it("aceita senha válida", () => {
    expect(passwordProblem("senhaForte1", "senhaForte1")).toBeNull();
  });

  it("monta o endereço de retorno do e-mail", () => {
    expect(setPasswordRedirectUrl("https://gestao.celomarautomoveis.com/")).toBe(
      "https://gestao.celomarautomoveis.com/definir-senha",
    );
  });
});
