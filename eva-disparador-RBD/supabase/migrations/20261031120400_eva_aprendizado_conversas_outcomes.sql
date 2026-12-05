-- Frente 12, parte 1: registra os estados que encerram uma conversa sem
-- apagar o histórico existente. O coletor é por lote, repetível e começa OFF.
begin;

-- dono: Diretoria decide quando habilitar ou desabilitar a coleta por empresa.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.aprendizado_conversas',
  false,
  jsonb_build_object('description', 'Coleta pós-conversa da Frente 12.', 'release', 'fr12_outcomes')
)
on conflict (flag_key) do nothing;

-- SECURITY DEFINER (justificativa): a edge function service_role precisa ler a flag
-- do schema privado; EXECUTE fica restrito a service_role.
create or replace function public.eva_aprendizado_conversas_enabled(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.eva_chips_flag(p_empresa_id, 'eva.aprendizado_conversas');
$$;
revoke all on function public.eva_aprendizado_conversas_enabled(uuid) from public, anon, authenticated;
grant execute on function public.eva_aprendizado_conversas_enabled(uuid) to service_role;

alter table public.conversation_outcomes
  drop constraint if exists conversation_outcomes_outcome_check;
alter table public.conversation_outcomes
  add constraint conversation_outcomes_outcome_check
  check (outcome in ('proposal', 'won', 'lost', 'cancelled', 'opt_out', 'transferred', 'inactive'));

alter table public.conversation_outcomes
  drop constraint if exists conversation_outcomes_source_check;
alter table public.conversation_outcomes
  add constraint conversation_outcomes_source_check
  check (source in ('contract', 'payment', 'crm_lead', 'manual', 'conversation'));

alter table public.conversation_outcomes
  add column if not exists reached_stage text,
  add column if not exists lead_origin text,
  add column if not exists lead_segment text,
  add column if not exists lead_city text;

-- SECURITY DEFINER (justificativa): o gatilho lê atribuição do CRM sem ampliar
-- grants; a flag por empresa continua desligada por padrão.
create or replace function private.eva_conversation_outcome_snapshot()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lead_id uuid;
  v_stage text;
  v_origin text;
  v_segment text;
  v_city text;
begin
  if not private.eva_chips_flag(new.empresa_id, 'eva.aprendizado_conversas') then
    return new;
  end if;

  select lead.id, stage.name
    into v_lead_id, v_stage
  from public.crm_leads lead
  left join public.pipeline_stages stage
    on stage.id = lead.stage_id and stage.empresa_id = lead.empresa_id
  where lead.empresa_id = new.empresa_id
    and (lead.id = new.lead_id or lead.conversation_id = new.conversation_id)
  order by (lead.id = new.lead_id) desc nulls last, lead.updated_at desc
  limit 1;

  if v_lead_id is null then
    return new;
  end if;

  select
    case
      when lower(origin.source) ~ '(an[uú]ncio|ads?|campanha)' then 'anuncio'
      when lower(origin.source) ~ '(site|website)' then 'site'
      when lower(origin.source) ~ '(disparo|blast)' then 'disparo'
      else null
    end,
    nullif(btrim(origin.attribution ->> 'segment'), ''),
    nullif(btrim(origin.attribution ->> 'city'), '')
    into v_origin, v_segment, v_city
  from public.crm_lead_origins origin
  where origin.empresa_id = new.empresa_id and origin.lead_id = v_lead_id
  order by origin.last_seen_at desc, origin.created_at desc
  limit 1;

  new.lead_id := coalesce(new.lead_id, v_lead_id);
  new.reached_stage := coalesce(new.reached_stage, v_stage);
  new.lead_origin := coalesce(new.lead_origin, v_origin);
  new.lead_segment := coalesce(new.lead_segment, v_segment);
  new.lead_city := coalesce(new.lead_city, v_city);
  return new;
end;
$$;
revoke all on function private.eva_conversation_outcome_snapshot() from public, anon, authenticated;

drop trigger if exists conversation_outcome_snapshot on public.conversation_outcomes;
create trigger conversation_outcome_snapshot
  before insert on public.conversation_outcomes
  for each row execute function private.eva_conversation_outcome_snapshot();

create index if not exists conversation_outcomes_terminal_batch_idx
  on public.conversation_outcomes (empresa_id, occurred_at desc)
  where outcome in ('opt_out', 'transferred', 'inactive');

-- A extensão de outcome mantém a decisão de venda separada dos dados de
-- encerramento. Só guarda rótulos de origem conhecidos; nunca copia mensagem.
create or replace function public.eva_conversation_terminal_outcomes_sync(
  p_since timestamptz default (now() - interval '3 days'),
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
    raise exception 'terminal outcomes limit must be between 1 and 5000' using errcode = '22023';
  end if;

  with latest_user_message as (
    select distinct on (m.conversation_id)
      m.conversation_id,
      lower(btrim(coalesce(m.content, ''))) as content
    from public.messages m
    join public.conversations c on c.id = m.conversation_id
    where m.role = 'user'
      and coalesce(c.last_message_at, c.created_at) >= p_since
    order by m.conversation_id, m.created_at desc, m.id desc
  ), candidates as (
    select c.id as conversation_id, c.empresa_id, lead.id as lead_id,
      case
        when coalesce(user_message.content, '') ~ '^(sair|parar|nao quero mais contato|não quero mais contato)[.! ]*$' then 'opt_out'
        when c.status = 'transferred' then 'transferred'
        else 'inactive'
      end as outcome,
      case
        when coalesce(user_message.content, '') ~ '^(sair|parar|nao quero mais contato|não quero mais contato)[.! ]*$' then 'opt_out'
        when c.status = 'transferred' then 'human_transfer'
        else 'no_response_48h'
      end as loss_reason,
      stage.name as reached_stage,
      origin.source as lead_origin,
      origin.segment as lead_segment,
      origin.city as lead_city,
      coalesce(c.last_message_at, c.created_at) as occurred_at,
      c.id::text || ':' || case
        when coalesce(user_message.content, '') ~ '^(sair|parar|nao quero mais contato|não quero mais contato)[.! ]*$' then 'opt_out'
        when c.status = 'transferred' then 'transferred'
        else 'inactive_48h'
      end as idempotency_key
    from public.conversations c
    left join public.crm_leads lead on lead.conversation_id = c.id and lead.empresa_id = c.empresa_id
    left join public.pipeline_stages stage on stage.id = lead.stage_id and stage.empresa_id = lead.empresa_id
    left join lateral (
      select case
        when lower(o.source) ~ '(an[uú]ncio|ads?|campanha)' then 'anuncio'
        when lower(o.source) ~ '(site|website)' then 'site'
        when lower(o.source) ~ '(disparo|blast)' then 'disparo'
        else null
      end as source,
      nullif(btrim(o.attribution ->> 'segment'), '') as segment,
      nullif(btrim(o.attribution ->> 'city'), '') as city
      from public.crm_lead_origins o
      where o.lead_id = lead.id and o.empresa_id = lead.empresa_id
      order by o.last_seen_at desc, o.created_at desc
      limit 1
    ) origin on true
    left join latest_user_message user_message on user_message.conversation_id = c.id
    where coalesce(c.last_message_at, c.created_at) >= p_since
      and public.eva_aprendizado_conversas_enabled(c.empresa_id)
      and (
        coalesce(user_message.content, '') ~ '^(sair|parar|nao quero mais contato|não quero mais contato)[.! ]*$'
        or c.status = 'transferred'
        or (c.status in ('active', 'paused') and coalesce(c.last_message_at, c.created_at) <= now() - interval '48 hours')
      )
      and not exists (
        select 1 from public.conversation_outcomes existing
        where existing.idempotency_key = c.id::text || ':' || case
          when coalesce(user_message.content, '') ~ '^(sair|parar|nao quero mais contato|não quero mais contato)[.! ]*$' then 'opt_out'
          when c.status = 'transferred' then 'transferred'
          else 'inactive_48h'
        end
      )
    order by coalesce(c.last_message_at, c.created_at), c.id
    limit p_limit
  ), inserted as (
    insert into public.conversation_outcomes (
      empresa_id, conversation_id, lead_id, outcome, loss_reason, source,
      reached_stage, lead_origin, lead_segment, lead_city, occurred_at, idempotency_key
    )
    select empresa_id, conversation_id, lead_id, outcome, loss_reason, 'conversation',
      reached_stage, lead_origin, lead_segment, lead_city, occurred_at, idempotency_key
    from candidates
    on conflict (idempotency_key) do nothing
    returning 1
  )
  select count(*)::integer into v_count from inserted;

  return v_count;
end;
$$;
revoke all on function public.eva_conversation_terminal_outcomes_sync(timestamptz, integer) from public, anon, authenticated;
grant execute on function public.eva_conversation_terminal_outcomes_sync(timestamptz, integer) to service_role;

-- O job noturno já existente passa a preencher estes novos terminais, mas só
-- para empresas que optarem pela flag nova. O sync financeiro antigo continua
-- subordinado à flag própria, sem alteração de regra comercial.
-- SECURITY DEFINER (justificativa): valida o papel service_role e chama os syncs
-- restritos; mantém EXECUTE exclusivo para service_role.
create or replace function public.eva_conversation_outcomes_tick(p_limit integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_limit integer := greatest(1, least(coalesce(p_limit, 500), 5000));
  v_count integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'outcomes_tick_denied' using errcode = '42501';
  end if;

  if exists (select 1 from public.crm_empresas c
             where private.eva_chips_flag(c.id, 'eva.conversation_outcomes_events')) then
    v_count := public.eva_conversation_outcomes_sync(now() - interval '3 days', v_limit);
  end if;

  v_count := v_count + public.eva_conversation_terminal_outcomes_sync(now() - interval '3 days', v_limit);
  return v_count;
end;
$$;
revoke all on function public.eva_conversation_outcomes_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_conversation_outcomes_tick(integer) to service_role;

commit;
