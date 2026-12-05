-- Abate o débito do vendedor nas próximas comissões, por empresa e vendedor. Fecha o furo de
-- 20261107130020: o desconto de comissão paga e cancelada virava saldo negativo que nunca era cobrado,
-- porque a ponte abria a ordem pelo valor cheio. Tudo atrás de eva.bank_payouts, desligada. Nenhum
-- dinheiro se move aqui.
--
-- Regra:
-- * O débito é public.eva_bank_commission_clawbacks com status 'allocated', na parte do vendedor
--   (allocation.sellerCents). O mais antigo é abatido primeiro.
-- * O abatimento nasce 'reserved' quando a comissão vira saldo, e a ordem sai pelo líquido. O que está
--   reservado não abate outra comissão; por isso reexecutar a ponte nunca abate duas vezes.
-- * Abatimento que consome a comissão inteira não abre ordem: a comissão fica quitada ('withdrawn').
-- * Quando a comissão se realiza (ordem paga ou quitação), o abatimento vira 'settled' e grava um
--   crédito no saldo que baixa o débito. Antes disso o saldo não muda: comissão cheia menos débito
--   cheio já é o líquido que o vendedor tem a receber. Depois da baixa, a soma de 'available' continua
--   sendo o saldo real, negativo enquanto o débito for maior que o ganho.
-- * Comissão abatida e revertida antes de pagar: o abatimento vira 'released' e o débito volta inteiro
--   para as próximas comissões. A ordem pedida é cancelada pelo caminho que já existia.
-- * Comissão paga ou quitada e depois revertida: o abatimento fica como está e o novo débito é o valor
--   cheio ganho, inclusive a parte abatida. private.eva_bank_settlement_reverse já usa o valor do saldo
--   (cheio), então não muda.
-- * Débito novo, ou devolvido, alcança também a ordem ainda 'requested' do vendedor. Ordem aprovada,
--   em envio ou paga não muda de valor: eva_bank_payout_guard segue barrando.
-- * O razão da franquia continua pelo valor cheio: a Yatta quita a comissão inteira, em dinheiro ou
--   em débito do vendedor, e o crédito do débito já foi devolvido à franquia em clawback_release.
--
-- eva_finance_review_payout não compara ordem com saldo: aceita ordem menor sem mudança. A soma de
-- eva_finance_my_financial_summary também não muda, porque o crédito acima mantém 'available' exato.
--
-- SECURITY DEFINER (justificativa): eva_bank_payout_outcome_trigger já era DEFINER (20261107130020) e
-- mantém o mesmo corpo e o search_path vazio; só ganha a baixa do abatimento. As funções novas são
-- INVOKER e só rodam dentro dos gatilhos DEFINER da ponte.
-- Rollback: forward-fix (desligar a flag; abatimentos ficam como trilha).
begin;

create table public.eva_bank_clawback_offsets (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  seller_user_id uuid not null references public.profiles(id) on delete restrict,
  clawback_id uuid not null references public.eva_bank_commission_clawbacks(id) on delete restrict,
  settlement_id uuid not null references private.eva_sales_commission_settlements(id) on delete restrict,
  wallet_entry_id uuid not null references public.eva_finance_wallet_entries(id) on delete restrict,
  credit_wallet_entry_id uuid unique references public.eva_finance_wallet_entries(id) on delete restrict,
  amount_cents bigint not null check (amount_cents > 0),
  status text not null default 'reserved' check (status in ('reserved', 'settled', 'released')),
  created_at timestamptz not null default clock_timestamp(),
  settled_at timestamptz,
  released_at timestamptz,
  constraint eva_bank_clawback_offsets_status_shape check (
    (status = 'settled') = (credit_wallet_entry_id is not null)
    and (status = 'settled') = (settled_at is not null)
    and (status = 'released') = (released_at is not null)
  )
);
create index eva_bank_clawback_offsets_clawback_idx
  on public.eva_bank_clawback_offsets(clawback_id) where status <> 'released';
create index eva_bank_clawback_offsets_wallet_idx
  on public.eva_bank_clawback_offsets(wallet_entry_id) where status <> 'released';
create index eva_bank_clawback_offsets_seller_idx
  on public.eva_bank_clawback_offsets(empresa_id, seller_user_id, created_at desc);
create index eva_bank_clawback_offsets_settlement_idx
  on public.eva_bank_clawback_offsets(settlement_id);

alter table public.eva_bank_clawback_offsets enable row level security;
create policy eva_patient_auth_lock on public.eva_bank_clawback_offsets
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_bank_clawback_offsets_c_level_read on public.eva_bank_clawback_offsets
  for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));
create policy eva_bank_clawback_offsets_own_read on public.eva_bank_clawback_offsets
  for select to authenticated
  using (seller_user_id = (select auth.uid()));
revoke all on table public.eva_bank_clawback_offsets from public, anon, authenticated;
grant select on table public.eva_bank_clawback_offsets to authenticated, service_role;

-- A trilha só anda para a frente, e a tabela recusa abater mais que o débito ou mais que a comissão,
-- mesmo que uma função futura erre a conta.
create function private.eva_bank_offset_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_debt_cents bigint;
  v_commission_cents bigint;
begin
  if tg_op = 'DELETE' then
    raise exception 'bank_offset_append_only' using errcode = '55000';
  end if;
  if tg_op = 'UPDATE' then
    if old.status <> 'reserved' or (
      new.empresa_id, new.seller_user_id, new.clawback_id, new.settlement_id, new.wallet_entry_id,
      new.amount_cents, new.created_at
    ) is distinct from (
      old.empresa_id, old.seller_user_id, old.clawback_id, old.settlement_id, old.wallet_entry_id,
      old.amount_cents, old.created_at
    ) then
      raise exception 'bank_offset_append_only' using errcode = '55000';
    end if;
    return new;
  end if;

  select (c.allocation ->> 'sellerCents')::bigint into v_debt_cents
    from public.eva_bank_commission_clawbacks c
   where c.id = new.clawback_id
     and c.empresa_id = new.empresa_id
     and c.seller_user_id = new.seller_user_id
     and c.status = 'allocated';
  select w.amount_cents into v_commission_cents
    from public.eva_finance_wallet_entries w
   where w.id = new.wallet_entry_id
     and w.source_settlement_id = new.settlement_id
     and w.empresa_id = new.empresa_id
     and w.beneficiary_user_id = new.seller_user_id;
  if new.status <> 'reserved' or coalesce(v_debt_cents, 0) < new.amount_cents + coalesce((
    select sum(o.amount_cents)
      from public.eva_bank_clawback_offsets o
     where o.clawback_id = new.clawback_id and o.status <> 'released'
  ), 0) then
    raise exception 'bank_offset_exceeds_debt' using errcode = '23514';
  end if;
  if coalesce(v_commission_cents, 0) < new.amount_cents + coalesce((
    select sum(o.amount_cents)
      from public.eva_bank_clawback_offsets o
     where o.wallet_entry_id = new.wallet_entry_id and o.status <> 'released'
  ), 0) then
    raise exception 'bank_offset_exceeds_commission' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_bank_offset_guard() from public, anon, authenticated, service_role;
create trigger eva_bank_offset_guard
  before insert or update or delete on public.eva_bank_clawback_offsets
  for each row execute function private.eva_bank_offset_guard();

-- Reserva até p_limit_cents do débito livre do dono do saldo e devolve quanto reservou. A trava por
-- empresa e vendedor impede que duas comissões simultâneas abatam a mesma parte do débito.
create function private.eva_bank_offset_reserve(p_wallet_entry_id uuid, p_limit_cents bigint)
returns bigint
language plpgsql
set search_path = ''
as $$
declare
  v_wallet public.eva_finance_wallet_entries;
  v_debt record;
  v_left bigint := p_limit_cents;
  v_take bigint;
  v_offset_id uuid;
begin
  select * into v_wallet from public.eva_finance_wallet_entries w where w.id = p_wallet_entry_id;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'eva_bank_offset:' || v_wallet.empresa_id::text || ':' || v_wallet.beneficiary_user_id::text, 0
  ));
  for v_debt in
    select c.id,
           (c.allocation ->> 'sellerCents')::bigint - coalesce(sum(o.amount_cents), 0)::bigint as free_cents
      from public.eva_bank_commission_clawbacks c
      left join public.eva_bank_clawback_offsets o
        on o.clawback_id = c.id and o.status <> 'released'
     where c.empresa_id = v_wallet.empresa_id
       and c.seller_user_id = v_wallet.beneficiary_user_id
       and c.status = 'allocated'
     group by c.id
    having (c.allocation ->> 'sellerCents')::bigint - coalesce(sum(o.amount_cents), 0)::bigint > 0
     order by c.created_at, c.id
  loop
    exit when v_left <= 0;
    v_take := least(v_left, v_debt.free_cents);
    insert into public.eva_bank_clawback_offsets(
      empresa_id, seller_user_id, clawback_id, settlement_id, wallet_entry_id, amount_cents
    ) values (
      v_wallet.empresa_id, v_wallet.beneficiary_user_id, v_debt.id, v_wallet.source_settlement_id,
      v_wallet.id, v_take
    )
    returning id into v_offset_id;
    perform private.eva_finance_audit(
      v_wallet.empresa_id, 'bank.clawback_offset_reserved', 'clawback_offset', v_offset_id,
      'Débito abatido da comissão', null,
      jsonb_build_object(
        'clawbackId', v_debt.id, 'settlementId', v_wallet.source_settlement_id,
        'walletEntryId', v_wallet.id, 'amountCents', v_take, 'externalEffects', false
      )
    );
    v_left := v_left - v_take;
  end loop;
  return p_limit_cents - v_left;
end;
$$;
revoke all on function private.eva_bank_offset_reserve(uuid, bigint)
  from public, anon, authenticated, service_role;

-- A comissão se realizou: cada abatimento vira crédito no saldo e baixa o débito. O crédito não tem
-- pagamento de origem nem comissão: não é dinheiro a receber, e o guard recusa ordem sobre ele.
create function private.eva_bank_offset_settle(p_wallet_entry_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_offset public.eva_bank_clawback_offsets;
  v_credit_id uuid;
begin
  for v_offset in
    select *
      from public.eva_bank_clawback_offsets o
     where o.wallet_entry_id = p_wallet_entry_id and o.status = 'reserved'
     order by o.created_at, o.id
     for update
  loop
    insert into public.eva_finance_wallet_entries(
      empresa_id, beneficiary_user_id, entry_kind, amount_cents, status, approval_reason, available_at
    ) values (
      v_offset.empresa_id, v_offset.seller_user_id, 'adjustment', v_offset.amount_cents, 'available',
      'Débito de comissão cancelada abatido de comissão ganha', now()
    )
    returning id into v_credit_id;
    update public.eva_bank_clawback_offsets
       set status = 'settled', credit_wallet_entry_id = v_credit_id, settled_at = now()
     where id = v_offset.id;
    perform private.eva_finance_audit(
      v_offset.empresa_id, 'bank.clawback_offset_settled', 'clawback_offset', v_offset.id,
      'Comissão realizada: débito baixado', null,
      jsonb_build_object(
        'clawbackId', v_offset.clawback_id, 'settlementId', v_offset.settlement_id,
        'creditWalletEntryId', v_credit_id, 'amountCents', v_offset.amount_cents,
        'externalEffects', false
      )
    );
  end loop;
end;
$$;
revoke all on function private.eva_bank_offset_settle(uuid) from public, anon, authenticated, service_role;

-- O abatimento consumiu a comissão inteira: fica quitada, sem ordem e sem pagamento.
create function private.eva_bank_commission_settle_by_offset(p_wallet_entry_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_wallet public.eva_finance_wallet_entries;
begin
  update public.eva_finance_wallet_entries
     set status = 'withdrawn',
         approval_reason = 'Comissão quitada por abatimento de débito, sem pagamento',
         updated_at = now()
   where id = p_wallet_entry_id and status = 'available'
   returning * into v_wallet;
  perform private.eva_bank_offset_settle(p_wallet_entry_id);
  perform private.eva_finance_audit(
    v_wallet.empresa_id, 'bank.commission_settled_by_offset', 'wallet_entry', v_wallet.id,
    'Comissão quitada por abatimento de débito', null,
    jsonb_build_object(
      'settlementId', v_wallet.source_settlement_id, 'amountCents', v_wallet.amount_cents,
      'externalEffects', false
    )
  );
end;
$$;
revoke all on function private.eva_bank_commission_settle_by_offset(uuid)
  from public, anon, authenticated, service_role;

-- Débito novo ou devolvido alcança a ordem ainda pedida, a mais antiga primeiro. Só 'requested':
-- depois de aprovada a ordem não muda. Comissão revertida fica de fora.
create function private.eva_bank_offset_open_orders(p_empresa_id uuid, p_seller_user_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_order record;
  v_offset bigint;
begin
  if not private.eva_bank_payouts_enabled(p_empresa_id) then
    return;
  end if;
  for v_order in
    select p.id, p.amount_cents, p.wallet_entry_id
      from public.eva_finance_payouts p
      join public.eva_finance_wallet_entries w on w.id = p.wallet_entry_id
      join private.eva_sales_commission_settlements s on s.id = w.source_settlement_id
     where p.empresa_id = p_empresa_id
       and p.beneficiary_user_id = p_seller_user_id
       and p.status = 'requested'
       and w.status = 'available'
       and s.status = 'earned'
     order by p.created_at, p.id
     for update of p
  loop
    v_offset := private.eva_bank_offset_reserve(v_order.wallet_entry_id, v_order.amount_cents);
    exit when v_offset = 0;
    if v_offset = v_order.amount_cents then
      update public.eva_finance_payouts
         set status = 'cancelled',
             rejection_reason = 'Quitada por abatimento de débito',
             reviewed_at = now(),
             updated_at = now()
       where id = v_order.id;
      perform private.eva_bank_commission_settle_by_offset(v_order.wallet_entry_id);
    else
      update public.eva_finance_payouts
         set amount_cents = v_order.amount_cents - v_offset, updated_at = now()
       where id = v_order.id;
    end if;
    perform private.eva_finance_audit(
      p_empresa_id, 'bank.payout_offset', 'payout', v_order.id, 'Débito abatido da ordem pedida',
      jsonb_build_object('amountCents', v_order.amount_cents),
      jsonb_build_object('amountCents', v_order.amount_cents - v_offset, 'offsetCents', v_offset)
    );
  end loop;
end;
$$;
revoke all on function private.eva_bank_offset_open_orders(uuid, uuid)
  from public, anon, authenticated, service_role;

-- Comissão que não virou dinheiro: o débito reservado volta a valer.
create function private.eva_bank_offset_release(p_wallet_entry_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_offset public.eva_bank_clawback_offsets;
begin
  for v_offset in
    update public.eva_bank_clawback_offsets
       set status = 'released', released_at = now()
     where wallet_entry_id = p_wallet_entry_id and status = 'reserved'
     returning *
  loop
    perform private.eva_finance_audit(
      v_offset.empresa_id, 'bank.clawback_offset_released', 'clawback_offset', v_offset.id,
      'Comissão revertida antes de pagar: débito devolvido', null,
      jsonb_build_object(
        'clawbackId', v_offset.clawback_id, 'settlementId', v_offset.settlement_id,
        'amountCents', v_offset.amount_cents, 'externalEffects', false
      )
    );
  end loop;
  if v_offset.id is not null then
    perform private.eva_bank_offset_open_orders(v_offset.empresa_id, v_offset.seller_user_id);
  end if;
end;
$$;
revoke all on function private.eva_bank_offset_release(uuid) from public, anon, authenticated, service_role;

create function private.eva_bank_clawback_allocated_trigger()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  perform private.eva_bank_offset_open_orders(new.empresa_id, new.seller_user_id);
  return null;
end;
$$;
revoke all on function private.eva_bank_clawback_allocated_trigger()
  from public, anon, authenticated, service_role;
create trigger eva_bank_clawback_allocated
  after update of status on public.eva_bank_commission_clawbacks
  for each row
  when (new.status = 'allocated' and old.status is distinct from 'allocated')
  execute function private.eva_bank_clawback_allocated_trigger();

create or replace function private.eva_bank_settlement_bridge(p_settlement_id uuid)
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
  v_offset_cents bigint := 0;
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

  -- Saldo, abatimento e ordem nascem juntos: só quem criou o saldo abate e abre a ordem. Reexecutar
  -- a ponte não abate de novo nem abre ordem, nem para a comissão quitada que ficou sem ordem.
  if v_created then
    v_offset_cents := private.eva_bank_offset_reserve(v_wallet_id, v_settlement.amount_cents);
    if v_offset_cents < v_settlement.amount_cents then
      -- Chave ligada à comissão: nunca abre outra ordem, nem depois de cancelada.
      insert into public.eva_finance_payouts(
        empresa_id, beneficiary_user_id, amount_cents, status, justification,
        wallet_entry_id, quorum_required, idempotency_key
      ) values (
        v_entitlement.empresa_id, v_entitlement.seller_user_id,
        v_settlement.amount_cents - v_offset_cents, 'requested',
        case when v_offset_cents > 0 then 'Comissão ganha, com débito abatido' else 'Comissão ganha' end,
        v_wallet_id, 1, 'eva-settlement:' || v_settlement.id::text
      )
      on conflict (idempotency_key) where idempotency_key is not null do nothing;
    else
      perform private.eva_bank_commission_settle_by_offset(v_wallet_id);
    end if;
  end if;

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
        'offsetCents', v_offset_cents, 'businessUnitId', v_unit_id, 'externalEffects', false
      )
    );
  end if;
  return jsonb_build_object(
    'bridged', true, 'created', v_created, 'walletEntryId', v_wallet_id, 'offsetCents', v_offset_cents
  );
end;
$$;
revoke all on function private.eva_bank_settlement_bridge(uuid) from public, anon, authenticated, service_role;

-- Comissão que não virou dinheiro: o saldo some, o débito da franquia volta e o abatimento é devolvido.
create or replace function private.eva_bank_commission_unwind(p_wallet_entry_id uuid, p_settlement_id uuid)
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
  perform private.eva_bank_offset_release(p_wallet_entry_id);
end;
$$;
revoke all on function private.eva_bank_commission_unwind(uuid, uuid)
  from public, anon, authenticated, service_role;

-- O resultado da ordem fecha o que ficou esperando. Aqui a falha sobe: quem grava o resultado é o
-- executor, e o resultado e o débito precisam nascer juntos.
create or replace function private.eva_bank_payout_outcome_trigger()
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
    -- Antes do débito novo: o abatimento desta ordem se realizou junto com o pagamento.
    perform private.eva_bank_offset_settle(new.wallet_entry_id);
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

-- INVOKER de propósito: só roda dentro de RPC DEFINER ou com service_role, os únicos que escrevem aqui.
create or replace function private.eva_bank_payout_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_settlement_id uuid;
  v_account_id uuid;
begin
  if new.wallet_entry_id is not null then
    select w.source_settlement_id into v_settlement_id
      from public.eva_finance_wallet_entries w
     where w.id = new.wallet_entry_id;
  end if;

  -- Vale para todo caminho, inclusive eva_finance_mark_payout_paid_manually: ordem com chave só fica
  -- paga com o id do banco, e ninguém marca como paga a própria ordem. service_role não tem auth.uid().
  if new.status = 'paid' and (tg_op = 'INSERT' or old.status <> 'paid') then
    if new.beneficiary_user_id = auth.uid() then
      raise exception 'payout_self_paid_forbidden' using errcode = '42501';
    end if;
    if new.idempotency_key is not null and new.provider_payout_id is null then
      raise exception 'payout_paid_requires_bank_id' using errcode = '55000';
    end if;
  end if;

  if tg_op = 'INSERT' then
    if new.beneficiary_name is null then
      select p.name into new.beneficiary_name from public.profiles p where p.id = new.beneficiary_user_id;
    end if;
    -- O crédito que baixa um débito é saldo contábil, não dinheiro a receber.
    if exists (
      select 1 from public.eva_bank_clawback_offsets o where o.credit_wallet_entry_id = new.wallet_entry_id
    ) then
      raise exception 'bank_offset_credit_not_payable' using errcode = '55000';
    end if;
    if v_settlement_id is not null then
      -- A chave antiga ainda pode concluir no banco: outra ordem do mesmo saldo pagaria em dobro.
      if exists (
        select 1
          from public.eva_finance_payouts p
         where p.wallet_entry_id = new.wallet_entry_id
           and p.status = 'failed'
           and p.bank_key_open_until is not null
      ) then
        raise exception 'payout_old_key_open' using errcode = '55000';
      end if;
      -- Ordem de comissão sai sempre pelo líquido, também a que eva_finance_request_payout pede de
      -- novo depois de rejeitada, cancelada ou falhada: aquela RPC usa o valor cheio do saldo.
      select w.amount_cents - coalesce((
        select sum(o.amount_cents)
          from public.eva_bank_clawback_offsets o
         where o.wallet_entry_id = w.id and o.status <> 'released'
      ), 0)::bigint into new.amount_cents
        from public.eva_finance_wallet_entries w
       where w.id = new.wallet_entry_id;
      -- Ordem nova de um saldo da ponte: chave nova, ligada à própria linha.
      if new.idempotency_key is null then
        new.idempotency_key := 'eva-payout:' || new.id::text;
      end if;
    end if;
    return new;
  end if;

  if new.status is distinct from old.status and not (
    (old.status = 'requested' and new.status in ('approved', 'rejected', 'cancelled'))
    or (old.status = 'approved' and new.status in ('processing', 'paid', 'rejected', 'cancelled'))
    or (old.status = 'processing' and new.status in ('uncertain', 'paid', 'failed'))
    or (old.status = 'uncertain' and new.status in ('processing', 'paid', 'failed'))
  ) then
    raise exception 'payout_invalid_transition' using errcode = '55000';
  end if;
  if old.idempotency_key is not null and new.idempotency_key is distinct from old.idempotency_key then
    raise exception 'payout_idempotency_key_immutable' using errcode = '55000';
  end if;
  if old.status <> 'requested' and (
    new.empresa_id, new.beneficiary_user_id, new.amount_cents, new.wallet_entry_id,
    new.beneficiary_bank_account_id
  ) is distinct from (
    old.empresa_id, old.beneficiary_user_id, old.amount_cents, old.wallet_entry_id,
    old.beneficiary_bank_account_id
  ) then
    raise exception 'payout_terms_immutable' using errcode = '55000';
  end if;

  -- A conta aprovada fica na ordem: trocar a chave depois não redireciona o pagamento.
  if old.status = 'requested' and new.status = 'approved' and v_settlement_id is not null then
    select a.id into v_account_id
      from public.eva_bank_accounts a
     where a.owner_kind = 'person'
       and a.user_id = new.beneficiary_user_id
       and a.status in ('pending_validation', 'active');
    if v_account_id is null then
      raise exception 'bank_account_required' using errcode = 'P0001';
    end if;
    new.beneficiary_bank_account_id := v_account_id;
  end if;
  return new;
end;
$$;
revoke all on function private.eva_bank_payout_guard() from public, anon, authenticated, service_role;

comment on table public.eva_bank_clawback_offsets is
  'Qual débito de comissão cancelada abateu qual comissão. reserved segura o débito, settled baixou no saldo, released devolveu.';

commit;
