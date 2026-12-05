import { describe, expect, it } from "vitest";
import {
  apiClientStatusLabel,
  apiManagerErrorMessage,
  canAuthorizeApiClient,
  validateApiClientDraft,
} from "@/lib/eva/api-manager";

describe("gestor de API", () => {
  it("mostra vencida acima de autorizada, e revogada acima de tudo", () => {
    expect(apiClientStatusLabel({ status: "authorized", expired: true })).toBe("Vencida");
    expect(apiClientStatusLabel({ status: "revoked", expired: true })).toBe("Revogada");
    expect(apiClientStatusLabel({ status: "pending", expired: false })).toBe(
      "Aguardando autorização",
    );
  });

  it("só autoriza credencial pendente e dentro da validade", () => {
    expect(canAuthorizeApiClient({ status: "pending", expired: false })).toBe(true);
    expect(canAuthorizeApiClient({ status: "pending", expired: true })).toBe(false);
    expect(canAuthorizeApiClient({ status: "authorized", expired: false })).toBe(false);
  });

  it("exige parceiro e ao menos uma permissão", () => {
    const draft = {
      partnerId: "00000000-0000-0000-0000-0000000000p1",
      description: "",
      environment: "sandbox" as const,
      scopes: ["usage.read"],
      expiresAt: null,
    };
    expect(validateApiClientDraft(draft)).toBeNull();
    expect(validateApiClientDraft({ ...draft, partnerId: "" })).toBe("Escolha o parceiro.");
    expect(validateApiClientDraft({ ...draft, scopes: [] })).toBe(
      "Escolha ao menos uma permissão.",
    );
  });

  it("traduz o erro de parceiro antes do erro genérico de credencial", () => {
    expect(apiManagerErrorMessage(new Error("API-MANAGER-404-PARTNER"))).toBe(
      "Parceiro não encontrado nesta empresa. Escolha outro da lista.",
    );
    expect(apiManagerErrorMessage(new Error("API-MANAGER-409-PARTNER"))).toBe(
      "Já existe um parceiro com esse nome. Escolha-o na lista.",
    );
  });

  it("traduz o código do banco e nunca repassa texto cru", () => {
    expect(apiManagerErrorMessage(new Error("API-MANAGER-403"))).toBe(
      "Só a Diretoria pode gerenciar credenciais de API.",
    );
    expect(apiManagerErrorMessage(new Error("relation does not exist"))).toBe(
      "Não foi possível concluir. Tente novamente.",
    );
  });
});
