-- Prepara public.eva_finance_payouts para pagamento por banco. Só aditivo; a execução é outra frente.
--
-- O que entra:
-- * colunas: chave de idempotência, provedor, id externo, status do provedor, conta do beneficiário
--   (fotografada na aprovação), conta de origem, nome do beneficiário e motivo de falha.
-- * estados 'processing', 'uncertain' e 'failed', com a regra do contrato banking-provider.ts:
--   'uncertain' é dinheiro que pode ter saído, por isso só resolve com a MESMA chave. Reenvio depois
--   de 'failed' é outra linha e outra chave.
-- * o índice único de uma ordem viva por saldo passa a contar 'processing' e 'uncertain'. Sem isso
--   eva_finance_request_payout abriria uma segunda ordem durante o envio.
-- * public.eva_finance_wallet_entries.source_settlement_id: um saldo por comissão, único no banco.
-- * gatilho private.eva_bank_payout_guard: transições válidas, valor e destino imutáveis depois da
--   aprovação e conta do vendedor obrigatória ao aprovar (decisão 4). Vale também para
--   eva_finance_review_payout, porque a regra fica na tabela e não na RPC.
-- * eva_finance_my_financial_summary conta 'processing' e 'uncertain' como solicitado. Sem linha
--   nesses estados o resultado é o de antes.
--
-- A trava da migration 20261015065849 não é tocada: os gatilhos dela continuam valendo aqui.
-- Sem linha existente alterada e sem efeito externo.
-- SECURITY DEFINER (justificativa): eva_finance_my_financial_summary já era DEFINER (20260805002451) e mantém
-- o mesmo corpo, GRANT e filtro por auth.uid(); só a lista de estados muda.
-- Rollback: forward-fix.
begin;

alter table public.eva_finance_payouts
  add column if not exists idempotency_key text
    check (idempotency_key ~ '^[A-Za-z0-9._:-]{8,255}$'),
  add column if not exists provider text check (provider ~ '^[a-z][a-z0-9_]{1,30}$'),
  add column if not exists provider_payout_id text
    check (provider_payout_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  add column if not exists provider_status text check (char_length(provider_status) <= 80),
  add column if not exists beneficiary_bank_account_id uuid
    references public.eva_bank_accounts(id) on delete restrict,
  add column if not exists source_bank_account_id uuid
    references public.eva_bank_accounts(id) on delete restrict,
  add column if not exists beneficiary_name text,
  add column if not exists processing_started_at timestamptz,
  add column if not exists settled_at timestamptz,
  add column if not exists failure_code text check (failure_code ~ '^[A-Za-z0-9_.:-]{1,80}$'),
  add column if not exists failure_reason text check (char_length(failure_reason) <= 500),
  -- Preenchida quando uma pessoa fecha como 'failed' uma ordem que o banco pode concluir: enquanto
  -- eva_payout_reopen não a limpar, nenhuma ordem nova nasce deste saldo.
  add column if not exists bank_key_open_until timestamptz;

-- Só amplia a lista. O nome da restrição vem do catálogo porque nasceu sem nome explícito.
do $$
declare
  v_name text;
begin
  select c.conname into v_name
    from pg_catalog.pg_constraint c
   where c.conrelid = 'public.eva_finance_payouts'::regclass
     and c.contype = 'c'
     and pg_catalog.pg_get_constraintdef(c.oid) like '%''requested''%';
  if v_name is not null then
    execute format('alter table public.eva_finance_payouts drop constraint %I', v_name);
  end if;
  alter table public.eva_finance_payouts
    add constraint eva_finance_payouts_status_check
    check (status in (
      'requested', 'approved', 'processing', 'uncertain', 'paid', 'failed', 'rejected', 'cancelled'
    ));
end;
$$;

create unique index eva_finance_payouts_idempotency_key_uidx
  on public.eva_finance_payouts(idempotency_key)
  where idempotency_key is not null;
create unique index eva_finance_payouts_provider_payout_uidx
  on public.eva_finance_payouts(provider, provider_payout_id)
  where provider_payout_id is not null;
create unique index eva_finance_payouts_wallet_entry_live_uidx
  on public.eva_finance_payouts(wallet_entry_id)
  where wallet_entry_id is not null
    and status in ('requested', 'approved', 'processing', 'uncertain', 'paid');
-- O índice novo cobre tudo o que o antigo cobria.
drop index if exists public.eva_finance_payouts_wallet_entry_idx;
create index eva_finance_payouts_pending_idx
  on public.eva_finance_payouts(empresa_id, created_at)
  where status = 'requested';

alter table public.eva_finance_wallet_entries
  add column if not exists source_settlement_id uuid
    references private.eva_sales_commission_settlements(id) on delete restrict;
create unique index eva_finance_wallet_settlement_uidx
  on public.eva_finance_wallet_entries(source_settlement_id)
  where source_settlement_id is not null;

-- INVOKER de propósito: só roda dentro de RPC DEFINER ou com service_role, os únicos que escrevem aqui.
create function private.eva_bank_payout_guard()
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

  if tg_op = 'INSERT' then
    if new.beneficiary_name is null then
      select p.name into new.beneficiary_name from public.profiles p where p.id = new.beneficiary_user_id;
    end if;
    -- Ordem nova de um saldo da ponte: chave nova, ligada à própria linha.
    if v_settlement_id is not null and new.idempotency_key is null then
      new.idempotency_key := 'eva-payout:' || new.id::text;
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
create trigger eva_bank_payout_guard
  before insert or update on public.eva_finance_payouts
  for each row execute function private.eva_bank_payout_guard();

create or replace function public.eva_finance_my_financial_summary(p_empresa_id uuid)
returns table (
  available_cents bigint,
  pending_cents bigint,
  requested_cents bigint,
  paid_cents bigint
)
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select
    coalesce((select sum(w.amount_cents) from public.eva_finance_wallet_entries w
      where w.empresa_id = p_empresa_id and w.beneficiary_user_id = (select auth.uid())
        and w.status = 'available'), 0)::bigint,
    coalesce((select sum(w.amount_cents) from public.eva_finance_wallet_entries w
      where w.empresa_id = p_empresa_id and w.beneficiary_user_id = (select auth.uid())
        and w.status = 'pending_approval'), 0)::bigint,
    coalesce((select sum(p.amount_cents) from public.eva_finance_payouts p
      where p.empresa_id = p_empresa_id and p.beneficiary_user_id = (select auth.uid())
        and p.status in ('requested', 'approved', 'processing', 'uncertain')), 0)::bigint,
    coalesce((select sum(p.amount_cents) from public.eva_finance_payouts p
      where p.empresa_id = p_empresa_id and p.beneficiary_user_id = (select auth.uid())
        and p.status = 'paid'), 0)::bigint
  where private.eva_finance_can_access(p_empresa_id, false);
$$;
revoke all on function public.eva_finance_my_financial_summary(uuid) from public, anon;
grant execute on function public.eva_finance_my_financial_summary(uuid) to authenticated;

commit;
