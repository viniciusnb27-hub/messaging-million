-- Additive commercial-authority contract for the existing crm_leads authority.
-- No checkout, payment, dispatch, provider, or new CRM/orchestrator authority is created here.
begin;

alter table public.crm_leads
  add column if not exists operational_owner text,
  add column if not exists sale_actor text,
  add column if not exists commercial_attribution text;

alter table public.crm_leads
  drop constraint if exists crm_leads_operational_owner_check,
  add constraint crm_leads_operational_owner_check
    check (operational_owner is null or operational_owner in ('EVA', 'USER', 'TEAM', 'UNASSIGNED')),
  drop constraint if exists crm_leads_sale_actor_check,
  add constraint crm_leads_sale_actor_check
    check (sale_actor is null or sale_actor in ('EVA', 'USER', 'HYBRID', 'UNKNOWN')),
  drop constraint if exists crm_leads_commercial_attribution_check,
  add constraint crm_leads_commercial_attribution_check
    check (commercial_attribution is null or commercial_attribution in (
      'EVA_DIRECT', 'EVA_ASSISTED', 'HUMAN_DIRECT', 'PARTNER', 'FRANCHISE', 'UNKNOWN'
    ));

-- Legacy rows intentionally remain NULL/UNKNOWN-compatible: historical data is
-- never fabricated from assigned_seller_id, because operational ownership and
-- commission attribution are distinct facts.
insert into public.eva_command_catalog(
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect
) values (
  'crm.lead.commercial-authority.set', 'CRM', 'LEAD_COMMERCIAL_AUTHORITY',
  'UPSERT_RECORD', 'sales.pipeline.manage', 'HIGH', false, false
) on conflict(command_type) do update set
  domain = excluded.domain,
  record_type = excluded.record_type,
  mutation_mode = excluded.mutation_mode,
  required_capability = excluded.required_capability,
  risk_class = excluded.risk_class,
  requires_human_approval = excluded.requires_human_approval,
  external_effect = false,
  active = true;

create or replace function public.eva_crm_set_commercial_authority(
  p_empresa_id uuid,
  p_lead_id uuid,
  p_operational_owner text,
  p_sale_actor text,
  p_commercial_attribution text,
  p_idempotency_key text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_lead public.crm_leads;
  v_command jsonb;
  v_key text;
begin
  if v_actor is null
    or not private.eva_is_member(p_empresa_id, v_actor)
    or not private.eva_has_capability(p_empresa_id, 'sales.pipeline.manage', v_actor) then
    raise exception 'Sales pipeline management capability required' using errcode = '42501';
  end if;
  if p_operational_owner not in ('EVA', 'USER', 'TEAM', 'UNASSIGNED')
    or p_sale_actor not in ('EVA', 'USER', 'HYBRID', 'UNKNOWN')
    or p_commercial_attribution not in ('EVA_DIRECT', 'EVA_ASSISTED', 'HUMAN_DIRECT', 'PARTNER', 'FRANCHISE', 'UNKNOWN') then
    raise exception 'Invalid commercial authority values' using errcode = '22023';
  end if;
  if (p_commercial_attribution = 'EVA_DIRECT' and p_sale_actor <> 'EVA')
    or (p_commercial_attribution = 'HUMAN_DIRECT' and p_sale_actor <> 'USER')
    or (p_commercial_attribution = 'EVA_ASSISTED' and p_sale_actor <> 'HYBRID') then
    raise exception 'Commercial attribution and sale actor conflict' using errcode = '22023';
  end if;

  select * into v_lead
  from public.crm_leads lead
  where lead.id = p_lead_id and lead.empresa_id = p_empresa_id
  for update;
  if not found then raise exception 'CRM lead not found in the company' using errcode = '22023'; end if;

  v_key := coalesce(nullif(trim(p_idempotency_key), ''),
    'commercial-authority:' || p_lead_id::text || ':' || p_operational_owner || ':' || p_sale_actor || ':' || p_commercial_attribution);
  v_command := public.eva_command_submit(
    p_empresa_id, 'crm.lead.commercial-authority.set', 'crm.lead', p_lead_id, null,
    jsonb_build_object(
      'id', p_lead_id, 'title', 'Governed commercial authority update',
      'status', 'APPLIED', 'ownerUserId', case when p_operational_owner = 'USER' then v_lead.assigned_seller_id else null end,
      'customerId', p_lead_id,
      'metadata', jsonb_build_object(
        'operationalOwner', p_operational_owner, 'saleActor', p_sale_actor,
        'commercialAttribution', p_commercial_attribution, 'externalEffects', false
      )
    ), 'BUSINESS_RULE', v_key, false
  );

  update public.crm_leads
  set operational_owner = p_operational_owner,
      sale_actor = p_sale_actor,
      commercial_attribution = p_commercial_attribution,
      updated_at = now()
  where id = v_lead.id and empresa_id = p_empresa_id;

  insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (
    p_empresa_id, p_lead_id, v_actor, 'eva_command_bus', 'commercial_authority_set',
    jsonb_build_object('operationalOwner', p_operational_owner, 'saleActor', p_sale_actor,
      'commercialAttribution', p_commercial_attribution, 'externalEffects', false)
  );

  return jsonb_build_object(
    'command', v_command->'command', 'leadId', p_lead_id,
    'operationalOwner', p_operational_owner, 'saleActor', p_sale_actor,
    'commercialAttribution', p_commercial_attribution, 'externalEffects', false
  );
end;
$$;

revoke all on function public.eva_crm_set_commercial_authority(uuid, uuid, text, text, text, text)
  from public, anon;
grant execute on function public.eva_crm_set_commercial_authority(uuid, uuid, text, text, text, text)
  to authenticated;

comment on function public.eva_crm_set_commercial_authority(uuid, uuid, text, text, text, text) is
  'Governed CRM command that keeps operational owner, sale actor, and commercial attribution distinct; never dispatches an external effect.';

commit;
