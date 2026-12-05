import { describe, expect, it } from "vitest";
import { proposalErrorMessage } from "@/lib/eva/seller-proposal-client";

describe("proposta pós-paga sem autorização da Diretoria", () => {
  it("explica ao vendedor o bloqueio do banco", () => {
    expect(proposalErrorMessage({ message: "postpaid_authorization_required" })).toContain(
      "autorização da Diretoria",
    );
    expect(proposalErrorMessage({ message: "postpaid_authorization_lives_exceeded" })).toContain(
      "Mais vidas",
    );
  });
});
