-- 1) agent_clinic_config (1:1 with agents)
CREATE TABLE public.agent_clinic_config (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  agent_id uuid NOT NULL UNIQUE REFERENCES public.agents(id) ON DELETE CASCADE,
  enabled boolean NOT NULL DEFAULT false,
  base_url text,
  api_token text,
  registration_link text,
  required_fields jsonb NOT NULL DEFAULT '["name","cpf"]'::jsonb,
  free_consult_label text DEFAULT 'consulta grátis',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.agent_clinic_config TO authenticated;
GRANT ALL ON public.agent_clinic_config TO service_role;
ALTER TABLE public.agent_clinic_config ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can manage own agent clinic configs"
ON public.agent_clinic_config
FOR ALL TO authenticated
USING (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = agent_clinic_config.agent_id AND agents.user_id = auth.uid()))
WITH CHECK (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = agent_clinic_config.agent_id AND agents.user_id = auth.uid()));

CREATE TRIGGER update_agent_clinic_config_updated_at
BEFORE UPDATE ON public.agent_clinic_config
FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

-- 2) conversations: lead_data + clinic_account_created
ALTER TABLE public.conversations
  ADD COLUMN IF NOT EXISTS lead_data jsonb NOT NULL DEFAULT '{}'::jsonb,
  ADD COLUMN IF NOT EXISTS clinic_account_created boolean NOT NULL DEFAULT false;