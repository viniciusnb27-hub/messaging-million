import type { SupabaseClient } from "@supabase/supabase-js";
import type { DispatchAuthorityRuntimeConfig } from "../dispatch-authority-config";
import { createAgentMessageHandler } from "./agent-message";
import { createFencedBlastContactHandler } from "./fenced-blast-contact";
import { createReconcileDeliveryHandler } from "./reconcile-delivery";
import type { ClaimedEvaJob, EvaJobHandler, EvaJobOutcome } from "../types";

export function createEvaHandlerRegistry(input: {
  db: SupabaseClient;
  projectUrl: string;
  serviceRoleKey: string;
  lane: string;
  outboundMessagesEnabled: boolean;
  dispatchAuthority: DispatchAuthorityRuntimeConfig;
  sendQueue: (
    queueName: string,
    message: ClaimedEvaJob["message"],
    delaySeconds?: number,
  ) => Promise<void>;
}) {
  const agentMessage = createAgentMessageHandler({
    db: input.db,
    projectUrl: input.projectUrl,
    serviceRoleKey: input.serviceRoleKey,
  });
  const blastContact = createFencedBlastContactHandler({
    db: input.db,
    sendQueue: input.sendQueue,
    outboundMessagesEnabled: input.outboundMessagesEnabled,
    dispatchAuthority: input.dispatchAuthority,
  });
  const reconcileDelivery = createReconcileDeliveryHandler({ db: input.db });

  const notWired = async (job: ClaimedEvaJob): Promise<EvaJobOutcome> => ({
    kind: "retry",
    delaySeconds: 300,
    safeError: `handler_not_wired:${input.lane}:${job.message.job_type}`,
  });

  const handler: EvaJobHandler = async (job, signal) => {
    if (job.message.job_type === "agent_message") return agentMessage(job, signal);
    if (job.message.job_type === "blast_contact") return blastContact(job, signal);
    if (job.message.job_type === "reconcile_delivery") return reconcileDelivery(job);
    return notWired(job);
  };

  return handler;
}
