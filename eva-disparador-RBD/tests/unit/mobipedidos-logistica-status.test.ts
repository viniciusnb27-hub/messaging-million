import { describe, expect, it } from "vitest";
import {
  parseLogisticaStatus,
  providerHealth,
} from "@/components/integrations/mobipedidos/mobipedidos-logistica/status";

const base = {
  provider: "husky",
  selected: true,
  flag_enabled: true,
  has_credentials: true,
  client_id_masked: "ab****",
  last_success_at: "2026-11-08T10:00:00Z",
  last_error_at: null,
  last_error_code: null,
  consecutive_failures: 0,
};

describe("status dos entregadores parceiros", () => {
  it("lê o retorno e nomeia os provedores", () => {
    const s = parseLogisticaStatus({
      integration_enabled: true,
      module_enabled: false,
      selected_provider: "husky",
      profile_enabled: true,
      providers: [base, { provider: "mottu" }],
    });
    expect(s.integrationEnabled).toBe(true);
    expect(s.providers[0]).toMatchObject({ label: "Husky", clientIdMasked: "ab****" });
    expect(s.providers[1]).toMatchObject({ label: "Mottu", hasCredentials: false });
  });

  it("entrada inválida vira estado vazio", () => {
    expect(parseLogisticaStatus(null)).toMatchObject({ providers: [], integrationEnabled: false });
  });

  it("selo: desligado, sem credencial, instável, falhando, funcionando", () => {
    const p = parseLogisticaStatus({ providers: [base] }).providers[0];
    expect(providerHealth({ ...p, flagEnabled: false }).label).toBe("Desligado");
    expect(providerHealth({ ...p, hasCredentials: false }).label).toBe("Sem credencial");
    expect(providerHealth({ ...p, consecutiveFailures: 1 }).label).toBe("Instável");
    expect(providerHealth({ ...p, consecutiveFailures: 3 }).tone).toBe("danger");
    expect(providerHealth(p).label).toBe("Funcionando");
  });
});

describe("rótulos e permissão", () => {
  it("erro vira rótulo em português, nunca o código cru", async () => {
    const { errorLabel, isForbiddenError } =
      await import("@/components/integrations/mobipedidos/mobipedidos-logistica/status");
    expect(errorLabel("UNAVAILABLE")).toBe("Parceiro fora do ar");
    expect(errorLabel("XYZ_NOVO")).toBe("Falha no parceiro");
    expect(errorLabel(null)).toBeNull();
    expect(isForbiddenError({ code: "42501" })).toBe(true);
    expect(isForbiddenError(new Error("MP-DELIVERY-403-FORBIDDEN"))).toBe(true);
    expect(isForbiddenError(new Error("falhou"))).toBe(false);
  });
});
