ALTER TABLE public.agent_clinic_config
  ADD COLUMN IF NOT EXISTS free_trial_enabled boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS free_trial_tag_name text NOT NULL DEFAULT 'Usuário teste 7 dias',
  ADD COLUMN IF NOT EXISTS free_trial_days integer NOT NULL DEFAULT 7,
  ADD COLUMN IF NOT EXISTS free_trial_set_expiry boolean NOT NULL DEFAULT true;