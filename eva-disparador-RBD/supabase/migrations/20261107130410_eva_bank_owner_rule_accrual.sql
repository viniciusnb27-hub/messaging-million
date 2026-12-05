-- Regra do dono na carteira: a comissão de venda de franquia passa a nascer sozinha (decisão de 06/11/2026).
-- Tudo atrás de eva.bank_payouts, desligada. Nenhum dinheiro se move aqui e nenhum provedor é chamado.
--
-- Antes daqui a ponte só recebia comissão do motor antigo (fechamento manual ou contrato PJ de receita
-- bruta), e private.eva_franquia_comissao_calc só alimentava telas. Agora:
-- * no primeiro pagamento do contrato, as parcelas da regra do dono (MEI e PJ sem mínimo, CLT acima do
--   gatilho, anual em 1 parcela, mensal em 3) ficam congeladas no snapshot de uma comissão com status
--   'owner_rule'. Congeladas: venda posterior ou cancelamento de outro contrato não muda o que nasceu.
-- * cada pagamento seguinte solta a próxima parcela, sem multa de cancelamento. O settlement criado
--   dispara a ponte que já existe: saldo, ordem 'requested', débito da franquia, abatimento e reversão.
--   A ordem continua dependendo da aprovação da Diretoria.
-- * o status 'owner_rule' deixa esta comissão fora do motor antigo, que só lê 'vesting' e 'earned'.
--
-- Pagamento em dobro: contrato com comissão do motor antigo não entra aqui, contrato PJ de receita bruta
-- fica no motor antigo, e o motor antigo recusa nova comissão em contrato que já tem 'owner_rule'.
-- Só entra contrato cujo primeiro pagamento aconteceu com a flag ligada: o histórico foi pago fora da EVA.
-- Vendedor sem tipo de contrato ou fora da equipe fica em private.eva_bank_bridge_failures e
-- public.eva_bank_bridge_retry repete: a comissão não se perde em silêncio.
-- Fora desta versão: venda de unidade própria, que não tem regra do dono.
--
-- SECURITY DEFINER (justificativa): os dois gatilhos gravam em tabelas sem escrita para o cliente e rodam
-- a partir de quem não tem esse acesso (baixa do pagamento). search_path vazio e nomes qualificados.
-- Rollback: forward-fix (desligar a flag; as linhas ficam como trilha).
begin;

create unique index eva_sales_entitlement_owner_rule_uq
  on private.eva_sales_commission_entitlements(contract_id)
  where status = 'owner_rule';

create function private.eva_bank_owner_rule_accrue(p_payment_id uuid)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_receivable public.eva_finance_receivables;
  v_contract public.eva_finance_contracts;
  v_unit private.eva_business_units;
  v_entitlement private.eva_sales_commission_entitlements;
  v_first_payment_id uuid;
  v_first_paid_at timestamptz;
  v_month date;
  v_seller_row jsonb;
  v_installments jsonb;
  v_installment jsonb;
  v_sequence integer;
  v_amount bigint;
  v_settlement_id uuid;
  v_entry_date date;
begin
  select * into v_receivable from public.eva_finance_receivables r where r.payment_id = p_payment_id;
  if v_receivable.id is null or v_receivable.status <> 'available' or v_receivable.reversed_at is not null
     or v_receivable.source_contract_id is null
     or private.eva_finance_payment_is_contract_fine(p_payment_id) then
    return jsonb_build_object('accrued', false, 'reason', 'payment_not_eligible');
  end if;
  -- A trava do contrato ordena dois pagamentos simultâneos: cada um pega uma parcela diferente.
  select * into v_contract
    from public.eva_finance_contracts c
   where c.id = v_receivable.source_contract_id
   for update;
  if not private.eva_bank_payouts_enabled(v_contract.empresa_id) then
    return jsonb_build_object('accrued', false, 'reason', 'flag_off');
  end if;
  if v_contract.seller_user_id is null
     or coalesce(v_contract.commercial_snapshot->>'remunerationKind', '') = 'pj_gross_revenue' then
    return jsonb_build_object('accrued', false, 'reason', 'outside_owner_rule');
  end if;
  select * into v_unit
    from private.eva_business_units u
   where u.id = v_contract.business_unit_id
     and u.unit_type = 'franchise_external'
     and u.commercial_model = 'mobimedical_revenda_20261004';
  if v_unit.id is null then
    return jsonb_build_object('accrued', false, 'reason', 'outside_owner_rule');
  end if;
  if exists (
    select 1
      from private.eva_sales_commission_entitlements e
     where e.contract_id = v_contract.id and e.status <> 'owner_rule'
  ) then
    return jsonb_build_object('accrued', false, 'reason', 'legacy_entitlement');
  end if;

  select * into v_entitlement
    from private.eva_sales_commission_entitlements e
   where e.contract_id = v_contract.id and e.status = 'owner_rule';

  if v_entitlement.id is null then
    -- Mesma ordem de private.eva_franquia_comissao_calc.
    select r.payment_id, coalesce(p.paid_at, r.available_at)
      into v_first_payment_id, v_first_paid_at
      from public.eva_finance_receivables r
      join public.eva_finance_payments p on p.id = r.payment_id
     where r.empresa_id = v_contract.empresa_id
       and r.source_contract_id = v_contract.id
       and not private.eva_finance_payment_is_contract_fine(r.payment_id)
     order by coalesce(p.paid_at, r.available_at, r.created_at), r.id
     limit 1;
    if v_first_payment_id is distinct from p_payment_id then
      if exists (
        select 1
          from private.eva_bank_bridge_failures f
         where f.action = 'owner_rule_accrue'
           and f.source_id = v_first_payment_id
           and f.resolved_at is null
      ) then
        raise exception 'owner_rule_first_payment_pending' using errcode = '55000';
      end if;
      return jsonb_build_object('accrued', false, 'reason', 'first_payment_before_flag');
    end if;

    v_month := date_trunc('month', v_first_paid_at at time zone 'America/Sao_Paulo')::date;
    select seller_row.value into v_seller_row
      from jsonb_array_elements(
        private.eva_franquia_comissao_calc(v_contract.empresa_id, v_unit, v_contract.seller_user_id, v_month)
      ) seller_row
     limit 1;
    if v_seller_row is null then
      raise exception 'owner_rule_seller_outside_team' using errcode = '55000';
    end if;
    if v_seller_row->>'status' = 'tipo_contrato_pendente' then
      raise exception 'owner_rule_contract_type_missing' using errcode = '55000';
    end if;
    select jsonb_agg(i.value order by (i.value->>'parcela')::integer) into v_installments
      from jsonb_array_elements(v_seller_row->'parcelas') i
     where i.value->>'contractId' = v_contract.id::text
       and i.value->>'status' <> 'cancelada';
    if v_installments is null then
      return jsonb_build_object('accrued', false, 'reason', 'no_commission');
    end if;

    insert into private.eva_sales_commission_entitlements(
      empresa_id, seller_user_id, period_month, plan_id, plan_version, production_cents, excess_cents,
      multiplier_bps, entitlement_cents, status, snapshot, contract_id, source_first_payment_id,
      first_payment_at, contract_production_cents, contract_excess_cents, production_sequence
    )
    select
      v_contract.empresa_id, v_contract.seller_user_id, v_month, null, 1, monthly.cents, 0, 10000,
      (select sum((i.value->>'valorCents')::bigint) from jsonb_array_elements(v_installments) i),
      'owner_rule',
      jsonb_build_object(
        'source', 'owner_rule', 'contractType', v_seller_row->>'tipoContrato',
        'installments', v_installments
      ),
      v_contract.id, p_payment_id, v_first_paid_at, monthly.cents, 0, 1
      from (
        select case when v_contract.billing_interval = 'annual'
          then round(v_contract.gross_amount_cents / 12.0)::bigint
          else v_contract.gross_amount_cents end as cents
      ) monthly
    returning * into v_entitlement;
  end if;

  if exists (
    select 1
      from private.eva_sales_commission_settlements s
     where s.entitlement_id = v_entitlement.id and s.payment_id = p_payment_id
  ) then
    return jsonb_build_object('accrued', false, 'reason', 'already_accrued');
  end if;

  -- Próxima parcela nunca usada: parcela de pagamento estornado não volta, então o total não passa do devido.
  select coalesce(max(s.sequence_number), 0) + 1 into v_sequence
    from private.eva_sales_commission_settlements s
   where s.entitlement_id = v_entitlement.id;
  select i.value into v_installment
    from jsonb_array_elements(v_entitlement.snapshot->'installments') i
   where (i.value->>'parcela')::integer = v_sequence;
  if v_installment is null then
    return jsonb_build_object('accrued', false, 'reason', 'all_installments_accrued');
  end if;
  -- Mesma regra do §4 de comissoes-e-franquia.md: cancela do mês do cancelamento em diante.
  if v_contract.cancelled_at is not null and (v_installment->>'mesVencimento')::date
     >= date_trunc('month', v_contract.cancelled_at at time zone 'America/Sao_Paulo')::date then
    return jsonb_build_object('accrued', false, 'reason', 'installment_cancelled');
  end if;

  v_amount := (v_installment->>'valorCents')::bigint;
  insert into private.eva_sales_commission_settlements(
    entitlement_id, payment_id, sequence_number, amount_cents, status
  ) values (
    v_entitlement.id, p_payment_id, v_sequence::smallint, v_amount, 'earned'
  ) returning id into v_settlement_id;

  -- A reversão do motor antigo sempre lança o crédito: o débito precisa existir no razão gerencial.
  v_entry_date := coalesce(v_receivable.available_at::date, v_receivable.created_at::date);
  insert into private.eva_finance_management_entries(
    empresa_id, event_key, line_key, entry_date, competence_month, account_code, direction, amount_cents,
    ledger_scope, business_unit_id, contract_id, seller_user_id, source_entity_type, source_entity_id,
    trust_level
  ) values (
    v_entitlement.empresa_id, 'seller_commission:' || v_settlement_id::text, 'earned', v_entry_date,
    date_trunc('month', v_entry_date)::date, '3.03', 'debit', v_amount, 'corporate',
    private.eva_management_business_unit_for_contract(v_contract.id), v_contract.id,
    v_entitlement.seller_user_id, 'eva_sales_commission_settlement', v_settlement_id, 'verified_by_eva'
  )
  on conflict (empresa_id, event_key, line_key) do nothing;

  return jsonb_build_object(
    'accrued', true, 'settlementId', v_settlement_id, 'sequence', v_sequence, 'amountCents', v_amount
  );
end;
$$;
revoke all on function private.eva_bank_owner_rule_accrue(uuid) from public, anon, authenticated, service_role;

create function private.eva_bank_owner_rule_receivable_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status = 'available' and new.reversed_at is null and new.source_contract_id is not null
     and private.eva_bank_payouts_enabled(new.empresa_id) then
    perform private.eva_bank_bridge_safe('owner_rule_accrue', new.payment_id, new.empresa_id);
  end if;
  return null;
end;
$$;
revoke all on function private.eva_bank_owner_rule_receivable_trigger()
  from public, anon, authenticated, service_role;
create trigger eva_bank_owner_rule_accrual
  after insert or update of status, reversed_at on public.eva_finance_receivables
  for each row execute function private.eva_bank_owner_rule_receivable_trigger();

-- Fechamento manual e contrato PJ não podem abrir uma segunda comissão no mesmo contrato.
create function private.eva_bank_owner_rule_entitlement_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.contract_id is not null and new.status <> 'owner_rule' and exists (
    select 1
      from private.eva_sales_commission_entitlements e
     where e.contract_id = new.contract_id and e.status = 'owner_rule'
  ) then
    raise exception 'owner_rule_entitlement_exists' using errcode = '23505';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_bank_owner_rule_entitlement_guard()
  from public, anon, authenticated, service_role;
create trigger eva_bank_owner_rule_entitlement_guard
  before insert on private.eva_sales_commission_entitlements
  for each row execute function private.eva_bank_owner_rule_entitlement_guard();

-- O split acompanha a comissão, em qualquer ordem: pagamento e participação nascem em gatilhos separados.
create function private.eva_sale_split_settlement_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_seller_cents bigint;
begin
  select coalesce(sum(s.amount_cents), 0) into v_seller_cents
    from private.eva_sales_commission_settlements s
   where s.payment_id = new.payment_id and s.status = 'earned' and s.reversed_at is null;
  update private.eva_sale_split_entries e
     set seller_cents = v_seller_cents,
         franchise_net_cents = e.franchise_share_cents - v_seller_cents
   where e.payment_id = new.payment_id and e.status = 'active';
  return null;
end;
$$;
revoke all on function private.eva_sale_split_settlement_trigger()
  from public, anon, authenticated, service_role;
create trigger eva_sale_split_on_settlement
  after insert or update of status on private.eva_sales_commission_settlements
  for each row execute function private.eva_sale_split_settlement_trigger();

commit;
