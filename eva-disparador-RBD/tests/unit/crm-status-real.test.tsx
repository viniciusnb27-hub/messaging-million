import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { cleanup, render, screen, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { CrmBoard, type BoardLead } from "@/components/crm/CrmBoard";
import type { Lead, Stage } from "@/components/crm/types";
import {
  fetchCrmRealStatuses,
  parseRealStatuses,
  realStatusDate,
  realStatusTone,
  reconcileAutomaticStages,
} from "@/lib/eva/crm-status-real";

// Frente 44-A: o card do kanban mostra o status real do cliente (20261031170000).

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: mocks.rpc } }));

afterEach(() => {
  cleanup();
  mocks.rpc.mockReset();
});

const read = (file: string) => readFileSync(resolve(process.cwd(), file), "utf8");

const stage = (id: string, key: string, name: string, position: number): Stage => ({
  id,
  pipeline_id: "p1",
  name,
  position,
  color: "blue",
  funnel_key: key,
  funnel_block: "VENDA",
  funnel_mode: "LIVRE",
});

const lead = (id: string, stageId: string, name: string): Lead => ({
  id,
  empresa_id: "e1",
  pipeline_id: "p1",
  stage_id: stageId,
  conversation_id: null,
  contact_name: name,
  contact_number: null,
  primary_email: null,
  lifecycle_status: "active",
  assigned_seller_id: null,
  lead_queue_id: null,
  claimed_from_queue_id: null,
  claimed_at: null,
  value: null,
  notes: "",
  position: 0,
  created_at: "2026-10-28T10:00:00Z",
  updated_at: "2026-10-28T10:00:00Z",
  erp_sync_status: "pending",
  erp_last_error: null,
});

const RAW = [
  {
    lead_id: "l1",
    chave: "PORTAL_CADASTRADO",
    rotulo: "Cadastrado no portal",
    em: "2026-10-28T01:10:28Z",
    etapa_sinal: "QUALIFICADO",
  },
  { lead_id: "l2", chave: "PIX_PENDENTE", rotulo: "PIX pendente", em: null, etapa_sinal: null },
  { lead_id: "l3", chave: "DESCONHECIDO", rotulo: "x", em: null, etapa_sinal: null },
  { chave: "PAGO" },
];

function renderBoard(items: BoardLead[]) {
  const stages = [
    stage("s1", "NOVO_LEAD", "Novo lead", 0),
    stage("s2", "EM_CONTATO", "Em contato", 1),
  ];
  const byStage = new Map<string, BoardLead[]>();
  for (const item of items)
    byStage.set(item.lead.stage_id, [...(byStage.get(item.lead.stage_id) ?? []), item]);
  render(
    <CrmBoard
      groups={[{ block: null, label: "", stages }]}
      funnelMode={false}
      itemsByStage={byStage}
      totals={new Map()}
      selectedIds={new Set()}
      recentMoves={new Set()}
      onToggleSelect={() => {}}
      onLeadClick={() => {}}
      onMove={() => {}}
      onDraggingChange={() => {}}
    />,
  );
}

describe("status real do cliente", () => {
  it("lê as linhas da RPC e ignora as inválidas", () => {
    const map = parseRealStatuses(RAW);
    expect([...map.keys()]).toEqual(["l1", "l2"]);
    expect(map.get("l1")).toEqual({
      key: "PORTAL_CADASTRADO",
      label: "Cadastrado no portal",
      at: "2026-10-28T01:10:28Z",
      stageHint: "QUALIFICADO",
    });
    expect(parseRealStatuses(null).size).toBe(0);
  });

  it("dá o tom e a data no fuso de São Paulo", () => {
    expect(realStatusTone("PAGO")).toBe("success");
    expect(realStatusTone("CANCELADO")).toBe("danger");
    expect(realStatusTone("PIX_PENDENTE")).toBe("warning");
    expect(realStatusDate("2026-10-28T01:10:28Z")).toBe("27/10");
    expect(realStatusDate(null)).toBeNull();
    expect(realStatusDate("não é data")).toBeNull();
  });

  it("o card mostra o selo com o status real e a data do último evento", () => {
    const map = parseRealStatuses(RAW);
    renderBoard([
      {
        lead: lead("l1", "s2", "Cliente portal"),
        responsible: "Eva",
        isEva: true,
        product: "",
        since: undefined,
        realStatus: map.get("l1"),
      },
      {
        lead: lead("l2", "s1", "Cliente PIX"),
        responsible: "Eva",
        isEva: true,
        product: "",
        since: undefined,
        realStatus: map.get("l2"),
      },
      {
        lead: lead("l9", "s1", "Sem sinal"),
        responsible: "Eva",
        isEva: true,
        product: "",
        since: undefined,
        realStatus: null,
      },
    ]);
    const cards = screen.getAllByTestId("crm-cartao");
    const portal = cards.find((card) => card.getAttribute("data-lead-id") === "l1")!;
    const selo = within(portal).getByTestId("crm-selo-status");
    expect(selo).toHaveTextContent("Cadastrado no portal");
    expect(selo).toHaveTextContent("27/10");
    expect(selo).toHaveAttribute("data-status", "PORTAL_CADASTRADO");
    expect(selo.className).toContain("eva-tone-info");
    const pix = cards.find((card) => card.getAttribute("data-lead-id") === "l2")!;
    expect(within(pix).getByTestId("crm-selo-status")).toHaveTextContent("PIX pendente");
    expect(within(pix).getByTestId("crm-selo-status").className).toContain("eva-tone-warning");
    const none = cards.find((card) => card.getAttribute("data-lead-id") === "l9")!;
    expect(within(none).queryByTestId("crm-selo-status")).toBeNull();
  });

  it("busca na RPC de leitura; sem a função no banco, nenhum selo", async () => {
    mocks.rpc.mockResolvedValueOnce({ data: RAW, error: null });
    const map = await fetchCrmRealStatuses(["l1", "l2"]);
    expect(mocks.rpc).toHaveBeenCalledWith("eva_crm_status_real", { p_lead_ids: ["l1", "l2"] });
    expect(map.get("l2")?.label).toBe("PIX pendente");

    mocks.rpc.mockResolvedValueOnce({
      data: null,
      error: { code: "PGRST202", message: "Could not find the function" },
    });
    expect((await fetchCrmRealStatuses(["l1"])).size).toBe(0);

    mocks.rpc.mockResolvedValueOnce({ data: null, error: { code: "42501", message: "denied" } });
    await expect(fetchCrmRealStatuses(["l1"])).rejects.toThrow("status real");

    expect((await fetchCrmRealStatuses([])).size).toBe(0);
  });

  it("o reconciliador do avanço automático devolve quantos moveu e nunca derruba a tela", async () => {
    mocks.rpc.mockResolvedValueOnce({ data: { ligada: true, movidos: 2 }, error: null });
    expect(await reconcileAutomaticStages("e1")).toBe(2);
    expect(mocks.rpc).toHaveBeenCalledWith("eva_crm_etapa_automatica_reconciliar", {
      p_empresa: "e1",
      p_limit: 500,
    });
    mocks.rpc.mockResolvedValueOnce({ data: { ligada: false, movidos: 0 }, error: null });
    expect(await reconcileAutomaticStages("e1")).toBe(0);
    mocks.rpc.mockResolvedValueOnce({ data: null, error: { message: "boom" } });
    expect(await reconcileAutomaticStages("e1")).toBe(0);
  });

  it("a tela liga o selo e o reconciliador; a flag nasce desligada no banco", () => {
    const page = read("src/pages/CrmPage.tsx");
    expect(page).toContain("fetchCrmRealStatuses");
    expect(page).toContain("realStatus: realStatuses?.get(lead.id)");
    expect(page).toContain("reconcileAutomaticStages(funnelEmpresaId)");
    const sql = read("supabase/migrations/20261031170000_eva_crm_etapa_automatica.sql");
    expect(sql).toMatch(/values \('eva\.crm_etapa_automatica', false\)/);
    expect(sql).toContain(
      "grant execute on function public.eva_crm_status_real(uuid[]) to authenticated;",
    );
  });
});
