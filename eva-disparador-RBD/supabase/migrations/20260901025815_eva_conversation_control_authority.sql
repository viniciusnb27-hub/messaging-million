-- Governed human/AI conversation control. Browser writes must not decide this state.
begin;

create table if not exists public.eva_conversation_control_receipts (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  human_owner_id uuid not null references auth.users(id) on delete restrict,
  control_mode text not null check (control_mode in ('HUMAN', 'AI')),
  reason_code text not null references public.eva_reason_codes(code),
  summary text,
  outcome_code text,
  next_action text,
  customer_expectation text,
  idempotency_key text not null,
  created_at timestamptz not null default now(),
  unique (empresa_id, conversation_id, idempotency_key)
);

alter table public.eva_conversation_control_receipts enable row level security;
revoke all on public.eva_conversation_control_receipts from public, anon, authenticated;
grant select on public.eva_conversation_control_receipts to authenticated;

create policy eva_conversation_control_receipts_read on public.eva_conversation_control_receipts
  for select to authenticated
  using (
    human_owner_id = (select auth.uid())
    or exists (
      select 1
      from public.conversations c
      where c.id = conversation_id
        and c.device_id is not null
        and private.user_can_access_device((select auth.uid()), c.device_id)
    )
  );

insert into public.eva_reason_codes(code, domain, title, risk_class)
values
  ('CONVERSATION_TAKEOVER', 'CONVERSATION', 'Tomada de controle humano', 'HIGH'),
  ('CONVERSATION_RETURN_TO_AI', 'CONVERSATION', 'Retorno de conversa para EVA', 'HIGH')
on conflict (code) do update set active = true;

create or replace function private.eva_guard_conversation_control_write()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if (new.agent_paused is distinct from old.agent_paused or new.paused_by is distinct from old.paused_by)
    and auth.role() <> 'service_role'
    and current_setting('app.eva_conversation_control_write', true) <> 'on' then
    raise exception 'Conversation control must use governed command' using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists eva_guard_conversation_control_write on public.conversations;
create trigger eva_guard_conversation_control_write
  before update of agent_paused, paused_by on public.conversations
  for each row execute function private.eva_guard_conversation_control_write();

create or replace function public.eva_conversation_takeover(
  p_conversation_id uuid,
  p_reason_code text,
  p_note text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_conversation public.conversations;
  v_receipt public.eva_conversation_control_receipts;
begin
  if v_actor is null or nullif(trim(p_idempotency_key), '') is null then
    raise exception 'Authenticated actor and idempotency key are required' using errcode = '42501';
  end if;
  select * into v_conversation from public.conversations where id = p_conversation_id for update;
  if not found or v_conversation.device_id is null
    or not private.user_can_access_device(v_actor, v_conversation.device_id) then
    raise exception 'Conversation is not authorized for this actor' using errcode = '42501';
  end if;
  select * into v_receipt from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id and conversation_id = p_conversation_id
      and idempotency_key = p_idempotency_key;
  if found then return jsonb_build_object('receiptId', v_receipt.id, 'replayed', true, 'controlMode', v_receipt.control_mode); end if;
  insert into public.eva_conversation_control_receipts(
    empresa_id, conversation_id, human_owner_id, control_mode, reason_code, summary, idempotency_key
  ) values (
    v_conversation.empresa_id, p_conversation_id, v_actor, 'HUMAN',
    coalesce(nullif(trim(p_reason_code), ''), 'CONVERSATION_TAKEOVER'), nullif(trim(p_note), ''), p_idempotency_key
  ) returning * into v_receipt;
  perform set_config('app.eva_conversation_control_write', 'on', true);
  update public.conversations set agent_paused = true, paused_by = 'human' where id = p_conversation_id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_conversation.empresa_id, 'conversation', p_conversation_id, 'conversation.human_takeover', v_receipt.reason_code,
    jsonb_build_object('receipt_id', v_receipt.id, 'external_effects', false), v_actor);
  return jsonb_build_object('receiptId', v_receipt.id, 'replayed', false, 'controlMode', 'HUMAN', 'externalEffects', false);
end;
$$;

create or replace function public.eva_conversation_return_to_ai(
  p_conversation_id uuid,
  p_summary text,
  p_outcome_code text,
  p_next_action text,
  p_customer_expectation text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_conversation public.conversations;
  v_receipt public.eva_conversation_control_receipts;
  v_human_owner_id uuid;
begin
  if v_actor is null or nullif(trim(p_idempotency_key), '') is null
    or nullif(trim(p_summary), '') is null or nullif(trim(p_outcome_code), '') is null
    or nullif(trim(p_next_action), '') is null then
    raise exception 'Return-to-AI evidence and idempotency key are required' using errcode = '22023';
  end if;
  select * into v_conversation from public.conversations where id = p_conversation_id for update;
  if not found or v_conversation.device_id is null
    or not private.user_can_access_device(v_actor, v_conversation.device_id) then
    raise exception 'Conversation is not authorized for this actor' using errcode = '42501';
  end if;
  select * into v_receipt from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id and conversation_id = p_conversation_id
      and idempotency_key = p_idempotency_key;
  if found then return jsonb_build_object('receiptId', v_receipt.id, 'replayed', true, 'controlMode', v_receipt.control_mode); end if;
  if v_conversation.agent_paused is not true then raise exception 'Conversation is not under human control' using errcode = '409'; end if;
  select human_owner_id into v_human_owner_id
    from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id
      and conversation_id = p_conversation_id
      and control_mode = 'HUMAN'
    order by created_at desc
    limit 1;
  if v_human_owner_id is distinct from v_actor then
    raise exception 'Only the current human owner can return this conversation to EVA' using errcode = '42501';
  end if;
  insert into public.eva_conversation_control_receipts(
    empresa_id, conversation_id, human_owner_id, control_mode, reason_code, summary, outcome_code, next_action, customer_expectation, idempotency_key
  ) values (
    v_conversation.empresa_id, p_conversation_id, v_actor, 'AI', 'CONVERSATION_RETURN_TO_AI', trim(p_summary), trim(p_outcome_code), trim(p_next_action), nullif(trim(p_customer_expectation), ''), p_idempotency_key
  ) returning * into v_receipt;
  perform set_config('app.eva_conversation_control_write', 'on', true);
  update public.conversations set agent_paused = false, paused_by = 'none' where id = p_conversation_id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_conversation.empresa_id, 'conversation', p_conversation_id, 'conversation.returned_to_ai', 'CONVERSATION_RETURN_TO_AI',
    jsonb_build_object('receipt_id', v_receipt.id, 'external_effects', false), v_actor);
  return jsonb_build_object('receiptId', v_receipt.id, 'replayed', false, 'controlMode', 'AI', 'externalEffects', false);
end;
$$;

create or replace function public.eva_conversation_human_send_allowed(p_conversation_id uuid)
returns boolean
language sql
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1 from public.conversations c
    where c.id = p_conversation_id
      and c.agent_paused is true
      and c.device_id is not null
      and private.user_can_access_device((select auth.uid()), c.device_id)
  );
$$;

revoke all on function public.eva_conversation_takeover(uuid, text, text, text) from public, anon;
revoke all on function public.eva_conversation_return_to_ai(uuid, text, text, text, text, text) from public, anon;
revoke all on function public.eva_conversation_human_send_allowed(uuid) from public, anon;
grant execute on function public.eva_conversation_takeover(uuid, text, text, text) to authenticated;
grant execute on function public.eva_conversation_return_to_ai(uuid, text, text, text, text, text) to authenticated;
grant execute on function public.eva_conversation_human_send_allowed(uuid) to authenticated;

commit;
