import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  campaignNumbers,
  canArchive,
  explainCampaignActionError,
  plainChecks,
  plainLaunchError,
  simpleStatus,
  splitByTab,
  statusLabel,
  type CampaignRow,
} from "@/lib/eva/campaigns/campaign-home";
import {
  cleanVariations,
  estimateDaily,
  estimateDays,
  paceKeyFor,
  parseContactRows,
  productLabel,
  openingPreview,
  renderWhatsAppPreview,
  saoPauloToIso,
  validWindow,
} from "@/lib/eva/campaigns/campaign-wizard";

const row = (overrides: Partial<CampaignRow>): CampaignRow => ({
  id: "c",
  kind: "whatsapp",
  name: "Campanha",
  status: "pending",
  scheduledAt: null,
  createdAt: "2026-10-27T12:00:00Z",
  totalContacts: 0,
  ...overrides,
});

describe("status da campanha em PT-BR", () => {
  it("mapeia os códigos do banco nos cinco estados do dono", () => {
    expect(statusLabel(row({ status: "pending" }))).toBe("Rascunho");
    expect(statusLabel(row({ status: "pending", scheduledAt: "2026-11-01T12:00:00Z" }))).toBe(
      "Agendada",
    );
    expect(statusLabel(row({ status: "running" }))).toBe("Rodando");
    expect(statusLabel(row({ status: "paused" }))).toBe("Pausada");
    expect(statusLabel(row({ status: "completed" }))).toBe("Concluída");
    expect(statusLabel(row({ kind: "email", status: "draft" }))).toBe("Rascunho");
    expect(statusLabel(row({ kind: "email", status: "scheduled" }))).toBe("Agendada");
    expect(statusLabel(row({ kind: "email", status: "cancelled" }))).toBe("Cancelada");
    expect(simpleStatus(row({ kind: "email", status: "cancelled" }))).toBe("completed");
  });

  it("separa Ativas e Concluídas, com as rodando primeiro", () => {
    const groups = splitByTab([
      row({ id: "a", status: "pending" }),
      row({ id: "b", status: "completed" }),
      row({ id: "c", status: "running" }),
      row({ id: "d", status: "paused" }),
    ]);
    expect(groups.active.map((item) => item.id)).toEqual(["c", "d", "a"]);
    expect(groups.completed.map((item) => item.id)).toEqual(["b"]);
  });

  it("só arquiva o que não terminou e não está rodando", () => {
    expect(canArchive({ kind: "whatsapp", status: "pending" })).toBe(true);
    expect(canArchive({ kind: "whatsapp", status: "paused" })).toBe(true);
    expect(canArchive({ kind: "whatsapp", status: "error" })).toBe(true);
    expect(canArchive({ kind: "whatsapp", status: "running" })).toBe(false);
    expect(canArchive({ kind: "whatsapp", status: "completed" })).toBe(false);
    expect(canArchive({ kind: "email", status: "draft" })).toBe(true);
    expect(canArchive({ kind: "email", status: "completed" })).toBe(false);
  });

  it("números do cartão vêm das contagens do banco", () => {
    expect(campaignNumbers(50, { sent: "20", replies: 4, closed_customers: "1" })).toEqual({
      sent: 20,
      replies: 4,
      sales: 1,
      total: 50,
      progress: 40,
    });
    expect(campaignNumbers(0, undefined)).toEqual({
      sent: 0,
      replies: 0,
      sales: 0,
      total: 0,
      progress: 0,
    });
  });
});

describe("textos sem jargão", () => {
  it("traduz os erros das RPCs novas", () => {
    expect(explainCampaignActionError(new Error("campaign_archive_director_required"))).toBe(
      "Só a Diretoria pode fazer isso.",
    );
    expect(explainCampaignActionError({ message: "campaign_pace_requires_stopped" })).toMatch(
      /Pause a campanha/,
    );
    expect(explainCampaignActionError(new Error("boom 42P01"))).not.toMatch(/42P01/);
  });

  it("bloqueios do disparo viram frases simples, agrupadas", () => {
    const checks = plainChecks([
      { code: "chip_offline", level: "warning", message: "Chip x fora", deviceId: "1" },
      { code: "chip_offline", level: "warning", message: "Chip y fora", deviceId: "2" },
      { code: "reply_scope_missing", level: "block", message: "escopo de resposta" },
      { code: "allowlist_incomplete", level: "block", message: "allowlist" },
    ]);
    expect(checks[0].level).toBe("block");
    expect(checks.find((check) => check.code === "chip_offline")?.count).toBe(2);
    for (const check of checks) {
      expect(check.text).not.toMatch(/allowlist|escopo|provider|chip/i);
    }
    expect(plainLaunchError(new Error("Os opt-outs subiram enquanto você revisava."))).not.toMatch(
      /opt-out/i,
    );
    expect(plainLaunchError(new Error("Há números fora da allowlist."))).not.toMatch(/allowlist/i);
  });

  it("a tela /campaigns não tem mais o texto técnico", () => {
    const page = readFileSync(resolve(process.cwd(), "src/pages/CampaignManagerPage.tsx"), "utf8");
    const parts = [
      page,
      readFileSync(
        resolve(process.cwd(), "src/components/eva/campaigns/NewCampaignWizard.tsx"),
        "utf8",
      ),
      readFileSync(
        resolve(process.cwd(), "src/components/eva/campaigns/CampaignDetail.tsx"),
        "utf8",
      ),
      readFileSync(
        resolve(process.cwd(), "src/components/eva/campaigns/CampaignLaunchReview.tsx"),
        "utf8",
      ),
    ].join("\n");
    for (const banned of [
      "provider",
      "público congelado",
      "reserva de destino",
      "efeito externo",
      "A execução não exige aprovação separada",
      "Marcações por CNPJ",
      "opt-out",
      "allowlist",
    ]) {
      expect(parts.toLowerCase()).not.toContain(banned.toLowerCase());
    }
    expect(page).toContain("Nova campanha");
    expect(page).toContain("Ativas");
    expect(page).toContain("Concluídas");
  });
});

describe("assistente Nova campanha", () => {
  it("lê a planilha: valida o WhatsApp e tira repetidos", () => {
    const parsed = parseContactRows([
      { Nome: "Ana", Telefone: "(41) 98876-0001", Cidade: "Curitiba" },
      { Nome: "Ana de novo", Telefone: "41988760001" },
      { Nome: "Sem número", Telefone: "" },
      { Nome: "Fixo curto", Telefone: "1234" },
    ]);
    expect(parsed.valid).toBe(1);
    expect(parsed.duplicates).toBe(1);
    expect(parsed.invalid).toBe(2);
    expect(parsed.contacts[0].customVars).toEqual({ Cidade: "Curitiba" });
  });

  it("estima as mensagens por dia sem passar o limite dos números", () => {
    // 9h às 18h = 32.400 s; 90 s por número, 2 números = 720; limites 200 + 200 = 400.
    expect(
      estimateDaily({
        intervalSeconds: 90,
        chips: 2,
        windowStart: "09:00",
        windowEnd: "18:00",
        dailyLimits: [200, 200],
      }),
    ).toBe(400);
    expect(
      estimateDaily({
        intervalSeconds: 180,
        chips: 1,
        windowStart: "09:00",
        windowEnd: "10:00",
        dailyLimits: [200],
      }),
    ).toBe(20);
    expect(
      estimateDaily({
        intervalSeconds: 90,
        chips: 0,
        windowStart: "09:00",
        windowEnd: "18:00",
        dailyLimits: [],
      }),
    ).toBe(0);
    expect(estimateDays(1000, 400)).toBe(3);
    expect(estimateDays(10, 0)).toBeNull();
  });

  it("horário, ritmo e nomes", () => {
    expect(validWindow("09:00", "18:00")).toBe(true);
    expect(validWindow("18:00", "09:00")).toBe(false);
    // Disparo frio só entre 8h e 20h (Brasília).
    expect(validWindow("08:00", "20:00")).toBe(true);
    expect(validWindow("07:59", "18:00")).toBe(false);
    expect(validWindow("09:00", "20:01")).toBe(false);
    expect(saoPauloToIso("2026-11-02", "09:30")).toBe("2026-11-02T12:30:00.000Z");
    expect(paceKeyFor(100)).toBe("normal");
    expect(paceKeyFor(200)).toBe("calm");
    expect(productLabel("Comercial MobiMedical", "MOBIMEDICAL")).toBe("MobiMedical");
    expect(productLabel(null, "MOBIMEDICAL")).toBe("MobiMedical");
    expect(
      renderWhatsAppPreview("Oi {{nome_contato}}, aqui é {{nome_agente}}", { agentName: "Eva" }),
    ).toBe("Oi Maria, aqui é Eva");
    expect(cleanVariations([" A ", "", "B", "C", "D"])).toEqual(["A", "B", "C"]);
  });
});

describe("prévia da abertura (disparo seguro)", () => {
  it("completa empresa e SAIR, expande o spintax e conta as variações", () => {
    const preview = openingPreview("Oi {{nome_contato}}! {Vi|Notei} sua empresa.", {
      agentName: "Ana",
      companyName: "Yatta Saúde",
    });
    expect(preview.text).toContain("Yatta Saúde");
    expect(preview.text).toContain("responda SAIR");
    expect(preview.text).not.toMatch(/[{}|]/);
    expect(preview.variants).toBe(2);
    expect(preview.issues).toEqual([]);
  });

  it("avisa quando a abertura passa de 320 caracteres", () => {
    const preview = openingPreview("Olá! " + "x".repeat(400), { companyName: "Yatta" });
    expect(preview.issues).toContain("too_long");
  });
});
