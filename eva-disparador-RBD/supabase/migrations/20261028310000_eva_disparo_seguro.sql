-- eva_disparo_seguro_20261028 (S5): disparo frio em volume sem queimar o chip nem a empresa.
--
-- Disparo frio para MEI em volume aumenta o risco de banimento do número e de reclamação. Esta
-- migration fecha, no banco, o que o blast-processor não pode decidir sozinho. Nenhuma regra de
-- negócio muda: preço, funil, opt-out e limite diário por chip ficam como estão.
--
--   1. Flag eva.disparo_seguro (DESLIGADA): liga a PAUSA AUTOMÁTICA do chip e a exigência da base
--      legal. Desligada, o banco só avalia e registra (modo sombra); nada é pausado.
--   2. Janela 8h às 20h: com a flag ligada, a campanha não grava janela fora de 8h-20h
--      (campaign_window_8_20). O processador impõe a janela dura SEMPRE, sem depender da flag.
--   3. eva_blast_contact_client_gate: quem já é cliente (pagante, dependente, cortesia, degustação,
--      inadimplente, suspenso) ou cancelado não recebe disparo frio. Oportunidade (degustação ou
--      cortesia que acabou sem pagamento) e quem nunca foi cliente continuam abordáveis.
--   4. LGPD: base legal e origem do contato. blast_campaigns ganha lgpd_legal_basis (padrão
--      legitimate_interest_b2b para as novas, nula nas antigas até a Diretoria declarar) e a nota de
--      origem; public.blast_lgpd_register guarda, por contato enviado, a base, a origem, o tipo de
--      pessoa e o hash do destino (nunca o telefone). eva_campaign_set_lgpd é o único caminho da
--      Diretoria para declarar.
--   5. Reputação do chip: private.eva_chip_reputation_decide decide pelas contagens (taxa de
--      resposta, descadastro, denúncia, falha de envio); eva_chip_reputation_check avalia um chip,
--      registra e (flag ligada) o tira do DISPARO por algumas horas; eva_chip_reputation_release_expired
--      devolve o chip e retoma as campanhas paradas por falta de chip. O chip pausado continua
--      respondendo e enviando OTP: só o disparo (kind 'blast') é negado, em eva_chip_pool_allows.
--
-- Não toca provedor, WhatsApp, fila, financeiro nem segredo. Nenhuma linha existente muda.

begin;

-- ── 1. Flag (desligada) ──────────────────────────────────────────────────────────────────
-- dono: Diretoria (Ederson); liga por empresa, depois de ver o modo sombra no private.eva_chip_reputation_events.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.disparo_seguro',
  false,
  jsonb_build_object(
    'description', 'Pausa automática do chip por reputação e base legal obrigatória no disparo frio.',
    'release', 'eva_disparo_seguro_20261028',
    'windowHours', 24,
    'baselineDays', 7,
    'replyLagMinutes', 120,
    'minSent', 40,
    'minReplyPct', 2,
    'baselineMinSent', 100,
    'baselineMinReplyPct', 3,
    'dropRatio', 0.4,
    'maxOptoutPct', 5,
    'maxComplaints', 3,
    'maxFailPct', 25,
    'minAttempts', 20,
    'pauseHours', 24,
    'complaintPauseHours', 72,
    'openingMaxChars', 320,
    'checkEverySends', 10,
    'note', 'Desligado. Com a flag desligada o banco só avalia e registra (modo sombra).'
  )
)
on conflict (flag_key) do nothing;

-- SECURITY DEFINER (justificativa): lê private.eva_feature_flag_defaults/overrides, que as roles de API não acessam;
-- EXECUTE só para service_role. Devolve só a configuração da flag.
create or replace function private.eva_disparo_seguro_config(p_empresa_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select d.config from private.eva_feature_flag_defaults d
                    where d.flag_key = 'eva.disparo_seguro'), '{}'::jsonb)
         || coalesce((select o.config from private.eva_feature_flag_overrides o
                       where o.empresa_id = p_empresa_id and o.flag_key = 'eva.disparo_seguro'), '{}'::jsonb);
$$;
revoke all on function private.eva_disparo_seguro_config(uuid) from public, anon, authenticated;
grant execute on function private.eva_disparo_seguro_config(uuid) to service_role;

-- ── 2. Janela 8h às 20h na gravação da campanha (com a flag ligada) ──────────────────────
-- SECURITY DEFINER (justificativa): o gatilho roda com o usuário que grava a campanha e precisa
-- ler a flag em private.*; search_path vazio, sem EXECUTE para nenhuma role de API.
create or replace function private.eva_campaign_window_8_20()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (tg_op = 'INSERT'
      or new.send_window_start is distinct from old.send_window_start
      or new.send_window_end is distinct from old.send_window_end)
     and (new.send_window_start < time '08:00' or new.send_window_end > time '20:00')
     and new.empresa_id is not null
     and private.eva_chips_flag(new.empresa_id, 'eva.disparo_seguro') then
    raise exception 'campaign_window_8_20' using errcode = '22023';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_campaign_window_8_20() from public, anon, authenticated;

drop trigger if exists eva_b_campaign_window_8_20 on public.blast_campaigns;
create trigger eva_b_campaign_window_8_20
  before insert or update of send_window_start, send_window_end on public.blast_campaigns
  for each row execute function private.eva_campaign_window_8_20();

-- ── 3. Quem já é cliente não recebe disparo frio ─────────────────────────────────────────
-- Devolve null (pode abordar), 'cliente' (ativo ou em cobrança), 'cancelado' ou 'indisponivel'
-- (não deu para ler: fecha para o lado seguro e o contato volta para a fila).
-- SECURITY DEFINER (justificativa): lê o status do cliente (financeiro/clínica) em private.*, que o
-- service_role não alcança direto; só service_role chama e devolve apenas um rótulo.
create or replace function public.eva_blast_contact_client_gate(p_empresa_id uuid, p_phone text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_status text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'blast_client_gate_denied' using errcode = '42501';
  end if;
  if p_empresa_id is null or coalesce(btrim(p_phone), '') = '' then
    return 'indisponivel';
  end if;
  begin
    v_status := coalesce(private.eva_ad_lead_client_status(p_empresa_id, p_phone), '');
  exception when others then
    return 'indisponivel';
  end;
  if v_status = 'CANCELADO' then
    return 'cancelado';
  end if;
  if v_status in ('PAGANTE', 'DEPENDENTE', 'CORTESIA', 'DEGUSTACAO', 'INADIMPLENTE', 'SUSPENSO') then
    return 'cliente';
  end if;
  return null;
end;
$$;
revoke all on function public.eva_blast_contact_client_gate(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_blast_contact_client_gate(uuid, text) to service_role;

-- ── 4. LGPD: base legal e origem do contato ──────────────────────────────────────────────
alter table public.blast_campaigns
  add column if not exists lgpd_legal_basis text,
  add column if not exists lgpd_contact_origin_note text,
  add column if not exists lgpd_declared_at timestamptz,
  add column if not exists lgpd_declared_by uuid;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'blast_campaigns_lgpd_legal_basis_check') then
    alter table public.blast_campaigns add constraint blast_campaigns_lgpd_legal_basis_check
      check (lgpd_legal_basis is null or lgpd_legal_basis in
        ('legitimate_interest_b2b', 'legitimate_interest', 'consent', 'contract_execution'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'blast_campaigns_lgpd_origin_note_check') then
    alter table public.blast_campaigns add constraint blast_campaigns_lgpd_origin_note_check
      check (lgpd_contact_origin_note is null or char_length(btrim(lgpd_contact_origin_note)) between 4 and 240);
  end if;
end $$;

-- Campanhas novas nascem com a base que a Diretoria definiu para MEI (legítimo interesse B2B).
-- As antigas ficam nulas: aparecem como "undeclared" no registro até a Diretoria declarar.
alter table public.blast_campaigns alter column lgpd_legal_basis set default 'legitimate_interest_b2b';

comment on column public.blast_campaigns.lgpd_legal_basis is
  'Base legal LGPD do disparo (legitimate_interest_b2b para MEI). Nula = ainda não declarada. Só eva_campaign_set_lgpd muda depois da criação.';

create table if not exists public.blast_lgpd_register (
  contact_id uuid primary key,
  campaign_id uuid not null references public.blast_campaigns(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  legal_basis text not null check (legal_basis in
    ('legitimate_interest_b2b', 'legitimate_interest', 'consent', 'contract_execution', 'undeclared')),
  contact_origin text not null check (char_length(btrim(contact_origin)) between 2 and 120),
  origin_note text,
  person_type text check (person_type is null or person_type in ('pf', 'pj')),
  device_id uuid references public.devices(id) on delete set null,
  opt_out_offered boolean not null default true,
  recorded_at timestamptz not null default now()
);
create index if not exists blast_lgpd_register_campaign_idx
  on public.blast_lgpd_register (campaign_id, recorded_at desc);
create index if not exists blast_lgpd_register_hash_idx
  on public.blast_lgpd_register (empresa_id, destination_hash);
alter table public.blast_lgpd_register enable row level security;
revoke all on table public.blast_lgpd_register from public, anon, authenticated;
grant select, insert on table public.blast_lgpd_register to service_role;
drop policy if exists blast_lgpd_register_service on public.blast_lgpd_register;
create policy blast_lgpd_register_service on public.blast_lgpd_register
  for all to service_role using (true) with check (true);
-- Mesma trava independente do paciente que toda tabela pública com RLS tem (20261004045830): uma
-- sessão de paciente matriculado não lê o registro de disparo.
drop policy if exists eva_patient_auth_lock on public.blast_lgpd_register;
create policy eva_patient_auth_lock on public.blast_lgpd_register
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
comment on table public.blast_lgpd_register is
  'Registro LGPD por contato enviado: base legal, origem, tipo de pessoa e hash do destino (nunca o telefone). Só o servidor grava.';

-- SECURITY DEFINER (justificativa): junta contato e campanha de qualquer empresa para gravar o registro
-- no schema public com RLS fechada; só service_role chama e nada é devolvido além de um resumo.
create or replace function public.eva_blast_lgpd_record(
  p_campaign_id uuid, p_contact_id uuid, p_device_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_hash text;
  v_basis text;
  v_origin text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'blast_lgpd_record_denied' using errcode = '42501';
  end if;
  select campaign.empresa_id, campaign.lgpd_legal_basis, campaign.lgpd_contact_origin_note,
         campaign.source_type, contact.phone, contact.source_system, contact.source_person_type
    into v_row
    from public.blast_contacts contact
    join public.blast_campaigns campaign on campaign.id = contact.campaign_id
   where contact.id = p_contact_id and contact.campaign_id = p_campaign_id;
  if not found or v_row.empresa_id is null then
    return jsonb_build_object('recorded', false, 'reason', 'contact_not_found');
  end if;
  begin
    v_hash := private.eva_whatsapp_destination_hash(v_row.phone);
  exception when others then
    v_hash := null;
  end;
  if v_hash is null or v_hash !~ '^[0-9a-f]{64}$' then
    v_hash := encode(extensions.digest(coalesce(v_row.phone, ''), 'sha256'), 'hex');
  end if;
  v_basis := coalesce(v_row.lgpd_legal_basis, 'undeclared');
  v_origin := coalesce(nullif(btrim(v_row.source_system), ''), nullif(btrim(v_row.source_type), ''), 'desconhecida');
  insert into public.blast_lgpd_register
    (contact_id, campaign_id, empresa_id, destination_hash, legal_basis, contact_origin,
     origin_note, person_type, device_id)
  values
    (p_contact_id, p_campaign_id, v_row.empresa_id, v_hash, v_basis, left(v_origin, 120),
     v_row.lgpd_contact_origin_note, v_row.source_person_type, p_device_id)
  on conflict (contact_id) do nothing;
  return jsonb_build_object('recorded', true, 'basis', v_basis, 'origin', left(v_origin, 120));
end;
$$;
revoke all on function public.eva_blast_lgpd_record(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function public.eva_blast_lgpd_record(uuid, uuid, uuid) to service_role;

insert into public.eva_reason_codes(code, domain, title, risk_class) values
  ('CAMPAIGN_LGPD', 'INTEGRATIONS', 'Base legal e origem do contato declaradas pela Diretoria', 'MEDIUM'),
  ('CHIP_REPUTATION_PAUSE', 'INTEGRATIONS', 'Chip fora do disparo por queda de resposta ou aumento de descadastro e denúncia', 'MEDIUM')
on conflict (code) do nothing;

-- SECURITY DEFINER (justificativa): grava em blast_campaigns e eva_event_ledger; a autorização é feita aqui
-- dentro (Diretoria ou dono, a mesma de eva_campaign_set_pace) e o gatilho eva_guard_campaign_mutation
-- continua exigindo campaigns:manage do usuário logado. Sem EXECUTE para anon.
create or replace function public.eva_campaign_set_lgpd(
  p_campaign_id uuid, p_basis text, p_origin_note text, p_reason text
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
  v_note text := nullif(btrim(coalesce(p_origin_note, '')), '');
begin
  if p_basis is null
     or p_basis not in ('legitimate_interest_b2b', 'legitimate_interest', 'consent', 'contract_execution')
     or char_length(v_reason) not between 4 and 240
     or (v_note is not null and char_length(v_note) not between 4 and 240) then
    raise exception 'campaign_lgpd_invalid_request' using errcode = '22023';
  end if;
  select * into v_campaign from public.blast_campaigns where id = p_campaign_id for update;
  if v_campaign.id is null then
    raise exception 'campaign_lgpd_not_found' using errcode = 'P0002';
  end if;
  if not private.eva_campaign_is_director(v_campaign.empresa_id, v_actor) then
    raise exception 'campaign_lgpd_director_required' using errcode = '42501';
  end if;

  update public.blast_campaigns
     set lgpd_legal_basis = p_basis,
         lgpd_contact_origin_note = v_note,
         lgpd_declared_at = now(),
         lgpd_declared_by = v_actor
   where id = p_campaign_id;

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (v_campaign.empresa_id, 'blast_campaign', p_campaign_id, 'CAMPAIGN_LGPD_DECLARED',
    'CAMPAIGN_LGPD', jsonb_build_object(
      'previousBasis', v_campaign.lgpd_legal_basis, 'basis', p_basis,
      'originNote', v_note, 'reason', v_reason, 'providerNetworkAttempted', false),
    v_actor);

  return jsonb_build_object('campaignId', p_campaign_id, 'basis', p_basis, 'originNote', v_note);
end;
$$;
revoke all on function public.eva_campaign_set_lgpd(uuid, text, text, text) from public, anon;
grant execute on function public.eva_campaign_set_lgpd(uuid, text, text, text) to authenticated;

-- ── 5. Política de segurança lida pelo processador, uma vez por campanha ─────────────────
-- SECURITY DEFINER (justificativa): lê a flag e a campanha de qualquer empresa; só service_role chama.
create or replace function public.eva_blast_safety_policy(p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_empresa uuid;
  v_basis text;
  v_config jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'blast_safety_policy_denied' using errcode = '42501';
  end if;
  select campaign.empresa_id, campaign.lgpd_legal_basis into v_empresa, v_basis
    from public.blast_campaigns campaign where campaign.id = p_campaign_id;
  if v_empresa is null then
    return jsonb_build_object('enforce', false, 'lgpdBasis', null, 'openingMaxChars', 320,
      'checkEverySends', 10);
  end if;
  v_config := private.eva_disparo_seguro_config(v_empresa);
  return jsonb_build_object(
    'enforce', private.eva_chips_flag(v_empresa, 'eva.disparo_seguro'),
    'lgpdBasis', v_basis,
    'openingMaxChars', greatest(80, least(1000, coalesce((v_config->>'openingMaxChars')::integer, 320))),
    'checkEverySends', greatest(1, least(100, coalesce((v_config->>'checkEverySends')::integer, 10))));
end;
$$;
revoke all on function public.eva_blast_safety_policy(uuid) from public, anon, authenticated;
grant execute on function public.eva_blast_safety_policy(uuid) to service_role;

-- ── 6. Reputação do chip ─────────────────────────────────────────────────────────────────
create table if not exists private.eva_chip_reputation_state (
  device_id uuid primary key references public.devices(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  paused_until timestamptz,
  paused_at timestamptz,
  pause_reason text,
  resumed_at timestamptz,
  last_evaluated_at timestamptz,
  last_decision text,
  last_stats jsonb
);
alter table private.eva_chip_reputation_state enable row level security;
revoke all on table private.eva_chip_reputation_state from public, anon, authenticated, service_role;
drop policy if exists eva_chip_reputation_state_no_direct_access on private.eva_chip_reputation_state;
create policy eva_chip_reputation_state_no_direct_access
  on private.eva_chip_reputation_state for all to authenticated, anon
  using (false) with check (false);

create table if not exists private.eva_chip_reputation_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  device_id uuid references public.devices(id) on delete set null,
  decision text not null check (decision in ('pause', 'pause_shadow', 'resume')),
  reason text not null,
  enforced boolean not null,
  stats jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists eva_chip_reputation_events_device_idx
  on private.eva_chip_reputation_events (device_id, created_at desc);
alter table private.eva_chip_reputation_events enable row level security;
revoke all on table private.eva_chip_reputation_events from public, anon, authenticated, service_role;
drop policy if exists eva_chip_reputation_events_no_direct_access on private.eva_chip_reputation_events;
create policy eva_chip_reputation_events_no_direct_access
  on private.eva_chip_reputation_events for all to authenticated, anon
  using (false) with check (false);

-- Consultas por chip: envios do chip e descadastros por chip.
create index if not exists blast_contacts_sent_device_idx
  on public.blast_contacts (sent_device_id, sent_at desc)
  where sent_device_id is not null and status in ('sent', 'replied');
create index if not exists blast_delivery_attempts_device_created_idx
  on public.blast_delivery_attempts (device_id, created_at desc)
  where device_id is not null;
create index if not exists crm_contact_optout_audit_device_idx
  on public.crm_contact_optout_audit (device_id, created_at desc)
  where device_id is not null;

-- Decisão pura (testável sem fixtures). Prioridade: denúncia, descadastro, falha de envio, resposta.
create or replace function private.eva_chip_reputation_decide(p_stats jsonb, p_config jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_sent integer := coalesce((p_stats->>'sent')::integer, 0);
  v_mature integer := coalesce((p_stats->>'sentMature')::integer, 0);
  v_replies integer := coalesce((p_stats->>'replies')::integer, 0);
  v_base_sent integer := coalesce((p_stats->>'baselineSent')::integer, 0);
  v_base_replies integer := coalesce((p_stats->>'baselineReplies')::integer, 0);
  v_optouts integer := coalesce((p_stats->>'optouts')::integer, 0);
  v_complaints integer := coalesce((p_stats->>'complaints')::integer, 0);
  v_attempts integer := coalesce((p_stats->>'attempts')::integer, 0);
  v_failed integer := coalesce((p_stats->>'failed')::integer, 0);
  v_min_sent integer := greatest(1, coalesce((p_config->>'minSent')::integer, 40));
  v_min_reply numeric := coalesce((p_config->>'minReplyPct')::numeric, 2);
  v_base_min_sent integer := greatest(1, coalesce((p_config->>'baselineMinSent')::integer, 100));
  v_base_min_reply numeric := coalesce((p_config->>'baselineMinReplyPct')::numeric, 3);
  v_drop numeric := coalesce((p_config->>'dropRatio')::numeric, 0.4);
  v_max_optout numeric := coalesce((p_config->>'maxOptoutPct')::numeric, 5);
  v_max_complaints integer := greatest(1, coalesce((p_config->>'maxComplaints')::integer, 3));
  v_max_fail numeric := coalesce((p_config->>'maxFailPct')::numeric, 25);
  v_min_attempts integer := greatest(1, coalesce((p_config->>'minAttempts')::integer, 20));
  v_hours integer := greatest(1, least(168, coalesce((p_config->>'pauseHours')::integer, 24)));
  v_complaint_hours integer := greatest(1, least(336, coalesce((p_config->>'complaintPauseHours')::integer, 72)));
  v_reply_pct numeric;
  v_base_pct numeric;
begin
  if v_complaints >= v_max_complaints then
    return jsonb_build_object('decision', 'pause', 'reason', 'denuncias', 'hours', v_complaint_hours);
  end if;
  if v_sent >= v_min_sent and v_optouts * 100.0 / v_sent >= v_max_optout then
    return jsonb_build_object('decision', 'pause', 'reason', 'descadastro_alto', 'hours', v_hours);
  end if;
  if v_attempts >= v_min_attempts and v_failed * 100.0 / v_attempts >= v_max_fail then
    return jsonb_build_object('decision', 'pause', 'reason', 'falha_alta', 'hours', v_hours);
  end if;
  if v_mature >= v_min_sent then
    v_reply_pct := v_replies * 100.0 / v_mature;
    if v_reply_pct < v_min_reply then
      return jsonb_build_object('decision', 'pause', 'reason', 'resposta_baixa', 'hours', v_hours);
    end if;
    if v_base_sent >= v_base_min_sent then
      v_base_pct := v_base_replies * 100.0 / v_base_sent;
      if v_base_pct >= v_base_min_reply and v_reply_pct < v_base_pct * v_drop then
        return jsonb_build_object('decision', 'pause', 'reason', 'resposta_caiu', 'hours', v_hours);
      end if;
    end if;
  end if;
  return jsonb_build_object('decision', case when v_sent < v_min_sent then 'insufficient' else 'ok' end);
end;
$$;
revoke all on function private.eva_chip_reputation_decide(jsonb, jsonb) from public, anon, authenticated;
grant execute on function private.eva_chip_reputation_decide(jsonb, jsonb) to service_role;

-- Contagens do chip. Resposta = alguém do contato escreveu depois do envio (conversa do chip) ou
-- o contato já está 'replied'. Só entram envios com idade para ter resposta (replyLagMinutes).
-- SECURITY DEFINER (justificativa): lê contatos, conversas, mensagens e registros de descadastro de todas
-- as empresas; devolve só contagens. Só service_role chama (via eva_chip_reputation_check).
create or replace function private.eva_chip_reputation_stats(
  p_device_id uuid, p_now timestamptz, p_since timestamptz, p_config jsonb
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '8s'
as $$
declare
  v_window interval := make_interval(hours => greatest(1, least(168, coalesce((p_config->>'windowHours')::integer, 24))));
  v_baseline interval := make_interval(days => greatest(1, least(30, coalesce((p_config->>'baselineDays')::integer, 7))));
  v_lag interval := make_interval(mins => greatest(0, least(1440, coalesce((p_config->>'replyLagMinutes')::integer, 120))));
  v_start timestamptz := greatest(p_now - make_interval(hours => greatest(1, least(168, coalesce((p_config->>'windowHours')::integer, 24)))),
                                  coalesce(p_since, '-infinity'::timestamptz));
  v_sent integer;
  v_mature integer;
  v_replies integer;
  v_base_sent integer;
  v_base_replies integer;
  v_optouts integer;
  v_complaints integer;
  v_attempts integer;
  v_failed integer;
begin
  with sends as (
    select contact.id, contact.sent_at, contact.phone, contact.status::text as status, campaign.empresa_id
      from public.blast_contacts contact
      join public.blast_campaigns campaign on campaign.id = contact.campaign_id
     where contact.sent_device_id = p_device_id
       and contact.status::text in ('sent', 'replied')
       and contact.sent_at >= p_now - v_baseline
       and contact.sent_at <= p_now
  ), marked as (
    select s.sent_at,
           (s.status = 'replied' or exists (
             select 1
               from public.conversations conversation
               join public.messages message on message.conversation_id = conversation.id
              where conversation.device_id = p_device_id
                and conversation.empresa_id = s.empresa_id
                and right(regexp_replace(coalesce(conversation.contact_number, ''), '\D', '', 'g'), 8)
                    = right(regexp_replace(coalesce(s.phone, ''), '\D', '', 'g'), 8)
                and message.role::text = 'user'
                and message.created_at > s.sent_at)) as got_reply
      from sends s
  )
  select
    count(*) filter (where sent_at >= v_start),
    count(*) filter (where sent_at >= v_start and sent_at <= p_now - v_lag),
    count(*) filter (where sent_at >= v_start and sent_at <= p_now - v_lag and got_reply),
    count(*) filter (where sent_at < p_now - v_window and sent_at <= p_now - v_lag),
    count(*) filter (where sent_at < p_now - v_window and sent_at <= p_now - v_lag and got_reply)
    into v_sent, v_mature, v_replies, v_base_sent, v_base_replies
    from marked;

  select count(*)::integer, count(*) filter (where audit.reason like 'Reclama%')::integer
    into v_optouts, v_complaints
    from public.crm_contact_optout_audit audit
   where audit.device_id = p_device_id and audit.created_at >= v_start;

  select count(*)::integer,
         count(*) filter (where attempt.outcome <> 'confirmed'
           and coalesce(attempt.error_category, '') not in
               ('rate_limit', 'disconnected', 'authentication', 'licensing', 'timeout', 'unavailable'))::integer
    into v_attempts, v_failed
    from public.blast_delivery_attempts attempt
   where attempt.device_id = p_device_id and attempt.created_at >= v_start;

  return jsonb_build_object(
    'sent', coalesce(v_sent, 0), 'sentMature', coalesce(v_mature, 0), 'replies', coalesce(v_replies, 0),
    'baselineSent', coalesce(v_base_sent, 0), 'baselineReplies', coalesce(v_base_replies, 0),
    'optouts', coalesce(v_optouts, 0), 'complaints', coalesce(v_complaints, 0),
    'attempts', coalesce(v_attempts, 0), 'failed', coalesce(v_failed, 0));
end;
$$;
revoke all on function private.eva_chip_reputation_stats(uuid, timestamptz, timestamptz, jsonb)
  from public, anon, authenticated;
grant execute on function private.eva_chip_reputation_stats(uuid, timestamptz, timestamptz, jsonb)
  to service_role;

-- O chip está fora do disparo agora?
create or replace function private.eva_chip_blast_paused(p_device_id uuid, p_at timestamptz default now())
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from private.eva_chip_reputation_state s
     where s.device_id = p_device_id and s.paused_until is not null and s.paused_until > p_at);
$$;
revoke all on function private.eva_chip_blast_paused(uuid, timestamptz) from public, anon, authenticated;
grant execute on function private.eva_chip_blast_paused(uuid, timestamptz) to service_role;

-- Quais destes chips estão fora do disparo (o processador tira do rodízio).
-- SECURITY DEFINER (justificativa): lê private.eva_chip_reputation_state; só service_role chama.
create or replace function public.eva_chip_blast_paused_ids(p_device_ids uuid[])
returns uuid[]
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'chip_blast_paused_denied' using errcode = '42501';
  end if;
  return coalesce((
    select array_agg(s.device_id)
      from private.eva_chip_reputation_state s
     where s.device_id = any (coalesce(p_device_ids, '{}'::uuid[]))
       and s.paused_until is not null and s.paused_until > now()), '{}'::uuid[]);
end;
$$;
revoke all on function public.eva_chip_blast_paused_ids(uuid[]) from public, anon, authenticated;
grant execute on function public.eva_chip_blast_paused_ids(uuid[]) to service_role;

-- Avalia um chip. Com a flag ligada na empresa do chip e decisão 'pause', tira o chip do disparo;
-- com a flag desligada, só registra o que teria feito (modo sombra). Repetir dentro de 5 minutos
-- devolve o último resultado (p_force ignora).
-- SECURITY DEFINER (justificativa): grava em private.eva_chip_reputation_state/events; exige service_role dentro.
create or replace function public.eva_chip_reputation_check(
  p_device_id uuid, p_now timestamptz default now(), p_force boolean default false
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_empresa uuid;
  v_enforced boolean;
  v_config jsonb;
  v_state private.eva_chip_reputation_state%rowtype;
  v_since timestamptz;
  v_stats jsonb;
  v_decision jsonb;
  v_hours integer;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_chip_reputation_service_role_required' using errcode = '42501';
  end if;
  select assignment.empresa_id into v_empresa
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last
   limit 1;
  if v_empresa is null then
    return jsonb_build_object('deviceId', p_device_id, 'paused', false, 'decision', 'not_in_pool');
  end if;

  insert into private.eva_chip_reputation_state (device_id, empresa_id)
  values (p_device_id, v_empresa)
  on conflict (device_id) do nothing;
  select * into v_state from private.eva_chip_reputation_state where device_id = p_device_id for update;

  if v_state.paused_until is not null and v_state.paused_until > p_now then
    return jsonb_build_object('deviceId', p_device_id, 'paused', true, 'decision', 'paused',
      'reason', v_state.pause_reason, 'until', v_state.paused_until);
  end if;
  if not p_force and v_state.last_evaluated_at is not null
     and v_state.last_evaluated_at > p_now - interval '5 minutes' then
    return jsonb_build_object('deviceId', p_device_id, 'paused', false,
      'decision', coalesce(v_state.last_decision, 'ok'), 'cached', true);
  end if;

  v_config := private.eva_disparo_seguro_config(v_empresa);
  v_enforced := private.eva_chips_flag(v_empresa, 'eva.disparo_seguro');
  -- Depois de uma pausa só contam os envios feitos depois dela: o chip recomeça limpo.
  v_since := case when v_state.paused_until is not null and v_state.paused_until <= p_now
                  then v_state.paused_until end;
  v_stats := private.eva_chip_reputation_stats(p_device_id, p_now, v_since, v_config);
  v_decision := private.eva_chip_reputation_decide(v_stats, v_config);

  update private.eva_chip_reputation_state
     set last_evaluated_at = p_now,
         last_decision = v_decision->>'decision',
         last_stats = v_stats
   where device_id = p_device_id;

  if v_decision->>'decision' = 'pause' then
    v_hours := coalesce((v_decision->>'hours')::integer, 24);
    insert into private.eva_chip_reputation_events (empresa_id, device_id, decision, reason, enforced, stats)
    values (v_empresa, p_device_id, case when v_enforced then 'pause' else 'pause_shadow' end,
            v_decision->>'reason', v_enforced, v_stats);
    if v_enforced then
      update private.eva_chip_reputation_state
         set paused_until = p_now + make_interval(hours => v_hours),
             paused_at = p_now,
             pause_reason = v_decision->>'reason',
             resumed_at = null
       where device_id = p_device_id;
      insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
        reason_code, payload)
      values (v_empresa, 'device', p_device_id, 'CHIP_BLAST_PAUSED', 'CHIP_REPUTATION_PAUSE',
        jsonb_build_object('reason', v_decision->>'reason', 'hours', v_hours, 'stats', v_stats,
          'providerNetworkAttempted', false));
      return jsonb_build_object('deviceId', p_device_id, 'paused', true, 'decision', 'pause',
        'reason', v_decision->>'reason', 'until', p_now + make_interval(hours => v_hours), 'enforced', true);
    end if;
    return jsonb_build_object('deviceId', p_device_id, 'paused', false, 'decision', 'pause_shadow',
      'reason', v_decision->>'reason', 'enforced', false);
  end if;
  return jsonb_build_object('deviceId', p_device_id, 'paused', false, 'decision', v_decision->>'decision');
end;
$$;
revoke all on function public.eva_chip_reputation_check(uuid, timestamptz, boolean) from public, anon, authenticated;
grant execute on function public.eva_chip_reputation_check(uuid, timestamptz, boolean) to service_role;

-- Devolve os chips cuja pausa acabou e retoma as campanhas paradas por falta de chip.
-- SECURITY DEFINER (justificativa): grava em private.eva_chip_reputation_state/events e chama a retomada
-- (service_role); exige service_role dentro.
create or replace function public.eva_chip_reputation_release_expired(p_now timestamptz default now())
returns jsonb
language plpgsql
volatile
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_row record;
  v_released integer := 0;
  v_resumed integer := 0;
  v_result jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_chip_reputation_service_role_required' using errcode = '42501';
  end if;
  for v_row in
    select s.device_id, s.empresa_id, s.pause_reason
      from private.eva_chip_reputation_state s
     where s.paused_until is not null and s.paused_until <= p_now
       and s.resumed_at is null
     for update skip locked
  loop
    update private.eva_chip_reputation_state set resumed_at = p_now where device_id = v_row.device_id;
    insert into private.eva_chip_reputation_events (empresa_id, device_id, decision, reason, enforced)
    values (v_row.empresa_id, v_row.device_id, 'resume', coalesce(v_row.pause_reason, 'pausa_acabou'), true);
    v_released := v_released + 1;
    v_result := public.eva_blast_resume_after_device_recovery(v_row.device_id);
    v_resumed := v_resumed + coalesce((v_result->>'resumedCampaigns')::integer, 0);
  end loop;
  return jsonb_build_object('released', v_released, 'resumedCampaigns', v_resumed);
end;
$$;
revoke all on function public.eva_chip_reputation_release_expired(timestamptz) from public, anon, authenticated;
grant execute on function public.eva_chip_reputation_release_expired(timestamptz) to service_role;

-- ── 7. O disparo respeita a pausa do chip ────────────────────────────────────────────────
-- Mesmo corpo de 20261023130200; só entra a checagem da pausa para o tipo 'blast' (OTP e resposta
-- continuam saindo do chip). A pausa vale mesmo com a flag eva.chips_pool desligada.
create or replace function private.eva_chip_pool_allows(p_device_id uuid, p_kind text, p_at timestamptz default now())
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_empresa_id uuid;
  v_capacity jsonb;
begin
  if p_kind not in ('otp', 'reply', 'blast') then
    return false;
  end if;
  if p_kind = 'blast' and private.eva_chip_blast_paused(p_device_id, p_at) then
    return false;
  end if;
  select assignment.empresa_id into v_empresa_id
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last
   limit 1;
  if v_empresa_id is null or not private.eva_chips_flag(v_empresa_id, 'eva.chips_pool') then
    return true;
  end if;
  v_capacity := private.eva_chip_pool_capacity(p_device_id, p_at);
  return coalesce((v_capacity->'remaining'->>p_kind)::integer, 0) > 0;
end;
$$;
revoke all on function private.eva_chip_pool_allows(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function private.eva_chip_pool_allows(uuid, text, timestamptz) to service_role;

notify pgrst, 'reload schema';
commit;
