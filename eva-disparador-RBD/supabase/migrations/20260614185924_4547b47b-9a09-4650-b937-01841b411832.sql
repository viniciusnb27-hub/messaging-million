ALTER TABLE public.blast_campaigns
  ADD COLUMN IF NOT EXISTS device_id uuid NULL REFERENCES public.devices(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS rr_device_index integer NOT NULL DEFAULT -1,
  ADD COLUMN IF NOT EXISTS provider text NULL;

ALTER TABLE public.blast_contacts
  ADD COLUMN IF NOT EXISTS sent_device_id uuid NULL REFERENCES public.devices(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS blast_contacts_campaign_sent_device_idx
  ON public.blast_contacts (campaign_id, sent_device_id);

CREATE TABLE public.blast_campaign_devices (
  campaign_id uuid NOT NULL REFERENCES public.blast_campaigns(id) ON DELETE CASCADE,
  device_id uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
  position integer NOT NULL DEFAULT 0,
  PRIMARY KEY (campaign_id, device_id)
);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.blast_campaign_devices TO authenticated;
GRANT ALL ON public.blast_campaign_devices TO service_role;
ALTER TABLE public.blast_campaign_devices ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users select own campaign devices"
ON public.blast_campaign_devices
FOR SELECT TO authenticated
USING (EXISTS (SELECT 1 FROM public.blast_campaigns c WHERE c.id = campaign_id AND c.user_id = auth.uid()));

CREATE POLICY "Users insert own campaign devices"
ON public.blast_campaign_devices
FOR INSERT TO authenticated
WITH CHECK (
  EXISTS (
    SELECT 1 FROM public.blast_campaigns c, public.devices d
    WHERE c.id = campaign_id AND d.id = device_id
      AND c.user_id = auth.uid() AND d.user_id = auth.uid()
  )
);

CREATE POLICY "Users update own campaign devices"
ON public.blast_campaign_devices
FOR UPDATE TO authenticated
USING (EXISTS (SELECT 1 FROM public.blast_campaigns c WHERE c.id = campaign_id AND c.user_id = auth.uid()))
WITH CHECK (
  EXISTS (
    SELECT 1 FROM public.blast_campaigns c, public.devices d
    WHERE c.id = campaign_id AND d.id = device_id
      AND c.user_id = auth.uid() AND d.user_id = auth.uid()
  )
);

CREATE POLICY "Users delete own campaign devices"
ON public.blast_campaign_devices
FOR DELETE TO authenticated
USING (EXISTS (SELECT 1 FROM public.blast_campaigns c WHERE c.id = campaign_id AND c.user_id = auth.uid()));

CREATE OR REPLACE FUNCTION public.advance_blast_device_index(_campaign_id uuid, _device_count integer)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE _next_index integer;
BEGIN
  IF _device_count <= 0 THEN RAISE EXCEPTION 'Device count must be positive'; END IF;
  UPDATE public.blast_campaigns
  SET rr_device_index = (rr_device_index + 1) % _device_count
  WHERE id = _campaign_id
  RETURNING rr_device_index INTO _next_index;
  IF _next_index IS NULL THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  RETURN _next_index;
END;
$$;

REVOKE ALL ON FUNCTION public.advance_blast_device_index(uuid, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.advance_blast_device_index(uuid, integer) TO service_role;

INSERT INTO public.blast_campaign_devices (campaign_id, device_id, position)
SELECT c.id, COALESCE(c.device_id, a.device_id), 0
FROM public.blast_campaigns c
JOIN public.agents a ON a.id = c.agent_id
WHERE COALESCE(c.device_id, a.device_id) IS NOT NULL
ON CONFLICT (campaign_id, device_id) DO NOTHING;

UPDATE public.blast_campaigns c
SET device_id = COALESCE(c.device_id, a.device_id),
    provider = COALESCE(c.provider, (SELECT d.provider FROM public.devices d WHERE d.id = COALESCE(c.device_id, a.device_id)))
FROM public.agents a
WHERE a.id = c.agent_id
  AND (c.device_id IS NULL OR c.provider IS NULL);