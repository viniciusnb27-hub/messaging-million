-- A C-Level-only, auditable control for the globally modeled MobiMedical
-- billing gate. It does not issue a charge or contact a provider.
begin;

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values (
  'product.mobimedical.billing.set','FINANCE','PRODUCT','CUSTOM','finance.management.manage','CRITICAL',true,false
) on conflict (command_type) do nothing;

create or replace function public.eva_mobimedical_billing_set(
  p_empresa_id uuid,
  p_actor_user_id uuid,
  p_enabled boolean,
  p_acknowledge_live_sales boolean,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare
  v_actor uuid:=private.eva_resolve_profile_user_id(p_actor_user_id);
  v_product public.eva_products;
  v_settings public.eva_finance_settings;
  v_existing public.eva_commands;
  v_command_id uuid:=gen_random_uuid();
  v_eligible_companies integer:=0;
  v_payload jsonb;
begin
  if auth.role() is distinct from 'service_role'
    or v_actor is null
    or not coalesce(private.eva_is_c_level_owner(v_actor),false)
    or not coalesce(private.eva_has_capability(p_empresa_id,'finance.management.manage',v_actor),false) then
    raise exception 'mobimedical_billing_clevel_required' using errcode='42501';
  end if;
  if nullif(btrim(p_idempotency_key),'') is null or length(btrim(p_idempotency_key))>255
    or nullif(btrim(p_reason),'') is null or length(btrim(p_reason))>1000
    or (p_enabled and p_acknowledge_live_sales is not true) then
    raise exception 'mobimedical_billing_explicit_approval_required' using errcode='22023';
  end if;

  v_payload:=jsonb_build_object('enabled',p_enabled,'acknowledgeLiveSales',p_acknowledge_live_sales,'reason',btrim(p_reason));
  perform pg_advisory_xact_lock(hashtextextended('finance.mobimedical.billing',0));

  select * into v_existing from public.eva_commands
   where empresa_id=p_empresa_id and command_type='product.mobimedical.billing.set'
     and idempotency_key=btrim(p_idempotency_key) for update;
  if found then
    if v_existing.payload is distinct from v_payload or v_existing.actor_user_id is distinct from v_actor then
      raise exception 'mobimedical_billing_idempotency_conflict' using errcode='23505';
    end if;
    return coalesce(v_existing.result,jsonb_build_object('enabled',p_enabled,'replayed',true));
  end if;

  select * into v_product from public.eva_products where code='MOBIMEDICAL' for update;
  if not found or v_product.status<>'active' or not v_product.sales_enabled then
    raise exception 'mobimedical_billing_product_not_sellable' using errcode='22023';
  end if;

  if p_enabled then
    select * into v_settings from public.eva_finance_settings where empresa_id=p_empresa_id for share;
    if not found or v_settings.gateway_provider is distinct from 'asaas' or v_settings.gateway_mode is distinct from 'live' then
      raise exception 'mobimedical_billing_live_gateway_required' using errcode='22023';
    end if;
    -- Keep the commercial gate equal to the offer snapshot used by sale
    -- preparation: a stale approval alone never makes a company eligible.
    -- These shared row locks hold the observed configuration and offer
    -- snapshots until the global product gate is committed.
    perform 1 from public.eva_finance_settings for share;
    perform 1 from public.eva_finance_offers where sale_product_id=v_product.id for share;
    select count(distinct o.empresa_id) into v_eligible_companies
      from public.eva_finance_offers o
      join public.eva_finance_settings s on s.empresa_id=o.empresa_id
      join public.eva_commands cmd on cmd.id=(o.sale_approval->>'commandId')::uuid
        and cmd.empresa_id=o.empresa_id and cmd.product_id=o.sale_product_id and cmd.aggregate_id=o.id
        and cmd.command_type='finance.offer.sale-binding.approve' and cmd.status='EXECUTED'
      join public.crm_empresas empresa on empresa.id=o.empresa_id and empresa.active
      where o.sale_product_id=v_product.id and o.active and o.amount_cents>0 and o.sale_approval is not null
        and o.sale_approval->>'offerHash'=private.eva_finance_offer_sale_hash(o)
        and (o.sale_approval->>'validFrom')::timestamptz<=now()
        and (o.sale_approval->>'validUntil')::timestamptz>now()
        and s.gateway_provider='asaas' and s.gateway_mode='live'
        and exists(select 1 from public.eva_event_ledger e where e.causation_id=cmd.id
          and e.event_type='finance.offer.sale-binding.approved' and e.payload=o.sale_approval)
        and exists(select 1 from public.eva_finance_tenant_legal_identities l where l.empresa_id=o.empresa_id
          and l.verified_at is not null and l.verified_by is not null
          and o.sale_approval->>'legalIdentityHash'=encode(extensions.digest(to_jsonb(l)::text,'sha256'),'hex'));
    if v_eligible_companies<>1 or not exists (
      select 1 from public.eva_finance_offers o
       join public.eva_finance_settings s on s.empresa_id=o.empresa_id
       join public.eva_commands cmd on cmd.id=(o.sale_approval->>'commandId')::uuid
         and cmd.empresa_id=o.empresa_id and cmd.product_id=o.sale_product_id and cmd.aggregate_id=o.id
         and cmd.command_type='finance.offer.sale-binding.approve' and cmd.status='EXECUTED'
       join public.crm_empresas empresa on empresa.id=o.empresa_id and empresa.active
       where o.empresa_id=p_empresa_id and o.sale_product_id=v_product.id and o.active and o.amount_cents>0
         and o.sale_approval is not null and o.sale_approval->>'offerHash'=private.eva_finance_offer_sale_hash(o)
         and (o.sale_approval->>'validFrom')::timestamptz<=now()
         and (o.sale_approval->>'validUntil')::timestamptz>now()
         and s.gateway_provider='asaas' and s.gateway_mode='live'
         and exists(select 1 from public.eva_event_ledger e where e.causation_id=cmd.id
           and e.event_type='finance.offer.sale-binding.approved' and e.payload=o.sale_approval)
         and exists(select 1 from public.eva_finance_tenant_legal_identities l where l.empresa_id=o.empresa_id
           and l.verified_at is not null and l.verified_by is not null
           and o.sale_approval->>'legalIdentityHash'=encode(extensions.digest(to_jsonb(l)::text,'sha256'),'hex'))
    ) then
      raise exception 'mobimedical_billing_scope_ambiguous' using errcode='22023';
    end if;
  end if;

  update public.eva_products set billing_enabled=p_enabled,updated_at=now() where id=v_product.id;
  insert into public.eva_commands(
    id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
    required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id,approved_by,approved_at
  ) values (
    v_command_id,p_empresa_id,v_product.id,'product.mobimedical.billing.set','product',v_product.id,btrim(p_idempotency_key),
    v_payload,'EXECUTED','finance.management.manage','CRITICAL',false,false,'CLEVEL_DECISION',
    jsonb_build_object('commandId',v_command_id,'productCode','MOBIMEDICAL','billingEnabled',p_enabled,'externalEffects',false),v_actor,v_actor,now()
  );
  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id
  ) values (
    p_empresa_id,v_product.id,'product',v_product.id,'product.mobimedical.billing.changed','CLEVEL_DECISION',
    jsonb_build_object('billingEnabled',p_enabled,'externalEffects',false),v_command_id,v_actor
  );
  return jsonb_build_object('commandId',v_command_id,'enabled',p_enabled,'externalEffects',false,'replayed',false);
end; $$;

revoke all on function public.eva_mobimedical_billing_set(uuid,uuid,boolean,boolean,text,text) from public,anon,authenticated;
grant execute on function public.eva_mobimedical_billing_set(uuid,uuid,boolean,boolean,text,text) to service_role;
commit;
