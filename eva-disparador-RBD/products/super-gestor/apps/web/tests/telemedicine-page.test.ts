import { readdirSync, readFileSync } from "node:fs";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { telemedicine as demoTelemedicine } from "../src/data/mock-data";
import {
  enrollmentStatus,
  enrollmentStatusLabel,
  firstAccessStatus,
  operationalState,
  telemedicineListState,
  telemedicineSummary,
  TelemedicinePage,
} from "../src/pages/TelemedicinePage";

interface Row {
  id: string;
  person: string;
  family: string;
  externalId: string;
  status: string;
  firstAccess: string;
}

const pageState = vi.hoisted(() => ({ useMocks: true, rows: [] as Row[] }));

vi.mock("../src/lib/env", () => ({
  env: {
    appName: "Cruzeiro Life",
    get useMocks() {
      return pageState.useMocks;
    },
    apiUrl: "http://localhost:8787",
    supabaseUrl: "http://127.0.0.1:54321",
    supabaseAnonKey: "local-anon-key",
  },
}));

vi.mock("../src/data/platform-data", () => ({
  useTelemedicine: () => ({ data: pageState.rows, isLoading: false, error: null }),
}));

/** Códigos que o banco aceita em telemedicine_enrollments.status (CHECK da migration). */
const DB_STATUSES = ["PENDING", "PROVISIONING", "ACTIVE", "SUSPENDED", "CANCELLED", "ERROR"];

/** Linhas no formato da view app_telemedicine_directory (dados fictícios). */
function dbRow(id: string, status: string, firstAccess: "Pendente" | "Enviado"): Row {
  return {
    id,
    person: `Beneficiário Teste ${id}`,
    family: "Família Exemplo",
    externalId: `fake_${id}`,
    status,
    firstAccess,
  };
}

const realRows: Row[] = [
  dbRow("1", "ACTIVE", "Enviado"),
  dbRow("2", "ACTIVE", "Pendente"),
  dbRow("3", "PENDING", "Pendente"),
  dbRow("4", "PROVISIONING", "Pendente"),
  dbRow("5", "SUSPENDED", "Enviado"),
  dbRow("6", "CANCELLED", "Enviado"),
  dbRow("7", "ERROR", "Pendente"),
];

function renderPage(rows: Row[], useMocks: boolean) {
  pageState.rows = rows;
  pageState.useMocks = useMocks;
  return renderToStaticMarkup(createElement(TelemedicinePage));
}

function visibleText(markup: string) {
  return markup.replace(/<[^>]+>/g, " ").replace(/\s+/g, " ");
}

function metric(markup: string, title: string) {
  const match = new RegExp(`<span>${title}</span><strong>(\\d+)</strong>`).exec(markup);
  return match ? Number(match[1]) : undefined;
}

function migrations() {
  const dir = new URL("../../../supabase/migrations/", import.meta.url);
  return readdirSync(dir)
    .filter((file) => file.endsWith(".sql"))
    .sort()
    .map((file) => readFileSync(new URL(file, dir), "utf8"));
}

beforeEach(() => {
  pageState.rows = [];
  pageState.useMocks = true;
});

describe("status de telemedicina vindos do banco", () => {
  it("reconhece todos os códigos do CHECK de telemedicine_enrollments", () => {
    const table = migrations()
      .map((sql) => /create table public\.telemedicine_enrollments \(([\s\S]*?)\n\);/.exec(sql))
      .filter((match) => match !== null)
      .at(-1);
    const check = /check \(status in \(([^)]*)\)\)/.exec(table?.[1] ?? "");
    expect(check, "CHECK de status não encontrado na migration").not.toBeNull();
    const codes = [...(check?.[1] ?? "").matchAll(/'([A-Z_]+)'/g)].map((match) => match[1]);
    expect(codes).toEqual(DB_STATUSES);
    for (const code of codes) expect(enrollmentStatus(code)).not.toBe("UNKNOWN");
  });

  it("reconhece os valores de primeiro acesso da view app_telemedicine_directory", () => {
    const view = migrations()
      .map((sql) =>
        /create or replace view public\.app_telemedicine_directory[\s\S]*?\bcase\b([\s\S]*?)\bas first_access\b/.exec(
          sql,
        ),
      )
      .filter((match) => match !== null)
      .at(-1);
    const values = [...(view?.[1] ?? "").matchAll(/'([^']+)'/g)].map((match) => match[1]);
    expect(values).toEqual(["Pendente", "Enviado"]);
    expect(firstAccessStatus("Pendente")).toBe("PENDING");
    expect(firstAccessStatus("Enviado")).toBe("SENT");
  });

  it("usa a mesma regra para o código do banco e o apelido da demonstração", () => {
    expect(enrollmentStatus("ACTIVE")).toBe("ACTIVE");
    expect(enrollmentStatus("ATIVO")).toBe("ACTIVE");
    expect(enrollmentStatus("active")).toBe("ACTIVE");
    expect(enrollmentStatus("PENDENTE")).toBe("PENDING");
    expect(enrollmentStatus("SUSPENSO")).toBe("SUSPENDED");
    expect(enrollmentStatus("CANCELED")).toBe("CANCELLED");
    expect(enrollmentStatus("OUTRO")).toBe("UNKNOWN");
    expect(firstAccessStatus("Concluído")).toBe("COMPLETED");
    expect(firstAccessStatus("AVAILABLE")).toBe("SENT");
    expect(firstAccessStatus("Aguardando consentimento")).toBe("AWAITING_CONSENT");
  });

  it("mostra a situação no parceiro em português pelo status-labels", () => {
    expect(DB_STATUSES.map((code) => enrollmentStatusLabel(code))).toEqual([
      { label: "Pendente", tone: "warning" },
      { label: "Em ativação", tone: "info" },
      { label: "Ativo", tone: "success" },
      { label: "Suspenso", tone: "danger" },
      { label: "Cancelado", tone: "neutral" },
      { label: "Falha na ativação", tone: "danger" },
    ]);
    expect(enrollmentStatusLabel("ATIVO").label).toBe("Ativo");
  });
});

describe("estado de acesso", () => {
  it("libera 'Disponível' para vida ativa com link de acesso enviado", () => {
    expect(operationalState("ACTIVE", "Enviado")).toEqual({
      key: "available",
      label: "Disponível",
      tone: "success",
    });
    expect(operationalState("ATIVO", "Concluído").label).toBe("Disponível");
    expect(operationalState("ACTIVE", "Pendente").label).toBe("Aguardando acesso");
  });

  it("não libera acesso para vida pendente, em ativação, suspensa, cancelada ou com falha", () => {
    expect(operationalState("PENDING", "Pendente").label).toBe("Aguardando ativação");
    expect(operationalState("PROVISIONING", "Pendente").label).toBe("Em ativação");
    expect(operationalState("SUSPENDED", "Enviado").label).toBe("Acesso suspenso");
    expect(operationalState("CANCELLED", "Enviado").label).toBe("Sem acesso");
    expect(operationalState("ERROR", "Enviado").label).toBe("Falha na ativação");
    expect(operationalState("OUTRO", "Pendente").label).toBe("Aguardando dados");
    for (const code of DB_STATUSES.filter((code) => code !== "ACTIVE")) {
      expect(operationalState(code, "Enviado").key).not.toBe("available");
    }
  });

  it("consentimento simulado nunca vira acesso clínico", () => {
    expect(operationalState("PENDING", "Aguardando consentimento").label).toBe(
      "Aguardando consentimento",
    );
    expect(operationalState("PENDING", "Aguardando consentimento", true).label).toBe(
      "Aguardando ativação",
    );
    expect(operationalState("PENDENTE", "Concluído", true).key).not.toBe("available");
    expect(operationalState("ACTIVE", "Aguardando consentimento").label).toBe("Aguardando acesso");
  });

  it("resume os números sem contar vida cancelada como pendência", () => {
    expect(telemedicineSummary(realRows)).toEqual({
      total: 7,
      available: 1,
      awaitingAccess: 1,
      inReview: 4,
    });
  });

  it("expõe o estado vazio da lista", () => {
    expect(telemedicineListState(0)).toBe("empty");
    expect(telemedicineListState(1)).toBe("ready");
  });
});

describe("tela de Telemedicina", () => {
  it("com dados do banco mostra quem está disponível e não fala em dados fictícios", () => {
    const markup = renderPage(realRows, false);
    const text = visibleText(markup);
    expect(text).not.toMatch(/fictícios/);
    expect(text).not.toContain("Fluxo em homologação");
    expect(text).toContain("Situação registrada no sistema");
    expect(metric(markup, "Beneficiários")).toBe(7);
    expect(metric(markup, "Disponíveis")).toBe(1);
    expect(metric(markup, "Aguardando acesso")).toBe(1);
    expect(metric(markup, "Em conferência")).toBe(4);
    for (const label of [
      "Disponível",
      "Aguardando ativação",
      "Em ativação",
      "Acesso suspenso",
      "Sem acesso",
      "Falha na ativação",
      "Enviado",
      "Pendente",
    ]) {
      expect(text).toContain(label);
    }
    expect(text).not.toMatch(/\b(ACTIVE|PENDING|PROVISIONING|SUSPENDED|CANCELLED|ERROR)\b/);
    expect(text).not.toContain("Simular consentimento");
  });

  it("na demonstração mantém o aviso de dados fictícios e o reenvio desabilitado", () => {
    const rows = demoTelemedicine.map((entry) => ({ id: entry.externalId, ...entry }));
    const markup = renderPage(rows, true);
    const text = visibleText(markup);
    expect(text).toContain("Fluxo em homologação");
    expect(text).toContain("Os dados desta tela são fictícios");
    expect(text).not.toContain("Situação registrada no sistema");
    expect(metric(markup, "Disponíveis")).toBe(rows.length);
    expect(text).toContain("Acesso confirmado");
    expect(markup).toMatch(/<button[^>]*disabled=""[^>]*>(?:(?!<\/button>).)*Reenviar orientação/);
  });

  it("só oferece a simulação de consentimento na demonstração", () => {
    const rows = [
      { ...dbRow("9", "PENDING", "Pendente"), firstAccess: "Aguardando consentimento" },
    ];
    expect(visibleText(renderPage(rows, true))).toContain("Simular consentimento (demo)");
    const real = visibleText(renderPage(rows, false));
    expect(real).not.toContain("Simular consentimento");
    expect(real).toContain("Aguardar consentimento do titular");
  });

  it("mostra o estado vazio quando não há vidas", () => {
    expect(visibleText(renderPage([], false))).toContain("Nenhum beneficiário em acompanhamento");
  });
});
