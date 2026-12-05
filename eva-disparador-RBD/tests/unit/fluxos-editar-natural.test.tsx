import { readFileSync } from "node:fs";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { FluxoEditarNatural } from "@/components/eva/fluxos/FluxoEditarNatural";
import { conferirProposta } from "@/lib/eva/fluxos/editar-natural";
import type { FluxoGraph } from "@/lib/eva/fluxos/types";
import {
  checkFlowProposal,
  type FlowRewriteGraph,
} from "../../supabase/functions/_shared/flow-rewrite-check";

afterEach(cleanup);

const TEXTO = "Oi, {{nome}}! Aqui é a Eva. Para não receber mais mensagens, responda SAIR.";
const msg = (id: string, extra: Record<string, unknown> = {}) => ({
  id,
  type: "mensagem",
  label: `Mensagem ${id}`,
  position: { x: 300, y: 0 },
  config: {
    texto: TEXTO,
    canal: "whatsapp",
    motivo: "carrinho",
    exige_whatsapp_validado: true,
    ...extra,
  },
});
const gat = {
  id: "gat",
  type: "gatilho",
  label: "Entrou",
  position: { x: 0, y: 0 },
  config: { event: "crm.lead.created" },
};
const atual = {
  nodes: [gat, msg("m1")],
  edges: [{ id: "e1", source: "gat", target: "m1" }],
} as unknown as FluxoGraph;

describe("Editar o Flow falando: conferência da proposta", () => {
  it("aceita uma proposta válida e mostra o que mudou", () => {
    const proposta = {
      nodes: [gat, msg("m1"), msg("m2")],
      edges: [
        { id: "e1", source: "gat", target: "m1" },
        { id: "e2", source: "m1", target: "m2" },
      ],
    };
    const r = conferirProposta(atual, proposta);
    expect(r.ok).toBe(true);
    if (r.ok) {
      expect(r.diff.nos_adicionados.map((n) => n.id)).toEqual(["m2"]);
      expect(r.diff.ligacoes_adicionadas).toHaveLength(1);
    }
  });

  it("recusa mensagem para número não validado", () => {
    const r = conferirProposta(atual, {
      nodes: [gat, msg("m1", { exige_whatsapp_validado: false })],
      edges: atual.edges,
    });
    expect(r.ok).toBe(false);
    if (!r.ok) expect(r.motivos.join(" ")).toMatch(/WhatsApp validado/);
  });

  it("recusa caixa inexistente e seta para caixa inexistente", () => {
    const tipo = conferirProposta(atual, {
      nodes: [gat, { ...msg("m1"), type: "teletransporte" }],
      edges: atual.edges,
    });
    expect(tipo.ok).toBe(false);
    const seta = conferirProposta(atual, {
      nodes: [gat, msg("m1")],
      edges: [{ id: "e9", source: "m1", target: "fantasma" }],
    });
    expect(seta.ok).toBe(false);
  });

  it("recusa tirar o SAIR de uma mensagem que já tinha", () => {
    const r = conferirProposta(atual, {
      nodes: [gat, msg("m1", { texto: "Oi {{nome}}, temos uma oferta para você hoje." })],
      edges: atual.edges,
    });
    expect(r.ok).toBe(false);
    if (!r.ok) expect(r.motivos.join(" ")).toMatch(/SAIR/);
  });

  it("a edge aplica as mesmas recusas no servidor", () => {
    const base = atual as unknown as FlowRewriteGraph;
    expect(checkFlowProposal({ nodes: [gat, msg("m1")], edges: atual.edges }, base).ok).toBe(true);
    const sem = checkFlowProposal(
      { nodes: [gat, msg("m1", { exige_whatsapp_validado: false })], edges: atual.edges },
      base,
    );
    expect(sem.ok).toBe(false);
    if (!sem.ok) expect(sem.code).toBe("proposal_unvalidated_number");
    const solta = checkFlowProposal(
      { nodes: [gat, msg("m1")], edges: [{ id: "e", source: "gat", target: "x" }] },
      base,
    );
    expect(solta.ok).toBe(false);
    if (!solta.ok) expect(solta.code).toBe("proposal_edge_missing_node");
    const tipo = checkFlowProposal({ nodes: [gat, { ...msg("m1"), type: "xx" }], edges: [] }, base);
    expect(tipo.ok).toBe(false);
    if (!tipo.ok) expect(tipo.code).toBe("proposal_node_type");
  });

  it("a edge só propõe: não grava em tabela nem chama RPC de escrita", () => {
    const fonte = readFileSync("supabase/functions/eva-flow-rewrite/index.ts", "utf8");
    expect(fonte).not.toMatch(/\.(insert|update|upsert|delete)\(/);
    // Só a leitura da flag (eva_admin_feature_flag_status), nenhuma RPC de escrita.
    const rpcs = [...fonte.matchAll(/\.rpc\(\s*"([a-z_]+)"/g)].map((m) => m[1]);
    expect(rpcs).toEqual(["eva_admin_feature_flag_status"]);
    expect(fonte).toContain("externalEffects: false");
  });

  it("a flag eva.flow_editar_natural é conferida no servidor antes da IA", () => {
    const fonte = readFileSync("supabase/functions/eva-flow-rewrite/index.ts", "utf8");
    expect(fonte).toContain('"eva.flow_editar_natural"');
    const check = fonte.indexOf("flowEditarNaturalFlagOn(flagStatus)");
    expect(check).toBeGreaterThan(-1);
    expect(check).toBeLessThan(fonte.indexOf("api.openai.com"));
    expect(fonte).toContain('"flow_editor_disabled"');
  });
});

describe("Editar o Flow falando: tela", () => {
  it("mostra antes e depois e só aplica no clique", async () => {
    const aplicar = vi.fn();
    const pedir = vi.fn(async () => ({
      nodes: [gat, msg("m1"), msg("m2")],
      edges: [
        { id: "e1", source: "gat", target: "m1" },
        { id: "e2", source: "m1", target: "m2" },
      ],
    }));
    render(
      <FluxoEditarNatural
        open
        onOpenChange={() => undefined}
        empresaId="emp"
        flowId="flow"
        graph={atual}
        onAplicar={aplicar}
        pedir={pedir}
      />,
    );
    expect(screen.getByTestId("fluxo-natural-aplicar")).toBeDisabled();
    fireEvent.change(screen.getByLabelText("O que mudar"), {
      target: { value: "adicione um segundo lembrete" },
    });
    fireEvent.click(screen.getByRole("button", { name: /Propor mudança/ }));
    await waitFor(() => expect(screen.getByTestId("fluxo-natural-diff")).toBeInTheDocument());
    expect(aplicar).not.toHaveBeenCalled();
    expect(screen.getByTestId("fluxo-natural-diff")).toHaveTextContent("Mensagem m2");
    fireEvent.click(screen.getByTestId("fluxo-natural-aplicar"));
    expect(aplicar).toHaveBeenCalledTimes(1);
    expect((aplicar.mock.calls[0] as unknown[])[0]).toMatchObject({
      nodes: expect.arrayContaining([expect.objectContaining({ id: "m2" })]),
    });
  });

  it("proposta recusada não pode ser aplicada", async () => {
    const aplicar = vi.fn();
    const pedir = vi.fn(async () => ({
      nodes: [gat, msg("m1", { exige_whatsapp_validado: false })],
      edges: atual.edges,
    }));
    render(
      <FluxoEditarNatural
        open
        onOpenChange={() => undefined}
        empresaId="emp"
        flowId="flow"
        graph={atual}
        onAplicar={aplicar}
        pedir={pedir}
      />,
    );
    fireEvent.change(screen.getByLabelText("O que mudar"), { target: { value: "mude o texto" } });
    fireEvent.click(screen.getByRole("button", { name: /Propor mudança/ }));
    await waitFor(() => expect(screen.getByTestId("fluxo-natural-recusada")).toBeInTheDocument());
    expect(screen.getByTestId("fluxo-natural-aplicar")).toBeDisabled();
    expect(aplicar).not.toHaveBeenCalled();
  });
});
