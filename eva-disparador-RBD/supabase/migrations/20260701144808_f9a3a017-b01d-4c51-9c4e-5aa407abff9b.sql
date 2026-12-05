-- Recria política de clientes usando agent_devices ao invés de agents.device_id
DROP POLICY IF EXISTS "Clients can view agents of granted devices" ON public.agents;
CREATE POLICY "Clients can view agents of granted devices"
ON public.agents
FOR SELECT
TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.agent_devices ad
    WHERE ad.agent_id = agents.id
      AND private.user_can_access_device(auth.uid(), ad.device_id)
  )
);

-- Remove estruturas legadas
DROP FUNCTION IF EXISTS public.advance_blast_device_index(uuid, integer);
DROP TABLE IF EXISTS public.blast_campaign_devices;

ALTER TABLE public.blast_campaigns
  DROP COLUMN IF EXISTS provider,
  DROP COLUMN IF EXISTS rr_device_index;

ALTER TABLE public.agents DROP COLUMN IF EXISTS device_id;