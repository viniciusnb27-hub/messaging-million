-- Keep commercial checkout evidence in the CRM without granting browser writes.
-- The ERP response and its signed webhook are the only writers of these fields.
ALTER TABLE public.crm_erp_integrations
  ADD COLUMN IF NOT EXISTS checkout_url text,
  ADD COLUMN IF NOT EXISTS payment_id text,
  ADD COLUMN IF NOT EXISTS payment_status text,
  ADD COLUMN IF NOT EXISTS payment_created_at timestamptz;

CREATE INDEX IF NOT EXISTS crm_erp_integrations_payment_id_idx
  ON public.crm_erp_integrations (payment_id)
  WHERE payment_id IS NOT NULL;
