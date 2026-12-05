import { describe, expect, it } from "vitest";
import {
  batchKeyFor,
  nodeFiltersFor,
  parseMeiAudienceRequest,
  segmentFilters,
} from "@/lib/eva/lead-vault/campaign-audience";
import { parseQueueRequest } from "../../deploy/infrastructure/llm-node/lead-data-api/base-leads.mjs";
import {
  allSegmentOpeningMessages,
  pickOpeningTemplates,
  segmentOpeningMessages,
} from "../../supabase/functions/_shared/blast-segment-opening";
import { renderBlastMessage } from "../../workers/eva-queue/src/blast-domain";

const CAMPAIGN = "e8280300-0000-4000-8000-000000000101";
const base = { campaignId: CAMPAIGN, runKey: "run-12345678", quantity: 10 };

describe("regra do segmento", () => {
  it("restaurante = iFood; mei = MEI sem iFood; b2b = empresa sem iFood", () => {
    expect(segmentFilters("restaurante")).toEqual({ ifood: true });
    expect(segmentFilters("mei")).toEqual({ personType: "mei", ifood: false });
    expect(segmentFilters("b2b")).toEqual({ personType: "empresa", ifood: false });
  });

  it("o servidor deriva os filtros e ignora personType/ifood do navegador", () => {
    const req = parseMeiAudienceRequest({
      ...base,
      segmento: "b2b",
      filters: { uf: "pr", city: "Curitiba", cnae: "", personType: "mei", ifood: true },
    });
    expect(req?.filters).toEqual({
      uf: "PR",
      city: "Curitiba",
      cnae: "",
      personType: "empresa",
      ifood: false,
      segmento: "b2b",
    });
    const rest = parseMeiAudienceRequest({ ...base, segmento: "restaurante", filters: {} });
    expect(rest?.filters.ifood).toBe(true);
    expect(rest?.filters.personType).toBeUndefined();
    expect(rest?.filters.segmento).toBe("restaurante");
  });

  it("segmento inválido recusa; sem segmento mantém o comportamento antigo", () => {
    expect(parseMeiAudienceRequest({ ...base, segmento: "outro", filters: {} })).toBeNull();
    const legacy = parseMeiAudienceRequest({ ...base, filters: { personType: "mei" } });
    expect(legacy?.filters).toEqual({ uf: "", city: "", cnae: "", personType: "mei" });
  });

  it("ifood aceita true/false e recusa lixo", () => {
    expect(parseMeiAudienceRequest({ ...base, filters: { ifood: "false" } })?.filters.ifood).toBe(
      false,
    );
    expect(parseMeiAudienceRequest({ ...base, filters: { ifood: "talvez" } })).toBeNull();
  });

  it("o Cofre recebe ifood mas nunca o segmento; o segmento muda a chave do lote", () => {
    const req = parseMeiAudienceRequest({ ...base, segmento: "mei", filters: { uf: "PR" } })!;
    const node = nodeFiltersFor(req.filters);
    expect(node.ifood).toBe(false);
    expect(node.personType).toBe("mei");
    expect(node).not.toHaveProperty("segmento");
    const other = parseMeiAudienceRequest({ ...base, segmento: "b2b", filters: { uf: "PR" } })!;
    expect(batchKeyFor(req, null)).not.toBe(batchKeyFor(other, null));
  });
});

describe("Cofre: filtro ifood", () => {
  const body = { limit: 5, filters: { phone: "WHATSAPP_CONFIRMED" } };
  it("true, false e ausente", () => {
    expect(parseQueueRequest(body).ifood).toBeNull();
    expect(parseQueueRequest({ ...body, filters: { ...body.filters, ifood: true } }).ifood).toBe(
      true,
    );
    expect(parseQueueRequest({ ...body, filters: { ...body.filters, ifood: "false" } }).ifood).toBe(
      false,
    );
    expect(() =>
      parseQueueRequest({ ...body, filters: { ...body.filters, ifood: "x" } }),
    ).toThrow();
  });
});

describe("abertura por segmento", () => {
  const segments = [
    { segmento: "mei", opening_messages: ["Oi MEI", "  "] },
    { segmento: "b2b", opening_messages: [] },
    { segmento: "restaurante", opening_messages: ["Oi restaurante", "Olá restaurante"] },
  ];
  const agent = ["Oi do agente"];

  it("usa a lista do segmento quando não vazia", () => {
    expect(pickOpeningTemplates(agent, segments, "mei")).toEqual(["Oi MEI"]);
    expect(pickOpeningTemplates(agent, segments, "restaurante")).toHaveLength(2);
  });

  it("cai na abertura do agente: segmento vazio, sem segmento, sem linha", () => {
    expect(pickOpeningTemplates(agent, segments, "b2b")).toBe(agent);
    expect(pickOpeningTemplates(agent, segments, null)).toBe(agent);
    expect(pickOpeningTemplates(agent, [], "mei")).toBe(agent);
    expect(pickOpeningTemplates(agent, undefined, "mei")).toBe(agent);
    expect(segmentOpeningMessages(segments, "inexistente")).toEqual([]);
  });

  it("junta todas as aberturas dos segmentos para a conformidade", () => {
    expect(allSegmentOpeningMessages(segments)).toEqual([
      "Oi MEI",
      "Oi restaurante",
      "Olá restaurante",
    ]);
  });

  it("worker: renderBlastMessage prefere a lista do segmento", () => {
    const config = {
      first_prospecting_message: null,
      prospecting_messages: ["Agente {{nome_contato}}"],
      agent_persona_name: null,
      company_name: null,
    };
    expect(renderBlastMessage(config, { name: "Ana" }, ["Seg {{nome_contato}}"])?.text).toBe(
      "Seg Ana",
    );
    expect(renderBlastMessage(config, { name: "Ana" }, [])?.text).toBe("Agente Ana");
    expect(renderBlastMessage(config, { name: "Ana" })?.text).toBe("Agente Ana");
  });
});
