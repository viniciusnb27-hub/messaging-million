import { createClient } from "@supabase/supabase-js";
import type { ClaimedEvaJob, EvaQueueJobV1 } from "./types";

export function createEvaQueueClient(config: { supabaseUrl: string; serviceRoleKey: string }) {
  const db = createClient(config.supabaseUrl, config.serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  return {
    async read(queueName: string, vt: number, qty: number) {
      const { data, error } = await db.rpc(
        "eva_queue_read" as never,
        {
          p_queue_name: queueName,
          p_vt: vt,
          p_qty: qty,
        } as never,
      );
      if (error) throw error;
      return (data ?? []) as unknown as ClaimedEvaJob[];
    },

    async ack(queueName: string, messageIds: number[]) {
      if (!messageIds.length) return;
      const { error } = await db.rpc(
        "eva_queue_ack" as never,
        {
          p_queue_name: queueName,
          p_message_ids: messageIds,
        } as never,
      );
      if (error) throw error;
    },

    async retry(queueName: string, messageId: number, delaySeconds: number) {
      const { error } = await db.rpc(
        "eva_queue_retry" as never,
        {
          p_queue_name: queueName,
          p_message_id: messageId,
          p_delay: delaySeconds,
        } as never,
      );
      if (error) throw error;
    },

    async deadLetter(queueName: string, job: ClaimedEvaJob, safeError: string) {
      const { error } = await db.rpc(
        "eva_queue_dead_letter" as never,
        {
          p_queue_name: queueName,
          p_message_id: job.msg_id,
          p_read_count: job.read_ct,
          p_message: job.message,
          p_safe_error: safeError,
        } as never,
      );
      if (error) throw error;
    },

    async send(queueName: string, message: EvaQueueJobV1, delaySeconds = 0) {
      const { error } = await db.rpc(
        "eva_queue_send" as never,
        {
          p_queue_name: queueName,
          p_message: message,
          p_delay: delaySeconds,
        } as never,
      );
      if (error) throw error;
    },

    db,
  };
}
