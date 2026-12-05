export type EvaQueueJobV1 = {
  v: 1;
  job_type:
    | "blast_contact"
    | "message_outbox"
    | "agent_message"
    | "followup"
    | "inbound_event"
    | "reconcile_delivery";
  empresa_id: string;
  aggregate_id: string;
  correlation_id: string;
  campaign_id?: string;
  conversation_id?: string;
  created_at: string;
};

export type ClaimedEvaJob = {
  msg_id: number;
  read_ct: number;
  enqueued_at: string;
  vt: string;
  message: EvaQueueJobV1;
};

export type EvaJobOutcome =
  | { kind: "ack" }
  | { kind: "retry"; delaySeconds: number; safeError: string }
  | { kind: "dead_letter"; safeError: string };

export type EvaJobHandler = (job: ClaimedEvaJob, signal: AbortSignal) => Promise<EvaJobOutcome>;
