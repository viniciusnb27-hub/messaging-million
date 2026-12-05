import { deliverTextMessage } from "../_shared/messageDelivery.ts";
import {
  createServiceClient,
  errorResponse,
  getDeviceCredentials,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import { FlowTestError, runFlowTestAction, type TestGraph } from "../_shared/flow-test.ts";

// "Testar no meu WhatsApp": roda o Flow em modo teste para UM número que esteja na lista de
// destinos de teste da empresa. Lead fictício: esta função não lê nem grava lead, etapa,
// cobrança, execução de Flow nem métrica. O envio passa pela faixa transacional (flag
// eva.whatsapp_transacional, modo de teste, opt-out, WhatsApp validado, janela e limites).
// A tela chama "plan" uma vez e "send" a cada mensagem, no ritmo das esperas encurtadas.
const requestSchema = z
  .object({
    action: z.enum(["plan", "send"]),
    empresa_id: z.string().uuid(),
    flow_id: z.string().uuid(),
    destination: z.string().trim().min(10).max(20),
    node_id: z.string().trim().min(1).max(60).optional(),
    test_id: z.string().uuid(),
    // Aceito por compatibilidade com a tela, mas IGNORADO: o teste usa o grafo salvo do Flow.
    graph: z
      .object({
        nodes: z.array(z.record(z.string(), z.unknown())).max(60),
        edges: z.array(z.record(z.string(), z.unknown())).max(150),
      })
      .passthrough()
      .optional(),
  })
  .strict();

const FLOW_TESTE_NUMERO_FLAG = "eva.flow_teste_numero";

function flowTesteNumeroFlagOn(status: unknown): boolean {
  const flags = (status as { flags?: unknown } | null)?.flags;
  if (!Array.isArray(flags)) return false;
  const entry = flags.find(
    (item) => (item as { flagKey?: unknown } | null)?.flagKey === FLOW_TESTE_NUMERO_FLAG,
  ) as { enabled?: unknown } | undefined;
  return entry?.enabled === true;
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const actor = await requireUser(request);
    const input = await readValidatedJson(request, requestSchema);
    const service = createServiceClient();

    const { data: profile } = await service
      .from("eva_identity_profiles")
      .select("eva_role, status")
      .eq("user_id", actor.id)
      .maybeSingle();
    const isCLevel =
      profile?.status === "active" &&
      (profile.eva_role === "c_level" || profile.eva_role === "master");
    if (!isCLevel) {
      throw new HttpError(403, "eva_c_level_required", "Só a Diretoria pode testar o Flow.");
    }
    const { data: member } = await service
      .from("crm_empresa_members")
      .select("user_id")
      .eq("user_id", actor.id)
      .eq("empresa_id", input.empresa_id)
      .eq("active", true)
      .maybeSingle();
    if (!member) throw new HttpError(403, "empresa_forbidden", "Empresa não permitida.");
    const { data: flow } = await service
      .from("eva_flows")
      .select("id, empresa_id")
      .eq("id", input.flow_id)
      .maybeSingle();
    if (!flow || flow.empresa_id !== input.empresa_id) {
      throw new HttpError(404, "flow_not_found", "Este Flow não está mais disponível.");
    }
    // A flag vale no servidor: desligada, nada é planejado nem enviado.
    const { data: flagStatus, error: flagError } = await service.rpc(
      "eva_admin_feature_flag_status",
      { p_empresa_id: input.empresa_id },
    );
    if (flagError) throw new HttpError(503, "flag_unavailable", "Flag indisponível.");
    if (!flowTesteNumeroFlagOn(flagStatus)) {
      throw new HttpError(
        403,
        "flow_test_disabled",
        "O teste no WhatsApp ainda não está liberado para esta empresa.",
      );
    }
    // O grafo testado é o SALVO (última versão gravada do Flow), nunca o enviado pelo navegador.
    const { data: saved } = await service
      .from("eva_flow_versions")
      .select("graph")
      .eq("flow_id", flow.id)
      .eq("empresa_id", input.empresa_id)
      .order("version", { ascending: false })
      .limit(1)
      .maybeSingle();
    const savedGraph = saved?.graph as { nodes?: unknown; edges?: unknown } | null | undefined;
    if (!savedGraph || !Array.isArray(savedGraph.nodes) || !Array.isArray(savedGraph.edges)) {
      throw new HttpError(409, "flow_not_saved", "Salve o rascunho do Flow antes de testar.");
    }
    // F52-S: node_id fora do grafo salvo (caixa nova ainda não salva) é recusado aqui mesmo;
    // runFlowTestAction repete a checagem.
    if (
      input.node_id !== undefined &&
      !(savedGraph.nodes as { id?: unknown }[]).some((node) => node?.id === input.node_id)
    ) {
      throw new HttpError(
        409,
        "test_node_not_saved",
        "Esse passo não está no Flow salvo. Salve o rascunho antes de testar.",
      );
    }

    const result = await runFlowTestAction(
      {
        destinationInTestList: async (empresaId, destination) => {
          const { data, error } = await service.rpc("eva_flow_test_destination_ok", {
            p_empresa: empresaId,
            p_destination: destination,
          });
          return !error && data === true;
        },
        loadDevice: async (empresaId) => {
          const { data: assignments } = await service
            .from("device_empresa_assignments")
            .select("device_id")
            .eq("empresa_id", empresaId)
            .is("released_at", null);
          const ids = (assignments ?? []).map((a: { device_id: string }) => a.device_id);
          if (!ids.length) return null;
          const { data: device } = await service
            .from("devices")
            .select("id, provider, instance_name, status")
            .in("id", ids)
            .eq("status", "connected")
            .limit(1)
            .maybeSingle();
          if (!device) return null;
          return { ...device, ...(await getDeviceCredentials(service, device.id)) };
        },
        deliver: async (device, destination, text, key) => {
          await deliverTextMessage(
            {
              service,
              device,
              conversationId: null,
              agentId: null,
              source: "followup",
              idempotencyKey: key,
              persistMessage: false,
              transactional: { reason: "flow_crm", origin: "flow" },
            },
            destination,
            text,
          );
        },
      },
      {
        action: input.action,
        empresaId: input.empresa_id,
        flowId: input.flow_id,
        destination: input.destination,
        nodeId: input.node_id,
        testId: input.test_id,
        graph: savedGraph as unknown as TestGraph,
      },
    );
    logEvent("eva_flow_test", {
      actor_id: actor.id,
      flow_id: input.flow_id,
      action: input.action,
      sent: result.sent,
      external_effects: result.sent,
    });
    return jsonResponse(request, 200, { ...result, testOnly: true });
  } catch (error) {
    if (error instanceof FlowTestError) {
      return errorResponse(request, new HttpError(error.status, error.code, error.message));
    }
    // Recusa da entrega (número sem WhatsApp validado, fora da janela, limite, efeito externo desligado).
    const code = (error as { code?: unknown } | null)?.code;
    if (typeof code === "string" && /^(whatsapp_|external_effect_)/.test(code)) {
      return errorResponse(
        request,
        new HttpError(422, "send_refused", REFUSALS[code] ?? REFUSAL_DEFAULT),
      );
    }
    return errorResponse(request, error);
  }
});

const REFUSAL_DEFAULT = "O envio de teste foi recusado pelas travas de WhatsApp.";
const REFUSALS: Record<string, string> = {
  whatsapp_transactional_destination_not_in_test_list:
    "Este número não está na lista de destinos de teste.",
  whatsapp_transactional_destination_whatsapp_not_validated:
    "Este número ainda não está validado como WhatsApp.",
  whatsapp_transactional_outside_window: "Fora do horário de envio (8h às 20h).",
  whatsapp_transactional_transactional_disabled:
    "A faixa de envio 1:1 está desligada para esta empresa.",
  whatsapp_transactional_destination_opted_out: "Este número pediu para não receber mensagens.",
  external_effect_disabled: "O envio de WhatsApp está desligado para esta empresa.",
};
