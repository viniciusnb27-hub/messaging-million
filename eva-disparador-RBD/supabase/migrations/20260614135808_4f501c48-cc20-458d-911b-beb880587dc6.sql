ALTER TABLE public.devices
  ADD COLUMN IF NOT EXISTS provider text NOT NULL DEFAULT 'evolution',
  ADD COLUMN IF NOT EXISTS api_url text,
  ADD COLUMN IF NOT EXISTS api_token text,
  ADD COLUMN IF NOT EXISTS admin_token text,
  ADD COLUMN IF NOT EXISTS instance_token text;

UPDATE public.devices
SET provider = 'evolution',
    api_url = COALESCE(api_url, evolution_api_url),
    api_token = COALESCE(api_token, evolution_api_key)
WHERE provider = 'evolution';

ALTER TABLE public.devices
  ALTER COLUMN evolution_api_url DROP NOT NULL,
  ALTER COLUMN evolution_api_key DROP NOT NULL;

ALTER TABLE public.devices
  DROP CONSTRAINT IF EXISTS devices_provider_check;

ALTER TABLE public.devices
  ADD CONSTRAINT devices_provider_check CHECK (provider IN ('evolution', 'uazapi'));

CREATE INDEX IF NOT EXISTS idx_devices_uazapi_instance_token
  ON public.devices (instance_token)
  WHERE provider = 'uazapi' AND instance_token IS NOT NULL;