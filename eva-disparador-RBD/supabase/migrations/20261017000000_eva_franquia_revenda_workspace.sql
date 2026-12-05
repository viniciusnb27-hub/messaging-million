-- CANDIDATE ONLY. Do not apply to production without explicit owner approval.
-- One franchise space (/franquia) for MobiMedical resellers. Harvested from the
-- scoped reseller workspace of PR #390 and rebased onto the PR #426 share gate:
-- this migration never redefines the share accrual, posting or month-close RPCs.
begin;

-- Extend the existing commercial unit authority; never a tenant or a second CRM.
-- A new reseller stays in preparation until the owner certifies it for sales.
alter table private.eva_business_units
  add column if not exists commercial_model text not null default 'legacy',
  add column if not exists revenda_sales_ready boolean not null default false;

-- Server-stamped economic origin of a sale. Null means corporate/legacy.
alter table public.eva_finance_contracts
  add column if not exists business_unit_id uuid
    references private.eva_business_units(id) on delete restrict;
create index if not exists eva_finance_contracts_business_unit_idx
  on public.eva_finance_contracts(empresa_id, business_unit_id)
  where business_unit_id is not null;

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,
  requires_human_approval,external_effect
) values
  ('commercial.revenda.create','PEOPLE','BUSINESS_UNIT','CUSTOM','org.manage','HIGH',true,false),
  ('commercial.revenda.sales-ready','PEOPLE','BUSINESS_UNIT','CUSTOM','org.manage','HIGH',true,false)
on conflict(command_type) do nothing;

create function private.eva_revenda_assert_owner(p_empresa_id uuid) returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid := private.eva_resolve_profile_user_id(auth.uid());
begin
  if auth.uid() is null or not coalesce(private.eva_profile_is_active(v_actor),false)
    or not coalesce(private.eva_is_member(p_empresa_id,v_actor),false)
    or not coalesce(private.eva_is_c_level_owner(v_actor),false)
    or not coalesce(private.eva_has_capability(p_empresa_id,v_actor,'org.manage'),false) then
    raise exception 'revenda_owner_required' using errcode='42501';
  end if;
  return v_actor;
end; $$;

create function public.eva_revenda_management_summary(p_empresa_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_rows jsonb;
begin
  perform private.eva_revenda_assert_owner(p_empresa_id);
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',u.id,'name',u.name,'code',u.code,'active',u.active,
    'leaderUserId',u.franchise_owner_user_id,'leaderName',p.name,
    'teamId',u.source_commercial_team_id,'salesReady',u.revenda_sales_ready,
    'commercialModel',u.commercial_model,
    'sellerCount',(select count(*) from public.commercial_team_members m
      where m.team_id=u.source_commercial_team_id and m.active),
    'customerCount',(select count(distinct a.customer_id)
      from private.eva_franchise_customer_assignments a
      where a.empresa_id=p_empresa_id and a.business_unit_id=u.id and a.active)
  ) order by u.name,u.id),'[]'::jsonb) into v_rows
  from private.eva_business_units u
  left join public.profiles p on p.id=u.franchise_owner_user_id
  where u.empresa_id=p_empresa_id and u.unit_type='franchise_external';
  return jsonb_build_object('revendas',v_rows);
end; $$;

-- Owner-only. Requires an existing, confirmed franchise_manager identity: no
-- identity, role or capability is created or granted by this command.
create function public.eva_revenda_create(
  p_empresa_id uuid,p_name text,p_code text,p_leader_user_id uuid,
  p_reason text,p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := private.eva_revenda_assert_owner(p_empresa_id);
  v_command public.eva_commands; v_payload jsonb; v_result jsonb;
  v_unit_id uuid := gen_random_uuid(); v_team_id uuid; v_command_id uuid := gen_random_uuid();
  v_team_count integer; v_code text := upper(btrim(p_code));
begin
  if char_length(btrim(coalesce(p_name,''))) not between 2 and 160
    or v_code is null or v_code !~ '^[A-Z0-9][A-Z0-9_-]{1,39}$'
    or char_length(btrim(coalesce(p_reason,''))) not between 5 and 500
    or char_length(btrim(coalesce(p_idempotency_key,''))) not between 8 and 200 then
    raise exception 'revenda_invalid_input' using errcode='22023';
  end if;
  if p_leader_user_id is null or not exists(
    select 1 from auth.users identity
    join public.profiles p on p.id=identity.id and p.active
    join public.crm_empresa_members m on m.user_id=p.id and m.empresa_id=p_empresa_id and m.active
    where identity.id=p_leader_user_id
      and coalesce(identity.email_confirmed_at,identity.phone_confirmed_at) is not null
      and exists(select 1 from public.user_roles r where r.user_id=p.id
        and r.role::text='franchise_manager')
  ) then raise exception 'revenda_verified_leader_required' using errcode='42501'; end if;

  v_payload := jsonb_build_object('name',btrim(p_name),'code',v_code,
    'leaderUserId',p_leader_user_id,'reason',btrim(p_reason));
  perform pg_advisory_xact_lock(hashtextextended('revenda-org:'||p_empresa_id::text,0));
  select * into v_command from public.eva_commands where empresa_id=p_empresa_id
    and idempotency_key=btrim(p_idempotency_key);
  if found then
    if v_command.command_type is distinct from 'commercial.revenda.create'
      or v_command.actor_user_id is distinct from v_actor
      or v_command.payload is distinct from v_payload then
      raise exception 'revenda_idempotency_conflict' using errcode='22023';
    end if;
    return v_command.result;
  end if;
  if exists(select 1 from private.eva_business_units u where u.empresa_id=p_empresa_id
    and (u.code=v_code or (u.active and u.unit_type='franchise_external'
      and u.franchise_owner_user_id=p_leader_user_id))) then
    raise exception 'revenda_already_exists' using errcode='23505';
  end if;

  select count(*) into v_team_count from public.commercial_teams t
  where t.empresa_id=p_empresa_id and t.active and t.supervisor_user_id=p_leader_user_id
    and not exists(select 1 from private.eva_business_units u where u.source_commercial_team_id=t.id);
  if v_team_count>1 then raise exception 'revenda_existing_team_ambiguous' using errcode='22023'; end if;
  select t.id into v_team_id from public.commercial_teams t
  where t.empresa_id=p_empresa_id and t.active and t.supervisor_user_id=p_leader_user_id
    and not exists(select 1 from private.eva_business_units u where u.source_commercial_team_id=t.id);
  if v_team_id is null then
    insert into public.commercial_teams(empresa_id,name,supervisor_user_id,franchise_user_id)
    values(p_empresa_id,btrim(p_name),p_leader_user_id,p_leader_user_id) returning id into v_team_id;
  else
    update public.commercial_teams set franchise_user_id=p_leader_user_id,updated_at=now()
      where id=v_team_id;
  end if;
  insert into private.eva_business_units(id,empresa_id,code,name,unit_type,consolidation_mode,
    ownership_percent,external_share_bps,supervisor_user_id,franchise_owner_user_id,
    source_commercial_team_id,commercial_model,revenda_sales_ready)
  values(v_unit_id,p_empresa_id,v_code,btrim(p_name),'franchise_external','management_only',
    0,3000,p_leader_user_id,p_leader_user_id,v_team_id,'mobimedical_revenda_20261004',false);
  v_result := jsonb_build_object('businessUnitId',v_unit_id,'teamId',v_team_id,
    'commandId',v_command_id,'salesReady',false,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,
    idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,
    reason_code,result,actor_user_id,approved_by,approved_at)
  values(v_command_id,p_empresa_id,'commercial.revenda.create','commercial.business_unit',v_unit_id,
    btrim(p_idempotency_key),v_payload,'EXECUTED','org.manage','HIGH',false,false,
    'CLEVEL_DECISION',v_result,v_actor,v_actor,now());
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,
    reason_code,payload,causation_id,actor_user_id)
  values(p_empresa_id,'commercial.business_unit',v_unit_id,'commercial.revenda.created',
    'CLEVEL_DECISION',v_payload||v_result,v_command_id,v_actor);
  return v_result;
end; $$;

-- Owner-only certification switch. Until true, sales attributed to the unit fail closed.
create function public.eva_revenda_set_sales_ready(
  p_empresa_id uuid,p_business_unit_id uuid,p_sales_ready boolean,
  p_reason text,p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := private.eva_revenda_assert_owner(p_empresa_id);
  v_command public.eva_commands; v_payload jsonb; v_result jsonb;
  v_command_id uuid := gen_random_uuid(); v_unit private.eva_business_units;
begin
  if p_business_unit_id is null or p_sales_ready is null
    or char_length(btrim(coalesce(p_reason,''))) not between 5 and 500
    or char_length(btrim(coalesce(p_idempotency_key,''))) not between 8 and 200 then
    raise exception 'revenda_invalid_input' using errcode='22023';
  end if;
  v_payload := jsonb_build_object('businessUnitId',p_business_unit_id,
    'salesReady',p_sales_ready,'reason',btrim(p_reason));
  perform pg_advisory_xact_lock(hashtextextended('revenda-org:'||p_empresa_id::text,0));
  select * into v_command from public.eva_commands where empresa_id=p_empresa_id
    and idempotency_key=btrim(p_idempotency_key);
  if found then
    if v_command.command_type is distinct from 'commercial.revenda.sales-ready'
      or v_command.actor_user_id is distinct from v_actor
      or v_command.payload is distinct from v_payload then
      raise exception 'revenda_idempotency_conflict' using errcode='22023';
    end if;
    return v_command.result;
  end if;
  select * into v_unit from private.eva_business_units u
   where u.id=p_business_unit_id and u.empresa_id=p_empresa_id and u.active
     and u.commercial_model='mobimedical_revenda_20261004'
   for update;
  if not found then raise exception 'revenda_not_found' using errcode='22023'; end if;
  if p_sales_ready and (v_unit.source_commercial_team_id is null
    or v_unit.franchise_owner_user_id is null) then
    raise exception 'revenda_not_ready_for_sales' using errcode='22023';
  end if;
  update private.eva_business_units set revenda_sales_ready=p_sales_ready where id=v_unit.id;
  v_result := jsonb_build_object('businessUnitId',v_unit.id,'salesReady',p_sales_ready,
    'commandId',v_command_id,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,
    idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,
    reason_code,result,actor_user_id,approved_by,approved_at)
  values(v_command_id,p_empresa_id,'commercial.revenda.sales-ready','commercial.business_unit',v_unit.id,
    btrim(p_idempotency_key),v_payload,'EXECUTED','org.manage','HIGH',false,false,
    'CLEVEL_DECISION',v_result,v_actor,v_actor,now());
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,
    reason_code,payload,causation_id,actor_user_id)
  values(p_empresa_id,'commercial.business_unit',v_unit.id,'commercial.revenda.sales_ready_changed',
    'CLEVEL_DECISION',v_payload||v_result,v_command_id,v_actor);
  return v_result;
end; $$;

-- Resolves the franchise unit a caller may read. The only authority is the scoped
-- check: a global franchise reader or the unit's own assigned owner/supervisor.
create function private.eva_revenda_resolve_unit(p_empresa_id uuid,p_business_unit_id uuid)
returns private.eva_business_units
language plpgsql stable security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_unit private.eva_business_units;
  v_count integer;
begin
  if v_actor is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if p_business_unit_id is null then
    select count(*) into v_count from private.eva_business_units u
     where u.empresa_id=p_empresa_id and u.active and u.unit_type='franchise_external'
       and private.eva_business_unit_has_assigned_scope(p_empresa_id,v_actor,u.id);
    if v_count<>1 then
      raise exception 'revenda_explicit_assignment_required' using errcode='42501';
    end if;
    select u.id into p_business_unit_id from private.eva_business_units u
     where u.empresa_id=p_empresa_id and u.active and u.unit_type='franchise_external'
       and private.eva_business_unit_has_assigned_scope(p_empresa_id,v_actor,u.id);
  end if;
  if not private.eva_business_unit_can_access_scoped(
    p_empresa_id,v_actor,p_business_unit_id,'franchise.read.all','franchise.own.read'
  ) then
    raise exception 'Sem acesso a unidade' using errcode='42501';
  end if;
  select * into v_unit from private.eva_business_units u
   where u.empresa_id=p_empresa_id and u.id=p_business_unit_id and u.active
     and u.unit_type in ('franchise_external','franchise_like');
  if not found then raise exception 'Unidade inexistente' using errcode='22023'; end if;
  return v_unit;
end; $$;

create function public.eva_revenda_workspace(
  p_empresa_id uuid,p_business_unit_id uuid default null,p_period_month date default null
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_unit private.eva_business_units := private.eva_revenda_resolve_unit(p_empresa_id,p_business_unit_id);
  v_sellers jsonb; v_leads jsonb; v_customers jsonb; v_products jsonb; v_plans jsonb;
begin
  if p_period_month is null then
    p_period_month := date_trunc('month',now() at time zone 'America/Sao_Paulo')::date;
  end if;
  if date_trunc('month',p_period_month)::date<>p_period_month then
    raise exception 'revenda_period_invalid' using errcode='22023';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('userId',m.seller_user_id,
    'name',coalesce(p.name,m.seller_user_id::text),'active',m.active,'salaryCents',s.salary_cents)
    order by p.name,m.seller_user_id),'[]'::jsonb) into v_sellers
  from public.commercial_team_members m
  join public.commercial_teams t on t.id=m.team_id and t.empresa_id=p_empresa_id and t.active
  join public.profiles p on p.id=m.seller_user_id
  left join lateral (select salary.salary_cents from private.eva_hr_salary_versions salary
    where salary.empresa_id=p_empresa_id and salary.user_id=m.seller_user_id
      and salary.active_from<=current_date and (salary.active_until is null or salary.active_until>=current_date)
      and exists(select 1 from private.eva_hr_employee_records e where e.empresa_id=p_empresa_id
        and e.user_id=m.seller_user_id and e.business_unit_id=v_unit.id and e.status='active')
    order by salary.active_from desc,salary.created_at desc limit 1) s on true
  where m.team_id=v_unit.source_commercial_team_id;

  select coalesce(jsonb_agg(jsonb_build_object('id',l.id,'name',coalesce(l.contact_name,'Lead'),
    'status',l.lifecycle_status,'sellerUserId',l.assigned_seller_id) order by l.created_at desc,l.id),'[]'::jsonb)
    into v_leads from public.crm_leads l
    join public.crm_lead_intake_queues q
      on q.id=coalesce(l.claimed_from_queue_id,l.lead_queue_id)
    where l.empresa_id=p_empresa_id and q.empresa_id=p_empresa_id
      and v_unit.source_commercial_team_id is not null
      and q.commercial_team_id=v_unit.source_commercial_team_id;

  select coalesce(jsonb_agg(jsonb_build_object('id',customer.id,'name',customer.legal_name,
    'activeContracts',(select count(*) from public.eva_finance_contracts c
      where c.customer_id=customer.id and c.empresa_id=p_empresa_id
        and c.business_unit_id=v_unit.id and c.status='active' and c.cancelled_at is null))
    order by customer.legal_name,customer.id),'[]'::jsonb)
    into v_customers from public.eva_finance_customers customer
    where customer.empresa_id=p_empresa_id and exists(select 1 from private.eva_franchise_customer_assignments a
      where a.empresa_id=p_empresa_id and a.business_unit_id=v_unit.id and a.customer_id=customer.id and a.active);

  -- Registry is authoritative. Future product visibility never grants can_sell.
  select coalesce(jsonb_agg(jsonb_build_object('code',p.code,'name',p.name,
    'status',case when p.code='MOBIMEDICAL' and p.status='active' and p.sales_enabled
      and v_unit.revenda_sales_ready then 'enabled' else 'coming_soon' end) order by p.name),'[]'::jsonb)
    into v_products from public.eva_products p
    where p.code in ('MOBIMEDICAL','CRUZEIRO_LIFE','FREEMOBI','MOBIPEDIDOS','PRECIFICA_KM');

  -- The same approved MobiMedical catalogue the Asaas checkout uses; never a copy.
  select coalesce(jsonb_agg(jsonb_build_object('planCode',t.plan_code,'amountCents',t.amount_cents,
    'totalLives',t.total_lives,'approvalVersion',t.approval_version) order by t.amount_cents),'[]'::jsonb)
    into v_plans
  from (
    select distinct on (terms.plan_code) terms.*
      from private.eva_patient_plan_offer_terms terms
      join public.eva_finance_offers offer on offer.id=terms.offer_id and offer.active
     where terms.empresa_id=p_empresa_id and terms.catalog_version='mobimedical-20261007-v2'
     order by terms.plan_code,terms.approved_at desc
  ) t;

  return jsonb_build_object('unit',jsonb_build_object('id',v_unit.id,'name',v_unit.name,
      'code',v_unit.code,'salesReady',v_unit.revenda_sales_ready),
    'teams',coalesce((select jsonb_agg(jsonb_build_object('id',t.id,'name',t.name))
      from public.commercial_teams t where t.empresa_id=p_empresa_id and t.id=v_unit.source_commercial_team_id),'[]'::jsonb),
    'sellers',v_sellers,'leads',v_leads,'customers',v_customers,
    'products',v_products,'plans',v_plans,
    'shareBasisStatus','pending_verified_nf_lsx_basis',
    'periodMonth',p_period_month,'externalEffects',false);
end; $$;

-- Prospective economic origin, frozen independently of later team changes. Applies
-- to every contract writer (seller-assisted sale and patient self-checkout).
create function private.eva_revenda_capture_contract_origin() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_unit private.eva_business_units; v_lead public.crm_leads; v_seller uuid;
begin
  if tg_op='UPDATE' then
    if new.business_unit_id is distinct from old.business_unit_id
      or (old.commercial_snapshot->>'revendaPolicyVersion'='20261004'
        and (new.commercial_snapshot->'revendaPolicyVersion' is distinct from old.commercial_snapshot->'revendaPolicyVersion'
          or new.commercial_snapshot->'revendaBusinessUnitId' is distinct from old.commercial_snapshot->'revendaBusinessUnitId'
          or new.commercial_snapshot->'revendaSellerUserId' is distinct from old.commercial_snapshot->'revendaSellerUserId'
          or new.source_lead_id is distinct from old.source_lead_id
          or new.seller_user_id is distinct from old.seller_user_id)) then
      raise exception 'revenda_contract_origin_immutable' using errcode='42501';
    end if;
    return new;
  end if;
  -- A client-supplied marker may never manufacture an economic attribution.
  if new.business_unit_id is not null or coalesce(new.commercial_snapshot,'{}'::jsonb) ? 'revendaPolicyVersion' then
    raise exception 'revenda_origin_requires_server_capture' using errcode='42501';
  end if;
  if new.source_lead_id is null then return new; end if;
  select * into v_lead from public.crm_leads l where l.id=new.source_lead_id and l.empresa_id=new.empresa_id;
  if not found then return new; end if;
  select u.* into v_unit
  from public.crm_lead_intake_queues q
  join private.eva_business_units u
    on u.empresa_id=q.empresa_id and u.source_commercial_team_id=q.commercial_team_id
  where q.id=coalesce(v_lead.claimed_from_queue_id,v_lead.lead_queue_id)
    and q.empresa_id=new.empresa_id and u.active
    and u.commercial_model='mobimedical_revenda_20261004';
  if not found then return new; end if;
  if not v_unit.revenda_sales_ready then
    raise exception 'revenda_sales_not_certified' using errcode='42501';
  end if;
  -- Self-checkout leads may have no seller: the sale still belongs to the unit,
  -- but no seller commission source is created.
  if v_lead.assigned_seller_id is not null and exists(select 1 from public.commercial_team_members m
    where m.team_id=v_unit.source_commercial_team_id and m.seller_user_id=v_lead.assigned_seller_id and m.active) then
    v_seller := v_lead.assigned_seller_id;
    new.seller_user_id := v_seller;
  end if;
  new.business_unit_id := v_unit.id;
  new.commercial_snapshot := coalesce(new.commercial_snapshot,'{}'::jsonb)||jsonb_build_object(
    'revendaPolicyVersion','20261004','revendaBusinessUnitId',v_unit.id,
    'revendaSellerUserId',v_seller,'remunerationKind','revenda_new_paid_mrr',
    'commissionThresholdCents',500000,'commissionRateBps',5000,
    'commissionFunding','revenda_share_only');
  return new;
end; $$;
create trigger trg_eva_revenda_contract_origin
  before insert or update on public.eva_finance_contracts
  for each row execute function private.eva_revenda_capture_contract_origin();

-- The unit's customer portfolio follows the stamped contract origin.
create function private.eva_revenda_assign_contract_customer() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.business_unit_id is null then return new; end if;
  insert into private.eva_franchise_customer_assignments(
    empresa_id,business_unit_id,customer_id,contract_id,active
  ) values(new.empresa_id,new.business_unit_id,new.customer_id,new.id,true)
  on conflict(business_unit_id,customer_id) do update
    set active=true,
        contract_id=coalesce(private.eva_franchise_customer_assignments.contract_id,excluded.contract_id);
  return new;
end; $$;
create trigger trg_eva_revenda_assign_contract_customer
  after insert on public.eva_finance_contracts
  for each row execute function private.eva_revenda_assign_contract_customer();

create function public.eva_revenda_commission_sources(
  p_empresa_id uuid,p_business_unit_id uuid default null,p_period_month date default null
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_unit private.eva_business_units := private.eva_revenda_resolve_unit(p_empresa_id,p_business_unit_id);
  v_contracts jsonb; v_month date;
begin
  v_month := coalesce(p_period_month,date_trunc('month',now() at time zone 'America/Sao_Paulo')::date);
  if date_trunc('month',v_month)::date<>v_month then
    raise exception 'revenda_period_invalid' using errcode='22023';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,
    'sellerUserId',c.commercial_snapshot->>'revendaSellerUserId',
    'firstPaymentAt',coalesce(first_receipt.paid_at,first_receipt.available_at),
    'contractAmountCents',c.gross_amount_cents,
    'billingMode',case when c.billing_interval='annual' and c.payment_terms='upfront'
      then 'annual_upfront' else 'monthly' end)
    order by coalesce(first_receipt.paid_at,first_receipt.available_at),c.id),'[]'::jsonb)
    into v_contracts
  from public.eva_finance_contracts c
  cross join lateral (
    -- Include reversed receipts while finding the original first payment so a
    -- refund/replay/renewal never shifts production into a later month.
    select p.paid_at,r.available_at,r.reversed_at,r.status,p.status as payment_status,p.amount_cents
    from public.eva_finance_receivables r join public.eva_finance_payments p on p.id=r.payment_id
    where r.empresa_id=p_empresa_id and r.source_contract_id=c.id
    order by coalesce(p.paid_at,r.available_at,r.created_at),r.id limit 1
  ) first_receipt
  where c.empresa_id=p_empresa_id and c.cancelled_at is null
    and c.business_unit_id=v_unit.id
    and c.commercial_snapshot->>'revendaPolicyVersion'='20261004'
    and c.commercial_snapshot->>'revendaSellerUserId' is not null
    and ((c.billing_interval='monthly' and c.payment_terms='recurring')
      or (c.billing_interval='annual' and c.payment_terms='upfront'))
    and first_receipt.status='available' and first_receipt.reversed_at is null
    and first_receipt.payment_status='confirmed' and first_receipt.amount_cents>=c.gross_amount_cents
    and date_trunc('month',coalesce(first_receipt.paid_at,first_receipt.available_at)
      at time zone 'America/Sao_Paulo')::date=v_month;
  return jsonb_build_object('businessUnitId',v_unit.id,'periodMonth',v_month,
    'contracts',v_contracts,'mode','preview','externalEffects',false);
end; $$;

-- Future products enter the single Product Registry as coming soon only.
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled,commission_enabled,metadata)
values('CRUZEIRO_LIFE','Cruzeiro Life','planned',false,false,false,'{"revendaAvailability":"coming_soon"}'),
  ('FREEMOBI','FreeMobi','planned',false,false,false,'{"revendaAvailability":"coming_soon"}'),
  ('MOBIPEDIDOS','MobiPedidos','planned',false,false,false,'{"revendaAvailability":"coming_soon"}'),
  ('PRECIFICA_KM','Precifica Km','planned',false,false,false,'{"revendaAvailability":"coming_soon"}')
on conflict(code) do nothing;

revoke all on function private.eva_revenda_assert_owner(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_revenda_resolve_unit(uuid,uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_revenda_capture_contract_origin() from public,anon,authenticated,service_role;
revoke all on function private.eva_revenda_assign_contract_customer() from public,anon,authenticated,service_role;
revoke all on function public.eva_revenda_management_summary(uuid) from public,anon,service_role;
revoke all on function public.eva_revenda_create(uuid,text,text,uuid,text,text) from public,anon,service_role;
revoke all on function public.eva_revenda_set_sales_ready(uuid,uuid,boolean,text,text) from public,anon,service_role;
revoke all on function public.eva_revenda_workspace(uuid,uuid,date) from public,anon,service_role;
revoke all on function public.eva_revenda_commission_sources(uuid,uuid,date) from public,anon,service_role;
grant execute on function public.eva_revenda_management_summary(uuid) to authenticated;
grant execute on function public.eva_revenda_create(uuid,text,text,uuid,text,text) to authenticated;
grant execute on function public.eva_revenda_set_sales_ready(uuid,uuid,boolean,text,text) to authenticated;
grant execute on function public.eva_revenda_workspace(uuid,uuid,date) to authenticated;
grant execute on function public.eva_revenda_commission_sources(uuid,uuid,date) to authenticated;

commit;
