-- Plano anual com 20% de desconto (pedido do dono, 24/10/2026; MobiMedical,
-- planos pessoais Individual … Familiar + 2). Em cima do upgrade
-- proporcional (20261024270500).
--
-- "Anual — pague 12 meses à vista com 20% de desconto": 12 x mensal x 0,8
-- (private.eva_patient_plan_annual_cents; mesmo cálculo de
-- src/lib/patient-plan-pricing.ts). Um PIX único no Asaas; cobertura de 12
-- meses na Eva (e na LSX pelo fluxo de validade que já existe: a cobertura do
-- titular é o direito PA de 12 meses e a reconciliação envia a validade).
--
-- Duas entradas, o mesmo registro (private.eva_patient_plan_annual_prepayments):
-- * Na compra (PURCHASE): depois do eva_patient_plan_prepare (contrato em
--   rascunho, sem PIX mensal emitido), o titular escolhe o anual. O bloco é
--   [hoje, hoje + 12 meses); a 1ª mensalidade do contrato passa a vencer no fim
--   do bloco. Não há assinatura mensal no Asaas durante o ano: a renovação é
--   opcional (outro anual, ou "Gerar PIX" da mensalidade, que cria a
--   assinatura com o 1º vencimento no fim do bloco, pelo fluxo existente).
-- * No upgrade/renovação (RENEWAL), titular de plano mensal pago: o bloco
--   começa no fim do que já está pago (o ciclo atual ou um anual anterior). Se
--   o plano escolhido tem mais vidas, o mesmo PIX leva também o proporcional
--   do ciclo atual (o mesmo cálculo do upgrade). Pago, o worker leva o
--   próximo vencimento da assinatura no Asaas para o fim do bloco, com o
--   mensal do plano escolhido, e apaga as cobranças pendentes que caíam dentro
--   do bloco (nunca uma paga; se houver, a pessoa revisa).
--
-- O PIX segue o caminho do upgrade: parcela avulsa (eva_patient_plan_annual,
-- número 100000+n), cobrança PLAN_ANNUAL na fila do contrato, Edge do
-- checkout emite, recebível do contrato sem correlação. A parcela paga aplica
-- o anual (gatilho): direito PA do titular no bloco (ligado ao pagamento
-- recebido, como os demais), dependentes copiados, plano efetivo, contrato
-- ativo na compra. A economia em reais vai na cotação (savingsCents).
--
-- Catálogo (item 3 do pedido): as cinco ofertas anuais entram pelas RPCs
-- oficiais (eva_finance_mobimedical_offer_upsert e _activate), com o C-Level
-- que aprovou os planos mensais como ator (pedido explícito do dono). Sem a
-- empresa, o produto, o ator ou a identidade legal (CI, homologação), ou se a
-- aprovação falhar, nada é criado e a migration segue (o C-Level ativa pela
-- tela). Uma oferta anual só é vendida com o valor exato 12 x mensal x 0,8.
--
-- Tudo desligado: flag eva.patient_plan_annual (padrão off). O PIX só sai com
-- a permissão de efeitos do checkout que já existe. Nenhuma chamada a
-- provedor, segredo ou cobrança nesta migration.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.patient_plan_annual',false)
on conflict(flag_key) do nothing;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.plan.annual.request','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false),
 ('patient.plan.annual.apply','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false)
on conflict(command_type) do nothing;

alter table private.eva_finance_contract_provider_charges drop constraint eva_finance_contract_provider_charges_kind_check;
alter table private.eva_finance_contract_provider_charges add constraint eva_finance_contract_provider_charges_kind_check
 check(kind in ('CONTRACT_FINE','POSTPAID_INVOICE','PLAN_UPGRADE','PLAN_ANNUAL'));

-- Annual offer of each personal plan (filled by the catalog step below).
create table private.eva_patient_plan_annual_offers (
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 product_id uuid not null references public.eva_products(id) on delete restrict,
 plan_code text not null check(plan_code in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')),
 offer_id uuid not null unique references public.eva_finance_offers(id) on delete restrict,
 created_at timestamptz not null default now(),
 primary key(empresa_id,product_id,plan_code)
);
alter table private.eva_patient_plan_annual_offers enable row level security;
create policy eva_patient_plan_annual_offers_no_direct_access on private.eva_patient_plan_annual_offers
 for all using (false) with check (false);
revoke all on private.eva_patient_plan_annual_offers from public,anon,authenticated,service_role;

create table private.eva_patient_plan_annual_prepayments (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 product_id uuid not null references public.eva_products(id) on delete restrict,
 contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
 subscription_id uuid references private.eva_patient_plan_subscriptions(id) on delete restrict,
 installment_id uuid not null unique references public.eva_finance_installments(id) on delete restrict,
 kind text not null check(kind in ('PURCHASE','RENEWAL')),
 from_plan_code text not null check(from_plan_code in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')),
 to_plan_code text not null check(to_plan_code in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')),
 to_offer_id uuid not null references public.eva_finance_offers(id) on delete restrict,
 annual_offer_id uuid not null references public.eva_finance_offers(id) on delete restrict,
 to_total_lives integer not null check(to_total_lives between 1 and 5),
 to_provider_plan_id integer not null check(to_provider_plan_id in (203,204,206)),
 monthly_cents bigint not null check(monthly_cents>0),
 annual_cents bigint not null check(annual_cents>0),
 prorata_cents bigint not null default 0 check(prorata_cents>=0),
 total_cents bigint not null check(total_cents>0),
 quote jsonb not null check(jsonb_typeof(quote)='object'),
 block_start date not null,
 block_end date not null,
 -- RENEWAL: the subscription period number of the first monthly charge after the block.
 next_period_no integer check(next_period_no is null or next_period_no between 1 and 1200),
 quoted_on date not null,
 due_date date not null,
 expires_on date not null,
 status text not null default 'AWAITING_PAYMENT' check(status in ('AWAITING_PAYMENT','APPLIED','EXPIRED','REVIEW')),
 applied_at timestamptz,
 closed_at timestamptz,
 review_reason text check(review_reason is null or review_reason ~ '^[a-z0-9_]{1,80}$'),
 entitlement_id uuid references public.eva_clinic_entitlements(id) on delete restrict,
 provider_sync_status text check(provider_sync_status in ('PENDING','DISPATCHING','DONE','REVIEW')),
 provider_lease_id uuid,
 provider_lease_until timestamptz,
 provider_attempts integer not null default 0 check(provider_attempts>=0),
 provider_error_code text check(provider_error_code is null or provider_error_code ~ '^[a-z0-9_]{1,80}$'),
 provider_synced_at timestamptz,
 requested_by uuid not null references auth.users(id) on delete restrict,
 request_command_id uuid not null unique references public.eva_commands(id) on delete restrict,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 check(total_cents=annual_cents+prorata_cents),
 check(block_end>block_start and due_date>=quoted_on and expires_on>=due_date),
 check((kind='PURCHASE')=(subscription_id is null and next_period_no is null and prorata_cents=0)),
 check(status<>'AWAITING_PAYMENT' or (closed_at is null and applied_at is null)),
 check(status not in ('EXPIRED','REVIEW') or closed_at is not null),
 check((status='APPLIED')=(applied_at is not null)),
 check(provider_sync_status is null or (status='APPLIED' and kind='RENEWAL')),
 check((provider_sync_status='DISPATCHING')=(provider_lease_id is not null and provider_lease_until is not null)),
 check((provider_sync_status='DONE')=(provider_synced_at is not null))
);
create unique index eva_patient_plan_annual_one_open
 on private.eva_patient_plan_annual_prepayments(contract_id) where status='AWAITING_PAYMENT';
create index eva_patient_plan_annual_contract_applied
 on private.eva_patient_plan_annual_prepayments(contract_id,block_end desc) where status='APPLIED';
create index eva_patient_plan_annual_provider_sync
 on private.eva_patient_plan_annual_prepayments(empresa_id,provider_sync_status) where provider_sync_status in ('PENDING','DISPATCHING');
alter table private.eva_patient_plan_annual_prepayments enable row level security;
create policy eva_patient_plan_annual_prepayments_no_direct_access on private.eva_patient_plan_annual_prepayments
 for all using (false) with check (false);
revoke all on private.eva_patient_plan_annual_prepayments from public,anon,authenticated,service_role;

-- SECURITY INVOKER helpers (no grant).
create function private.eva_patient_plan_annual_enabled(p_empresa_id uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select private.eva_patient_plan_flag(p_empresa_id,'eva.patient_plan_annual');
$$;
revoke all on function private.eva_patient_plan_annual_enabled(uuid) from public,anon,authenticated,service_role;

-- 12 x monthly x 0,8 = monthly x 9,6, half up.
create function private.eva_patient_plan_annual_cents(p_monthly_cents bigint)
returns bigint language plpgsql immutable security invoker set search_path='' as $$
begin
 if p_monthly_cents is null or p_monthly_cents<=0 then raise exception 'patient_plan_annual_invalid' using errcode='22023'; end if;
 return (p_monthly_cents*192+10)/20;
end; $$;
revoke all on function private.eva_patient_plan_annual_cents(bigint) from public,anon,authenticated,service_role;

-- The approved, active annual offer of a plan at exactly 12 x monthly x 0,8.
create function private.eva_patient_plan_annual_offer_id(p_empresa_id uuid,p_product_id uuid,p_plan_code text,p_monthly_cents bigint)
returns uuid language sql stable security invoker set search_path='' as $$
 select o.id from private.eva_patient_plan_annual_offers a
 join public.eva_finance_offers o on o.id=a.offer_id and o.empresa_id=a.empresa_id
 join public.eva_products pr on pr.id=a.product_id and pr.code='MOBIMEDICAL' and pr.status='active' and pr.sales_enabled
 join public.eva_finance_tenant_legal_identities li on li.empresa_id=a.empresa_id and li.verified_at is not null and li.verified_by is not null
 join public.eva_commands cmd on cmd.id=(o.sale_approval->>'commandId')::uuid and cmd.empresa_id=o.empresa_id and cmd.product_id=a.product_id
  and cmd.command_type='finance.offer.sale-binding.approve' and cmd.aggregate_id=o.id and cmd.status='EXECUTED'
 where a.empresa_id=p_empresa_id and a.product_id=p_product_id and a.plan_code=p_plan_code
  and o.active and o.billing_interval='annual' and o.sale_product_id=a.product_id
  and o.amount_cents=private.eva_patient_plan_annual_cents(p_monthly_cents)
  and o.sale_approval->>'offerHash'=private.eva_finance_offer_sale_hash(o)
  and (o.sale_approval->>'validFrom')::timestamptz<=now() and (o.sale_approval->>'validUntil')::timestamptz>now()
  and o.sale_approval->>'legalIdentityHash'=encode(extensions.digest(to_jsonb(li)::text,'sha256'),'hex')
  and exists(select 1 from public.eva_event_ledger ev where ev.causation_id=cmd.id and ev.empresa_id=o.empresa_id
   and ev.event_type='finance.offer.sale-binding.approved' and ev.payload=o.sale_approval);
$$;
revoke all on function private.eva_patient_plan_annual_offer_id(uuid,uuid,text,bigint) from public,anon,authenticated,service_role;

-- A São Paulo day inside an applied annual block of the contract.
create function private.eva_patient_plan_annual_covers(p_contract_id uuid,p_day date)
returns boolean language sql stable security invoker set search_path='' as $$
 select exists(select 1 from private.eva_patient_plan_annual_prepayments a
  where a.contract_id=p_contract_id and a.status='APPLIED' and a.block_start<=p_day and a.block_end>p_day);
$$;
revoke all on function private.eva_patient_plan_annual_covers(uuid,date) from public,anon,authenticated,service_role;

-- The plan the contract has now: the latest applied upgrade or annual, else the snapshot.
create or replace function private.eva_patient_plan_effective(p_contract_id uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(
  (select jsonb_build_object('planCode',x.plan_code,'totalLives',x.total_lives,'providerPlanId',x.provider_plan_id,
    'monthlyCents',x.monthly_cents,'upgradeId',x.id,'source',x.source)
   from (select u.id,u.to_plan_code plan_code,u.to_total_lives total_lives,u.to_provider_plan_id provider_plan_id,u.to_monthly_cents monthly_cents,
     u.applied_at,'upgrade' source from private.eva_patient_plan_upgrades u where u.contract_id=p_contract_id and u.status='APPLIED'
    union all
    select a.id,a.to_plan_code,a.to_total_lives,a.to_provider_plan_id,a.monthly_cents,a.applied_at,'annual'
     from private.eva_patient_plan_annual_prepayments a join public.eva_finance_contracts k on k.id=a.contract_id
     where a.contract_id=p_contract_id and a.status='APPLIED' and a.to_plan_code is distinct from k.commercial_snapshot#>>'{patientPlan,planCode}') x
   order by x.applied_at desc,x.id desc limit 1),
  (select jsonb_build_object('planCode',c.commercial_snapshot#>>'{patientPlan,planCode}',
    'totalLives',(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer,
    'providerPlanId',c.commercial_snapshot#>'{patientPlan,providerPlanId}',
    'monthlyCents',(select s.amount_cents from private.eva_patient_plan_subscriptions s where s.contract_id=c.id),'upgradeId',null)
   from public.eva_finance_contracts c where c.id=p_contract_id));
$$;

-- Paid coverage blocks the upgrade must prorate: RECEIVED monthly periods
-- (priced at the monthly) and applied annual blocks (priced at the annual).
create function private.eva_patient_plan_paid_blocks(p_contract_id uuid,p_today date)
returns table(block_start date,block_end date,annual boolean) language sql stable security invoker set search_path='' as $$
 select p.due_date,(p.coverage_until at time zone 'America/Sao_Paulo')::date,false
 from private.eva_patient_plan_subscriptions s join private.eva_patient_plan_subscription_periods p on p.subscription_id=s.id
 where s.contract_id=p_contract_id and p.status='RECEIVED' and (p.coverage_until at time zone 'America/Sao_Paulo')::date>p_today
  and not private.eva_patient_plan_annual_covers(p_contract_id,p.due_date)
 union all
 select a.block_start,a.block_end,true from private.eva_patient_plan_annual_prepayments a
 where a.contract_id=p_contract_id and a.status='APPLIED' and a.block_end>p_today;
$$;
revoke all on function private.eva_patient_plan_paid_blocks(uuid,date) from public,anon,authenticated,service_role;

-- The upgrade quote (20261024270500) now also prorates an annual block, at
-- the annual price difference, and sees an open annual request.
create or replace function private.eva_patient_plan_upgrade_quote(p_contract_id uuid,p_plan_code text,p_today date)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions; eff jsonb; t private.eva_patient_plan_offer_terms;
 product uuid; diff bigint; block_diff bigint; lines jsonb:='[]'::jsonb; total bigint:=0; cyc record; covered boolean:=false;
 cycle_end date; reason text; amount bigint; current_monthly bigint;
begin
 select * into c from public.eva_finance_contracts where id=p_contract_id;
 product:=(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid;
 select * into s from private.eva_patient_plan_subscriptions where contract_id=c.id;
 eff:=private.eva_patient_plan_effective(c.id);
 current_monthly:=coalesce(s.amount_cents,(eff->>'monthlyCents')::bigint);
 select terms.* into t from private.eva_patient_plan_offer_terms terms
  where terms.empresa_id=c.empresa_id and terms.product_id=product and terms.plan_code=p_plan_code
   and terms.plan_code in ('DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')
   and (terms.plan_code not like 'FAMILY_PLUS_%' or private.eva_patient_plan_flag(terms.empresa_id,'eva.patient_plan_family_extra'))
   and terms.offer_id=private.eva_patient_plan_current_offer_id(terms.empresa_id,terms.product_id,terms.plan_code);
 if t.offer_id is null or s.id is null or current_monthly is null or t.total_lives<=(eff->>'totalLives')::integer or t.amount_cents<=current_monthly then
  return jsonb_build_object('planCode',p_plan_code,'allowed',false,'reason','UNAVAILABLE'); end if;
 diff:=t.amount_cents-current_monthly;
 block_diff:=private.eva_patient_plan_annual_cents(t.amount_cents)-private.eva_patient_plan_annual_cents(current_monthly);
 for cyc in select b.block_start,b.block_end,b.annual from private.eva_patient_plan_paid_blocks(c.id,p_today) b order by b.block_start loop
  if cyc.block_end<=cyc.block_start then continue; end if;
  if cyc.block_start<=p_today then covered:=true; end if;
  amount:=private.eva_patient_plan_prorata_cents(case when cyc.annual then block_diff else diff end,
   cyc.block_end-greatest(p_today,cyc.block_start),cyc.block_end-cyc.block_start);
  lines:=lines||jsonb_build_array(jsonb_build_object('start',cyc.block_start,'end',cyc.block_end,'annual',cyc.annual,
   'cycleDays',cyc.block_end-cyc.block_start,'remainingDays',cyc.block_end-greatest(p_today,cyc.block_start),'amountCents',amount));
  total:=total+amount; cycle_end:=greatest(cycle_end,cyc.block_end);
 end loop;
 reason:=case
  when s.status<>'CREATED' or s.provider_subscription_id is null then 'SUBSCRIPTION_UNAVAILABLE'
  when not covered or total<=0 or exists(select 1 from private.eva_patient_plan_subscription_periods p
   where p.subscription_id=s.id and p.status='OVERDUE' and not private.eva_patient_plan_annual_covers(c.id,p.due_date)) then 'PAYMENT_REQUIRED'
  when exists(select 1 from private.eva_patient_plan_upgrades u where u.contract_id=c.id and u.status='AWAITING_PAYMENT')
   or exists(select 1 from private.eva_patient_plan_annual_prepayments a where a.contract_id=c.id and a.status='AWAITING_PAYMENT') then 'UPGRADE_PENDING'
  else null end;
 return jsonb_build_object('planCode',t.plan_code,'offerId',t.offer_id,'totalLives',t.total_lives,'providerPlanId',t.provider_plan_id,
  'monthlyCents',t.amount_cents,'currentMonthlyCents',current_monthly,'differenceCents',diff,'today',p_today,'cycleEnd',cycle_end,
  'lines',lines,'prorataCents',case when reason in ('PAYMENT_REQUIRED','SUBSCRIPTION_UNAVAILABLE') then null else total end,
  'allowed',reason is null,'reason',reason);
end; $$;

-- Annual quote. PURCHASE: a prepared draft without any PIX; RENEWAL: a paid
-- monthly contract (the block starts where the paid coverage ends).
create function private.eva_patient_plan_annual_quote(p_contract_id uuid,p_plan_code text,p_today date)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions; eff jsonb; t private.eva_patient_plan_offer_terms;
 product uuid; annual_offer uuid; kind text; up jsonb; prorata bigint:=0; block_start date; block_end date; next_no integer;
 last_annual private.eva_patient_plan_annual_prepayments; last_period_no integer; reason text; n1 public.eva_finance_installments;
begin
 select * into c from public.eva_finance_contracts where id=p_contract_id;
 product:=(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid;
 select * into s from private.eva_patient_plan_subscriptions where contract_id=c.id;
 eff:=private.eva_patient_plan_effective(c.id);
 select terms.* into t from private.eva_patient_plan_offer_terms terms
  where terms.empresa_id=c.empresa_id and terms.product_id=product and terms.plan_code=p_plan_code
   and terms.plan_code in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')
   and (terms.plan_code not like 'FAMILY_PLUS_%' or private.eva_patient_plan_flag(terms.empresa_id,'eva.patient_plan_family_extra'))
   and terms.offer_id=private.eva_patient_plan_current_offer_id(terms.empresa_id,terms.product_id,terms.plan_code);
 if t.offer_id is null or t.total_lives<(eff->>'totalLives')::integer then
  return jsonb_build_object('planCode',p_plan_code,'allowed',false,'reason','UNAVAILABLE'); end if;
 annual_offer:=private.eva_patient_plan_annual_offer_id(c.empresa_id,product,t.plan_code,t.amount_cents);
 if annual_offer is null then return jsonb_build_object('planCode',p_plan_code,'allowed',false,'reason','UNAVAILABLE'); end if;
 select * into n1 from public.eva_finance_installments where contract_id=c.id and installment_number=1;
 if c.status='draft' and c.cancelled_at is null and s.id is null and t.plan_code=eff->>'planCode'
  and n1.status='pending' and n1.external_charge_id is null
  and not exists(select 1 from private.eva_finance_accepted_sale_checkout_intents i where i.contract_id=c.id) then
  kind:='PURCHASE'; block_start:=p_today; block_end:=(p_today+interval '12 months')::date;
 elsif c.status='active' and s.id is not null then
  kind:='RENEWAL';
  select * into last_annual from private.eva_patient_plan_annual_prepayments a where a.contract_id=c.id and a.status='APPLIED'
   order by a.block_end desc limit 1;
  select max(p.period_no) into last_period_no from private.eva_patient_plan_subscription_periods p
   where p.subscription_id=s.id and p.status='RECEIVED';
  next_no:=greatest(coalesce(last_period_no+1,0),coalesce(last_annual.next_period_no,0));
  if next_no<1 then return jsonb_build_object('planCode',p_plan_code,'allowed',false,'reason','PAYMENT_REQUIRED','kind',kind); end if;
  block_start:=(s.first_due_date+make_interval(months=>next_no))::date;
  next_no:=next_no+12;
  block_end:=(s.first_due_date+make_interval(months=>next_no))::date;
  if t.plan_code is distinct from eff->>'planCode' then
   up:=private.eva_patient_plan_upgrade_quote(c.id,t.plan_code,p_today);
   if not coalesce((up->>'allowed')::boolean,false) then
    return jsonb_build_object('planCode',p_plan_code,'allowed',false,'reason',coalesce(up->>'reason','UNAVAILABLE'),'kind',kind); end if;
   prorata:=(up->>'prorataCents')::bigint;
  end if;
 else
  return jsonb_build_object('planCode',p_plan_code,'allowed',false,'reason','UNAVAILABLE');
 end if;
 reason:=case
  when kind='RENEWAL' and (s.status<>'CREATED' or s.provider_subscription_id is null) then 'SUBSCRIPTION_UNAVAILABLE'
  when kind='RENEWAL' and (block_start<p_today or exists(select 1 from private.eva_patient_plan_subscription_periods p
   where p.subscription_id=s.id and p.status='OVERDUE' and not private.eva_patient_plan_annual_covers(c.id,p.due_date))) then 'PAYMENT_REQUIRED'
  when exists(select 1 from private.eva_patient_plan_upgrades u where u.contract_id=c.id and u.status='AWAITING_PAYMENT')
   or exists(select 1 from private.eva_patient_plan_annual_prepayments a where a.contract_id=c.id and a.status='AWAITING_PAYMENT') then 'UPGRADE_PENDING'
  else null end;
 return jsonb_build_object('planCode',t.plan_code,'kind',kind,'offerId',t.offer_id,'annualOfferId',annual_offer,'totalLives',t.total_lives,
  'providerPlanId',t.provider_plan_id,'monthlyCents',t.amount_cents,'annualCents',private.eva_patient_plan_annual_cents(t.amount_cents),
  'savingsCents',12*t.amount_cents-private.eva_patient_plan_annual_cents(t.amount_cents),'prorataCents',prorata,
  'totalCents',private.eva_patient_plan_annual_cents(t.amount_cents)+prorata,'blockStart',block_start,'blockEnd',block_end,
  'nextPeriodNo',case when kind='RENEWAL' then next_no end,'today',p_today,'allowed',reason is null,'reason',reason);
end; $$;
revoke all on function private.eva_patient_plan_annual_quote(uuid,text,date) from public,anon,authenticated,service_role;

create function private.eva_patient_plan_annual_expire(p_empresa_id uuid,p_contract_id uuid)
returns integer language plpgsql security invoker set search_path='' as $$
declare a private.eva_patient_plan_annual_prepayments; today date:=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date; n integer:=0;
begin
 for a in select * from private.eva_patient_plan_annual_prepayments
  where empresa_id=p_empresa_id and (p_contract_id is null or contract_id=p_contract_id)
   and status='AWAITING_PAYMENT' and expires_on<today
  order by id for update skip locked
 loop
  update public.eva_finance_installments set status='cancelled',updated_at=now()
   where id=a.installment_id and status in ('pending','overdue');
  if not found then continue; end if;
  update private.eva_finance_contract_provider_charges set status='REVIEW',mode=null,lease_id=null,lease_until=null,
   last_error_code='plan_annual_expired',updated_at=now() where installment_id=a.installment_id and status='PENDING';
  -- A purchase that was never paid gets its first monthly installment back for today.
  if a.kind='PURCHASE' then
   update public.eva_finance_installments set due_date=today,updated_at=now()
    where contract_id=a.contract_id and installment_number=1 and status='pending' and external_charge_id is null and due_date=a.block_end;
  end if;
  update private.eva_patient_plan_annual_prepayments set status='EXPIRED',closed_at=now(),updated_at=now() where id=a.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(a.empresa_id,a.product_id,'finance.contract',a.contract_id,'patient.plan.annual.expired','FINANCE_CONTROL',
   jsonb_build_object('annualId',a.id,'installmentId',a.installment_id,'totalCents',a.total_cents));
  n:=n+1;
 end loop;
 return n;
end; $$;
revoke all on function private.eva_patient_plan_annual_expire(uuid,uuid) from public,anon,authenticated,service_role;

create function private.eva_patient_plan_annual_pending(p_contract_id uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('annualId',a.id,'kind',a.kind,'toPlanCode',a.to_plan_code,'totalCents',a.total_cents,'annualCents',a.annual_cents,
  'prorataCents',a.prorata_cents,'monthlyCents',a.monthly_cents,'blockStart',a.block_start,'blockEnd',a.block_end,'dueDate',a.due_date,
  'chargeStatus',g.status,'paymentUrl',case when g.status='CREATED' then g.payment_url end)
 from private.eva_patient_plan_annual_prepayments a
 left join private.eva_finance_contract_provider_charges g on g.installment_id=a.installment_id
 where a.contract_id=p_contract_id and a.status='AWAITING_PAYMENT';
$$;
revoke all on function private.eva_patient_plan_annual_pending(uuid) from public,anon,authenticated,service_role;

-- The holder of a personal plan contract (draft prepared by them, or active).
create function private.eva_patient_plan_annual_contract_eligible(p_contract_id uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select exists(select 1 from public.eva_finance_contracts c
  where c.id=p_contract_id and c.status in ('draft','active') and c.cancelled_at is null and c.billing_mode='PREPAID'
   and c.billing_interval='monthly' and c.commercial_snapshot ? 'patientPlan'
   and coalesce(c.commercial_snapshot#>>'{patientPlan,payerKind}','person')='person'
   and coalesce(private.eva_patient_plan_effective(c.id)->>'planCode','') in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2'));
$$;
revoke all on function private.eva_patient_plan_annual_contract_eligible(uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (the two patient RPCs): contracts, subscriptions, offers
-- and prepayments are private; each acts only for the contract buyer behind
-- the BFF proof (private.eva_patient_contract_holder).
create function public.eva_patient_plan_annual_context(p_contract_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; today date:=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date; options jsonb:='[]'::jsonb;
 q jsonb; code text;
begin
 c:=private.eva_patient_contract_holder(p_contract_id);
 if not private.eva_patient_plan_annual_enabled(c.empresa_id) or not private.eva_patient_plan_annual_contract_eligible(c.id) then
  return jsonb_build_object('enabled',false,'externalEffects',false); end if;
 perform private.eva_patient_plan_annual_expire(c.empresa_id,c.id);
 foreach code in array array['INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2'] loop
  q:=private.eva_patient_plan_annual_quote(c.id,code,today);
  if q->>'reason' is distinct from 'UNAVAILABLE' then
   options:=options||jsonb_build_array(q-array['offerId','annualOfferId','nextPeriodNo']);
  end if;
 end loop;
 return jsonb_build_object('enabled',true,'currentPlanCode',private.eva_patient_plan_effective(c.id)->>'planCode','today',today,
  'options',options,'pending',private.eva_patient_plan_annual_pending(c.id),'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_annual_context(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_plan_annual_context(uuid) to authenticated;

create function public.eva_patient_plan_annual_request(p_contract_id uuid,p_plan_code text,p_expected_total_cents bigint,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions; prior public.eva_commands;
 payload jsonb; result jsonb; q jsonb; eff jsonb; product uuid; command_id uuid:=gen_random_uuid(); annual_id uuid:=gen_random_uuid();
 installment_id uuid; installment_no integer; today date:=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
 open_annual private.eva_patient_plan_annual_prepayments; account text;
begin
 c:=private.eva_patient_contract_holder(p_contract_id);
 if not coalesce(private.eva_patient_principal_mutation_allowed(uid),false) then
  raise exception 'patient_contract_access_denied' using errcode='42501'; end if;
 if not private.eva_patient_plan_annual_enabled(c.empresa_id) then
  raise exception 'patient_plan_annual_disabled' using errcode='42501'; end if;
 if coalesce(p_plan_code,'') not in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')
  or p_expected_total_cents is null or p_expected_total_cents<=0
  or coalesce(p_idempotency_key,'') !~ '^[A-Za-z0-9_-]{16,100}$' then
  raise exception 'patient_plan_annual_invalid' using errcode='22023'; end if;
 select * into c from public.eva_finance_contracts where id=c.id for update;
 product:=(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid;
 payload:=jsonb_build_object('contractId',c.id,'planCode',p_plan_code,'expectedTotalCents',p_expected_total_cents);
 select * into prior from public.eva_commands where empresa_id=c.empresa_id and command_type='patient.plan.annual.request' and idempotency_key=p_idempotency_key;
 if prior.id is not null then
  if prior.payload is distinct from payload or prior.actor_user_id is distinct from uid then
   raise exception 'patient_plan_annual_idempotency_conflict' using errcode='23505'; end if;
  return prior.result||jsonb_build_object('pending',private.eva_patient_plan_annual_pending(c.id),'replayed',true);
 end if;
 if not private.eva_patient_plan_annual_contract_eligible(c.id) then
  raise exception 'patient_plan_annual_unavailable' using errcode='42501'; end if;
 -- A purchase is the buyer's own prepared draft.
 if c.status='draft' and not exists(select 1 from public.eva_commands cmd where cmd.id=(c.commercial_snapshot->>'preparationCommandId')::uuid
   and cmd.command_type='patient.plan.prepare' and cmd.status='EXECUTED' and cmd.actor_user_id=uid and cmd.aggregate_id=c.id) then
  raise exception 'patient_contract_access_denied' using errcode='42501'; end if;
 perform private.eva_patient_plan_annual_expire(c.empresa_id,c.id);
 perform private.eva_patient_plan_upgrade_expire(c.empresa_id,c.id);
 select * into open_annual from private.eva_patient_plan_annual_prepayments where contract_id=c.id and status='AWAITING_PAYMENT';
 if open_annual.id is not null then
  if open_annual.to_plan_code=p_plan_code and open_annual.total_cents=p_expected_total_cents then
   return jsonb_build_object('requested',true,'annualId',open_annual.id,'empresaId',c.empresa_id,'kind',open_annual.kind,
    'toPlanCode',open_annual.to_plan_code,'totalCents',open_annual.total_cents,
    'pending',private.eva_patient_plan_annual_pending(c.id),'externalEffects',false,'replayed',true);
  end if;
  raise exception 'patient_plan_annual_pending' using errcode='42501';
 end if;
 q:=private.eva_patient_plan_annual_quote(c.id,p_plan_code,today);
 if not coalesce((q->>'allowed')::boolean,false) then
  raise exception 'patient_plan_annual_unavailable' using errcode='42501'; end if;
 if (q->>'totalCents')::bigint<>p_expected_total_cents then
  raise exception 'patient_plan_annual_quote_changed' using errcode='40001'; end if;
 select * into s from private.eva_patient_plan_subscriptions where contract_id=c.id for update;
 eff:=private.eva_patient_plan_effective(c.id);
 -- Asaas account: the subscription's, else the contract's billing account, else the
 -- company's single active production account (the Edge checks it again).
 account:=coalesce(s.account_ref,
  (select b.account_ref from private.eva_billing_accounts b where b.id=c.billing_account_id and b.gateway='asaas'),
  (select min(b.account_ref) from private.eva_billing_accounts b where b.empresa_id=c.empresa_id and b.gateway='asaas'
    and b.status='active' and b.environment='production' having count(*)=1));
 if account is null then raise exception 'patient_plan_annual_unavailable' using errcode='42501'; end if;
 select 100000+(select count(*) from private.eva_patient_plan_upgrades where contract_id=c.id)::integer
  +(select count(*) from private.eva_patient_plan_annual_prepayments where contract_id=c.id)::integer+1 into installment_no;
 insert into public.eva_finance_installments(empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
 values(c.empresa_id,c.id,installment_no,today,(q->>'totalCents')::bigint,'pending','eva_patient_plan_annual',annual_id::text)
 returning id into installment_id;
 if q->>'kind'='PURCHASE' then
  -- The first monthly installment waits for the end of the paid year.
  update public.eva_finance_installments set due_date=(q->>'blockEnd')::date,updated_at=now()
   where contract_id=c.id and installment_number=1 and status='pending' and external_charge_id is null;
 end if;
 result:=jsonb_build_object('requested',true,'annualId',annual_id,'empresaId',c.empresa_id,'kind',q->>'kind','toPlanCode',p_plan_code,
  'totalCents',(q->>'totalCents')::bigint,'annualCents',(q->>'annualCents')::bigint,'prorataCents',(q->>'prorataCents')::bigint,
  'savingsCents',(q->>'savingsCents')::bigint,'blockStart',q->>'blockStart','blockEnd',q->>'blockEnd','externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id)
 values(command_id,c.empresa_id,product,'patient.plan.annual.request','finance.contract',c.id,p_idempotency_key,payload,
  'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',result,uid);
 insert into private.eva_patient_plan_annual_prepayments(id,empresa_id,product_id,contract_id,subscription_id,installment_id,kind,from_plan_code,
  to_plan_code,to_offer_id,annual_offer_id,to_total_lives,to_provider_plan_id,monthly_cents,annual_cents,prorata_cents,total_cents,quote,
  block_start,block_end,next_period_no,quoted_on,due_date,expires_on,requested_by,request_command_id)
 values(annual_id,c.empresa_id,product,c.id,case when q->>'kind'='RENEWAL' then s.id end,installment_id,q->>'kind',eff->>'planCode',
  p_plan_code,(q->>'offerId')::uuid,(q->>'annualOfferId')::uuid,(q->>'totalLives')::integer,(q->>'providerPlanId')::integer,
  (q->>'monthlyCents')::bigint,(q->>'annualCents')::bigint,(q->>'prorataCents')::bigint,(q->>'totalCents')::bigint,q,
  (q->>'blockStart')::date,(q->>'blockEnd')::date,(q->>'nextPeriodNo')::integer,today,today,today+1,uid,command_id);
 insert into private.eva_finance_contract_provider_charges(empresa_id,contract_id,installment_id,kind,account_ref,external_reference,amount_cents,due_date)
 values(c.empresa_id,c.id,installment_id,'PLAN_ANNUAL',account,'eva-contract-charge:'||installment_id::text,(q->>'totalCents')::bigint,today);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(c.empresa_id,product,'finance.contract',c.id,'patient.plan.annual.requested','FINANCE_CONTROL',
  jsonb_build_object('annualId',annual_id,'kind',q->>'kind','fromPlanCode',eff->>'planCode','toPlanCode',p_plan_code,
   'totalCents',(q->>'totalCents')::bigint,'blockStart',q->>'blockStart','blockEnd',q->>'blockEnd'),command_id,uid);
 return result||jsonb_build_object('pending',private.eva_patient_plan_annual_pending(c.id));
end; $$;
revoke all on function public.eva_patient_plan_annual_request(uuid,text,bigint,text) from public,anon,service_role;
grant execute on function public.eva_patient_plan_annual_request(uuid,text,bigint,text) to authenticated;

-- The checkout Edge issues the annual PIX right away (same lease rules as the
-- upgrade PIX, 20261024270500).
create function public.eva_patient_plan_annual_charge_claim(p_actor_user_id uuid,p_input jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare a private.eva_patient_plan_annual_prepayments; g private.eva_finance_contract_provider_charges; c public.eva_finance_contracts;
 cu public.eva_finance_customers; v_doc text; v_phone text; v_mode text; v_lease uuid:=gen_random_uuid();
begin
 if auth.role() is distinct from 'service_role' or jsonb_typeof(p_input) is distinct from 'object'
  or not coalesce(private.eva_patient_plan_native_actor(p_actor_user_id,p_input),false)
  or coalesce(p_input->>'annualId','') !~ '^[0-9a-f-]{36}$' or coalesce(p_input->>'accountRef','') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
  raise exception 'patient_plan_annual_access_denied' using errcode='42501'; end if;
 select * into a from private.eva_patient_plan_annual_prepayments where id=(p_input->>'annualId')::uuid for update;
 select * into c from public.eva_finance_contracts where id=a.contract_id;
 if a.id is null or a.requested_by is distinct from p_actor_user_id
  or not exists(select 1 from public.eva_client_auth_links l where l.empresa_id=c.empresa_id and l.client_id=c.source_lead_id
   and l.user_id=p_actor_user_id and l.status='ACTIVE') then
  raise exception 'patient_plan_annual_access_denied' using errcode='42501'; end if;
 select * into g from private.eva_finance_contract_provider_charges where installment_id=a.installment_id for update;
 if g.id is null or g.account_ref is distinct from p_input->>'accountRef' then
  raise exception 'patient_plan_annual_access_denied' using errcode='42501'; end if;
 if g.status='CREATED' then
  return jsonb_build_object('status','CREATED','annualId',a.id,'paymentUrl',g.payment_url,'paymentId',g.provider_payment_id,'externalEffects',false); end if;
 if a.status<>'AWAITING_PAYMENT' then
  return jsonb_build_object('status',a.status,'annualId',a.id,'externalEffects',false); end if;
 if p_input->>'readOnly'='true' then
  return jsonb_build_object('status',case g.status when 'DISPATCHING' then 'IN_PROGRESS' when 'PENDING' then 'IN_PROGRESS' else g.status end,
   'annualId',a.id,'externalEffects',false); end if;
 if g.status='REVIEW' or g.attempts>=10 then
  return jsonb_build_object('status','REVIEW','annualId',a.id,'externalEffects',false); end if;
 if g.status='DISPATCHING' and g.lease_until>=now() then
  return jsonb_build_object('status','IN_PROGRESS','annualId',a.id,'externalEffects',false); end if;
 select * into cu from public.eva_finance_customers where id=c.customer_id and empresa_id=c.empresa_id;
 v_doc:=regexp_replace(coalesce(cu.document,''),'[^0-9]','','g');
 v_phone:=private.eva_patient_plan_holder_phone(c.id);
 if cu.id is null or nullif(btrim(cu.legal_name),'') is null or v_doc !~ '^([0-9]{11}|[0-9]{14})$' or v_phone is null then
  update private.eva_finance_contract_provider_charges set status='REVIEW',mode=null,lease_id=null,lease_until=null,
   last_error_code='customer_identity_incomplete',updated_at=now() where id=g.id;
  return jsonb_build_object('status','REVIEW','annualId',a.id,'externalEffects',false);
 end if;
 v_mode:=case when g.status='PENDING' then 'DISPATCH' else 'RECONCILE' end;
 update private.eva_finance_contract_provider_charges set status='DISPATCHING',mode=v_mode,lease_id=v_lease,
  lease_until=now()+interval '5 minutes',attempts=attempts+1,updated_at=now() where id=g.id;
 return jsonb_build_object('status',v_mode,'annualId',a.id,'externalEffects',false,'task',jsonb_build_object('taskId',g.id,'leaseId',v_lease,
  'mode',v_mode,'kind',g.kind,'installmentId',g.installment_id,'externalReference',g.external_reference,'amountCents',g.amount_cents,
  'dueDate',g.due_date,'customer',jsonb_build_object('legalName',btrim(cu.legal_name),'document',v_doc,'phone',v_phone)));
end; $$;
revoke all on function public.eva_patient_plan_annual_charge_claim(uuid,jsonb) from public,anon,authenticated;
grant execute on function public.eva_patient_plan_annual_charge_claim(uuid,jsonb) to service_role;

-- The annual PIX was received: the paid year takes effect. Errors never abort
-- the receivable posting: the request goes to REVIEW with a data quality issue.
create function private.eva_patient_plan_annual_apply(p_annual_id uuid)
returns void language plpgsql security invoker set search_path='' as $$
declare a private.eva_patient_plan_annual_prepayments; c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions;
 pay public.eva_finance_payments; v_inbox uuid; v_entitlement uuid; cmd uuid:=gen_random_uuid(); reason text; v_state text;
begin
 select * into a from private.eva_patient_plan_annual_prepayments where id=p_annual_id for update;
 if a.id is null or a.status='APPLIED' then return; end if;
 select * into c from public.eva_finance_contracts where id=a.contract_id for update;
 select * into s from private.eva_patient_plan_subscriptions where contract_id=a.contract_id for update;
 select * into pay from public.eva_finance_payments where installment_id=a.installment_id and status='confirmed' order by created_at limit 1;
 select i.id into v_inbox from private.eva_finance_asaas_event_inbox i where i.empresa_id=a.empresa_id and i.event_id=pay.raw_event_id
  and i.normalized_event->>'paymentId'=pay.provider_payment_id order by i.received_at limit 1;
 reason:=case
  when a.status<>'AWAITING_PAYMENT' then 'paid_after_close'
  when c.cancelled_at is not null or c.status not in ('draft','active') then 'paid_after_contract_cancelled'
  when a.kind='RENEWAL' and (s.id is null or s.status='CANCELLED') then 'paid_after_subscription_cancelled'
  when a.kind='PURCHASE' and (c.status<>'draft' or s.id is not null) then 'purchase_contract_changed'
  when pay.id is null or v_inbox is null then 'receipt_not_found'
  else null end;
 if reason is null then
  begin
   if a.kind='PURCHASE' then
    update public.eva_finance_contracts set status='active',starts_at=coalesce(starts_at,a.block_start),updated_at=now() where id=c.id and status='draft';
   end if;
   -- The holder's PA coverage for the paid year, tied to the received payment.
   insert into public.eva_clinic_entitlements(empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_from,valid_until,source_ref,metadata)
   values(a.empresa_id,a.product_id,c.source_lead_id,'PA','ACTIVE',null,a.block_start::timestamp at time zone 'America/Sao_Paulo',
    a.block_end::timestamp at time zone 'America/Sao_Paulo','patient-plan-annual:'||a.id,
    jsonb_build_object('patientPlanContractId',c.id,'annualId',a.id,'billingInterval','annual','paymentId',pay.id))
   returning id into v_entitlement;
   insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id) values(v_entitlement,pay.id,v_inbox);
   update private.eva_patient_plan_annual_prepayments set status='APPLIED',applied_at=now(),entitlement_id=v_entitlement,
    provider_sync_status=case when a.kind='RENEWAL' then 'PENDING' end,updated_at=now() where id=a.id;
   if a.kind='RENEWAL' then
    update private.eva_patient_plan_subscriptions set amount_cents=a.monthly_cents,version=version+1,updated_at=now() where id=s.id;
    perform private.eva_patient_plan_subscription_record(s.id,'annual-applied',jsonb_build_object('annualId',a.id,'blockEnd',a.block_end,'amountCents',a.monthly_cents));
   end if;
   insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
   values(cmd,a.empresa_id,a.product_id,'patient.plan.annual.apply','finance.contract',a.contract_id,'patient-plan-annual-apply:'||a.id,
    jsonb_build_object('annualId',a.id,'planCode',a.to_plan_code,'blockStart',a.block_start,'blockEnd',a.block_end),'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',a.requested_by);
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
   values(a.empresa_id,a.product_id,'finance.contract',a.contract_id,'patient.plan.annual.applied','FINANCE_CONTROL',
    jsonb_build_object('annualId',a.id,'kind',a.kind,'fromPlanCode',a.from_plan_code,'toPlanCode',a.to_plan_code,'totalCents',a.total_cents,
     'annualCents',a.annual_cents,'prorataCents',a.prorata_cents,'blockStart',a.block_start,'blockEnd',a.block_end,'entitlementId',v_entitlement),cmd,a.requested_by);
   perform private.eva_patient_plan_project_contract(c.id);
   return;
  exception when others then
   get stacked diagnostics v_state=returned_sqlstate;
   if left(v_state,2) in ('40','53','54','55','57','58','XX') then raise; end if;
   reason:='apply_failed_'||lower(v_state);
  end;
 end if;
 update private.eva_patient_plan_annual_prepayments set status='REVIEW',review_reason=reason,closed_at=coalesce(closed_at,now()),updated_at=now() where id=a.id;
 insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
 values(a.empresa_id,a.product_id,'patient.plan.annual',a.id,'patient_plan_annual_paid_not_applied','ERROR',
  jsonb_build_object('contractId',a.contract_id,'installmentId',a.installment_id,'totalCents',a.total_cents,'reason',reason))
 on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
end; $$;
revoke all on function private.eva_patient_plan_annual_apply(uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER: fired by the receivable posting (service role).
create function private.eva_patient_plan_annual_paid()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 perform private.eva_patient_plan_annual_apply(a.id) from private.eva_patient_plan_annual_prepayments a where a.installment_id=new.id;
 return new;
end; $$;
revoke all on function private.eva_patient_plan_annual_paid() from public,anon,authenticated,service_role;
create trigger eva_patient_plan_annual_paid after update of status on public.eva_finance_installments
 for each row when (new.legacy_source='eva_patient_plan_annual' and new.status='paid' and old.status is distinct from 'paid')
 execute function private.eva_patient_plan_annual_paid();

-- Worker: expire stale requests, then lease the Asaas subscription move of
-- applied renewals: next due date at the end of the block, the monthly of the
-- chosen plan, and the pending charges inside the block deleted.
create function public.eva_patient_plan_annual_provider_claim(p_empresa_id uuid,p_product_id uuid,p_account_ref text,p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path='' as $$
declare expired integer; tasks jsonb:='[]'::jsonb; a private.eva_patient_plan_annual_prepayments; s private.eva_patient_plan_subscriptions; v_lease uuid;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null or coalesce(p_account_ref,'') !~ '^[^[:space:][:cntrl:]]{1,255}$'
  or p_limit is null or p_limit not between 1 and 50 then
  raise exception 'plan_annual_claim_invalid' using errcode='22023'; end if;
 expired:=private.eva_patient_plan_annual_expire(p_empresa_id,null);
 update private.eva_patient_plan_annual_prepayments set provider_sync_status='REVIEW',provider_lease_id=null,provider_lease_until=null,
  provider_error_code=coalesce(provider_error_code,'attempts_exhausted'),updated_at=now()
 where empresa_id=p_empresa_id and provider_attempts>=10
  and (provider_sync_status='PENDING' or (provider_sync_status='DISPATCHING' and provider_lease_until<now()));
 for a in select x.* from private.eva_patient_plan_annual_prepayments x
  join private.eva_patient_plan_subscriptions sub on sub.id=x.subscription_id
  where x.empresa_id=p_empresa_id and x.product_id=p_product_id and sub.account_ref=p_account_ref
   and (x.provider_sync_status='PENDING' or (x.provider_sync_status='DISPATCHING' and x.provider_lease_until<now()))
  order by x.applied_at,x.id for update of x skip locked limit p_limit
 loop
  select * into strict s from private.eva_patient_plan_subscriptions where id=a.subscription_id;
  if s.status='CANCELLED' or s.provider_subscription_id is null then
   update private.eva_patient_plan_annual_prepayments set provider_sync_status='REVIEW',provider_error_code='subscription_unavailable',updated_at=now() where id=a.id;
   continue;
  end if;
  v_lease:=gen_random_uuid();
  update private.eva_patient_plan_annual_prepayments set provider_sync_status='DISPATCHING',provider_lease_id=v_lease,
   provider_lease_until=now()+interval '5 minutes',provider_attempts=provider_attempts+1,updated_at=now() where id=a.id;
  tasks:=tasks||jsonb_build_array(jsonb_build_object('taskId',a.id,'leaseId',v_lease,'providerSubscriptionId',s.provider_subscription_id,
   'providerCustomerId',s.provider_customer_id,'externalReference',s.external_reference,'amountCents',s.amount_cents,
   'nextDueDate',a.block_end,'clearFrom',a.block_start,'clearBefore',a.block_end));
 end loop;
 return jsonb_build_object('expired',expired,'subscriptions',tasks,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_annual_provider_claim(uuid,uuid,text,integer) from public,anon,authenticated;
grant execute on function public.eva_patient_plan_annual_provider_claim(uuid,uuid,text,integer) to service_role;

create function public.eva_patient_plan_annual_provider_finish(p_task_id uuid,p_lease_id uuid,p_outcome text,p_receipt jsonb default null,p_error_code text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare a private.eva_patient_plan_annual_prepayments; s private.eva_patient_plan_subscriptions;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
 if p_outcome is null or p_outcome not in ('UPDATED','RETRY','MANUAL')
  or (p_error_code is not null and p_error_code !~ '^[a-z0-9_]{1,80}$') then
  raise exception 'plan_annual_finish_invalid' using errcode='22023'; end if;
 select * into a from private.eva_patient_plan_annual_prepayments where id=p_task_id for update;
 if a.id is not null and a.provider_sync_status='DONE' and p_outcome='UPDATED' then
  return jsonb_build_object('taskId',a.id,'status','DONE','replayed',true,'externalEffects',false); end if;
 if a.id is null or a.provider_sync_status<>'DISPATCHING' or a.provider_lease_id is distinct from p_lease_id then
  raise exception 'plan_annual_lease_lost' using errcode='42501'; end if;
 select * into strict s from private.eva_patient_plan_subscriptions where id=a.subscription_id;
 if p_outcome='UPDATED' then
  if jsonb_typeof(p_receipt) is distinct from 'object' or p_receipt->>'subscriptionId' is distinct from s.provider_subscription_id
   or p_receipt->>'nextDueDate' is distinct from a.block_end::text then
   raise exception 'plan_annual_receipt_invalid' using errcode='22023'; end if;
  if (p_receipt->>'amountCents')::bigint is distinct from s.amount_cents then
   update private.eva_patient_plan_annual_prepayments set provider_sync_status='PENDING',provider_lease_id=null,provider_lease_until=null,
    provider_error_code='value_superseded',updated_at=now() where id=a.id;
  else
   update private.eva_patient_plan_annual_prepayments set provider_sync_status='DONE',provider_lease_id=null,provider_lease_until=null,
    provider_error_code=null,provider_synced_at=now(),updated_at=now() where id=a.id;
   perform private.eva_patient_plan_subscription_record(s.id,'provider-annual-moved',jsonb_build_object('annualId',a.id,
    'nextDueDate',a.block_end,'amountCents',s.amount_cents,'deletedPaymentIds',coalesce(p_receipt->'deletedPaymentIds','[]'::jsonb)));
  end if;
 elsif p_outcome='RETRY' then
  update private.eva_patient_plan_annual_prepayments set provider_sync_status='PENDING',provider_lease_id=null,provider_lease_until=null,
   provider_error_code=p_error_code,updated_at=now() where id=a.id;
 else
  update private.eva_patient_plan_annual_prepayments set provider_sync_status='REVIEW',provider_lease_id=null,provider_lease_until=null,
   provider_error_code=coalesce(p_error_code,'provider_review'),updated_at=now() where id=a.id;
  insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
  values(a.empresa_id,a.product_id,'patient.plan.annual',a.id,'patient_plan_annual_subscription_review','ERROR',
   jsonb_build_object('contractId',a.contract_id,'subscriptionId',s.id,'blockEnd',a.block_end,'errorCode',p_error_code))
  on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
 end if;
 select * into a from private.eva_patient_plan_annual_prepayments where id=a.id;
 return jsonb_build_object('taskId',a.id,'status',a.provider_sync_status,'replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_annual_provider_finish(uuid,uuid,text,jsonb,text) from public,anon,authenticated;
grant execute on function public.eva_patient_plan_annual_provider_finish(uuid,uuid,text,jsonb,text) to service_role;

-- Readers that must know the paid year. Exact fragments; OID, owner, grants
-- and security attributes must stay the same.
create function private.eva_patient_plan_annual_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'patient_plan_annual_definition_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'patient_plan_annual_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_patient_plan_annual_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- Finance state: a monthly charge inside a paid year (deleted or late in
-- Asaas) is neither the current period nor a debt; the annual PIX is not a debt.
select private.eva_patient_plan_annual_patch('private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)',
 $old$select * into period from private.eva_patient_plan_subscription_periods where subscription_id=s.id and due_date<=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date order by due_date desc limit 1;$old$,
 $new$select * into period from private.eva_patient_plan_subscription_periods where subscription_id=s.id and due_date<=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date
   and not private.eva_patient_plan_annual_covers(c.id,due_date) order by due_date desc limit 1;$new$);
select private.eva_patient_plan_annual_patch('private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)',
 $old$    and n.legacy_source is distinct from 'eva_patient_plan_upgrade')$old$,
 $new$    and n.legacy_source is distinct from 'eva_patient_plan_upgrade' and n.legacy_source is distinct from 'eva_patient_plan_annual'
    and not private.eva_patient_plan_annual_covers(c.id,n.due_date))$new$);
select private.eva_patient_plan_annual_patch('private.eva_patient_plan_subscription_restrict(uuid)',
 $old$overdue.status='OVERDUE' and overdue.due_date<=$old$,
 $new$overdue.status='OVERDUE' and not private.eva_patient_plan_annual_covers(s.contract_id,overdue.due_date) and overdue.due_date<=$new$);
-- Portal: no PIX link or due date for a charge inside the paid year.
select private.eva_patient_plan_annual_patch('public.eva_patient_plan_financial_context()',
 $old$where p.subscription_id=sub.id and n.status in ('pending','overdue','partial') and p.status in ('PENDING','OVERDUE') order by p.due_date limit 1),$old$,
 $new$where p.subscription_id=sub.id and n.status in ('pending','overdue','partial') and p.status in ('PENDING','OVERDUE')
     and not private.eva_patient_plan_annual_covers(c.id,p.due_date) order by p.due_date limit 1),$new$);
select private.eva_patient_plan_annual_patch('public.eva_patient_plan_financial_context()',
 $old$    and n.legacy_source is distinct from 'eva_patient_plan_upgrade')$old$,
 $new$    and n.legacy_source is distinct from 'eva_patient_plan_upgrade' and n.legacy_source is distinct from 'eva_patient_plan_annual'
    and not private.eva_patient_plan_annual_covers(c.id,n.due_date))$new$);
-- Dependents get the paid year as soon as it is paid, like a cycle paid in advance.
select private.eva_patient_plan_annual_patch('private.eva_patient_plan_project_contract(uuid)',
 $old$     where period.installment_id=n.id and period.provider_payment_id=p.provider_payment_id and period.status='RECEIVED')))$old$,
 $new$     where period.installment_id=n.id and period.provider_payment_id=p.provider_payment_id and period.status='RECEIVED')
    or exists(select 1 from private.eva_patient_plan_annual_prepayments annual
     where annual.installment_id=n.id and annual.entitlement_id=e.id and annual.status='APPLIED')))$new$);
-- The upgrade request also waits for an open annual request.
select private.eva_patient_plan_annual_patch('public.eva_patient_plan_upgrade_request(uuid,text,bigint,text)',
 $old$ perform private.eva_patient_plan_upgrade_expire(c.empresa_id,c.id);$old$,
 $new$ perform private.eva_patient_plan_upgrade_expire(c.empresa_id,c.id);
 perform private.eva_patient_plan_annual_expire(c.empresa_id,c.id);$new$);
select private.eva_patient_plan_annual_patch('public.eva_patient_plan_upgrade_request(uuid,text,bigint,text)',
 $old$ select 100000+count(*)::integer+1 into installment_no from private.eva_patient_plan_upgrades where contract_id=c.id;$old$,
 $new$ select 100000+(select count(*) from private.eva_patient_plan_upgrades where contract_id=c.id)::integer
  +(select count(*) from private.eva_patient_plan_annual_prepayments where contract_id=c.id)::integer+1 into installment_no;$new$);

-- Purchase screen: whether each plan can be bought as annual, and for how much.
select private.eva_patient_plan_annual_patch('public.eva_patient_plan_self_context()',
 $old$'catalogVersion',t.catalog_version,'approvalVersion',t.approval_version,$old$,
 $new$'catalogVersion',t.catalog_version,'approvalVersion',t.approval_version,
   'annualCents',case when t.plan_code in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')
    and private.eva_patient_plan_annual_enabled(t.empresa_id)
    and private.eva_patient_plan_annual_offer_id(t.empresa_id,t.product_id,t.plan_code,t.amount_cents) is not null
    then private.eva_patient_plan_annual_cents(t.amount_cents) end,$new$);

drop function private.eva_patient_plan_annual_patch(regprocedure,text,text);

-- Clinical finance state (wrapper of 20261024270500): the plan of the latest
-- applied upgrade or annual with another plan.
create or replace function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_before_upgrade(p_empresa_id,p_product_id,p_client_id);
 eff jsonb;
begin
 if state->>'contractId' is null or state->>'financialStatus'='CANCELADO' then return state; end if;
 eff:=private.eva_patient_plan_effective((state->>'contractId')::uuid);
 if eff->>'upgradeId' is null then return state; end if;
 state:=state||jsonb_build_object('planCode',eff->>'planCode','upgradeId',eff->>'upgradeId',
  'version',encode(extensions.digest(jsonb_build_object('upgradeId',eff->>'upgradeId','innerVersion',state->>'version')::text,'sha256'),'hex'));
 if state->'providerPlanId' is not null and state->'providerPlanId'<>'null'::jsonb then
  state:=state||jsonb_build_object('providerPlanId',(eff->>'providerPlanId')::integer); end if;
 if state->>'role'='dependent' and eff->>'planCode' like 'FAMILY_PLUS_%' and exists(select 1 from private.eva_patient_plan_slots slot
  where slot.contract_id=(state->>'contractId')::uuid and slot.beneficiary_client_id=p_client_id and slot.slot_no>=3) then
  state:=state||jsonb_build_object('extraLife',true); end if;
 return state;
end; $$;

-- Catalog (item 3): one paused annual offer per personal plan through the
-- official RPC, then activated (C-Level approval binding) with the C-Level
-- who approved the monthly plans as the actor, at the owner's request.
-- Anything missing or refused leaves the offers paused (or absent) and the
-- migration goes on; the portal never sells an offer that is not approved.
create function private.eva_patient_plan_annual_catalog_seed(p_empresa_id uuid,p_product_id uuid)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid; plan record; created jsonb; offer uuid; result jsonb:='[]'::jsonb; prior_claims text;
begin
 if not exists(select 1 from public.eva_products where id=p_product_id and code='MOBIMEDICAL') then
  return jsonb_build_object('seeded',false,'reason','product_missing'); end if;
 select t.approved_by into actor from private.eva_patient_plan_offer_terms t
 where t.empresa_id=p_empresa_id and t.product_id=p_product_id and t.plan_code in ('INDIVIDUAL','DUAL','FAMILY')
  and t.offer_id=private.eva_patient_plan_current_offer_id(t.empresa_id,t.product_id,t.plan_code)
  and private.eva_finance_sale_actor_allowed(p_empresa_id,t.approved_by,true)
 order by t.approved_at desc limit 1;
 if actor is null then return jsonb_build_object('seeded',false,'reason','approving_actor_missing'); end if;
 prior_claims:=current_setting('request.jwt.claims',true);
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 for plan in select x.code,x.name,x.monthly from (values
   ('INDIVIDUAL','Individual Anual',3990::bigint),('DUAL','Duplo Anual',5990),('FAMILY','Familiar Anual',8990),
   ('FAMILY_PLUS_1','Familiar + 1 pessoa Anual',10890),('FAMILY_PLUS_2','Familiar + 2 pessoas Anual',12790)) x(code,name,monthly)
 loop
  select a.offer_id into offer from private.eva_patient_plan_annual_offers a where a.empresa_id=p_empresa_id and a.product_id=p_product_id and a.plan_code=plan.code;
  if offer is null then
   created:=public.eva_finance_mobimedical_offer_upsert(p_empresa_id,actor,null,
    'MobiMedical '||plan.name||' (12 meses à vista, 20% de desconto)',private.eva_patient_plan_annual_cents(plan.monthly)::integer,'annual',
    'eva-patient-plan-annual-offer:'||lower(plan.code),'Plano anual com 20% de desconto (pedido do dono, 24/10/2026)');
   offer:=(created->>'offerId')::uuid;
   insert into private.eva_patient_plan_annual_offers(empresa_id,product_id,plan_code,offer_id) values(p_empresa_id,p_product_id,plan.code,offer);
  end if;
  if private.eva_patient_plan_annual_offer_id(p_empresa_id,p_product_id,plan.code,plan.monthly) is null then
   perform public.eva_finance_mobimedical_offer_activate(p_empresa_id,actor,offer,'mobimedical-annual-20261024',
    'eva-patient-plan-annual-activate:'||lower(plan.code),'Plano anual com 20% de desconto aprovado pelo dono em 24/10/2026');
  end if;
  result:=result||jsonb_build_array(jsonb_build_object('planCode',plan.code,'offerId',offer));
 end loop;
 perform set_config('request.jwt.claims',coalesce(prior_claims,''),true);
 return jsonb_build_object('seeded',true,'actor',actor,'offers',result);
end; $$;
revoke all on function private.eva_patient_plan_annual_catalog_seed(uuid,uuid) from public,anon,authenticated,service_role;

do $$
declare r jsonb;
begin
 if exists(select 1 from public.crm_empresas where id='8669ed16-61bf-41e1-a95a-35d27ea2972e')
  and exists(select 1 from public.eva_products where id='60b8234a-cc43-4976-81ed-2919b3fde541') then
  begin
   r:=private.eva_patient_plan_annual_catalog_seed('8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541');
   raise notice 'patient plan annual catalog: %',r;
  exception when others then
   raise notice 'patient plan annual catalog not seeded (%): the C-Level activates the annual offers from the plans screen',sqlerrm;
  end;
 end if;
end $$;

notify pgrst,'reload schema';
commit;
