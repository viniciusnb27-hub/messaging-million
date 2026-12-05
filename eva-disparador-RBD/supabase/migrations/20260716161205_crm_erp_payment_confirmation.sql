-- Additive evidence column for signed ERP payment confirmation.
ALTER TABLE public.crm_erp_integrations ADD COLUMN IF NOT EXISTS payment_confirmed_at timestamptz;
