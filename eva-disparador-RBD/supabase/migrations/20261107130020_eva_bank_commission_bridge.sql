-- Ponte da comissão para o saldo a pagar, razão da franquia e cancelamento com desconto.
-- Tudo atrás de eva.bank_payouts (20261107130000), desligada. Nenhum dinheiro se move aqui.
--
-- Decisões do dono (05/11/2026) que esta migration aplica:
-- 1. A Yatta paga o vendedor, inclusive de franquia, e desconta da franquia em tempo real, sem limite:
--    a comissão vira débito no razão assim que nasce o saldo a pagar.
-- 2. CLT não passa pela folha: a ponte não olha o tipo de contrato.
-- 3. Cancelamento depois de pago: quem recebeu a comissão perde o que recebeu, sem rateio. A regra
--    mora só em private.eva_bank_clawback_allocation: o vendedor devolve e a franquia recebe de volta.
-- 5. Quórum 1: a ordem nasce com quorum_required = 1 e eva_payout_approve usa
--    eva_finance_review_payout, que já barra quem aprova o próprio pagamento.
-- 6. Razão separado: public.eva_franchise_ledger_entries lê o que está congelado em
--    private.eva_franchise_share_entries (referências de imposto e LSX já na EVA). A trava de
--    20261015065849 continua inteira: nada aqui cria saldo com source_franchise_closing_id, nem
--    posta participação no razão gerencial, nem libera fechamento.
--
-- O que entra:
-- * private.eva_bank_settlement_bridge: comissão ganha vira saldo 'available', ordem 'requested' e
--   débito no razão. Reexecutar não duplica nada (três índices únicos).
-- * private.eva_bank_settlement_reverse: comissão revertida desfaz o que ainda não foi pago; o que já
--   foi pago vira public.eva_bank_commission_clawbacks; o que está em envio espera o resultado.
-- * gatilho no contrato: cancelar reverte só as comissões do mês do cancelamento em diante, a regra
--   de docs/empresa/comissoes-e-franquia.md §4.
-- * private.eva_bank_bridge_failures: estes gatilhos rodam dentro da baixa do pagamento. Uma falha
--   aqui nunca derruba a baixa: fica registrada e public.eva_bank_bridge_retry repete.
--
-- Só comissão e participação criadas com a flag ligada entram. O histórico não entra de propósito:
-- ele foi pago fora da EVA (comissoes-e-franquia.md §8). Reversão e resultado de ordem não olham a
-- flag, para desligar não deixar dinheiro pendurado.
--
-- SECURITY DEFINER (justificativa): as funções de gatilho e a ponte gravam em tabelas sem escrita
-- para o cliente e leem schema private, e rodam a partir de quem não tem esse acesso (baixa do
-- pagamento). eva_bank_can_read_franchise_ledger é a checagem da RLS e só devolve booleano para
-- auth.uid(). eva_bank_bridge_retry tem GRANT só para service_role. search_path vazio em todas.
-- eva_franchise_balance, eva_payout_pending_list e eva_payout_approve são DEFINER porque authenticated
-- não tem USAGE no schema private; cada uma confere o acesso por auth.uid() antes de ler ou gravar.
-- Rollback: forward-fix (desligar a flag; razão e saldos ficam como trilha).
begin;

create table public.eva_franchise_ledger_entries (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  business_unit_id uuid not null references private.eva_business_units(id) on delete restrict,
  kind text not null check (kind in (
    'share_credit', 'share_reversal', 'commission_advance', 'commission_reversal', 'clawback_release'
  )),
  -- Positivo é crédito da franquia; negativo é débito. O saldo é a soma, sem coluna acumulada.
  amount_cents bigint not null check (amount_cents <> 0),
  event_key text not null unique check (char_length(event_key) between 8 and 120),
  description text not null check (char_length(btrim(description)) between 3 and 200),
  settlement_id uuid references private.eva_sales_commission_settlements(id) on delete restrict,
  share_entry_id uuid references private.eva_franchise_share_entries(id) on delete restrict,
  created_at timestamptz not null default clock_timestamp()
);
create index eva_franchise_ledger_entries_unit_idx
  on public.eva_franchise_ledger_entries(empresa_id, business_unit_id, created_at desc);

create table public.eva_bank_commission_clawbacks (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  settlement_id uuid not null unique references private.eva_sales_commission_settlements(id) on delete restrict,
  wallet_entry_id uuid not null references public.eva_finance_wallet_entries(id) on delete restrict,
  payout_id uuid references public.eva_finance_payouts(id) on delete restrict,
  seller_user_id uuid not null references public.profiles(id) on delete restrict,
  business_unit_id uuid references private.eva_business_units(id) on delete restrict,
  amount_cents bigint not null check (amount_cents > 0),
  status text not null check (status in (
    'awaiting_payout_outcome', 'pending_allocation', 'allocated', 'voided'
  )),
  reason text not null check (char_length(btrim(reason)) between 3 and 500),
  allocation jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index eva_bank_commission_clawbacks_empresa_idx
  on public.eva_bank_commission_clawbacks(empresa_id, status, created_at desc);
create index eva_bank_commission_clawbacks_payout_idx
  on public.eva_bank_commission_clawbacks(payout_id)
  where status = 'awaiting_payout_outcome';

create table private.eva_bank_bridge_failures (
  id uuid primary key default gen_random_uuid(),
  action text not null check (action in (
    'settlement_bridge', 'settlement_reverse', 'contract_cancel', 'share_credit', 'share_reverse'
  )),
  source_id uuid not null,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  error_code text not null,
  error_message text not null,
  attempts integer not null default 1,
  first_failed_at timestamptz not null default now(),
  last_failed_at timestamptz not null default now(),
  resolved_at timestamptz,
  unique (action, source_id)
);
create index eva_bank_bridge_failures_open_idx
  on private.eva_bank_bridge_failures(first_failed_at)
  where resolved_at is null;

create function private.eva_bank_can_read_franchise_ledger(p_empresa_id uuid, p_business_unit_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.eva_finance_is_c_level(p_empresa_id)
      or private.eva_business_unit_can_access_scoped(
        p_empresa_id, (select auth.uid()), p_business_unit_id,
        'franchise.read.all', 'franchise.finance.own.read'
      );
$$;
revoke all on function private.eva_bank_can_read_franchise_ledger(uuid, uuid)
  from public, anon, authenticated, service_role;
grant execute on function private.eva_bank_can_read_franchise_ledger(uuid, uuid) to authenticated;

alter table public.eva_franchise_ledger_entries enable row level security;
create policy eva_patient_auth_lock on public.eva_franchise_ledger_entries
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_franchise_ledger_entries_read on public.eva_franchise_ledger_entries
  for select to authenticated
  using (private.eva_bank_can_read_franchise_ledger(empresa_id, business_unit_id));
revoke all on table public.eva_franchise_ledger_entries from public, anon, authenticated;
grant select on table public.eva_franchise_ledger_entries to authenticated, service_role;

alter table public.eva_bank_commission_clawbacks enable row level security;
create policy eva_patient_auth_lock on public.eva_bank_commission_clawbacks
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_bank_commission_clawbacks_c_level_read on public.eva_bank_commission_clawbacks
  for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));
create policy eva_bank_commission_clawbacks_own_read on public.eva_bank_commission_clawbacks
  for select to authenticated
  using (seller_user_id = (select auth.uid()));
create policy eva_bank_commission_clawbacks_unit_read on public.eva_bank_commission_clawbacks
  for select to authenticated
  using (
    business_unit_id is not null
    and private.eva_bank_can_read_franchise_ledger(empresa_id, business_unit_id)
  );
revoke all on table public.eva_bank_commission_clawbacks from public, anon, authenticated;
grant select on table public.eva_bank_commission_clawbacks to authenticated, service_role;

alter table private.eva_bank_bridge_failures enable row level security;
create policy eva_bank_bridge_failures_deny on private.eva_bank_bridge_failures
  for all to authenticated using (false) with check (false);
revoke all on table private.eva_bank_bridge_failures from public, anon, authenticated, service_role;

create function private.eva_franchise_ledger_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'eva_franchise_ledger_append_only' using errcode = '55000';
end;
$$;
revoke all on function private.eva_franchise_ledger_append_only() from public, anon, authenticated, service_role;
create trigger eva_franchise_ledger_append_only
  before update or delete on public.eva_franchise_ledger_entries
  for each row execute function private.eva_franchise_ledger_append_only();

-- Mesma precedência da participação: a origem carimbada no contrato ganha; a atribuição é o fallback.
-- Unidade própria da Yatta não tem razão: só franquia externa é debitada.
create function private.eva_bank_franchise_unit_for_contract(p_contract_id uuid)
returns uuid
language plpgsql
stable
set search_path = ''
as $$
declare
  v_contract public.eva_finance_contracts;
  v_unit_id uuid;
begin
  select * into v_contract from public.eva_finance_contracts c where c.id = p_contract_id;
  if v_contract.id is null then
    return null;
  end if;
  v_unit_id := v_contract.business_unit_id;
  if v_unit_id is null then
    select a.business_unit_id into v_unit_id
      from private.eva_franchise_customer_assignments a
     where a.empresa_id = v_contract.empresa_id
       and a.customer_id = v_contract.customer_id
       and a.active
       and (a.contract_id is null or a.contract_id = v_contract.id)
     order by (a.contract_id = v_contract.id) desc nulls last, a.assigned_at desc
     limit 1;
  end if;
  return (
    select u.id
      from private.eva_business_units u
     where u.id = v_unit_id
       and u.empresa_id = v_contract.empresa_id
       and u.unit_type = 'franchise_external'
  );
end;
$$;
revoke all on function private.eva_bank_franchise_unit_for_contract(uuid)
  from public, anon, authenticated, service_role;

create function private.eva_bank_ledger_post(
  p_empresa_id uuid,
  p_business_unit_id uuid,
  p_kind text,
  p_amount_cents bigint,
  p_event_key text,
  p_description text,
  p_settlement_id uuid default null,
  p_share_entry_id uuid default null
)
returns void
language sql
set search_path = ''
as $$
  insert into public.eva_franchise_ledger_entries(
    empresa_id, business_unit_id, kind, amount_cents, event_key, description, settlement_id, share_entry_id
  ) values (
    p_empresa_id, p_business_unit_id, p_kind, p_amount_cents, p_event_key, p_description,
    p_settlement_id, p_share_entry_id
  )
  on conflict (event_key) do nothing;
$$;
revoke all on function private.eva_bank_ledger_post(uuid, uuid, text, bigint, text, text, uuid, uuid)
  from public, anon, authenticated, service_role;

create function private.eva_bank_settlement_bridge(p_settlement_id uuid)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_settlement private.eva_sales_commission_settlements;
  v_entitlement private.eva_sales_commission_entitlements;
  v_wallet_id uuid;
  v_created boolean := true;
  v_unit_id uuid;
begin
  select * into v_settlement
    from private.eva_sales_commission_settlements s
   where s.id = p_settlement_id
   for update;
  if v_settlement.id is null or v_settlement.status <> 'earned' or v_settlement.reversed_at is not null
     or v_settlement.amount_cents <= 0 then
    return jsonb_build_object('bridged', false, 'reason', 'settlement_not_eligible');
  end if;
  select * into v_entitlement
    from private.eva_sales_commission_entitlements e
   where e.id = v_settlement.entitlement_id;
  if not private.eva_bank_payouts_enabled(v_entitlement.empresa_id) then
    return jsonb_build_object('bridged', false, 'reason', 'flag_off');
  end if;

  -- O motor legado também cria saldo por pagamento. Dois saldos seriam pagamento em dobro.
  if exists (
    select 1
      from public.eva_finance_wallet_entries w
     where w.source_payment_id = v_settlement.payment_id
       and w.beneficiary_user_id = v_entitlement.seller_user_id
       and w.commission_id is not null
       and w.status not in ('rejected', 'reversed')
  ) then
    raise exception 'bank_legacy_commission_conflict' using errcode = '23505';
  end if;

  insert into public.eva_finance_wallet_entries(
    empresa_id, beneficiary_user_id, source_payment_id, entry_kind, amount_cents,
    sequence_number, sequence_total, status, approval_reason, available_at, source_settlement_id
  ) values (
    v_entitlement.empresa_id, v_entitlement.seller_user_id, v_settlement.payment_id, 'commission',
    v_settlement.amount_cents, v_settlement.sequence_number, 3, 'available',
    'Comissão ganha; o pagamento depende da aprovação da Diretoria', now(), v_settlement.id
  )
  on conflict (source_settlement_id) where source_settlement_id is not null do nothing
  returning id into v_wallet_id;
  if v_wallet_id is null then
    v_created := false;
    select w.id into v_wallet_id
      from public.eva_finance_wallet_entries w
     where w.source_settlement_id = v_settlement.id;
  end if;

  -- Chave ligada à comissão: reexecutar a ponte nunca abre outra ordem, nem depois de cancelada.
  insert into public.eva_finance_payouts(
    empresa_id, beneficiary_user_id, amount_cents, status, justification,
    wallet_entry_id, quorum_required, idempotency_key
  ) values (
    v_entitlement.empresa_id, v_entitlement.seller_user_id, v_settlement.amount_cents, 'requested',
    'Comissão ganha', v_wallet_id, 1, 'eva-settlement:' || v_settlement.id::text
  )
  on conflict (idempotency_key) where idempotency_key is not null do nothing;

  v_unit_id := private.eva_bank_franchise_unit_for_contract(v_entitlement.contract_id);
  if v_unit_id is not null then
    perform private.eva_bank_ledger_post(
      v_entitlement.empresa_id, v_unit_id, 'commission_advance', -v_settlement.amount_cents,
      'commission_advance:' || v_settlement.id::text, 'Comissão de vendedor adiantada pela Yatta',
      v_settlement.id
    );
  end if;
  if v_created then
    perform private.eva_finance_audit(
      v_entitlement.empresa_id, 'bank.settlement_bridged', 'wallet_entry', v_wallet_id,
      'Comissão ganha', null,
      jsonb_build_object(
        'settlementId', v_settlement.id, 'amountCents', v_settlement.amount_cents,
        'businessUnitId', v_unit_id, 'externalEffects', false
      )
    );
  end if;
  return jsonb_build_object('bridged', true, 'created', v_created, 'walletEntryId', v_wallet_id);
end;
$$;
revoke all on function private.eva_bank_settlement_bridge(uuid) from public, anon, authenticated, service_role;

-- ÚNICO PONTO da divisão do desconto (decisão 3): quem recebeu a comissão perde o que recebeu.
-- Cada débito é de uma comissão de um recebedor, então ele devolve o valor inteiro.
-- Devolve linhas party in ('seller','franchise','yatta','unallocated') que somam o valor do débito.
-- Com 'unallocated', o débito fica pendente e não mexe em saldo nenhum.
create function private.eva_bank_clawback_allocation(p_clawback public.eva_bank_commission_clawbacks)
returns table (party text, amount_cents bigint)
language sql
stable
set search_path = ''
as $$
  select 'seller'::text, p_clawback.amount_cents;
$$;
revoke all on function private.eva_bank_clawback_allocation(public.eva_bank_commission_clawbacks)
  from public, anon, authenticated, service_role;

create function private.eva_bank_clawback_apply(p_clawback_id uuid)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_clawback public.eva_bank_commission_clawbacks;
  v_seller bigint;
  v_franchise bigint;
  v_yatta bigint;
  v_unallocated bigint;
begin
  select * into v_clawback
    from public.eva_bank_commission_clawbacks c
   where c.id = p_clawback_id
   for update;
  if v_clawback.id is null or v_clawback.status <> 'pending_allocation' then
    return jsonb_build_object('applied', false, 'reason', 'clawback_not_pending');
  end if;
  select
    coalesce(sum(a.amount_cents) filter (where a.party = 'seller'), 0),
    coalesce(sum(a.amount_cents) filter (where a.party = 'franchise'), 0),
    coalesce(sum(a.amount_cents) filter (where a.party = 'yatta'), 0),
    coalesce(sum(a.amount_cents) filter (where a.party = 'unallocated'), 0)
    into v_seller, v_franchise, v_yatta, v_unallocated
    from private.eva_bank_clawback_allocation(v_clawback) a;
  if v_seller + v_franchise + v_yatta + v_unallocated <> v_clawback.amount_cents
     or least(v_seller, v_franchise, v_yatta, v_unallocated) < 0
     or (v_franchise > 0 and v_clawback.business_unit_id is null) then
    raise exception 'bank_clawback_allocation_invalid' using errcode = '22023';
  end if;
  if v_unallocated > 0 then
    return jsonb_build_object('applied', false, 'reason', 'allocation_pending');
  end if;

  -- A franquia já carrega a comissão inteira no razão: devolve a parte que não ficou com ela.
  if v_clawback.business_unit_id is not null and v_clawback.amount_cents > v_franchise then
    perform private.eva_bank_ledger_post(
      v_clawback.empresa_id, v_clawback.business_unit_id, 'clawback_release',
      v_clawback.amount_cents - v_franchise, 'clawback_release:' || v_clawback.id::text,
      'Comissão cancelada: parte devolvida à franquia', v_clawback.settlement_id
    );
  end if;
  if v_seller > 0 then
    insert into public.eva_finance_wallet_entries(
      empresa_id, beneficiary_user_id, entry_kind, amount_cents, status, approval_reason, available_at
    ) values (
      v_clawback.empresa_id, v_clawback.seller_user_id, 'reversal', -v_seller, 'available',
      'Desconto de comissão já paga: ' || v_clawback.reason, now()
    );
  end if;
  update public.eva_bank_commission_clawbacks
     set status = 'allocated',
         allocation = jsonb_build_object(
           'sellerCents', v_seller, 'franchiseCents', v_franchise, 'yattaCents', v_yatta
         ),
         updated_at = now()
   where id = v_clawback.id;
  return jsonb_build_object('applied', true);
end;
$$;
revoke all on function private.eva_bank_clawback_apply(uuid) from public, anon, authenticated, service_role;

-- Comissão que não virou dinheiro: o saldo some e o débito da franquia volta.
create function private.eva_bank_commission_unwind(p_wallet_entry_id uuid, p_settlement_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_ledger public.eva_franchise_ledger_entries;
begin
  update public.eva_finance_wallet_entries
     set status = 'reversed', updated_at = now()
   where id = p_wallet_entry_id;
  select * into v_ledger
    from public.eva_franchise_ledger_entries l
   where l.event_key = 'commission_advance:' || p_settlement_id::text;
  if v_ledger.id is not null then
    perform private.eva_bank_ledger_post(
      v_ledger.empresa_id, v_ledger.business_unit_id, 'commission_reversal', -v_ledger.amount_cents,
      'commission_reversal:' || p_settlement_id::text, 'Comissão cancelada antes do pagamento',
      p_settlement_id
    );
  end if;
end;
$$;
revoke all on function private.eva_bank_commission_unwind(uuid, uuid)
  from public, anon, authenticated, service_role;

create function private.eva_bank_settlement_reverse(p_settlement_id uuid)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_settlement private.eva_sales_commission_settlements;
  v_wallet public.eva_finance_wallet_entries;
  v_payout public.eva_finance_payouts;
  v_reason text;
  v_status text;
  v_clawback_id uuid;
begin
  select * into v_settlement
    from private.eva_sales_commission_settlements s
   where s.id = p_settlement_id
   for update;
  select * into v_wallet
    from public.eva_finance_wallet_entries w
   where w.source_settlement_id = p_settlement_id
   for update;
  if v_wallet.id is null or v_settlement.status <> 'reversed' or v_wallet.status = 'reversed' then
    return jsonb_build_object('reversed', false, 'reason', 'nothing_to_reverse');
  end if;
  v_reason := left(coalesce(nullif(btrim(v_settlement.reversal_reason), ''), 'Comissão cancelada'), 500);

  select * into v_payout
    from public.eva_finance_payouts p
   where p.wallet_entry_id = v_wallet.id
     and p.status in ('requested', 'approved', 'processing', 'uncertain', 'paid')
   for update;

  if v_payout.status in ('processing', 'uncertain', 'paid') or v_wallet.status = 'withdrawn' then
    -- O dinheiro saiu ou pode ter saído: não desfaz nada, abre o débito.
    v_status := case
      when v_payout.status in ('processing', 'uncertain') then 'awaiting_payout_outcome'
      else 'pending_allocation'
    end;
    insert into public.eva_bank_commission_clawbacks(
      empresa_id, settlement_id, wallet_entry_id, payout_id, seller_user_id, business_unit_id,
      amount_cents, status, reason
    ) values (
      v_wallet.empresa_id, v_settlement.id, v_wallet.id, v_payout.id, v_wallet.beneficiary_user_id,
      (select l.business_unit_id from public.eva_franchise_ledger_entries l
        where l.event_key = 'commission_advance:' || v_settlement.id::text),
      v_wallet.amount_cents, v_status, v_reason
    )
    on conflict (settlement_id) do nothing
    returning id into v_clawback_id;
    update public.eva_finance_wallet_entries
       set suspended_at = coalesce(suspended_at, now()), suspension_reason = v_reason, updated_at = now()
     where id = v_wallet.id;
    if v_clawback_id is not null and v_status = 'pending_allocation' then
      perform private.eva_bank_clawback_apply(v_clawback_id);
    end if;
    return jsonb_build_object('reversed', true, 'clawbackId', v_clawback_id, 'status', v_status);
  end if;

  if v_payout.id is not null then
    update public.eva_finance_payouts
       set status = 'cancelled', rejection_reason = v_reason, reviewed_at = now(), updated_at = now()
     where id = v_payout.id;
  end if;
  perform private.eva_bank_commission_unwind(v_wallet.id, v_settlement.id);
  return jsonb_build_object('reversed', true, 'clawbackId', null, 'status', 'unwound');
end;
$$;
revoke all on function private.eva_bank_settlement_reverse(uuid) from public, anon, authenticated, service_role;

-- Regra do §4 de comissoes-e-franquia.md: cancela a parcela do mês do cancelamento em diante; a de
-- mês anterior fica. Parcela k vence k-1 meses depois do mês do primeiro pagamento.
create function private.eva_bank_settlement_cancelled_by_contract(
  p_first_payment_at timestamptz,
  p_sequence_number smallint,
  p_cancelled_at timestamptz
)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select (
    date_trunc('month', p_first_payment_at at time zone 'America/Sao_Paulo')
      + make_interval(months => p_sequence_number - 1)
  ) >= date_trunc('month', p_cancelled_at at time zone 'America/Sao_Paulo');
$$;
revoke all on function private.eva_bank_settlement_cancelled_by_contract(timestamptz, smallint, timestamptz)
  from public, anon, authenticated, service_role;

-- Só toca comissão que já passou pela ponte: com a flag desligada a lista vem vazia.
create function private.eva_bank_contract_cancel_settlements(p_contract_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_contract public.eva_finance_contracts;
  v_payment_id uuid;
begin
  select * into v_contract from public.eva_finance_contracts c where c.id = p_contract_id;
  for v_payment_id in
    select distinct s.payment_id
      from private.eva_sales_commission_settlements s
      join private.eva_sales_commission_entitlements e on e.id = s.entitlement_id
      join public.eva_finance_wallet_entries w on w.source_settlement_id = s.id
     where e.contract_id = p_contract_id
       and s.status = 'earned'
       and private.eva_bank_settlement_cancelled_by_contract(
         coalesce(e.first_payment_at, s.created_at), s.sequence_number,
         coalesce(v_contract.cancelled_at, now())
       )
  loop
    perform private.eva_sales_reverse_settlement_for_payment(
      v_payment_id, coalesce(nullif(btrim(v_contract.cancellation_reason), ''), 'Contrato cancelado')
    );
  end loop;
end;
$$;
revoke all on function private.eva_bank_contract_cancel_settlements(uuid)
  from public, anon, authenticated, service_role;

create function private.eva_bank_share_credit(p_share_entry_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_share private.eva_franchise_share_entries;
begin
  select * into v_share from private.eva_franchise_share_entries s where s.id = p_share_entry_id;
  if v_share.id is null or v_share.status <> 'accrued' or v_share.share_cents <= 0
     or not private.eva_bank_payouts_enabled(v_share.empresa_id) then
    return;
  end if;
  perform private.eva_bank_ledger_post(
    v_share.empresa_id, v_share.business_unit_id, 'share_credit', v_share.share_cents,
    'share_credit:' || v_share.id::text, 'Participação da franquia sobre pagamento recebido',
    null, v_share.id
  );
end;
$$;
revoke all on function private.eva_bank_share_credit(uuid) from public, anon, authenticated, service_role;

create function private.eva_bank_share_reverse(p_share_entry_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_ledger public.eva_franchise_ledger_entries;
begin
  select * into v_ledger
    from public.eva_franchise_ledger_entries l
   where l.event_key = 'share_credit:' || p_share_entry_id::text;
  if v_ledger.id is null then
    return;
  end if;
  perform private.eva_bank_ledger_post(
    v_ledger.empresa_id, v_ledger.business_unit_id, 'share_reversal', -v_ledger.amount_cents,
    'share_reversal:' || p_share_entry_id::text, 'Participação estornada: pagamento revertido',
    null, p_share_entry_id
  );
end;
$$;
revoke all on function private.eva_bank_share_reverse(uuid) from public, anon, authenticated, service_role;

-- A sub-transação do bloco desfaz o que a ação gravou antes de falhar; a baixa segue.
create function private.eva_bank_bridge_safe(p_action text, p_source_id uuid, p_empresa_id uuid)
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

create function private.eva_bank_settlement_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_empresa_id uuid;
begin
  select e.empresa_id into v_empresa_id
    from private.eva_sales_commission_entitlements e
   where e.id = new.entitlement_id;
  if tg_op = 'INSERT' then
    if new.status = 'earned' and private.eva_bank_payouts_enabled(v_empresa_id) then
      perform private.eva_bank_bridge_safe('settlement_bridge', new.id, v_empresa_id);
    end if;
  elsif new.status = 'reversed' and old.status is distinct from 'reversed' and exists (
    select 1 from public.eva_finance_wallet_entries w where w.source_settlement_id = new.id
  ) then
    perform private.eva_bank_bridge_safe('settlement_reverse', new.id, v_empresa_id);
  end if;
  return null;
end;
$$;
revoke all on function private.eva_bank_settlement_trigger() from public, anon, authenticated, service_role;
create trigger eva_bank_settlement_bridge
  after insert or update of status on private.eva_sales_commission_settlements
  for each row execute function private.eva_bank_settlement_trigger();

create function private.eva_bank_contract_cancel_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.eva_bank_bridge_safe('contract_cancel', new.id, new.empresa_id);
  return null;
end;
$$;
revoke all on function private.eva_bank_contract_cancel_trigger() from public, anon, authenticated, service_role;
create trigger eva_bank_contract_cancel
  after update of cancelled_at, status on public.eva_finance_contracts
  for each row
  when (
    (new.cancelled_at is not null or new.status = 'cancelled')
    and old.cancelled_at is null
    and old.status is distinct from 'cancelled'
  )
  execute function private.eva_bank_contract_cancel_trigger();

create function private.eva_bank_share_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if private.eva_bank_payouts_enabled(new.empresa_id) then
      perform private.eva_bank_bridge_safe('share_credit', new.id, new.empresa_id);
    end if;
  elsif new.status = 'reversed' and old.status is distinct from 'reversed' then
    perform private.eva_bank_bridge_safe('share_reverse', new.id, new.empresa_id);
  end if;
  return null;
end;
$$;
revoke all on function private.eva_bank_share_trigger() from public, anon, authenticated, service_role;
create trigger eva_bank_share_ledger
  after insert or update of status on private.eva_franchise_share_entries
  for each row execute function private.eva_bank_share_trigger();

-- O resultado da ordem fecha o que ficou esperando. Aqui a falha sobe: quem grava o resultado é o
-- executor, e o resultado e o débito precisam nascer juntos.
create function private.eva_bank_payout_outcome_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_clawback public.eva_bank_commission_clawbacks;
begin
  if new.status = 'paid' then
    update public.eva_finance_wallet_entries
       set status = 'withdrawn', updated_at = now()
     where id = new.wallet_entry_id
       and status = 'available'
       and source_settlement_id is not null;
    update public.eva_bank_commission_clawbacks
       set status = 'pending_allocation', updated_at = now()
     where payout_id = new.id and status = 'awaiting_payout_outcome'
     returning * into v_clawback;
    if v_clawback.id is not null then
      perform private.eva_bank_clawback_apply(v_clawback.id);
    end if;
  elsif new.status = 'failed' then
    update public.eva_bank_commission_clawbacks
       set status = 'voided', updated_at = now()
     where payout_id = new.id and status = 'awaiting_payout_outcome'
     returning * into v_clawback;
    if v_clawback.id is not null then
      perform private.eva_bank_commission_unwind(v_clawback.wallet_entry_id, v_clawback.settlement_id);
    end if;
  end if;
  return null;
end;
$$;
revoke all on function private.eva_bank_payout_outcome_trigger() from public, anon, authenticated, service_role;
create trigger eva_bank_payout_outcome
  after update of status on public.eva_finance_payouts
  for each row
  when (new.status in ('paid', 'failed') and old.status is distinct from new.status)
  execute function private.eva_bank_payout_outcome_trigger();

-- Repete o que falhou nos gatilhos. Cada ação é idempotente, então repetir não duplica.
create function public.eva_bank_bridge_retry(p_limit integer default 100)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_failure private.eva_bank_bridge_failures;
  v_tried integer := 0;
begin
  for v_failure in
    select *
      from private.eva_bank_bridge_failures f
     where f.resolved_at is null
     order by f.first_failed_at
     limit greatest(1, least(coalesce(p_limit, 100), 500))
  loop
    perform private.eva_bank_bridge_safe(v_failure.action, v_failure.source_id, v_failure.empresa_id);
    v_tried := v_tried + 1;
  end loop;
  return jsonb_build_object(
    'tried', v_tried,
    'open', (select count(*) from private.eva_bank_bridge_failures f where f.resolved_at is null)
  );
end;
$$;
revoke all on function public.eva_bank_bridge_retry(integer) from public, anon, authenticated;
grant execute on function public.eva_bank_bridge_retry(integer) to service_role;

-- A RLS define o escopo: franquia soma a própria unidade; Diretoria soma as unidades da empresa.
create function public.eva_franchise_balance(p_empresa_id uuid)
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
      'businessUnitId', r.business_unit_id
    ) order by r.created_at desc, r.id), '[]'::jsonb)
    into v_entries
    from (
      select l.id, l.kind, l.amount_cents, l.created_at, l.description, l.business_unit_id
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

create function public.eva_payout_pending_list(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_items jsonb;
begin
  -- A RLS também mostra a ordem do próprio beneficiário; esta lista é só da Diretoria.
  if not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'payout_forbidden' using errcode = '42501';
  end if;
  if not private.eva_bank_payouts_enabled(p_empresa_id) then
    return jsonb_build_object('items', '[]'::jsonb, 'enabled', false);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id,
      'beneficiaryName', coalesce(p.beneficiary_name, 'Beneficiário'),
      'amountCents', p.amount_cents,
      'kind', coalesce(w.entry_kind, 'commission'),
      'createdAt', p.created_at
    ) order by p.created_at, p.id), '[]'::jsonb)
    into v_items
    from public.eva_finance_payouts p
    left join public.eva_finance_wallet_entries w on w.id = p.wallet_entry_id
   where p.empresa_id = p_empresa_id
     and p.status = 'requested';
  return jsonb_build_object('items', v_items, 'enabled', true);
end;
$$;
revoke all on function public.eva_payout_pending_list(uuid) from public, anon;
grant execute on function public.eva_payout_pending_list(uuid) to authenticated;

-- INVOKER: a escrita fica em eva_finance_review_payout (DEFINER, GRANT authenticated), que já exige
-- Diretoria, barra quem aprova o próprio pagamento e grava em eva_finance_payout_approvals.
create function public.eva_payout_approve(p_payout_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_empresa_id uuid;
  v_payout public.eva_finance_payouts;
begin
  select p.empresa_id into v_empresa_id from public.eva_finance_payouts p where p.id = p_payout_id;
  if v_empresa_id is null or not private.eva_finance_is_c_level(v_empresa_id) then
    raise exception 'payout_forbidden' using errcode = '42501';
  end if;
  if not private.eva_bank_payouts_enabled(v_empresa_id) then
    raise exception 'bank_payouts_disabled' using errcode = '55000';
  end if;
  v_payout := public.eva_finance_review_payout(p_payout_id, 'approved', p_reason);
  return jsonb_build_object(
    'id', v_payout.id,
    'status', v_payout.status,
    'approvedAt', v_payout.approved_at
  );
end;
$$;
revoke all on function public.eva_payout_approve(uuid, text) from public, anon;
grant execute on function public.eva_payout_approve(uuid, text) to authenticated;

comment on table public.eva_franchise_ledger_entries is
  'Razão da franquia em tempo real, separado da trava de 20261015065849. Só acrescenta linhas; o saldo é a soma.';
comment on table public.eva_bank_commission_clawbacks is
  'Desconto de comissão já paga. A divisão fica só em private.eva_bank_clawback_allocation.';

commit;
