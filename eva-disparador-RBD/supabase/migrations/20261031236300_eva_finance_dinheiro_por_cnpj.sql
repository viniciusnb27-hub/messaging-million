-- F10 (Trem 47): painel "dinheiro por CNPJ" da Diretoria. Só leitura, atrás da flag DESLIGADA
-- eva.finance_dinheiro_por_cnpj (lida na empresa aberta na tela) e só para o dono único da Eva.
--
-- Por empresa e conta de cobrança (private.eva_billing_accounts, 20261023130600):
--   receita do mês  = parcelas com vencimento no mês (menos as canceladas e as estornadas);
--   recebido no mês = pagamentos confirmados no mês (data de São Paulo);
--   a receber       = parcelas em aberto (pendentes, atrasadas ou pagas em parte) menos o que já
--                     foi pago nelas (pagamentos confirmados), e quanto disso já venceu.
-- Separa o dinheiro PRÓPRIO (conta da plataforma: owner_kind 'platform', e os contratos sem
-- conta, que são a conta legada da EVA usada pela MobiMedical) do dinheiro de CLIENTE
-- (owner_kind 'customer': o CNPJ do cliente cobra os clientes dele na conta dele).
--
-- SECURITY DEFINER (justificativa): lê o schema private (contas de cobrança), que nenhum papel
-- da API alcança. Só o dono único (private.eva_is_active_single_owner); EXECUTE só para
-- authenticated. Não devolve nome de segredo, chave nem dado de pessoa. search_path vazio.
begin;

-- dono: a Diretoria (dono da Eva) liga e desliga eva.finance_dinheiro_por_cnpj.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.finance_dinheiro_por_cnpj', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create function public.eva_finance_cnpj_money_summary(p_empresa_id uuid, p_period_month date default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_today date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
  v_month date := coalesce(p_period_month, date_trunc('month', v_today)::date);
  v_last date;
  v_start timestamptz;
  v_end timestamptz;
  v_rows jsonb;
begin
  if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_is_active_single_owner(auth.uid()) then
    raise exception 'finance_cnpj_money_access_denied' using errcode='42501';
  end if;
  if p_empresa_id is null or date_trunc('month', v_month)::date <> v_month then
    raise exception 'finance_cnpj_money_invalid_input' using errcode='22023';
  end if;
  if not coalesce(private.eva_chips_flag(p_empresa_id, 'eva.finance_dinheiro_por_cnpj'), false) then
    return jsonb_build_object('enabled', false, 'periodMonth', v_month, 'rows', '[]'::jsonb, 'externalEffects', false);
  end if;
  v_last := (v_month + interval '1 month' - interval '1 day')::date;
  v_start := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';

  with open_inst as (
    select i.id, i.empresa_id, i.due_date, i.amount_cents, i.status, c.billing_account_id,
           greatest(i.amount_cents - coalesce((select sum(p.amount_cents) from public.eva_finance_payments p
             where p.installment_id=i.id and p.empresa_id=i.empresa_id and p.status='confirmed'), 0), 0) as remaining
      from public.eva_finance_installments i
      join public.eva_finance_contracts c on c.id=i.contract_id and c.empresa_id=i.empresa_id
  ), inst as (
    select empresa_id, billing_account_id,
           coalesce(sum(amount_cents) filter (where due_date between v_month and v_last and status not in ('cancelled', 'refunded')), 0) as revenue,
           coalesce(sum(remaining) filter (where status in ('pending', 'overdue', 'partial')), 0) as open_cents,
           coalesce(sum(remaining) filter (where status in ('pending', 'overdue', 'partial') and due_date < v_today), 0) as overdue_cents
      from open_inst
     group by empresa_id, billing_account_id
  ), pay as (
    select p.empresa_id, c.billing_account_id, coalesce(sum(p.amount_cents), 0) as received
      from public.eva_finance_payments p
      join public.eva_finance_installments i on i.id=p.installment_id and i.empresa_id=p.empresa_id
      join public.eva_finance_contracts c on c.id=i.contract_id and c.empresa_id=p.empresa_id
     where p.status='confirmed' and p.paid_at >= v_start and p.paid_at < v_end
     group by p.empresa_id, c.billing_account_id
  ), merged as (
    select coalesce(inst.empresa_id, pay.empresa_id) as empresa_id,
           coalesce(inst.billing_account_id, pay.billing_account_id) as billing_account_id,
           coalesce(inst.revenue, 0) as revenue, coalesce(pay.received, 0) as received,
           coalesce(inst.open_cents, 0) as open_cents, coalesce(inst.overdue_cents, 0) as overdue_cents
      from inst full join pay
        on pay.empresa_id=inst.empresa_id and pay.billing_account_id is not distinct from inst.billing_account_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'empresaId', m.empresa_id, 'empresaName', co.name,
      'billingAccountId', m.billing_account_id,
      'ownerKind', coalesce(a.owner_kind, 'platform'),
      'legacyAccount', m.billing_account_id is null,
      'legalDocument', coalesce(a.legal_document, t.cnpj),
      'legalName', coalesce(a.legal_name, t.legal_name, co.name),
      'environment', a.environment, 'accountStatus', a.status,
      'revenueCents', m.revenue, 'receivedCents', m.received,
      'openCents', m.open_cents, 'overdueCents', m.overdue_cents)
      order by coalesce(a.owner_kind, 'platform') desc, co.name, m.billing_account_id), '[]'::jsonb)
    into v_rows
    from merged m
    join public.crm_empresas co on co.id=m.empresa_id
    left join private.eva_billing_accounts a on a.id=m.billing_account_id
    left join public.eva_finance_tenant_legal_identities t on t.empresa_id=m.empresa_id
   where m.revenue <> 0 or m.received <> 0 or m.open_cents <> 0;

  return jsonb_build_object(
    'enabled', true,
    'periodMonth', v_month,
    'rows', v_rows,
    'totals', jsonb_build_object(
      'own', (select jsonb_build_object(
          'revenueCents', coalesce(sum((x->>'revenueCents')::bigint), 0),
          'receivedCents', coalesce(sum((x->>'receivedCents')::bigint), 0),
          'openCents', coalesce(sum((x->>'openCents')::bigint), 0),
          'overdueCents', coalesce(sum((x->>'overdueCents')::bigint), 0))
        from jsonb_array_elements(v_rows) x where x->>'ownerKind'='platform'),
      'customer', (select jsonb_build_object(
          'revenueCents', coalesce(sum((x->>'revenueCents')::bigint), 0),
          'receivedCents', coalesce(sum((x->>'receivedCents')::bigint), 0),
          'openCents', coalesce(sum((x->>'openCents')::bigint), 0),
          'overdueCents', coalesce(sum((x->>'overdueCents')::bigint), 0))
        from jsonb_array_elements(v_rows) x where x->>'ownerKind'='customer')),
    'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_cnpj_money_summary(uuid, date) from public, anon, service_role;
grant execute on function public.eva_finance_cnpj_money_summary(uuid, date) to authenticated;

notify pgrst, 'reload schema';
commit;
