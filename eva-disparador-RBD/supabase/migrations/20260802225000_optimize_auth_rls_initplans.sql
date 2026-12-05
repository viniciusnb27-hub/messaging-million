begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Cache the authenticated subject once per statement in hot tenant policies.
-- This preserves authorization semantics while avoiding a per-row auth.uid() call.

DROP POLICY IF EXISTS "Users manage agents in own company" ON public.agents;
CREATE POLICY "Users manage agents in own company"
ON public.agents
FOR ALL
TO authenticated
USING (
  (SELECT auth.uid()) = user_id
  AND private.crm_agent_company_access(empresa_id, (SELECT auth.uid()))
)
WITH CHECK (
  (SELECT auth.uid()) = user_id
  AND private.crm_agent_company_access(empresa_id, (SELECT auth.uid()))
);

DROP POLICY IF EXISTS "CRM members view ERP integration" ON public.crm_erp_integrations;
CREATE POLICY "CRM members view ERP integration"
ON public.crm_erp_integrations
FOR SELECT
TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.crm_leads lead
    WHERE lead.id = crm_erp_integrations.lead_id
      AND (
        private.has_role((SELECT auth.uid()), 'admin'::public.app_role)
        OR lead.assigned_seller_id = (SELECT auth.uid())
      )
  )
);

DROP POLICY IF EXISTS "CRM members view ERP outbox" ON public.erp_integration_outbox;
CREATE POLICY "CRM members view ERP outbox"
ON public.erp_integration_outbox
FOR SELECT
TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.crm_leads lead
    WHERE lead.id = erp_integration_outbox.lead_id
      AND (
        private.has_role((SELECT auth.uid()), 'admin'::public.app_role)
        OR lead.assigned_seller_id = (SELECT auth.uid())
      )
  )
);

DROP POLICY IF EXISTS crm_sellers_view_claimable_queued_leads ON public.crm_leads;
CREATE POLICY crm_sellers_view_claimable_queued_leads
ON public.crm_leads
FOR SELECT
TO authenticated
USING (
  assigned_seller_id IS NULL
  AND lead_queue_id IS NOT NULL
  AND EXISTS (
    SELECT 1
    FROM public.crm_lead_intake_queue_members member
    WHERE member.queue_id = crm_leads.lead_queue_id
      AND member.seller_user_id = (SELECT auth.uid())
      AND member.active
  )
);

DROP POLICY IF EXISTS eva_product_catalog_admin_manage ON public.eva_product_catalog;
CREATE POLICY eva_product_catalog_admin_manage
ON public.eva_product_catalog
FOR ALL
TO authenticated
USING (private.has_role((SELECT auth.uid()), 'admin'::public.app_role))
WITH CHECK (private.has_role((SELECT auth.uid()), 'admin'::public.app_role));

DROP POLICY IF EXISTS eva_product_catalog_read ON public.eva_product_catalog;
CREATE POLICY eva_product_catalog_read
ON public.eva_product_catalog
FOR SELECT
TO authenticated
USING (
  active
  OR private.has_role((SELECT auth.uid()), 'admin'::public.app_role)
);

commit;
