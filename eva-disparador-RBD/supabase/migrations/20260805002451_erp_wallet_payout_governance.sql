begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- EVA.Final ERP: internal payout governance.
-- This migration never calls a bank, Asaas, or any other payment provider.
-- A payout is only an internal request; marking it paid records a manual,
-- externally-confirmed settlement after a C-Level approval.

alter table public.eva_finance_payouts
  add column if not exists quorum_required smallint not null default 1;

do $$
begin
  alter table public.eva_finance_payouts
    add constraint eva_finance_payouts_quorum_required_check
    check (quorum_required between 1 and 3);
exception when duplicate_object then null;
end;
$$;

create table if not exists public.eva_finance_payout_approvals (
  id uuid primary key default gen_random_uuid(),
  payout_id uuid not null references public.eva_finance_payouts(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  approver_user_id uuid not null references public.profiles(id) on delete restrict,
  decision text not null check (decision in ('approved', 'rejected')),
  reason text not null,
  decided_at timestamptz not null default now(),
  unique (payout_id, approver_user_id)
);

create index if not exists eva_finance_payout_approvals_payout_idx
  on public.eva_finance_payout_approvals (payout_id, decision, decided_at);

alter table public.eva_finance_payout_approvals enable row level security;

drop policy if exists eva_finance_payouts_c_level_read on public.eva_finance_payouts;
drop policy if exists eva_finance_payouts_own_read on public.eva_finance_payouts;
drop policy if exists finance_c_level_write on public.eva_finance_payouts;

create policy eva_finance_payouts_c_level_read
  on public.eva_finance_payouts for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));

create policy eva_finance_payouts_own_read
  on public.eva_finance_payouts for select to authenticated
  using (beneficiary_user_id = (select auth.uid()));

drop policy if exists eva_finance_payout_approvals_c_level_read on public.eva_finance_payout_approvals;
create policy eva_finance_payout_approvals_c_level_read
  on public.eva_finance_payout_approvals for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));

revoke all on public.eva_finance_payouts from anon, authenticated;
grant select on public.eva_finance_payouts to authenticated;
revoke all on public.eva_finance_payout_approvals from anon, authenticated;
grant select on public.eva_finance_payout_approvals to authenticated;

create or replace function public.eva_finance_request_payout(
  p_wallet_entry_id uuid,
  p_justification text
)
returns public.eva_finance_payouts
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_entry public.eva_finance_wallet_entries;
  v_payout public.eva_finance_payouts;
  v_reason text := nullif(trim(coalesce(p_justification, '')), '');
begin
  if (select auth.uid()) is null then
    raise exception 'AutenticaÃ§Ã£o obrigatÃ³ria';
  end if;
  if v_reason is null then
    raise exception 'Informe a justificativa da solicitaÃ§Ã£o';
  end if;

  select * into v_entry
  from public.eva_finance_wallet_entries
  where id = p_wallet_entry_id
  for update;

  if not found then
    raise exception 'LanÃ§amento de carteira nÃ£o encontrado';
  end if;
  if v_entry.beneficiary_user_id <> (select auth.uid()) then
    raise exception 'A solicitaÃ§Ã£o sÃ³ pode usar saldo do prÃ³prio beneficiÃ¡rio';
  end if;
  if v_entry.status <> 'available' or v_entry.amount_cents <= 0 then
    raise exception 'Somente saldo disponÃ­vel e positivo pode ser solicitado';
  end if;
  if exists (
    select 1 from public.eva_finance_payouts p
    where p.wallet_entry_id = v_entry.id
      and p.status in ('requested', 'approved', 'paid')
  ) then
    raise exception 'Este saldo jÃ¡ possui uma solicitaÃ§Ã£o ou liquidaÃ§Ã£o vinculada';
  end if;

  insert into public.eva_finance_payouts (
    empresa_id, beneficiary_user_id, amount_cents, status, justification,
    wallet_entry_id, quorum_required
  ) values (
    v_entry.empresa_id, v_entry.beneficiary_user_id, v_entry.amount_cents,
    'requested', v_reason, v_entry.id, 1
  ) returning * into v_payout;

  perform private.eva_finance_audit(
    v_payout.empresa_id, 'payout.requested', 'payout', v_payout.id, v_reason,
    null, jsonb_build_object('wallet_entry_id', v_entry.id, 'amount_cents', v_payout.amount_cents)
  );
  return v_payout;
end;
$$;

create or replace function public.eva_finance_review_payout(
  p_payout_id uuid,
  p_decision text,
  p_reason text
)
returns public.eva_finance_payouts
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_payout public.eva_finance_payouts;
  v_reason text := nullif(trim(coalesce(p_reason, '')), '');
  v_approvals integer;
begin
  if (select auth.uid()) is null then
    raise exception 'AutenticaÃ§Ã£o obrigatÃ³ria';
  end if;
  if p_decision not in ('approved', 'rejected') then
    raise exception 'DecisÃ£o invÃ¡lida';
  end if;
  if v_reason is null then
    raise exception 'Informe o motivo da decisÃ£o';
  end if;

  select * into v_payout
  from public.eva_finance_payouts
  where id = p_payout_id
  for update;

  if not found then
    raise exception 'SolicitaÃ§Ã£o nÃ£o encontrada';
  end if;
  if not private.eva_finance_is_c_level(v_payout.empresa_id) then
    raise exception 'Apenas C-Level pode revisar uma solicitaÃ§Ã£o';
  end if;
  if v_payout.beneficiary_user_id = (select auth.uid()) then
    raise exception 'O beneficiÃ¡rio nÃ£o pode aprovar ou rejeitar a prÃ³pria solicitaÃ§Ã£o';
  end if;
  if v_payout.status <> 'requested' then
    raise exception 'Somente solicitaÃ§Ãµes pendentes podem ser revisadas';
  end if;

  insert into public.eva_finance_payout_approvals (
    payout_id, empresa_id, approver_user_id, decision, reason
  ) values (
    v_payout.id, v_payout.empresa_id, (select auth.uid()), p_decision, v_reason
  );

  if p_decision = 'rejected' then
    update public.eva_finance_payouts
    set status = 'rejected', reviewed_at = now(), reviewed_by = (select auth.uid()),
        rejection_reason = v_reason, updated_at = now()
    where id = v_payout.id
    returning * into v_payout;
  else
    select count(*) into v_approvals
    from public.eva_finance_payout_approvals
    where payout_id = v_payout.id and decision = 'approved';

    if v_approvals >= v_payout.quorum_required then
      update public.eva_finance_payouts
      set status = 'approved', reviewed_at = now(), reviewed_by = (select auth.uid()),
          approved_by = (select auth.uid()), approved_at = now(), updated_at = now()
      where id = v_payout.id
      returning * into v_payout;
    end if;
  end if;

  select * into v_payout from public.eva_finance_payouts where id = p_payout_id;
  perform private.eva_finance_audit(
    v_payout.empresa_id,
    case when v_payout.status = 'approved' then 'payout.approved' when v_payout.status = 'rejected' then 'payout.rejected' else 'payout.reviewed' end,
    'payout', v_payout.id, v_reason, null,
    jsonb_build_object('decision', p_decision, 'approvals_required', v_payout.quorum_required)
  );
  return v_payout;
end;
$$;

create or replace function public.eva_finance_cancel_my_payout(
  p_payout_id uuid,
  p_reason text
)
returns public.eva_finance_payouts
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_payout public.eva_finance_payouts;
  v_reason text := nullif(trim(coalesce(p_reason, '')), '');
begin
  if v_reason is null then
    raise exception 'Informe o motivo do cancelamento';
  end if;
  select * into v_payout from public.eva_finance_payouts where id = p_payout_id for update;
  if not found then raise exception 'SolicitaÃ§Ã£o nÃ£o encontrada'; end if;
  if v_payout.beneficiary_user_id <> (select auth.uid()) then
    raise exception 'Apenas o beneficiÃ¡rio pode cancelar a solicitaÃ§Ã£o';
  end if;
  if v_payout.status <> 'requested' then
    raise exception 'Apenas solicitaÃ§Ãµes pendentes podem ser canceladas';
  end if;
  update public.eva_finance_payouts
  set status = 'cancelled', reviewed_at = now(), reviewed_by = (select auth.uid()), updated_at = now()
  where id = v_payout.id returning * into v_payout;
  perform private.eva_finance_audit(v_payout.empresa_id, 'payout.cancelled', 'payout', v_payout.id, v_reason, null, null);
  return v_payout;
end;
$$;

create or replace function public.eva_finance_mark_payout_paid_manually(
  p_payout_id uuid,
  p_reason text
)
returns public.eva_finance_payouts
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_payout public.eva_finance_payouts;
  v_reason text := nullif(trim(coalesce(p_reason, '')), '');
begin
  if v_reason is null then
    raise exception 'Informe a referÃªncia da liquidaÃ§Ã£o manual';
  end if;
  select * into v_payout from public.eva_finance_payouts where id = p_payout_id for update;
  if not found then raise exception 'SolicitaÃ§Ã£o nÃ£o encontrada'; end if;
  if not private.eva_finance_is_c_level(v_payout.empresa_id) then
    raise exception 'Apenas C-Level pode registrar liquidaÃ§Ã£o manual';
  end if;
  if v_payout.status <> 'approved' then
    raise exception 'A solicitaÃ§Ã£o precisa estar aprovada antes da liquidaÃ§Ã£o';
  end if;
  update public.eva_finance_wallet_entries
  set status = 'withdrawn', approval_reason = v_reason, updated_at = now()
  where id = v_payout.wallet_entry_id and status = 'available';
  if not found then
    raise exception 'Saldo nÃ£o estÃ¡ mais disponÃ­vel para liquidaÃ§Ã£o';
  end if;
  update public.eva_finance_payouts
  set status = 'paid', reviewed_at = now(), reviewed_by = (select auth.uid()), updated_at = now()
  where id = v_payout.id returning * into v_payout;
  perform private.eva_finance_audit(
    v_payout.empresa_id, 'payout.paid_manually', 'payout', v_payout.id, v_reason,
    null, jsonb_build_object('external_payment_dispatched', false)
  );
  return v_payout;
end;
$$;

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
        and p.status in ('requested', 'approved')), 0)::bigint,
    coalesce((select sum(p.amount_cents) from public.eva_finance_payouts p
      where p.empresa_id = p_empresa_id and p.beneficiary_user_id = (select auth.uid())
        and p.status = 'paid'), 0)::bigint
  where private.eva_finance_can_access(p_empresa_id, false);
$$;

revoke all on function public.eva_finance_request_payout(uuid, text) from public, anon;
revoke all on function public.eva_finance_review_payout(uuid, text, text) from public, anon;
revoke all on function public.eva_finance_cancel_my_payout(uuid, text) from public, anon;
revoke all on function public.eva_finance_mark_payout_paid_manually(uuid, text) from public, anon;
revoke all on function public.eva_finance_my_financial_summary(uuid) from public, anon;
grant execute on function public.eva_finance_request_payout(uuid, text) to authenticated;
grant execute on function public.eva_finance_review_payout(uuid, text, text) to authenticated;
grant execute on function public.eva_finance_cancel_my_payout(uuid, text) to authenticated;
grant execute on function public.eva_finance_mark_payout_paid_manually(uuid, text) to authenticated;
grant execute on function public.eva_finance_my_financial_summary(uuid) to authenticated;

comment on table public.eva_finance_payout_approvals is
  'C-Level approval record for internal EVA payout requests. No bank transfer is initiated by this table or its RPCs.';

commit;
