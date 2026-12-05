ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS central_user_id TEXT,
  ADD COLUMN IF NOT EXISTS central_status TEXT NOT NULL DEFAULT 'active',
  ADD COLUMN IF NOT EXISTS last_synced_at TIMESTAMPTZ;

ALTER TABLE public.profiles
  DROP CONSTRAINT IF EXISTS profiles_role_check;

ALTER TABLE public.profiles
  ADD CONSTRAINT profiles_role_check CHECK (role IN ('seller', 'manager', 'admin', 'root_admin'));

CREATE UNIQUE INDEX IF NOT EXISTS idx_profiles_central_user_id_unique
  ON public.profiles(central_user_id)
  WHERE central_user_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_sellers_profile_unique
  ON public.sellers(profile_id);
