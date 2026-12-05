import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  CUSTOMER_TYPES,
  customerTypeAgentsPatch,
  isCustomerType,
  nextChipPoolStages,
  validateChipPoolSettings,
  type ChipPoolSettings,
} from "@/lib/eva/chip-pool-client";

const defaults: ChipPoolSettings = {
  dailyLimit: 200,
  rampDailyLimit: 50,
  otpPct: 20,
  replyMinPct: 30,
  blastMaxPct: 50,
  otpSpillHour: 20,
  otpEnabled: true,
  replyEnabled: true,
  blastEnabled: true,
};

describe("grupo de chips da EVA", () => {
  it("aceita a divisão padrão do dono (20% OTP, 30% respostas, 50% disparo)", () => {
    expect(validateChipPoolSettings(defaults)).toBeNull();
  });

  it("recusa divisões que passam de 100% ou números inválidos", () => {
    expect(validateChipPoolSettings({ ...defaults, blastMaxPct: 81 })).toBe(
      "OTP + disparo passa de 100%.",
    );
    expect(validateChipPoolSettings({ ...defaults, replyMinPct: 60 })).toBe(
      "Piso de respostas + disparo passa de 100%.",
    );
    expect(validateChipPoolSettings({ ...defaults, dailyLimit: 0 })).toBe(
      "A cota diária precisa ser de pelo menos 1 mensagem.",
    );
    expect(validateChipPoolSettings({ ...defaults, otpPct: 12.5 })).toBe(
      "As porcentagens vão de 0 a 100.",
    );
  });

  it("segue o ciclo de vida do banco", () => {
    expect(nextChipPoolStages("aquecimento")).toEqual(["rampa", "quarentena", "aposentado"]);
    expect(nextChipPoolStages("quarentena")).toEqual(["rampa", "ativo", "aposentado"]);
    expect(nextChipPoolStages("aposentado")).toEqual([]);
  });

  it("a tela Chips mostra o grupo e só fala com o banco por RPC", () => {
    const page = readFileSync("src/pages/DevicesPage.tsx", "utf8");
    expect(page).toContain("<ChipPoolCard empresaId={selectedEmpresaId} showChips={false} />");
    const client = readFileSync("src/lib/eva/chip-pool-client.ts", "utf8");
    expect(client).toContain('"eva_chip_pool_overview"');
    expect(client).toContain('"eva_chip_pool_configure"');
    expect(client).toContain('"eva_chip_pool_set_stage"');
    expect(client).not.toContain(".from(");
  });
});

describe("roteador de chips no C-Level", () => {
  it("a tela Chips mostra o roteador e ele só fala com o banco por RPC", () => {
    const page = readFileSync("src/pages/DevicesPage.tsx", "utf8");
    expect(page).toContain("<ChipRouterCard empresaId={selectedEmpresaId} />");
    const client = readFileSync("src/lib/eva/chip-pool-client.ts", "utf8");
    expect(client).toContain('"eva_chip_router_overview"');
    expect(client).toContain('"eva_chip_router_configure"');
  });
});

describe("agente por tipo de cliente", () => {
  it("manda só o que mudou e null para tirar o agente", () => {
    expect(
      customerTypeAgentsPatch(
        { novo: "spin", cliente_ativo: "suporte" },
        { novo: "spin", ex_cliente: "reconquista" },
      ),
    ).toEqual({ cliente_ativo: null, ex_cliente: "reconquista" });
    expect(customerTypeAgentsPatch({ novo: "spin" }, { novo: "spin" })).toEqual({});
  });

  it("reconhece só os quatro tipos", () => {
    expect(CUSTOMER_TYPES.every((type) => isCustomerType(type))).toBe(true);
    expect(isCustomerType("vip")).toBe(false);
  });

  it("a tela Chips mostra o agente por tipo e a ficha mostra o tipo", () => {
    const page = readFileSync("src/pages/DevicesPage.tsx", "utf8");
    expect(page).toContain("<CustomerTypeAgentsCard empresaId={selectedEmpresaId} />");
    const history = readFileSync("src/components/crm/lead-tabs/HistoryTab.tsx", "utf8");
    expect(history).toContain('.from("crm_lead_customer_types")');
    expect(history).toContain("Tipo de cliente:");
  });
});
