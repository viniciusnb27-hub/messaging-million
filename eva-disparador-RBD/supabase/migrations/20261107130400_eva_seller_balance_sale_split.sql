-- Caixinhas de saldo do vendedor e split por pagamento de venda de franquia (decisões do dono, 06/11/2026).
-- Tudo atrás de eva.bank_payouts, desligada. Nenhum dinheiro se move aqui e nenhum provedor é chamado.
--
-- O que entra (só aditivo):
-- * public.eva_seller_balance_boxes: saldo a liberar (este mês, próximo mês e terceiro mês) e saldo
--   liberado. As parcelas vêm de private.eva_franquia_comissao_calc, a regra do dono: MEI e PJ sem
--   mínimo, CLT só acima do gatilho da franquia, sem tipo de contrato em zero. Liberado é o que a EVA já
--   transferiu para a carteira do vendedor (ordem 'paid'): a EVA não enxerga o saque feito depois.
-- * private.eva_sale_split_entries: uma linha por pagamento com imposto, LSX, vendedor, franquia e Yatta,
--   somando o recebido. Imposto, LSX e participação são os valores congelados em
--   private.eva_franchise_share_entries; nada é recalculado.
--   Decisão 1 de 20261107130020: a Yatta paga o vendedor e desconta da franquia, então
--   franchise_net_cents = participação - comissão, e pode ser negativo nos 3 primeiros meses.
-- * public.eva_sale_split_month: totais e linhas do mês, só para a Diretoria.
--
-- O que não muda: a trava de 20261015065849 continua inteira. O split é registro: não credita franquia,
-- não libera fechamento e não posta no razão gerencial.
-- Fora desta versão: venda de unidade própria (não tem linha de participação com imposto e LSX).
-- A parte do vendedor no split é a comissão ganha naquele pagamento; 20261107130410 cria essa comissão
-- pela regra do dono e mantém o split em dia.
--
-- dono: Diretoria (Ederson) liga eva.bank_payouts por empresa depois da frente de execução.
-- SECURITY DEFINER (justificativa): eva_seller_balance_boxes lê tabelas private e só devolve dados de
-- auth.uid(). eva_sale_split_month lê tabela private e confere C-Level por private.eva_finance_is_c_level.
-- O gatilho grava em tabela sem escrita para o cliente e roda a partir de quem não tem esse acesso (baixa
-- do pagamento). search_path vazio e nomes qualificados, com GRANT restrito em todas.
-- Rollback: forward-fix (desligar a flag; as linhas ficam como trilha).
begin;

create table private.eva_sale_split_entries (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  business_unit_id uuid not null references private.eva_business_units(id) on delete restrict,
  share_entry_id uuid not null unique references private.eva_franchise_share_entries(id) on delete restrict,
  payment_id uuid not null unique references public.eva_finance_payments(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  seller_user_id uuid references auth.users(id) on delete restrict,
  competence_month date not null check (date_trunc('month', competence_month)::date = competence_month),
  gross_cents bigint not null check (gross_cents >= 0),
  tax_cents bigint not null check (tax_cents >= 0),
  lsx_cents bigint not null check (lsx_cents >= 0),
  seller_cents bigint not null check (seller_cents >= 0),
  franchise_share_cents bigint not null check (franchise_share_cents >= 0),
  franchise_net_cents bigint not null,
  yatta_cents bigint not null,
  status text not null default 'active' check (status in ('active', 'reversed')),
  reversed_at timestamptz,
  created_at timestamptz not null default now(),
  constraint eva_sale_split_entries_net check (franchise_net_cents = franchise_share_cents - seller_cents),
  constraint eva_sale_split_entries_total check (
    tax_cents + lsx_cents + seller_cents + franchise_net_cents + yatta_cents = gross_cents
  ),
  constraint eva_sale_split_entries_reversal check ((status = 'reversed') = (reversed_at is not null))
);
create index eva_sale_split_entries_month_idx
  on private.eva_sale_split_entries(empresa_id, competence_month, created_at desc);
create index eva_sale_split_entries_contract_idx
  on private.eva_sale_split_entries(contract_id, competence_month);
alter table private.eva_sale_split_entries enable row level security;
alter table private.eva_sale_split_entries force row level security;
revoke all on table private.eva_sale_split_entries from public, anon, authenticated, service_role;

-- A parte do vendedor é a comissão ganha neste pagamento, a mesma que vai para a carteira.
create function private.eva_sale_split_record(p_share_entry_id uuid)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  v_share private.eva_franchise_share_entries;
  v_unit private.eva_business_units;
  v_contract public.eva_finance_contracts;
  v_paid_at timestamptz;
  v_month date;
  v_seller_cents bigint := 0;
  v_id uuid;
begin
  select * into v_share from private.eva_franchise_share_entries s where s.id = p_share_entry_id;
  if v_share.id is null or v_share.lsx_cost_cents is null then
    return null;
  end if;
  select * into v_unit from private.eva_business_units u where u.id = v_share.business_unit_id;
  select c.* into v_contract
    from public.eva_finance_receivables r
    join public.eva_finance_contracts c on c.id = r.source_contract_id
   where r.payment_id = v_share.payment_id;
  if v_unit.id is null or v_contract.id is null then
    return null;
  end if;

  select coalesce(p.paid_at, r.available_at, r.created_at) into v_paid_at
    from public.eva_finance_receivables r
    join public.eva_finance_payments p on p.id = r.payment_id
   where r.payment_id = v_share.payment_id;
  v_month := date_trunc('month', v_paid_at at time zone 'America/Sao_Paulo')::date;

  select coalesce(sum(st.amount_cents), 0) into v_seller_cents
    from private.eva_sales_commission_settlements st
   where st.payment_id = v_share.payment_id and st.status = 'earned' and st.reversed_at is null;

  insert into private.eva_sale_split_entries(
    empresa_id, business_unit_id, share_entry_id, payment_id, contract_id, seller_user_id,
    competence_month, gross_cents, tax_cents, lsx_cents, seller_cents, franchise_share_cents,
    franchise_net_cents, yatta_cents
  ) values (
    v_share.empresa_id, v_share.business_unit_id, v_share.id, v_share.payment_id, v_contract.id,
    v_contract.seller_user_id, v_month, v_share.gross_received_cents, v_share.tax_cents,
    v_share.lsx_cost_cents, v_seller_cents, v_share.share_cents,
    v_share.share_cents - v_seller_cents,
    v_share.gross_received_cents - v_share.tax_cents - v_share.lsx_cost_cents - v_share.share_cents
  )
  on conflict (share_entry_id) do nothing
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function private.eva_sale_split_record(uuid) from public, anon, authenticated, service_role;

create function private.eva_sale_split_reverse(p_share_entry_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
begin
  update private.eva_sale_split_entries e
     set status = 'reversed', reversed_at = now()
   where e.share_entry_id = p_share_entry_id and e.status = 'active';
end;
$$;
revoke all on function private.eva_sale_split_reverse(uuid) from public, anon, authenticated, service_role;

-- O split segue a regra das outras pontes: falha aqui nunca derruba a baixa do pagamento.
alter table private.eva_bank_bridge_failures
  drop constraint eva_bank_bridge_failures_action_check;
alter table private.eva_bank_bridge_failures
  add constraint eva_bank_bridge_failures_action_check check (action in (
    'settlement_bridge', 'settlement_reverse', 'contract_cancel', 'share_credit', 'share_reverse',
    'sale_split', 'sale_split_reverse', 'owner_rule_accrue'
  ));

create or replace function private.eva_bank_bridge_safe(p_action text, p_source_id uuid, p_empresa_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_action = 'settlement_bridge' then
    perform private.eva_bank_settlement_bridge(p_source_id);
  elsif p_action = 'settlement_reverse' then
    perform private.eva_bank_settlement_reverse(p_source_id);
  elsif p_action = 'contract_cancel' then
    perform private.eva_bank_contract_cancel_settlements(p_source_id);
  elsif p_action = 'share_credit' then
    perform private.eva_bank_share_credit(p_source_id);
  elsif p_action = 'share_reverse' then
    perform private.eva_bank_share_reverse(p_source_id);
  elsif p_action = 'sale_split' then
    perform private.eva_sale_split_record(p_source_id);
  elsif p_action = 'sale_split_reverse' then
    perform private.eva_sale_split_reverse(p_source_id);
  elsif p_action = 'owner_rule_accrue' then
    perform private.eva_bank_owner_rule_accrue(p_source_id);
  else
    raise exception 'bank_bridge_action_invalid' using errcode = '22023';
  end if;
  update private.eva_bank_bridge_failures f
     set resolved_at = now()
   where f.action = p_action and f.source_id = p_source_id and f.resolved_at is null;
exception when others then
  insert into private.eva_bank_bridge_failures(action, source_id, empresa_id, error_code, error_message)
  values (p_action, p_source_id, p_empresa_id, sqlstate, left(sqlerrm, 500))
  on conflict (action, source_id) do update
    set error_code = excluded.error_code,
        error_message = excluded.error_message,
        attempts = private.eva_bank_bridge_failures.attempts + 1,
        last_failed_at = now(),
        resolved_at = null;
end;
$$;
revoke all on function private.eva_bank_bridge_safe(text, uuid, uuid)
  from public, anon, authenticated, service_role;

create function private.eva_sale_split_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if private.eva_bank_payouts_enabled(new.empresa_id) then
      perform private.eva_bank_bridge_safe('sale_split', new.id, new.empresa_id);
    end if;
  elsif new.status = 'reversed' and old.status is distinct from 'reversed' then
    perform private.eva_bank_bridge_safe('sale_split_reverse', new.id, new.empresa_id);
  end if;
  return null;
end;
$$;
revoke all on function private.eva_sale_split_trigger() from public, anon, authenticated, service_role;
create trigger eva_sale_split_on_share
  after insert or update of status on private.eva_franchise_share_entries
  for each row execute function private.eva_sale_split_trigger();

create function public.eva_seller_balance_boxes(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_month date := date_trunc('month', now() at time zone 'America/Sao_Paulo')::date;
  v_count integer;
  v_unit private.eva_business_units;
  v_current bigint := 0;
  v_next bigint := 0;
  v_third bigint := 0;
  v_released bigint := 0;
  v_debt bigint := 0;
begin
  if v_actor is null or not coalesce(private.eva_is_member(p_empresa_id, v_actor), false) then
    raise exception 'seller_session_required' using errcode = '42501';
  end if;
  if not private.eva_bank_payouts_enabled(p_empresa_id) then
    return jsonb_build_object('enabled', false, 'externalEffects', false);
  end if;

  select coalesce(sum(p.amount_cents), 0) into v_released
    from public.eva_finance_payouts p
   where p.empresa_id = p_empresa_id
     and p.beneficiary_user_id = v_actor
     and p.status = 'paid';
  v_debt := coalesce((public.eva_bank_my_account()->>'debtCents')::bigint, 0);

  select count(*) into v_count
    from private.eva_business_units u
    join public.commercial_team_members m
      on m.team_id = u.source_commercial_team_id and m.seller_user_id = v_actor and m.active
   where u.empresa_id = p_empresa_id
     and u.active
     and u.commercial_model = 'mobimedical_revenda_20261004';
  if v_count <> 1 then
    return jsonb_build_object(
      'enabled', true, 'status', 'not_franchise_seller', 'currentMonthCents', 0,
      'nextMonthCents', 0, 'thirdMonthCents', 0, 'releasedCents', v_released,
      'debtCents', v_debt, 'externalEffects', false
    );
  end if;
  select u.* into v_unit
    from private.eva_business_units u
    join public.commercial_team_members m
      on m.team_id = u.source_commercial_team_id and m.seller_user_id = v_actor and m.active
   where u.empresa_id = p_empresa_id
     and u.active
     and u.commercial_model = 'mobimedical_revenda_20261004';

  select coalesce(sum((i.value->>'valorCents')::bigint) filter (
           where (i.value->>'mesVencimento')::date = v_month
         ), 0),
         coalesce(sum((i.value->>'valorCents')::bigint) filter (
           where (i.value->>'mesVencimento')::date = (v_month + interval '1 month')::date
         ), 0),
         coalesce(sum((i.value->>'valorCents')::bigint) filter (
           where (i.value->>'mesVencimento')::date = (v_month + interval '2 months')::date
         ), 0)
    into v_current, v_next, v_third
    from jsonb_array_elements(
      private.eva_franquia_comissao_calc(p_empresa_id, v_unit, v_actor, v_month)
    ) seller_row
    cross join lateral jsonb_array_elements(seller_row.value->'parcelas') i
   where i.value->>'status' <> 'cancelada'
     -- Parcela já transferida ou quitada por abatimento saiu do a liberar.
     and not exists (
       select 1
         from private.eva_sales_commission_entitlements e
         join private.eva_sales_commission_settlements s on s.entitlement_id = e.id
         join public.eva_finance_wallet_entries w on w.source_settlement_id = s.id
        where e.contract_id = (i.value->>'contractId')::uuid
          and s.sequence_number = (i.value->>'parcela')::smallint
          and w.status = 'withdrawn'
     );

  return jsonb_build_object(
    'enabled', true,
    'status', 'ok',
    'currentMonthCents', v_current,
    'nextMonthCents', v_next,
    'thirdMonthCents', v_third,
    'releasedCents', v_released,
    'debtCents', v_debt,
    'externalEffects', false
  );
end;
$$;
revoke all on function public.eva_seller_balance_boxes(uuid) from public, anon;
grant execute on function public.eva_seller_balance_boxes(uuid) to authenticated;

create function public.eva_sale_split_month(p_empresa_id uuid, p_month date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_month date := coalesce(p_month, date_trunc('month', now() at time zone 'America/Sao_Paulo')::date);
  v_totals jsonb;
begin
  if auth.uid() is null or not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'sale_split_forbidden' using errcode = '42501';
  end if;
  if date_trunc('month', v_month)::date <> v_month then
    raise exception 'sale_split_month_invalid' using errcode = '22023';
  end if;
  if not private.eva_bank_payouts_enabled(p_empresa_id) then
    return jsonb_build_object('enabled', false, 'externalEffects', false);
  end if;
  select jsonb_build_object(
    'grossCents', coalesce(sum(e.gross_cents), 0),
    'taxCents', coalesce(sum(e.tax_cents), 0),
    'lsxCents', coalesce(sum(e.lsx_cents), 0),
    'sellerCents', coalesce(sum(e.seller_cents), 0),
    'franchiseNetCents', coalesce(sum(e.franchise_net_cents), 0),
    'yattaCents', coalesce(sum(e.yatta_cents), 0),
    'count', count(*)
  ) into v_totals
    from private.eva_sale_split_entries e
   where e.empresa_id = p_empresa_id
     and e.competence_month = v_month
     and e.status = 'active';
  return jsonb_build_object(
    'enabled', true, 'periodMonth', v_month, 'totals', v_totals, 'externalEffects', false
  );
end;
$$;
revoke all on function public.eva_sale_split_month(uuid, date) from public, anon;
grant execute on function public.eva_sale_split_month(uuid, date) to authenticated;

commit;
