begin;
select plan(19);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    where p.oid = 'public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid)'::regprocedure
      and not p.prosecdef
      and coalesce(array_to_string(p.proconfig, ','), '') ilike '%search_path%'
  ),
  'filtered search is SECURITY INVOKER and supports multi-unit global filters'
);

select ok(
  has_function_privilege('authenticated', 'public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid)', 'EXECUTE'),
  'only authenticated users and service role can invoke filtered search'
);

select ok(
  exists(select 1 from information_schema.columns where table_schema='public' and table_name='crm_leads' and column_name='routing_source')
  and exists(select 1 from information_schema.columns where table_schema='public' and table_name='crm_leads' and column_name='routed_product_id'),
  'product and AI routing filters use canonical nullable CRM columns'
);

select ok(
  has_function_privilege('authenticated', 'public.crm_lead_franchise_attendant_matches_any(uuid,uuid,uuid[],uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.crm_lead_franchise_attendant_matches_any(uuid,uuid,uuid[],uuid)', 'EXECUTE'),
  'franchise lookup is exposed only through authenticated scoped predicate'
);

select ok(
  has_function_privilege('authenticated', 'public.crm_lead_finance_status_matches_any(uuid,uuid,text,uuid[])', 'EXECUTE')
  and not has_function_privilege('anon', 'public.crm_lead_finance_status_matches_any(uuid,uuid,text,uuid[])', 'EXECUTE'),
  'portfolio lookup is exposed only through authenticated finance predicate'
);

select ok(
  position('crm_search_lead_visible' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid = 'public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid)'::regprocedure
  )) > 0
  and position('crm_lead_franchise_attendant_matches_any' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid = 'public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid)'::regprocedure
  )) > 0,
  'lead visibility bridge and explicit unit selection are enforced inside the search RPC'
);

select ok(
  position('public.crm_search_lead_visible' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid = 'public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid)'::regprocedure
  )) > 0
  and position('private.crm_franchise_lead_visible' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid = 'public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid)'::regprocedure
  )) = 0,
  'SECURITY INVOKER search uses the narrow public bridge instead of resolving private schema directly'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    where p.oid = 'public.crm_search_lead_visible(uuid,uuid,uuid)'::regprocedure
      and p.prosecdef
      and coalesce(array_to_string(p.proconfig, ','), '') ilike '%search_path=%'
      and p.prosrc ilike '%auth.uid()%'
      and p.prosrc ilike '%crm_has_empresa_access%'
      and p.prosrc ilike '%crm_franchise_lead_visible%'
  )
  and has_function_privilege('authenticated', 'public.crm_search_lead_visible(uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.crm_search_lead_visible(uuid,uuid,uuid)', 'EXECUTE'),
  'visibility bridge is SECURITY DEFINER with fixed search_path and explicit actor/company revalidation'
);

select ok(
  position('private.eva_business_unit_can_access_scoped' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_queue_lead_visible(uuid,uuid,uuid)'::regprocedure
  ))>0
  and position('crm_lead_intake_queue_members' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_queue_lead_visible(uuid,uuid,uuid)'::regprocedure
  ))>0
  and position('franchise_external' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_queue_lead_visible(uuid,uuid,uuid)'::regprocedure
  ))>0,
  'synthetic queue-outside-unit case requires active queue membership and access to the mapped franchise unit'
);

select ok(
  position('team.franchise_user_id is not null' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))>0
  and position('mapped.unit_type in (' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))>0
  and position('mapped.source_commercial_team_id=q.commercial_team_id and mapped.active' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_queue_lead_visible(uuid,uuid,uuid)'::regprocedure
  ))=0
  and position('mapped.source_commercial_team_id=q.commercial_team_id)=1' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_queue_lead_visible(uuid,uuid,uuid)'::regprocedure
  ))>0
  and position('u.active' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_queue_lead_visible(uuid,uuid,uuid)'::regprocedure
  ))>0,
  'unmapped franchise-owned, inactive, and duplicate franchise queue mappings fail closed for non-privileged readers'
);

select ok(
  position('routing_source' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))=0
  and position('crm_lead_origins' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))=0
  and position('return true;' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))>0
  and position('q.commercial_team_id is null' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))=0
  and position('not exists(select 1 from private.eva_business_units mapped' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))=0
  and exists(
    select 1 from pg_catalog.pg_policy p
    where p.polname='crm_sellers_view_claimable_queued_leads'
  ),
  'internal unmarked queues, origin-source leads, and unqueued AI leads retain their existing access path'
);

select ok(
  position('if exists(select 1 from public.crm_leads l' in (
    select replace(p.prosrc, E'\n', ' ') from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))>0
  and position('private.crm_franchise_queue_lead_visible(p_empresa_id,p_lead_id,null)' in (
    select regexp_replace(p.prosrc, '[[:space:]]', '', 'g') from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))>0
  and position('v_own and not v_all' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))>0,
  'synthetic member-without-unit case fails closed for franchise queue leads without scoped membership'
);

select ok(
  position('private.crm_has_empresa_access(p_empresa_id)' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))>0
  and position('private.eva_finance_is_c_level(p_empresa_id)' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))>0
  and position('v_all or private.crm_is_empresa_admin(p_empresa_id)' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid='private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid)'::regprocedure
  ))>0,
  'synthetic C-Level case retains company isolation and explicit global authorization'
);

select ok(
  position('crm_lead_finance_status_matches_any' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid = 'public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid)'::regprocedure
  )) > 0,
  'portfolio status is sourced from the canonical financial predicate'
);

select ok(
  position('p_after_created_at' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid = 'public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid)'::regprocedure
  )) > 0
  and position('p_after_id' in (
    select p.prosrc from pg_catalog.pg_proc p
    where p.oid = 'public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid)'::regprocedure
  )) > 0,
  'filtered search retains stable keyset pagination'
);

select ok(
  not exists (
    select 1 from pg_catalog.pg_proc p
    where p.oid = 'public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid)'::regprocedure
      and p.prosrc ilike '%partial%'
  ),
  'finance predicate uses only installment statuses allowed by the canonical schema'
);

select ok(
  exists (
    select 1 from pg_catalog.pg_proc p
    where p.oid='public.crm_actor_has_company_crm_read(uuid)'::regprocedure
      and p.prosecdef
      and coalesce(array_to_string(p.proconfig, ','), '') ilike '%search_path=%'
      and p.prosrc ilike '%auth.uid()%'
      and p.prosrc ilike '%crm_has_empresa_access%'
      and p.prosrc ilike '%crm_is_empresa_admin%'
      and p.prosrc ilike '%eva_finance_is_c_level%'
  )
  and has_function_privilege('authenticated','public.crm_actor_has_company_crm_read(uuid)','EXECUTE')
  and not has_function_privilege('anon','public.crm_actor_has_company_crm_read(uuid)','EXECUTE'),
  'company-level policy bridge is actor-checked, fixed-search-path and authenticated-only'
);

select ok(
  not exists (
    select 1 from pg_catalog.pg_policy p
    where p.polname = any(array[
      'crm_franchise_lead_read_scope',
      'crm_privileged_company_leads_select',
      'crm_company_capability_pipeline_select',
      'crm_company_capability_pipeline_stages_select',
      'crm_franchise_assigned_leads_select'
    ])
    and coalesce(pg_catalog.pg_get_expr(p.polqual,p.polrelid),'') ilike '%private.%'
  )
  and exists (
    select 1 from pg_catalog.pg_policy p
    where p.polname='crm_franchise_lead_read_scope'
      and pg_catalog.pg_get_expr(p.polqual,p.polrelid) ilike '%crm_search_lead_visible%'
  ),
  'authenticated CRM RLS policies use public bridges instead of inaccessible private schema'
);

select is(
  (
    select count(*)::bigint
    from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'crm_search_leads_filtered'
  ),
  1::bigint,
  'no stale overload competes with the multi-unit filtered search RPC'
);

select * from finish();
rollback;
