-- Noite N3 (27/10/2026): indicação com link rastreado, pesquisa de satisfação pós-consulta e
-- resultado de cada conversa preenchido por eventos. Tudo atrás de flag DESLIGADA; nada é
-- enviado nesta migration.
--
-- 1. Indicação (eva.referral_request)
--    * private.eva_referral_links: um código IND-XXXXXX por cliente que indica (estável).
--    * O link de WhatsApp leva o código no texto. A 1ª mensagem do indicado com o código liga a
--      conversa ao indicador (private.eva_referrals) e grava a origem em crm_lead_origins com
--      attribution.channel = 'INDICACAO' (a origem mais antiga manda: a data de 1ª aparição é a
--      criação do lead). O ROAS (eva_roas_report) e eva_lead_attribution já leem essa origem, então
--      o canal "Indicação" aparece sem tocar na função do ROAS.
--    * Recusas: auto-indicação (mesmo lead ou mesmo telefone), cliente que já existia (lead com mais
--      de 3 dias ou com contrato) e conversa sem lead em 3 dias.
-- 2. Pesquisa de satisfação (eva.satisfaction_survey)
--    * Candidatos (consulta FINISHED há 1 h a 2 dias, janela de 8h às 20h de São Paulo) e o pedido de
--      indicação (1ª consulta há 1 a 7 dias, sem nota baixa) saem por public.eva_postconsult_candidates;
--      quem envia é a Edge eva-postconsult-engine (opt-out, supressão, chip e outbox).
--    * A resposta numérica (0 a 10) vira public.eva_satisfaction_responses por gatilho em messages.
--      Nota até 6 abre alerta (alert_status open), põe a etiqueta "Nota baixa" no CRM e grava
--      satisfaction.low_score no eva_event_ledger.
-- 3. Resultado da conversa por eventos (eva.conversation_outcomes_events)
--    * Gatilhos em crm_leads (perdido), eva_finance_payments (pago) e eva_finance_contracts
--      (cancelado) gravam public.conversation_outcomes com a mesma idempotency_key do sync, então o
--      sync em lote (eva_conversation_outcomes_sync) e os eventos nunca duplicam. Qualquer erro vira
--      aviso: nunca bloqueia pagamento nem CRM.
-- SECURITY DEFINER (justificativa): as funcoes DEFINER leem e gravam tabelas private (touches, links, indicacoes)
-- ou gatilhos que precisam gravar em tabelas sem grant ao papel de quem dispara; todas usam search_path vazio,
-- tem revoke from public e so as de leitura do painel ficam abertas a authenticated (com checagem de membro dentro).
-- dono: Diretoria (Ederson) liga e desliga as tres flags por empresa; o time de TI so executa.
begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled, config) values
  ('eva.referral_request', false, jsonb_build_object(
    'description', 'Pede indicação depois da 1ª consulta e rastreia o link como canal Indicação.',
    'release', 'eva_noite_n3_20261027')),
  ('eva.satisfaction_survey', false, jsonb_build_object(
    'description', 'Pergunta a nota de 0 a 10 depois da consulta, grava no CRM e alerta nota baixa.',
    'release', 'eva_noite_n3_20261027')),
  ('eva.conversation_outcomes_events', false, jsonb_build_object(
    'description', 'Grava vendeu/perdeu/cancelou de cada conversa por evento (além do sync em lote).',
    'release', 'eva_noite_n3_20261027'))
on conflict (flag_key) do nothing;

-- ── Toques pós-consulta (pesquisa e pedido de indicação) ─────────────────────────────────────
-- Sem FK para lead e conversa: o arquivamento e a limpeza de teste recusam FK desconhecida.
create table private.eva_postconsult_touches (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  kind text not null check (kind in ('referral_request', 'satisfaction_survey')),
  lead_id uuid not null,
  conversation_id uuid not null,
  subject_ref text not null,
  status text not null default 'CLAIMED' check (status in ('CLAIMED', 'SENT', 'FAILED', 'SKIPPED')),
  reason text,
  created_at timestamptz not null default now(),
  finished_at timestamptz,
  unique (kind, subject_ref)
);
create index eva_postconsult_touches_conversation_idx
  on private.eva_postconsult_touches (conversation_id, kind, status, created_at desc);
create index eva_postconsult_touches_lead_idx on private.eva_postconsult_touches (lead_id, kind);
create index eva_postconsult_touches_empresa_idx on private.eva_postconsult_touches (empresa_id, created_at desc);
alter table private.eva_postconsult_touches enable row level security;
create policy eva_postconsult_touches_deny on private.eva_postconsult_touches using (false);
revoke all on table private.eva_postconsult_touches from public, anon, authenticated, service_role;

-- ── Indicação ────────────────────────────────────────────────────────────────────────────────
create table private.eva_referral_links (
  code text primary key check (code ~ '^IND-[A-Z0-9]{6}$'),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  referrer_lead_id uuid not null,
  created_at timestamptz not null default now(),
  unique (empresa_id, referrer_lead_id)
);
create table private.eva_referrals (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  code text not null references private.eva_referral_links(code) on delete cascade,
  referrer_lead_id uuid not null,
  referred_lead_id uuid,
  conversation_id uuid not null,
  status text not null default 'pending' check (status in ('pending', 'attributed', 'rejected')),
  reject_reason text,
  created_at timestamptz not null default now(),
  attributed_at timestamptz,
  unique (empresa_id, conversation_id)
);
create unique index eva_referrals_referred_idx
  on private.eva_referrals (empresa_id, referred_lead_id) where referred_lead_id is not null;
create index eva_referrals_referrer_idx on private.eva_referrals (empresa_id, referrer_lead_id, status);
create index eva_referrals_code_idx on private.eva_referrals (code);
alter table private.eva_referral_links enable row level security;
alter table private.eva_referrals enable row level security;
create policy eva_referral_links_deny on private.eva_referral_links using (false);
create policy eva_referrals_deny on private.eva_referrals using (false);
revoke all on table private.eva_referral_links, private.eva_referrals
  from public, anon, authenticated, service_role;

-- Código (e link de WhatsApp) do cliente que indica. Só service_role; flag por empresa.
create function public.eva_referral_link_get(p_lead_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lead public.crm_leads;
  v_code text;
  v_number text;
  v_attempt integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'referral_denied' using errcode = '42501';
  end if;
  select * into v_lead from public.crm_leads where id = p_lead_id;
  if not found or v_lead.lifecycle_status = 'archived' then
    return jsonb_build_object('ok', false, 'code', 'lead_unavailable');
  end if;
  if not private.eva_chips_flag(v_lead.empresa_id, 'eva.referral_request') then
    return jsonb_build_object('ok', false, 'code', 'flag_off');
  end if;
  select regexp_replace(s.whatsapp_number, '\D', '', 'g') into v_number
    from private.eva_lead_intake_sources s
   where s.empresa_id = v_lead.empresa_id and s.active and s.whatsapp_number is not null
   order by s.source_key
   limit 1;
  if v_number is null or v_number = '' then
    return jsonb_build_object('ok', false, 'code', 'no_whatsapp_number');
  end if;

  select l.code into v_code from private.eva_referral_links l
   where l.empresa_id = v_lead.empresa_id and l.referrer_lead_id = p_lead_id;
  if v_code is null then
    loop
      v_attempt := v_attempt + 1;
      v_code := 'IND-' || upper(substr(translate(
        encode(extensions.gen_random_bytes(8), 'base64'), '+/=0O1I', ''), 1, 6));
      exit when char_length(v_code) = 10 and not exists (
        select 1 from private.eva_referral_links where code = v_code);
      if v_attempt > 5 then
        raise exception using errcode = '55000', message = 'referral code unavailable';
      end if;
    end loop;
    insert into private.eva_referral_links (code, empresa_id, referrer_lead_id)
    values (v_code, v_lead.empresa_id, p_lead_id)
    on conflict (empresa_id, referrer_lead_id) do nothing;
    select l.code into v_code from private.eva_referral_links l
     where l.empresa_id = v_lead.empresa_id and l.referrer_lead_id = p_lead_id;
  end if;

  return jsonb_build_object('ok', true, 'code', v_code,
    'link', 'https://wa.me/' || v_number || '?text='
      || replace('Oi! Fui indicado por um amigo. Codigo ' || v_code, ' ', '%20'));
end;
$$;
revoke all on function public.eva_referral_link_get(uuid) from public, anon, authenticated;
grant execute on function public.eva_referral_link_get(uuid) to service_role;

-- Decide uma indicação pendente: atribui ao canal Indicação ou recusa com motivo.
create function private.eva_referral_resolve(p_referral_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  r private.eva_referrals;
  v_lead public.crm_leads;
  v_ref_lead public.crm_leads;
  v_phone text;
  v_ref_phone text;
begin
  select * into r from private.eva_referrals where id = p_referral_id for update;
  if not found or r.status <> 'pending' then
    return coalesce(r.status, 'missing');
  end if;

  select lead.* into v_lead
    from public.crm_leads lead
   where lead.empresa_id = r.empresa_id and lead.conversation_id = r.conversation_id
     and lead.lifecycle_status <> 'archived'
   limit 1;
  if v_lead.id is null then
    select lead.* into v_lead
      from public.conversations c
      join public.crm_lead_identities i on i.empresa_id = c.empresa_id
       and i.kind in ('phone', 'phone_br')
       and i.canonical_value = regexp_replace(coalesce(c.contact_number, ''), '\D', '', 'g')
      join public.crm_leads lead on lead.id = i.lead_id and lead.lifecycle_status <> 'archived'
     where c.id = r.conversation_id
     order by lead.updated_at desc
     limit 1;
  end if;

  if v_lead.id is null then
    if r.created_at < now() - interval '3 days' then
      update private.eva_referrals set status = 'rejected', reject_reason = 'sem_lead' where id = r.id;
      return 'rejected';
    end if;
    return 'pending';
  end if;

  select * into v_ref_lead from public.crm_leads where id = r.referrer_lead_id;
  v_phone := right(regexp_replace(coalesce(v_lead.contact_number, ''), '\D', '', 'g'), 8);
  v_ref_phone := right(regexp_replace(coalesce(v_ref_lead.contact_number, ''), '\D', '', 'g'), 8);
  if v_lead.id = r.referrer_lead_id or (v_phone <> '' and v_phone = v_ref_phone) then
    update private.eva_referrals set status = 'rejected', reject_reason = 'auto_indicacao',
      referred_lead_id = v_lead.id where id = r.id;
    return 'rejected';
  end if;
  if v_lead.created_at < now() - interval '3 days' or exists (
       select 1 from public.eva_finance_contracts k where k.source_lead_id = v_lead.id) then
    update private.eva_referrals set status = 'rejected', reject_reason = 'cliente_existente',
      referred_lead_id = v_lead.id where id = r.id;
    return 'rejected';
  end if;
  if exists (select 1 from private.eva_referrals x
              where x.empresa_id = r.empresa_id and x.referred_lead_id = v_lead.id) then
    update private.eva_referrals set status = 'rejected', reject_reason = 'ja_indicado' where id = r.id;
    return 'rejected';
  end if;

  update private.eva_referrals
     set status = 'attributed', referred_lead_id = v_lead.id, attributed_at = now()
   where id = r.id;

  -- Origem "Indicação": entra antes da origem automática do lead (a mais antiga manda no ROAS).
  insert into public.crm_lead_origins (
    empresa_id, lead_id, source, external_id, attribution, first_seen_at, last_seen_at)
  values (r.empresa_id, v_lead.id, 'indicacao', 'ind:' || r.code || ':' || v_lead.id::text,
    jsonb_build_object('channel', 'INDICACAO', 'utm_source', 'indicacao', 'utm_medium', 'link',
      'utm_campaign', 'indicacao', 'cost_center', 'INDICACAO', 'referral_code', r.code),
    least(now(), v_lead.created_at) - interval '1 second', now())
  on conflict (empresa_id, source, external_id) do update set last_seen_at = now();

  insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
  values (r.empresa_id, 'client', v_lead.id, 'referral.attributed', null,
    jsonb_build_object('empresa_id', r.empresa_id, 'client_id', v_lead.id, 'lead_id', v_lead.id,
      'referrer_client_id', r.referrer_lead_id, 'channel', 'INDICACAO', 'actor', 'EVA_INTERNO'));
  return 'attributed';
end;
$$;
revoke all on function private.eva_referral_resolve(uuid) from public, anon, authenticated;
grant execute on function private.eva_referral_resolve(uuid) to service_role;

-- Mensagem do indicado com o código IND-XXXXXX. Nunca falha a mensagem.
create function private.eva_referral_claim()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_code text;
  v_link private.eva_referral_links;
  v_conversation public.conversations;
  v_id uuid;
begin
  begin
    v_code := upper((regexp_match(new.content, '(?i)\m(IND-[A-Z0-9]{6})\M'))[1]);
    if v_code is null then
      return null;
    end if;
    select * into v_link from private.eva_referral_links where code = v_code;
    if not found then
      return null;
    end if;
    select * into v_conversation from public.conversations where id = new.conversation_id;
    if v_conversation.id is null or v_conversation.empresa_id is distinct from v_link.empresa_id
       or not private.eva_chips_flag(v_link.empresa_id, 'eva.referral_request') then
      return null;
    end if;
    insert into private.eva_referrals (empresa_id, code, referrer_lead_id, conversation_id)
    values (v_link.empresa_id, v_code, v_link.referrer_lead_id, v_conversation.id)
    on conflict (empresa_id, conversation_id) do nothing
    returning id into v_id;
    if v_id is not null then
      perform private.eva_referral_resolve(v_id);
    end if;
  exception when others then
    raise warning 'eva_referral_claim_skipped: % (%)', sqlerrm, sqlstate;
  end;
  return null;
end;
$$;
revoke all on function private.eva_referral_claim() from public, anon, authenticated;

create trigger eva_referral_claim
  after insert on public.messages
  for each row
  when (new.role = 'user'::public.message_role and new.content like '%IND-%')
  execute function private.eva_referral_claim();

-- Indicações que chegaram antes do lead existir: o agendador tenta de novo.
create function public.eva_referral_resolve_pending(p_limit integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_done integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'referral_denied' using errcode = '42501';
  end if;
  for v_id in
    select r.id from private.eva_referrals r
     where r.status = 'pending' and r.created_at > now() - interval '4 days'
     order by r.created_at limit greatest(1, least(coalesce(p_limit, 100), 500))
  loop
    if private.eva_referral_resolve(v_id) <> 'pending' then v_done := v_done + 1; end if;
  end loop;
  return v_done;
end;
$$;
revoke all on function public.eva_referral_resolve_pending(integer) from public, anon, authenticated;
grant execute on function public.eva_referral_resolve_pending(integer) to service_role;

-- Painel: quantas indicações chegaram, quantas viraram venda e quem mais indica (sem nome nem telefone).
create function public.eva_referral_report(p_empresa_id uuid, p_start date, p_end date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_from timestamptz;
  v_to timestamptz;
  v_result jsonb;
begin
  if p_empresa_id is null or p_start is null or p_end is null or p_end < p_start or p_end - p_start > 400 then
    raise exception 'eva_referral_invalid_input' using errcode = '22023';
  end if;
  if auth.role() is distinct from 'service_role' and not exists (
       select 1 from public.crm_empresa_members m
        where m.empresa_id = p_empresa_id and m.user_id = (select auth.uid())
          and m.active and m.role in ('admin', 'operator')) then
    raise exception 'referral_denied' using errcode = '42501';
  end if;
  v_from := p_start::timestamp at time zone 'America/Sao_Paulo';
  v_to := (p_end + 1)::timestamp at time zone 'America/Sao_Paulo';
  with period as (
    select r.* from private.eva_referrals r
     where r.empresa_id = p_empresa_id and r.created_at >= v_from and r.created_at < v_to
  ), paid as (
    select distinct p.referred_lead_id
      from period p
      join public.eva_finance_contracts k on k.source_lead_id = p.referred_lead_id and k.empresa_id = p_empresa_id
      join public.eva_finance_installments i on i.contract_id = k.id
      join public.eva_finance_payments pay on pay.installment_id = i.id
     where p.status = 'attributed' and pay.status = 'confirmed' and pay.reversed_at is null
  ), top as (
    select p.referrer_lead_id, count(*) filter (where p.status = 'attributed') as attributed,
           count(*) filter (where p.referred_lead_id in (select referred_lead_id from paid)) as converted
      from period p group by p.referrer_lead_id
     order by 2 desc, 3 desc limit 10
  )
  select jsonb_build_object(
    'period', jsonb_build_object('start', p_start, 'end', p_end),
    'received', (select count(*) from period),
    'attributed', (select count(*) from period where status = 'attributed'),
    'rejected', (select count(*) from period where status = 'rejected'),
    'converted', (select count(*) from paid),
    'top_referrers', coalesce((select jsonb_agg(jsonb_build_object(
        'referrer_client_id', t.referrer_lead_id, 'attributed', t.attributed, 'converted', t.converted)) from top t), '[]'::jsonb))
    into v_result;
  return v_result;
end;
$$;
revoke all on function public.eva_referral_report(uuid, date, date) from public, anon;
grant execute on function public.eva_referral_report(uuid, date, date) to authenticated, service_role;

-- ── Pesquisa de satisfação ───────────────────────────────────────────────────────────────────
create table public.eva_satisfaction_responses (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null,
  conversation_id uuid not null,
  touch_id uuid not null unique,
  score smallint not null check (score between 0 and 10),
  comment text check (comment is null or length(comment) <= 500),
  low boolean not null,
  alert_status text not null default 'none' check (alert_status in ('none', 'open', 'handled')),
  handled_by uuid references auth.users(id) on delete set null,
  handled_at timestamptz,
  answered_at timestamptz not null default now(),
  check ((alert_status = 'none') = (not low))
);
create index eva_satisfaction_responses_lead_idx on public.eva_satisfaction_responses (lead_id, answered_at desc);
create index eva_satisfaction_responses_empresa_idx on public.eva_satisfaction_responses (empresa_id, answered_at desc);
create index eva_satisfaction_responses_open_idx on public.eva_satisfaction_responses (empresa_id)
  where alert_status = 'open';
create index eva_satisfaction_responses_handler_idx on public.eva_satisfaction_responses (handled_by)
  where handled_by is not null;

alter table public.eva_satisfaction_responses enable row level security;
revoke all on table public.eva_satisfaction_responses from public, anon, authenticated;
grant select on table public.eva_satisfaction_responses to authenticated;
grant select, insert, update on table public.eva_satisfaction_responses to service_role;
create policy eva_satisfaction_responses_member_select on public.eva_satisfaction_responses
  for select to authenticated
  using (exists (
    select 1 from public.crm_empresa_members m
     where m.empresa_id = eva_satisfaction_responses.empresa_id
       and m.user_id = (select auth.uid()) and m.active and m.role in ('admin', 'operator')));
create policy eva_patient_auth_lock on public.eva_satisfaction_responses
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_satisfaction_responses_service_all on public.eva_satisfaction_responses
  for all to service_role using (true) with check (true);

-- Resposta numérica à pesquisa. Aceita "9", "nota 9", "9/10" e "9 - ótimo". Texto com outro
-- assunto ("7 dias") não conta. Nunca falha a mensagem.
create function private.eva_satisfaction_capture()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_touch private.eva_postconsult_touches;
  v_match text[];
  v_score integer;
  v_comment text;
  v_low boolean;
  v_response_id uuid;
  v_tag_id uuid;
begin
  begin
    v_match := regexp_match(btrim(new.content),
      '^(?:nota\s*[:=-]?\s*)?(10|[0-9])(?:\s*/\s*10)?\s*(?:[-,.:!;]+\s*([\s\S]*))?$', 'i');
    if v_match is null then
      return null;
    end if;
    select t.* into v_touch
      from private.eva_postconsult_touches t
     where t.conversation_id = new.conversation_id and t.kind = 'satisfaction_survey'
       and t.status = 'SENT' and t.finished_at > now() - interval '3 days'
       and not exists (select 1 from public.eva_satisfaction_responses r where r.touch_id = t.id)
     order by t.finished_at desc limit 1;
    if not found or not private.eva_chips_flag(v_touch.empresa_id, 'eva.satisfaction_survey') then
      return null;
    end if;
    v_score := v_match[1]::integer;
    v_comment := nullif(left(btrim(coalesce(v_match[2], '')), 500), '');
    v_low := v_score <= 6;
    insert into public.eva_satisfaction_responses (
      empresa_id, lead_id, conversation_id, touch_id, score, comment, low, alert_status)
    values (v_touch.empresa_id, v_touch.lead_id, v_touch.conversation_id, v_touch.id, v_score,
      v_comment, v_low, case when v_low then 'open' else 'none' end)
    on conflict (touch_id) do nothing
    returning id into v_response_id;
    if v_response_id is null then
      return null;
    end if;

    insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
    values (v_touch.empresa_id, 'client', v_touch.lead_id,
      case when v_low then 'satisfaction.low_score' else 'satisfaction.answered' end, null,
      jsonb_build_object('empresa_id', v_touch.empresa_id, 'client_id', v_touch.lead_id,
        'lead_id', v_touch.lead_id, 'response_id', v_response_id, 'score', v_score,
        'actor', 'EVA_INTERNO'));

    if v_low then
      insert into public.crm_lead_tags (empresa_id, name, color)
      values (v_touch.empresa_id, 'Nota baixa', '#dc2626')
      on conflict (empresa_id, name) do update set updated_at = now()
      returning id into v_tag_id;
      insert into public.crm_lead_tag_links (empresa_id, lead_id, tag_id)
      values (v_touch.empresa_id, v_touch.lead_id, v_tag_id)
      on conflict do nothing;
    end if;
  exception when others then
    raise warning 'eva_satisfaction_capture_skipped: % (%)', sqlerrm, sqlstate;
  end;
  return null;
end;
$$;
revoke all on function private.eva_satisfaction_capture() from public, anon, authenticated;

create trigger eva_satisfaction_capture
  after insert on public.messages
  for each row
  when (new.role = 'user'::public.message_role and char_length(new.content) <= 600)
  execute function private.eva_satisfaction_capture();

-- Nota mais recente de cada cliente, para a lista e a ficha do CRM (RLS de quem chama).
create function public.eva_crm_lead_satisfaction(p_lead_ids uuid[])
returns table (lead_id uuid, score smallint, comment text, low boolean, alert_status text, answered_at timestamptz)
language sql
stable
security invoker
set search_path = pg_catalog, public
as $$
  select distinct on (r.lead_id) r.lead_id, r.score, r.comment, r.low, r.alert_status, r.answered_at
    from public.eva_satisfaction_responses r
   where r.lead_id = any (coalesce(p_lead_ids, '{}'::uuid[]))
   order by r.lead_id, r.answered_at desc;
$$;
revoke all on function public.eva_crm_lead_satisfaction(uuid[]) from public, anon;
grant execute on function public.eva_crm_lead_satisfaction(uuid[]) to authenticated, service_role;

-- Resumo do período: nota média, promotores (9 e 10), detratores (0 a 6) e alertas abertos.
create function public.eva_satisfaction_summary(p_empresa_id uuid, p_start date, p_end date)
returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_from timestamptz;
  v_to timestamptz;
  v_result jsonb;
begin
  if p_empresa_id is null or p_start is null or p_end is null or p_end < p_start or p_end - p_start > 400 then
    raise exception 'eva_satisfaction_invalid_input' using errcode = '22023';
  end if;
  v_from := p_start::timestamp at time zone 'America/Sao_Paulo';
  v_to := (p_end + 1)::timestamp at time zone 'America/Sao_Paulo';
  select jsonb_build_object(
    'answered', count(*),
    'average', round(avg(score)::numeric, 1),
    'promoters', count(*) filter (where score >= 9),
    'detractors', count(*) filter (where score <= 6),
    'nps', case when count(*) > 0 then round(100.0 * (count(*) filter (where score >= 9)
              - count(*) filter (where score <= 6)) / count(*)) end,
    'open_alerts', (select count(*) from public.eva_satisfaction_responses a
                     where a.empresa_id = p_empresa_id and a.alert_status = 'open'))
    into v_result
    from public.eva_satisfaction_responses
   where empresa_id = p_empresa_id and answered_at >= v_from and answered_at < v_to;
  return v_result;
end;
$$;
revoke all on function public.eva_satisfaction_summary(uuid, date, date) from public, anon;
grant execute on function public.eva_satisfaction_summary(uuid, date, date) to authenticated, service_role;

-- Atendente marca o alerta de nota baixa como tratado (só muda o estado do alerta).
create function public.eva_satisfaction_alert_handle(p_response_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_empresa uuid;
begin
  select empresa_id into v_empresa from public.eva_satisfaction_responses where id = p_response_id;
  if v_empresa is null then
    return jsonb_build_object('ok', false, 'code', 'not_found');
  end if;
  if auth.role() is distinct from 'service_role' and not exists (
       select 1 from public.crm_empresa_members m
        where m.empresa_id = v_empresa and m.user_id = (select auth.uid())
          and m.active and m.role in ('admin', 'operator')) then
    raise exception 'satisfaction_denied' using errcode = '42501';
  end if;
  update public.eva_satisfaction_responses
     set alert_status = 'handled', handled_by = (select auth.uid()), handled_at = now()
   where id = p_response_id and alert_status = 'open';
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function public.eva_satisfaction_alert_handle(uuid) from public, anon;
grant execute on function public.eva_satisfaction_alert_handle(uuid) to authenticated, service_role;

-- ── Candidatos pós-consulta (quem envia é a Edge eva-postconsult-engine) ─────────────────────
create function public.eva_postconsult_candidates(p_limit integer default 20)
returns table (
  touch_kind text, subject_ref text, tenant_id uuid, lead_id uuid, conv_id uuid,
  anchor_ts timestamptz, body_template text, vars jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  e record;
  v_limit integer := greatest(1, least(coalesce(p_limit, 20), 100));
  v_hour integer := extract(hour from now() at time zone 'America/Sao_Paulo')::integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'postconsult_denied' using errcode = '42501';
  end if;
  -- Janela de 8h às 20h (São Paulo), todos os dias.
  if v_hour < 8 or v_hour >= 20 then
    return;
  end if;
  for e in
    select c.id as empresa_id,
           private.eva_chips_flag(c.id, 'eva.satisfaction_survey') as survey_on,
           private.eva_chips_flag(c.id, 'eva.referral_request') as referral_on
      from public.crm_empresas c
     where private.eva_chips_flag(c.id, 'eva.satisfaction_survey')
        or private.eva_chips_flag(c.id, 'eva.referral_request')
  loop
    if e.survey_on then
      return query
      select 'satisfaction_survey'::text, rc.attempt_id::text, e.empresa_id, l.id, cv.id, rc.ended_at,
             'Oi{{nome}}! Como foi sua consulta? De 0 a 10, que nota você dá para o atendimento? É só responder com o número. 🙏'::text,
             jsonb_build_object('nome', case when nullif(btrim(split_part(coalesce(l.contact_name, ''), ' ', 1)), '') is null
                                             then '' else ' ' || btrim(split_part(l.contact_name, ' ', 1)) end)
        from private.eva_clinic_consultation_terminal_receipts rc
        join public.crm_leads l on l.id = rc.client_id and l.empresa_id = e.empresa_id
        join public.conversations cv on cv.id = l.conversation_id
       where rc.empresa_id = e.empresa_id and rc.status = 'FINISHED'
         and rc.ended_at <= now() - interval '1 hour' and rc.ended_at >= now() - interval '2 days'
         and l.lifecycle_status <> 'archived'
         and cv.status = 'active' and not cv.agent_paused and cv.device_id is not null and cv.archived_at is null
         and not exists (select 1 from private.eva_postconsult_touches t
                          where t.kind = 'satisfaction_survey'
                            and (t.subject_ref = rc.attempt_id::text
                                 or (t.lead_id = l.id and t.created_at > now() - interval '30 days')))
       order by rc.ended_at
       limit v_limit;
    end if;
    if e.referral_on then
      return query
      select 'referral_request'::text, l.id::text, e.empresa_id, l.id, cv.id, rc.ended_at,
             'Oi{{nome}}! Que bom que sua consulta deu certo. Se você conhece alguém que também precisa de atendimento médico por vídeo, é só encaminhar este link: {{link}} 💙'::text,
             jsonb_build_object('nome', case when nullif(btrim(split_part(coalesce(l.contact_name, ''), ' ', 1)), '') is null
                                             then '' else ' ' || btrim(split_part(l.contact_name, ' ', 1)) end)
        from private.eva_clinic_consultation_terminal_receipts rc
        join public.crm_leads l on l.id = rc.client_id and l.empresa_id = e.empresa_id
        join public.conversations cv on cv.id = l.conversation_id
       where rc.empresa_id = e.empresa_id and rc.status = 'FINISHED'
         and rc.ended_at <= now() - interval '1 day' and rc.ended_at >= now() - interval '7 days'
         -- só a 1ª consulta do cliente
         and not exists (select 1 from private.eva_clinic_consultation_terminal_receipts x
                          where x.client_id = rc.client_id and x.status = 'FINISHED' and x.ended_at < rc.ended_at)
         and l.lifecycle_status <> 'archived'
         and cv.status = 'active' and not cv.agent_paused and cv.device_id is not null and cv.archived_at is null
         -- não pede indicação a quem deu nota baixa
         and not exists (select 1 from public.eva_satisfaction_responses s where s.lead_id = l.id and s.low)
         and not exists (select 1 from private.eva_postconsult_touches t
                          where t.kind = 'referral_request' and t.subject_ref = l.id::text)
       order by rc.ended_at
       limit v_limit;
    end if;
  end loop;
end;
$$;

-- Reserva o toque antes do envio (at-most-once). Devolve null se já reservado.
create function public.eva_postconsult_claim(
  p_kind text, p_subject text, p_empresa uuid, p_lead uuid, p_conversation uuid
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'postconsult_denied' using errcode = '42501';
  end if;
  insert into private.eva_postconsult_touches (empresa_id, kind, lead_id, conversation_id, subject_ref)
  values (p_empresa, p_kind, p_lead, p_conversation, p_subject)
  on conflict (kind, subject_ref) do nothing
  returning id into v_id;
  return v_id;
end;
$$;

create function public.eva_postconsult_finish(p_touch uuid, p_status text, p_reason text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'postconsult_denied' using errcode = '42501';
  end if;
  if p_status not in ('SENT', 'FAILED', 'SKIPPED') then
    raise exception 'postconsult_invalid_status' using errcode = '22023';
  end if;
  update private.eva_postconsult_touches
     set status = p_status, reason = left(p_reason, 200), finished_at = now()
   where id = p_touch and status = 'CLAIMED';
end;
$$;

revoke all on function public.eva_postconsult_candidates(integer) from public, anon, authenticated;
revoke all on function public.eva_postconsult_claim(text, text, uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_postconsult_finish(uuid, text, text) from public, anon, authenticated;
grant execute on function public.eva_postconsult_candidates(integer),
  public.eva_postconsult_claim(text, text, uuid, uuid, uuid),
  public.eva_postconsult_finish(uuid, text, text) to service_role;

-- ── Resultado da conversa por eventos ───────────────────────────────────────────────────────
-- Mesma chave de idempotência do sync em lote (source:contrato-ou-lead:resultado).
create function private.eva_conv_outcome_record(
  p_empresa uuid, p_lead uuid, p_contract uuid, p_outcome text, p_amount bigint,
  p_loss text, p_cancel text, p_source text, p_when timestamptz
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv uuid;
begin
  select c.id into v_conv
    from public.crm_lead_identities i
    join public.conversations c on c.empresa_id = i.empresa_id
     and regexp_replace(c.contact_number, '\D', '', 'g') = i.canonical_value
   where i.lead_id = p_lead and i.kind = 'phone'
   order by c.last_message_at desc nulls last, c.created_at desc
   limit 1;
  if v_conv is null then
    select l.conversation_id into v_conv from public.crm_leads l where l.id = p_lead;
  end if;
  if v_conv is null then
    return;
  end if;
  insert into public.conversation_outcomes (
    empresa_id, conversation_id, lead_id, contract_id, outcome, amount_cents,
    loss_reason, cancel_reason, source, source_ref, occurred_at, idempotency_key)
  values (p_empresa, v_conv, p_lead, p_contract, p_outcome, p_amount, p_loss, p_cancel, p_source,
    coalesce(p_contract, p_lead)::text, coalesce(p_when, now()),
    p_source || ':' || coalesce(p_contract, p_lead)::text || ':' || p_outcome)
  on conflict (idempotency_key) do nothing;
end;
$$;
revoke all on function private.eva_conv_outcome_record(uuid, uuid, uuid, text, bigint, text, text, text, timestamptz)
  from public, anon, authenticated;

create function private.eva_conv_outcome_on_lead_lost()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  begin
    if private.eva_chips_flag(new.empresa_id, 'eva.conversation_outcomes_events') then
      perform private.eva_conv_outcome_record(new.empresa_id, new.id, null, 'lost', null,
        new.loss_reason_code, null, 'crm_lead', now());
    end if;
  exception when others then
    raise warning 'eva_conv_outcome_lead_skipped: % (%)', sqlerrm, sqlstate;
  end;
  return null;
end;
$$;
revoke all on function private.eva_conv_outcome_on_lead_lost() from public, anon, authenticated;
create trigger eva_conv_outcome_on_lead_lost
  after update of lifecycle_status on public.crm_leads
  for each row
  when (new.lifecycle_status = 'lost' and old.lifecycle_status is distinct from 'lost')
  execute function private.eva_conv_outcome_on_lead_lost();

create function private.eva_conv_outcome_on_payment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_contract public.eva_finance_contracts;
  v_total bigint;
begin
  begin
    if not private.eva_chips_flag(new.empresa_id, 'eva.conversation_outcomes_events') then
      return null;
    end if;
    select k.* into v_contract
      from public.eva_finance_installments i
      join public.eva_finance_contracts k on k.id = i.contract_id
     where i.id = new.installment_id;
    if v_contract.id is null or v_contract.source_lead_id is null then
      return null;
    end if;
    select sum(p.amount_cents)::bigint into v_total
      from public.eva_finance_installments n
      join public.eva_finance_payments p on p.installment_id = n.id and p.status = 'confirmed'
     where n.contract_id = v_contract.id;
    perform private.eva_conv_outcome_record(v_contract.empresa_id, v_contract.source_lead_id,
      v_contract.id, 'won', v_total, null, null, 'payment', coalesce(new.paid_at, now()));
  exception when others then
    raise warning 'eva_conv_outcome_payment_skipped: % (%)', sqlerrm, sqlstate;
  end;
  return null;
end;
$$;
revoke all on function private.eva_conv_outcome_on_payment() from public, anon, authenticated;
create trigger eva_conv_outcome_on_payment_insert
  after insert on public.eva_finance_payments
  for each row when (new.status = 'confirmed')
  execute function private.eva_conv_outcome_on_payment();
create trigger eva_conv_outcome_on_payment_update
  after update of status on public.eva_finance_payments
  for each row when (new.status = 'confirmed' and old.status is distinct from 'confirmed')
  execute function private.eva_conv_outcome_on_payment();

create function private.eva_conv_outcome_on_contract_cancel()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  begin
    if new.source_lead_id is not null
       and private.eva_chips_flag(new.empresa_id, 'eva.conversation_outcomes_events') then
      perform private.eva_conv_outcome_record(new.empresa_id, new.source_lead_id, new.id, 'cancelled',
        new.gross_amount_cents, null, 'contract_cancelled', 'contract', now());
    end if;
  exception when others then
    raise warning 'eva_conv_outcome_contract_skipped: % (%)', sqlerrm, sqlstate;
  end;
  return null;
end;
$$;
revoke all on function private.eva_conv_outcome_on_contract_cancel() from public, anon, authenticated;
create trigger eva_conv_outcome_on_contract_cancel
  after update of status on public.eva_finance_contracts
  for each row when (new.status = 'cancelled' and old.status is distinct from 'cancelled')
  execute function private.eva_conv_outcome_on_contract_cancel();

commit;
