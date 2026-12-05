import { createFileRoute } from "@tanstack/react-router";
import type {} from "@tanstack/react-start";
import {
  BasePanelError,
  importBaseBatch,
  loadBaseConfig,
  loadBasePanel,
  loadBaseRegions,
  loadBaseSegments,
  parseBaseConfigRequest,
  parseBaseEmpresa,
  parseBaseImportRequest,
  parseBaseRegionsRequest,
  parseBaseSaveConfigRequest,
  parseBaseSaveSegmentsRequest,
  parseBaseSegmentsRequest,
  saveBaseConfig,
  saveBaseSegments,
} from "@/lib/eva/lead-vault/base-panel";

const headers = { "cache-control": "no-store, max-age=0" };
const MAX_BODY_BYTES = 90_000;

/**
 * Base de Leads (cartão em Integrações). POST, mesma origem, só Diretoria (conferida com o token de
 * quem chama). Ações: "stats" (painel por fonte e faixa), "regions" (produto por DDD ou cidade),
 * "config" e "save_config" (pesos de afinidade e alvos da fila diária), "segments" e "save_segments"
 * (tabela de segmentos: nome, CNAEs, ordem e horário, e o bônus da posição na prioridade) e "import" (um lote de planilha,
 * até 200 linhas). Desligada até LEAD_DATA_SOURCE_MODE e LEAD_DATA_NODE_READ_ONLY_ENABLED estarem ligados.
 * Telefone nunca volta para o navegador: as respostas trazem só contagens.
 */
export const Route = createFileRoute("/api/lead-data/v1/base")({
  server: {
    handlers: {
      POST: async ({ request }) => {
        if (!request.headers.get("authorization")?.startsWith("Bearer "))
          return Response.json({ error: "unauthorized" }, { status: 401, headers });
        let body: unknown;
        try {
          const raw = await request.text();
          if (new TextEncoder().encode(raw).byteLength > MAX_BODY_BYTES)
            return Response.json({ error: "payload_too_large" }, { status: 413, headers });
          body = JSON.parse(raw);
        } catch {
          return Response.json({ error: "invalid_json" }, { status: 400, headers });
        }
        const action = (body as { action?: unknown } | null)?.action;
        try {
          if (action === "stats") {
            const empresaId = parseBaseEmpresa(body);
            if (!empresaId)
              return Response.json({ error: "invalid_request" }, { status: 400, headers });
            return Response.json(await loadBasePanel(request, empresaId), { headers });
          }
          if (action === "import") {
            const input = parseBaseImportRequest(body);
            if (!input)
              return Response.json({ error: "invalid_request" }, { status: 400, headers });
            return Response.json(await importBaseBatch(request, input), { headers });
          }
          if (action === "regions") {
            const input = parseBaseRegionsRequest(body);
            if (!input)
              return Response.json({ error: "invalid_request" }, { status: 400, headers });
            return Response.json(await loadBaseRegions(request, input), { headers });
          }
          if (action === "config") {
            const input = parseBaseConfigRequest(body);
            if (!input)
              return Response.json({ error: "invalid_request" }, { status: 400, headers });
            return Response.json(await loadBaseConfig(request, input), { headers });
          }
          if (action === "segments") {
            const input = parseBaseSegmentsRequest(body);
            if (!input)
              return Response.json({ error: "invalid_request" }, { status: 400, headers });
            return Response.json(await loadBaseSegments(request, input), { headers });
          }
          if (action === "save_segments") {
            const input = parseBaseSaveSegmentsRequest(body);
            if (!input)
              return Response.json({ error: "invalid_request" }, { status: 400, headers });
            return Response.json(await saveBaseSegments(request, input), { headers });
          }
          if (action === "save_config") {
            const input = parseBaseSaveConfigRequest(body);
            if (!input)
              return Response.json({ error: "invalid_request" }, { status: 400, headers });
            return Response.json(await saveBaseConfig(request, input), { headers });
          }
          return Response.json({ error: "invalid_request" }, { status: 400, headers });
        } catch (error) {
          if (error instanceof BasePanelError)
            return Response.json({ error: error.code }, { status: error.status, headers });
          return Response.json({ error: "base_leads_failed" }, { status: 500, headers });
        }
      },
    },
  },
});
