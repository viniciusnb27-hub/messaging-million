-- CRM -> ERP commercial integration. Additive and safe to re-run in a restored environment.
ALTER TABLE public.crm_leads
  ADD COLUMN IF NOT EXISTS erp_sync_status text NOT NULL DEFAULT 'not_sent',
  ADD COLUMN IF NOT EXISTS erp_last_error text;

CREATE TABLE IF NOT EXISTS public.crm_erp_integrations (
  lead_id uuid PRIMARY KEY REFERENCES public.crm_leads(id) ON DELETE CASCADE,
  last_action text CHECK (last_action IN ('opportunity', 'close_sale', 'start_trial', 'convert_trial')),
  status text NOT NULL DEFAULT 'not_sent' CHECK (status IN (
    'not_sent', 'syncing', 'opportunity_created', 'sale_pending_approval',
    'sold_pending_payment', 'trial_active', 'conversion_pending', 'won', 'lost', 'cancelled', 'sync_error'
  )),
  erp_customer_id text,
  erp_opportunity_id text,
  erp_subscription_id text,
  product_code text,
  product_name text,
  quantity integer NOT NULL DEFAULT 1 CHECK (quantity > 0),
  amount numeric(14,2) CHECK (amount IS NULL OR amount >= 0),
  contact_email text,
  document text,
  company_name text,
  last_error text,
  last_synced_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.erp_integration_outbox (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  lead_id uuid NOT NULL REFERENCES public.crm_leads(id) ON DELETE CASCADE,
  action text NOT NULL CHECK (action IN ('opportunity', 'close_sale', 'start_trial', 'convert_trial')),
  idempotency_key text NOT NULL UNIQUE,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'processing', 'delivered', 'failed', 'dead_letter')),
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts BETWEEN 0 AND 10),
  next_attempt_at timestamptz NOT NULL DEFAULT now(),
  last_error text,
  delivered_at timestamptz,
  created_by uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.erp_webhook_events (
  event_id text PRIMARY KEY,
  lead_id uuid REFERENCES public.crm_leads(id) ON DELETE SET NULL,
  event_status text NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now()
);

-- Server-only configuration fallback for environments where platform secrets are
-- managed outside the CLI. Values are never readable by anon/authenticated roles.
CREATE TABLE IF NOT EXISTS public.crm_erp_server_config (
  config_key text PRIMARY KEY,
  config_value text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS erp_integration_outbox_pending_idx
  ON public.erp_integration_outbox (status, next_attempt_at) WHERE status IN ('pending', 'failed');
CREATE INDEX IF NOT EXISTS erp_integration_outbox_lead_idx ON public.erp_integration_outbox (lead_id, created_at DESC);

ALTER TABLE public.crm_erp_integrations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.erp_integration_outbox ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.erp_webhook_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.crm_erp_server_config ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.crm_erp_integrations, public.erp_integration_outbox FROM anon;
REVOKE ALL ON public.erp_webhook_events FROM anon, authenticated;
REVOKE ALL ON public.crm_erp_server_config FROM PUBLIC, anon, authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.crm_erp_integrations, public.erp_integration_outbox FROM authenticated;
GRANT SELECT ON public.crm_erp_integrations, public.erp_integration_outbox TO authenticated;
GRANT ALL ON public.crm_erp_integrations, public.erp_integration_outbox TO service_role;
GRANT ALL ON public.erp_webhook_events TO service_role;
GRANT ALL ON public.crm_erp_server_config TO service_role;

CREATE OR REPLACE FUNCTION public.get_crm_erp_server_config(requested_key text)
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT config_value FROM public.crm_erp_server_config WHERE config_key = requested_key
$$;
REVOKE ALL ON FUNCTION public.get_crm_erp_server_config(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_crm_erp_server_config(text) TO service_role;

DROP POLICY IF EXISTS "CRM members view ERP integration" ON public.crm_erp_integrations;
CREATE POLICY "CRM members view ERP integration" ON public.crm_erp_integrations FOR SELECT TO authenticated
USING (EXISTS (
  SELECT 1 FROM public.crm_leads lead
  WHERE lead.id = lead_id
    AND (private.has_role(auth.uid(), 'admin'::public.app_role) OR lead.assigned_seller_id = auth.uid())
));

DROP POLICY IF EXISTS "CRM members view ERP outbox" ON public.erp_integration_outbox;
CREATE POLICY "CRM members view ERP outbox" ON public.erp_integration_outbox FOR SELECT TO authenticated
USING (EXISTS (
  SELECT 1 FROM public.crm_leads lead
  WHERE lead.id = lead_id
    AND (private.has_role(auth.uid(), 'admin'::public.app_role) OR lead.assigned_seller_id = auth.uid())
));

DROP TRIGGER IF EXISTS update_crm_erp_integrations_updated_at ON public.crm_erp_integrations;
CREATE TRIGGER update_crm_erp_integrations_updated_at BEFORE UPDATE ON public.crm_erp_integrations
FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();
DROP TRIGGER IF EXISTS update_erp_integration_outbox_updated_at ON public.erp_integration_outbox;
CREATE TRIGGER update_erp_integration_outbox_updated_at BEFORE UPDATE ON public.erp_integration_outbox
FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

-- Create the isolated pipeline without touching existing leads.
DO $$
DECLARE
  v_owner uuid;
  v_pipeline uuid;
  v_names text[] := ARRAY[
    'Novo qualificado', 'Diagnóstico', 'Proposta', 'Trial ativo',
    'Conversão / fechamento', 'Aguardando ERP', 'Aguardando pagamento',
    'Ativo / ganho', 'Perdido / cancelado'
  ];
  v_colors text[] := ARRAY['blue','blue','amber','mint','amber','amber','amber','mint','red'];
  i integer;
BEGIN
  SELECT owner_id INTO v_owner FROM public.pipelines ORDER BY position, created_at LIMIT 1;
  IF v_owner IS NULL THEN
    SELECT user_id INTO v_owner FROM public.user_roles WHERE role = 'admin'::public.app_role ORDER BY id LIMIT 1;
  END IF;
  IF v_owner IS NULL THEN
    RAISE NOTICE 'Vendas ERP & Clínica pipeline skipped: no administrator exists yet';
    RETURN;
  END IF;

  SELECT id INTO v_pipeline FROM public.pipelines
   WHERE owner_id = v_owner AND name = 'Vendas ERP & Clínica' ORDER BY created_at LIMIT 1;
  IF v_pipeline IS NULL THEN
    INSERT INTO public.pipelines (name, owner_id, position)
    SELECT 'Vendas ERP & Clínica', v_owner, COALESCE(max(position), -1) + 1 FROM public.pipelines
    RETURNING id INTO v_pipeline;
  END IF;

  FOR i IN 1..array_length(v_names, 1) LOOP
    IF NOT EXISTS (SELECT 1 FROM public.pipeline_stages WHERE pipeline_id = v_pipeline AND name = v_names[i]) THEN
      INSERT INTO public.pipeline_stages (pipeline_id, name, position, color)
      VALUES (v_pipeline, v_names[i], i - 1, v_colors[i]);
    END IF;
  END LOOP;

  INSERT INTO public.pipeline_sellers (pipeline_id, seller_id, position)
  SELECT v_pipeline, ur.user_id, row_number() OVER (ORDER BY ur.id) - 1
  FROM public.user_roles ur WHERE ur.role = 'seller'::public.app_role
  ON CONFLICT (pipeline_id, seller_id) DO NOTHING;
END $$;
