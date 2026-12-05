import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const page = readFileSync("src/pages/LeadVaultPage.tsx", "utf8");
const app = readFileSync("src/App.tsx", "utf8");
const nav = readFileSync("src/components/eva/CrmWorkspaceShell.tsx", "utf8");
const mock = readFileSync("src/lib/eva/lead-vault/mock-client.ts", "utf8");

describe("Lead Vault UI delivery contract", () => {
  it("exposes the canonical CRM route and navigation", () => {
    expect(app).toContain('path="/crm/lead-vault"');
    expect(app).toContain("<LeadVaultPage connectToRuntime />");
    expect(nav).toContain('href: "/crm/lead-vault"');
    expect(nav).not.toContain('href: "/campaigns#lead-vault"');
  });

  it("keeps the UI on the replaceable lead-vault client", () => {
    expect(page).toContain("@/lib/eva/lead-vault/mock-client");
    expect(page).toContain("@/lib/eva/lead-vault/types");
    expect(page).toContain("client ?? mockLeadDataClient");
    expect(page).toContain("createSameOriginLeadDataTransport");
    expect(page).toContain("type LeadDataClient");
    expect(page).not.toContain("supabase.functions.invoke");
    expect(page).not.toContain('rpc("start_blast"');
    expect(page).not.toContain("blast-processor");
  });

  it("contains the required presets, tabs, metrics and inert campaign action", () => {
    for (const label of [
      "Restaurantes iFood",
      "Motoboys MEI",
      "Beleza MEI",
      "Fit MobiMedical alto",
      "Total da base",
      "WhatsApp válido",
      "Elegíveis agora",
      "Mercados / CNAE",
      "Amostra",
      "externalEffects: false",
    ])
      expect(`${page}\n${mock}`).toContain(label);
    expect(page).toContain("Criar campanha pausada");
  });
});
