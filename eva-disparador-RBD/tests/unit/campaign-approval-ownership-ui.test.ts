import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const source = readFileSync(resolve(process.cwd(), "src/pages/CampaignManagerPage.tsx"), "utf8");

describe("Campaign execution UI", () => {
  it("does not expose an approval workflow", () => {
    expect(source).not.toContain("request_campaign_approval");
    expect(source).not.toContain("review_campaign_approval");
    expect(source).not.toContain("approval_status");
    expect(source).not.toContain("Fila de aprovação");
  });

  // Pedido 29 (27/10): as travas (opt-out, supressão, limite por chip) continuam no banco,
  // mas a tela não mostra mais o texto técnico sobre elas.
  it("keeps the outbound safety gates out of the owner-facing copy", () => {
    expect(source).not.toContain("A execução não exige aprovação separada.");
    expect(source).not.toContain("reserva de destino");
    expect(source).not.toContain("efeito externo");
  });
});
