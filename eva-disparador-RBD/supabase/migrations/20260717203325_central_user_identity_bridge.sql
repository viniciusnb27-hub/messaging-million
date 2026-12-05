-- Central identity is authoritative. Local IDs remain Supabase Auth IDs so
-- existing RLS policies based on auth.uid() continue to work during migration.
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS central_user_id uuid;

CREATE UNIQUE INDEX IF NOT EXISTS profiles_central_user_id_key
  ON public.profiles (central_user_id)
  WHERE central_user_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.central_identity_sync_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_id uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  central_user_id uuid NOT NULL,
  role public.app_role NOT NULL,
  active boolean NOT NULL,
  source text NOT NULL CHECK (source IN ('central-bridge')),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS central_identity_sync_audit_profile_created_at_idx
  ON public.central_identity_sync_audit (profile_id, created_at DESC);

CREATE INDEX IF NOT EXISTS central_identity_sync_audit_central_created_at_idx
  ON public.central_identity_sync_audit (central_user_id, created_at DESC);

GRANT ALL ON TABLE public.central_identity_sync_audit TO service_role;
REVOKE ALL ON TABLE public.central_identity_sync_audit FROM anon, authenticated;

ALTER TABLE public.central_identity_sync_audit ENABLE ROW LEVEL SECURITY;
