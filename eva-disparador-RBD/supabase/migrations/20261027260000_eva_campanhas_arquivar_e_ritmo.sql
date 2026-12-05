-- Telas (F5, 27/10): Campanhas remodeladas. Pedido 29 do dono.
--
-- O dono quer tirar da tela as campanhas que nunca rodaram (pausadas, rascunhos)
-- sem apagar nada: histórico de envio, opt-out e auditoria ficam intactos (LGPD).
--
-- O que muda:
--   1. blast_campaigns e email_campaigns ganham archived_at, archived_by e
--      archive_reason (nulos, sem default: ALTER barato, sem reescrever a tabela);
--   2. private.eva_campaign_archive_guard (gatilho): só a RPC muda as colunas de
--      arquivo, e campanha arquivada não volta a rodar;
--   3. public.eva_campaign_archive(campanha, tipo, motivo): Diretoria ou dono
--      arquiva campanha que não terminou (rascunho, pendente, agendada, pausada,
--      com erro) e grava CAMPAIGN_ARCHIVED no eva_event_ledger;
--   4. public.eva_campaign_set_pace(...): Diretoria ou dono muda o intervalo e a
--      janela de envio de campanha parada (pendente ou pausada), com ledger;
--   5. public.eva_campaign_audience_summary(campanha): quantos contatos da
--      campanha saem de fato (sem opt-out e sem supressão ativa), só leitura.
--
-- Não muda: regras de opt-out, supressão, limite diário por chip, janela padrão,
-- disparo (eva_campaign_launch continua sendo o único caminho para rodar),
-- contatos da campanha (nenhum contato é apagado nem tem status trocado).
-- Nenhum provedor é chamado, nenhuma flag é ligada.

begin;

alter table public.blast_campaigns
  add column if not exists archived_at timestamptz,
  add column if not exists archived_by uuid,
  add column if not exists archive_reason text;
alter table public.email_campaigns
  add column if not exists archived_at timestamptz,
  add column if not exists archived_by uuid,
  add column if not exists archive_reason text;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'blast_campaigns_archive_reason_check') then
    alter table public.blast_campaigns add constraint blast_campaigns_archive_reason_check
      check (archive_reason is null or char_length(btrim(archive_reason)) between 4 and 240) not valid;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'email_campaigns_archive_reason_check') then
    alter table public.email_campaigns add constraint email_campaigns_archive_reason_check
      check (archive_reason is null or char_length(btrim(archive_reason)) between 4 and 240) not valid;
  end if;
end $$;

insert into public.eva_reason_codes(code, domain, title, risk_class) values
  ('CAMPAIGN_ARCHIVE', 'INTEGRATIONS', 'Campanha arquivada pela Diretoria (sem apagar envios nem opt-out)', 'MEDIUM'),
  ('CAMPAIGN_PACE', 'INTEGRATIONS', 'Ritmo e janela de envio de campanha parada ajustados pela Diretoria', 'MEDIUM')
on conflict (code) do nothing;

comment on column public.blast_campaigns.archived_at is
  'Arquivada pela Diretoria (some da tela; contatos, envios e opt-out ficam). Só eva_campaign_archive escreve.';
comment on column public.email_campaigns.archived_at is
  'Arquivada pela Diretoria (some da tela; destinatários e envios ficam). Só eva_campaign_archive escreve.';

-- Quem decide: o dono, ou a Diretoria (papéis globais c_level e admin, perfil
-- ativo), membro ativo da empresa e com campaigns:manage nela (a mesma
-- capacidade que eva_guard_campaign_mutation exige para mexer na campanha).
-- SECURITY DEFINER (justificativa): lê user_roles, private.eva_c_level_owner e
-- crm_empresa_members, que o chamador não lê direto. Sem EXECUTE para papéis da API.
create or replace function private.eva_campaign_is_director(p_empresa_id uuid, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select coalesce(
    p_empresa_id is not null and p_user_id is not null
    and coalesce(private.eva_profile_is_active(p_user_id), false)
    and (
      coalesce(private.eva_is_c_level_owner(p_user_id), false)
      or (
        exists (select 1 from public.user_roles r where r.user_id = p_user_id and r.role::text = 'c_level')
        and exists (select 1 from public.user_roles r where r.user_id = p_user_id and r.role::text = 'admin')
      )
    )
    and exists (select 1 from public.crm_empresa_members m
                 where m.empresa_id = p_empresa_id and m.user_id = p_user_id and m.active)
    and private.eva_has_capability(p_empresa_id, 'campaigns:manage'::text, p_user_id),
    false);
$$;
revoke all on function private.eva_campaign_is_director(uuid, uuid) from public, anon, authenticated;

-- Gatilho: as colunas de arquivo só mudam pela RPC (que liga eva.campaign_archive
-- na transação) e campanha arquivada não volta a rodar por nenhum caminho.
create or replace function private.eva_campaign_archive_guard()
returns trigger
language plpgsql
set search_path = pg_catalog, public, private
as $$
begin
  if (new.archived_at is distinct from old.archived_at
      or new.archived_by is distinct from old.archived_by
      or new.archive_reason is distinct from old.archive_reason)
     and coalesce(current_setting('eva.campaign_archive', true), '') <> 'on' then
    raise exception 'campaign_archive_must_use_rpc' using errcode = '42501';
  end if;
  if old.archived_at is not null and new.archived_at is not null
     and new.status::text = 'running' and old.status::text <> 'running' then
    raise exception 'campaign_archived' using errcode = '55000';
  end if;
  return new;
end $$;
revoke all on function private.eva_campaign_archive_guard() from public, anon, authenticated;

-- O nome começa com "eva_a_" para rodar antes dos outros gatilhos BEFORE UPDATE
-- (ordem alfabética): o motivo "arquivada" aparece antes de qualquer outro.
drop trigger if exists eva_a_campaign_archive_guard on public.blast_campaigns;
create trigger eva_a_campaign_archive_guard
  before update on public.blast_campaigns
  for each row execute function private.eva_campaign_archive_guard();
drop trigger if exists eva_a_campaign_archive_guard on public.email_campaigns;
create trigger eva_a_campaign_archive_guard
  before update on public.email_campaigns
  for each row execute function private.eva_campaign_archive_guard();

-- Arquivar. SECURITY DEFINER (justificativa): grava em eva_event_ledger, que o
-- chamador só lê, e trava a linha da campanha; a autorização é feita aqui
-- dentro (Diretoria ou dono) e o gatilho eva_guard_campaign_mutation continua
-- exigindo campaigns:manage do usuário logado.
create or replace function public.eva_campaign_archive(p_campaign_id uuid, p_kind text, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_empresa uuid;
  v_status text;
  v_archived timestamptz;
  v_scheduled timestamptz;
  v_name text;
  v_pending integer := 0;
  v_processing integer := 0;
  v_sent integer := 0;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if p_kind is null or p_kind not in ('whatsapp', 'email')
     or char_length(v_reason) not between 4 and 240 then
    raise exception 'campaign_archive_invalid_request' using errcode = '22023';
  end if;

  if p_kind = 'whatsapp' then
    select empresa_id, status::text, archived_at, scheduled_at, name
      into v_empresa, v_status, v_archived, v_scheduled, v_name
      from public.blast_campaigns where id = p_campaign_id for update;
  else
    select empresa_id, status, archived_at, scheduled_at, name
      into v_empresa, v_status, v_archived, v_scheduled, v_name
      from public.email_campaigns where id = p_campaign_id for update;
  end if;
  if v_empresa is null then
    raise exception 'campaign_archive_not_found' using errcode = 'P0002';
  end if;
  if not private.eva_campaign_is_director(v_empresa, v_actor) then
    raise exception 'campaign_archive_director_required' using errcode = '42501';
  end if;
  if v_archived is not null then
    return jsonb_build_object('campaignId', p_campaign_id, 'kind', p_kind, 'archivedAt', v_archived,
      'replayed', true);
  end if;

  if p_kind = 'whatsapp' then
    if v_status not in ('pending', 'paused', 'error') then
      raise exception 'campaign_archive_status_not_allowed' using errcode = '55000',
        detail = format('status=%s', v_status);
    end if;
    select count(*) filter (where status::text = 'pending')::integer,
           count(*) filter (where status::text = 'processing')::integer,
           count(*) filter (where status::text in ('sent', 'replied', 'delivery_unknown'))::integer
      into v_pending, v_processing, v_sent
      from public.blast_contacts where campaign_id = p_campaign_id;
    if v_processing > 0 then
      raise exception 'campaign_archive_sending_in_progress' using errcode = '55000';
    end if;
  else
    if v_status not in ('draft', 'scheduled', 'paused') then
      raise exception 'campaign_archive_status_not_allowed' using errcode = '55000',
        detail = format('status=%s', v_status);
    end if;
  end if;

  perform set_config('eva.campaign_archive', 'on', true);
  -- O agendamento sai junto: uma campanha arquivada não pode ser apanhada pelo
  -- agendador. O horário anterior fica no ledger.
  if p_kind = 'whatsapp' then
    update public.blast_campaigns
       set archived_at = now(), archived_by = v_actor, archive_reason = v_reason, scheduled_at = null
     where id = p_campaign_id;
  else
    update public.email_campaigns
       set archived_at = now(), archived_by = v_actor, archive_reason = v_reason, scheduled_at = null
     where id = p_campaign_id;
  end if;
  perform set_config('eva.campaign_archive', '', true);

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (v_empresa, case p_kind when 'whatsapp' then 'blast_campaign' else 'email_campaign' end,
    p_campaign_id, 'CAMPAIGN_ARCHIVED', 'CAMPAIGN_ARCHIVE',
    jsonb_build_object('kind', p_kind, 'previousStatus', v_status,
      'previousScheduledAt', v_scheduled, 'reason', v_reason,
      'pendingContacts', v_pending, 'sentContacts', v_sent,
      'contactsDeleted', false, 'providerNetworkAttempted', false),
    v_actor);

  return jsonb_build_object('campaignId', p_campaign_id, 'kind', p_kind, 'archivedAt', now(),
    'previousStatus', v_status, 'replayed', false);
end $$;
revoke all on function public.eva_campaign_archive(uuid, text, text) from public, anon;
grant execute on function public.eva_campaign_archive(uuid, text, text) to authenticated;

-- Ritmo e janela de uma campanha parada. O disparo escalona os contatos na hora
-- de rodar (eva_campaign_launch), então mudar o ritmo só vale com a campanha
-- pendente ou pausada; para retomar, o dono passa de novo pelo disparo.
-- SECURITY DEFINER (justificativa): grava em eva_event_ledger e trava a linha;
-- autorização Diretoria ou dono feita aqui dentro.
create or replace function public.eva_campaign_set_pace(
  p_campaign_id uuid,
  p_interval_seconds integer,
  p_window_start time,
  p_window_end time,
  p_weekdays smallint[],
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_campaign public.blast_campaigns;
  v_reason text := btrim(coalesce(p_reason, ''));
  v_weekdays smallint[];
begin
  if p_interval_seconds is null or p_interval_seconds not between 15 and 3600
     or p_window_start is null or p_window_end is null or p_window_end <= p_window_start
     or char_length(v_reason) not between 4 and 240 then
    raise exception 'campaign_pace_invalid_request' using errcode = '22023';
  end if;
  select coalesce(array_agg(distinct d order by d), '{}') into v_weekdays
    from unnest(coalesce(p_weekdays, '{}'::smallint[])) d;
  if cardinality(v_weekdays) = 0 or exists (select 1 from unnest(v_weekdays) d where d not between 1 and 7) then
    raise exception 'campaign_pace_invalid_request' using errcode = '22023';
  end if;

  select * into v_campaign from public.blast_campaigns where id = p_campaign_id for update;
  if v_campaign.id is null then
    raise exception 'campaign_pace_not_found' using errcode = 'P0002';
  end if;
  if not private.eva_campaign_is_director(v_campaign.empresa_id, v_actor) then
    raise exception 'campaign_pace_director_required' using errcode = '42501';
  end if;
  if v_campaign.archived_at is not null then
    raise exception 'campaign_archived' using errcode = '55000';
  end if;
  if v_campaign.status::text not in ('pending', 'paused') then
    raise exception 'campaign_pace_requires_stopped' using errcode = '55000';
  end if;

  update public.blast_campaigns
     set interval_seconds = p_interval_seconds,
         send_window_start = p_window_start,
         send_window_end = p_window_end,
         send_weekdays = v_weekdays,
         send_timezone = coalesce(nullif(send_timezone, ''), 'America/Sao_Paulo')
   where id = p_campaign_id;

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (v_campaign.empresa_id, 'blast_campaign', p_campaign_id, 'CAMPAIGN_PACE_CHANGED',
    'CAMPAIGN_PACE', jsonb_build_object(
      'previous', jsonb_build_object('intervalSeconds', v_campaign.interval_seconds,
        'windowStart', v_campaign.send_window_start, 'windowEnd', v_campaign.send_window_end,
        'weekdays', v_campaign.send_weekdays),
      'next', jsonb_build_object('intervalSeconds', p_interval_seconds,
        'windowStart', p_window_start, 'windowEnd', p_window_end, 'weekdays', v_weekdays),
      'reason', v_reason, 'providerNetworkAttempted', false),
    v_actor);

  return jsonb_build_object('campaignId', p_campaign_id, 'intervalSeconds', p_interval_seconds,
    'windowStart', to_char(p_window_start, 'HH24:MI'), 'windowEnd', to_char(p_window_end, 'HH24:MI'),
    'weekdays', to_jsonb(v_weekdays));
end $$;
revoke all on function public.eva_campaign_set_pace(uuid, integer, time, time, smallint[], text) from public, anon;
grant execute on function public.eva_campaign_set_pace(uuid, integer, time, time, smallint[], text) to authenticated;

-- Público real da campanha: dos contatos pendentes, quantos ficam de fora por
-- opt-out ou supressão ativa (a mesma regra do claim_blast_contacts, mais o
-- hash do destino e a preferência opted_out do lead). Só leitura.
-- SECURITY DEFINER (justificativa): lê crm_contact_suppressions e
-- crm_contact_preferences sem expor linha nenhuma; devolve só contagens. O
-- acesso é o mesmo do painel de disparo (private.eva_campaign_launch_reader).
create or replace function public.eva_campaign_audience_summary(p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_empresa uuid;
  v_counts record;
begin
  v_empresa := private.eva_campaign_launch_reader(p_campaign_id);
  with contacts as (
    select contact.id, contact.status::text as status,
      (contact.status::text = 'pending' and (
        exists (
          select 1 from public.crm_contact_suppressions s
           where s.empresa_id = v_empresa and s.active and s.channel in ('all', 'whatsapp')
             and (
               (contact.lead_id is not null and s.lead_id = contact.lead_id)
               or s.destination_hash = private.eva_whatsapp_destination_hash(contact.phone)
               or exists (select 1 from public.crm_lead_identities i
                           where i.empresa_id = v_empresa and i.lead_id = s.lead_id and i.kind = 'phone'
                             and i.canonical_value = regexp_replace(contact.phone, '\D', '', 'g'))
             ))
        or (contact.lead_id is not null and exists (
          select 1 from public.crm_contact_preferences p
           where p.empresa_id = v_empresa and p.lead_id = contact.lead_id
             and p.channel = 'whatsapp' and p.preference = 'opted_out'))
      )) as blocked
    from public.blast_contacts contact
    where contact.campaign_id = p_campaign_id
  )
  select count(*)::integer as total,
         count(*) filter (where status = 'pending')::integer as pending,
         count(*) filter (where status = 'pending' and blocked)::integer as blocked,
         count(*) filter (where status in ('sent', 'replied'))::integer as sent,
         count(*) filter (where status = 'replied')::integer as replied
    into v_counts from contacts;
  return jsonb_build_object('campaignId', p_campaign_id, 'total', v_counts.total,
    'pending', v_counts.pending, 'blocked', v_counts.blocked,
    'ready', greatest(v_counts.pending - v_counts.blocked, 0),
    'sent', v_counts.sent, 'replied', v_counts.replied, 'generatedAt', now());
end $$;
revoke all on function public.eva_campaign_audience_summary(uuid) from public, anon;
grant execute on function public.eva_campaign_audience_summary(uuid) to authenticated;

create index if not exists blast_campaigns_empresa_active_list_idx
  on public.blast_campaigns (empresa_id, created_at desc) where archived_at is null;

commit;
