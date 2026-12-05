-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610200230_luto_comissao.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente H30 / L30 (Cruzeiro do Sul): comissão recorrente e fechamento.
--
-- Antes desta migration:
--   * a comissão nascia só no 1º pagamento do item (G15, regra da 0009 em
--     commission_rules: FIXED ou % do 1º ciclo), uma por item de pedido;
--   * qualquer membro ativo lia todas as comissões e podia gravar regra de
--     comissão (commission_rules) e lote de pagamento direto pela API;
--   * não havia fechamento: o botão "Criar lote" da tela não fazia nada.
--
-- Configuração da comissão recorrente (valores pendentes do cliente). Fonte,
-- nesta ordem:
--   1. gestor.commission_plan_rules (nova): regra cadastrada pela tela, por
--      produto e com versão;
--   2. planRules.commission (gestor.plan_billing_rules, bloco da L4):
--        byProduct.<FUNERAL|TELEMEDICINE>: type (PERCENTAGE|FIXED),
--          basisPoints | fixedCents, base (ADHESION|MONTHLY|BOTH),
--          monthlyInstallmentsCount (obrigatório quando a base tem mensalidade);
--        effectiveFrom ("AAAA-MM-DD", obrigatório; campo novo, ver
--          config_necessario) e effectiveTo opcional;
--        payout.validationDays (dias até ficar elegível; 0 = no pagamento) ou
--          eligibility = ON_PAYMENT / EACH_PAYMENT_CONFIRMED (0 dia);
--        supervisor.enabled = true + supervisor.rule (mesma forma de byProduct);
--        reversal.onCancellationWithinDays e reversal.onDelinquencyWithinDays.
--   Valor PENDENTE_CLIENTE, texto, ausente ou fora da faixa = não configurado.
--   Sem regra configurada nada novo é gerado: continua só a comissão do 1º
--   pagamento da G15 (quando houver commission_rules ativa), como hoje.
--
-- Com regra configurada para o produto (na data do pagamento):
--   * cada mensalidade de plano paga (componente INSTALLMENT = adesão,
--     RECURRING_FEE = mensalidade) gera uma linha para o vendedor da venda
--     e, se houver regra de supervisor, outra para o supervisor dele
--     (sellers.supervisor_seller_id no momento do pagamento). Base do
--     percentual: valor da mensalidade (sem multa e juros, com desconto);
--     a mensalidade só paga comissão até o número de mensalidades da regra;
--   * elegível no pagamento ou X dias depois (AWAITING_ELIGIBILITY até lá; a
--     rotina MAKE_COMMISSIONS_ELIGIBLE já existente libera);
--   * a comissão do 1º pagamento da G15 não é gerada para o produto (a regra
--     nova já cobre o 1º ciclo), para não pagar duas vezes; e o item que já
--     recebeu essa comissão antes da regra nova não ganha a recorrente do 1º
--     ciclo. A regra vale pela data do pagamento de cada mensalidade
--     (effectiveFrom/effective_from), então mensalidade paga antes dela não gera;
--   * "atraso" para o estorno: mensalidade em aberto (OPEN, OVERDUE ou
--     PARTIALLY_PAID) depois do vencimento mais a tolerância do acordo, com
--     vencimento até N dias depois da ativação;
--   * estorno: cancelamento em até N dias da ativação (na hora, por gatilho) e
--     atraso em até N dias (rotina diária MAKE_COMMISSIONS_ELIGIBLE). Comissão
--     ainda não fechada vira REVERSED; comissão já aprovada ou paga ganha uma
--     linha negativa (desconto no próximo lote). O item estornado não gera
--     novas comissões (commission_item_reversals).
--
-- Fechamento em lotes (só financeiro: commission.write ou admin.full):
--   criar lote do período (comissões ELIGIBLE pela data de elegibilidade) →
--   aprovar → marcar como pago fora do sistema (data, referência, observação);
--   lote em rascunho ou aprovado pode ser cancelado (as comissões voltam).
--   Relatório por vendedor: gestor.commission_seller_report.
--   Tudo grava em audit_logs (source COMMISSION).
--
-- Quem vê (RLS em commission_entries e funções de leitura):
--   financeiro e administrador (commission.write/admin.full): tudo;
--   gestor comercial (team.write): tudo, só leitura (sugestão, confirmar);
--   supervisor: as próprias e as dos vendedores dele;
--   vendedor: só as próprias; demais membros: nada.
--   Escrita direta em commission_entries, commission_rules, lotes e itens fica
--   fechada para anon/authenticated: só os comandos abaixo e o service_role.
--
-- Celomar e demais empresas de veículos: não usam assinatura nem comissão de
-- plano; os comandos recusam empresa sem planos (gestor_private.tenant_uses_plan_jobs) e
-- gestor_private.make_commissions_eligible só faz o de antes para elas.

-- ---------------------------------------------------------------------------
-- 1. Estrutura
-- ---------------------------------------------------------------------------

create table if not exists gestor.commission_plan_rules (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  code citext not null,
  product_code text not null check (product_code in ('FUNERAL', 'TELEMEDICINE')),
  version integer not null check (version > 0),
  status text not null default 'ACTIVE' check (status in ('ACTIVE', 'RETIRED')),
  mode text not null check (mode in ('FIXED', 'PERCENTAGE')),
  basis_points integer check (basis_points is null or basis_points between 0 and 10000),
  fixed_amount_cents bigint check (fixed_amount_cents is null or fixed_amount_cents >= 0),
  charge_base text not null check (charge_base in ('ADHESION', 'MONTHLY', 'BOTH')),
  monthly_installments_count integer
    check (monthly_installments_count is null or monthly_installments_count between 1 and 600),
  eligibility_days integer not null default 0 check (eligibility_days between 0 and 365),
  supervisor_mode text check (supervisor_mode is null or supervisor_mode in ('FIXED', 'PERCENTAGE')),
  supervisor_basis_points integer
    check (supervisor_basis_points is null or supervisor_basis_points between 0 and 10000),
  supervisor_fixed_amount_cents bigint
    check (supervisor_fixed_amount_cents is null or supervisor_fixed_amount_cents >= 0),
  supervisor_charge_base text
    check (supervisor_charge_base is null or supervisor_charge_base in ('ADHESION', 'MONTHLY', 'BOTH')),
  supervisor_installments_count integer
    check (supervisor_installments_count is null or supervisor_installments_count between 1 and 600),
  reverse_on_cancel_within_days integer
    check (reverse_on_cancel_within_days is null or reverse_on_cancel_within_days between 0 and 3650),
  reverse_on_delinquency_within_days integer
    check (reverse_on_delinquency_within_days is null or reverse_on_delinquency_within_days between 0 and 3650),
  effective_from date not null,
  effective_to date,
  notes text check (notes is null or char_length(notes) <= 500),
  created_by uuid references gestor.profiles(id),
  retired_by uuid references gestor.profiles(id),
  retired_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code, version),
  check (
    (mode = 'FIXED' and fixed_amount_cents is not null and basis_points is null)
    or (mode = 'PERCENTAGE' and basis_points is not null and fixed_amount_cents is null)
  ),
  check (charge_base = 'ADHESION' or monthly_installments_count is not null),
  check (
    supervisor_mode is null
    or (
      supervisor_charge_base is not null
      and (supervisor_charge_base = 'ADHESION' or supervisor_installments_count is not null)
      and (
        (supervisor_mode = 'FIXED' and supervisor_fixed_amount_cents is not null and supervisor_basis_points is null)
        or (supervisor_mode = 'PERCENTAGE' and supervisor_basis_points is not null and supervisor_fixed_amount_cents is null)
      )
    )
  )
);

comment on table gestor.commission_plan_rules is
  'Regra de comissão recorrente por produto (H30). Valores do cliente pendentes; sem regra nada novo é gerado.';

create index if not exists commission_plan_rules_lookup_idx
  on gestor.commission_plan_rules(organization_id, product_code, status, effective_from);

drop trigger if exists commission_plan_rules_touch_updated_at on gestor.commission_plan_rules;
create trigger commission_plan_rules_touch_updated_at
before update on gestor.commission_plan_rules
for each row execute function gestor_private.touch_updated_at();

drop trigger if exists commission_plan_rules_audit on gestor.commission_plan_rules;
create trigger commission_plan_rules_audit
after insert or update or delete on gestor.commission_plan_rules
for each row execute function gestor_private.audit_row_change();

-- Item de pedido com comissão estornada (cancelamento ou atraso dentro do
-- prazo). Uma linha por item: serve de trava para não estornar de novo nem
-- gerar comissão nova depois do estorno.
create table if not exists gestor.commission_item_reversals (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  order_item_id uuid not null unique references gestor.order_items(id),
  subscription_id uuid references gestor.subscriptions(id),
  reason text not null check (reason in ('CANCELLED_WITHIN_DAYS', 'DELINQUENT_WITHIN_DAYS')),
  details jsonb not null default '{}'::jsonb,
  reversed_entries integer not null default 0,
  clawback_entries integer not null default 0,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now())
);

drop trigger if exists commission_item_reversals_audit on gestor.commission_item_reversals;
create trigger commission_item_reversals_audit
after insert or update or delete on gestor.commission_item_reversals
for each row execute function gestor_private.audit_row_change();

-- Lançamento de comissão: origem da mensalidade, beneficiário e fonte da regra.
alter table gestor.commission_entries alter column commission_rule_id drop not null;
alter table gestor.commission_entries
  add column if not exists receivable_obligation_id uuid references gestor.receivable_obligations(id),
  add column if not exists commission_plan_rule_id uuid references gestor.commission_plan_rules(id),
  add column if not exists beneficiary_role text not null default 'SELLER',
  add column if not exists origin_seller_id uuid references gestor.sellers(id),
  add column if not exists charge_kind text,
  add column if not exists installment_number integer,
  add column if not exists config_source text,
  add column if not exists reversed_at timestamptz;

alter table gestor.commission_entries
  add constraint commission_entries_beneficiary_role_check
  check (beneficiary_role in ('SELLER', 'SUPERVISOR'));
alter table gestor.commission_entries
  add constraint commission_entries_charge_kind_check
  check (charge_kind is null or charge_kind in ('ADHESION', 'MONTHLY'));
alter table gestor.commission_entries
  add constraint commission_entries_config_source_check
  check (config_source is null or config_source in ('COMMISSION_RULE', 'PLAN_RULES'));
-- A comissão antiga sempre tem commission_rule_id; a nova sempre tem a fonte.
alter table gestor.commission_entries
  add constraint commission_entries_rule_origin_check
  check (commission_rule_id is not null or config_source is not null);

comment on column gestor.commission_entries.beneficiary_role is
  'SELLER (vendedor da venda) ou SUPERVISOR (comissão do supervisor sobre a venda de origin_seller_id).';

-- O índice da 0005 continua valendo para a comissão antiga (sem mensalidade).
-- Uma mensalidade pode ser paga junto com outra pelo mesmo pagamento, então a
-- comissão recorrente tem o próprio índice: uma por mensalidade e beneficiário.
drop index if exists gestor.commission_one_positive_per_payment_idx;
create unique index commission_one_positive_per_payment_idx
  on gestor.commission_entries(seller_id, order_item_id, payment_transaction_id)
  where reversal_of_id is null and status <> 'CANCELLED' and receivable_obligation_id is null;
create unique index if not exists commission_one_per_obligation_idx
  on gestor.commission_entries(receivable_obligation_id, beneficiary_role)
  where receivable_obligation_id is not null and reversal_of_id is null and status <> 'CANCELLED';
create unique index if not exists commission_one_clawback_idx
  on gestor.commission_entries(reversal_of_id)
  where reversal_of_id is not null and receivable_obligation_id is not null and status <> 'CANCELLED';
create index if not exists commission_entries_item_idx
  on gestor.commission_entries(order_item_id);
create index if not exists commission_entries_org_status_idx
  on gestor.commission_entries(organization_id, status, eligible_at);

-- Lote: quem criou, aprovou, pagou ou cancelou e como foi pago (fora do sistema).
alter table gestor.commission_payout_batches
  add column if not exists entry_count integer not null default 0,
  add column if not exists created_by uuid references gestor.profiles(id),
  add column if not exists paid_by uuid references gestor.profiles(id),
  add column if not exists payment_reference text,
  add column if not exists payment_notes text,
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancelled_by uuid references gestor.profiles(id),
  add column if not exists cancel_reason text,
  add column if not exists idempotency_key text,
  add column if not exists updated_at timestamptz not null default timezone('utc', now());

alter table gestor.commission_payout_batches
  add constraint commission_payout_batches_period_check check (period_end >= period_start);
alter table gestor.commission_payout_batches
  add constraint commission_payout_batches_texts_check check (
    (payment_reference is null or char_length(payment_reference) <= 120)
    and (payment_notes is null or char_length(payment_notes) <= 500)
    and (cancel_reason is null or char_length(cancel_reason) <= 500)
  );

create unique index if not exists commission_payout_batches_idempotency_idx
  on gestor.commission_payout_batches(organization_id, idempotency_key)
  where idempotency_key is not null;

drop trigger if exists commission_payout_batches_touch_updated_at on gestor.commission_payout_batches;
create trigger commission_payout_batches_touch_updated_at
before update on gestor.commission_payout_batches
for each row execute function gestor_private.touch_updated_at();

drop trigger if exists commission_payout_batches_audit on gestor.commission_payout_batches;
create trigger commission_payout_batches_audit
after insert or update or delete on gestor.commission_payout_batches
for each row execute function gestor_private.audit_row_change();

-- Item do lote cancelado não é apagado: fica com released_at e a comissão pode
-- entrar em outro lote. Só um item ativo por comissão.
alter table gestor.commission_payout_items
  drop constraint if exists commission_payout_items_commission_entry_id_key;
alter table gestor.commission_payout_items
  add column if not exists released_at timestamptz;
create unique index if not exists commission_payout_items_active_entry_idx
  on gestor.commission_payout_items(commission_entry_id)
  where released_at is null;

-- ---------------------------------------------------------------------------
-- 2. Quem vê e quem fecha
-- ---------------------------------------------------------------------------

-- Vendedor ligado a uma conta (mesma regra de gestor_private.current_seller_id, por perfil).
create or replace function gestor_private.commission_profile_seller(
  target_profile_id uuid,
  target_organization_id uuid
)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select s.id
  from gestor.sellers s
  join gestor.employees e
    on e.id = s.employee_id
   and e.organization_id = s.organization_id
  join gestor.organization_memberships m
    on m.id = e.membership_id
   and m.organization_id = s.organization_id
  where s.organization_id = target_organization_id
    and m.profile_id = target_profile_id
    and m.status = 'ACTIVE'
  limit 1;
$$;

-- ALL (financeiro, administrador, gestor comercial), TEAM (supervisor),
-- OWN (vendedor) ou NONE.
create or replace function gestor_private.commission_scope_for(
  target_profile_id uuid,
  target_organization_id uuid
)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_seller uuid;
  v_role text;
begin
  if target_profile_id is null or target_organization_id is null then
    return 'NONE';
  end if;
  if gestor_private.profile_has_permission(target_profile_id, target_organization_id, 'admin.full')
     or gestor_private.profile_has_permission(target_profile_id, target_organization_id, 'commission.write')
     or gestor_private.profile_has_permission(target_profile_id, target_organization_id, 'team.write') then
    return 'ALL';
  end if;
  if not gestor_private.profile_has_permission(target_profile_id, target_organization_id, 'commission.read') then
    return 'NONE';
  end if;
  v_seller := gestor_private.commission_profile_seller(target_profile_id, target_organization_id);
  if v_seller is null then
    return 'NONE';
  end if;
  select s.team_role into v_role from gestor.sellers s where s.id = v_seller;
  return case when v_role = 'SUPERVISOR' then 'TEAM' else 'OWN' end;
end;
$$;

create or replace function gestor_private.commission_scope(target_organization_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when target_organization_id is null then 'NONE'
    when coalesce(auth.role(), '') = 'service_role' then 'ALL'
    else gestor_private.commission_scope_for(auth.uid(), target_organization_id)
  end;
$$;

create or replace function gestor_private.commission_can_see_seller(
  target_organization_id uuid,
  target_seller_id uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope text := gestor_private.commission_scope(target_organization_id);
  v_me uuid;
begin
  if v_scope = 'ALL' then
    return true;
  end if;
  if v_scope not in ('OWN', 'TEAM') or target_seller_id is null then
    return false;
  end if;
  v_me := gestor_private.commission_profile_seller(auth.uid(), target_organization_id);
  if v_me is null then
    return false;
  end if;
  if target_seller_id = v_me then
    return true;
  end if;
  return v_scope = 'TEAM' and exists (
    select 1 from gestor.sellers s
    where s.id = target_seller_id
      and s.organization_id = target_organization_id
      and s.supervisor_seller_id = v_me
  );
end;
$$;

-- Fechamento: financeiro (commission.write), administrador ou servidor.
create or replace function gestor_private.commission_can_manage(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select target_organization_id is not null and (
    coalesce(auth.role(), '') = 'service_role'
    or gestor_private.has_permission(target_organization_id, 'admin.full')
    or gestor_private.has_permission(target_organization_id, 'commission.write')
  );
$$;

revoke all on function gestor_private.commission_profile_seller(uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.commission_scope_for(uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.commission_scope(uuid) from public, anon;
revoke all on function gestor_private.commission_can_see_seller(uuid, uuid) from public, anon;
revoke all on function gestor_private.commission_can_manage(uuid) from public, anon;
grant execute on function gestor_private.commission_profile_seller(uuid, uuid) to service_role;
grant execute on function gestor_private.commission_scope_for(uuid, uuid) to service_role;
grant execute on function gestor_private.commission_scope(uuid) to authenticated, service_role;
grant execute on function gestor_private.commission_can_see_seller(uuid, uuid) to authenticated, service_role;
grant execute on function gestor_private.commission_can_manage(uuid) to authenticated, service_role;

-- Lançamentos: leitura pelo escopo; escrita só pelos comandos.
drop policy if exists commission_entries_member_read on gestor.commission_entries;
drop policy if exists commission_entries_finance_insert on gestor.commission_entries;
drop policy if exists commission_entries_finance_update on gestor.commission_entries;
drop policy if exists commission_entries_scoped_read on gestor.commission_entries;
create policy commission_entries_scoped_read
on gestor.commission_entries for select
to authenticated
using (gestor_private.commission_can_see_seller(organization_id, seller_id));

revoke all on table gestor.commission_entries from anon, authenticated;
grant select on table gestor.commission_entries to authenticated;
grant all on table gestor.commission_entries to service_role;

-- Regra antiga (0005): todos leem, ninguém grava direto pela tela.
drop policy if exists commission_rules_member_insert on gestor.commission_rules;
drop policy if exists commission_rules_member_update on gestor.commission_rules;
revoke all on table gestor.commission_rules from anon, authenticated;
grant select on table gestor.commission_rules to authenticated;
grant all on table gestor.commission_rules to service_role;

-- Regra recorrente: membros leem (o vendedor pode conferir a própria regra).
alter table gestor.commission_plan_rules enable row level security;
drop policy if exists commission_plan_rules_member_read on gestor.commission_plan_rules;
create policy commission_plan_rules_member_read
on gestor.commission_plan_rules for select
to authenticated
using (gestor_private.is_active_member(organization_id));
revoke all on table gestor.commission_plan_rules from public, anon, authenticated;
grant select on table gestor.commission_plan_rules to authenticated;
grant all on table gestor.commission_plan_rules to service_role;

alter table gestor.commission_item_reversals enable row level security;
drop policy if exists commission_item_reversals_finance_read on gestor.commission_item_reversals;
create policy commission_item_reversals_finance_read
on gestor.commission_item_reversals for select
to authenticated
using (gestor_private.commission_scope(organization_id) = 'ALL');
revoke all on table gestor.commission_item_reversals from public, anon, authenticated;
grant select on table gestor.commission_item_reversals to authenticated;
grant all on table gestor.commission_item_reversals to service_role;

-- Lotes e itens: só quem vê todas as comissões (o total do lote soma as
-- comissões de todos os vendedores). O vendedor vê o lote da própria comissão
-- por gestor_private.commission_entry_batch (abaixo).
drop policy if exists commission_payout_batches_member_read on gestor.commission_payout_batches;
drop policy if exists commission_payout_batches_member_insert on gestor.commission_payout_batches;
drop policy if exists commission_payout_batches_member_update on gestor.commission_payout_batches;
drop policy if exists commission_payout_batches_finance_read on gestor.commission_payout_batches;
create policy commission_payout_batches_finance_read
on gestor.commission_payout_batches for select
to authenticated
using (gestor_private.commission_scope(organization_id) = 'ALL');
revoke all on table gestor.commission_payout_batches from anon, authenticated;
grant select on table gestor.commission_payout_batches to authenticated;
grant all on table gestor.commission_payout_batches to service_role;

drop policy if exists commission_payout_items_member_read on gestor.commission_payout_items;
drop policy if exists commission_payout_items_member_insert on gestor.commission_payout_items;
drop policy if exists commission_payout_items_member_update on gestor.commission_payout_items;
drop policy if exists commission_payout_items_finance_read on gestor.commission_payout_items;
create policy commission_payout_items_finance_read
on gestor.commission_payout_items for select
to authenticated
using (exists (
  select 1 from gestor.commission_payout_batches b
  where b.id = batch_id and gestor_private.commission_scope(b.organization_id) = 'ALL'
));
revoke all on table gestor.commission_payout_items from anon, authenticated;
grant select on table gestor.commission_payout_items to authenticated;
grant all on table gestor.commission_payout_items to service_role;

-- ---------------------------------------------------------------------------
-- 3. Regra efetiva (tabela ou planRules)
-- ---------------------------------------------------------------------------

-- Linha de comissão (vendedor ou supervisor) normalizada; null = incompleta.
create or replace function gestor_private.commission_line(line jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_type text;
  v_base text;
  v_bp integer;
  v_fixed integer;
  v_count integer;
begin
  if line is null or jsonb_typeof(line) <> 'object' then
    return null;
  end if;
  v_type := gestor_private.plan_rule_text(line, array['type']);
  v_base := gestor_private.plan_rule_text(line, array['base']);
  v_bp := gestor_private.plan_rule_int(line, array['basisPoints']);
  v_fixed := gestor_private.plan_rule_int(line, array['fixedCents']);
  v_count := gestor_private.plan_rule_int(line, array['monthlyInstallmentsCount']);

  if v_type is null or v_type not in ('PERCENTAGE', 'FIXED') then return null; end if;
  if v_base is null or v_base not in ('ADHESION', 'MONTHLY', 'BOTH') then return null; end if;
  if v_type = 'PERCENTAGE' then
    if v_bp is null or v_bp < 0 or v_bp > 10000 then return null; end if;
    v_fixed := null;
  else
    if v_fixed is null or v_fixed < 0 then return null; end if;
    v_bp := null;
  end if;
  if v_base in ('MONTHLY', 'BOTH') then
    if v_count is null or v_count < 1 or v_count > 600 then return null; end if;
  else
    v_count := null;
  end if;

  return jsonb_build_object(
    'type', v_type,
    'basisPoints', v_bp,
    'fixedCents', v_fixed,
    'base', v_base,
    'monthlyInstallmentsCount', v_count
  );
end;
$$;

-- Dias de estorno do planRules: inteiro >= 0, senão null (sem estorno).
create or replace function gestor_private.commission_rule_days(rules jsonb, path text[])
returns integer
language sql
immutable
set search_path = ''
as $$
  select case when gestor_private.plan_rule_int(rules, path) between 0 and 3650 then gestor_private.plan_rule_int(rules, path) end;
$$;

-- Regra de comissão recorrente do produto numa data. null = não configurada.
create or replace function gestor_private.commission_plan_config(
  target_organization_id uuid,
  target_product_code text,
  on_date date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rule gestor.commission_plan_rules%rowtype;
  v_block jsonb;
  v_seller jsonb;
  v_supervisor jsonb;
  v_text text;
  v_from date;
  v_to date;
  v_days integer;
  v_revision integer;
begin
  if target_organization_id is null or target_product_code is null or on_date is null then
    return null;
  end if;

  select * into v_rule
  from gestor.commission_plan_rules r
  where r.organization_id = target_organization_id
    and r.product_code = target_product_code
    and r.status in ('ACTIVE', 'RETIRED')
    and r.effective_from <= on_date
    and (r.effective_to is null or r.effective_to >= on_date)
  order by r.effective_from desc, r.version desc
  limit 1;

  if v_rule.id is not null then
    v_seller := gestor_private.commission_line(jsonb_build_object(
      'type', v_rule.mode, 'basisPoints', v_rule.basis_points, 'fixedCents', v_rule.fixed_amount_cents,
      'base', v_rule.charge_base, 'monthlyInstallmentsCount', v_rule.monthly_installments_count
    ));
    if v_seller is null then
      return null;
    end if;
    if v_rule.supervisor_mode is not null then
      v_supervisor := gestor_private.commission_line(jsonb_build_object(
        'type', v_rule.supervisor_mode, 'basisPoints', v_rule.supervisor_basis_points,
        'fixedCents', v_rule.supervisor_fixed_amount_cents, 'base', v_rule.supervisor_charge_base,
        'monthlyInstallmentsCount', v_rule.supervisor_installments_count
      ));
    end if;
    return jsonb_build_object(
      'source', 'COMMISSION_RULE',
      'ruleId', v_rule.id,
      'code', v_rule.code::text,
      'version', v_rule.version,
      'productCode', v_rule.product_code,
      'effectiveFrom', v_rule.effective_from,
      'effectiveTo', v_rule.effective_to,
      'eligibilityDays', v_rule.eligibility_days,
      'seller', v_seller,
      'supervisor', v_supervisor,
      'reversal', jsonb_build_object(
        'onCancellationWithinDays', v_rule.reverse_on_cancel_within_days,
        'onDelinquencyWithinDays', v_rule.reverse_on_delinquency_within_days
      )
    );
  end if;

  -- planRules.commission (pendente = não configurado).
  v_block := gestor_private.plan_rules(target_organization_id)->'commission';
  if v_block is null or jsonb_typeof(v_block) <> 'object' then
    return null;
  end if;
  v_seller := gestor_private.commission_line(v_block #> array['byProduct', target_product_code]);
  if v_seller is null then
    return null;
  end if;

  v_text := gestor_private.plan_rule_text(v_block, array['effectiveFrom']);
  if v_text is null or v_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    return null;
  end if;
  begin
    v_from := v_text::date;
  exception when others then
    return null;
  end;
  if v_from > on_date then
    return null;
  end if;
  v_text := gestor_private.plan_rule_text(v_block, array['effectiveTo']);
  if v_text is not null then
    begin
      v_to := v_text::date;
    exception when others then
      return null;
    end;
    if v_to < on_date then
      return null;
    end if;
  end if;

  v_days := gestor_private.plan_rule_int(v_block, array['payout', 'validationDays']);
  if v_days is null then
    if gestor_private.plan_rule_text(v_block, array['eligibility']) in ('ON_PAYMENT', 'EACH_PAYMENT_CONFIRMED') then
      v_days := 0;
    else
      return null;
    end if;
  end if;
  if v_days < 0 or v_days > 365 then
    return null;
  end if;

  if v_block #> array['supervisor', 'enabled'] = 'true'::jsonb then
    v_supervisor := gestor_private.commission_line(v_block #> array['supervisor', 'rule']);
  end if;

  select r.revision into v_revision
  from gestor.plan_billing_rules r where r.organization_id = target_organization_id;

  return jsonb_build_object(
    'source', 'PLAN_RULES',
    'ruleId', null,
    'code', 'planRules.commission',
    'version', v_revision,
    'productCode', target_product_code,
    'effectiveFrom', v_from,
    'effectiveTo', v_to,
    'eligibilityDays', v_days,
    'seller', v_seller,
    'supervisor', v_supervisor,
    'reversal', jsonb_build_object(
      'onCancellationWithinDays', gestor_private.commission_rule_days(v_block, array['reversal', 'onCancellationWithinDays']),
      'onDelinquencyWithinDays', gestor_private.commission_rule_days(v_block, array['reversal', 'onDelinquencyWithinDays'])
    )
  );
end;
$$;

-- O que falta no planRules para a comissão recorrente do produto (para a tela).
create or replace function gestor_private.commission_config_missing(
  target_organization_id uuid,
  target_product_code text,
  on_date date
)
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_block jsonb;
  v_line jsonb;
  v_prefix text := 'commission.byProduct.' || target_product_code || '.';
  v_type text;
  v_base text;
  v_missing text[] := array[]::text[];
begin
  if gestor_private.commission_plan_config(target_organization_id, target_product_code, on_date) is not null then
    return v_missing;
  end if;
  v_block := coalesce(gestor_private.plan_rules(target_organization_id)->'commission', '{}'::jsonb);
  v_line := coalesce(v_block #> array['byProduct', target_product_code], '{}'::jsonb);
  v_type := gestor_private.plan_rule_text(v_line, array['type']);
  v_base := gestor_private.plan_rule_text(v_line, array['base']);

  if v_type is null or v_type not in ('PERCENTAGE', 'FIXED') then
    v_missing := v_missing || (v_prefix || 'type');
  elsif v_type = 'PERCENTAGE' and coalesce(gestor_private.plan_rule_int(v_line, array['basisPoints']) between 0 and 10000, false) is false then
    v_missing := v_missing || (v_prefix || 'basisPoints');
  elsif v_type = 'FIXED' and coalesce(gestor_private.plan_rule_int(v_line, array['fixedCents']) >= 0, false) is false then
    v_missing := v_missing || (v_prefix || 'fixedCents');
  end if;
  if v_base is null or v_base not in ('ADHESION', 'MONTHLY', 'BOTH') then
    v_missing := v_missing || (v_prefix || 'base');
  elsif v_base in ('MONTHLY', 'BOTH')
    and coalesce(gestor_private.plan_rule_int(v_line, array['monthlyInstallmentsCount']) between 1 and 600, false) is false then
    v_missing := v_missing || (v_prefix || 'monthlyInstallmentsCount');
  end if;
  if gestor_private.plan_rule_text(v_block, array['effectiveFrom']) is null then
    v_missing := v_missing || 'commission.effectiveFrom'::text;
  end if;
  if gestor_private.plan_rule_int(v_block, array['payout', 'validationDays']) is null
     and coalesce(gestor_private.plan_rule_text(v_block, array['eligibility']) in ('ON_PAYMENT', 'EACH_PAYMENT_CONFIRMED'), false) is false then
    v_missing := v_missing || 'commission.payout.validationDays'::text;
  end if;
  return v_missing;
end;
$$;

create or replace function gestor_private.commission_line_amount(line jsonb, base_cents bigint)
returns bigint
language sql
immutable
set search_path = ''
as $$
  select case
    when line->>'type' = 'FIXED' then (line->>'fixedCents')::bigint
    else ((greatest(coalesce(base_cents, 0), 0) * (line->>'basisPoints')::bigint)::numeric / 10000)::bigint
  end;
$$;

-- A mensalidade paga comissão nesta linha? Adesão: todas as parcelas.
-- Mensalidade: só até monthlyInstallmentsCount.
create or replace function gestor_private.commission_line_applies(line jsonb, charge_kind text, installment integer)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    line is not null and jsonb_typeof(line) = 'object' and (
      (charge_kind = 'ADHESION' and line->>'base' in ('ADHESION', 'BOTH'))
      or (charge_kind = 'MONTHLY' and line->>'base' in ('MONTHLY', 'BOTH')
          and installment <= (line->>'monthlyInstallmentsCount')::integer)
    ),
    false
  );
$$;

revoke all on function gestor_private.commission_line(jsonb) from public, anon;
revoke all on function gestor_private.commission_rule_days(jsonb, text[]) from public, anon;
revoke all on function gestor_private.commission_plan_config(uuid, text, date) from public, anon, authenticated;
revoke all on function gestor_private.commission_config_missing(uuid, text, date) from public, anon, authenticated;
revoke all on function gestor_private.commission_line_amount(jsonb, bigint) from public, anon;
revoke all on function gestor_private.commission_line_applies(jsonb, text, integer) from public, anon;
grant execute on function gestor_private.commission_line(jsonb) to authenticated, service_role;
grant execute on function gestor_private.commission_rule_days(jsonb, text[]) to authenticated, service_role;
grant execute on function gestor_private.commission_plan_config(uuid, text, date) to service_role;
grant execute on function gestor_private.commission_config_missing(uuid, text, date) to service_role;
grant execute on function gestor_private.commission_line_amount(jsonb, bigint) to authenticated, service_role;
grant execute on function gestor_private.commission_line_applies(jsonb, text, integer) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. Geração por mensalidade paga
-- ---------------------------------------------------------------------------

-- Gera (uma vez) a comissão de cada mensalidade paga da assinatura, para o
-- vendedor e o supervisor, pela regra em vigor na data do pagamento. Pode ser
-- chamada várias vezes: o que já foi gerado não repete.
create or replace function gestor_private.commission_sync_subscription(target_subscription_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sub gestor.subscriptions%rowtype;
  v_item gestor.order_items%rowtype;
  v_order gestor.orders%rowtype;
  v_seller gestor.sellers%rowtype;
  v_timezone text;
  v_row record;
  v_cfg jsonb;
  v_line jsonb;
  v_kind text;
  v_role text;
  v_beneficiary uuid;
  v_paid_at timestamptz;
  v_paid_date date;
  v_amount bigint;
  v_eligible_at timestamptz;
  v_status text;
  v_id uuid;
  v_has_legacy boolean;
  v_generated integer := 0;
  v_entries jsonb := '[]'::jsonb;
begin
  select * into v_sub from gestor.subscriptions s where s.id = target_subscription_id;
  if v_sub.id is null then
    return jsonb_build_object('generated', 0, 'reason', 'SUBSCRIPTION_NOT_FOUND');
  end if;

  -- Sem regra recorrente para o produto (tabela nem planRules): nada muda.
  if not exists (
    select 1 from gestor.commission_plan_rules r
    where r.organization_id = v_sub.organization_id and r.product_code = v_sub.product_code
  ) and gestor_private.commission_line(
    gestor_private.plan_rules(v_sub.organization_id) #> array['commission', 'byProduct', v_sub.product_code]
  ) is null then
    return jsonb_build_object('generated', 0, 'reason', 'NO_RULE');
  end if;

  if v_sub.active_at is null then
    return jsonb_build_object('generated', 0, 'reason', 'NOT_ACTIVATED');
  end if;

  select * into v_item from gestor.order_items oi where oi.id = v_sub.order_item_id;
  select * into v_order from gestor.orders o where o.id = v_item.order_id;
  if v_order.seller_id is null then
    return jsonb_build_object('generated', 0, 'reason', 'NO_SELLER');
  end if;
  if exists (select 1 from gestor.commission_item_reversals r where r.order_item_id = v_item.id) then
    return jsonb_build_object('generated', 0, 'reason', 'ITEM_REVERSED');
  end if;

  -- Serializa a geração da mesma assinatura.
  perform 1 from gestor.subscriptions s where s.id = v_sub.id for update;

  select * into v_seller from gestor.sellers s where s.id = v_order.seller_id;
  select coalesce(nullif(o.timezone, ''), 'America/Sao_Paulo') into v_timezone
  from gestor.organizations o where o.id = v_sub.organization_id;
  v_timezone := coalesce(v_timezone, 'America/Sao_Paulo');

  -- Item que já recebeu a comissão do 1º pagamento (regra da 0009, antes da
  -- regra recorrente): o 1º ciclo não paga de novo.
  v_has_legacy := exists (
    select 1 from gestor.commission_entries ce
    where ce.order_item_id = v_item.id
      and ce.receivable_obligation_id is null
      and ce.reversal_of_id is null
      and ce.status not in ('CANCELLED', 'REVERSED')
  );

  for v_row in
    select
      ro.id,
      ro.sequence,
      ro.due_date,
      ro.updated_at,
      c.component_kind,
      ba.id as agreement_id,
      (ro.due_date <= ba.first_due_date) as first_cycle,
      greatest(
        ro.original_amount_cents + ro.correction_cents
        + coalesce((
            select sum(a.amount_cents) from gestor.receivable_adjustments a
            where a.receivable_obligation_id = ro.id
              and a.adjustment_type not in ('LATE_FEE', 'INTEREST')
          ), 0)
        - ro.waived_amount_cents,
        0
      )::bigint as base_cents,
      (
        select max(pt.occurred_at)
        from gestor.payment_allocations pa
        join gestor.payment_transactions pt on pt.id = pa.payment_transaction_id
        where pa.receivable_obligation_id = ro.id and pa.reversal_of_id is null
      ) as gateway_paid_at,
      (
        select pa.payment_transaction_id
        from gestor.payment_allocations pa
        join gestor.payment_transactions pt on pt.id = pa.payment_transaction_id
        where pa.receivable_obligation_id = ro.id and pa.reversal_of_id is null
        order by pt.occurred_at desc, pa.id
        limit 1
      ) as payment_transaction_id,
      (
        select max(op.paid_at) from gestor.plan_offline_payments op
        where op.receivable_obligation_id = ro.id
      ) as offline_paid_at
    from gestor.receivable_obligations ro
    join gestor.billing_agreements ba on ba.id = ro.billing_agreement_id
    join gestor.billing_components c on c.id = ro.billing_component_id
    where ba.subscription_id = v_sub.id
      and ba.source_kind = 'SUBSCRIPTION'
      and ro.status = 'PAID'
      and c.component_kind in ('INSTALLMENT', 'RECURRING_FEE')
    order by ro.due_date, ro.sequence, ro.id
  loop
    continue when v_has_legacy and v_row.first_cycle;
    v_kind := case when v_row.component_kind = 'INSTALLMENT' then 'ADHESION' else 'MONTHLY' end;
    v_paid_at := coalesce(greatest(v_row.gateway_paid_at, v_row.offline_paid_at), v_row.updated_at);
    v_paid_date := (timezone(v_timezone, v_paid_at))::date;
    v_cfg := gestor_private.commission_plan_config(v_sub.organization_id, v_sub.product_code, v_paid_date);
    continue when v_cfg is null;

    foreach v_role in array array['SELLER', 'SUPERVISOR']
    loop
      v_line := case when v_role = 'SELLER' then v_cfg->'seller' else v_cfg->'supervisor' end;
      v_beneficiary := case when v_role = 'SELLER' then v_order.seller_id else v_seller.supervisor_seller_id end;
      continue when v_beneficiary is null or v_line is null or jsonb_typeof(v_line) <> 'object';
      continue when not gestor_private.commission_line_applies(v_line, v_kind, v_row.sequence);
      continue when exists (
        select 1 from gestor.commission_entries ce
        where ce.receivable_obligation_id = v_row.id
          and ce.beneficiary_role = v_role
          and ce.reversal_of_id is null
          and ce.status <> 'CANCELLED'
      );

      v_amount := gestor_private.commission_line_amount(v_line, v_row.base_cents);
      continue when v_amount is null or v_amount <= 0;

      v_eligible_at := v_paid_at + make_interval(days => (v_cfg->>'eligibilityDays')::integer);
      v_status := case when v_eligible_at <= now() then 'ELIGIBLE' else 'AWAITING_ELIGIBILITY' end;

      insert into gestor.commission_entries (
        organization_id, seller_id, order_item_id, payment_transaction_id, commission_rule_id,
        commission_plan_rule_id, product_code, amount_cents, status, eligible_at, rule_snapshot,
        receivable_obligation_id, beneficiary_role, origin_seller_id, charge_kind, installment_number,
        config_source
      ) values (
        v_sub.organization_id, v_beneficiary, v_item.id, v_row.payment_transaction_id, null,
        nullif(v_cfg->>'ruleId', '')::uuid, v_item.product_code, v_amount, v_status, v_eligible_at,
        jsonb_build_object(
          'source', v_cfg->>'source',
          'ruleId', v_cfg->'ruleId',
          'code', v_cfg->'code',
          'version', v_cfg->'version',
          'line', v_line,
          'eligibilityDays', v_cfg->'eligibilityDays',
          'reversal', v_cfg->'reversal',
          'chargeKind', v_kind,
          'installmentNumber', v_row.sequence,
          'baseCents', v_row.base_cents,
          'paidAt', v_paid_at,
          'billingAgreementId', v_row.agreement_id,
          'saleSellerId', v_order.seller_id,
          'saleSellerStatus', v_seller.status
        ),
        v_row.id, v_role, case when v_role = 'SUPERVISOR' then v_order.seller_id end, v_kind, v_row.sequence,
        v_cfg->>'source'
      )
      on conflict (receivable_obligation_id, beneficiary_role)
        where receivable_obligation_id is not null and reversal_of_id is null and status <> 'CANCELLED'
        do nothing
      returning id into v_id;

      continue when v_id is null;
      v_generated := v_generated + 1;
      v_entries := v_entries || jsonb_build_array(jsonb_build_object(
        'id', v_id, 'sellerId', v_beneficiary, 'beneficiaryRole', v_role,
        'receivableObligationId', v_row.id, 'chargeKind', v_kind,
        'amountCents', v_amount::text, 'status', v_status
      ));

      if v_status = 'ELIGIBLE' then
        perform gestor_private.enqueue_outbox(
          v_sub.organization_id, 'EVA', 'commission.eligible.v1', 'commission', v_id,
          coalesce(v_order.correlation_id, v_order.id),
          jsonb_build_object(
            'eventType', 'commission.eligible.v1',
            'sellerId', v_beneficiary,
            'beneficiaryRole', v_role,
            'productCode', v_item.product_code,
            'amountCents', v_amount::text
          )
        );
      end if;
    end loop;
  end loop;

  return jsonb_build_object('generated', v_generated, 'entries', v_entries);
end;
$$;

revoke all on function gestor_private.commission_sync_subscription(uuid) from public, anon, authenticated;
grant execute on function gestor_private.commission_sync_subscription(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 5. Estorno (cancelamento ou atraso dentro do prazo)
-- ---------------------------------------------------------------------------

create or replace function gestor_private.commission_audit(
  target_organization_id uuid,
  target_table text,
  target_record_id uuid,
  target_action text,
  old_state jsonb,
  new_state jsonb,
  details jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_request_id text;
begin
  begin
    v_request_id := nullif(current_setting('request.headers', true), '')::jsonb->>'x-request-id';
  exception when others then
    v_request_id := null;
  end;
  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name,
    record_id, operation, old_data, new_data, metadata
  ) values (
    target_organization_id, auth.uid(), v_request_id, 'COMMISSION', target_table,
    target_record_id::text, 'STATE_TRANSITION', old_state, new_state,
    jsonb_build_object('action', target_action) || coalesce(details, '{}'::jsonb)
  );
end;
$$;

-- Total e quantidade do lote pelos itens ativos.
create or replace function gestor_private.commission_refresh_batch(target_batch_id uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update gestor.commission_payout_batches b
  set total_cents = coalesce((
        select sum(i.amount_cents) from gestor.commission_payout_items i
        where i.batch_id = b.id and i.released_at is null
      ), 0),
      entry_count = (
        select count(*)::integer from gestor.commission_payout_items i
        where i.batch_id = b.id and i.released_at is null
      )
  where b.id = target_batch_id;
$$;

create or replace function gestor_private.commission_reverse_order_item(
  target_organization_id uuid,
  target_order_item_id uuid,
  target_subscription_id uuid,
  reversal_reason text,
  details jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_reversal_id uuid;
  v_entry gestor.commission_entries%rowtype;
  v_batch_id uuid;
  v_batch_status text;
  v_text text := case reversal_reason
    when 'CANCELLED_WITHIN_DAYS' then 'Estorno: plano cancelado dentro do prazo da regra'
    else 'Estorno: atraso dentro do prazo da regra'
  end;
  v_reversed integer := 0;
  v_clawback integer := 0;
  v_released integer := 0;
begin
  insert into gestor.commission_item_reversals (
    organization_id, order_item_id, subscription_id, reason, details, created_by
  ) values (
    target_organization_id, target_order_item_id, target_subscription_id, reversal_reason,
    coalesce(details, '{}'::jsonb), auth.uid()
  )
  on conflict (order_item_id) do nothing
  returning id into v_reversal_id;
  if v_reversal_id is null then
    return jsonb_build_object('alreadyReversed', true);
  end if;

  for v_entry in
    select ce.* from gestor.commission_entries ce
    where ce.organization_id = target_organization_id
      and ce.order_item_id = target_order_item_id
      and ce.receivable_obligation_id is not null
      and ce.reversal_of_id is null
      and ce.amount_cents > 0
      and ce.status not in ('CANCELLED', 'REVERSED')
    order by ce.created_at, ce.id
    for update
  loop
    v_batch_id := null;
    v_batch_status := null;
    select b.id, b.status into v_batch_id, v_batch_status
    from gestor.commission_payout_items i
    join gestor.commission_payout_batches b on b.id = i.batch_id
    where i.commission_entry_id = v_entry.id and i.released_at is null
    limit 1;

    -- Lote ainda em rascunho: a comissão sai do lote.
    if v_batch_id is not null and v_batch_status = 'DRAFT' then
      update gestor.commission_payout_items
      set released_at = now()
      where batch_id = v_batch_id and commission_entry_id = v_entry.id and released_at is null;
      perform gestor_private.commission_refresh_batch(v_batch_id);
      v_released := v_released + 1;
      v_batch_id := null;
    end if;

    if v_batch_id is null then
      update gestor.commission_entries
      set status = 'REVERSED', reversed_at = now(), reason = v_text
      where id = v_entry.id;
      v_reversed := v_reversed + 1;
    else
      -- Já aprovada ou paga: desconto no próximo lote.
      insert into gestor.commission_entries (
        organization_id, seller_id, order_item_id, payment_transaction_id, commission_rule_id,
        commission_plan_rule_id, product_code, amount_cents, status, eligible_at, rule_snapshot,
        reversal_of_id, reason, receivable_obligation_id, beneficiary_role, origin_seller_id,
        charge_kind, installment_number, config_source
      ) values (
        v_entry.organization_id, v_entry.seller_id, v_entry.order_item_id, v_entry.payment_transaction_id,
        v_entry.commission_rule_id, v_entry.commission_plan_rule_id, v_entry.product_code,
        -v_entry.amount_cents, 'ELIGIBLE', now(),
        v_entry.rule_snapshot || jsonb_build_object('clawbackOf', v_entry.id, 'reversalReason', reversal_reason),
        v_entry.id, v_text, v_entry.receivable_obligation_id, v_entry.beneficiary_role, v_entry.origin_seller_id,
        v_entry.charge_kind, v_entry.installment_number, coalesce(v_entry.config_source, 'COMMISSION_RULE')
      );
      update gestor.commission_entries
      set reversed_at = now(), reason = v_text
      where id = v_entry.id;
      v_clawback := v_clawback + 1;
    end if;
  end loop;

  update gestor.commission_item_reversals
  set reversed_entries = v_reversed, clawback_entries = v_clawback
  where id = v_reversal_id;

  perform gestor_private.commission_audit(
    target_organization_id, 'commission_item_reversals', v_reversal_id, 'REVERSE_ITEM',
    null,
    jsonb_build_object('reversed', v_reversed, 'clawback', v_clawback, 'releasedFromDraft', v_released),
    jsonb_build_object('reason', reversal_reason, 'orderItemId', target_order_item_id,
      'subscriptionId', target_subscription_id) || coalesce(details, '{}'::jsonb)
  );

  return jsonb_build_object(
    'alreadyReversed', false,
    'reversalId', v_reversal_id,
    'reversed', v_reversed,
    'clawback', v_clawback,
    'releasedFromDraft', v_released
  );
end;
$$;

-- Cancelamento dentro do prazo: estorno na hora.
create or replace function gestor_private.commission_on_subscription_cancelled()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cfg jsonb;
  v_days integer;
  v_timezone text;
  v_start date;
  v_end date;
begin
  if new.active_at is null or new.order_item_id is null then
    return new;
  end if;
  if exists (select 1 from gestor.commission_item_reversals r where r.order_item_id = new.order_item_id) then
    return new;
  end if;
  v_cfg := gestor_private.commission_plan_config(new.organization_id, new.product_code, gestor_private.organization_today(new.organization_id));
  v_days := nullif(v_cfg #>> '{reversal,onCancellationWithinDays}', '')::integer;
  if v_days is null then
    return new;
  end if;
  select coalesce(nullif(o.timezone, ''), 'America/Sao_Paulo') into v_timezone
  from gestor.organizations o where o.id = new.organization_id;
  v_timezone := coalesce(v_timezone, 'America/Sao_Paulo');
  v_start := (timezone(v_timezone, new.active_at))::date;
  v_end := (timezone(v_timezone, coalesce(new.cancelled_at, now())))::date;
  if v_end - v_start <= v_days then
    perform gestor_private.commission_reverse_order_item(
      new.organization_id, new.order_item_id, new.id, 'CANCELLED_WITHIN_DAYS',
      jsonb_build_object('daysSinceActivation', v_end - v_start, 'limitDays', v_days,
        'cancellationReason', new.cancellation_reason)
    );
  end if;
  return new;
end;
$$;

drop trigger if exists subscriptions_commission_reversal_on_cancel on gestor.subscriptions;
create trigger subscriptions_commission_reversal_on_cancel
after update of status on gestor.subscriptions
for each row
when (new.status = 'CANCELLED' and old.status is distinct from 'CANCELLED')
execute function gestor_private.commission_on_subscription_cancelled();

-- Rotina diária: atraso dentro do prazo (e cancelamento que escapou do gatilho).
-- "Atraso" = mensalidade de plano ainda em aberto depois do vencimento mais a
-- tolerância do acordo, com vencimento até N dias depois da ativação.
create or replace function gestor_private.commission_apply_reversals(
  target_organization_id uuid,
  target_date date default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_today date;
  v_timezone text;
  v_sub record;
  v_cfg jsonb;
  v_cancel_days integer;
  v_late_days integer;
  v_start date;
  v_due date;
  v_cancelled integer := 0;
  v_delinquent integer := 0;
begin
  if not gestor_private.tenant_uses_plan_jobs(target_organization_id) then
    return jsonb_build_object('skipped', 'NOT_PLAN_TENANT');
  end if;
  v_today := coalesce(target_date, gestor_private.organization_today(target_organization_id));
  select coalesce(nullif(o.timezone, ''), 'America/Sao_Paulo') into v_timezone
  from gestor.organizations o where o.id = target_organization_id;
  v_timezone := coalesce(v_timezone, 'America/Sao_Paulo');

  for v_sub in
    select s.*
    from gestor.subscriptions s
    where s.organization_id = target_organization_id
      and s.active_at is not null
      and not exists (select 1 from gestor.commission_item_reversals r where r.order_item_id = s.order_item_id)
      and exists (
        select 1 from gestor.commission_entries ce
        where ce.order_item_id = s.order_item_id
          and ce.receivable_obligation_id is not null
          and ce.reversal_of_id is null
          and ce.status not in ('CANCELLED', 'REVERSED')
      )
    order by s.created_at, s.id
  loop
    v_cfg := gestor_private.commission_plan_config(target_organization_id, v_sub.product_code, v_today);
    continue when v_cfg is null;
    v_cancel_days := nullif(v_cfg #>> '{reversal,onCancellationWithinDays}', '')::integer;
    v_late_days := nullif(v_cfg #>> '{reversal,onDelinquencyWithinDays}', '')::integer;
    v_start := (timezone(v_timezone, v_sub.active_at))::date;

    if v_sub.status = 'CANCELLED' and v_cancel_days is not null
       and (timezone(v_timezone, coalesce(v_sub.cancelled_at, v_sub.updated_at)))::date - v_start <= v_cancel_days then
      perform gestor_private.commission_reverse_order_item(
        target_organization_id, v_sub.order_item_id, v_sub.id, 'CANCELLED_WITHIN_DAYS',
        jsonb_build_object('limitDays', v_cancel_days, 'source', 'DAILY_JOB')
      );
      v_cancelled := v_cancelled + 1;
      continue;
    end if;

    continue when v_late_days is null;
    select min(ro.due_date) into v_due
    from gestor.receivable_obligations ro
    join gestor.billing_agreements ba on ba.id = ro.billing_agreement_id
    where ba.subscription_id = v_sub.id
      and ba.source_kind = 'SUBSCRIPTION'
      and ro.status in ('OPEN', 'OVERDUE', 'PARTIALLY_PAID')
      and ro.due_date + coalesce(ba.grace_days, 0) < v_today
      and ro.due_date <= v_start + v_late_days;
    if v_due is not null then
      perform gestor_private.commission_reverse_order_item(
        target_organization_id, v_sub.order_item_id, v_sub.id, 'DELINQUENT_WITHIN_DAYS',
        jsonb_build_object('dueDate', v_due, 'limitDays', v_late_days, 'activatedOn', v_start)
      );
      v_delinquent := v_delinquent + 1;
    end if;
  end loop;

  return jsonb_build_object('targetDate', v_today, 'cancelled', v_cancelled, 'delinquent', v_delinquent);
end;
$$;

revoke all on function gestor_private.commission_audit(uuid, text, uuid, text, jsonb, jsonb, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.commission_refresh_batch(uuid) from public, anon, authenticated;
revoke all on function gestor_private.commission_reverse_order_item(uuid, uuid, uuid, text, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.commission_on_subscription_cancelled() from public, anon, authenticated;
revoke all on function gestor_private.commission_apply_reversals(uuid, date) from public, anon, authenticated;
grant execute on function gestor_private.commission_reverse_order_item(uuid, uuid, uuid, text, jsonb) to service_role;
grant execute on function gestor_private.commission_apply_reversals(uuid, date) to service_role;

-- Rotina MAKE_COMMISSIONS_ELIGIBLE (mesma assinatura da 202609200009). Para
-- empresa de planos aplica antes os estornos; para as demais faz só o de antes.
create or replace function gestor_private.make_commissions_eligible(
  target_organization_id uuid,
  target_time timestamptz default timezone('utc', now())
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  changed_count integer;
  v_reversals jsonb;
begin
  if gestor_private.tenant_uses_plan_jobs(target_organization_id) then
    v_reversals := gestor_private.commission_apply_reversals(target_organization_id, null);
  end if;

  update gestor.commission_entries
  set status = 'ELIGIBLE',
      updated_at = timezone('utc', now())
  where organization_id = target_organization_id
    and status = 'AWAITING_ELIGIBILITY'
    and eligible_at <= target_time;

  get diagnostics changed_count = row_count;
  return jsonb_build_object('eligible', changed_count)
    || case when v_reversals is null then '{}'::jsonb else jsonb_build_object('reversals', v_reversals) end;
end;
$$;

revoke all on function gestor_private.make_commissions_eligible(uuid, timestamptz) from public, anon, authenticated;
grant execute on function gestor_private.make_commissions_eligible(uuid, timestamptz) to service_role;

-- ---------------------------------------------------------------------------
-- 6. Pagamento: ativação (G15) e pós-pagamento (L28) com a comissão recorrente
-- ---------------------------------------------------------------------------

-- Igual à 202610200020, exceto:
--   * a comissão do 1º pagamento (regra da 0009) não é gerada quando o produto
--     tem regra de comissão recorrente na data do pagamento;
--   * depois da ativação gera a comissão recorrente das mensalidades já pagas
--     (gestor_private.commission_sync_subscription) e devolve em recurringCommission.
create or replace function gestor_private.plan_try_activate_subscription(
  target_subscription_id uuid,
  paid_at timestamptz,
  target_payment_transaction_id uuid default null,
  payment_source text default 'UNIVERSAL'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sub gestor.subscriptions%rowtype;
  v_contract gestor.contracts%rowtype;
  v_agreement gestor.billing_agreements%rowtype;
  v_order gestor.orders%rowtype;
  v_item gestor.order_items%rowtype;
  v_rule gestor.commission_rules%rowtype;
  v_timezone text;
  v_paid_at timestamptz := coalesce(paid_at, now());
  v_paid_date date;
  v_today date;
  v_rules jsonb;
  v_basis text;
  v_start date;
  v_days integer;
  v_ends date;
  v_status text;
  v_commission_amount bigint;
  v_commission_status text;
  v_commission_id uuid;
  v_commission jsonb;
  v_recurring jsonb;
  v_lives jsonb;
begin
  select * into v_sub from gestor.subscriptions s where s.id = target_subscription_id for update;
  if v_sub.id is null then
    return jsonb_build_object('activated', false, 'reason', 'SUBSCRIPTION_NOT_FOUND');
  end if;
  if v_sub.status <> 'PENDING_PAYMENT' then
    return jsonb_build_object('activated', false, 'reason', 'NOT_PENDING_PAYMENT', 'status', v_sub.status);
  end if;

  select * into v_contract from gestor.contracts c where c.id = v_sub.contract_id for update;
  if v_contract.status not in ('SIGNED', 'AWAITING_FIRST_PAYMENT') then
    return jsonb_build_object('activated', false, 'reason', 'CONTRACT_NOT_SIGNED', 'contractStatus', v_contract.status);
  end if;

  select * into v_agreement
  from gestor.billing_agreements ba
  where ba.subscription_id = v_sub.id and ba.status <> 'CANCELLED'
  order by ba.created_at
  limit 1;
  if v_agreement.id is null then
    return jsonb_build_object('activated', false, 'reason', 'NO_BILLING_AGREEMENT');
  end if;

  -- 1º ciclo: tudo que vence até o 1º vencimento precisa estar pago.
  if exists (
    select 1 from gestor.receivable_obligations ro
    where ro.billing_agreement_id = v_agreement.id
      and ro.due_date <= v_agreement.first_due_date
      and ro.status not in ('PAID', 'CANCELLED', 'WRITTEN_OFF', 'RENEGOTIATED')
  ) then
    return jsonb_build_object('activated', false, 'reason', 'FIRST_CYCLE_NOT_PAID');
  end if;

  select coalesce(nullif(o.timezone, ''), 'America/Sao_Paulo') into v_timezone
  from gestor.organizations o where o.id = v_sub.organization_id;
  v_paid_date := (timezone(coalesce(v_timezone, 'America/Sao_Paulo'), v_paid_at))::date;
  v_today := gestor_private.organization_today(v_sub.organization_id);

  v_rules := gestor_private.plan_rules(v_sub.organization_id);
  v_basis := coalesce(gestor_private.plan_rule_text(v_rules, array['waitingPeriods','startsAt']), 'FIRST_PAYMENT_CONFIRMED');
  if v_basis = 'SALE_DATE' then
    v_start := coalesce(nullif(v_sub.snapshot #>> '{waitingPeriod,startsAt}', '')::date, v_paid_date);
  else
    v_basis := 'FIRST_PAYMENT_CONFIRMED';
    v_start := v_paid_date;
  end if;

  select coalesce(pv.waiting_period_days, 0) into v_days
  from gestor.product_versions pv where pv.id = v_sub.product_version_id;
  v_days := coalesce(v_days, 0);
  v_ends := v_start + v_days;

  v_status := case
    when v_sub.product_code = 'TELEMEDICINE' then 'PROVISIONING'
    when v_ends > v_today then 'WAITING_CARENCY'
    else 'ACTIVE'
  end;

  update gestor.subscriptions
  set status = v_status,
      starts_at = coalesce(starts_at, v_start),
      active_at = coalesce(active_at, v_paid_at),
      waiting_period_ends_at = v_ends,
      snapshot = snapshot || jsonb_build_object(
        'waitingPeriod', coalesce(snapshot->'waitingPeriod', '{}'::jsonb) || jsonb_build_object(
          'days', v_days,
          'basis', v_basis,
          'startsAt', v_start,
          'endsAt', v_ends,
          'saleStartsAt', snapshot #>> '{waitingPeriod,startsAt}',
          'saleEndsAt', snapshot #>> '{waitingPeriod,endsAt}'
        ),
        'activation', jsonb_build_object(
          'paidAt', v_paid_at,
          'source', payment_source,
          'paymentTransactionId', target_payment_transaction_id,
          'billingAgreementId', v_agreement.id
        )
      ),
      updated_at = timezone('utc', now())
  where id = v_sub.id;

  -- Carência por benefício (cobertura funeral).
  update gestor.funeral_coverages fc
  set waiting_period_ends_at = v_start + coalesce(pvb.waiting_period_days, v_days)
  from gestor.product_version_benefits pvb
  where fc.subscription_id = v_sub.id
    and pvb.product_version_id = v_sub.product_version_id
    and pvb.benefit_id = fc.benefit_id;

  update gestor.subscription_members sm
  set status = case when v_ends > v_today then 'WAITING_CARENCY' else 'ACTIVE' end,
      starts_at = coalesce(sm.starts_at, v_start),
      waiting_period_ends_at = v_ends,
      updated_at = timezone('utc', now())
  where sm.subscription_id = v_sub.id
    and sm.status = 'PENDING';

  update gestor.contract_parties cp
  set waiting_period_starts_at = v_start,
      waiting_period_ends_at = v_ends
  where cp.contract_id = v_contract.id
    and cp.role <> 'CONTRACTING_PARTY';

  update gestor.contracts
  set status = 'ACTIVE',
      active_at = coalesce(active_at, v_paid_at),
      updated_at = timezone('utc', now())
  where id = v_contract.id;

  update gestor.customer_accounts ca
  set contract_status = 'ACTIVE', updated_at = timezone('utc', now())
  where ca.organization_id = v_sub.organization_id
    and ca.household_id = v_sub.household_id
    and ca.contract_status in ('NOT_CONTRACTED', 'PENDING_SIGNATURE', 'SUSPENDED');

  select * into v_item from gestor.order_items oi where oi.id = v_sub.order_item_id;
  select * into v_order from gestor.orders o where o.id = v_item.order_id for update;

  update gestor.orders o
  set status = case
        when exists (
          select 1 from gestor.subscriptions s
          join gestor.order_items oi on oi.id = s.order_item_id
          where oi.order_id = o.id
            and s.status in ('PROVISIONING', 'WAITING_CARENCY', 'PENDING_PAYMENT', 'PENDING_SIGNATURE')
        ) then 'PARTIALLY_ACTIVE'
        else 'ACTIVE'
      end,
      updated_at = timezone('utc', now())
  where o.id = v_order.id;

  -- Comissão do 1º pagamento, com a regra existente (sem regra recorrente).
  if v_order.seller_id is not null
    and gestor_private.commission_plan_config(v_sub.organization_id, v_item.product_code, v_paid_date) is null
    and not exists (
      select 1 from gestor.commission_entries ce
      where ce.order_item_id = v_item.id
        and ce.reversal_of_id is null
        and ce.status not in ('CANCELLED', 'REVERSED')
    ) then
    select * into v_rule
    from gestor.commission_rules cr
    where cr.organization_id = v_sub.organization_id
      and cr.product_code = v_item.product_code
      and cr.status = 'ACTIVE'
      and cr.effective_from <= v_paid_date
      and (cr.effective_to is null or cr.effective_to >= v_paid_date)
    order by cr.version desc
    limit 1;

    if v_rule.id is not null then
      v_commission_amount := case
        when v_rule.mode = 'FIXED' then v_rule.fixed_amount_cents
        else ((coalesce(v_item.first_cycle_cents, 0) * v_rule.basis_points)::numeric / 10000)::bigint
      end;
      v_commission_status := case when v_rule.validation_days = 0 then 'ELIGIBLE' else 'AWAITING_ELIGIBILITY' end;

      insert into gestor.commission_entries (
        organization_id, seller_id, order_item_id, payment_transaction_id, commission_rule_id,
        product_code, amount_cents, status, eligible_at, rule_snapshot
      ) values (
        v_sub.organization_id, v_order.seller_id, v_item.id, target_payment_transaction_id, v_rule.id,
        v_item.product_code, v_commission_amount, v_commission_status,
        v_paid_at + make_interval(days => v_rule.validation_days),
        jsonb_build_object(
          'ruleId', v_rule.id,
          'version', v_rule.version,
          'mode', v_rule.mode,
          'basis', v_rule.basis,
          'fixedAmountCents', v_rule.fixed_amount_cents,
          'basisPoints', v_rule.basis_points,
          'reverseOnRefund', v_rule.reverse_on_refund,
          'paymentSource', payment_source,
          'billingAgreementId', v_agreement.id
        )
      ) returning id into v_commission_id;

      v_commission := jsonb_build_object(
        'id', v_commission_id,
        'sellerId', v_order.seller_id,
        'orderItemId', v_item.id,
        'productCode', v_item.product_code,
        'amountCents', v_commission_amount::text,
        'status', v_commission_status
      );

      if v_commission_status = 'ELIGIBLE' then
        perform gestor_private.enqueue_outbox(
          v_sub.organization_id, 'EVA', 'commission.eligible.v1', 'commission', v_commission_id,
          v_order.correlation_id,
          jsonb_build_object(
            'eventType', 'commission.eligible.v1',
            'sellerId', v_order.seller_id,
            'productCode', v_item.product_code,
            'amountCents', v_commission_amount::text
          )
        );
      end if;
    end if;
  end if;

  -- Comissão recorrente (só com regra configurada; senão NO_RULE e nada muda).
  v_recurring := gestor_private.commission_sync_subscription(v_sub.id);

  -- Aviso à EVA (mesmos eventos do caminho antigo). Vidas sem CPF.
  select coalesce(jsonb_agg(jsonb_build_object(
           'subscriptionMemberId', sm.id,
           'personId', sm.person_id,
           'role', sm.role
         ) order by sm.role desc, sm.created_at), '[]'::jsonb)
  into v_lives
  from gestor.subscription_members sm
  where sm.subscription_id = v_sub.id and sm.status <> 'CANCELLED';

  perform gestor_private.enqueue_outbox(
    v_sub.organization_id, 'EVA',
    case when v_sub.product_code = 'FUNERAL' then 'funeral.subscription.activated.v1'
      else 'telemedicine.subscription.provisioning.v1' end,
    'subscription', v_sub.id, coalesce(v_order.correlation_id, v_sub.id),
    jsonb_build_object(
      'eventType', case when v_sub.product_code = 'FUNERAL' then 'funeral.subscription.activated.v1'
        else 'telemedicine.subscription.provisioning.v1' end,
      'subscriptionId', v_sub.id,
      'orderId', v_order.id,
      'productCode', v_sub.product_code,
      'status', v_status,
      'waitingPeriodEndsAt', v_ends,
      'lives', v_lives
    )
  );

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, old_data, new_data, metadata
  ) values (
    v_sub.organization_id, null, 'PLAN_PAYMENT', 'subscriptions', v_sub.id::text, 'STATE_TRANSITION',
    jsonb_build_object('status', v_sub.status),
    jsonb_build_object('status', v_status, 'waitingPeriodStartsAt', v_start, 'waitingPeriodEndsAt', v_ends),
    jsonb_build_object('paymentSource', payment_source, 'paymentTransactionId', target_payment_transaction_id,
      'waitingPeriodBasis', v_basis, 'commissionId', v_commission_id,
      'recurringCommissions', coalesce((v_recurring->>'generated')::integer, 0))
  );

  return jsonb_build_object(
    'activated', true,
    'subscriptionId', v_sub.id,
    'productCode', v_sub.product_code,
    'status', v_status,
    'waitingPeriodBasis', v_basis,
    'waitingPeriodStartsAt', v_start,
    'waitingPeriodEndsAt', v_ends,
    'commission', v_commission,
    'recurringCommission', v_recurring
  );
end;
$$;

revoke all on function gestor_private.plan_try_activate_subscription(uuid, timestamptz, uuid, text) from public, anon, authenticated;
grant execute on function gestor_private.plan_try_activate_subscription(uuid, timestamptz, uuid, text) to service_role;

-- Igual à 202610200030, mais a comissão recorrente das mensalidades pagas.
create or replace function gestor_private.plan_after_payment(
  target_billing_agreement_id uuid,
  paid_at timestamptz,
  target_payment_transaction_id uuid default null,
  payment_source text default 'UNIVERSAL'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_agreement gestor.billing_agreements%rowtype;
  v_activation jsonb;
  v_delinquency jsonb;
  v_commission jsonb;
begin
  select * into v_agreement from gestor.billing_agreements ba where ba.id = target_billing_agreement_id;
  if v_agreement.id is null or v_agreement.source_kind <> 'SUBSCRIPTION' or v_agreement.subscription_id is null then
    return '{}'::jsonb;
  end if;
  v_activation := gestor_private.plan_try_activate_subscription(
    v_agreement.subscription_id, paid_at, target_payment_transaction_id, payment_source
  );
  if v_agreement.household_id is not null then
    v_delinquency := gestor_private.plan_apply_delinquency_for_household(
      v_agreement.organization_id, v_agreement.household_id, null, false
    );
  end if;
  v_commission := gestor_private.commission_sync_subscription(v_agreement.subscription_id);
  return jsonb_build_object(
    'activation', v_activation,
    'reactivation', coalesce(v_delinquency, '{}'::jsonb),
    'commission', v_commission
  );
end;
$$;

revoke all on function gestor_private.plan_after_payment(uuid, timestamptz, uuid, text) from public, anon, authenticated;
grant execute on function gestor_private.plan_after_payment(uuid, timestamptz, uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 7. Leitura para a tela
-- ---------------------------------------------------------------------------

-- Lote da comissão (para o vendedor, que não lê a tabela de lotes).
create or replace function gestor_private.commission_entry_batch(target_entry_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('batchId', b.id, 'number', b.number, 'status', b.status, 'paidAt', b.paid_at)
  from gestor.commission_payout_items i
  join gestor.commission_payout_batches b on b.id = i.batch_id
  join gestor.commission_entries ce on ce.id = i.commission_entry_id
  where i.commission_entry_id = target_entry_id
    and i.released_at is null
    and gestor_private.commission_can_see_seller(ce.organization_id, ce.seller_id)
  limit 1;
$$;

revoke all on function gestor_private.commission_entry_batch(uuid) from public, anon;
grant execute on function gestor_private.commission_entry_batch(uuid) to authenticated, service_role;

create or replace view gestor.commission_entry_directory
with (security_invoker = true)
as
select
  ce.id,
  ce.organization_id,
  ce.seller_id,
  coalesce(seller_person.full_name, 'Vendedor') as seller_name,
  seller.team_role as seller_team_role,
  ce.beneficiary_role,
  ce.origin_seller_id,
  origin_person.full_name as origin_seller_name,
  ce.product_code,
  o.number as order_number,
  h.display_name as customer_name,
  ce.charge_kind,
  ce.installment_number,
  ce.amount_cents,
  ce.status,
  ce.eligible_at,
  ce.created_at,
  ce.reversal_of_id,
  ce.reversed_at,
  ce.reason,
  ce.config_source,
  batch.value->>'batchId' as batch_id,
  batch.value->>'number' as batch_number,
  batch.value->>'status' as batch_status
from gestor.commission_entries ce
join gestor.sellers seller on seller.id = ce.seller_id
join gestor.employees seller_employee on seller_employee.id = seller.employee_id
left join gestor.people seller_person on seller_person.id = seller_employee.person_id
left join gestor.sellers origin on origin.id = ce.origin_seller_id
left join gestor.employees origin_employee on origin_employee.id = origin.employee_id
left join gestor.people origin_person on origin_person.id = origin_employee.person_id
join gestor.order_items oi on oi.id = ce.order_item_id
join gestor.orders o on o.id = oi.order_id
left join gestor.households h on h.id = o.household_id
left join lateral (select gestor_private.commission_entry_batch(ce.id) as value) batch on true;

revoke all on gestor.commission_entry_directory from anon;
grant select on gestor.commission_entry_directory to authenticated, service_role;

create or replace view gestor.commission_batch_directory
with (security_invoker = true)
as
select
  b.id,
  b.organization_id,
  b.number,
  b.status,
  b.period_start,
  b.period_end,
  b.total_cents,
  b.entry_count,
  b.created_at,
  b.approved_at,
  b.paid_at,
  b.payment_reference,
  b.payment_notes,
  b.cancelled_at,
  b.cancel_reason
from gestor.commission_payout_batches b;

revoke all on gestor.commission_batch_directory from anon;
grant select on gestor.commission_batch_directory to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 8. Comandos (chamados pela tela via RPC)
-- ---------------------------------------------------------------------------

-- Empresa do comando (organizationId ou tenantSlug), só empresa de planos.
create or replace function gestor_private.commission_command_org(input jsonb, require_manage boolean)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'Entrada inválida.' using errcode = '22023';
  end if;
  v_org := gestor_private.sales_team_organization(input);
  if not gestor_private.tenant_uses_plan_jobs(v_org) then
    raise exception 'Comissão de planos não está habilitada nesta empresa.' using errcode = '42501';
  end if;
  if require_manage and not gestor_private.commission_can_manage(v_org) then
    raise exception 'Só o financeiro ou o administrador pode fazer isso nas comissões.' using errcode = '42501';
  end if;
  return v_org;
end;
$$;

-- Lote do comando (batchId), travado, com a mesma checagem de empresa.
create or replace function gestor_private.commission_command_batch(input jsonb)
returns gestor.commission_payout_batches
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch_id uuid;
  v_batch gestor.commission_payout_batches%rowtype;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'Entrada inválida.' using errcode = '22023';
  end if;
  v_batch_id := gestor_private.sales_team_uuid(input, 'batchId');
  if v_batch_id is null then
    raise exception 'Informe o lote.' using errcode = '22023';
  end if;
  select * into v_batch from gestor.commission_payout_batches b where b.id = v_batch_id for update;
  if v_batch.id is null
     or (coalesce(auth.role(), '') <> 'service_role' and not gestor_private.is_active_member(v_batch.organization_id)) then
    raise exception 'Lote não encontrado.' using errcode = 'P0002';
  end if;
  if not gestor_private.tenant_uses_plan_jobs(v_batch.organization_id) then
    raise exception 'Comissão de planos não está habilitada nesta empresa.' using errcode = '42501';
  end if;
  if not gestor_private.commission_can_manage(v_batch.organization_id) then
    raise exception 'Só o financeiro ou o administrador pode fazer isso nas comissões.' using errcode = '42501';
  end if;
  return v_batch;
end;
$$;

create or replace function gestor_private.commission_batch_state(target_batch_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'batchId', b.id,
    'organizationId', b.organization_id,
    'number', b.number,
    'status', b.status,
    'periodStart', b.period_start,
    'periodEnd', b.period_end,
    'totalCents', b.total_cents::text,
    'entryCount', b.entry_count,
    'approvedAt', b.approved_at,
    'paidAt', b.paid_at,
    'paymentReference', b.payment_reference,
    'cancelledAt', b.cancelled_at,
    'cancelReason', b.cancel_reason
  )
  from gestor.commission_payout_batches b where b.id = target_batch_id;
$$;

-- Data do input (AAAA-MM-DD); inválida = erro 22023 com o nome do campo.
create or replace function gestor_private.commission_input_date(input jsonb, field text)
returns date
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_text text := nullif(btrim(coalesce(input->>field, '')), '');
begin
  if v_text is null then
    return null;
  end if;
  if v_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}' then
    raise exception 'Data inválida em %.', field using errcode = '22023';
  end if;
  return left(v_text, 10)::date;
exception
  when invalid_datetime_format or datetime_field_overflow then
    raise exception 'Data inválida em %.', field using errcode = '22023';
end;
$$;

-- input: {organizationId | tenantSlug}
-- Escopo de quem está logado, se pode fechar lotes e a regra de cada produto.
create or replace function gestor.commission_context(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_plan boolean;
  v_today date;
  v_code text;
  v_cfg jsonb;
  v_products jsonb := '[]'::jsonb;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'Entrada inválida.' using errcode = '22023';
  end if;
  v_org := gestor_private.sales_team_organization(input);
  v_plan := gestor_private.tenant_uses_plan_jobs(v_org);
  v_today := gestor_private.organization_today(v_org);

  if v_plan then
    foreach v_code in array array['FUNERAL', 'TELEMEDICINE']
    loop
      v_cfg := gestor_private.commission_plan_config(v_org, v_code, v_today);
      v_products := v_products || jsonb_build_array(jsonb_build_object(
        'productCode', v_code,
        'configured', v_cfg is not null,
        'config', v_cfg,
        'missing', to_jsonb(gestor_private.commission_config_missing(v_org, v_code, v_today)),
        'legacyFirstPaymentRule', exists (
          select 1 from gestor.commission_rules cr
          where cr.organization_id = v_org and cr.product_code = v_code and cr.status = 'ACTIVE'
            and cr.effective_from <= v_today and (cr.effective_to is null or cr.effective_to >= v_today)
        )
      ));
    end loop;
  end if;

  return jsonb_build_object(
    'organizationId', v_org,
    'planTenant', v_plan,
    'scope', gestor_private.commission_scope(v_org),
    'canManage', v_plan and gestor_private.commission_can_manage(v_org),
    'currentSellerId', gestor_private.current_seller_id(v_org),
    'today', v_today,
    'products', v_products
  );
end;
$$;

-- input: {organizationId | tenantSlug, productCode, type (PERCENTAGE|FIXED),
--         basisPoints | fixedCents, base (ADHESION|MONTHLY|BOTH),
--         monthlyInstallmentsCount?, eligibilityDays, effectiveFrom,
--         supervisor?: {type, basisPoints | fixedCents, base, monthlyInstallmentsCount?},
--         reversal?: {onCancellationWithinDays?, onDelinquencyWithinDays?}, notes?}
-- Cria uma versão nova (ACTIVE) e encerra a anterior do produto na véspera.
create or replace function gestor.command_save_commission_plan_rule(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid := gestor_private.commission_command_org(input, true);
  v_product text := upper(coalesce(input->>'productCode', ''));
  v_code text;
  v_seller jsonb;
  v_supervisor jsonb;
  v_days integer;
  v_cancel integer;
  v_late integer;
  v_from date;
  v_today date := gestor_private.organization_today(v_org);
  v_notes text := nullif(btrim(coalesce(input->>'notes', '')), '');
  v_version integer;
  v_previous jsonb;
  v_id uuid;
begin
  if v_product not in ('FUNERAL', 'TELEMEDICINE') then
    raise exception 'Produto inválido.' using errcode = '22023';
  end if;
  v_seller := gestor_private.commission_line(jsonb_build_object(
    'type', upper(input->>'type'), 'basisPoints', input->'basisPoints', 'fixedCents', input->'fixedCents',
    'base', upper(input->>'base'), 'monthlyInstallmentsCount', input->'monthlyInstallmentsCount'
  ));
  if v_seller is null then
    raise exception 'Regra incompleta: informe tipo, valor e base (e quantas mensalidades pagam comissão quando a base tem mensalidade).'
      using errcode = '22023';
  end if;
  if input->'supervisor' is not null and jsonb_typeof(input->'supervisor') = 'object' then
    v_supervisor := gestor_private.commission_line(jsonb_build_object(
      'type', upper(input #>> '{supervisor,type}'), 'basisPoints', input #> '{supervisor,basisPoints}',
      'fixedCents', input #> '{supervisor,fixedCents}', 'base', upper(input #>> '{supervisor,base}'),
      'monthlyInstallmentsCount', input #> '{supervisor,monthlyInstallmentsCount}'
    ));
    if v_supervisor is null then
      raise exception 'Regra do supervisor incompleta.' using errcode = '22023';
    end if;
  end if;

  v_days := gestor_private.plan_rule_int(input, array['eligibilityDays']);
  if v_days is null or v_days < 0 or v_days > 365 then
    raise exception 'Informe em quantos dias a comissão fica elegível (0 a 365; 0 = no pagamento).' using errcode = '22023';
  end if;
  if input #> '{reversal,onCancellationWithinDays}' is not null
     and jsonb_typeof(input #> '{reversal,onCancellationWithinDays}') <> 'null' then
    v_cancel := gestor_private.commission_rule_days(input, array['reversal', 'onCancellationWithinDays']);
    if v_cancel is null then
      raise exception 'Prazo de estorno por cancelamento inválido.' using errcode = '22023';
    end if;
  end if;
  if input #> '{reversal,onDelinquencyWithinDays}' is not null
     and jsonb_typeof(input #> '{reversal,onDelinquencyWithinDays}') <> 'null' then
    v_late := gestor_private.commission_rule_days(input, array['reversal', 'onDelinquencyWithinDays']);
    if v_late is null then
      raise exception 'Prazo de estorno por atraso inválido.' using errcode = '22023';
    end if;
  end if;

  v_from := gestor_private.commission_input_date(input, 'effectiveFrom');
  if v_from is null then
    raise exception 'Informe a partir de quando a regra vale.' using errcode = '22023';
  end if;
  if v_from < v_today - 31 then
    raise exception 'A regra não pode começar mais de 31 dias antes de hoje.' using errcode = '22023';
  end if;
  if v_notes is not null and char_length(v_notes) > 500 then
    raise exception 'Observação muito longa (até 500 caracteres).' using errcode = '22023';
  end if;

  v_code := 'PLANO_' || v_product;
  perform pg_advisory_xact_lock(hashtextextended('commission_plan_rule:' || v_org::text || ':' || v_product, 0));

  select coalesce(jsonb_agg(jsonb_build_object('ruleId', r.id, 'version', r.version)), '[]'::jsonb)
  into v_previous
  from gestor.commission_plan_rules r
  where r.organization_id = v_org and r.product_code = v_product and r.status = 'ACTIVE';

  update gestor.commission_plan_rules r
  set status = 'RETIRED',
      effective_to = v_from - 1,
      retired_at = now(),
      retired_by = auth.uid()
  where r.organization_id = v_org and r.product_code = v_product and r.status = 'ACTIVE';

  select coalesce(max(r.version), 0) + 1 into v_version
  from gestor.commission_plan_rules r
  where r.organization_id = v_org and r.code = v_code;

  insert into gestor.commission_plan_rules (
    organization_id, code, product_code, version, status, mode, basis_points, fixed_amount_cents,
    charge_base, monthly_installments_count, eligibility_days,
    supervisor_mode, supervisor_basis_points, supervisor_fixed_amount_cents,
    supervisor_charge_base, supervisor_installments_count,
    reverse_on_cancel_within_days, reverse_on_delinquency_within_days,
    effective_from, notes, created_by
  ) values (
    v_org, v_code, v_product, v_version, 'ACTIVE', v_seller->>'type',
    (v_seller->>'basisPoints')::integer, (v_seller->>'fixedCents')::bigint,
    v_seller->>'base', (v_seller->>'monthlyInstallmentsCount')::integer, v_days,
    v_supervisor->>'type', (v_supervisor->>'basisPoints')::integer, (v_supervisor->>'fixedCents')::bigint,
    v_supervisor->>'base', (v_supervisor->>'monthlyInstallmentsCount')::integer,
    v_cancel, v_late, v_from, v_notes, auth.uid()
  ) returning id into v_id;

  perform gestor_private.commission_audit(
    v_org, 'commission_plan_rules', v_id, 'SAVE_RULE',
    jsonb_build_object('previous', v_previous),
    jsonb_build_object('ruleId', v_id, 'version', v_version, 'productCode', v_product,
      'seller', v_seller, 'supervisor', v_supervisor, 'eligibilityDays', v_days,
      'onCancellationWithinDays', v_cancel, 'onDelinquencyWithinDays', v_late, 'effectiveFrom', v_from),
    '{}'::jsonb
  );

  return jsonb_build_object(
    'ruleId', v_id,
    'organizationId', v_org,
    'productCode', v_product,
    'version', v_version,
    'effectiveFrom', v_from,
    'config', gestor_private.commission_plan_config(v_org, v_product, greatest(v_from, v_today))
  );
end;
$$;

-- input: {organizationId | tenantSlug, productCode, reason?}
-- Encerra a regra ativa do produto (vale até ontem). Comissão já gerada fica.
create or replace function gestor.command_retire_commission_plan_rule(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid := gestor_private.commission_command_org(input, true);
  v_product text := upper(coalesce(input->>'productCode', ''));
  v_today date := gestor_private.organization_today(v_org);
  v_reason text := nullif(btrim(coalesce(input->>'reason', '')), '');
  v_ids jsonb;
  v_count integer;
begin
  if v_product not in ('FUNERAL', 'TELEMEDICINE') then
    raise exception 'Produto inválido.' using errcode = '22023';
  end if;
  if v_reason is not null and char_length(v_reason) > 500 then
    raise exception 'Motivo muito longo (até 500 caracteres).' using errcode = '22023';
  end if;

  with retired as (
    update gestor.commission_plan_rules r
    set status = 'RETIRED',
        effective_to = least(coalesce(r.effective_to, v_today - 1), v_today - 1),
        retired_at = now(),
        retired_by = auth.uid()
    where r.organization_id = v_org and r.product_code = v_product and r.status = 'ACTIVE'
    returning r.id
  )
  select coalesce(jsonb_agg(id), '[]'::jsonb), count(*)::integer into v_ids, v_count from retired;

  if v_count = 0 then
    raise exception 'Não há regra ativa para este produto.' using errcode = 'P0002';
  end if;

  perform gestor_private.commission_audit(
    v_org, 'commission_plan_rules', (v_ids->>0)::uuid, 'RETIRE_RULE',
    null, jsonb_build_object('retired', v_ids, 'productCode', v_product),
    jsonb_build_object('reason', v_reason)
  );

  return jsonb_build_object('organizationId', v_org, 'productCode', v_product, 'retired', v_count);
end;
$$;

-- input: {organizationId | tenantSlug, periodStart, periodEnd, idempotencyKey?}
-- Junta no lote as comissões ELIGIBLE (positivas e descontos de estorno) com
-- data de elegibilidade dentro do período e ainda fora de lote.
create or replace function gestor.command_create_commission_batch(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid := gestor_private.commission_command_org(input, true);
  v_start date := gestor_private.commission_input_date(input, 'periodStart');
  v_end date := gestor_private.commission_input_date(input, 'periodEnd');
  v_today date := gestor_private.organization_today(v_org);
  v_key text := nullif(btrim(coalesce(input->>'idempotencyKey', '')), '');
  v_timezone text;
  v_existing uuid;
  v_batch_id uuid;
  v_number text;
  v_count integer;
begin
  if v_start is null or v_end is null then
    raise exception 'Informe o início e o fim do período.' using errcode = '22023';
  end if;
  if v_end < v_start then
    raise exception 'O fim do período é antes do início.' using errcode = '22023';
  end if;
  if v_end - v_start > 366 then
    raise exception 'Período longo demais (até um ano).' using errcode = '22023';
  end if;
  if v_end > v_today then
    raise exception 'O fim do período não pode ser depois de hoje.' using errcode = '22023';
  end if;
  if v_key is not null and char_length(v_key) not between 8 and 200 then
    raise exception 'Chave de idempotência inválida.' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('commission_batch:' || v_org::text, 0));

  if v_key is not null then
    select b.id into v_existing
    from gestor.commission_payout_batches b
    where b.organization_id = v_org and b.idempotency_key = v_key;
    if v_existing is not null then
      return gestor_private.commission_batch_state(v_existing) || jsonb_build_object('duplicate', true);
    end if;
  end if;

  select coalesce(nullif(o.timezone, ''), 'America/Sao_Paulo') into v_timezone
  from gestor.organizations o where o.id = v_org;
  v_timezone := coalesce(v_timezone, 'America/Sao_Paulo');

  v_number := gestor_private.next_number(v_org, 'COMMISSION_BATCH');
  insert into gestor.commission_payout_batches (
    organization_id, number, status, period_start, period_end, total_cents, created_by, idempotency_key
  ) values (
    v_org, v_number, 'DRAFT', v_start, v_end, 0, auth.uid(), v_key
  ) returning id into v_batch_id;

  insert into gestor.commission_payout_items (batch_id, commission_entry_id, amount_cents)
  select v_batch_id, ce.id, ce.amount_cents
  from gestor.commission_entries ce
  where ce.organization_id = v_org
    and ce.status = 'ELIGIBLE'
    and (timezone(v_timezone, coalesce(ce.eligible_at, ce.created_at)))::date between v_start and v_end
    and not exists (
      select 1 from gestor.commission_payout_items i
      where i.commission_entry_id = ce.id and i.released_at is null
    );
  get diagnostics v_count = row_count;
  if v_count = 0 then
    raise exception 'Nenhuma comissão elegível fora de lote neste período.' using errcode = 'P0002';
  end if;

  perform gestor_private.commission_refresh_batch(v_batch_id);
  perform gestor_private.commission_audit(
    v_org, 'commission_payout_batches', v_batch_id, 'CREATE_BATCH',
    null, gestor_private.commission_batch_state(v_batch_id), '{}'::jsonb
  );

  return gestor_private.commission_batch_state(v_batch_id) || jsonb_build_object('duplicate', false);
end;
$$;

-- input: {batchId}. Rascunho → aprovado; as comissões do lote ficam APPROVED.
create or replace function gestor.command_approve_commission_batch(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch gestor.commission_payout_batches%rowtype := gestor_private.commission_command_batch(input);
  v_old jsonb;
begin
  if v_batch.status <> 'DRAFT' then
    raise exception 'Só lote em rascunho pode ser aprovado (situação atual: %).', v_batch.status using errcode = '22023';
  end if;
  perform gestor_private.commission_refresh_batch(v_batch.id);
  v_old := gestor_private.commission_batch_state(v_batch.id);
  if coalesce((v_old->>'entryCount')::integer, 0) = 0 then
    raise exception 'Lote sem comissões.' using errcode = '22023';
  end if;

  update gestor.commission_entries ce
  set status = 'APPROVED'
  from gestor.commission_payout_items i
  where i.batch_id = v_batch.id and i.released_at is null
    and ce.id = i.commission_entry_id and ce.status = 'ELIGIBLE';

  update gestor.commission_payout_batches
  set status = 'APPROVED', approved_by = auth.uid(), approved_at = now()
  where id = v_batch.id;

  perform gestor_private.commission_audit(
    v_batch.organization_id, 'commission_payout_batches', v_batch.id, 'APPROVE_BATCH',
    v_old, gestor_private.commission_batch_state(v_batch.id), '{}'::jsonb
  );
  return gestor_private.commission_batch_state(v_batch.id);
end;
$$;

-- input: {batchId, paidAt?, paymentReference?, notes?}
-- Pagamento feito fora do sistema (transferência, PIX, folha): só registra.
create or replace function gestor.command_mark_commission_batch_paid(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch gestor.commission_payout_batches%rowtype := gestor_private.commission_command_batch(input);
  v_paid_at timestamptz;
  v_reference text := nullif(btrim(coalesce(input->>'paymentReference', '')), '');
  v_notes text := nullif(btrim(coalesce(input->>'notes', '')), '');
  v_old jsonb;
begin
  if v_batch.status <> 'APPROVED' then
    raise exception 'Só lote aprovado pode ser marcado como pago (situação atual: %).', v_batch.status using errcode = '22023';
  end if;
  begin
    v_paid_at := coalesce(nullif(input->>'paidAt', '')::timestamptz, now());
  exception when invalid_datetime_format or datetime_field_overflow then
    raise exception 'Data do pagamento inválida.' using errcode = '22023';
  end;
  if v_paid_at > now() + interval '5 minutes' then
    raise exception 'Data do pagamento no futuro é inválida.' using errcode = '22023';
  end if;
  if (v_reference is not null and char_length(v_reference) > 120)
     or (v_notes is not null and char_length(v_notes) > 500) then
    raise exception 'Texto muito longo (referência até 120 e observação até 500 caracteres).' using errcode = '22023';
  end if;

  v_old := gestor_private.commission_batch_state(v_batch.id);
  update gestor.commission_entries ce
  set status = 'PAID'
  from gestor.commission_payout_items i
  where i.batch_id = v_batch.id and i.released_at is null
    and ce.id = i.commission_entry_id and ce.status = 'APPROVED';

  update gestor.commission_payout_batches
  set status = 'PAID', paid_at = v_paid_at, paid_by = auth.uid(),
      payment_reference = v_reference, payment_notes = v_notes
  where id = v_batch.id;

  perform gestor_private.commission_audit(
    v_batch.organization_id, 'commission_payout_batches', v_batch.id, 'MARK_BATCH_PAID',
    v_old, gestor_private.commission_batch_state(v_batch.id), jsonb_build_object('paidOutsideSystem', true)
  );
  return gestor_private.commission_batch_state(v_batch.id);
end;
$$;

-- input: {batchId, reason}. Rascunho ou aprovado → cancelado; as comissões
-- voltam a ELIGIBLE (as estornadas enquanto estavam no lote ficam REVERSED e o
-- desconto delas é cancelado).
create or replace function gestor.command_cancel_commission_batch(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch gestor.commission_payout_batches%rowtype := gestor_private.commission_command_batch(input);
  v_reason text := nullif(btrim(coalesce(input->>'reason', '')), '');
  v_old jsonb;
  v_entry record;
begin
  if v_batch.status not in ('DRAFT', 'APPROVED') then
    raise exception 'Lote % não pode ser cancelado.', case v_batch.status when 'PAID' then 'pago' else 'nesta situação' end
      using errcode = '22023';
  end if;
  if v_reason is null or char_length(v_reason) < 3 or char_length(v_reason) > 500 then
    raise exception 'Informe o motivo do cancelamento (3 a 500 caracteres).' using errcode = '22023';
  end if;

  v_old := gestor_private.commission_batch_state(v_batch.id);
  for v_entry in
    select ce.id, ce.status, ce.reversed_at,
      (select c.id from gestor.commission_entries c
       where c.reversal_of_id = ce.id and c.status <> 'CANCELLED'
         and not exists (select 1 from gestor.commission_payout_items ci
                         where ci.commission_entry_id = c.id and ci.released_at is null)
       limit 1) as open_clawback_id
    from gestor.commission_payout_items i
    join gestor.commission_entries ce on ce.id = i.commission_entry_id
    where i.batch_id = v_batch.id and i.released_at is null
  loop
    if v_entry.reversed_at is not null and v_entry.open_clawback_id is not null then
      update gestor.commission_entries set status = 'CANCELLED', reason = 'Desconto anulado: lote cancelado antes do pagamento'
      where id = v_entry.open_clawback_id;
      update gestor.commission_entries set status = 'REVERSED' where id = v_entry.id;
    elsif v_entry.status = 'APPROVED' then
      update gestor.commission_entries set status = 'ELIGIBLE' where id = v_entry.id;
    end if;
  end loop;

  update gestor.commission_payout_items
  set released_at = now()
  where batch_id = v_batch.id and released_at is null;

  update gestor.commission_payout_batches
  set status = 'CANCELLED', cancelled_at = now(), cancelled_by = auth.uid(),
      cancel_reason = v_reason
  where id = v_batch.id;

  perform gestor_private.commission_audit(
    v_batch.organization_id, 'commission_payout_batches', v_batch.id, 'CANCEL_BATCH',
    v_old, gestor_private.commission_batch_state(v_batch.id), jsonb_build_object('reason', v_reason)
  );
  return gestor_private.commission_batch_state(v_batch.id);
end;
$$;

-- input: {organizationId | tenantSlug, batchId? | periodStart + periodEnd}
-- Relatório por vendedor, só com as comissões que quem chama pode ver.
-- Período: pela data de elegibilidade (ou de criação, se ainda não tem).
create or replace function gestor.commission_seller_report(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid;
  v_batch_id uuid;
  v_start date;
  v_end date;
  v_timezone text;
  v_scope text;
  v_rows jsonb;
  v_totals jsonb;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'Entrada inválida.' using errcode = '22023';
  end if;
  v_org := gestor_private.sales_team_organization(input);
  v_scope := gestor_private.commission_scope(v_org);
  v_batch_id := gestor_private.sales_team_uuid(input, 'batchId');
  v_start := gestor_private.commission_input_date(input, 'periodStart');
  v_end := gestor_private.commission_input_date(input, 'periodEnd');
  if v_batch_id is null and (v_start is null or v_end is null) then
    raise exception 'Informe o lote ou o período.' using errcode = '22023';
  end if;
  if v_batch_id is null and v_end < v_start then
    raise exception 'O fim do período é antes do início.' using errcode = '22023';
  end if;
  select coalesce(nullif(o.timezone, ''), 'America/Sao_Paulo') into v_timezone
  from gestor.organizations o where o.id = v_org;
  v_timezone := coalesce(v_timezone, 'America/Sao_Paulo');

  with visible as (
    select ce.*
    from gestor.commission_entries ce
    where ce.organization_id = v_org
      and v_scope <> 'NONE'
      and gestor_private.commission_can_see_seller(ce.organization_id, ce.seller_id)
      and (
        (v_batch_id is not null and exists (
          select 1 from gestor.commission_payout_items i
          where i.commission_entry_id = ce.id and i.batch_id = v_batch_id and i.released_at is null
        ))
        or (v_batch_id is null
          and (timezone(v_timezone, coalesce(ce.eligible_at, ce.created_at)))::date between v_start and v_end)
      )
  ),
  per_seller as (
    select
      v.seller_id,
      count(*)::integer as entries,
      coalesce(sum(v.amount_cents) filter (where v.amount_cents > 0 and v.status not in ('CANCELLED', 'REVERSED')), 0) as gross,
      coalesce(sum(v.amount_cents) filter (where v.amount_cents < 0 and v.status <> 'CANCELLED'), 0) as clawback,
      coalesce(sum(v.amount_cents) filter (where v.status = 'REVERSED'), 0) as reversed,
      coalesce(sum(v.amount_cents) filter (where v.status in ('ESTIMATED', 'AWAITING_ELIGIBILITY')), 0) as awaiting,
      coalesce(sum(v.amount_cents) filter (where v.status = 'ELIGIBLE'), 0) as eligible,
      coalesce(sum(v.amount_cents) filter (where v.status = 'APPROVED'), 0) as approved,
      coalesce(sum(v.amount_cents) filter (where v.status = 'PAID'), 0) as paid,
      coalesce(sum(v.amount_cents) filter (where v.status not in ('CANCELLED', 'REVERSED', 'BLOCKED')), 0) as net,
      coalesce(sum(v.amount_cents) filter (where v.beneficiary_role = 'SUPERVISOR' and v.status not in ('CANCELLED', 'REVERSED', 'BLOCKED')), 0) as supervisor_net
    from visible v
    group by v.seller_id
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'sellerId', ps.seller_id,
      'sellerName', coalesce(p.full_name, 'Vendedor'),
      'teamRole', s.team_role,
      'referralCode', s.referral_code::text,
      'entries', ps.entries,
      'grossCents', ps.gross::text,
      'clawbackCents', ps.clawback::text,
      'reversedCents', ps.reversed::text,
      'awaitingCents', ps.awaiting::text,
      'eligibleCents', ps.eligible::text,
      'approvedCents', ps.approved::text,
      'paidCents', ps.paid::text,
      'netCents', ps.net::text,
      'supervisorNetCents', ps.supervisor_net::text
    ) order by lower(coalesce(p.full_name, '')), ps.seller_id), '[]'::jsonb),
    jsonb_build_object(
      'entries', coalesce(sum(ps.entries), 0),
      'grossCents', coalesce(sum(ps.gross), 0)::text,
      'clawbackCents', coalesce(sum(ps.clawback), 0)::text,
      'netCents', coalesce(sum(ps.net), 0)::text,
      'paidCents', coalesce(sum(ps.paid), 0)::text
    )
  into v_rows, v_totals
  from per_seller ps
  join gestor.sellers s on s.id = ps.seller_id
  join gestor.employees e on e.id = s.employee_id
  left join gestor.people p on p.id = e.person_id;

  return jsonb_build_object(
    'organizationId', v_org,
    'scope', v_scope,
    'batchId', v_batch_id,
    'periodStart', v_start,
    'periodEnd', v_end,
    'sellers', v_rows,
    'totals', v_totals
  );
end;
$$;

revoke all on function gestor_private.commission_command_org(jsonb, boolean) from public, anon, authenticated;
revoke all on function gestor_private.commission_command_batch(jsonb) from public, anon, authenticated;
revoke all on function gestor_private.commission_batch_state(uuid) from public, anon, authenticated;
revoke all on function gestor_private.commission_input_date(jsonb, text) from public, anon;
grant execute on function gestor_private.commission_input_date(jsonb, text) to authenticated, service_role;

revoke all on function gestor.commission_context(jsonb) from public, anon;
revoke all on function gestor.command_save_commission_plan_rule(jsonb) from public, anon;
revoke all on function gestor.command_retire_commission_plan_rule(jsonb) from public, anon;
revoke all on function gestor.command_create_commission_batch(jsonb) from public, anon;
revoke all on function gestor.command_approve_commission_batch(jsonb) from public, anon;
revoke all on function gestor.command_mark_commission_batch_paid(jsonb) from public, anon;
revoke all on function gestor.command_cancel_commission_batch(jsonb) from public, anon;
revoke all on function gestor.commission_seller_report(jsonb) from public, anon;
grant execute on function gestor.commission_context(jsonb) to authenticated, service_role;
grant execute on function gestor.command_save_commission_plan_rule(jsonb) to authenticated, service_role;
grant execute on function gestor.command_retire_commission_plan_rule(jsonb) to authenticated, service_role;
grant execute on function gestor.command_create_commission_batch(jsonb) to authenticated, service_role;
grant execute on function gestor.command_approve_commission_batch(jsonb) to authenticated, service_role;
grant execute on function gestor.command_mark_commission_batch_paid(jsonb) to authenticated, service_role;
grant execute on function gestor.command_cancel_commission_batch(jsonb) to authenticated, service_role;
grant execute on function gestor.commission_seller_report(jsonb) to authenticated, service_role;

commit;

reset search_path;
