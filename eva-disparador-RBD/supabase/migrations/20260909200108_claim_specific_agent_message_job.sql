-- A controlled recovery must never restart a broad queue just to resolve one
-- identified inbound message. This function retains the canonical claim gates
-- and only returns the exact requested job to the service worker.
CREATE OR REPLACE FUNCTION public.claim_agent_message_job(
  p_job_id uuid,
  p_worker_id uuid
)
RETURNS SETOF public.agent_message_jobs
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, private, public
AS $$
BEGIN
  IF p_job_id IS NULL OR p_worker_id IS NULL THEN
    RAISE EXCEPTION 'job and worker identifiers are required' USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  WITH candidate AS (
    SELECT job.id
    FROM public.agent_message_jobs AS job
    JOIN public.agents AS agent
      ON agent.id = job.agent_id AND agent.status = 'active'
    JOIN public.conversations AS conversation
      ON conversation.id = job.conversation_id
     AND conversation.agent_id = job.agent_id
     AND conversation.device_id = job.device_id
     AND conversation.agent_paused = false
     AND conversation.status = 'active'
    JOIN public.device_empresa_assignments AS assignment
      ON assignment.device_id = job.device_id AND assignment.released_at IS NULL
    LEFT JOIN public.blast_campaigns AS campaign
      ON campaign.id = conversation.campaign_id
     AND campaign.agent_id = agent.id
     AND campaign.empresa_id = assignment.empresa_id
    LEFT JOIN public.blast_contacts AS contact
      ON contact.id = conversation.blast_contact_id
     AND contact.campaign_id = campaign.id
     AND contact.sent_device_id = job.device_id
     AND contact.status IN ('sent', 'replied', 'delivery_unknown')
    WHERE job.id = p_job_id
      AND (
        (job.status IN ('pending', 'failed') AND job.attempt_count < 5 AND job.next_attempt_at <= now())
        OR (job.status = 'processing' AND job.claimed_at < now() - interval '10 minutes')
      )
      AND private.eva_external_effect_allowed_internal('whatsapp_agent_reply', assignment.empresa_id)
      AND EXISTS (
        SELECT 1
        FROM private.eva_whatsapp_agent_reply_scopes AS scope
        WHERE scope.empresa_id = assignment.empresa_id
          AND scope.device_id = job.device_id
          AND scope.agent_id = agent.id
          AND (scope.conversation_id IS NULL OR scope.conversation_id = job.conversation_id)
          AND scope.active = true
          AND scope.starts_at <= now()
          AND scope.expires_at > now()
          AND scope.used_attempts < scope.max_attempts
          AND (
            (agent.type = 'receptive'
              AND scope.route_kind = 'spontaneous_inbound'
              AND job.route_kind = 'spontaneous_inbound'
              AND job.campaign_id IS NULL
              AND conversation.campaign_id IS NULL
              AND conversation.blast_contact_id IS NULL)
            OR
            (agent.type = 'prospecting'
              AND scope.route_kind = 'campaign_reply'
              AND job.route_kind = 'campaign_reply'
              AND job.campaign_id = scope.campaign_id
              AND scope.campaign_id = conversation.campaign_id
              AND campaign.id IS NOT NULL
              AND contact.id IS NOT NULL)
          )
      )
    FOR UPDATE OF job SKIP LOCKED
  )
  UPDATE public.agent_message_jobs AS job
  SET status = 'processing',
      claimed_at = now(),
      claim_token = p_worker_id,
      attempt_count = job.attempt_count + 1,
      safe_error = NULL,
      error_category = NULL,
      updated_at = now()
  FROM candidate
  WHERE job.id = candidate.id
  RETURNING job.*;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_agent_message_job(uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_agent_message_job(uuid, uuid)
  TO service_role;

NOTIFY pgrst, 'reload schema';
