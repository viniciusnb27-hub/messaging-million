import { describe, expect, it } from "vitest";
import { describeError } from "@/lib/eva/conversation-errors";

describe("describeError", () => {
  const fallback = "Não foi possível concluir.";

  it("mantém a mensagem que já está em português", () => {
    expect(describeError(new Error("Você não tem permissão para isso."), fallback)).toBe(
      "Você não tem permissão para isso.",
    );
    expect(describeError({ message: "Operação não permitida." }, fallback)).toBe(
      "Operação não permitida.",
    );
    expect(describeError("Não foi possível salvar.", fallback)).toBe("Não foi possível salvar.");
  });

  it("troca mensagem em inglês ou código técnico pelo texto padrão", () => {
    expect(describeError(new Error("Failed to fetch"), fallback)).toBe(fallback);
    expect(describeError({ message: "JWT expired" }, fallback)).toBe(fallback);
    expect(describeError(new Error("eva_rpc_failed:minha_rpc"), fallback)).toBe(fallback);
    expect(
      describeError(
        new Error('new row violates row-level security policy for table "x"'),
        fallback,
      ),
    ).toBe(fallback);
  });

  it("usa o texto padrão quando não há mensagem", () => {
    expect(describeError(undefined, fallback)).toBe(fallback);
    expect(describeError(null, fallback)).toBe(fallback);
    expect(describeError(new Error("   "), fallback)).toBe(fallback);
    expect(describeError({ message: 42 }, fallback)).toBe(fallback);
  });
});
