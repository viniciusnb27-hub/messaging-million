-- Regra do dono: a comissão cancelada entra na hora no saldo, como negativo, e mostra a venda.
-- * eva_bank_my_account passa a devolver negativeBalanceCents e cancellations. O saldo inclui a
--   comissão em envio ('awaiting_payout_outcome'): se o pagamento falhar, o débito vira 'voided' e
--   sai do saldo. debtCents segue igual: é o que o abatimento já pode baixar.
-- * eva_franchise_balance passa a devolver saleLabel em cada lançamento ligado a uma comissão.
-- Só leitura: nenhuma tabela nem regra de movimento muda aqui.
-- SECURITY DEFINER (justificativa): as duas RPCs já eram DEFINER, leem tabelas private e só devolvem
-- dados de auth.uid() ou do que a regra da franquia deixa ler. search_path vazio e GRANT restrito.
begin;

create function private.eva_bank_sale_label(p_settlement_id uuid)
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce((
    select 'Contrato ' || ct.contract_number || ' · ' || cu.legal_name
      from private.eva_sales_commission_settlements s
      join private.eva_sales_commission_entitlements e on e.id = s.entitlement_id
      left join public.eva_finance_payments p on p.id = s.payment_id
      left join public.eva_finance_installments i on i.id = p.installment_id
      join public.eva_finance_contracts ct on ct.id = coalesce(e.contract_id, i.contract_id)
      join public.eva_finance_customers cu on cu.id = ct.customer_id
     where s.id = p_settlement_id
  ), 'Venda não identificada');
$$;
revoke all on function private.eva_bank_sale_label(uuid) from public, anon, authenticated, service_role;

create or replace function public.eva_bank_my_account()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_status text;
  v_masked text;
  v_provider text;
  v_debt bigint;
  v_open bigint;
  v_cancellations jsonb;
begin
  if v_user is null then
    raise exception 'bank_session_required' using errcode = '42501';
  end if;
  if not private.eva_bank_payouts_enabled_for_me() then
    return jsonb_build_object(
      'status', 'disabled', 'pixKeyMasked', null, 'provider', null, 'debtCents', 0,
      'negativeBalanceCents', 0, 'cancellations', '[]'::jsonb
    );
  end if;
  -- Débito que o abatimento já pode baixar: comissão cancelada já paga menos o que foi baixado.
  select coalesce(sum((c.allocation ->> 'sellerCents')::bigint), 0)
         - coalesce((
             select sum(o.amount_cents)
               from public.eva_bank_clawback_offsets o
              where o.seller_user_id = v_user and o.status = 'settled'
           ), 0)
    into v_debt
    from public.eva_bank_commission_clawbacks c
   where c.seller_user_id = v_user
     and c.status = 'allocated';
  -- O que ainda espera o resultado do pagamento ou a alocação também entra no saldo na hora.
  select coalesce(sum(c.amount_cents), 0)
    into v_open
    from public.eva_bank_commission_clawbacks c
   where c.seller_user_id = v_user
     and c.status in ('awaiting_payout_outcome', 'pending_allocation');
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', r.id,
      'saleLabel', private.eva_bank_sale_label(r.settlement_id),
      'amountCents', -r.amount_cents,
      'reason', r.reason,
      'status', r.status,
      'createdAt', r.created_at
    ) order by r.created_at desc, r.id), '[]'::jsonb)
    into v_cancellations
    from (
      select c.id, c.settlement_id, c.amount_cents, c.reason, c.status, c.created_at
        from public.eva_bank_commission_clawbacks c
       where c.seller_user_id = v_user
         and c.status <> 'voided'
       order by c.created_at desc, c.id
       limit 50
    ) r;
  select a.status, a.pix_key_masked, a.provider
    into v_status, v_masked, v_provider
    from public.eva_bank_accounts a
   where a.owner_kind = 'person'
     and a.user_id = v_user
     and a.status in ('pending_validation', 'active', 'blocked');
  return jsonb_build_object(
    'status', coalesce(v_status, 'missing'),
    'pixKeyMasked', v_masked,
    'provider', v_provider,
    'debtCents', greatest(coalesce(v_debt, 0), 0),
    'negativeBalanceCents', -(greatest(coalesce(v_debt, 0), 0) + v_open),
    'cancellations', v_cancellations
  );
end;
$$;
revoke all on function public.eva_bank_my_account() from public, anon;
grant execute on function public.eva_bank_my_account() to authenticated;

create or replace function public.eva_franchise_balance(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_balance bigint;
  v_entries jsonb;
begin
  if auth.uid() is null then
    raise exception 'bank_session_required' using errcode = '42501';
  end if;
  if not private.eva_bank_payouts_enabled(p_empresa_id) then
    return jsonb_build_object('balanceCents', 0, 'entries', '[]'::jsonb, 'enabled', false);
  end if;
  -- DEFINER ignora a RLS: o filtro abaixo é a mesma regra da policy.
  select coalesce(sum(l.amount_cents), 0)::bigint into v_balance
    from public.eva_franchise_ledger_entries l
   where l.empresa_id = p_empresa_id
     and private.eva_bank_can_read_franchise_ledger(l.empresa_id, l.business_unit_id);
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', r.id,
      'kind', r.kind,
      'amountCents', r.amount_cents,
      'createdAt', r.created_at,
      'description', r.description,
      'businessUnitId', r.business_unit_id,
      'saleLabel', case when r.settlement_id is not null
        then private.eva_bank_sale_label(r.settlement_id) end
    ) order by r.created_at desc, r.id), '[]'::jsonb)
    into v_entries
    from (
      select l.id, l.kind, l.amount_cents, l.created_at, l.description, l.business_unit_id,
             l.settlement_id
        from public.eva_franchise_ledger_entries l
       where l.empresa_id = p_empresa_id
         and private.eva_bank_can_read_franchise_ledger(l.empresa_id, l.business_unit_id)
       order by l.created_at desc, l.id
       limit 200
    ) r;
  return jsonb_build_object('balanceCents', v_balance, 'entries', v_entries, 'enabled', true);
end;
$$;
revoke all on function public.eva_franchise_balance(uuid) from public, anon;
grant execute on function public.eva_franchise_balance(uuid) to authenticated;

commit;
