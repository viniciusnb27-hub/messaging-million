-- Reconstructed finance baseline for the production migration version.
-- The original production history was repaired without stored statements; this
-- file composes the audited wallet foundation before the lifecycle definitions.

-- EVA internal wallets and commission releases.
-- No banking transfer is performed here. A confirmed payment may create only a
-- pending internal entitlement; a master or C-Level must explicitly release it.

alter table public.eva_finance_commission_rules
  add column if not exists calculation_basis text not null default 'gross_receivable',
  add column if not exists payout_installments integer not null default 3,
  add column if not exists requires_c_level_approval boolean not null default true,
  add column if not exists direct_seller_payment boolean not null default false;

do $$
begin
  alter table public.eva_finance_commission_rules
    add constraint eva_finance_commission_rules_basis_chk
    check (calculation_basis in ('gross_receivable', 'net_profit'));
exception when duplicate_object then null;
end;
$$;

do $$
begin
  alter table public.eva_finance_commission_rules
    add constraint eva_finance_commission_rules_installments_chk
    check (payout_installments between 1 and 36);
exception when duplicate_object then null;
end;
$$;

alter table public.eva_finance_commissions
  alter column status set default 'pending';

create table if not exists public.eva_finance_franchise_programs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  franchise_user_id uuid not null references public.profiles(id) on delete restrict,
  model text not null check (model in ('fixed_200_percent', 'net_profit_30_percent')),
  rate_bps integer not null check (rate_bps between 0 and 30000),
  payout_installments integer not null default 6 check (payout_installments between 1 and 36),
  direct_seller_payment boolean not null default true,
  requires_c_level_approval boolean not null default true,
  active boolean not null default true,
  active_from date not null default current_date,
  active_until date,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (active_until is null or active_until >= active_from)
);

create unique index if not exists eva_finance_franchise_programs_active_user_idx
  on public.eva_finance_franchise_programs (empresa_id, franchise_user_id)
  where active;

create table if not exists public.eva_finance_wallet_entries (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  beneficiary_user_id uuid not null references public.profiles(id) on delete restrict,
  commission_id uuid unique references public.eva_finance_commissions(id) on delete restrict,
  source_payment_id uuid references public.eva_finance_payments(id) on delete restrict,
  entry_kind text not null default 'commission'
    check (entry_kind in ('commission', 'adjustment', 'reversal', 'withdrawal')),
  amount_cents bigint not null check (amount_cents <> 0),
  sequence_number integer not null default 1 check (sequence_number > 0),
  sequence_total integer not null default 1 check (sequence_total > 0 and sequence_number <= sequence_total),
  status text not null default 'pending_approval'
    check (status in ('pending_approval', 'available', 'withdrawn', 'reversed', 'rejected')),
  approval_reason text,
  approved_by uuid references public.profiles(id) on delete set null,
  approved_at timestamptz,
  available_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists eva_finance_wallet_entries_beneficiary_idx
  on public.eva_finance_wallet_entries (empresa_id, beneficiary_user_id, status, created_at desc);
create index if not exists eva_finance_wallet_entries_payment_idx
  on public.eva_finance_wallet_entries (source_payment_id) where source_payment_id is not null;

create or replace function private.eva_finance_is_c_level(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1
      from public.crm_empresa_members m
     where m.empresa_id = p_empresa_id
       and m.user_id = (select auth.uid())
       and m.active
       and (
         m.role in ('master', 'c_level')
         or (
           m.role = 'admin'
           and coalesce(m.permissions, '{}'::jsonb) @> '{"financialGovernance":true}'::jsonb
         )
       )
  );
$$;

revoke all on function private.eva_finance_is_c_level(uuid) from public;
grant execute on function private.eva_finance_is_c_level(uuid) to authenticated;

create or replace function private.eva_finance_create_wallet_entry_from_commission()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if new.status in ('pending', 'available') then
    insert into public.eva_finance_wallet_entries (
      empresa_id, beneficiary_user_id, commission_id, source_payment_id,
      amount_cents, sequence_number, sequence_total, status
    )
    values (
      new.empresa_id, new.beneficiary_user_id, new.id, new.payment_id,
      new.amount_cents, new.installment_sequence,
      coalesce((select r.payout_installments from public.eva_finance_commission_rules r where r.id = new.rule_id), 1),
      'pending_approval'
    )
    on conflict (commission_id) do nothing;
  end if;
  return new;
end;
$$;

drop trigger if exists eva_finance_commission_wallet_entry on public.eva_finance_commissions;
create trigger eva_finance_commission_wallet_entry
after insert on public.eva_finance_commissions
for each row execute function private.eva_finance_create_wallet_entry_from_commission();

create or replace function public.eva_finance_release_wallet_entry(
  p_entry_id uuid,
  p_reason text
)
returns public.eva_finance_wallet_entries
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_entry public.eva_finance_wallet_entries;
begin
  select * into v_entry
    from public.eva_finance_wallet_entries
   where id = p_entry_id
   for update;

  if not found then
    raise exception 'Lancamento financeiro nao encontrado';
  end if;
  if not private.eva_finance_is_c_level(v_entry.empresa_id) then
    raise exception 'Apenas Master ou C-Level pode liberar saldo';
  end if;
  if v_entry.status <> 'pending_approval' then
    raise exception 'Somente lancamentos pendentes podem ser liberados';
  end if;
  if nullif(trim(coalesce(p_reason, '')), '') is null then
    raise exception 'Informe a justificativa da liberacao';
  end if;

  update public.eva_finance_wallet_entries
     set status = 'available', approval_reason = trim(p_reason),
         approved_by = (select auth.uid()), approved_at = now(),
         available_at = now(), updated_at = now()
   where id = v_entry.id
   returning * into v_entry;

  insert into public.eva_finance_audit_events (
    empresa_id, actor_user_id, event_type, entity_type, entity_id, reason, after_data
  ) values (
    v_entry.empresa_id, (select auth.uid()), 'wallet.entry.released',
    'wallet_entry', v_entry.id, trim(p_reason),
    jsonb_build_object('amount_cents', v_entry.amount_cents, 'beneficiary_user_id', v_entry.beneficiary_user_id)
  );
  return v_entry;
end;
$$;

revoke all on function public.eva_finance_release_wallet_entry(uuid, text) from public;
grant execute on function public.eva_finance_release_wallet_entry(uuid, text) to authenticated;

alter table public.eva_finance_franchise_programs enable row level security;
alter table public.eva_finance_wallet_entries enable row level security;

create policy eva_finance_franchise_programs_read on public.eva_finance_franchise_programs
  for select to authenticated
  using (private.eva_finance_can_access(empresa_id, false));
create policy eva_finance_franchise_programs_write on public.eva_finance_franchise_programs
  for all to authenticated
  using (private.eva_finance_is_c_level(empresa_id))
  with check (private.eva_finance_is_c_level(empresa_id));

create policy eva_finance_wallet_entries_c_level_read on public.eva_finance_wallet_entries
  for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));
create policy eva_finance_wallet_entries_own_read on public.eva_finance_wallet_entries
  for select to authenticated
  using (private.eva_finance_can_view_own_commission(empresa_id, beneficiary_user_id));

revoke all on public.eva_finance_wallet_entries from anon, authenticated;
grant select on public.eva_finance_wallet_entries to authenticated;
grant select, insert, update, delete on public.eva_finance_franchise_programs to authenticated;

comment on table public.eva_finance_wallet_entries is
  'Internal EVA balance only. No bank or gateway payout is represented by this table.';

-- Finance governance: operational finance is restricted to Master and C-Level.
-- Other roles can only read their own balance through the policy above.
drop policy if exists eva_finance_commissions_write on public.eva_finance_commissions;
create policy eva_finance_commissions_write on public.eva_finance_commissions
  for all to authenticated
  using (private.eva_finance_is_c_level(empresa_id))
  with check (private.eva_finance_is_c_level(empresa_id));

drop policy if exists eva_finance_write on public.eva_finance_commission_rules;
create policy eva_finance_commission_rules_write_c_level on public.eva_finance_commission_rules
  for all to authenticated
  using (private.eva_finance_is_c_level(empresa_id))
  with check (private.eva_finance_is_c_level(empresa_id));

-- Seed the current MobiMedical clinical catalogue into EVA Finance.
-- Production already recorded this seed after the Mobi tenant existed. In a
-- clean schema, skip every tenant-bound row instead of fabricating a company.
-- The only possible persisted gateway mode remains disabled.
insert into public.eva_finance_settings (empresa_id, gateway_mode, legacy_source)
select '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid, 'disabled', 'gestor_clinica_catalog'
where exists (select 1 from public.crm_empresas where id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid)
on conflict (empresa_id) do nothing;

-- Initial rules approved for the MobiMedical pilot. They remain editable only
-- by the three financial approvers through the EVA configuration screen.
insert into public.eva_finance_commission_rules (
  empresa_id, beneficiary_role, rate_bps, recurring_months, calculation_basis,
  payout_installments, requires_c_level_approval, direct_seller_payment, active
)
select '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid,
       'seller', 10000, 3, 'gross_receivable', 3, true, true, true
where exists (select 1 from public.crm_empresas where id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid)
  and not exists (
    select 1 from public.eva_finance_commission_rules
     where empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
       and beneficiary_role = 'seller' and active
  );

insert into public.eva_finance_commission_rules (
  empresa_id, beneficiary_role, rate_bps, recurring_months, calculation_basis,
  payout_installments, requires_c_level_approval, direct_seller_payment, active
)
select '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid,
       'franchise', 20000, 6, 'gross_receivable', 6, true, false, true
where exists (select 1 from public.crm_empresas where id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid)
  and not exists (
    select 1 from public.eva_finance_commission_rules
     where empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
       and beneficiary_role = 'franchise' and active
  );

with mobi as (
  select id from public.crm_empresas where id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
), catalog (legacy_id, name, amount_cents) as (
  values
    ('pa_individual', 'P.A. Individual', 3990::bigint),
    ('pa_duplo', 'P.A. Duplo', 5990::bigint),
    ('pa_familiar', 'P.A. Familiar', 9990::bigint),
    ('nr1_saude_mental', 'NR-1 Saude Mental', 2990::bigint),
    ('pa_nr1', 'P.A. + NR-1', 4990::bigint),
    ('consulta_medica', 'Consulta medica', 14990::bigint),
    ('psicologo', 'Psicologo', 9900::bigint),
    ('nutricionista', 'Nutricionista', 9900::bigint)
)
insert into public.eva_finance_offers (
  empresa_id, name, billing_interval, amount_cents, active, legacy_source, legacy_id
)
select mobi.id, catalog.name, 'monthly', catalog.amount_cents, true,
       'gestor_clinica_catalog', catalog.legacy_id
  from mobi cross join catalog
 where not exists (
   select 1 from public.eva_finance_offers existing
    where existing.empresa_id = mobi.id
      and existing.legacy_source = 'gestor_clinica_catalog'
      and existing.legacy_id = catalog.legacy_id
 );

-- EVA Finance: internal contract-to-wallet lifecycle.
-- This migration deliberately does not create external charges, bank transfers or
-- gateway credentials. It records only internal entitlements after a trusted,
-- idempotent payment confirmation.

create or replace function private.eva_finance_can_access(
  p_empresa_id uuid,
  p_write boolean default false
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1
    from public.crm_empresa_members membership
    where membership.empresa_id = p_empresa_id
      and membership.user_id = (select auth.uid())
      and membership.active
      and (
        membership.role = 'admin'
        or coalesce((membership.permissions ->> 'eva_finance')::boolean, false)
        or (
          not p_write
          and coalesce((membership.permissions ->> 'eva_finance_read')::boolean, false)
        )
      )
  );
$$;

create or replace function private.eva_finance_is_c_level(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1
    from public.crm_empresa_members membership
    where membership.empresa_id = p_empresa_id
      and membership.user_id = (select auth.uid())
      and membership.active
      and membership.role = 'admin'
      and coalesce(membership.permissions, '{}'::jsonb)
        @> '{"financialGovernance": true}'::jsonb
  );
$$;

alter table public.eva_finance_contracts
  add column if not exists billing_interval text not null default 'monthly',
  add column if not exists payment_terms text not null default 'recurring',
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancellation_reason text,
  add column if not exists activated_at timestamptz;

do $$
begin
  alter table public.eva_finance_contracts
    add constraint eva_finance_contracts_billing_interval_chk
    check (billing_interval in ('one_time', 'monthly', 'annual'));
exception when duplicate_object then null;
end;
$$;

do $$
begin
  alter table public.eva_finance_contracts
    add constraint eva_finance_contracts_payment_terms_chk
    check (payment_terms in ('recurring', 'upfront', 'manual_internal'));
exception when duplicate_object then null;
end;
$$;

create table if not exists public.eva_finance_contract_items (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  offer_id uuid references public.eva_finance_offers(id) on delete set null,
  description text not null,
  quantity integer not null default 1 check (quantity > 0),
  unit_amount_cents bigint not null check (unit_amount_cents >= 0),
  total_amount_cents bigint not null check (total_amount_cents >= 0),
  tax_rate_bps integer not null default 0 check (tax_rate_bps between 0 and 10000),
  source_key text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (total_amount_cents = quantity * unit_amount_cents)
);

create index if not exists eva_finance_contract_items_contract_idx
  on public.eva_finance_contract_items (empresa_id, contract_id);

create table if not exists public.eva_finance_sales_allocations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  beneficiary_user_id uuid not null references public.profiles(id) on delete restrict,
  beneficiary_role text not null check (beneficiary_role in ('seller', 'supervisor', 'franchise')),
  commission_rule_id uuid references public.eva_finance_commission_rules(id) on delete set null,
  calculation_basis text not null check (calculation_basis in ('gross_receivable', 'net_profit')),
  rate_bps integer not null check (rate_bps between 0 and 30000),
  payout_installments integer not null check (payout_installments between 1 and 36),
  total_entitlement_cents bigint not null check (total_entitlement_cents >= 0),
  direct_seller_payment boolean not null default false,
  active boolean not null default true,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (contract_id, beneficiary_user_id, beneficiary_role)
);

create index if not exists eva_finance_sales_allocations_contract_idx
  on public.eva_finance_sales_allocations (empresa_id, contract_id, active);

create or replace function private.eva_finance_validate_contract_scope()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_contract_empresa uuid;
  v_offer_empresa uuid;
begin
  select empresa_id into v_contract_empresa from public.eva_finance_contracts where id = new.contract_id;
  if v_contract_empresa is null or v_contract_empresa <> new.empresa_id then
    raise exception 'Contrato deve pertencer à mesma empresa';
  end if;
  if tg_table_name = 'eva_finance_contract_items' and new.offer_id is not null then
    select empresa_id into v_offer_empresa from public.eva_finance_offers where id = new.offer_id;
    if v_offer_empresa is null or v_offer_empresa <> new.empresa_id then
      raise exception 'Oferta deve pertencer à mesma empresa';
    end if;
  end if;
  if tg_table_name = 'eva_finance_sales_allocations' and not exists (
    select 1 from public.crm_empresa_members membership
    where membership.empresa_id = new.empresa_id
      and membership.user_id = new.beneficiary_user_id
      and membership.active
  ) then
    raise exception 'Beneficiário não possui acesso ativo à empresa';
  end if;
  return new;
end;
$$;

drop trigger if exists eva_finance_contract_items_scope on public.eva_finance_contract_items;
create trigger eva_finance_contract_items_scope
before insert or update on public.eva_finance_contract_items
for each row execute function private.eva_finance_validate_contract_scope();
drop trigger if exists eva_finance_sales_allocations_scope on public.eva_finance_sales_allocations;
create trigger eva_finance_sales_allocations_scope
before insert or update on public.eva_finance_sales_allocations
for each row execute function private.eva_finance_validate_contract_scope();

alter table public.eva_finance_payments
  add column if not exists confirmation_key text,
  add column if not exists reversed_at timestamptz,
  add column if not exists reversal_reason text,
  add column if not exists confirmed_by uuid references public.profiles(id) on delete set null;

create unique index if not exists eva_finance_payments_confirmation_key_idx
  on public.eva_finance_payments (empresa_id, confirmation_key)
  where confirmation_key is not null;

alter table public.eva_finance_receivables
  add column if not exists source_contract_id uuid references public.eva_finance_contracts(id) on delete restrict,
  add column if not exists reversed_at timestamptz,
  add column if not exists reversal_reason text;

alter table public.eva_finance_payouts
  add column if not exists wallet_entry_id uuid references public.eva_finance_wallet_entries(id) on delete restrict,
  add column if not exists approved_by uuid references public.profiles(id) on delete set null,
  add column if not exists approved_at timestamptz,
  add column if not exists rejection_reason text;

create unique index if not exists eva_finance_payouts_wallet_entry_idx
  on public.eva_finance_payouts (wallet_entry_id)
  where wallet_entry_id is not null and status in ('requested', 'approved', 'paid');

alter table public.eva_finance_contract_items enable row level security;
alter table public.eva_finance_sales_allocations enable row level security;

drop policy if exists eva_finance_contract_items_c_level_read
  on public.eva_finance_contract_items;
drop policy if exists eva_finance_contract_items_c_level_write
  on public.eva_finance_contract_items;
drop policy if exists eva_finance_sales_allocations_c_level_read
  on public.eva_finance_sales_allocations;
drop policy if exists eva_finance_sales_allocations_c_level_write
  on public.eva_finance_sales_allocations;

create policy eva_finance_contract_items_c_level_read
  on public.eva_finance_contract_items for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));
create policy eva_finance_contract_items_c_level_write
  on public.eva_finance_contract_items for all to authenticated
  using (private.eva_finance_is_c_level(empresa_id))
  with check (private.eva_finance_is_c_level(empresa_id));
create policy eva_finance_sales_allocations_c_level_read
  on public.eva_finance_sales_allocations for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));
create policy eva_finance_sales_allocations_c_level_write
  on public.eva_finance_sales_allocations for all to authenticated
  using (private.eva_finance_is_c_level(empresa_id))
  with check (private.eva_finance_is_c_level(empresa_id));

revoke all on public.eva_finance_contract_items, public.eva_finance_sales_allocations from anon;
grant select, insert, update, delete on public.eva_finance_contract_items, public.eva_finance_sales_allocations to authenticated;

create or replace function private.eva_finance_audit(
  p_empresa_id uuid,
  p_event_type text,
  p_entity_type text,
  p_entity_id uuid,
  p_reason text,
  p_before jsonb default null,
  p_after jsonb default null
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  insert into public.eva_finance_audit_events (
    empresa_id, actor_user_id, event_type, entity_type, entity_id, reason, before_data, after_data
  ) values (
    p_empresa_id, (select auth.uid()), p_event_type, p_entity_type, p_entity_id,
    nullif(trim(coalesce(p_reason, '')), ''), p_before, p_after
  );
end;
$$;

create or replace function public.eva_finance_allocate_contract_sale(
  p_contract_id uuid,
  p_beneficiary_user_id uuid,
  p_beneficiary_role text,
  p_reason text
)
returns public.eva_finance_sales_allocations
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_contract public.eva_finance_contracts;
  v_rule public.eva_finance_commission_rules;
  v_allocation public.eva_finance_sales_allocations;
  v_total bigint;
begin
  select * into v_contract from public.eva_finance_contracts where id = p_contract_id for update;
  if not found then raise exception 'Contrato não encontrado'; end if;
  if not private.eva_finance_is_c_level(v_contract.empresa_id) then
    raise exception 'Apenas C-Level pode definir alocações da venda';
  end if;
  if p_beneficiary_role not in ('seller', 'supervisor', 'franchise') then
    raise exception 'Papel de beneficiário inválido';
  end if;
  if v_contract.status not in ('draft', 'active') then
    raise exception 'Contrato não está apto para alocação';
  end if;
  if nullif(trim(coalesce(p_reason, '')), '') is null then
    raise exception 'Informe a justificativa da alocação';
  end if;
  if not exists (
    select 1 from public.crm_empresa_members membership
    where membership.empresa_id = v_contract.empresa_id
      and membership.user_id = p_beneficiary_user_id
      and membership.active
  ) then
    raise exception 'Beneficiário não possui acesso ativo à empresa';
  end if;

  select * into v_rule
  from public.eva_finance_commission_rules rule
  where rule.empresa_id = v_contract.empresa_id
    and rule.beneficiary_role = p_beneficiary_role
    and rule.active
    and rule.active_from <= current_date
    and (rule.active_until is null or rule.active_until >= current_date)
  order by rule.active_from desc, rule.created_at desc
  limit 1;
  if not found then
    raise exception 'Não existe regra ativa para o papel %', p_beneficiary_role;
  end if;
  if v_rule.calculation_basis = 'net_profit' then
    raise exception 'Regra por lucro líquido exige DRE concluída e não pode ser calculada automaticamente';
  end if;

  v_total := round(v_contract.gross_amount_cents * v_rule.rate_bps / 10000.0)::bigint;
  insert into public.eva_finance_sales_allocations (
    empresa_id, contract_id, beneficiary_user_id, beneficiary_role, commission_rule_id,
    calculation_basis, rate_bps, payout_installments, total_entitlement_cents,
    direct_seller_payment, created_by
  ) values (
    v_contract.empresa_id, v_contract.id, p_beneficiary_user_id, p_beneficiary_role, v_rule.id,
    v_rule.calculation_basis, v_rule.rate_bps, v_rule.payout_installments, v_total,
    v_rule.direct_seller_payment, (select auth.uid())
  ) on conflict (contract_id, beneficiary_user_id, beneficiary_role)
  do update set
    commission_rule_id = excluded.commission_rule_id,
    calculation_basis = excluded.calculation_basis,
    rate_bps = excluded.rate_bps,
    payout_installments = excluded.payout_installments,
    total_entitlement_cents = excluded.total_entitlement_cents,
    direct_seller_payment = excluded.direct_seller_payment,
    active = true,
    updated_at = now()
  returning * into v_allocation;

  perform private.eva_finance_audit(
    v_contract.empresa_id, 'sale.allocation.created', 'sales_allocation', v_allocation.id, p_reason,
    null, jsonb_build_object('contract_id', v_contract.id, 'beneficiary_user_id', p_beneficiary_user_id,
      'role', p_beneficiary_role, 'rate_bps', v_rule.rate_bps, 'total_entitlement_cents', v_total,
      'payout_installments', v_rule.payout_installments)
  );
  return v_allocation;
end;
$$;

create or replace function public.eva_finance_allocate_contract_franchise_profit_share(
  p_contract_id uuid,
  p_franchise_user_id uuid,
  p_net_profit_cents bigint,
  p_reason text
)
returns public.eva_finance_sales_allocations
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_contract public.eva_finance_contracts;
  v_program public.eva_finance_franchise_programs;
  v_allocation public.eva_finance_sales_allocations;
  v_total bigint;
begin
  select * into v_contract from public.eva_finance_contracts where id = p_contract_id for update;
  if not found then raise exception 'Contrato não encontrado'; end if;
  if not private.eva_finance_is_c_level(v_contract.empresa_id) then
    raise exception 'Apenas C-Level pode registrar participação por lucro';
  end if;
  if p_net_profit_cents < 0 then
    raise exception 'Lucro líquido não pode ser negativo';
  end if;
  if nullif(trim(coalesce(p_reason, '')), '') is null then
    raise exception 'Informe a origem e a justificativa do lucro líquido';
  end if;
  select * into v_program
  from public.eva_finance_franchise_programs program
  where program.empresa_id = v_contract.empresa_id
    and program.franchise_user_id = p_franchise_user_id
    and program.active
    and program.model = 'net_profit_30_percent'
    and program.active_from <= current_date
    and (program.active_until is null or program.active_until >= current_date)
  order by program.active_from desc, program.created_at desc
  limit 1;
  if not found then
    raise exception 'Franquia não possui programa ativo de participação por lucro';
  end if;
  if not exists (
    select 1 from public.crm_empresa_members membership
    where membership.empresa_id = v_contract.empresa_id
      and membership.user_id = p_franchise_user_id
      and membership.active
  ) then
    raise exception 'Franquia não possui acesso ativo à empresa';
  end if;

  v_total := round(p_net_profit_cents * v_program.rate_bps / 10000.0)::bigint;
  insert into public.eva_finance_sales_allocations (
    empresa_id, contract_id, beneficiary_user_id, beneficiary_role, calculation_basis,
    rate_bps, payout_installments, total_entitlement_cents, direct_seller_payment, created_by
  ) values (
    v_contract.empresa_id, v_contract.id, p_franchise_user_id, 'franchise', 'net_profit',
    v_program.rate_bps, v_program.payout_installments, v_total, v_program.direct_seller_payment,
    (select auth.uid())
  ) on conflict (contract_id, beneficiary_user_id, beneficiary_role)
  do update set
    commission_rule_id = null,
    calculation_basis = excluded.calculation_basis,
    rate_bps = excluded.rate_bps,
    payout_installments = excluded.payout_installments,
    total_entitlement_cents = excluded.total_entitlement_cents,
    direct_seller_payment = excluded.direct_seller_payment,
    active = true,
    updated_at = now()
  returning * into v_allocation;

  perform private.eva_finance_audit(
    v_contract.empresa_id, 'franchise.profit_share.allocated', 'sales_allocation', v_allocation.id, p_reason,
    null, jsonb_build_object('contract_id', v_contract.id, 'net_profit_cents', p_net_profit_cents,
      'rate_bps', v_program.rate_bps, 'total_entitlement_cents', v_total)
  );
  return v_allocation;
end;
$$;

create or replace function public.eva_finance_confirm_internal_payment(
  p_empresa_id uuid,
  p_installment_id uuid,
  p_confirmation_key text,
  p_amount_cents bigint,
  p_paid_at timestamptz default now(),
  p_reason text default null
)
returns public.eva_finance_payments
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_installment public.eva_finance_installments;
  v_contract public.eva_finance_contracts;
  v_payment public.eva_finance_payments;
  v_sequence integer;
  v_allocation public.eva_finance_sales_allocations;
  v_previous_allocated bigint;
  v_commission_amount bigint;
  v_tax_amount bigint;
begin
  if not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'Apenas C-Level pode confirmar recebimentos internos';
  end if;
  if nullif(trim(coalesce(p_confirmation_key, '')), '') is null then
    raise exception 'Informe uma chave idempotente de confirmação';
  end if;
  if p_amount_cents <= 0 then
    raise exception 'O valor confirmado deve ser maior que zero';
  end if;

  select * into v_installment
  from public.eva_finance_installments
  where id = p_installment_id and empresa_id = p_empresa_id
  for update;
  if not found then
    raise exception 'Parcela não encontrada nesta empresa';
  end if;
  if v_installment.status in ('cancelled', 'refunded') then
    raise exception 'Parcela não pode ser confirmada no estado %', v_installment.status;
  end if;
  if p_amount_cents <> v_installment.amount_cents then
    raise exception 'Valor confirmado diverge da parcela';
  end if;

  select * into v_payment
  from public.eva_finance_payments
  where empresa_id = p_empresa_id and confirmation_key = trim(p_confirmation_key);
  if found then
    if v_payment.installment_id <> p_installment_id or v_payment.amount_cents <> p_amount_cents then
      raise exception 'Chave idempotente já pertence a outra confirmação';
    end if;
    return v_payment;
  end if;

  select * into v_contract from public.eva_finance_contracts where id = v_installment.contract_id;
  if not found or v_contract.status not in ('active', 'completed') then
    raise exception 'Contrato não está apto para recebimento';
  end if;

  insert into public.eva_finance_payments (
    empresa_id, installment_id, provider, provider_payment_id, confirmation_key,
    status, amount_cents, paid_at, confirmed_by
  ) values (
    p_empresa_id, p_installment_id, 'internal_eva', trim(p_confirmation_key), trim(p_confirmation_key),
    'confirmed', p_amount_cents, coalesce(p_paid_at, now()), (select auth.uid())
  ) returning * into v_payment;

  update public.eva_finance_installments
     set status = 'paid', updated_at = now()
   where id = v_installment.id;

  select count(*)::integer into v_sequence
  from public.eva_finance_payments payment
  join public.eva_finance_installments installment on installment.id = payment.installment_id
  where payment.empresa_id = p_empresa_id
    and installment.contract_id = v_contract.id
    and payment.status = 'confirmed';

  select round(v_payment.amount_cents * settings.tax_rate_bps / 10000.0)::bigint into v_tax_amount
  from public.eva_finance_settings settings
  where settings.empresa_id = p_empresa_id;
  v_tax_amount := coalesce(v_tax_amount, 0);

  insert into public.eva_finance_receivables (
    empresa_id, payment_id, source_contract_id, gross_amount_cents, tax_amount_cents,
    net_amount_cents, status, available_at
  ) values (
    p_empresa_id, v_payment.id, v_contract.id, v_payment.amount_cents, v_tax_amount,
    v_payment.amount_cents - v_tax_amount, 'available', now()
  ) on conflict (payment_id) do nothing;

  for v_allocation in
    select * from public.eva_finance_sales_allocations
     where empresa_id = p_empresa_id and contract_id = v_contract.id and active
  loop
    if v_sequence <= v_allocation.payout_installments then
      select coalesce(sum(commission.amount_cents), 0) into v_previous_allocated
      from public.eva_finance_commissions commission
      join public.eva_finance_payments prior_payment on prior_payment.id = commission.payment_id
      where commission.empresa_id = p_empresa_id
        and commission.beneficiary_user_id = v_allocation.beneficiary_user_id
        and commission.beneficiary_role = v_allocation.beneficiary_role
        and prior_payment.installment_id in (
          select id from public.eva_finance_installments where contract_id = v_contract.id
        )
        and commission.status <> 'reversed';

      if v_sequence = v_allocation.payout_installments then
        v_commission_amount := greatest(v_allocation.total_entitlement_cents - v_previous_allocated, 0);
      else
        v_commission_amount := v_allocation.total_entitlement_cents / v_allocation.payout_installments;
      end if;

      insert into public.eva_finance_commissions (
        empresa_id, payment_id, beneficiary_user_id, beneficiary_role, installment_sequence,
        amount_cents, status, rule_id, adjustment_reason
      ) values (
        p_empresa_id, v_payment.id, v_allocation.beneficiary_user_id, v_allocation.beneficiary_role,
        v_sequence, v_commission_amount, 'pending', v_allocation.commission_rule_id,
        case when v_allocation.direct_seller_payment then 'Saldo interno EVA - pagamento direto ao vendedor' else 'Saldo interno EVA - repasse de franquia' end
      ) on conflict (payment_id, beneficiary_user_id, beneficiary_role, installment_sequence) do nothing;
    end if;
  end loop;

  perform private.eva_finance_audit(
    p_empresa_id, 'payment.confirmed.internal', 'payment', v_payment.id, p_reason,
    null, jsonb_build_object('installment_id', p_installment_id, 'amount_cents', p_amount_cents, 'confirmation_key', trim(p_confirmation_key))
  );
  return v_payment;
end;
$$;

create or replace function public.eva_finance_reverse_internal_payment(
  p_payment_id uuid,
  p_reason text
)
returns public.eva_finance_payments
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_payment public.eva_finance_payments;
begin
  select * into v_payment from public.eva_finance_payments where id = p_payment_id for update;
  if not found then raise exception 'Pagamento não encontrado'; end if;
  if not private.eva_finance_is_c_level(v_payment.empresa_id) then
    raise exception 'Apenas C-Level pode reverter recebimentos internos';
  end if;
  if v_payment.provider <> 'internal_eva' then
    raise exception 'Esta rotina só reverte confirmações internas EVA';
  end if;
  if v_payment.status <> 'confirmed' then
    raise exception 'Somente pagamento confirmado pode ser revertido';
  end if;
  if nullif(trim(coalesce(p_reason, '')), '') is null then
    raise exception 'Informe a justificativa da reversão';
  end if;

  update public.eva_finance_payments
     set status = 'refunded', reversed_at = now(), reversal_reason = trim(p_reason), updated_at = now()
   where id = v_payment.id returning * into v_payment;
  update public.eva_finance_installments
     set status = 'refunded', updated_at = now()
   where id = v_payment.installment_id;
  update public.eva_finance_receivables
     set status = 'reversed', reversed_at = now(), reversal_reason = trim(p_reason), updated_at = now()
   where payment_id = v_payment.id and status <> 'reversed';
  update public.eva_finance_commissions
     set status = 'reversed', adjustment_reason = trim(p_reason), updated_at = now()
   where payment_id = v_payment.id and status <> 'reversed';
  update public.eva_finance_wallet_entries
     set status = 'reversed', approval_reason = trim(p_reason), updated_at = now()
   where source_payment_id = v_payment.id and status in ('pending_approval', 'available');

  perform private.eva_finance_audit(
    v_payment.empresa_id, 'payment.reversed.internal', 'payment', v_payment.id, p_reason,
    jsonb_build_object('status', 'confirmed'), jsonb_build_object('status', 'refunded')
  );
  return v_payment;
end;
$$;

revoke all on function public.eva_finance_confirm_internal_payment(uuid, uuid, text, bigint, timestamptz, text) from public;
grant execute on function public.eva_finance_confirm_internal_payment(uuid, uuid, text, bigint, timestamptz, text) to authenticated;
revoke all on function public.eva_finance_reverse_internal_payment(uuid, text) from public;
grant execute on function public.eva_finance_reverse_internal_payment(uuid, text) to authenticated;
revoke all on function public.eva_finance_allocate_contract_sale(uuid, uuid, text, text) from public;
grant execute on function public.eva_finance_allocate_contract_sale(uuid, uuid, text, text) to authenticated;
revoke all on function public.eva_finance_allocate_contract_franchise_profit_share(uuid, uuid, bigint, text) from public;
grant execute on function public.eva_finance_allocate_contract_franchise_profit_share(uuid, uuid, bigint, text) to authenticated;

-- Existing release action is approval-only. Keep it restricted and auditable;
-- it never initiates a banking transfer.
comment on function public.eva_finance_confirm_internal_payment(uuid, uuid, text, bigint, timestamptz, text) is
  'Internal-only confirmation for controlled tests and backoffice. No gateway or bank transfer.';
