-- Phase 2 of credential migration: browser writes use an ownership-checked
-- Edge Function, and public simulator links are never database-readable by anon.
-- Apply only after 20260712150000_credential_private_schema_and_job_leases.sql.

BEGIN;

CREATE OR REPLACE FUNCTION public.upsert_agent_credentials_for_service(
  p_agent_id uuid,
  p_llm_api_key text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = private, public
AS $$
BEGIN
  IF p_llm_api_key IS NULL OR length(trim(p_llm_api_key)) < 8 THEN
    RAISE EXCEPTION 'Invalid LLM API key';
  END IF;

  INSERT INTO private.agent_credentials (
    agent_id,
    llm_api_key,
    encryption_version,
    updated_at
  )
  VALUES (
    p_agent_id,
    trim(p_llm_api_key),
    'server-managed-v1',
    now()
  )
  ON CONFLICT (agent_id) DO UPDATE
  SET llm_api_key = EXCLUDED.llm_api_key,
      encryption_version = EXCLUDED.encryption_version,
      updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION public.upsert_agent_credentials_for_service(uuid, text)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.upsert_agent_credentials_for_service(uuid, text)
TO service_role;

CREATE TABLE IF NOT EXISTS private.chip_warmup_credentials (
  warmup_id uuid PRIMARY KEY REFERENCES public.chip_warmups(id) ON DELETE CASCADE,
  token text NOT NULL,
  encryption_version text NOT NULL DEFAULT 'legacy-pending',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE private.chip_warmup_credentials ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.chip_warmup_credentials FROM PUBLIC, anon, authenticated;
GRANT ALL ON private.chip_warmup_credentials TO service_role;

INSERT INTO private.chip_warmup_credentials (warmup_id, token)
SELECT id, token
FROM public.chip_warmups
WHERE token IS NOT NULL
ON CONFLICT (warmup_id) DO UPDATE
SET token = EXCLUDED.token,
    updated_at = now();

CREATE OR REPLACE FUNCTION public.get_chip_warmup_credentials_for_service(p_warmup_id uuid)
RETURNS TABLE(token text)
LANGUAGE sql
SECURITY DEFINER
SET search_path = private, public
AS $$
  SELECT token
  FROM private.chip_warmup_credentials
  WHERE warmup_id = p_warmup_id;
$$;

CREATE OR REPLACE FUNCTION public.upsert_chip_warmup_credentials_for_service(
  p_warmup_id uuid,
  p_token text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = private, public
AS $$
BEGIN
  IF p_token IS NULL OR length(trim(p_token)) = 0 THEN
    RAISE EXCEPTION 'Invalid chip warmup token';
  END IF;

  INSERT INTO private.chip_warmup_credentials (
    warmup_id,
    token,
    encryption_version,
    updated_at
  )
  VALUES (p_warmup_id, trim(p_token), 'server-managed-v1', now())
  ON CONFLICT (warmup_id) DO UPDATE
  SET token = EXCLUDED.token,
      encryption_version = EXCLUDED.encryption_version,
      updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION public.get_chip_warmup_credentials_for_service(uuid)
FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.upsert_chip_warmup_credentials_for_service(uuid, text)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_chip_warmup_credentials_for_service(uuid)
TO service_role;
GRANT EXECUTE ON FUNCTION public.upsert_chip_warmup_credentials_for_service(uuid, text)
TO service_role;

-- A UUID share is an access capability. It must not be enumerable through the
-- browser's public Supabase credentials, even while it is still valid.
DROP POLICY IF EXISTS "Anyone can read valid shares" ON public.simulator_shares;
REVOKE SELECT ON public.simulator_shares FROM anon;

CREATE TABLE IF NOT EXISTS private.public_simulator_rate_limits (
  rate_key text PRIMARY KEY,
  window_started_at timestamptz NOT NULL DEFAULT now(),
  request_count integer NOT NULL DEFAULT 0 CHECK (request_count >= 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE private.public_simulator_rate_limits ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.public_simulator_rate_limits FROM PUBLIC, anon, authenticated;
GRANT ALL ON private.public_simulator_rate_limits TO service_role;

CREATE OR REPLACE FUNCTION public.consume_public_simulator_rate_limit(
  p_rate_key text,
  p_limit integer,
  p_window_seconds integer
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = private, public
AS $$
DECLARE
  allowed boolean;
BEGIN
  IF p_rate_key IS NULL OR length(p_rate_key) = 0 OR length(p_rate_key) > 512 THEN
    RAISE EXCEPTION 'Invalid rate key';
  END IF;
  IF p_limit < 1 OR p_limit > 100 OR p_window_seconds < 1 OR p_window_seconds > 3600 THEN
    RAISE EXCEPTION 'Invalid rate limit configuration';
  END IF;

  INSERT INTO private.public_simulator_rate_limits AS limits (
    rate_key,
    window_started_at,
    request_count,
    updated_at
  )
  VALUES (p_rate_key, now(), 1, now())
  ON CONFLICT (rate_key) DO UPDATE
  SET window_started_at = CASE
        WHEN limits.window_started_at <= now() - make_interval(secs => p_window_seconds)
        THEN now()
        ELSE limits.window_started_at
      END,
      request_count = CASE
        WHEN limits.window_started_at <= now() - make_interval(secs => p_window_seconds)
        THEN 1
        ELSE limits.request_count + 1
      END,
      updated_at = now()
  RETURNING request_count <= p_limit INTO allowed;

  RETURN allowed;
END;
$$;

REVOKE ALL ON FUNCTION public.consume_public_simulator_rate_limit(text, integer, integer)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_public_simulator_rate_limit(text, integer, integer)
TO service_role;

-- RLS chooses rows, while column privileges prevent a crafted browser request
-- from reintroducing secrets into legacy public columns.
REVOKE INSERT, UPDATE ON public.devices FROM authenticated;
REVOKE INSERT, UPDATE ON public.chip_warmups FROM authenticated;

REVOKE INSERT, UPDATE ON public.agents FROM authenticated;
GRANT INSERT (
  user_id,
  name,
  type,
  status,
  transfer_number,
  transfer_trigger,
  llm_provider,
  llm_model,
  prompt_compiled,
  custom_prompt_enabled,
  followup_start_message,
  followup_max,
  followup_interval_minutes,
  restrictions,
  crm_enabled,
  crm_pipeline_id,
  crm_default_stage_id,
  crm_assignment
) ON public.agents TO authenticated;
GRANT UPDATE (
  name,
  type,
  status,
  transfer_number,
  transfer_trigger,
  llm_provider,
  llm_model,
  prompt_compiled,
  custom_prompt_enabled,
  followup_start_message,
  followup_max,
  followup_interval_minutes,
  restrictions,
  crm_enabled,
  crm_pipeline_id,
  crm_default_stage_id,
  crm_assignment
) ON public.agents TO authenticated;

REVOKE INSERT, UPDATE ON public.agent_clinic_config FROM authenticated;
GRANT INSERT (
  agent_id,
  enabled,
  base_url,
  registration_link,
  required_fields,
  free_consult_label,
  portal_url,
  scheduling_enabled,
  pronto_atendimento_enabled,
  magic_link_enabled,
  payment_flow,
  sla_minutes,
  pricing_rules,
  path1_specialty_ids,
  path2_specialty_ids,
  free_trial_enabled,
  free_trial_tag_name,
  free_trial_days,
  free_trial_set_expiry,
  keep_open_after_account
) ON public.agent_clinic_config TO authenticated;
GRANT UPDATE (
  enabled,
  base_url,
  registration_link,
  required_fields,
  free_consult_label,
  portal_url,
  scheduling_enabled,
  pronto_atendimento_enabled,
  magic_link_enabled,
  payment_flow,
  sla_minutes,
  pricing_rules,
  path1_specialty_ids,
  path2_specialty_ids,
  free_trial_enabled,
  free_trial_tag_name,
  free_trial_days,
  free_trial_set_expiry,
  keep_open_after_account
) ON public.agent_clinic_config TO authenticated;

COMMIT;
