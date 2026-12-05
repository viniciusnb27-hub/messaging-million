ALTER TABLE public.agent_clinic_config
ADD COLUMN IF NOT EXISTS scheduling_enabled boolean NOT NULL DEFAULT false,
ADD COLUMN IF NOT EXISTS pronto_atendimento_enabled boolean NOT NULL DEFAULT false,
ADD COLUMN IF NOT EXISTS payment_flow text NOT NULL DEFAULT 'patient_link',
ADD COLUMN IF NOT EXISTS sla_minutes integer NOT NULL DEFAULT 4,
ADD COLUMN IF NOT EXISTS pricing_rules jsonb NOT NULL DEFAULT '[{"label":"Consultas com especialista","promo_price":99,"original_price":149,"specialty_ids":[]},{"label":"Psicologo e Nutricionista","promo_price":49.9,"original_price":99,"specialty_ids":[]}]'::jsonb,
ADD COLUMN IF NOT EXISTS path1_specialty_ids jsonb NOT NULL DEFAULT '[]'::jsonb,
ADD COLUMN IF NOT EXISTS path2_specialty_ids jsonb NOT NULL DEFAULT '[]'::jsonb,
ADD COLUMN IF NOT EXISTS magic_link_enabled boolean NOT NULL DEFAULT false;