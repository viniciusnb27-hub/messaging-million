-- Native EVA Finance operator workflow.
-- Browser roles are never trusted for financial governance. Every privileged
-- action below resolves the authenticated user against the explicit C-Level
-- allow-list introduced in 20260801010100.

create or replace function public.eva_finance_my_access(p_empresa_id uuid)
returns table (can_govern boolean)
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_finance_is_c_level(p_empresa_id);
$$;

revoke all on function public.eva_finance_my_access(uuid) from public, anon;
grant execute on function public.eva_finance_my_access(uuid) to authenticated;

create or replace function public.eva_finance_company_beneficiaries(p_empresa_id uuid)
returns table (
  user_id uuid,
  membership_role text,
  display_name text
)
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'Apenas C-Level pode consultar beneficiários financeiros';
  end if;

  return query
  select
    membership.user_id,
    membership.role,
    coalesce(nullif(trim(profile.name), ''), 'Usuário ' || left(membership.user_id::text, 8))
  from public.crm_empresa_members membership
  left join public.profiles profile on profile.id = membership.user_id
  where membership.empresa_id = p_empresa_id
    and membership.active
  order by coalesce(nullif(trim(profile.name), ''), membership.user_id::text);
end;
$$;

revoke all on function public.eva_finance_company_beneficiaries(uuid) from public, anon;
grant execute on function public.eva_finance_company_beneficiaries(uuid) to authenticated;

create or replace function public.eva_finance_activate_contract(
  p_contract_id uuid,
  p_reason text
)
returns public.eva_finance_contracts
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_contract public.eva_finance_contracts;
  v_before jsonb;
begin
  select * into v_contract
  from public.eva_finance_contracts
  where id = p_contract_id
  for update;

  if not found then raise exception 'Contrato não encontrado'; end if;
  if not private.eva_finance_is_c_level(v_contract.empresa_id) then
    raise exception 'Apenas C-Level pode ativar contratos';
  end if;
  if v_contract.status <> 'draft' then
    raise exception 'Somente contratos em rascunho podem ser ativados';
  end if;
  if nullif(trim(coalesce(p_reason, '')), '') is null then
    raise exception 'Informe a justificativa da ativação';
  end if;
  if not exists (
    select 1 from public.eva_finance_installments installment
    where installment.contract_id = v_contract.id
      and installment.empresa_id = v_contract.empresa_id
      and installment.status <> 'cancelled'
  ) then
    raise exception 'Inclua ao menos uma parcela antes de ativar o contrato';
  end if;

  v_before := to_jsonb(v_contract);
  update public.eva_finance_contracts
  set status = 'active', updated_at = now()
  where id = v_contract.id
  returning * into v_contract;

  perform private.eva_finance_audit(
    v_contract.empresa_id,
    'contract.activated',
    'contract',
    v_contract.id,
    p_reason,
    v_before,
    to_jsonb(v_contract)
  );
  return v_contract;
end;
$$;

revoke all on function public.eva_finance_activate_contract(uuid, text) from public, anon;
grant execute on function public.eva_finance_activate_contract(uuid, text) to authenticated;

create or replace function public.eva_finance_manage_commission_rule(
  p_empresa_id uuid,
  p_beneficiary_role text,
  p_rate_bps integer,
  p_recurring_months integer,
  p_payout_installments integer,
  p_calculation_basis text,
  p_direct_seller_payment boolean,
  p_requires_c_level_approval boolean,
  p_reason text
)
returns public.eva_finance_commission_rules
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_rule public.eva_finance_commission_rules;
  v_before jsonb;
begin
  if not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'Apenas C-Level pode alterar regras de comissão';
  end if;
  if p_beneficiary_role not in ('seller', 'supervisor', 'franchise') then
    raise exception 'Papel de beneficiário inválido';
  end if;
  if p_rate_bps < 0 or p_rate_bps > 30000 then
    raise exception 'Percentual deve ficar entre 0%% e 300%%';
  end if;
  if p_recurring_months < 1 or p_recurring_months > 36
     or p_payout_installments < 1 or p_payout_installments > 36 then
    raise exception 'Prazo inválido';
  end if;
  if p_calculation_basis not in ('gross_receivable', 'net_profit') then
    raise exception 'Base de cálculo inválida';
  end if;
  if nullif(trim(coalesce(p_reason, '')), '') is null then
    raise exception 'Informe a justificativa da alteração';
  end if;

  select jsonb_agg(to_jsonb(rule)) into v_before
  from public.eva_finance_commission_rules rule
  where rule.empresa_id = p_empresa_id
    and rule.beneficiary_role = p_beneficiary_role
    and rule.active;

  update public.eva_finance_commission_rules
  set active = false, active_until = greatest(active_from, current_date), updated_at = now()
  where empresa_id = p_empresa_id
    and beneficiary_role = p_beneficiary_role
    and active;

  insert into public.eva_finance_commission_rules (
    empresa_id, beneficiary_role, rate_bps, recurring_months,
    payout_installments, calculation_basis, direct_seller_payment,
    requires_c_level_approval, active_from, active, created_by
  ) values (
    p_empresa_id, p_beneficiary_role, p_rate_bps, p_recurring_months,
    p_payout_installments, p_calculation_basis, p_direct_seller_payment,
    p_requires_c_level_approval, current_date, true, (select auth.uid())
  ) returning * into v_rule;

  perform private.eva_finance_audit(
    p_empresa_id,
    'commission.rule.versioned',
    'commission_rule',
    v_rule.id,
    p_reason,
    v_before,
    to_jsonb(v_rule)
  );
  return v_rule;
end;
$$;

revoke all on function public.eva_finance_manage_commission_rule(
  uuid, text, integer, integer, integer, text, boolean, boolean, text
) from public, anon;
grant execute on function public.eva_finance_manage_commission_rule(
  uuid, text, integer, integer, integer, text, boolean, boolean, text
) to authenticated;

comment on function public.eva_finance_my_access(uuid) is
  'Returns finance governance for auth.uid() from the explicit C-Level allow-list.';
comment on function public.eva_finance_company_beneficiaries(uuid) is
  'C-Level-only list of active tenant members eligible for internal allocations.';
comment on function public.eva_finance_activate_contract(uuid, text) is
  'Activates a draft contract with at least one installment and writes an audit event.';
comment on function public.eva_finance_manage_commission_rule(uuid, text, integer, integer, integer, text, boolean, boolean, text) is
  'Versions a tenant commission rule with an immutable audit reason.';