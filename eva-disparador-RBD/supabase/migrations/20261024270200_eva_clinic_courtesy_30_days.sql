-- "Cortesia 30 dias" MobiMedical (owner, 2026-10-24).
--
-- Every patient imported from LSX gets 30 free days; afterwards the owner
-- reviews each one in the existing client list (/crm/clientes and the client
-- card) and decides who is a test account and who starts paying.
--
-- * One courtesy per client and product, ever: start, end, reason, who granted
--   it, status ATIVA, ENCERRADA, CONVERTIDA or CANCELADA, and an append-only
--   ledger of every change (plus the usual audited command and event).
-- * While ATIVA and before its end, the client's finance state is PAGANTE as an
--   LSX Individual (203), billing mode COURTESY, plan label "Cortesia até
--   DD/MM", so the portal shows it and the pronto atendimento opens through the
--   existing path (eva_patient_clinic_paid_prepare). No contract, installment,
--   receivable or Asaas charge is created: the courtesy is not revenue.
-- * An own paid or overdue plan (and the "Cortesia — equipe interna") always
--   governs: the grant skips anyone already PAGANTE or ATRASADO and the state
--   layer never overrides them. Today the only payer is the owner's own user,
--   and nothing here touches them.
-- * When the courtesy ends (its date passes, the owner ends it, converts it to
--   billing, or the flag is turned off) the state is CANCELADO with billing
--   mode COURTESY: the existing LSX reconciliation (20261019230300 already
--   accepts COURTESY) inactivates the person, and the portal offers the normal
--   plan purchase. "Converter em cobrança" only ends the courtesy so the
--   patient contracts in the portal; it never creates a charge.
-- * Flag eva.clinic_courtesy, OFF by default. With the flag off the grant and
--   the extension refuse, and any existing courtesy stops giving access.
-- * eva_clinic_courtesy_grant is for service_role only (the LSX import calls
--   it). The owner RPCs authorize inside (private.eva_patient_principal_assert:
--   active C-Level with org.manage on the MobiMedical tenant).
--
-- SECURITY DEFINER throughout: the courtesy and ledger tables are private (RLS
-- on, deny-all policy, no grants), like the collaborator benefit
-- (20261019210000). No provider call, token, secret or charge is created here.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.clinic_courtesy',false)
on conflict(flag_key) do nothing;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.clinic_courtesy.change','PATIENT','CLINIC_COURTESY','CUSTOM','org.manage','HIGH',false,false)
on conflict(command_type) do nothing;

create table private.eva_clinic_courtesies (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  client_id uuid not null references public.crm_leads(id) on delete restrict,
  status text not null default 'ATIVA' check (status in ('ATIVA','ENCERRADA','CONVERTIDA','CANCELADA')),
  starts_at timestamptz not null default now(),
  ends_at timestamptz not null,
  reason text not null check (length(btrim(reason)) between 3 and 500),
  granted_via text not null check (granted_via in ('SERVICE','CLEVEL')),
  granted_by_user_id uuid references auth.users(id),
  grant_command_id uuid not null references public.eva_commands(id),
  test_account boolean not null default false,
  test_marked_at timestamptz,
  test_marked_by_user_id uuid references auth.users(id),
  closed_at timestamptz,
  closed_by_user_id uuid references auth.users(id),
  close_reason text check (close_reason is null or length(btrim(close_reason)) between 3 and 500),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (ends_at>=starts_at and ends_at<=starts_at+interval '366 days'),
  check ((status='ATIVA')=(closed_at is null)),
  check (closed_at is not null or close_reason is null)
);
create unique index eva_clinic_courtesies_client_uq on private.eva_clinic_courtesies(empresa_id,product_id,client_id);
create index eva_clinic_courtesies_ends_idx on private.eva_clinic_courtesies(empresa_id,status,ends_at);
alter table private.eva_clinic_courtesies enable row level security;
create policy eva_clinic_courtesies_no_direct_access on private.eva_clinic_courtesies
  for all using (false) with check (false);
revoke all on private.eva_clinic_courtesies from public,anon,authenticated,service_role;

create table private.eva_clinic_courtesy_ledger (
  id uuid primary key default gen_random_uuid(),
  courtesy_id uuid not null references private.eva_clinic_courtesies(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  client_id uuid not null references public.crm_leads(id) on delete restrict,
  action text not null check (action in ('GRANT','EXTEND','CLOSE','CONVERT','MARK_TEST','UNMARK_TEST')),
  status_before text,
  status_after text not null,
  ends_at_before timestamptz,
  ends_at_after timestamptz not null,
  reason text not null,
  actor_user_id uuid references auth.users(id),
  command_id uuid not null references public.eva_commands(id),
  occurred_at timestamptz not null default clock_timestamp()
);
create index eva_clinic_courtesy_ledger_courtesy_idx on private.eva_clinic_courtesy_ledger(courtesy_id,occurred_at);
alter table private.eva_clinic_courtesy_ledger enable row level security;
create policy eva_clinic_courtesy_ledger_no_direct_access on private.eva_clinic_courtesy_ledger
  for all using (false) with check (false);
revoke all on private.eva_clinic_courtesy_ledger from public,anon,authenticated,service_role;

-- The grant facts never change; a closed courtesy stays closed (only the test
-- label may still change); nothing is deleted or truncated.
create function private.eva_clinic_courtesies_guard()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if tg_op<>'UPDATE'
    or (new.id,new.empresa_id,new.product_id,new.client_id,new.starts_at,new.reason,new.granted_via,
        new.granted_by_user_id,new.grant_command_id,new.created_at)
      is distinct from (old.id,old.empresa_id,old.product_id,old.client_id,old.starts_at,old.reason,old.granted_via,
        old.granted_by_user_id,old.grant_command_id,old.created_at)
    or (old.status<>'ATIVA' and (new.status,new.ends_at,new.closed_at,new.closed_by_user_id,new.close_reason)
      is distinct from (old.status,old.ends_at,old.closed_at,old.closed_by_user_id,old.close_reason)) then
    raise exception 'clinic_courtesy_record_immutable' using errcode='42501';
  end if;
  new.updated_at:=now();
  return new;
end; $$;
revoke all on function private.eva_clinic_courtesies_guard() from public,anon,authenticated,service_role;
create trigger eva_clinic_courtesies_guard before update or delete on private.eva_clinic_courtesies
  for each row execute function private.eva_clinic_courtesies_guard();

create function private.eva_clinic_courtesy_append_only()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
  raise exception 'clinic_courtesy_record_immutable' using errcode='42501';
end; $$;
revoke all on function private.eva_clinic_courtesy_append_only() from public,anon,authenticated,service_role;
create trigger eva_clinic_courtesy_ledger_immutable before update or delete on private.eva_clinic_courtesy_ledger
  for each row execute function private.eva_clinic_courtesy_append_only();
create trigger eva_clinic_courtesy_ledger_no_truncate before truncate on private.eva_clinic_courtesy_ledger
  for each statement execute function private.eva_clinic_courtesy_append_only();
create trigger eva_clinic_courtesies_no_truncate before truncate on private.eva_clinic_courtesies
  for each statement execute function private.eva_clinic_courtesy_append_only();

create unique index eva_clinic_entitlements_clinic_courtesy_uq
  on public.eva_clinic_entitlements(empresa_id,source_ref) where source_ref like 'clinic-courtesy:%';

-- Last day of access in Sao Paulo (ends_at is midnight of the next day).
create function private.eva_clinic_courtesy_last_day(p_ends_at timestamptz)
returns date language sql stable set search_path='' as $$
  select ((p_ends_at at time zone 'America/Sao_Paulo') - interval '1 microsecond')::date;
$$;
revoke all on function private.eva_clinic_courtesy_last_day(timestamptz) from public,anon,authenticated,service_role;

-- Midnight (Sao Paulo) after p_days full days counted from today: 30 days
-- granted on 24/10 cover 24/10 to 22/11 and end at 23/11 00:00.
create function private.eva_clinic_courtesy_end_from_today(p_days integer)
returns timestamptz language sql stable set search_path='' as $$
  select (((pg_catalog.now() at time zone 'America/Sao_Paulo')::date + p_days)::timestamp) at time zone 'America/Sao_Paulo';
$$;
revoke all on function private.eva_clinic_courtesy_end_from_today(integer) from public,anon,authenticated,service_role;

create function private.eva_clinic_courtesy_reason(p_reason text)
returns void language plpgsql immutable set search_path='' as $$
begin
  if length(btrim(coalesce(p_reason,''))) not between 3 and 500 then
    raise exception 'clinic_courtesy_reason_required' using errcode='22023';
  end if;
end; $$;
revoke all on function private.eva_clinic_courtesy_reason(text) from public,anon,authenticated,service_role;

-- One audited command (and its event) per change.
create function private.eva_clinic_courtesy_command(p_empresa uuid,p_product uuid,p_courtesy uuid,p_action text,
  p_reason_code text,p_payload jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_command uuid:=gen_random_uuid(); v_receipt jsonb;
begin
  v_receipt:=p_payload||jsonb_build_object('action',p_action,'courtesyId',p_courtesy,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
    required_capability,risk_class,external_effect,reason_code,actor_user_id,result)
  values(v_command,p_empresa,p_product,'patient.clinic_courtesy.change','CLINIC_COURTESY',p_courtesy,
    'clinic-courtesy:'||p_action||':'||v_command::text,v_receipt,'EXECUTED','org.manage','HIGH',false,p_reason_code,auth.uid(),v_receipt);
  perform private.eva_emit_event_for_command(v_command,v_receipt);
  return v_command;
end; $$;
revoke all on function private.eva_clinic_courtesy_command(uuid,uuid,uuid,text,text,jsonb) from public,anon,authenticated,service_role;

create function private.eva_clinic_courtesy_log(p_before private.eva_clinic_courtesies,p_after private.eva_clinic_courtesies,
  p_action text,p_reason text,p_command uuid)
returns void language sql security definer set search_path='' as $$
  insert into private.eva_clinic_courtesy_ledger(courtesy_id,empresa_id,product_id,client_id,action,status_before,status_after,
    ends_at_before,ends_at_after,reason,actor_user_id,command_id)
  values(p_after.id,p_after.empresa_id,p_after.product_id,p_after.client_id,p_action,p_before.status,p_after.status,
    p_before.ends_at,p_after.ends_at,btrim(p_reason),auth.uid(),p_command);
$$;
revoke all on function private.eva_clinic_courtesy_log(private.eva_clinic_courtesies,private.eva_clinic_courtesies,text,text,uuid) from public,anon,authenticated,service_role;

-- Finance state: the courtesy is the outermost layer.
alter function private.eva_patient_plan_financial_state(uuid,uuid,uuid) rename to eva_patient_plan_financial_state_before_courtesy;
revoke all on function private.eva_patient_plan_financial_state_before_courtesy(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_before_courtesy(p_empresa_id,p_product_id,p_client_id);
  k private.eva_clinic_courtesies; v_status text; v_last date;
begin
  -- An own paid or overdue plan, a post-paid life or the staff courtesy governs.
  if state->>'financialStatus' in ('PAGANTE','ATRASADO') then return state; end if;
  select * into k from private.eva_clinic_courtesies
    where empresa_id=p_empresa_id and product_id=p_product_id and client_id=p_client_id;
  if k.id is null then return state; end if;
  v_status:=case when k.status='ATIVA' and (k.ends_at<=now() or not private.eva_patient_plan_flag(p_empresa_id,'eva.clinic_courtesy'))
    then 'ENCERRADA' else k.status end;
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
  -- CANCELADO already verified does not hide this change. The portal offers
  -- the normal purchase (a draft contract is resumed from Financeiro).
  return jsonb_build_object('role',coalesce(state->>'role','holder'),
    'contractId',case when state->>'financialStatus'='CANCELADO' then state->'contractId' else 'null'::jsonb end,
    'financialStatus','CANCELADO','canConsultPaid',false,'coverageUntil',null,'planCode',state->'planCode','providerPlanId',null,
    'billingMode','COURTESY','clinicCourtesyId',k.id,'courtesyStatus',v_status,'courtesyUntil',k.ends_at,'courtesyLastDay',v_last,
    'version',encode(extensions.digest(jsonb_build_object('clinicCourtesyId',k.id,'status','CANCELADO','courtesyStatus',v_status,
      'clientId',p_client_id,'innerVersion',state->>'version')::text,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- PA evidence: the courtesy's entitlement, only while the live state says
-- PAGANTE for that same courtesy.
create function private.eva_clinic_courtesy_pa_entitlement_ids(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns setof uuid language sql stable security definer set search_path='' as $$
  select ent.id from private.eva_clinic_courtesies k
    join public.eva_clinic_entitlements ent on ent.empresa_id=k.empresa_id and ent.product_id=k.product_id
      and ent.client_id=k.client_id and ent.source_ref='clinic-courtesy:'||k.id::text
      and ent.entitlement_type='PA' and ent.status='ACTIVE' and ent.valid_from<=now() and ent.valid_until>now()
    cross join lateral (select private.eva_patient_plan_financial_state(p_empresa_id,p_product_id,p_client_id) s) st
    where k.empresa_id=p_empresa_id and k.product_id=p_product_id and k.client_id=p_client_id and k.status='ATIVA'
      and st.s->>'financialStatus'='PAGANTE' and st.s->>'clinicCourtesyId'=k.id::text;
$$;
revoke all on function private.eva_clinic_courtesy_pa_entitlement_ids(uuid,uuid,uuid) from public,anon,authenticated,service_role;

create function private.eva_clinic_courtesy_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'clinic_courtesy_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'clinic_courtesy_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_courtesy_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_clinic_courtesy_patch('private.eva_clinic_received_pa_entitlement_ids(uuid,uuid,uuid)',
 $old$benefit(id);$old$,
 $new$benefit(id)
  union all
  select courtesy.id from private.eva_clinic_courtesy_pa_entitlement_ids(p_empresa_id,p_product_id,p_beneficiary_client_id) courtesy(id);$new$);

drop function private.eva_clinic_courtesy_patch(regprocedure,text,text);

-- One courtesy row as the owner sees it.
create function private.eva_clinic_courtesy_view(k private.eva_clinic_courtesies)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('courtesyId',k.id,'clientId',k.client_id,'status',k.status,
    'effectiveStatus',case when k.status='ATIVA' and k.ends_at<=now() then 'ENCERRADA' else k.status end,
    'expired',k.status='ATIVA' and k.ends_at<=now(),
    'startsAt',k.starts_at,'endsAt',k.ends_at,'lastDay',private.eva_clinic_courtesy_last_day(k.ends_at),
    'reason',k.reason,'grantedVia',k.granted_via,'testAccount',k.test_account,
    'closedAt',k.closed_at,'closeReason',k.close_reason);
$$;
revoke all on function private.eva_clinic_courtesy_view(private.eva_clinic_courtesies) from public,anon,authenticated,service_role;

-- Masked CPF of a client: the portal identity linked to the lead, else the
-- finance customer. Only the last two digits leave the database.
create function private.eva_clinic_courtesy_cpf_masked(p_empresa uuid,p_client uuid)
returns text language sql stable security definer set search_path='' as $$
  select '***.***.***-'||right(cpf,2) from (
    select coalesce(
      (select ip.cpf_digits from public.eva_client_auth_links al
        join public.eva_identity_profiles ip on ip.user_id=al.user_id
        where al.empresa_id=p_empresa and al.client_id=p_client and al.status='ACTIVE' and ip.cpf_digits ~ '^[0-9]{11}$'
        order by al.created_at desc limit 1),
      (select regexp_replace(f.document,'[^0-9]','','g') from public.eva_finance_customers f
        where f.empresa_id=p_empresa and f.source_lead_id=p_client and f.person_kind='person'
          and regexp_replace(coalesce(f.document,''),'[^0-9]','','g') ~ '^[0-9]{11}$'
        order by f.created_at desc limit 1)) cpf) x
  where cpf is not null;
$$;
revoke all on function private.eva_clinic_courtesy_cpf_masked(uuid,uuid) from public,anon,authenticated,service_role;

-- Service role (LSX import): grants p_days of courtesy to one client.
-- Idempotent: a client that already had a courtesy (any status) gets it back
-- unchanged with replayed=true; nobody is granted twice. A client already
-- PAGANTE or ATRASADO is skipped.
create function public.eva_clinic_courtesy_grant(p_client_id uuid,p_days integer,p_reason text)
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

-- C-Level: courtesy and finance status of the given clients (the existing
-- client list shows "Cortesia até DD/MM" apart from "Pagante"), or every
-- courtesy when p_client_ids is null. Anyone else gets allowed=false, so the
-- list simply shows no badge.
create function public.eva_clinic_courtesy_list(p_empresa uuid,p_client_ids uuid[] default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid;
begin
  begin
    v_product:=private.eva_patient_principal_assert(p_empresa);
  exception when insufficient_privilege then
    return jsonb_build_object('allowed',false,'clients','[]'::jsonb,'externalEffects',false);
  end;
  if coalesce(cardinality(p_client_ids),0)>500 then raise exception 'clinic_courtesy_list_too_large' using errcode='22023'; end if;
  if p_client_ids is null then
    return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_courtesy'),
      'clients',coalesce((select jsonb_agg(q.item order by q.ends_at,q.id) from (
          select private.eva_clinic_courtesy_view(k)||jsonb_build_object('name',coalesce(l.contact_name,'Paciente'),
            'cpfMasked',private.eva_clinic_courtesy_cpf_masked(p_empresa,k.client_id)) as item,k.ends_at,k.id
          from private.eva_clinic_courtesies k join public.crm_leads l on l.id=k.client_id
          where k.empresa_id=p_empresa and k.product_id=v_product
          order by k.ends_at,k.id limit 2000) q),'[]'::jsonb),'externalEffects',false);
  end if;
  return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_courtesy'),
    'clients',coalesce((select jsonb_agg(jsonb_build_object('clientId',l.id,
        'financialStatus',st.s->>'financialStatus','billingMode',st.s->>'billingMode',
        'courtesyGoverns',k.id is not null and st.s->>'clinicCourtesyId' is not distinct from k.id::text,
        'courtesy',case when k.id is null then null else private.eva_clinic_courtesy_view(k) end) order by l.id)
      from public.crm_leads l
      left join private.eva_clinic_courtesies k on k.empresa_id=p_empresa and k.product_id=v_product and k.client_id=l.id
      cross join lateral (select private.eva_patient_plan_financial_state(p_empresa,v_product,l.id) s) st
      where l.empresa_id=p_empresa and l.id=any(p_client_ids)),'[]'::jsonb),'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_list(uuid,uuid[]) from public,anon,service_role;
grant execute on function public.eva_clinic_courtesy_list(uuid,uuid[]) to authenticated;

-- C-Level: one client's courtesy with its history, for the client card.
create function public.eva_clinic_courtesy_client(p_empresa uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid; k private.eva_clinic_courtesies; st jsonb;
begin
  begin
    v_product:=private.eva_patient_principal_assert(p_empresa);
  exception when insufficient_privilege then
    return jsonb_build_object('allowed',false,'externalEffects',false);
  end;
  select * into k from private.eva_clinic_courtesies where empresa_id=p_empresa and product_id=v_product and client_id=p_client_id;
  if k.id is null then
    return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_courtesy'),
      'courtesy',null,'externalEffects',false);
  end if;
  st:=private.eva_patient_plan_financial_state(p_empresa,v_product,p_client_id);
  return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_courtesy'),
    'courtesy',private.eva_clinic_courtesy_view(k)||jsonb_build_object('cpfMasked',private.eva_clinic_courtesy_cpf_masked(p_empresa,k.client_id)),
    'financialStatus',st->>'financialStatus','ownPlan',(st->>'clinicCourtesyId') is distinct from k.id::text,
    'history',coalesce((select jsonb_agg(jsonb_build_object('action',g.action,'statusAfter',g.status_after,
        'endsAtAfter',g.ends_at_after,'reason',g.reason,'occurredAt',g.occurred_at) order by g.occurred_at,g.id)
      from private.eva_clinic_courtesy_ledger g where g.courtesy_id=k.id),'[]'::jsonb),
    'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_client(uuid,uuid) from public,anon,service_role;
grant execute on function public.eva_clinic_courtesy_client(uuid,uuid) to authenticated;

create function private.eva_clinic_courtesy_lock(p_empresa uuid,p_product uuid,p_courtesy_id uuid)
returns private.eva_clinic_courtesies language plpgsql security definer set search_path='' as $$
declare k private.eva_clinic_courtesies;
begin
  select * into k from private.eva_clinic_courtesies where id=p_courtesy_id and empresa_id=p_empresa and product_id=p_product for update;
  if k.id is null then raise exception 'clinic_courtesy_not_found' using errcode='42501'; end if;
  return k;
end; $$;
revoke all on function private.eva_clinic_courtesy_lock(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Ends an active courtesy now (also persists one whose date already passed).
create function private.eva_clinic_courtesy_finish(k private.eva_clinic_courtesies,p_status text,p_action text,p_reason text)
returns private.eva_clinic_courtesies language plpgsql security definer set search_path='' as $$
declare v_after private.eva_clinic_courtesies; v_command uuid;
begin
  v_command:=private.eva_clinic_courtesy_command(k.empresa_id,k.product_id,k.id,lower(p_action),'CLEVEL_DECISION',
    jsonb_build_object('clientId',k.client_id,'statusAfter',p_status));
  update private.eva_clinic_courtesies set status=p_status,ends_at=greatest(starts_at,least(ends_at,now())),
    closed_at=now(),closed_by_user_id=auth.uid(),close_reason=btrim(p_reason)
    where id=k.id returning * into v_after;
  update public.eva_clinic_entitlements set status='EXPIRED',valid_until=greatest(valid_from,least(coalesce(valid_until,now()),now())),updated_at=now()
    where empresa_id=k.empresa_id and source_ref='clinic-courtesy:'||k.id::text and status='ACTIVE';
  perform private.eva_clinic_courtesy_log(k,v_after,p_action,p_reason,v_command);
  return v_after;
end; $$;
revoke all on function private.eva_clinic_courtesy_finish(private.eva_clinic_courtesies,text,text,text) from public,anon,authenticated,service_role;

-- C-Level: ends a courtesy (ENCERRADA; CANCELADA for one granted by mistake).
create function public.eva_clinic_courtesy_close(p_empresa uuid,p_courtesy_id uuid,p_reason text,p_outcome text default 'ENCERRADA')
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); k private.eva_clinic_courtesies;
begin
  perform private.eva_clinic_courtesy_reason(p_reason);
  if coalesce(p_outcome,'') not in ('ENCERRADA','CANCELADA') then raise exception 'clinic_courtesy_outcome_invalid' using errcode='22023'; end if;
  k:=private.eva_clinic_courtesy_lock(p_empresa,v_product,p_courtesy_id);
  if k.status<>'ATIVA' then return private.eva_clinic_courtesy_view(k)||jsonb_build_object('replayed',true,'externalEffects',false); end if;
  k:=private.eva_clinic_courtesy_finish(k,p_outcome,'CLOSE',p_reason);
  return private.eva_clinic_courtesy_view(k)||jsonb_build_object('replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_close(uuid,uuid,text,text) from public,anon,service_role;
grant execute on function public.eva_clinic_courtesy_close(uuid,uuid,text,text) to authenticated;

-- C-Level: converts to billing. Ends the courtesy now; the patient then sees
-- the normal plan purchase in the portal. No charge is created here.
create function public.eva_clinic_courtesy_convert(p_empresa uuid,p_courtesy_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); k private.eva_clinic_courtesies;
begin
  perform private.eva_clinic_courtesy_reason(p_reason);
  k:=private.eva_clinic_courtesy_lock(p_empresa,v_product,p_courtesy_id);
  if k.status='CONVERTIDA' then return private.eva_clinic_courtesy_view(k)||jsonb_build_object('replayed',true,'externalEffects',false); end if;
  if k.status<>'ATIVA' then raise exception 'clinic_courtesy_not_active' using errcode='22023'; end if;
  if k.test_account then raise exception 'clinic_courtesy_test_account' using errcode='22023'; end if;
  k:=private.eva_clinic_courtesy_finish(k,'CONVERTIDA','CONVERT',p_reason);
  return private.eva_clinic_courtesy_view(k)||jsonb_build_object('replayed',false,'chargeCreated',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_convert(uuid,uuid,text) from public,anon,service_role;
grant execute on function public.eva_clinic_courtesy_convert(uuid,uuid,text) to authenticated;

-- C-Level: extends an active courtesy by p_days (from its end, or from today
-- when the date already passed). Needs the flag on.
create function public.eva_clinic_courtesy_extend(p_empresa uuid,p_courtesy_id uuid,p_days integer,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); k private.eva_clinic_courtesies;
  v_after private.eva_clinic_courtesies; v_ends timestamptz; v_command uuid;
begin
  perform private.eva_clinic_courtesy_reason(p_reason);
  if p_days is null or p_days not between 1 and 90 then raise exception 'clinic_courtesy_days_invalid' using errcode='22023'; end if;
  if not private.eva_patient_plan_flag(p_empresa,'eva.clinic_courtesy') then raise exception 'clinic_courtesy_disabled' using errcode='42501'; end if;
  k:=private.eva_clinic_courtesy_lock(p_empresa,v_product,p_courtesy_id);
  if k.status<>'ATIVA' then raise exception 'clinic_courtesy_not_active' using errcode='22023'; end if;
  v_ends:=case when k.ends_at>now()
    then ((((k.ends_at at time zone 'America/Sao_Paulo')::date+p_days)::timestamp) at time zone 'America/Sao_Paulo')
    else private.eva_clinic_courtesy_end_from_today(p_days) end;
  if v_ends>k.starts_at+interval '366 days' then raise exception 'clinic_courtesy_extension_limit' using errcode='22023'; end if;
  v_command:=private.eva_clinic_courtesy_command(p_empresa,v_product,k.id,'extend','CLEVEL_DECISION',
    jsonb_build_object('clientId',k.client_id,'days',p_days,'endsAtBefore',k.ends_at,'endsAt',v_ends));
  update private.eva_clinic_courtesies set ends_at=v_ends where id=k.id returning * into v_after;
  update public.eva_clinic_entitlements set status='ACTIVE',valid_until=v_ends,updated_at=now()
    where empresa_id=k.empresa_id and source_ref='clinic-courtesy:'||k.id::text;
  perform private.eva_clinic_courtesy_log(k,v_after,'EXTEND',p_reason,v_command);
  return private.eva_clinic_courtesy_view(v_after)||jsonb_build_object('replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_extend(uuid,uuid,integer,text) from public,anon,service_role;
grant execute on function public.eva_clinic_courtesy_extend(uuid,uuid,integer,text) to authenticated;

-- C-Level: labels a courtesy as a test account (or removes the label). The
-- label alone changes no access; a test account cannot be converted.
create function public.eva_clinic_courtesy_mark_test(p_empresa uuid,p_courtesy_id uuid,p_is_test boolean,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); k private.eva_clinic_courtesies;
  v_after private.eva_clinic_courtesies; v_command uuid;
begin
  perform private.eva_clinic_courtesy_reason(p_reason);
  if p_is_test is null then raise exception 'clinic_courtesy_test_flag_required' using errcode='22023'; end if;
  k:=private.eva_clinic_courtesy_lock(p_empresa,v_product,p_courtesy_id);
  if k.test_account=p_is_test then return private.eva_clinic_courtesy_view(k)||jsonb_build_object('replayed',true,'externalEffects',false); end if;
  v_command:=private.eva_clinic_courtesy_command(p_empresa,v_product,k.id,case when p_is_test then 'mark_test' else 'unmark_test' end,
    'CLEVEL_DECISION',jsonb_build_object('clientId',k.client_id,'testAccount',p_is_test));
  update private.eva_clinic_courtesies set test_account=p_is_test,test_marked_at=now(),test_marked_by_user_id=auth.uid()
    where id=k.id returning * into v_after;
  perform private.eva_clinic_courtesy_log(k,v_after,case when p_is_test then 'MARK_TEST' else 'UNMARK_TEST' end,p_reason,v_command);
  return private.eva_clinic_courtesy_view(v_after)||jsonb_build_object('replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_mark_test(uuid,uuid,boolean,text) from public,anon,service_role;
grant execute on function public.eva_clinic_courtesy_mark_test(uuid,uuid,boolean,text) to authenticated;

notify pgrst,'reload schema';
commit;
