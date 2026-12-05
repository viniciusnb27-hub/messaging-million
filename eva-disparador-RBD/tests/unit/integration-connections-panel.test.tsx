import { describe, expect, it } from "vitest";
import {
  formatLastEvent,
  integrationConnectionStatus,
  integrationReasonText,
  isIntegrationConnectionResult,
  type IntegrationConnectionProvider,
  type IntegrationConnectionResult,
} from "@/lib/eva/v11/integration-connections";

const result = (
  provider: IntegrationConnectionProvider,
  state: IntegrationConnectionResult["state"],
  reason: string,
  status: number | null = 200,
): IntegrationConnectionResult => ({
  ok: state === "verified",
  provider,
  state,
  status,
  reason,
  checkedAt: "2026-10-18T12:00:00.000Z",
  externalEffects: false,
});

describe("vocabulário de status", () => {
  it("verificado, erro, desligado e não verificado", () => {
    expect(integrationConnectionStatus(undefined)).toEqual({
      label: "Não verificado",
      tone: "neutral",
    });
    expect(integrationConnectionStatus({ state: "verified" }).label).toBe("Verificado");
    expect(integrationConnectionStatus({ state: "error" }).label).toBe("Erro");
    expect(integrationConnectionStatus({ state: "not_configured" }).label).toBe("Desligado");
  });

  it("explica cada motivo em português e não inventa motivo desconhecido", () => {
    expect(integrationReasonText("credential_rejected")).toContain("recusou a chave");
    expect(integrationReasonText("authenticated_send_only_key")).toContain("só permite enviar");
    expect(integrationReasonText("qualquer_coisa")).toContain("equipe técnica");
    expect(integrationReasonText("uazapi_not_configured")).not.toMatch(/UAZAPI_|TOKEN/);
  });

  it("último evento: indisponível, nenhum ou data", () => {
    expect(formatLastEvent(undefined)).toBe("Leitura indisponível");
    expect(formatLastEvent({ at: null, available: true })).toBe("Nenhum evento recebido ainda");
    expect(formatLastEvent({ at: "2026-10-18T15:00:00Z", available: true })).toContain(
      "18/10/2026",
    );
  });

  it("só aceita a resposta do provedor certo e sem efeito externo", () => {
    expect(isIntegrationConnectionResult(result("salvy", "error", "x"), "salvy")).toBe(true);
    expect(isIntegrationConnectionResult(result("salvy", "error", "x"), "lsx")).toBe(false);
    expect(
      isIntegrationConnectionResult(
        { ...result("lsx", "verified", "x"), externalEffects: true },
        "lsx",
      ),
    ).toBe(false);
  });
});
