-- Production remediation: provider webhook credentials, outbound audit state,
-- and deterministic campaign reconciliation. This migration is expansive.

CREATE TABLE IF NOT EXISTS private.provider_webhook_auth (
  device_id uuid PRIMARY KEY REFERENCES public.devices(id) ON DELETE CASCADE,
  provider text NOT NULL CHECK (provider IN ('evolution', 'uazapi')),
  token_hash text,
  mode text NOT NULL CHECK (mode IN ('header', 'url_token')),
  previous_token_hash text,
  previous_valid_until timestamptz,
  pending_token_hash text,
  pending_mode text CHECK (pending_mode IN ('header', 'url_token')),
  pending_valid_until timestamptz,
  rotated_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS private.runtime_request_secrets (
  name text PRIMARY KEY,
  secret_hash text NOT NULL,
  rotated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE private.runtime_request_secrets ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.runtime_request_secrets FROM PUBLIC, anon, authenticated;
GRANT ALL ON private.runtime_request_secrets TO service_role;

CREATE OR REPLACE FUNCTION public.set_internal_request_secret_for_service(p_secret text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF length(coalesce(p_secret, '')) < 32 THEN
    RAISE EXCEPTION 'invalid internal request secret' USING ERRCODE = '22023';
  END IF;

  INSERT INTO private.runtime_request_secrets (name, secret_hash, rotated_at)
  VALUES ('eva_internal_request', encode(extensions.digest(p_secret, 'sha256'), 'hex'), now())
  ON CONFLICT (name) DO UPDATE
  SET secret_hash = EXCLUDED.secret_hash,
      rotated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION public.set_internal_request_secret_for_service(text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.set_internal_request_secret_for_service(text)
  TO service_role;

CREATE OR REPLACE FUNCTION public.verify_internal_request_secret_for_service(p_secret text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM private.runtime_request_secrets secret
    WHERE secret.name = 'eva_internal_request'
      AND secret.secret_hash = encode(
        extensions.digest(coalesce(p_secret, ''), 'sha256'),
        'hex'
      )
  );
$$;

REVOKE ALL ON FUNCTION public.verify_internal_request_secret_for_service(text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_internal_request_secret_for_service(text)
  TO service_role;

ALTER TABLE private.provider_webhook_auth ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.provider_webhook_auth FROM PUBLIC, anon, authenticated;
GRANT ALL ON private.provider_webhook_auth TO service_role;

CREATE OR REPLACE FUNCTION public.stage_provider_webhook_auth_for_service(
  p_device_id uuid,
  p_provider text,
  p_token text,
  p_mode text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF p_provider NOT IN ('evolution', 'uazapi')
     OR p_mode NOT IN ('header', 'url_token')
     OR length(coalesce(p_token, '')) < 32 THEN
    RAISE EXCEPTION 'invalid webhook authentication parameters' USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.devices d
    WHERE d.id = p_device_id
      AND d.provider = p_provider
  ) THEN
    RAISE EXCEPTION 'device/provider mismatch' USING ERRCODE = '22023';
  END IF;

  INSERT INTO private.provider_webhook_auth (
    device_id,
    provider,
    token_hash,
    mode,
    pending_token_hash,
    pending_mode,
    pending_valid_until,
    rotated_at
  )
  VALUES (
    p_device_id,
    p_provider,
    NULL,
    p_mode,
    encode(extensions.digest(p_token, 'sha256'), 'hex'),
    p_mode,
    now() + interval '15 minutes',
    now()
  )
  ON CONFLICT (device_id) DO UPDATE
  SET provider = EXCLUDED.provider,
      pending_token_hash = EXCLUDED.pending_token_hash,
      pending_mode = EXCLUDED.pending_mode,
      pending_valid_until = EXCLUDED.pending_valid_until,
      rotated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION public.stage_provider_webhook_auth_for_service(uuid, text, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.stage_provider_webhook_auth_for_service(uuid, text, text, text)
  TO service_role;

CREATE OR REPLACE FUNCTION public.activate_provider_webhook_auth_for_service(
  p_device_id uuid,
  p_provider text,
  p_token text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  candidate_hash text := encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex');
BEGIN
  UPDATE private.provider_webhook_auth auth
  SET previous_token_hash = auth.token_hash,
      previous_valid_until = CASE
        WHEN auth.token_hash IS NULL THEN NULL
        ELSE now() + interval '15 minutes'
      END,
      token_hash = auth.pending_token_hash,
      mode = coalesce(auth.pending_mode, auth.mode),
      pending_token_hash = NULL,
      pending_mode = NULL,
      pending_valid_until = NULL,
      rotated_at = now()
  WHERE auth.device_id = p_device_id
    AND auth.provider = p_provider
    AND auth.pending_valid_until > now()
    AND auth.pending_token_hash = candidate_hash;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'pending webhook credential not found' USING ERRCODE = 'P0002';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.activate_provider_webhook_auth_for_service(uuid, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.activate_provider_webhook_auth_for_service(uuid, text, text)
  TO service_role;

CREATE OR REPLACE FUNCTION public.has_provider_webhook_auth_for_service(
  p_device_id uuid,
  p_provider text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM private.provider_webhook_auth auth
    WHERE auth.device_id = p_device_id
      AND auth.provider = p_provider
      AND auth.token_hash IS NOT NULL
  );
$$;

REVOKE ALL ON FUNCTION public.has_provider_webhook_auth_for_service(uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.has_provider_webhook_auth_for_service(uuid, text)
  TO service_role;

CREATE OR REPLACE FUNCTION public.verify_provider_webhook_auth_for_service(
  p_device_id uuid,
  p_provider text,
  p_token text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM private.provider_webhook_auth auth
    WHERE auth.device_id = p_device_id
      AND auth.provider = p_provider
      AND (
        auth.token_hash = encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex')
        OR (
          auth.previous_valid_until > now()
          AND auth.previous_token_hash = encode(
            extensions.digest(coalesce(p_token, ''), 'sha256'),
            'hex'
          )
        )
        OR (
          auth.pending_valid_until > now()
          AND auth.pending_token_hash = encode(
            extensions.digest(coalesce(p_token, ''), 'sha256'),
            'hex'
          )
        )
      )
  );
$$;

REVOKE ALL ON FUNCTION public.verify_provider_webhook_auth_for_service(uuid, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_provider_webhook_auth_for_service(uuid, text, text)
  TO service_role;

CREATE TABLE IF NOT EXISTS public.message_delivery_outbox (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid REFERENCES public.conversations(id) ON DELETE SET NULL,
  agent_id uuid REFERENCES public.agents(id) ON DELETE SET NULL,
  device_id uuid REFERENCES public.devices(id) ON DELETE SET NULL,
  source text NOT NULL CHECK (
    source IN ('agent', 'followup', 'appointment_reminder', 'transfer', 'clinic_activation')
  ),
  idempotency_key text,
  content text,
  media_url text,
  media_type text,
  status text NOT NULL DEFAULT 'pending' CHECK (
    status IN ('pending', 'sending', 'sent', 'delivery_unknown', 'failed', 'cancelled')
  ),
  attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  provider_message_id text,
  provider_category text,
  provider_code text,
  last_error text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  last_attempt_at timestamptz,
  sent_at timestamptz
);

ALTER TABLE public.message_delivery_outbox ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.message_delivery_outbox
  ADD COLUMN IF NOT EXISTS idempotency_key text;
REVOKE ALL ON public.message_delivery_outbox FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.message_delivery_outbox TO authenticated;
GRANT ALL ON public.message_delivery_outbox TO service_role;

DROP POLICY IF EXISTS "Users read own message delivery outbox" ON public.message_delivery_outbox;
CREATE POLICY "Users read own message delivery outbox"
ON public.message_delivery_outbox
FOR SELECT
TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.agents agent
    WHERE agent.id = message_delivery_outbox.agent_id
      AND agent.user_id = (SELECT auth.uid())
  )
  OR EXISTS (
    SELECT 1
    FROM public.conversations conversation
    JOIN public.agents agent ON agent.id = conversation.agent_id
    WHERE conversation.id = message_delivery_outbox.conversation_id
      AND agent.user_id = (SELECT auth.uid())
  )
);

CREATE INDEX IF NOT EXISTS idx_message_delivery_outbox_conversation_created
  ON public.message_delivery_outbox (conversation_id, created_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS idx_message_delivery_outbox_idempotency_key
  ON public.message_delivery_outbox (idempotency_key)
  WHERE idempotency_key IS NOT NULL;

ALTER TABLE public.messages
  ADD COLUMN IF NOT EXISTS delivery_outbox_id uuid
  REFERENCES public.message_delivery_outbox(id) ON DELETE SET NULL;
CREATE UNIQUE INDEX IF NOT EXISTS idx_messages_delivery_outbox_id
  ON public.messages (delivery_outbox_id)
  WHERE delivery_outbox_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_message_delivery_outbox_status_updated
  ON public.message_delivery_outbox (status, updated_at)
  WHERE status IN ('pending', 'sending', 'delivery_unknown');

CREATE TABLE IF NOT EXISTS private.operational_audit_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event_type text NOT NULL,
  actor_user_id uuid,
  subject_type text NOT NULL,
  subject_id uuid,
  detail jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE private.operational_audit_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.operational_audit_events FROM PUBLIC, anon, authenticated;
GRANT ALL ON private.operational_audit_events TO service_role;

CREATE OR REPLACE FUNCTION public.reconcile_campaign_state(p_campaign_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  requester_id uuid := (SELECT auth.uid());
  request_role text := coalesce(
    current_setting('request.jwt.claim.role', true),
    (SELECT auth.jwt() ->> 'role'),
    current_user,
    ''
  );
  campaign_row public.blast_campaigns;
  v_pending_count integer := 0;
  v_processing_count integer := 0;
  v_unknown_count integer := 0;
  v_sent_count integer := 0;
  v_error_count integer := 0;
  next_status public.campaign_status;
BEGIN
  SELECT * INTO campaign_row
  FROM public.blast_campaigns
  WHERE id = p_campaign_id
  FOR UPDATE;

  IF campaign_row.id IS NULL THEN
    RAISE EXCEPTION 'campaign not found' USING ERRCODE = 'P0002';
  END IF;

  IF request_role <> 'service_role'
     AND (requester_id IS NULL OR requester_id <> campaign_row.user_id) THEN
    RAISE EXCEPTION 'campaign access denied' USING ERRCODE = '42501';
  END IF;

  UPDATE public.blast_contacts
  SET status = 'pending',
      claim_token = NULL,
      claimed_at = NULL,
      next_attempt_at = greatest(coalesce(next_attempt_at, now()), now())
  WHERE campaign_id = p_campaign_id
    AND status = 'processing'
    AND claimed_at < now() - interval '10 minutes';

  SELECT
    count(*) FILTER (WHERE status = 'pending'),
    count(*) FILTER (WHERE status = 'processing'),
    count(*) FILTER (WHERE status = 'delivery_unknown'),
    count(*) FILTER (WHERE status IN ('sent', 'replied')),
    count(*) FILTER (WHERE status IN ('error', 'cancelled'))
  INTO v_pending_count, v_processing_count, v_unknown_count, v_sent_count, v_error_count
  FROM public.blast_contacts
  WHERE campaign_id = p_campaign_id;

  next_status := CASE
    WHEN v_pending_count + v_processing_count + v_unknown_count > 0 THEN 'running'::public.campaign_status
    ELSE 'completed'::public.campaign_status
  END;

  UPDATE public.blast_campaigns
  SET status = next_status,
      sent_count = v_sent_count,
      error_count = v_error_count,
      completed_at = CASE WHEN next_status = 'completed' THEN coalesce(completed_at, now()) ELSE NULL END,
      error_message = CASE
        WHEN v_unknown_count > 0 THEN 'There are contacts awaiting delivery resolution.'
        ELSE error_message
      END
  WHERE id = p_campaign_id;

  INSERT INTO private.operational_audit_events (
    event_type,
    actor_user_id,
    subject_type,
    subject_id,
    detail
  ) VALUES (
    'campaign_reconciled',
    requester_id,
    'blast_campaign',
    p_campaign_id,
    jsonb_build_object(
      'status', next_status,
      'pending', v_pending_count,
      'processing', v_processing_count,
      'delivery_unknown', v_unknown_count,
      'sent', v_sent_count,
      'error', v_error_count
    )
  );

  RETURN jsonb_build_object(
    'campaign_id', p_campaign_id,
    'status', next_status,
    'pending', v_pending_count,
    'processing', v_processing_count,
    'delivery_unknown', v_unknown_count,
    'sent', v_sent_count,
    'error', v_error_count
  );
END;
$$;

REVOKE ALL ON FUNCTION public.reconcile_campaign_state(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reconcile_campaign_state(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.redact_historical_clinic_credentials_for_service()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  redacted_count integer := 0;
BEGIN
  WITH redacted AS (
    UPDATE public.messages message
    SET content = '[Mensagem removida por conter credencial clínica insegura.]'
    WHERE message.content IS NOT NULL
      AND message.content ~* '(login|usu[aá]rio)[^\n]{0,80}cpf'
      AND message.content ~* '(senha|password)[^\n]{0,80}cpf'
    RETURNING message.id
  )
  SELECT count(*)::integer INTO redacted_count FROM redacted;

  INSERT INTO private.operational_audit_events (
    event_type,
    subject_type,
    detail
  ) VALUES (
    'clinic_credentials_redacted',
    'message',
    jsonb_build_object('redacted_count', redacted_count)
  );

  RETURN redacted_count;
END;
$$;

REVOKE ALL ON FUNCTION public.redact_historical_clinic_credentials_for_service()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.redact_historical_clinic_credentials_for_service()
  TO service_role;

-- The legacy public increment function can mutate usage for arbitrary devices.
-- Retain it for workers but remove browser execution.
REVOKE ALL ON FUNCTION public.increment_device_usage(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.increment_device_usage(uuid) TO service_role;
