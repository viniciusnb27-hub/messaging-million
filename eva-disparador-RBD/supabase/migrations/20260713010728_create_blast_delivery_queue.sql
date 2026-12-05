BEGIN;

ALTER TABLE public.devices
  ADD COLUMN IF NOT EXISTS provider_state text,
  ADD COLUMN IF NOT EXISTS failure_streak integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS last_health_check_at timestamptz,
  ADD COLUMN IF NOT EXISTS last_error_code text,
  ADD COLUMN IF NOT EXISTS circuit_open_until timestamptz;

ALTER TABLE public.devices
  DROP CONSTRAINT IF EXISTS devices_failure_streak_non_negative,
  ADD CONSTRAINT devices_failure_streak_non_negative CHECK (failure_streak >= 0);

ALTER TABLE public.agent_devices
  ADD COLUMN IF NOT EXISTS lifecycle text NOT NULL DEFAULT 'active',
  ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT now();

ALTER TABLE public.agent_devices
  DROP CONSTRAINT IF EXISTS agent_devices_lifecycle_check,
  ADD CONSTRAINT agent_devices_lifecycle_check CHECK (lifecycle IN ('active', 'draining'));

CREATE INDEX IF NOT EXISTS idx_agent_devices_active_agent
  ON public.agent_devices (agent_id, lifecycle, created_at);
CREATE INDEX IF NOT EXISTS idx_agent_devices_device_lifecycle
  ON public.agent_devices (device_id, lifecycle, created_at);

ALTER TABLE public.blast_contacts
  ADD COLUMN IF NOT EXISTS attempt_count integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS next_attempt_at timestamptz,
  ADD COLUMN IF NOT EXISTS claimed_at timestamptz,
  ADD COLUMN IF NOT EXISTS claim_token uuid,
  ADD COLUMN IF NOT EXISTS provider_message_id text,
  ADD COLUMN IF NOT EXISTS last_attempt_at timestamptz;

UPDATE public.blast_contacts
SET next_attempt_at = COALESCE(next_attempt_at, now())
WHERE status = 'pending' AND next_attempt_at IS NULL;

ALTER TABLE public.blast_contacts
  DROP CONSTRAINT IF EXISTS blast_contacts_attempt_count_non_negative,
  ADD CONSTRAINT blast_contacts_attempt_count_non_negative CHECK (attempt_count >= 0);

CREATE INDEX IF NOT EXISTS idx_blast_contacts_due
  ON public.blast_contacts (campaign_id, next_attempt_at, id)
  WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS idx_blast_contacts_claimed
  ON public.blast_contacts (claimed_at)
  WHERE status = 'processing';
CREATE INDEX IF NOT EXISTS idx_blast_contacts_unknown
  ON public.blast_contacts (campaign_id, last_attempt_at)
  WHERE status = 'delivery_unknown';

CREATE TABLE IF NOT EXISTS public.blast_delivery_attempts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  contact_id uuid NOT NULL REFERENCES public.blast_contacts(id) ON DELETE CASCADE,
  campaign_id uuid NOT NULL REFERENCES public.blast_campaigns(id) ON DELETE CASCADE,
  device_id uuid REFERENCES public.devices(id) ON DELETE SET NULL,
  request_id uuid NOT NULL DEFAULT gen_random_uuid(),
  outcome text NOT NULL CHECK (outcome IN ('confirmed', 'rejected', 'unknown')),
  http_status integer,
  provider_code text,
  error_category text,
  safe_message text,
  provider_message_id text,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.blast_delivery_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.blast_delivery_attempts FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.blast_delivery_attempts TO authenticated;
GRANT ALL ON public.blast_delivery_attempts TO service_role;

DROP POLICY IF EXISTS "Users read own blast delivery attempts" ON public.blast_delivery_attempts;
CREATE POLICY "Users read own blast delivery attempts"
ON public.blast_delivery_attempts FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.blast_campaigns campaign
    WHERE campaign.id = blast_delivery_attempts.campaign_id
      AND campaign.user_id = (select auth.uid())
  )
);

CREATE INDEX IF NOT EXISTS idx_blast_delivery_attempts_contact_created
  ON public.blast_delivery_attempts (contact_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_blast_delivery_attempts_campaign_created
  ON public.blast_delivery_attempts (campaign_id, created_at DESC);

CREATE TABLE IF NOT EXISTS public.agent_message_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  incoming_message_id uuid NOT NULL UNIQUE REFERENCES public.messages(id) ON DELETE CASCADE,
  conversation_id uuid NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  agent_id uuid NOT NULL REFERENCES public.agents(id) ON DELETE CASCADE,
  device_id uuid REFERENCES public.devices(id) ON DELETE SET NULL,
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'processing', 'succeeded', 'failed')),
  attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  next_attempt_at timestamptz NOT NULL DEFAULT now(),
  claimed_at timestamptz,
  claim_token uuid,
  error_category text,
  safe_error text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.agent_message_jobs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.agent_message_jobs FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.agent_message_jobs TO authenticated;
GRANT ALL ON public.agent_message_jobs TO service_role;

DROP POLICY IF EXISTS "Users read own agent message jobs" ON public.agent_message_jobs;
CREATE POLICY "Users read own agent message jobs"
ON public.agent_message_jobs FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.agents agent
    WHERE agent.id = agent_message_jobs.agent_id
      AND agent.user_id = (select auth.uid())
  )
  OR (
    device_id IS NOT NULL
    AND private.user_can_access_device((select auth.uid()), device_id)
  )
);

CREATE INDEX IF NOT EXISTS idx_agent_message_jobs_due
  ON public.agent_message_jobs (next_attempt_at, id)
  WHERE status IN ('pending', 'failed');
CREATE INDEX IF NOT EXISTS idx_agent_message_jobs_conversation
  ON public.agent_message_jobs (conversation_id, created_at DESC);

CREATE OR REPLACE FUNCTION public.upsert_device_credentials_for_service(
  p_device_id uuid,
  p_api_url text,
  p_api_token text,
  p_admin_token text,
  p_instance_token text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = private, public
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.devices WHERE id = p_device_id) THEN
    RAISE EXCEPTION 'Device not found';
  END IF;

  INSERT INTO private.device_credentials (
    device_id,
    api_url,
    api_token,
    admin_token,
    instance_token
  )
  VALUES (
    p_device_id,
    NULLIF(trim(p_api_url), ''),
    NULLIF(trim(p_api_token), ''),
    NULLIF(trim(p_admin_token), ''),
    NULLIF(trim(p_instance_token), '')
  )
  ON CONFLICT (device_id) DO UPDATE
  SET api_url = COALESCE(EXCLUDED.api_url, private.device_credentials.api_url),
      api_token = COALESCE(EXCLUDED.api_token, private.device_credentials.api_token),
      admin_token = COALESCE(EXCLUDED.admin_token, private.device_credentials.admin_token),
      instance_token = COALESCE(
        EXCLUDED.instance_token,
        private.device_credentials.instance_token
      ),
      updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION public.upsert_device_credentials_for_service(
  uuid,
  text,
  text,
  text,
  text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.upsert_device_credentials_for_service(
  uuid,
  text,
  text,
  text,
  text
) TO service_role;

CREATE OR REPLACE FUNCTION public.find_webhook_device_for_service(
  p_provider text,
  p_instance_value text
)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = private, public
AS $$
  SELECT device.id
  FROM public.devices device
  LEFT JOIN private.device_credentials credential ON credential.device_id = device.id
  WHERE device.provider = p_provider
    AND device.status = 'connected'
    AND (
      device.instance_name = p_instance_value
      OR credential.instance_token = p_instance_value
    )
  ORDER BY
    CASE WHEN device.instance_name = p_instance_value THEN 0 ELSE 1 END,
    device.created_at DESC
  LIMIT 1;
$$;

REVOKE ALL ON FUNCTION public.find_webhook_device_for_service(text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.find_webhook_device_for_service(text, text)
  TO service_role;

CREATE OR REPLACE FUNCTION public.record_device_health(
  p_device_id uuid,
  p_healthy boolean,
  p_provider_state text,
  p_error_code text,
  p_circuit_seconds integer DEFAULT 0
)
RETURNS public.devices
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  device_row public.devices;
BEGIN
  UPDATE public.devices
  SET provider_state = left(COALESCE(p_provider_state, 'unknown'), 80),
      last_health_check_at = now(),
      last_error_code = CASE WHEN p_healthy THEN NULL ELSE left(p_error_code, 120) END,
      failure_streak = CASE WHEN p_healthy THEN 0 ELSE failure_streak + 1 END,
      health_score = CASE
        WHEN p_healthy THEN LEAST(1.0, health_score + 0.1)
        ELSE GREATEST(0.05, health_score * 0.6)
      END,
      circuit_open_until = CASE
        WHEN p_healthy THEN NULL
        WHEN p_circuit_seconds > 0
          THEN now() + make_interval(secs => LEAST(p_circuit_seconds, 3600))
        ELSE circuit_open_until
      END,
      status = CASE
        WHEN p_healthy THEN 'connected'::public.device_status
        WHEN p_provider_state IN ('disconnected', 'close', 'closed')
          THEN 'disconnected'::public.device_status
        ELSE status
      END
  WHERE id = p_device_id
  RETURNING * INTO device_row;

  RETURN device_row;
END;
$$;

REVOKE ALL ON FUNCTION public.record_device_health(uuid, boolean, text, text, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_device_health(uuid, boolean, text, text, integer)
  TO service_role;

CREATE OR REPLACE FUNCTION public.claim_blast_contacts(
  p_campaign_id uuid,
  p_limit integer,
  p_worker_id uuid
)
RETURNS SETOF public.blast_contacts
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF p_limit < 1 OR p_limit > 50 THEN
    RAISE EXCEPTION 'Invalid claim limit';
  END IF;

  RETURN QUERY
  WITH candidates AS (
    SELECT contact.id
    FROM public.blast_contacts contact
    JOIN public.blast_campaigns campaign ON campaign.id = contact.campaign_id
    WHERE campaign.id = p_campaign_id
      AND campaign.status = 'running'
      AND (
        (
          contact.status = 'pending'
          AND COALESCE(contact.next_attempt_at, now()) <= now()
        )
        OR (
          contact.status = 'processing'
          AND contact.claimed_at < now() - interval '10 minutes'
        )
      )
    ORDER BY COALESCE(contact.next_attempt_at, contact.claimed_at, campaign.created_at), contact.id
    FOR UPDATE OF contact SKIP LOCKED
    LIMIT p_limit
  )
  UPDATE public.blast_contacts contact
  SET status = 'processing',
      claimed_at = now(),
      claim_token = p_worker_id,
      attempt_count = contact.attempt_count + 1,
      last_attempt_at = now(),
      error_message = NULL
  FROM candidates
  WHERE contact.id = candidates.id
  RETURNING contact.*;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_blast_contacts(uuid, integer, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_blast_contacts(uuid, integer, uuid)
  TO service_role;

CREATE OR REPLACE FUNCTION public.start_blast_campaign(p_campaign_id uuid)
RETURNS public.blast_campaigns
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  campaign_row public.blast_campaigns;
BEGIN
  SELECT * INTO campaign_row
  FROM public.blast_campaigns
  WHERE id = p_campaign_id
  FOR UPDATE;

  IF campaign_row.id IS NULL
    OR campaign_row.user_id <> (select auth.uid()) THEN
    RAISE EXCEPTION 'Campaign not found';
  END IF;

  IF campaign_row.status = 'completed' THEN
    RAISE EXCEPTION 'Completed campaigns cannot be restarted';
  END IF;

  WITH ordered_contacts AS (
    SELECT contact.id,
      row_number() OVER (ORDER BY contact.next_attempt_at NULLS FIRST, contact.id) - 1 AS position
    FROM public.blast_contacts contact
    WHERE contact.campaign_id = p_campaign_id
      AND contact.status = 'pending'
  )
  UPDATE public.blast_contacts contact
  SET next_attempt_at = GREATEST(
        now(),
        COALESCE(campaign_row.scheduled_at, now())
      ) + make_interval(
        secs => ordered_contacts.position::integer * GREATEST(campaign_row.interval_seconds, 5)
      ),
      claimed_at = NULL,
      claim_token = NULL,
      error_message = NULL
  FROM ordered_contacts
  WHERE contact.id = ordered_contacts.id;

  UPDATE public.blast_campaigns
  SET status = 'running',
      started_at = COALESCE(started_at, now()),
      completed_at = NULL,
      error_message = NULL
  WHERE id = p_campaign_id
  RETURNING * INTO campaign_row;

  RETURN campaign_row;
END;
$$;

REVOKE ALL ON FUNCTION public.start_blast_campaign(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_blast_campaign(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.resolve_blast_contact(
  p_contact_id uuid,
  p_resolution text
)
RETURNS public.blast_contacts
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  resolved public.blast_contacts;
BEGIN
  IF (select auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF p_resolution NOT IN ('mark_sent', 'retry', 'cancel') THEN
    RAISE EXCEPTION 'Invalid resolution';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.blast_contacts contact
    JOIN public.blast_campaigns campaign ON campaign.id = contact.campaign_id
    WHERE contact.id = p_contact_id
      AND campaign.user_id = (select auth.uid())
  ) THEN
    RAISE EXCEPTION 'Contact not found';
  END IF;

  IF p_resolution = 'mark_sent' THEN
    UPDATE public.blast_contacts
    SET status = 'sent',
        sent_at = COALESCE(sent_at, now()),
        claimed_at = NULL,
        claim_token = NULL,
        next_attempt_at = NULL,
        error_message = NULL
    WHERE id = p_contact_id
      AND status = 'delivery_unknown'
    RETURNING * INTO resolved;
  ELSIF p_resolution = 'retry' THEN
    UPDATE public.blast_contacts
    SET status = 'pending',
        sent_at = NULL,
        claimed_at = NULL,
        claim_token = NULL,
        next_attempt_at = now(),
        error_message = NULL
    WHERE id = p_contact_id
      AND status = 'delivery_unknown'
    RETURNING * INTO resolved;
  ELSE
    UPDATE public.blast_contacts
    SET status = 'cancelled',
        sent_at = NULL,
        claimed_at = NULL,
        claim_token = NULL,
        next_attempt_at = NULL,
        error_message = 'Cancelado pelo usuário'
    WHERE id = p_contact_id
      AND status IN ('pending', 'processing', 'delivery_unknown', 'error')
    RETURNING * INTO resolved;
  END IF;

  IF resolved.id IS NULL THEN
    RAISE EXCEPTION 'Contact cannot be resolved from its current status';
  END IF;

  RETURN resolved;
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_blast_contact(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.resolve_blast_contact(uuid, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.save_agent_device_pool(
  p_agent_id uuid,
  p_devices jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  owner_id uuid;
BEGIN
  IF jsonb_typeof(COALESCE(p_devices, '[]'::jsonb)) <> 'array' THEN
    RAISE EXCEPTION 'Devices must be an array';
  END IF;

  SELECT user_id INTO owner_id
  FROM public.agents
  WHERE id = p_agent_id
  FOR UPDATE;

  IF owner_id IS NULL OR owner_id <> (select auth.uid()) THEN
    RAISE EXCEPTION 'Agent not found';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(COALESCE(p_devices, '[]'::jsonb))
      AS requested(device_id uuid, weight numeric, daily_limit integer)
    LEFT JOIN public.devices device
      ON device.id = requested.device_id
     AND device.user_id = owner_id
    WHERE requested.device_id IS NULL
       OR device.id IS NULL
       OR COALESCE(requested.weight, 1) <= 0
       OR COALESCE(requested.daily_limit, 200) < 1
  ) THEN
    RAISE EXCEPTION 'Invalid device pool';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(COALESCE(p_devices, '[]'::jsonb))
      AS requested(device_id uuid, weight numeric, daily_limit integer)
    JOIN public.agent_devices binding ON binding.device_id = requested.device_id
    JOIN public.agents other_agent ON other_agent.id = binding.agent_id
    WHERE binding.agent_id <> p_agent_id
      AND binding.lifecycle = 'active'
      AND other_agent.status = 'active'
  ) THEN
    RAISE EXCEPTION 'Device already belongs to another active agent';
  END IF;

  UPDATE public.agent_devices binding
  SET lifecycle = 'draining',
      updated_at = now()
  WHERE binding.agent_id = p_agent_id
    AND binding.lifecycle = 'active'
    AND NOT EXISTS (
      SELECT 1
      FROM jsonb_to_recordset(COALESCE(p_devices, '[]'::jsonb))
        AS requested(device_id uuid, weight numeric, daily_limit integer)
      WHERE requested.device_id = binding.device_id
    )
    AND (
      EXISTS (
        SELECT 1
        FROM public.conversations conversation
        WHERE conversation.agent_id = p_agent_id
          AND conversation.device_id = binding.device_id
          AND conversation.status IN ('active', 'paused', 'transferred')
      )
      OR EXISTS (
        SELECT 1
        FROM public.blast_contacts contact
        JOIN public.blast_campaigns campaign ON campaign.id = contact.campaign_id
        WHERE campaign.agent_id = p_agent_id
          AND contact.sent_device_id = binding.device_id
          AND contact.status IN ('sent', 'replied', 'delivery_unknown')
      )
    );

  DELETE FROM public.agent_devices binding
  WHERE binding.agent_id = p_agent_id
    AND NOT EXISTS (
      SELECT 1
      FROM jsonb_to_recordset(COALESCE(p_devices, '[]'::jsonb))
        AS requested(device_id uuid, weight numeric, daily_limit integer)
      WHERE requested.device_id = binding.device_id
    )
    AND binding.lifecycle = 'active';

  INSERT INTO public.agent_devices (
    agent_id,
    device_id,
    weight,
    daily_limit,
    lifecycle,
    updated_at
  )
  SELECT
    p_agent_id,
    requested.device_id,
    COALESCE(requested.weight, 1),
    COALESCE(requested.daily_limit, 200),
    'active',
    now()
  FROM jsonb_to_recordset(COALESCE(p_devices, '[]'::jsonb))
    AS requested(device_id uuid, weight numeric, daily_limit integer)
  ON CONFLICT (agent_id, device_id) DO UPDATE
  SET weight = EXCLUDED.weight,
      daily_limit = EXCLUDED.daily_limit,
      lifecycle = 'active',
      updated_at = now();

  UPDATE public.agents
  SET status = CASE
    WHEN EXISTS (
      SELECT 1
      FROM public.agent_devices binding
      WHERE binding.agent_id = p_agent_id
        AND binding.lifecycle IN ('active', 'draining')
    ) THEN 'active'::public.agent_status
    ELSE 'paused'::public.agent_status
  END
  WHERE id = p_agent_id;
END;
$$;

REVOKE ALL ON FUNCTION public.save_agent_device_pool(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_agent_device_pool(uuid, jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.resolve_inbound_route(
  p_device_id uuid,
  p_phone text
)
RETURNS TABLE (
  conversation_id uuid,
  agent_id uuid,
  route_reason text,
  routing_conflict boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  canonical_phone text;
  candidate_count integer;
  candidate_agent_id uuid;
BEGIN
  canonical_phone := regexp_replace(COALESCE(p_phone, ''), '\\D', '', 'g');
  IF canonical_phone LIKE '55%' AND length(canonical_phone) = 12 THEN
    canonical_phone := substring(canonical_phone FROM 1 FOR 4)
      || '9'
      || substring(canonical_phone FROM 5);
  END IF;

  RETURN QUERY
  SELECT conversation.id, conversation.agent_id, 'conversation'::text, false
  FROM public.conversations conversation
  WHERE conversation.device_id = p_device_id
    AND (
      CASE
        WHEN regexp_replace(conversation.contact_number, '\\D', '', 'g') LIKE '55%'
          AND length(regexp_replace(conversation.contact_number, '\\D', '', 'g')) = 12
        THEN substring(regexp_replace(conversation.contact_number, '\\D', '', 'g') FROM 1 FOR 4)
          || '9'
          || substring(regexp_replace(conversation.contact_number, '\\D', '', 'g') FROM 5)
        ELSE regexp_replace(conversation.contact_number, '\\D', '', 'g')
      END
    ) = canonical_phone
    AND conversation.status IN ('active', 'paused', 'transferred')
  ORDER BY conversation.is_waiting_reply DESC, conversation.last_message_at DESC NULLS LAST
  LIMIT 1;
  IF FOUND THEN RETURN; END IF;

  RETURN QUERY
  SELECT NULL::uuid, campaign.agent_id, 'blast'::text, false
  FROM public.blast_contacts contact
  JOIN public.blast_campaigns campaign ON campaign.id = contact.campaign_id
  WHERE contact.sent_device_id = p_device_id
    AND contact.status IN ('sent', 'replied', 'delivery_unknown')
    AND (
      CASE
        WHEN regexp_replace(contact.phone, '\\D', '', 'g') LIKE '55%'
          AND length(regexp_replace(contact.phone, '\\D', '', 'g')) = 12
        THEN substring(regexp_replace(contact.phone, '\\D', '', 'g') FROM 1 FOR 4)
          || '9'
          || substring(regexp_replace(contact.phone, '\\D', '', 'g') FROM 5)
        ELSE regexp_replace(contact.phone, '\\D', '', 'g')
      END
    ) = canonical_phone
  ORDER BY contact.sent_at DESC NULLS LAST, contact.last_attempt_at DESC NULLS LAST
  LIMIT 1;
  IF FOUND THEN RETURN; END IF;

  SELECT
    count(*),
    (array_agg(binding.agent_id ORDER BY binding.created_at))[1]
  INTO candidate_count, candidate_agent_id
  FROM public.agent_devices binding
  JOIN public.agents agent ON agent.id = binding.agent_id
  WHERE binding.device_id = p_device_id
    AND binding.lifecycle IN ('active', 'draining')
    AND agent.status = 'active';

  IF candidate_count = 1 THEN
    RETURN QUERY SELECT NULL::uuid, candidate_agent_id, 'binding'::text, false;
  ELSIF candidate_count > 1 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::uuid, 'conflict'::text, true;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_inbound_route(uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_inbound_route(uuid, text)
  TO service_role;

CREATE OR REPLACE FUNCTION public.enqueue_agent_message_job(
  p_incoming_message_id uuid,
  p_conversation_id uuid,
  p_agent_id uuid,
  p_device_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  job_id uuid;
BEGIN
  INSERT INTO public.agent_message_jobs (
    incoming_message_id,
    conversation_id,
    agent_id,
    device_id
  )
  VALUES (
    p_incoming_message_id,
    p_conversation_id,
    p_agent_id,
    p_device_id
  )
  ON CONFLICT (incoming_message_id) DO UPDATE
  SET next_attempt_at = CASE
        WHEN agent_message_jobs.status IN ('pending', 'failed')
        THEN LEAST(agent_message_jobs.next_attempt_at, now())
        ELSE agent_message_jobs.next_attempt_at
      END,
      updated_at = now()
  RETURNING id INTO job_id;

  RETURN job_id;
END;
$$;

REVOKE ALL ON FUNCTION public.enqueue_agent_message_job(uuid, uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.enqueue_agent_message_job(uuid, uuid, uuid, uuid)
  TO service_role;

CREATE OR REPLACE FUNCTION public.claim_agent_message_jobs(
  p_limit integer,
  p_worker_id uuid
)
RETURNS SETOF public.agent_message_jobs
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF p_limit < 1 OR p_limit > 25 THEN
    RAISE EXCEPTION 'Invalid claim limit';
  END IF;

  RETURN QUERY
  WITH candidates AS (
    SELECT job.id
    FROM public.agent_message_jobs job
    WHERE (
        job.status IN ('pending', 'failed')
        AND job.attempt_count < 5
        AND job.next_attempt_at <= now()
      )
      OR (
        job.status = 'processing'
        AND job.claimed_at < now() - interval '10 minutes'
      )
    ORDER BY job.next_attempt_at, job.id
    FOR UPDATE OF job SKIP LOCKED
    LIMIT p_limit
  )
  UPDATE public.agent_message_jobs job
  SET status = 'processing',
      claimed_at = now(),
      claim_token = p_worker_id,
      attempt_count = job.attempt_count + 1,
      safe_error = NULL,
      error_category = NULL,
      updated_at = now()
  FROM candidates
  WHERE job.id = candidates.id
  RETURNING job.*;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_agent_message_jobs(integer, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_agent_message_jobs(integer, uuid)
  TO service_role;

CREATE OR REPLACE FUNCTION public.retry_agent_message_job(p_job_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.agent_message_jobs job
    JOIN public.agents agent ON agent.id = job.agent_id
    WHERE job.id = p_job_id
      AND (
        agent.user_id = (select auth.uid())
        OR (
          job.device_id IS NOT NULL
          AND private.user_can_access_device((select auth.uid()), job.device_id)
        )
      )
  ) THEN
    RAISE EXCEPTION 'Job not found';
  END IF;

  UPDATE public.agent_message_jobs
  SET status = 'pending',
      attempt_count = 0,
      next_attempt_at = now(),
      claimed_at = NULL,
      claim_token = NULL,
      safe_error = NULL,
      error_category = NULL,
      updated_at = now()
  WHERE id = p_job_id
    AND status = 'failed';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Job is not retryable';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.retry_agent_message_job(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.retry_agent_message_job(uuid) TO authenticated;

COMMIT;
