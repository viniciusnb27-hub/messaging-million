-- Cortesia 30 dias (20261024270200): two review fixes before the owner turns
-- eva.clinic_courtesy on for the patients imported from LSX.
--
-- 1. A pending own contract is never covered by a courtesy. The grant skipped
--    only PAGANTE and ATRASADO, so a client with a draft contract and its first
--    installment issued got the courtesy over it: PAGANTE with no contract
--    until that installment fell due, then ATRASADO, the courtesy vanished and
--    the patient could pay a PIX during the free period. Now:
--    * the grant skips a client whose finance state has a live contract
--      (contractId set and not CANCELADO): SKIPPED, ALREADY_PENDING_CONTRACT;
--    * the state layer lets a live contract govern when it predates the
--      courtesy, or once the courtesy has ended (the portal then sees the
--      contract to resume). A contract the patient opens during an active
--      courtesy does not cut the free days short.
-- 2. Turning the flag off never inactivates anyone. With the flag off every
--    active courtesy became CANCELADO with billing mode COURTESY, which the LSX
--    reconciliation claims (20261019230300), so switching it off "to look"
--    inactivated every courtesy patient in LSX. The flag now only gates new
--    grants and extensions (both already refuse with it off); an active
--    courtesy runs to its date unless the owner ends it.
--
-- Only the courtesy layer (private.eva_patient_plan_financial_state_before_upgrade,
-- wrapped by 20261024270500/20261024270600) and the grant change; owners, ACLs,
-- SECURITY DEFINER and search_path stay as they were. No provider call, no
-- charge, no flag change. Today the only payer is the owner's own user, who is
-- PAGANTE and is returned untouched before any courtesy logic.
begin;

create or replace function private.eva_patient_plan_financial_state_before_upgrade(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_before_courtesy(p_empresa_id,p_product_id,p_client_id);
  k private.eva_clinic_courtesies; v_status text; v_last date; v_contract_at timestamptz;
begin
  -- An own paid or overdue plan, a post-paid life or the staff courtesy governs.
  if state->>'financialStatus' in ('PAGANTE','ATRASADO') then return state; end if;
  select * into k from private.eva_clinic_courtesies
    where empresa_id=p_empresa_id and product_id=p_product_id and client_id=p_client_id;
  if k.id is null then return state; end if;
  -- The flag does not end a courtesy: only its date or the owner does.
  v_status:=case when k.status='ATIVA' and k.ends_at<=now() then 'ENCERRADA' else k.status end;
  -- A live own contract (a draft waiting for its first payment) governs when it
  -- predates the courtesy, or once the courtesy has ended.
  if state->>'contractId' is not null and state->>'financialStatus' is distinct from 'CANCELADO' then
    if v_status<>'ATIVA' then return state; end if;
    select c.created_at into v_contract_at from public.eva_finance_contracts c
      where c.id=(state->>'contractId')::uuid and c.empresa_id=p_empresa_id;
    if v_contract_at is null or v_contract_at<=k.starts_at then return state; end if;
  end if;
  v_last:=private.eva_clinic_courtesy_last_day(k.ends_at);
  if v_status='ATIVA' and k.starts_at<=now() then
    -- Without the LSX Individual binding in the catalog the courtesy cannot open the PA.
    if not private.eva_finance_postpaid_provider_plan_bound(p_empresa_id,p_product_id) then return state; end if;
    return jsonb_build_object('role','holder','contractId',null,'financialStatus','PAGANTE','canConsultPaid',true,
      'coverageUntil',k.ends_at,'planCode','CORTESIA_30_DIAS','planLabel','Cortesia até '||to_char(v_last,'DD/MM'),
      'providerPlanId',to_jsonb(203),'billingMode','COURTESY','clinicCourtesyId',k.id,'courtesyStatus','ATIVA',
      'courtesyUntil',k.ends_at,'courtesyLastDay',v_last,
      'version',encode(extensions.digest(jsonb_build_object('clinicCourtesyId',k.id,'status','PAGANTE',
        'coverageUntil',k.ends_at,'clientId',p_client_id)::text,'sha256'),'hex'));
  end if;
  -- Ended: CANCELADO so the reconciliation inactivates LSX, which was ACTIVE
  -- during the courtesy. The version mixes in the inner one, so an older
  -- CANCELADO already verified does not hide this change.
  return jsonb_build_object('role',coalesce(state->>'role','holder'),
    'contractId',case when state->>'financialStatus'='CANCELADO' then state->'contractId' else 'null'::jsonb end,
    'financialStatus','CANCELADO','canConsultPaid',false,'coverageUntil',null,'planCode',state->'planCode','providerPlanId',null,
    'billingMode','COURTESY','clinicCourtesyId',k.id,'courtesyStatus',v_status,'courtesyUntil',k.ends_at,'courtesyLastDay',v_last,
    'version',encode(extensions.digest(jsonb_build_object('clinicCourtesyId',k.id,'status','CANCELADO','courtesyStatus',v_status,
      'clientId',p_client_id,'innerVersion',state->>'version')::text,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_patient_plan_financial_state_before_upgrade(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Service role (LSX import): grants p_days of courtesy to one client.
-- Idempotent: a client that already had a courtesy (any status) gets it back
-- unchanged with replayed=true; nobody is granted twice. A client already
-- PAGANTE or ATRASADO, or with a live own contract, is skipped.
create or replace function public.eva_clinic_courtesy_grant(p_client_id uuid,p_days integer,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare l public.crm_leads; v_product uuid; v_count integer; k private.eva_clinic_courtesies; v_id uuid:=gen_random_uuid();
  v_command uuid; v_ends timestamptz; v_state jsonb;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if p_client_id is null or p_days is null or p_days not between 1 and 90 then
    raise exception 'clinic_courtesy_days_invalid' using errcode='22023'; end if;
  perform private.eva_clinic_courtesy_reason(p_reason);
  select * into l from public.crm_leads where id=p_client_id;
  if l.id is null then raise exception 'clinic_courtesy_client_not_found' using errcode='22023'; end if;
  select count(*),(array_agg(cfg.product_id))[1] into v_count,v_product from public.eva_clinic_product_config cfg
    join public.eva_products p on p.id=cfg.product_id and p.code='MOBIMEDICAL'
    where cfg.empresa_id=l.empresa_id and cfg.provider_key='MOBIMEDICAL';
  if v_count<>1 then raise exception 'clinic_courtesy_scope_denied' using errcode='42501'; end if;
  if not private.eva_patient_plan_flag(l.empresa_id,'eva.clinic_courtesy') then
    raise exception 'clinic_courtesy_disabled' using errcode='42501'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-courtesy:'||p_client_id::text,0));
  select * into k from private.eva_clinic_courtesies where empresa_id=l.empresa_id and product_id=v_product and client_id=p_client_id;
  if k.id is not null then
    return private.eva_clinic_courtesy_view(k)||jsonb_build_object('outcome','EXISTING','replayed',true,'externalEffects',false);
  end if;
  v_state:=private.eva_patient_plan_financial_state(l.empresa_id,v_product,p_client_id);
  if v_state->>'financialStatus' in ('PAGANTE','ATRASADO') then
    return jsonb_build_object('clientId',p_client_id,'outcome','SKIPPED','skipReason','ALREADY_'||(v_state->>'financialStatus'),
      'replayed',false,'externalEffects',false);
  end if;
  if v_state->>'contractId' is not null and v_state->>'financialStatus' is distinct from 'CANCELADO' then
    return jsonb_build_object('clientId',p_client_id,'outcome','SKIPPED','skipReason','ALREADY_PENDING_CONTRACT',
      'replayed',false,'externalEffects',false);
  end if;
  v_ends:=private.eva_clinic_courtesy_end_from_today(p_days);
  v_command:=private.eva_clinic_courtesy_command(l.empresa_id,v_product,v_id,'grant','WORKFLOW_AUTOMATION',
    jsonb_build_object('clientId',p_client_id,'days',p_days,'endsAt',v_ends,'grantedVia','SERVICE'));
  insert into private.eva_clinic_courtesies(id,empresa_id,product_id,client_id,ends_at,reason,granted_via,granted_by_user_id,grant_command_id)
  values(v_id,l.empresa_id,v_product,p_client_id,v_ends,btrim(p_reason),'SERVICE',auth.uid(),v_command)
  returning * into k;
  insert into public.eva_clinic_entitlements(empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,
    valid_from,valid_until,source_ref,metadata)
  values(l.empresa_id,v_product,p_client_id,'PA','ACTIVE',null,k.starts_at,k.ends_at,'clinic-courtesy:'||k.id::text,
    jsonb_build_object('clinicCourtesyId',k.id));
  perform private.eva_clinic_courtesy_log(null::private.eva_clinic_courtesies,k,'GRANT',p_reason,v_command);
  return private.eva_clinic_courtesy_view(k)||jsonb_build_object('outcome','GRANTED','replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_grant(uuid,integer,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_courtesy_grant(uuid,integer,text) to service_role;

notify pgrst,'reload schema';
commit;
