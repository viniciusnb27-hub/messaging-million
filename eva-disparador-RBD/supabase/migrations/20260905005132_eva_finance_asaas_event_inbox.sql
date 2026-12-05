-- Durable inbound evidence only. No posting, benefit grant or provider activation.
-- The service must authenticate the webhook and resolve account/tenant server-side.
begin;

create table private.eva_finance_asaas_event_inbox (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  account_ref text not null check (length(account_ref) between 1 and 255),
  event_id text not null,
  normalized_event jsonb not null,
  status text not null default 'PENDING_PROCESSING' check (status='PENDING_PROCESSING'),
  received_at timestamptz not null default now(),
  unique(account_ref,event_id)
);
alter table private.eva_finance_asaas_event_inbox enable row level security;
revoke all on private.eva_finance_asaas_event_inbox from public,anon,authenticated,service_role;

create or replace function public.eva_finance_asaas_event_receive(
  p_empresa_id uuid,p_account_ref text,p_event jsonb
) returns jsonb
language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare
  r private.eva_finance_asaas_event_inbox;
  v_category text;
  v_key text;
  v_inserted boolean;
  v_keys text[] := array['eventId','eventType','paymentId','paymentStatus',
    'grossAmountCents','netAmountCents','externalReference','paymentDate','category'];
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or p_account_ref is null
     or length(p_account_ref) not between 1 and 255
     or p_account_ref ~ '[[:space:][:cntrl:]]'
     or p_event is null or jsonb_typeof(p_event)<>'object' then
    raise exception 'Invalid normalized Asaas event' using errcode='22023';
  end if;
  if not (p_event ?& v_keys) or exists (
    select 1 from jsonb_object_keys(p_event) k where k<>all(v_keys)
  ) then
    raise exception 'Invalid normalized Asaas event' using errcode='22023';
  end if;
  foreach v_key in array array['eventId','eventType','paymentId','paymentStatus','category'] loop
    if jsonb_typeof(p_event->v_key)<>'string'
       or length(p_event->>v_key) not between 1 and 255
       or (p_event->>v_key) ~ '[[:space:][:cntrl:]]' then
      raise exception 'Invalid normalized Asaas event' using errcode='22023';
    end if;
  end loop;
  if length(p_event->>'eventType')>100 or length(p_event->>'paymentStatus')>100
     or (p_event->>'eventType') !~ '^PAYMENT_[A-Z0-9_]+$'
     or (p_event->>'paymentStatus') !~ '^[A-Z][A-Z0-9_]*$' then
    raise exception 'Invalid normalized Asaas event' using errcode='22023';
  end if;
  v_category := case p_event->>'eventType'
    when 'PAYMENT_CONFIRMED' then 'CONFIRMED'
    when 'PAYMENT_RECEIVED' then 'RECEIVED'
    else case when (p_event->>'eventType') ~ 'REFUND|CHARGEBACK'
      or p_event->>'eventType'='PAYMENT_RECEIVED_IN_CASH_UNDONE'
      then 'REVIEW_REQUIRED' else 'OBSERVE' end end;
  if p_event->>'category'<>v_category or
     (v_category in ('CONFIRMED','RECEIVED') and p_event->>'paymentStatus'<>v_category) then
    raise exception 'Invalid normalized Asaas event' using errcode='22023';
  end if;
  foreach v_key in array array['grossAmountCents','netAmountCents'] loop
    if v_key='netAmountCents' and p_event->v_key='null'::jsonb then continue; end if;
    if jsonb_typeof(p_event->v_key)<>'number' or (p_event->>v_key) !~ '^(0|[1-9][0-9]*)$' then
      raise exception 'Invalid normalized Asaas event' using errcode='22023';
    end if;
    if (p_event->>v_key)::numeric > 9007199254740991 then
      raise exception 'Invalid normalized Asaas event' using errcode='22023';
    end if;
  end loop;
  if p_event->'externalReference'<>'null'::jsonb and
     (jsonb_typeof(p_event->'externalReference')<>'string'
      or length(p_event->>'externalReference') not between 1 and 255
      or (p_event->>'externalReference') ~ '[[:space:][:cntrl:]]') then
    raise exception 'Invalid normalized Asaas event' using errcode='22023';
  end if;
  if p_event->'paymentDate'<>'null'::jsonb then
    if jsonb_typeof(p_event->'paymentDate')<>'string'
       or (p_event->>'paymentDate') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      raise exception 'Invalid normalized Asaas event' using errcode='22023';
    end if;
    begin
      if to_char((p_event->>'paymentDate')::date,'YYYY-MM-DD')<>p_event->>'paymentDate' then
        raise exception 'Invalid normalized Asaas event' using errcode='22023';
      end if;
    exception when invalid_datetime_format or datetime_field_overflow then
      raise exception 'Invalid normalized Asaas event' using errcode='22023';
    end;
  end if;

  insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event)
    values(p_empresa_id,p_account_ref,p_event->>'eventId',p_event)
    on conflict(account_ref,event_id) do nothing returning * into r;
  v_inserted := found;
  if not v_inserted then
    select * into r from private.eva_finance_asaas_event_inbox
      where account_ref=p_account_ref and event_id=p_event->>'eventId' for update;
    if not found or r.empresa_id<>p_empresa_id or r.normalized_event<>p_event then
      raise exception 'Asaas event identity conflict' using errcode='23505';
    end if;
  end if;
  -- An acknowledged duplicate is still pending, never a financial posting receipt.
  return jsonb_build_object('id',r.id,'status',r.status,
    'duplicate',not v_inserted,'externalEffects',false);
end;
$$;
revoke all on function public.eva_finance_asaas_event_receive(uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_finance_asaas_event_receive(uuid,text,jsonb) to service_role;

commit;
