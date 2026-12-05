-- Phase 1 of credential migration: expand private storage and copy server-side.
-- Do not drop legacy public columns in this migration. The following release must
-- switch every Edge Function to the service-only RPCs below, validate data counts,
-- and only then run a separate destructive cleanup after the stability window.

BEGIN;

CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA private TO service_role;

CREATE TABLE IF NOT EXISTS private.device_credentials (
  device_id uuid PRIMARY KEY REFERENCES public.devices(id) ON DELETE CASCADE,
  api_url text,
  api_token text,
  admin_token text,
  instance_token text,
  encryption_version text NOT NULL DEFAULT 'legacy-pending',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS private.agent_credentials (
  agent_id uuid PRIMARY KEY REFERENCES public.agents(id) ON DELETE CASCADE,
  llm_api_key text,
  encryption_version text NOT NULL DEFAULT 'legacy-pending',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS private.agent_clinic_credentials (
  agent_id uuid PRIMARY KEY REFERENCES public.agents(id) ON DELETE CASCADE,
  api_token text,
  encryption_version text NOT NULL DEFAULT 'legacy-pending',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE private.device_credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.agent_credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.agent_clinic_credentials ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA private FROM PUBLIC, anon, authenticated;
GRANT ALL ON ALL TABLES IN SCHEMA private TO service_role;

INSERT INTO private.device_credentials (device_id, api_url, api_token, admin_token, instance_token)
SELECT id, api_url, api_token, admin_token, instance_token
FROM public.devices
ON CONFLICT (device_id) DO UPDATE
SET api_url = EXCLUDED.api_url,
    api_token = EXCLUDED.api_token,
    admin_token = EXCLUDED.admin_token,
    instance_token = EXCLUDED.instance_token,
    updated_at = now();

INSERT INTO private.agent_credentials (agent_id, llm_api_key)
SELECT id, llm_api_key
FROM public.agents
WHERE llm_api_key IS NOT NULL
ON CONFLICT (agent_id) DO UPDATE
SET llm_api_key = EXCLUDED.llm_api_key,
    updated_at = now();

INSERT INTO private.agent_clinic_credentials (agent_id, api_token)
SELECT agent_id, api_token
FROM public.agent_clinic_config
WHERE api_token IS NOT NULL
ON CONFLICT (agent_id) DO UPDATE
SET api_token = EXCLUDED.api_token,
    updated_at = now();

-- Only service-role Edge Functions can resolve credential material. Do not grant
-- these functions to authenticated users, even if they own the resource.
CREATE OR REPLACE FUNCTION public.get_device_credentials_for_service(p_device_id uuid)
RETURNS TABLE(api_url text, api_token text, admin_token text, instance_token text)
LANGUAGE sql
SECURITY DEFINER
SET search_path = private, public
AS $$
  SELECT api_url, api_token, admin_token, instance_token
  FROM private.device_credentials
  WHERE device_id = p_device_id;
$$;

CREATE OR REPLACE FUNCTION public.get_agent_credentials_for_service(p_agent_id uuid)
RETURNS TABLE(llm_api_key text)
LANGUAGE sql
SECURITY DEFINER
SET search_path = private, public
AS $$
  SELECT llm_api_key
  FROM private.agent_credentials
  WHERE agent_id = p_agent_id;
$$;

CREATE OR REPLACE FUNCTION public.get_agent_clinic_credentials_for_service(p_agent_id uuid)
RETURNS TABLE(api_token text)
LANGUAGE sql
SECURITY DEFINER
SET search_path = private, public
AS $$
  SELECT api_token
  FROM private.agent_clinic_credentials
  WHERE agent_id = p_agent_id;
$$;

REVOKE ALL ON FUNCTION public.get_device_credentials_for_service(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_agent_credentials_for_service(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_agent_clinic_credentials_for_service(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_device_credentials_for_service(uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.get_agent_credentials_for_service(uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.get_agent_clinic_credentials_for_service(uuid) TO service_role;

-- Dedicated lease table for external VPS schedulers. `acquire_job_lease` is
-- atomic and only callable by service-role jobs, preventing duplicated runs.
CREATE TABLE IF NOT EXISTS private.job_leases (
  job_name text PRIMARY KEY,
  lease_id uuid NOT NULL,
  locked_until timestamptz NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE private.job_leases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.job_leases FROM PUBLIC, anon, authenticated;
GRANT ALL ON private.job_leases TO service_role;

CREATE OR REPLACE FUNCTION public.acquire_job_lease(p_job_name text, p_lease_seconds integer)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = private, public
AS $$
DECLARE
  new_lease_id uuid := gen_random_uuid();
BEGIN
  IF p_lease_seconds < 1 OR p_lease_seconds > 3600 THEN
    RAISE EXCEPTION 'Invalid lease duration';
  END IF;

  INSERT INTO private.job_leases (job_name, lease_id, locked_until)
  VALUES (p_job_name, new_lease_id, now() + make_interval(secs => p_lease_seconds))
  ON CONFLICT (job_name) DO UPDATE
  SET lease_id = EXCLUDED.lease_id,
      locked_until = EXCLUDED.locked_until,
      updated_at = now()
  WHERE private.job_leases.locked_until < now();

  IF FOUND THEN
    RETURN new_lease_id;
  END IF;
  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.acquire_job_lease(text, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.acquire_job_lease(text, integer) TO service_role;

-- `agent-media` must be provisioned declaratively. New uploads are allowed only
-- below a user-owned first path segment; clients cannot list the whole bucket.
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'agent-media',
  'agent-media',
  true,
  10485760,
  ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf', 'audio/mpeg', 'audio/ogg', 'video/mp4']
)
ON CONFLICT (id) DO UPDATE
SET public = EXCLUDED.public,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "Users upload own agent media" ON storage.objects;
DROP POLICY IF EXISTS "Users read own agent media" ON storage.objects;
DROP POLICY IF EXISTS "Users update own agent media" ON storage.objects;
DROP POLICY IF EXISTS "Users delete own agent media" ON storage.objects;

CREATE POLICY "Users upload own agent media"
ON storage.objects FOR INSERT TO authenticated
WITH CHECK (bucket_id = 'agent-media' AND (storage.foldername(name))[1] = auth.uid()::text);

CREATE POLICY "Users read own agent media"
ON storage.objects FOR SELECT TO authenticated
USING (bucket_id = 'agent-media' AND (storage.foldername(name))[1] = auth.uid()::text);

CREATE POLICY "Users update own agent media"
ON storage.objects FOR UPDATE TO authenticated
USING (bucket_id = 'agent-media' AND (storage.foldername(name))[1] = auth.uid()::text)
WITH CHECK (bucket_id = 'agent-media' AND (storage.foldername(name))[1] = auth.uid()::text);

CREATE POLICY "Users delete own agent media"
ON storage.objects FOR DELETE TO authenticated
USING (bucket_id = 'agent-media' AND (storage.foldername(name))[1] = auth.uid()::text);

COMMIT;
