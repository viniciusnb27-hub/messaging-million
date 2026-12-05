-- Decisões do dono (26/10): meta por receita líquida e guarda de 5 anos.
--
-- 1. Meta: o cartão "Receita líquida do mês × meta" da Visão geral compara com a meta de
--    indicador `net_revenue`, gravada na mesma estrutura das metas (private.eva_sales_quotas,
--    owner_type 'company', owner_id = a empresa). Nenhuma tabela nova: metric_key já é texto
--    livre. As cotas de vendedor (comissão) e de unidade não mudam: tudo que lê cota de
--    vendedor filtra owner_type = 'seller'. Nova RPC eva_company_goal_set grava/zera a meta
--    (capacidade goals.manage, que o dono tem pelo '*'), com trilha em
--    private.eva_management_command_audit.
--
-- 2. Guarda de 5 anos de clientes e leads (segurança jurídica e venda de outros produtos aos
--    mesmos clientes). O que o banco listava para revisão com 12 meses passa a 5 anos:
--    a) refresh_retention_candidates_for_service lista candidatos só a partir de 5 anos
--       (antes 12 meses; transcrição de voz já era 5 anos). Os candidatos pendentes da política
--       antiga são reclassificados (nenhum dado é apagado). A lista de descadastro (blacklist)
--       deixa de ser candidata: o descadastro (opt-out) vale sempre, não expira.
--    b) Cadastro incompleto do portal: o desafio de cadastro continua apagando nome e telefone
--       quando expira (a segurança do código por WhatsApp não muda e nenhuma função do portal
--       é alterada). Um gatilho copia nome, telefone e a versão do consentimento para
--       private.eva_signup_lead_retained, retidos até 5 anos desde o início do cadastro, só
--       quando a flag eva.signup_lead_retention da empresa está ligada (NASCE DESLIGADA: o
--       texto de consentimento do cadastro precisa informar a guarda e a finalidade antes).
--    c) LGPD segue valendo: eva_signup_lead_retained_erase (pedido de exclusão/anonimização)
--       anonimiza por telefone; passados 5 anos a própria rotina de retenção anonimiza. O
--       opt-out continua barrando toda mensagem (eva_contact_whatsapp_blocked).
--    d) O lembrete de cadastro incompleto do follow-up (N1) passa a usar o dado retido
--       (private.eva_followup_signup_retained), dentro da mesma janela, teto e intervalo dos
--       demais toques, e só para quem tem conversa ativa e não concluiu o cadastro. Os
--       motores de follow-up continuam DESLIGADOS (settings.enabled e EVA_FOLLOWUP_ENGINE_ENABLED).
-- Nada é enviado ou apagado aqui. EVA_DATA_RETENTION_INTERVAL_MS do agendador é só a frequência
-- da rotina (24 h), não o prazo; o prazo mora neste SQL.
-- padrao-eva: nome-livre refresh_retention_candidates_for_service já existe em produção (rotina de retenção chamada pelo worker); só muda o prazo para 5 anos.
-- dono: Diretoria/TI (liga eva.signup_lead_retention na empresa depois que a frase de 5 anos entrar no cadastro; desligar = flag em false).
begin;

-- ── 1. Meta de receita líquida da empresa ───────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): grava em private.eva_sales_quotas e na trilha de comandos, sem acesso da API; confere goals.manage por eva_command_actor; revoke de anon e EXECUTE só para authenticated e service_role.
create or replace function public.eva_company_goal_set(
  p_empresa_id uuid,
  p_period_month date,
  p_target_cents bigint,
  p_reason text default 'Meta de receita líquida definida na tela Metas'
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid;
  v_before jsonb;
  v_after jsonb;
begin
  v_actor := private.eva_command_actor(p_empresa_id, 'goals.manage');
  if p_period_month is null or date_trunc('month', p_period_month)::date <> p_period_month then
    raise exception 'Mes invalido' using errcode = '22023';
  end if;
  if p_target_cents is null or p_target_cents < 0 or p_target_cents > 100000000000 then
    raise exception 'Meta invalida' using errcode = '22023';
  end if;
  if nullif(trim(coalesce(p_reason, '')), '') is null then
    raise exception 'Motivo obrigatorio' using errcode = '22023';
  end if;

  select to_jsonb(q) into v_before
    from private.eva_sales_quotas q
   where q.empresa_id = p_empresa_id and q.period_month = p_period_month
     and q.owner_type = 'company' and q.owner_id = p_empresa_id and q.metric_key = 'net_revenue';

  if p_target_cents = 0 then
    delete from private.eva_sales_quotas q
     where q.empresa_id = p_empresa_id and q.period_month = p_period_month
       and q.owner_type = 'company' and q.owner_id = p_empresa_id and q.metric_key = 'net_revenue';
    v_after := null;
  else
    insert into private.eva_sales_quotas(empresa_id, period_month, owner_type, owner_id, metric_key,
                                         target_cents, ramp_percent)
    values (p_empresa_id, p_period_month, 'company', p_empresa_id, 'net_revenue', p_target_cents, 100)
    on conflict (empresa_id, period_month, owner_type, owner_id, metric_key)
    do update set target_cents = excluded.target_cents, ramp_percent = 100
    returning to_jsonb(private.eva_sales_quotas.*) into v_after;
  end if;

  insert into private.eva_management_command_audit(empresa_id, command_name, actor_user_id, actor_role,
                                                    target_type, target_id, reason, before_value, after_value)
  values (p_empresa_id, 'eva_company_goal_set', v_actor, coalesce(auth.role(), ''), 'company_goal',
          p_empresa_id::text || ':' || p_period_month::text, trim(p_reason), v_before, v_after);
  return jsonb_build_object('metricKey', 'net_revenue', 'periodMonth', p_period_month,
                            'targetCents', p_target_cents);
end;
$$;
revoke all on function public.eva_company_goal_set(uuid, date, bigint, text) from public, anon;
grant execute on function public.eva_company_goal_set(uuid, date, bigint, text) to authenticated, service_role;

-- ── 2. Candidatos de retenção: 12 meses viram 5 anos ────────────────────────────────────
-- Reclassifica o que estava na fila pela política antiga. Não apaga nada. A blacklist (opt-out)
-- sai da fila: o descadastro não expira.
update private.retention_candidates c
   set status = 'skipped', processed_at = now(), claim_token = null, claimed_at = null,
       process_result = jsonb_build_object('reason', 'opt_out_preserved'), updated_at = now()
 where c.policy_key = 'default_12_month_owner_review'
   and c.source_table = 'blacklist'
   and c.status in ('pending_review', 'processing');

update private.retention_candidates c
   set policy_key = 'default_5_year_owner_review',
       eligible_at = c.source_recorded_at + interval '5 years',
       status = case when c.status = 'processing' then 'pending_review' else c.status end,
       claim_token = null, claimed_at = null, updated_at = now()
 where c.policy_key = 'default_12_month_owner_review'
   and c.source_table <> 'blacklist'
   and c.status in ('pending_review', 'processing', 'held')
   and not exists (select 1 from private.retention_candidates n
                    where n.policy_key = 'default_5_year_owner_review'
                      and n.source_table = c.source_table and n.source_id = c.source_id);

-- ── 3. Cadastro incompleto do portal retido por 5 anos ──────────────────────────────────
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.signup_lead_retention', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create table if not exists private.eva_signup_lead_retained (
  id uuid primary key default gen_random_uuid(),
  challenge_id uuid not null unique,
  empresa_id uuid references public.crm_empresas(id) on delete set null,
  full_name text,
  phone text,
  phone_key_hash text not null check (phone_key_hash ~ '^[0-9a-f]{64}$'),
  consent_version text not null,
  challenge_status text not null,
  started_at timestamptz not null,
  retained_at timestamptz not null default now(),
  retain_until timestamptz not null,
  erased_at timestamptz,
  erasure_reason text,
  check ((erased_at is null) = (phone is not null))
);
create index if not exists eva_signup_lead_retained_phone_idx
  on private.eva_signup_lead_retained (phone_key_hash, started_at desc);
create index if not exists eva_signup_lead_retained_followup_idx
  on private.eva_signup_lead_retained (empresa_id, started_at)
  where erased_at is null;
create index if not exists eva_signup_lead_retained_expiry_idx
  on private.eva_signup_lead_retained (retain_until)
  where erased_at is null;
alter table private.eva_signup_lead_retained enable row level security;
revoke all on private.eva_signup_lead_retained from public, anon, authenticated, service_role;

-- Gatilho: quando o desafio apaga o telefone sem ter concluído o cadastro, guarda uma cópia
-- (com a flag da empresa ligada e o consentimento registrado). O desafio continua sendo apagado.
-- SECURITY DEFINER (justificativa): lê e grava em tabelas private sem acesso da API; roda dentro das funções do portal; search_path vazio e EXECUTE revogado de todos os papéis.
create or replace function private.eva_signup_lead_retain()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.phone is null or new.phone is not null or new.status = 'COMPLETED' then
    return new;
  end if;
  if not private.eva_chips_flag(old.route_empresa_id, 'eva.signup_lead_retention') then
    return new;
  end if;
  if not exists (select 1 from private.eva_patient_self_registration_consents k
                  where k.challenge_id = old.id) then
    return new;
  end if;
  insert into private.eva_signup_lead_retained(challenge_id, empresa_id, full_name, phone,
         phone_key_hash, consent_version, challenge_status, started_at, retain_until)
  values (old.id, old.route_empresa_id, old.full_name, old.phone, old.phone_key_hash,
          old.consent_version, new.status, old.created_at, old.created_at + interval '5 years')
  on conflict (challenge_id) do nothing;
  return new;
end;
$$;
revoke all on function private.eva_signup_lead_retain() from public, anon, authenticated, service_role;

drop trigger if exists eva_signup_lead_retain_trg on private.eva_patient_self_registration_challenges;
create trigger eva_signup_lead_retain_trg
  before update of phone on private.eva_patient_self_registration_challenges
  for each row
  when (old.phone is not null and new.phone is null)
  execute function private.eva_signup_lead_retain();

-- Passados 5 anos, anonimiza (a linha fica, sem nome nem telefone).
-- SECURITY DEFINER (justificativa): grava em tabela private sem acesso da API; só a rotina de retenção (service_role) a chama.
create or replace function private.eva_signup_retention_anonymize_expired(p_limit integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare v_count integer;
begin
  with due as (
    select r.id from private.eva_signup_lead_retained r
     where r.erased_at is null and r.retain_until <= now()
     order by r.retain_until
     limit greatest(1, least(coalesce(p_limit, 500), 5000))
     for update skip locked
  )
  update private.eva_signup_lead_retained r
     set full_name = null, phone = null, erased_at = now(), erasure_reason = 'RETENTION_5Y_EXPIRED'
    from due where r.id = due.id;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke all on function private.eva_signup_retention_anonymize_expired(integer)
  from public, anon, authenticated, service_role;

-- Pedido de exclusão/anonimização (LGPD): anonimiza tudo que foi retido para o telefone.
-- SECURITY DEFINER (justificativa): grava em tabela private sem acesso da API; recusa quem não é service_role; EXECUTE só para service_role.
create or replace function public.eva_signup_lead_retained_erase(p_phone text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_digits text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_count integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'signup_retention_denied' using errcode = '42501';
  end if;
  if length(v_digits) < 10 then
    raise exception 'signup_retention_phone_invalid' using errcode = '22023';
  end if;
  update private.eva_signup_lead_retained r
     set full_name = null, phone = null, erased_at = now(), erasure_reason = 'DATA_SUBJECT_REQUEST'
   where r.erased_at is null and regexp_replace(r.phone, '\D', '', 'g') = v_digits;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke all on function public.eva_signup_lead_retained_erase(text) from public, anon, authenticated;
grant execute on function public.eva_signup_lead_retained_erase(text) to service_role;

-- Rotina de retenção: 5 anos para tudo (menos o descadastro, que não expira) e anonimização do
-- cadastro incompleto vencido.
-- SECURITY DEFINER (justificativa): lê e grava em schema private (candidatos e bloqueios legais); EXECUTE só para service_role (worker de retenção).
create or replace function public.refresh_retention_candidates_for_service(
  p_limit integer default 500,
  p_owner_user_id uuid default null
)
returns integer
language plpgsql
security definer
set search_path = public, private
as $$
declare
  upsert_count integer := 0;
begin
  if p_limit < 1 or p_limit > 1000 then
    raise exception 'retention refresh limit must be between 1 and 1000' using errcode = '22023';
  end if;

  -- Guarda de cadastro incompleto do portal: anonimiza o que passou dos 5 anos (ver seção 3).
  perform private.eva_signup_retention_anonymize_expired(500);

  with source_rows as (
    select *
    from (
      select
        'default_5_year_owner_review'::text as policy_key,
        agent.user_id as owner_user_id,
        'conversations'::text as source_table,
        conversation.id as source_id,
        coalesce(conversation.last_message_at, conversation.created_at) as source_recorded_at,
        coalesce(conversation.last_message_at, conversation.created_at) + interval '5 years' as eligible_at
      from public.conversations conversation
      join public.agents agent on agent.id = conversation.agent_id
      where conversation.status in ('closed', 'transferred')
        and coalesce(conversation.last_message_at, conversation.created_at) <= now() - interval '5 years'
        and (p_owner_user_id is null or agent.user_id = p_owner_user_id)

      union all

      select
        case
          when message.content like '[Áudio transcrito]%' then 'voice_transcript_5_year_owner_review'
          else 'default_5_year_owner_review'
        end as policy_key,
        agent.user_id as owner_user_id,
        'messages'::text as source_table,
        message.id as source_id,
        message.created_at as source_recorded_at,
        message.created_at + interval '5 years' as eligible_at
      from public.messages message
      join public.conversations conversation on conversation.id = message.conversation_id
      join public.agents agent on agent.id = conversation.agent_id
      where conversation.status in ('closed', 'transferred')
        and message.created_at <= now() - interval '5 years'
        and (p_owner_user_id is null or agent.user_id = p_owner_user_id)

      union all

      select
        'default_5_year_owner_review'::text as policy_key,
        campaign.user_id as owner_user_id,
        'blast_campaigns'::text as source_table,
        campaign.id as source_id,
        coalesce(campaign.completed_at, campaign.started_at, campaign.created_at) as source_recorded_at,
        coalesce(campaign.completed_at, campaign.started_at, campaign.created_at) + interval '5 years' as eligible_at
      from public.blast_campaigns campaign
      where campaign.status in ('completed', 'error', 'paused')
        and coalesce(campaign.completed_at, campaign.started_at, campaign.created_at) <= now() - interval '5 years'
        and (p_owner_user_id is null or campaign.user_id = p_owner_user_id)

      union all

      select
        'default_5_year_owner_review'::text as policy_key,
        campaign.user_id as owner_user_id,
        'blast_contacts'::text as source_table,
        contact.id as source_id,
        coalesce(contact.sent_at, contact.created_at) as source_recorded_at,
        coalesce(contact.sent_at, contact.created_at) + interval '5 years' as eligible_at
      from public.blast_contacts contact
      join public.blast_campaigns campaign on campaign.id = contact.campaign_id
      where campaign.status in ('completed', 'error', 'paused')
        and coalesce(contact.sent_at, contact.created_at) <= now() - interval '5 years'
        and (p_owner_user_id is null or campaign.user_id = p_owner_user_id)

      union all

      select
        'default_5_year_owner_review'::text as policy_key,
        appointment.user_id as owner_user_id,
        'appointments'::text as source_table,
        appointment.id as source_id,
        coalesce(appointment.end_time, appointment.start_time, appointment.created_at) as source_recorded_at,
        coalesce(appointment.end_time, appointment.start_time, appointment.created_at) + interval '5 years' as eligible_at
      from public.appointments appointment
      where appointment.status in ('completed', 'cancelled')
        and coalesce(appointment.end_time, appointment.start_time, appointment.created_at) <= now() - interval '5 years'
        and (p_owner_user_id is null or appointment.user_id = p_owner_user_id)

      union all

      select
        'default_5_year_owner_review'::text as policy_key,
        warmup.user_id as owner_user_id,
        'chip_warmups'::text as source_table,
        warmup.id as source_id,
        warmup.created_at as source_recorded_at,
        warmup.created_at + interval '5 years' as eligible_at
      from public.chip_warmups warmup
      where warmup.created_at <= now() - interval '5 years'
        and (p_owner_user_id is null or warmup.user_id = p_owner_user_id)
    ) eligible_rows
    order by eligible_at, source_table, source_id
    limit p_limit
  ),
  upserted as (
    insert into private.retention_candidates (
      policy_key, owner_user_id, source_table, source_id, source_recorded_at,
      eligible_at, status, active_legal_hold, first_seen_at, last_seen_at
    )
    select
      source_row.policy_key,
      source_row.owner_user_id,
      source_row.source_table,
      source_row.source_id,
      source_row.source_recorded_at,
      source_row.eligible_at,
      case
        when exists (
          select 1 from private.privacy_legal_holds hold_row
          where hold_row.user_id = source_row.owner_user_id and hold_row.released_at is null
        ) then 'held'
        else 'pending_review'
      end,
      exists (
        select 1 from private.privacy_legal_holds hold_row
        where hold_row.user_id = source_row.owner_user_id and hold_row.released_at is null
      ),
      now(), now()
    from source_rows source_row
    on conflict (policy_key, source_table, source_id) do update
    set owner_user_id = excluded.owner_user_id,
        source_recorded_at = excluded.source_recorded_at,
        eligible_at = excluded.eligible_at,
        active_legal_hold = excluded.active_legal_hold,
        last_seen_at = now(),
        status = case
          when excluded.active_legal_hold then 'held'
          when private.retention_candidates.status = 'held' and not excluded.active_legal_hold then 'pending_review'
          else private.retention_candidates.status
        end,
        claim_token = case
          when excluded.active_legal_hold then null
          when private.retention_candidates.status = 'held' and not excluded.active_legal_hold then null
          else private.retention_candidates.claim_token
        end,
        claimed_at = case
          when excluded.active_legal_hold then null
          when private.retention_candidates.status = 'held' and not excluded.active_legal_hold then null
          else private.retention_candidates.claimed_at
        end
    returning 1
  )
  select count(*)::integer into upsert_count from upserted;

  return upsert_count;
end;
$$;

revoke all on function public.refresh_retention_candidates_for_service(integer, uuid) from public, anon, authenticated;
grant execute on function public.refresh_retention_candidates_for_service(integer, uuid) to service_role;
-- ── 4. Lembrete de cadastro incompleto usa o dado retido ────────────────────────────────
-- Fonte nova (só leitura), no mesmo formato do lembrete de pagamento da N1. Só conversa ativa,
-- na janela, sem estourar teto nem intervalo; nunca para quem concluiu o cadastro depois.
-- SECURITY DEFINER (justificativa): lê tabelas private (retidos, settings, toques, desafios) e conversas de todas as empresas; execute só para service_role e a função recusa outro papel.
create or replace function private.eva_followup_signup_retained(p_limit integer default 50)
returns table (
  touch_kind text, step_no integer, subject_ref text, tenant_id uuid, conv_id uuid,
  anchor_ts timestamptz, body_template text, vars jsonb
)
language plpgsql stable security definer set search_path = '' as $$
declare
  s record;
  v_local timestamp;
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  for s in select * from private.eva_followup_settings st where st.enabled loop
    v_local := now() at time zone s.timezone;
    continue when not (extract(isodow from v_local)::integer = any (s.business_days))
      or v_local::time < s.business_start or v_local::time >= s.business_end;

    return query
    select 'signup_incomplete'::text, 1, r.challenge_id::text, s.empresa_id, c.id, r.started_at,
           tpl.body,
           jsonb_build_object(
             'nome', case when nullif(btrim(split_part(coalesce(r.full_name, ''), ' ', 1)), '') is null
                          then '' else ' ' || btrim(split_part(r.full_name, ' ', 1)) end,
             'link', '')
    from (
      select distinct on (regexp_replace(rr.phone, '\D', '', 'g')) rr.*
        from private.eva_signup_lead_retained rr
       where rr.empresa_id = s.empresa_id and rr.erased_at is null and rr.phone is not null
         and rr.retain_until > now()
       order by regexp_replace(rr.phone, '\D', '', 'g'), rr.started_at desc
    ) r
    cross join lateral (
      select c0.id from public.conversations c0
       where c0.empresa_id = s.empresa_id
         and regexp_replace(c0.contact_number, '\D', '', 'g') = regexp_replace(r.phone, '\D', '', 'g')
         and c0.status = 'active' and not c0.agent_paused
         and c0.device_id is not null and c0.archived_at is null
         and coalesce(c0.last_message_at, c0.created_at) > now() - interval '10 days'
       order by coalesce(c0.last_message_at, c0.created_at) desc
       limit 1
    ) c
    cross join lateral (select t.body from private.eva_followup_templates t
                         where t.touch_kind = 'signup_incomplete' and t.step_no = 1 and t.active
                           and (t.empresa_id = s.empresa_id or t.empresa_id is null)
                         order by t.empresa_id nulls last limit 1) tpl
    where r.started_at < now() - make_interval(mins => s.signup_delay_minutes)
      and r.started_at > now() - interval '3 days'
      and not exists (select 1 from private.eva_patient_self_registration_challenges k
                       where k.phone_key_hash = r.phone_key_hash and k.status = 'COMPLETED'
                         and k.created_at >= r.started_at)
      and not exists (select 1 from private.eva_followup_touches t
                       where t.conversation_id = c.id and t.status in ('CLAIMED','SENT')
                         and t.created_at > now() - make_interval(mins => s.min_gap_minutes))
      and (select count(*) from private.eva_followup_touches t
            where t.conversation_id = c.id and t.status in ('CLAIMED','SENT')
              and t.created_at > now() - interval '30 days') < s.max_touches
      and not exists (select 1 from private.eva_followup_touches t
                       where t.touch_kind = 'signup_incomplete' and t.subject_ref = r.challenge_id::text)
    order by r.started_at
    limit v_limit;
  end loop;
end $$;
revoke all on function private.eva_followup_signup_retained(integer) from public, anon, authenticated;
grant execute on function private.eva_followup_signup_retained(integer) to service_role;

-- A pública (mesma assinatura da N1) junta a bruta, o lembrete de pagamento e o de cadastro
-- retido, tira repetidos (o mesmo cadastro pode vir da bruta, com o telefone ainda no desafio,
-- e do retido) e descarta os bloqueados (descadastro, preferência "não quero", cliente cancelado).
-- SECURITY DEFINER (justificativa): chama as fontes em private e lê conversas de todas as empresas; execute só para service_role e a função recusa outro papel.
create or replace function public.eva_followup_candidates(p_limit integer default 50)
returns table (
  touch_kind text, step_no integer, subject_ref text, tenant_id uuid, conv_id uuid,
  anchor_ts timestamptz, body_template text, vars jsonb
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  return query
  select d.touch_kind, d.step_no, d.subject_ref, d.tenant_id, d.conv_id,
         d.anchor_ts, d.body_template, d.vars
  from (
    select distinct on (u.touch_kind, u.step_no, u.subject_ref)
           u.touch_kind, u.step_no, u.subject_ref, u.tenant_id, u.conv_id,
           u.anchor_ts, u.body_template, u.vars
    from (
      select raw.touch_kind, raw.step_no, raw.subject_ref, raw.tenant_id, raw.conv_id,
             raw.anchor_ts, raw.body_template, raw.vars
        from private.eva_followup_candidates_raw(least(v_limit * 3, 200)) as raw
      union all
      select rem.touch_kind, rem.step_no, rem.subject_ref, rem.tenant_id, rem.conv_id,
             rem.anchor_ts, rem.body_template, rem.vars
        from private.eva_followup_payment_reminders(least(v_limit * 3, 200)) as rem
      union all
      select sr.touch_kind, sr.step_no, sr.subject_ref, sr.tenant_id, sr.conv_id,
             sr.anchor_ts, sr.body_template, sr.vars
        from private.eva_followup_signup_retained(least(v_limit * 3, 200)) as sr
    ) u
    join public.conversations conversation_row on conversation_row.id = u.conv_id
    where not private.eva_contact_whatsapp_blocked(u.tenant_id, conversation_row.contact_number)
    order by u.touch_kind, u.step_no, u.subject_ref, u.anchor_ts
  ) d
  order by d.anchor_ts
  limit v_limit;
end $$;
revoke all on function public.eva_followup_candidates(integer) from public, anon, authenticated;
grant execute on function public.eva_followup_candidates(integer) to service_role;

commit;
