import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const source = readFileSync("supabase/functions/crm-inbound-lead/index.ts", "utf8");

describe("crm-inbound-lead: erro interno deixa rastro", () => {
  it("registra o erro interno sem payload e confere a gravação do status failed", () => {
    expect(source).toContain("crm_inbound_lead_internal_error");
    expect(source).toContain("crm_inbound_lead_status_not_saved");
    // nenhum log carrega o corpo, telefone, e-mail ou nome
    const logs = source.match(/console\.error\([\s\S]*?\);/g) ?? [];
    expect(logs.length).toBe(2);
    for (const log of logs) expect(log).not.toMatch(/raw|input|phone|email|name:/);
  });

  it("mantém o contrato de resposta: ApiError com seu status, o resto vira 500 internal_error", () => {
    expect(source).toContain('new ApiError(500, "internal_error"');
  });

  it("lead arquivado vira 409 lead_archived, nunca 500 (trava 55000 crm_lead_archived_*)", () => {
    expect(source).toContain("function archivedLeadApiError");
    expect(source).toContain('detail?.code === "55000"');
    expect(source).toContain('startsWith("crm_lead_archived_")');
    expect(source).toMatch(/new ApiError\(\s*409,\s*"lead_archived"/);
    // passa pelo mesmo caminho do ApiError: status failed gravado e resposta com o código
    expect(source).toContain("archivedLeadApiError(caught) ?? caught");
  });
});
