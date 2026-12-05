ALTER TABLE public.agent_clinic_config
ADD COLUMN IF NOT EXISTS keep_open_after_account boolean NOT NULL DEFAULT false;