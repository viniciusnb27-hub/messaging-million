-- Frente 1: resultado da conversa (o "gabarito" para a IA aprender).
--
-- public.conversation_outcomes liga conversa -> lead -> proposta/venda/perda/
-- cancelamento, com valor e motivo. E um historico append-only de transicoes
-- (a linha mais recente de cada conversa e o desfecho atual). Preenchida por
-- public.eva_conversation_outcomes_sync a partir de contratos, pagamentos
-- (Asaas, ja conciliados em eva_finance_payments) e leads perdidos do CRM.
--
-- Seguranca: RLS ligada; leitura so para membros ativos (admin/operator) da
-- empresa; escrita so service_role. As RPCs sao SECURITY INVOKER. O sync e
-- service_role only e nenhum agendador o chama nesta migration (sem efeito
-- ate o dono pedir); nao ha provedor externo nem mensagem envolvida.
begin;

create table if not exists public.conversation_outcomes (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  lead_id uuid references public.crm_leads(id) on delete set null,
  contract_id uuid references public.eva_finance_contracts(id) on delete set null,
  outcome text not null check (outcome in ('proposal','won','lost','cancelled')),
  amount_cents bigint check (amount_cents is null or amount_cents >= 0),
  currency text not null default 'BRL' check (currency = 'BRL'),
  loss_reason text check (loss_reason is null or length(btrim(loss_reason)) between 1 and 200),
  cancel_reason text check (cancel_reason is null or length(btrim(cancel_reason)) between 1 and 200),
  source text not null check (source in ('contract','payment','crm_lead','manual')),
  source_ref text,
  occurred_at timestamptz not null default now(),
  idempotency_key text not null unique,
  created_at timestamptz not null default now()
);

create index if not exists conversation_outcomes_conversation_idx
  on public.conversation_outcomes (conversation_id, occurred_at desc);
create index if not exists conversation_outcomes_empresa_outcome_idx
  on public.conversation_outcomes (empresa_id, outcome, occurred_at desc);
create index if not exists conversation_outcomes_lead_idx
  on public.conversation_outcomes (lead_id) where lead_id is not null;
create index if not exists conversation_outcomes_contract_idx
  on public.conversation_outcomes (contract_id) where contract_id is not null;

alter table public.conversation_outcomes enable row level security;
revoke all on table public.conversation_outcomes from public, anon, authenticated;
grant select on table public.conversation_outcomes to authenticated;
grant select, insert on table public.conversation_outcomes to service_role;

drop policy if exists conversation_outcomes_member_select on public.conversation_outcomes;
create policy conversation_outcomes_member_select on public.conversation_outcomes
  for select to authenticated
  using (exists (
    select 1 from public.crm_empresa_members m
    where m.empresa_id = conversation_outcomes.empresa_id
      and m.user_id = (select auth.uid())
      and m.active and m.role in ('admin','operator')
  ));

drop policy if exists eva_patient_auth_lock on public.conversation_outcomes;
create policy eva_patient_auth_lock on public.conversation_outcomes
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

drop policy if exists conversation_outcomes_service_all on public.conversation_outcomes;
create policy conversation_outcomes_service_all on public.conversation_outcomes
  for all to service_role using (true) with check (true);

-- Desfecho atual de uma conversa (RLS decide quem enxerga).
create or replace function public.eva_conversation_outcome_current(p_conversation_id uuid)
returns table (
  outcome text, amount_cents bigint, loss_reason text, cancel_reason text,
  lead_id uuid, contract_id uuid, occurred_at timestamptz
)
language sql
stable
security invoker
set search_path = pg_catalog, public
as $$
  select o.outcome, o.amount_cents, o.loss_reason, o.cancel_reason, o.lead_id, o.contract_id, o.occurred_at
  from public.conversation_outcomes o
  where o.conversation_id = p_conversation_id
  order by o.occurred_at desc, o.created_at desc
  limit 1;
$$;
revoke all on function public.eva_conversation_outcome_current(uuid) from public, anon;
grant execute on function public.eva_conversation_outcome_current(uuid) to authenticated, service_role;

-- Preenche desfechos a partir do CRM/ERP. Idempotente (idempotency_key).
-- Conversa do lead = a mais recente da empresa cujo telefone bate com a
-- identidade 'phone' do lead.
create or replace function public.eva_conversation_outcomes_sync(
  p_since timestamptz default (now() - interval '2 days'),
  p_limit integer default 500
)
returns integer
language plpgsql
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_count integer := 0;
begin
  if p_limit < 1 or p_limit > 5000 then
    raise exception 'outcomes sync limit must be between 1 and 5000' using errcode = '22023';
  end if;

  with contract_events as (
    select k.empresa_id, k.source_lead_id as lead_id, k.id as contract_id,
      case
        when k.status = 'cancelled' then 'cancelled'
        when paid.amount_cents is not null then 'won'
        else 'proposal'
      end as outcome,
      case when paid.amount_cents is not null then paid.amount_cents else k.gross_amount_cents end as amount_cents,
      null::text as loss_reason,
      case when k.status = 'cancelled' then 'contract_cancelled' end as cancel_reason,
      case when k.status <> 'cancelled' and paid.amount_cents is not null then 'payment' else 'contract' end as source,
      coalesce(paid.paid_at, k.updated_at) as occurred_at
    from public.eva_finance_contracts k
    left join lateral (
      select sum(p.amount_cents)::bigint as amount_cents, max(p.paid_at) as paid_at
      from public.eva_finance_installments n
      join public.eva_finance_payments p on p.installment_id = n.id and p.status = 'confirmed'
      where n.contract_id = k.id
    ) paid on true
    where k.source_lead_id is not null
      and k.updated_at >= p_since
  ),
  lost_events as (
    select l.empresa_id, l.id as lead_id, null::uuid as contract_id, 'lost'::text as outcome,
      null::bigint as amount_cents, l.loss_reason_code as loss_reason, null::text as cancel_reason,
      'crm_lead'::text as source, l.updated_at as occurred_at
    from public.crm_leads l
    where l.lifecycle_status = 'lost' and l.updated_at >= p_since
  ),
  events as (
    select * from contract_events
    union all
    select * from lost_events
  ),
  mapped as (
    select e.*,
      (select c.id
         from public.crm_lead_identities i
         join public.conversations c
           on c.empresa_id = i.empresa_id
          and regexp_replace(c.contact_number, '\D', '', 'g') = i.canonical_value
        where i.lead_id = e.lead_id and i.kind = 'phone'
        order by c.last_message_at desc nulls last, c.created_at desc
        limit 1) as conversation_id
    from events e
  ),
  ins as (
    insert into public.conversation_outcomes (
      empresa_id, conversation_id, lead_id, contract_id, outcome, amount_cents,
      loss_reason, cancel_reason, source, source_ref, occurred_at, idempotency_key
    )
    select m.empresa_id, m.conversation_id, m.lead_id, m.contract_id, m.outcome, m.amount_cents,
           m.loss_reason, m.cancel_reason, m.source, coalesce(m.contract_id, m.lead_id)::text, m.occurred_at,
           m.source || ':' || coalesce(m.contract_id, m.lead_id)::text || ':' || m.outcome
    from mapped m
    where m.conversation_id is not null
    order by m.occurred_at desc
    limit p_limit
    on conflict (idempotency_key) do nothing
    returning 1
  )
  select count(*)::integer into v_count from ins;

  return v_count;
end;
$$;
revoke all on function public.eva_conversation_outcomes_sync(timestamptz, integer) from public, anon, authenticated;
grant execute on function public.eva_conversation_outcomes_sync(timestamptz, integer) to service_role;

commit;
