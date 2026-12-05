
-- 1) Vínculo agente ↔ device
CREATE TABLE public.agent_devices (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  agent_id     uuid NOT NULL REFERENCES public.agents(id)  ON DELETE CASCADE,
  device_id    uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
  weight       numeric NOT NULL DEFAULT 1.0,
  daily_limit  int     NOT NULL DEFAULT 200,
  created_at   timestamptz NOT NULL DEFAULT now(),
  UNIQUE (agent_id, device_id)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.agent_devices TO authenticated;
GRANT ALL ON public.agent_devices TO service_role;
ALTER TABLE public.agent_devices ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users manage own agent_devices" ON public.agent_devices FOR ALL
  USING (EXISTS (SELECT 1 FROM public.agents a WHERE a.id = agent_devices.agent_id AND a.user_id = auth.uid()))
  WITH CHECK (EXISTS (SELECT 1 FROM public.agents a WHERE a.id = agent_devices.agent_id AND a.user_id = auth.uid()));
CREATE INDEX idx_agent_devices_agent          ON public.agent_devices(agent_id);
CREATE INDEX idx_agent_devices_device         ON public.agent_devices(device_id);
CREATE INDEX idx_agent_devices_device_created ON public.agent_devices(device_id, created_at);

-- 2) Backfill do vínculo legado
INSERT INTO public.agent_devices (agent_id, device_id)
SELECT id, device_id FROM public.agents WHERE device_id IS NOT NULL
ON CONFLICT (agent_id, device_id) DO NOTHING;

-- 3) Uso diário por device
CREATE TABLE public.device_daily_usage (
  device_id  uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
  day        date NOT NULL DEFAULT (now() AT TIME ZONE 'America/Sao_Paulo')::date,
  sent_count int  NOT NULL DEFAULT 0,
  PRIMARY KEY (device_id, day)
);
GRANT SELECT ON public.device_daily_usage TO authenticated;
GRANT ALL ON public.device_daily_usage TO service_role;
ALTER TABLE public.device_daily_usage ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users read own device usage" ON public.device_daily_usage FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.devices d WHERE d.id = device_daily_usage.device_id AND d.user_id = auth.uid()));

CREATE OR REPLACE FUNCTION public.increment_device_usage(p_device_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.device_daily_usage (device_id, day, sent_count)
  VALUES (p_device_id, (now() AT TIME ZONE 'America/Sao_Paulo')::date, 1)
  ON CONFLICT (device_id, day) DO UPDATE
    SET sent_count = public.device_daily_usage.sent_count + 1;
END; $$;
GRANT EXECUTE ON FUNCTION public.increment_device_usage(uuid) TO authenticated, service_role;

-- 4) health_score no device
ALTER TABLE public.devices ADD COLUMN IF NOT EXISTS health_score numeric NOT NULL DEFAULT 1.0;

-- 5) Marcar legado (NÃO dropar)
COMMENT ON COLUMN public.agents.device_id IS 'LEGADO — não usar. Migrou para agent_devices. Remover na fase final.';
