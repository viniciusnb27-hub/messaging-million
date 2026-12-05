begin;

-- dono: Diretoria (Ederson) liga e desliga por empresa via RPC oficial; flag ausente/desligada bloqueia toda gravação.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.aprendizado_conversas', false, '{"high_response_latency_ms":300000}'::jsonb)
on conflict (flag_key) do nothing;

create table public.conversation_rule_signals (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  signal_key text not null check (signal_key in (
    'price_mismatch', 'reply_over_3_sentences', 'reply_over_1_question', 'high_response_latency',
    'objection_unanswered', 'human_request_ignored', 'empty_reply', 'reply_error',
    'repeated_reply', 'unauthorized_promise', 'sensitive_data_present', 'health_content_present'
  )),
  severity text not null check (severity in ('low','medium','high')),
  signal_count integer not null check (signal_count > 0),
  measured_at timestamptz not null default now(),
  unique (empresa_id, conversation_id, signal_key)
);

create table public.conversation_rule_signal_scans (
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  outcome_id uuid not null references public.conversation_outcomes(id) on delete restrict,
  measured_at timestamptz not null default now(),
  primary key (empresa_id, conversation_id)
);

create index conversation_rule_signals_empresa_key_idx
  on public.conversation_rule_signals (empresa_id, signal_key, measured_at desc);
create index conversation_rule_signals_conversation_idx
  on public.conversation_rule_signals (conversation_id, signal_key);

alter table public.conversation_rule_signals enable row level security;
revoke all on table public.conversation_rule_signals from public, anon, authenticated, service_role;
grant select on table public.conversation_rule_signals to authenticated, service_role;
alter table public.conversation_rule_signal_scans enable row level security;
revoke all on table public.conversation_rule_signal_scans from public, anon, authenticated, service_role;
-- Controle interno permanece sem GRANT; a policy explicita o único contexto autorizado caso isso mude.
create policy conversation_rule_signal_scans_service_guard on public.conversation_rule_signal_scans
  for all to service_role
  using (true)
  with check (true);
drop policy if exists eva_patient_auth_lock on public.conversation_rule_signal_scans;
create policy eva_patient_auth_lock on public.conversation_rule_signal_scans
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

drop policy if exists conversation_rule_signals_member_select on public.conversation_rule_signals;
create policy conversation_rule_signals_member_select on public.conversation_rule_signals
  for select to authenticated
  using (exists (
    select 1 from public.crm_empresa_members member
    where member.empresa_id = conversation_rule_signals.empresa_id
      and member.user_id = (select auth.uid())
      and member.active and member.role in ('admin','operator')
  ));

drop policy if exists eva_patient_auth_lock on public.conversation_rule_signals;
create policy eva_patient_auth_lock on public.conversation_rule_signals
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

-- SECURITY DEFINER (justificativa): consulta apenas o estado da flag privada; sem acesso a conversa ou mensagem.
create function public.eva_conversation_rule_signals_enabled(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select coalesce(flag_override.enabled, flag_default.enabled, false)
      from private.eva_feature_flag_defaults flag_default
      left join private.eva_feature_flag_overrides flag_override
        on flag_override.flag_key = flag_default.flag_key
       and flag_override.empresa_id = p_empresa_id
     where flag_default.flag_key = 'eva.aprendizado_conversas'
       and p_empresa_id is not null
  ), false);
$$;
revoke all on function public.eva_conversation_rule_signals_enabled(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_conversation_rule_signals_enabled(uuid) to service_role;

-- SECURITY DEFINER (justificativa): lista apenas ids dos desfechos finais pendentes, por empresa; não lê conteúdo das mensagens.
create function public.eva_conversation_rule_signals_candidates(p_empresa_id uuid, p_limit integer default 100)
returns table(outcome_id uuid, conversation_id uuid, occurred_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'A leitura do lote exige service_role' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_limit < 1 or p_limit > 500 then
    raise exception 'Parâmetros do lote inválidos' using errcode = '22023';
  end if;
  if not public.eva_conversation_rule_signals_enabled(p_empresa_id) then
    return;
  end if;
  return query
  with latest as (
    select distinct on (outcome.conversation_id)
      outcome.id, outcome.conversation_id, outcome.outcome, outcome.occurred_at, outcome.created_at
    from public.conversation_outcomes outcome
    where outcome.empresa_id = p_empresa_id
    order by outcome.conversation_id, outcome.occurred_at desc, outcome.created_at desc, outcome.id desc
  )
  select latest.id, latest.conversation_id, latest.occurred_at
  from latest
  left join public.conversation_rule_signal_scans scan
    on scan.empresa_id = p_empresa_id
   and scan.conversation_id = latest.conversation_id
  where latest.outcome <> 'proposal'
    and scan.outcome_id is distinct from latest.id
  order by latest.occurred_at desc
  limit p_limit;
end;
$$;
revoke all on function public.eva_conversation_rule_signals_candidates(uuid, integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_conversation_rule_signals_candidates(uuid, integer) to service_role;

-- SECURITY DEFINER (justificativa): grava apenas chaves e contagens por service_role; valida flag, empresa e desfecho sem aceitar payload livre.
create function public.eva_conversation_rule_signals_record(
  p_empresa_id uuid,
  p_conversation_id uuid,
  p_outcome_id uuid,
  p_signals jsonb
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_written integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'A gravação de sinais exige service_role' using errcode = '42501';
  end if;
  if not public.eva_conversation_rule_signals_enabled(p_empresa_id) then
    return 0;
  end if;
  if p_empresa_id is null or p_conversation_id is null or p_outcome_id is null then
    raise exception 'Empresa, conversa e desfecho são obrigatórios' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.conversation_outcomes outcome
    where outcome.id = p_outcome_id and outcome.empresa_id = p_empresa_id
      and outcome.conversation_id = p_conversation_id and outcome.outcome <> 'proposal'
      and outcome.id = (
        select latest.id from public.conversation_outcomes latest
        where latest.empresa_id = p_empresa_id and latest.conversation_id = p_conversation_id
        order by latest.occurred_at desc, latest.created_at desc, latest.id desc
        limit 1
      )
  ) then
    return 0;
  end if;
  if p_signals is null or pg_catalog.jsonb_typeof(p_signals) is distinct from 'array'
     or pg_catalog.jsonb_array_length(p_signals) > 12 then
    raise exception 'Sinais inválidos' using errcode = '22023';
  end if;
  if exists (
    select 1
      from pg_catalog.jsonb_array_elements(p_signals) as item(value)
     where pg_catalog.jsonb_typeof(item.value) is distinct from 'object'
        or (select count(*) from pg_catalog.jsonb_object_keys(item.value)) <> 3
        or not (item.value ?& array['signal_key','severity','signal_count'])
        or pg_catalog.jsonb_typeof(item.value->'signal_key') is distinct from 'string'
        or pg_catalog.jsonb_typeof(item.value->'severity') is distinct from 'string'
        or pg_catalog.jsonb_typeof(item.value->'signal_count') is distinct from 'number'
        or item.value->>'signal_key' not in (
          'price_mismatch', 'reply_over_3_sentences', 'reply_over_1_question', 'high_response_latency',
          'objection_unanswered', 'human_request_ignored', 'empty_reply', 'reply_error',
          'repeated_reply', 'unauthorized_promise', 'sensitive_data_present', 'health_content_present'
        )
        or item.value->>'severity' not in ('low','medium','high')
        or (item.value->>'signal_count') !~ '^[1-9][0-9]*$'
  ) then
    raise exception 'Sinais inválidos' using errcode = '22023';
  end if;

  insert into public.conversation_rule_signals (
    empresa_id, conversation_id, signal_key, severity, signal_count, measured_at
  )
  select p_empresa_id, p_conversation_id, parsed.signal_key, parsed.severity, parsed.signal_count, now()
    from pg_catalog.jsonb_to_recordset(p_signals) as parsed(
      signal_key text, severity text, signal_count integer
    )
  on conflict (empresa_id, conversation_id, signal_key) do update
    set severity = excluded.severity,
        signal_count = excluded.signal_count,
        measured_at = excluded.measured_at;

  get diagnostics v_written = row_count;
  insert into public.conversation_rule_signal_scans (empresa_id, conversation_id, outcome_id, measured_at)
  values (p_empresa_id, p_conversation_id, p_outcome_id, now())
  on conflict (empresa_id, conversation_id) do update
    set outcome_id = excluded.outcome_id,
        measured_at = excluded.measured_at;
  return v_written;
end;
$$;
revoke all on function public.eva_conversation_rule_signals_record(uuid, uuid, uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_conversation_rule_signals_record(uuid, uuid, uuid, jsonb) to service_role;

commit;
