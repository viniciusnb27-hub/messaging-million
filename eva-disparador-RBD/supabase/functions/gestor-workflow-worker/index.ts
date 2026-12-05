import { gestorServe } from "../_shared/gestor/serve.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";

function retryAt(attempts: number): string {
  const seconds = Math.min(3600, 15 * 2 ** Math.min(attempts, 8));
  return new Date(Date.now() + seconds * 1000).toISOString();
}

// Ações da régua de cobrança (workflow COLLECTION_CADENCE). Os comandos SQL
// são idempotentes por passo e revalidam a parcela: parcela paga não gera
// mensagem nem tarefa, mesmo em retry.
async function runCollectionAction(
  client: ReturnType<typeof serviceClient>,
  actionType: string,
  payload: Record<string, unknown>,
): Promise<Record<string, unknown>> {
  const dispatchId = String(payload.dispatchId ?? "");
  if (!dispatchId) throw new Error("dispatchId is required for collection actions.");
  const command =
    actionType === "QUEUE_NOTIFICATION"
      ? "command_queue_collection_messages"
      : actionType === "CREATE_TASK"
        ? "command_create_collection_task"
        : null;
  if (!command) throw new Error(`Unsupported collection action type: ${actionType}`);
  const { data, error } = await client.rpc(command, { input: { dispatchId } });
  if (error) throw error;
  return { collection: data as Record<string, unknown> };
}

gestorServe(async (request) => {
  const id = requestId(request);
  try {
    const secret = Deno.env.get("GESTOR_INTERNAL_API_HMAC_SECRET");
    if (!secret || request.headers.get("authorization") !== `Bearer ${secret}`) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }
    const client = serviceClient();
    const workerName = `workflow-${crypto.randomUUID()}`;
    const { data: actions, error } = await client.rpc("claim_workflow_action_runs", {
      worker_name: workerName,
      batch_size: 25,
    });
    if (error) throw error;

    const results: Array<{ id: string; status: string }> = [];
    for (const action of actions ?? []) {
      try {
        const configuration = (action.action_configuration ?? {}) as Record<string, unknown>;
        const context = (action.context_snapshot ?? {}) as Record<string, unknown>;
        const payload = (action.event_payload ?? {}) as Record<string, unknown>;
        let result: Record<string, unknown> = {};

        if (configuration.source === "COLLECTION_CADENCE") {
          result = await runCollectionAction(client, String(action.action_type), payload);
        } else {
          switch (String(action.action_type)) {
            case "EMIT_EVENT": {
              const eventType = String(
                configuration.eventType ?? `workflow.${action.action_code}.v1`,
              );
              const { error: outboxError } = await client.from("integration_outbox").insert({
                organization_id: action.organization_id,
                destination: String(configuration.destination ?? "EVA"),
                event_type: eventType,
                aggregate_type: action.entity_type,
                aggregate_id: action.entity_id,
                correlation_id: action.workflow_instance_id,
                payload: { ...payload, workflowActionRunId: action.action_run_id },
              });
              if (outboxError) throw outboxError;
              result = { eventType, queued: true };
              break;
            }
            case "CREATE_RECEIVABLES": {
              const scheduleId = String(
                context.billingScheduleId ?? payload.billingScheduleId ?? "",
              );
              if (!scheduleId)
                throw new Error("billingScheduleId is required for CREATE_RECEIVABLES.");
              const through = String(
                context.generateThrough ??
                  payload.generateThrough ??
                  new Date(Date.now() + 120 * 86400000).toISOString().slice(0, 10),
              );
              const { data, error: rpcError } = await client.rpc("generate_billing_obligations", {
                target_schedule_id: scheduleId,
                generate_through: through,
              });
              if (rpcError) throw rpcError;
              result = { generated: data };
              break;
            }
            case "QUEUE_NOTIFICATION":
            case "CALL_INTEGRATION":
            case "PROVISION_BENEFIT":
            case "CALCULATE_COMMISSION": {
              const destination =
                action.action_type === "QUEUE_NOTIFICATION"
                  ? "NOTIFICATIONS"
                  : String(configuration.provider ?? "WORKFLOW_ACTIONS");
              const { error: outboxError } = await client.from("integration_outbox").insert({
                organization_id: action.organization_id,
                destination,
                event_type: `workflow.action.${String(action.action_type).toLowerCase()}.v1`,
                aggregate_type: action.entity_type,
                aggregate_id: action.entity_id,
                correlation_id: action.workflow_instance_id,
                payload: {
                  actionCode: action.action_code,
                  configuration,
                  context,
                  eventPayload: payload,
                  idempotencyKey: action.idempotency_key,
                },
              });
              if (outboxError) throw outboxError;
              result = { destination, queued: true };
              break;
            }
            case "CREATE_TASK": {
              const accountId = String(
                context.customerAccountId ?? payload.customerAccountId ?? "",
              );
              if (!accountId) throw new Error("customerAccountId is required for CREATE_TASK.");
              const { error: taskError } = await client.from("customer_tasks").insert({
                organization_id: action.organization_id,
                customer_account_id: accountId,
                title: String(configuration.title ?? "Ação de workflow"),
                description: String(
                  configuration.description ?? "Criada automaticamente pelo workflow.",
                ),
                task_type: String(configuration.taskType ?? "FOLLOW_UP"),
                priority: String(configuration.priority ?? "NORMAL"),
                status: "OPEN",
              });
              if (taskError) throw taskError;
              result = { taskCreated: true };
              break;
            }
            case "ACTIVATE_AGREEMENT":
            case "SUSPEND_AGREEMENT": {
              const targetStatus =
                action.action_type === "ACTIVATE_AGREEMENT" ? "ACTIVE" : "SUSPENDED";
              const table =
                action.entity_type === "SUBSCRIPTION"
                  ? "subscriptions"
                  : action.entity_type === "ASSET_AGREEMENT"
                    ? "asset_agreements"
                    : "billing_agreements";
              const { error: updateError } = await client
                .from(table)
                .update({ status: targetStatus })
                .eq("id", action.entity_id);
              if (updateError) throw updateError;
              result = { table, status: targetStatus };
              break;
            }
            default:
              throw new Error(`Unsupported workflow action type: ${action.action_type}`);
          }
        }

        const { error: completeError } = await client.rpc("complete_workflow_action", {
          target_action_run_id: action.action_run_id,
          target_result: result,
        });
        if (completeError) throw completeError;
        results.push({ id: String(action.action_run_id), status: "SUCCEEDED" });
      } catch (processingError) {
        const reason =
          processingError instanceof Error ? processingError.message : "Workflow action failed.";
        await client.rpc("retry_workflow_action", {
          target_action_run_id: action.action_run_id,
          target_error: reason,
          retry_at: retryAt(Number(action.attempts ?? 1)),
        });
        results.push({ id: String(action.action_run_id), status: "RETRY" });
      }
    }

    return jsonResponse({ workerName, processed: results.length, results, requestId: id });
  } catch (error) {
    return errorResponse(error, id);
  }
});
