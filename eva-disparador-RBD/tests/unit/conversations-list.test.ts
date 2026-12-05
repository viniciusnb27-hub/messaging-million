import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  activeFilterCount,
  conversationStatus,
  maskPhone,
} from "../../src/lib/eva/conversations-list";

describe("tela Conversas", () => {
  it("mascara o telefone sem expor o número inteiro", () => {
    expect(maskPhone("5541999990001")).toBe("+55 41 •••••-0001");
    expect(maskPhone("41999990001")).toBe("41 •••••-0001");
    expect(maskPhone("123")).toBe("••••");
    expect(maskPhone(null)).toBe("—");
    expect(maskPhone("5541999990001")).not.toContain("99999");
  });

  it("mostra o status em português", () => {
    expect(conversationStatus("active").label).toBe("Em andamento");
    expect(conversationStatus("transferred").label).toBe("Com a equipe");
    expect(conversationStatus("closed").label).toBe("Encerrada");
    expect(conversationStatus("paused").label).toBe("Pausada");
    expect(conversationStatus("desconhecido").label).toBe("Em andamento");
  });

  it("conta só os filtros diferentes do padrão", () => {
    const base = { agent: "todos", chip: "todos", status: "todos", period: "30d" };
    expect(activeFilterCount(base)).toBe(0);
    expect(activeFilterCount({ ...base, chip: "d1", period: "7d" })).toBe(2);
  });

  it("a página não traz mais as falhas técnicas nem jargão", () => {
    const page = readFileSync("src/pages/LogsPage.tsx", "utf8");
    expect(page).not.toContain("useSystemFailures");
    expect(page).not.toContain("describeFailure");
    expect(page).toContain("Filtrar");
    expect(page).toContain("crm_leads(id)");
    expect(page).toContain("messages(count)");
  });
});
