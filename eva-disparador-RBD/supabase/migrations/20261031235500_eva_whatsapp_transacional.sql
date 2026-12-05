-- eva_whatsapp_transacional_20261031 (Trem 47, F7): faixa "transacional 1:1" do WhatsApp.
--
-- Hoje, sem campanha, o guarda de destino (private.eva_whatsapp_destination_allowed_internal,
-- 20261025240200) só aceita o envio com o disparo GLOBAL ligado. Por isso só saem a resposta da
-- IA e o OTP; lembrete de consulta, cobrança, receitas do Flow e aviso de pagamento são recusados
-- com whatsapp_destination_not_allowed. Ligar o global liberaria as campanhas e o follow-up de
-- todos: não é opção.
--
-- Esta migration cria uma faixa separada, só para UMA mensagem a UM contato, que a Edge Function
-- consulta quando o guarda de sempre recusou um envio SEM campanha que veio com motivo e origem.
-- Ela não muda o guarda de destino, o disparo global, a allowlist de campanha nem as campanhas.
-- Com a flag desligada (padrão), a faixa sempre recusa e o envio fica exatamente como hoje.
--
-- Barreiras (todas obrigatórias, na ordem):
--   1. flag eva.whatsapp_transacional ligada na empresa do chip (dono liga por empresa);
--   2. efeito externo whatsapp permitido para a empresa (o mesmo portão de sempre);
--   3. motivo na lista fechada e origem flow/regua/sistema; motivos internos (aviso_vendedor,
--      sistema) exigem também a flag eva.whatsapp_avisos_internos;
--   4. contato que pediu para sair (supressão, preferência opted_out ou blacklist) nunca recebe;
--   5. WhatsApp VALIDADO (regra do dono, vale também para o Flow do CRM): o número já escreveu
--      para a empresa pelo WhatsApp (o verified_at do CRM não conta). Aviso interno:
--      o número está cadastrado em private.eva_whatsapp_internal_recipients e já escreveu
--      para um chip da empresa;
--   6. modo de teste (padrão ligado): só destinos da allowlist de teste, com validade;
--   7. horário permitido (no máximo 8h–20h, horário da empresa);
--   8. limite por contato por dia e limite da faixa por chip por dia;
--   9. limite do chip no grupo de chips (private.eva_chip_pool_allows, tipo reply).
-- Cada envio liberado é registrado (motivo, origem, chip, outbox) antes de sair.
--
-- Não toca provedor, segredo nem Edge Function remota. Nenhum dado existente muda.

begin;

-- ── 1. Flag (desligada) ──────────────────────────────────────────────────────────────────
-- dono: a Diretoria (dono da Eva) liga eva.whatsapp_transacional por empresa, depois de pôr o
-- número de teste na allowlist de teste; só então desliga o modo de teste da empresa.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.whatsapp_transacional',
  false,
  jsonb_build_object(
    'description', 'WhatsApp transacional 1:1 (lembrete, cobrança, Flow, aviso de pagamento) sem disparo global.',
    'release', 'eva_trem_47_20261029'
  )
)
on conflict (flag_key) do nothing;
-- dono: a Diretoria liga eva.whatsapp_avisos_internos por empresa para os avisos ao vendedor
-- (franquia) e os alertas ao C-level saírem pela faixa; precisa de eva.whatsapp_transacional.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.whatsapp_avisos_internos',
  false,
  jsonb_build_object(
    'description', 'Avisos internos (vendedor, alertas do sistema) pela faixa transacional do WhatsApp.',
    'release', 'eva_trem_47_20261029'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Configuração por empresa (opcional; sem linha = padrões) ──────────────────────────
create table if not exists private.eva_whatsapp_transactional_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  test_mode boolean not null default true,
  window_start time not null default time '08:00',
  window_end time not null default time '20:00',
  timezone text not null default 'America/Sao_Paulo',
  max_per_contact_day integer not null default 2 check (max_per_contact_day between 1 and 10),
  max_per_chip_day integer not null default 200 check (max_per_chip_day between 1 and 2000),
  updated_at timestamptz not null default now(),
  check (window_start < window_end)
);
comment on table private.eva_whatsapp_transactional_settings is
  'Faixa transacional 1:1 do WhatsApp por empresa. Sem linha: modo de teste ligado, 8h-20h, 2 por contato/dia, 200 por chip/dia.';

-- ── 3. Allowlist de teste (número de teste com validade) ─────────────────────────────────
create table if not exists private.eva_whatsapp_transactional_test_destinations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  label text check (label is null or char_length(label) <= 80),
  expires_at timestamptz not null,
  created_at timestamptz not null default now(),
  unique (empresa_id, destination_hash)
);

-- ── 3b. Destinatários internos (vendedor, supervisor, C-level) dos avisos internos ───────
-- Só o hash do número. Sem cadastro aqui, aviso_vendedor/sistema nunca sai.
create table if not exists private.eva_whatsapp_internal_recipients (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid,
  label text check (label is null or char_length(label) <= 80),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (empresa_id, destination_hash)
);

-- ── 4. Registro de cada envio da faixa ───────────────────────────────────────────────────
create table if not exists private.eva_whatsapp_transactional_log (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  device_id uuid not null,
  destination_hash text not null,
  reason text not null check (reason in (
    'sistema', 'cobranca', 'lembrete_consulta', 'troca_numero', 'carrinho', 'pos_degustacao',
    'aviso_pagamento', 'boas_vindas', 'pix_novo', 'flow_crm', 'aviso_vendedor')),
  origin text not null check (origin in ('flow', 'regua', 'sistema')),
  outbox_id uuid not null unique,
  sent_at timestamptz not null,
  created_at timestamptz not null default now()
);
create index if not exists eva_whatsapp_transactional_log_contact_idx
  on private.eva_whatsapp_transactional_log (empresa_id, destination_hash, sent_at);
create index if not exists eva_whatsapp_transactional_log_device_idx
  on private.eva_whatsapp_transactional_log (device_id, sent_at);
comment on table private.eva_whatsapp_transactional_log is
  'Um registro por envio liberado na faixa transacional 1:1 (motivo, origem, chip, outbox). Sem número nem texto.';

alter table private.eva_whatsapp_transactional_settings enable row level security;
alter table private.eva_whatsapp_transactional_test_destinations enable row level security;
alter table private.eva_whatsapp_transactional_log enable row level security;
alter table private.eva_whatsapp_internal_recipients enable row level security;
drop policy if exists eva_whatsapp_internal_recipients_deny on private.eva_whatsapp_internal_recipients;
create policy eva_whatsapp_internal_recipients_deny
  on private.eva_whatsapp_internal_recipients using (false);
revoke all on private.eva_whatsapp_internal_recipients from public, anon, authenticated;
drop policy if exists eva_whatsapp_transactional_settings_deny on private.eva_whatsapp_transactional_settings;
create policy eva_whatsapp_transactional_settings_deny
  on private.eva_whatsapp_transactional_settings using (false);
drop policy if exists eva_whatsapp_transactional_test_destinations_deny on private.eva_whatsapp_transactional_test_destinations;
create policy eva_whatsapp_transactional_test_destinations_deny
  on private.eva_whatsapp_transactional_test_destinations using (false);
drop policy if exists eva_whatsapp_transactional_log_deny on private.eva_whatsapp_transactional_log;
create policy eva_whatsapp_transactional_log_deny
  on private.eva_whatsapp_transactional_log using (false);
revoke all on private.eva_whatsapp_transactional_settings from public, anon, authenticated;
revoke all on private.eva_whatsapp_transactional_test_destinations from public, anon, authenticated;
revoke all on private.eva_whatsapp_transactional_log from public, anon, authenticated;

-- ── 4b. Formas do mesmo número e "WhatsApp validado" ─────────────────────────────────────
-- Formas em que o número costuma estar gravado (canônico, +, sufixo do WhatsApp, sem 55, sem o
-- nono dígito). Nulo quando não é um número.
create or replace function private.eva_whatsapp_destination_variants(p_destination text)
returns text[]
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_digits text := regexp_replace(coalesce(p_destination, ''), '\D', '', 'g');
  v_canonical text;
  v_variants text[];
begin
  if char_length(v_digits) < 10 or char_length(v_digits) > 15 then return null; end if;
  v_canonical := private.eva_canonical_whatsapp_destination(v_digits);
  if v_canonical is null then return null; end if;
  v_variants := array[v_canonical, '+' || v_canonical, v_canonical || '@s.whatsapp.net',
    substr(v_canonical, 3)];
  if char_length(v_canonical) = 13 and substr(v_canonical, 5, 1) = '9' then
    v_variants := v_variants || array[
      left(v_canonical, 4) || substr(v_canonical, 6),
      '+' || left(v_canonical, 4) || substr(v_canonical, 6),
      substr(left(v_canonical, 4) || substr(v_canonical, 6), 3)];
  end if;
  return v_variants;
end;
$$;
revoke all on function private.eva_whatsapp_destination_variants(text)
  from public, anon, authenticated, service_role;

-- WhatsApp validado na empresa: SÓ quando o número já mandou mensagem para um chip da empresa
-- (prova de que existe no WhatsApp e falou com ela). O verified_at de crm_lead_identities NÃO
-- conta: a importação da base (20260729163519) o preenche para número comprado ou digitado que
-- nunca falou com a empresa (revisão Opus 29/10). O OTP do portal sai por WhatsApp e o paciente
-- responde no mesmo chip, então também cai aqui pela mensagem recebida.
-- SECURITY DEFINER (justificativa): lê conversas e mensagens de uma empresa só; fica em private,
-- sem GRANT.
create or replace function private.eva_whatsapp_destination_validated_internal(
  p_empresa_id uuid, p_destination text
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_variants text[] := private.eva_whatsapp_destination_variants(p_destination);
begin
  if p_empresa_id is null or v_variants is null then return false; end if;
  return exists (
      select 1 from public.conversations conversation
       where conversation.empresa_id = p_empresa_id
         and conversation.contact_number = any (v_variants)
         and exists (select 1 from public.messages message
                      where message.conversation_id = conversation.id and message.role = 'user'));
end;
$$;
revoke all on function private.eva_whatsapp_destination_validated_internal(uuid, text)
  from public, anon, authenticated, service_role;

-- ── 5. Núcleo: decide (e, com p_outbox_id, registra) um envio da faixa ───────────────────
-- Devolve {allowed, code}. p_at existe só para os testes (horário e dia); a entrada pública
-- sempre passa now(). Sem campanha por construção: a faixa não recebe campaign_id.
-- SECURITY DEFINER (justificativa): lê tabelas private (flags, configuração, registro) e de
-- várias áreas (supressão, blacklist, conversas, leads, clientes); fica em private, sem GRANT.
create or replace function private.eva_whatsapp_transactional_decide(
  p_device_id uuid,
  p_destination text,
  p_reason text,
  p_origin text,
  p_outbox_id uuid,
  p_at timestamptz
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_empresa uuid;
  s private.eva_whatsapp_transactional_settings;
  v_digits text := regexp_replace(coalesce(p_destination, ''), '\D', '', 'g');
  v_canonical text;
  v_hash text;
  v_hash_optout text;
  v_variants text[];
  v_local timestamp;
  v_day_start timestamptz;
  v_count integer;
  v_internal boolean;
  v_phone_change boolean := false;
begin
  if p_device_id is null then
    return jsonb_build_object('allowed', false, 'code', 'assignment_missing');
  end if;
  select assignment.empresa_id into v_empresa
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last
   limit 1;
  if v_empresa is null then
    return jsonb_build_object('allowed', false, 'code', 'assignment_missing');
  end if;

  -- 1. Flag desligada = recusa, como hoje.
  if not private.eva_chips_flag(v_empresa, 'eva.whatsapp_transacional') then
    return jsonb_build_object('allowed', false, 'code', 'transactional_disabled');
  end if;
  -- 2. O portão do efeito externo continua valendo.
  if private.eva_external_effect_allowed_internal('whatsapp', v_empresa) is distinct from true then
    return jsonb_build_object('allowed', false, 'code', 'external_effect_disabled');
  end if;
  -- 3. Lista fechada de motivos e origens.
  if p_reason is null or p_reason not in (
    'sistema', 'cobranca', 'lembrete_consulta', 'troca_numero', 'carrinho', 'pos_degustacao',
    'aviso_pagamento', 'boas_vindas', 'pix_novo', 'flow_crm', 'aviso_vendedor') then
    return jsonb_build_object('allowed', false, 'code', 'reason_not_allowed');
  end if;
  if p_origin is null or p_origin not in ('flow', 'regua', 'sistema') then
    return jsonb_build_object('allowed', false, 'code', 'origin_not_allowed');
  end if;
  v_internal := p_reason in ('aviso_vendedor', 'sistema');
  if v_internal and not private.eva_chips_flag(v_empresa, 'eva.whatsapp_avisos_internos') then
    return jsonb_build_object('allowed', false, 'code', 'internal_disabled');
  end if;

  if char_length(v_digits) < 10 or char_length(v_digits) > 15 then
    return jsonb_build_object('allowed', false, 'code', 'destination_invalid');
  end if;
  v_canonical := private.eva_canonical_whatsapp_destination(v_digits);
  v_hash := private.eva_whatsapp_destination_hash(v_digits);
  if v_hash is null or v_canonical is null then
    return jsonb_build_object('allowed', false, 'code', 'destination_invalid');
  end if;
  -- O opt-out é gravado com a regra do nono dígito de celular (eva_record_inbound_optout_core);
  -- confere as duas formas para nunca deixar passar quem pediu para sair.
  v_hash_optout := encode(extensions.digest(private.eva_br_mobile_ninth_digit(
    case when char_length(v_digits) in (10, 11) then '55' || v_digits else v_digits end),
    'sha256'), 'hex');
  v_variants := private.eva_whatsapp_destination_variants(v_digits);

  -- 4. LGPD: quem pediu para sair nunca recebe (qualquer produto, lado seguro).
  if exists (
    select 1 from public.crm_contact_suppressions suppression
     where suppression.empresa_id = v_empresa and suppression.active
       and suppression.channel in ('all', 'whatsapp')
       and (suppression.destination_hash in (v_hash, v_hash_optout)
         or suppression.lead_id in (
           select identity.lead_id from public.crm_lead_identities identity
            where identity.empresa_id = v_empresa and identity.kind = 'phone'
              and identity.canonical_value = any (v_variants)))
  ) or exists (
    select 1 from public.crm_contact_preferences preference
      join public.crm_lead_identities identity
        on identity.lead_id = preference.lead_id and identity.empresa_id = preference.empresa_id
     where preference.empresa_id = v_empresa and preference.channel = 'whatsapp'
       and preference.preference = 'opted_out'
       and identity.kind = 'phone' and identity.canonical_value = any (v_variants)
  ) or exists (
    select 1 from public.blacklist entry
     where entry.phone = any (v_variants)
       and (entry.device_id = p_device_id
         or (entry.device_id is null and entry.user_id in (
           select member.user_id from public.crm_empresa_members member
            where member.empresa_id = v_empresa)))
  ) then
    return jsonb_build_object('allowed', false, 'code', 'destination_opted_out');
  end if;

  -- 5. WhatsApp validado (regra do dono, vale para o Flow do CRM). Aviso interno: só para quem
  -- está cadastrado como destinatário interno da empresa.
  if v_internal and not exists (
    select 1 from private.eva_whatsapp_internal_recipients recipient
     where recipient.empresa_id = v_empresa and recipient.destination_hash = v_hash
       and recipient.active
  ) then
    return jsonb_build_object('allowed', false, 'code', 'internal_recipient_not_registered');
  end if;
  -- Exceção estreita (achado da F3): troca de número em curso, pela regra única da F3
  -- (private.eva_phone_change_destination_pending, 20261031232930): o número novo de um pedido
  -- aberto, ou os dois números de uma troca concluída há até 10 min (o aviso). O código precisa
  -- chegar ao número novo, que ainda não falou com a empresa, a qualquer hora e sem contar no
  -- limite por contato. Flag, efeito externo, opt-out, modo de teste e limite do chip continuam
  -- valendo. Sem a função (F3 fora do trem), não há exceção.
  if p_reason = 'troca_numero'
     and to_regprocedure('private.eva_phone_change_destination_pending(text)') is not null then
    execute 'select private.eva_phone_change_destination_pending($1)'
      into v_phone_change using v_canonical;
    v_phone_change := coalesce(v_phone_change, false);
  end if;
  if not v_phone_change
     and not private.eva_whatsapp_destination_validated_internal(v_empresa, v_digits) then
    return jsonb_build_object('allowed', false, 'code', 'destination_whatsapp_not_validated');
  end if;

  select * into s from private.eva_whatsapp_transactional_settings st where st.empresa_id = v_empresa;
  if not found then
    s.test_mode := true;
    s.window_start := time '08:00';
    s.window_end := time '20:00';
    s.timezone := 'America/Sao_Paulo';
    s.max_per_contact_day := 2;
    s.max_per_chip_day := 200;
  end if;

  -- 6. Modo de teste: só o número de teste, dentro da validade.
  if s.test_mode and not exists (
    select 1 from private.eva_whatsapp_transactional_test_destinations test
     where test.empresa_id = v_empresa and test.destination_hash = v_hash
       and test.expires_at > p_at
  ) then
    return jsonb_build_object('allowed', false, 'code', 'destination_not_in_test_list');
  end if;

  -- 7. Horário: a configuração da empresa só estreita a janela de 8h às 20h.
  v_local := p_at at time zone s.timezone;
  if not v_phone_change
     and (v_local::time < greatest(s.window_start, time '08:00')
       or v_local::time >= least(s.window_end, time '20:00')) then
    return jsonb_build_object('allowed', false, 'code', 'outside_window');
  end if;
  v_day_start := v_local::date::timestamp at time zone s.timezone;

  -- 8 e 9. Limites (serializados por contato quando registra).
  if p_outbox_id is not null then
    if exists (select 1 from private.eva_whatsapp_transactional_log log
                where log.outbox_id = p_outbox_id) then
      return jsonb_build_object('allowed', true, 'code', 'already_reserved');
    end if;
    perform pg_advisory_xact_lock(hashtextextended('eva_wa_tx:' || v_empresa::text || ':' || v_hash, 0));
    perform pg_advisory_xact_lock(hashtextextended('eva_wa_tx_chip:' || p_device_id::text, 0));
  end if;
  select count(*) into v_count from private.eva_whatsapp_transactional_log log
   where log.empresa_id = v_empresa and log.destination_hash = v_hash
     and log.sent_at >= v_day_start and log.sent_at < v_day_start + interval '1 day';
  if v_count >= s.max_per_contact_day and not v_phone_change then
    return jsonb_build_object('allowed', false, 'code', 'contact_daily_limit');
  end if;
  select count(*) into v_count from private.eva_whatsapp_transactional_log log
   where log.device_id = p_device_id
     and log.sent_at >= v_day_start and log.sent_at < v_day_start + interval '1 day';
  if v_count >= s.max_per_chip_day then
    return jsonb_build_object('allowed', false, 'code', 'chip_daily_limit');
  end if;
  if not private.eva_chip_pool_allows(p_device_id, 'reply', p_at) then
    return jsonb_build_object('allowed', false, 'code', 'chip_pool_capacity');
  end if;

  if p_outbox_id is not null then
    insert into private.eva_whatsapp_transactional_log
      (empresa_id, device_id, destination_hash, reason, origin, outbox_id, sent_at)
    values (v_empresa, p_device_id, v_hash, p_reason, p_origin, p_outbox_id, p_at)
    on conflict (outbox_id) do nothing;
    return jsonb_build_object('allowed', true, 'code', 'reserved');
  end if;
  return jsonb_build_object('allowed', true, 'code', 'allowed');
end;
$$;
revoke all on function private.eva_whatsapp_transactional_decide(uuid, text, text, text, uuid, timestamptz)
  from public, anon, authenticated, service_role;

-- ── 6. Entrada da Edge Function (service_role) ───────────────────────────────────────────
-- p_outbox_id nulo = só consulta (guarda antes do outbox); com outbox = registra o envio,
-- idempotente pelo outbox. A empresa vem do chip, nunca de quem chama. Horário = now().
-- SECURITY DEFINER (justificativa): chama o núcleo private acima; execute só para service_role
-- e a função recusa qualquer outro papel.
create or replace function public.eva_whatsapp_transactional_gate(
  p_device_id uuid,
  p_destination text,
  p_reason text,
  p_origin text,
  p_outbox_id uuid default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_transactional_denied' using errcode = '42501';
  end if;
  return private.eva_whatsapp_transactional_decide(
    p_device_id, p_destination, p_reason, p_origin, p_outbox_id, now());
end;
$$;
revoke all on function public.eva_whatsapp_transactional_gate(uuid, text, text, text, uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_whatsapp_transactional_gate(uuid, text, text, text, uuid)
  to service_role;

-- ── 7. Número de teste (o dono roda no SQL do Supabase) ──────────────────────────────────
-- Guarda só o hash do número. Validade máxima de 30 dias.
-- SECURITY DEFINER (justificativa): grava em tabela private; sem GRANT a nenhum papel da API.
create or replace function private.eva_whatsapp_transactional_test_destination_add(
  p_empresa_id uuid,
  p_destination text,
  p_valid_for interval default interval '7 days',
  p_label text default null
)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_hash text;
  v_id uuid;
begin
  if p_empresa_id is null or p_valid_for is null
     or p_valid_for <= interval '0' or p_valid_for > interval '30 days' then
    raise exception 'invalid transactional test destination' using errcode = '22023';
  end if;
  v_hash := private.eva_whatsapp_destination_hash(regexp_replace(coalesce(p_destination, ''), '\D', '', 'g'));
  if v_hash is null or char_length(regexp_replace(coalesce(p_destination, ''), '\D', '', 'g')) < 10 then
    raise exception 'invalid transactional test destination' using errcode = '22023';
  end if;
  insert into private.eva_whatsapp_transactional_test_destinations
    (empresa_id, destination_hash, label, expires_at)
  values (p_empresa_id, v_hash, left(p_label, 80), now() + p_valid_for)
  on conflict (empresa_id, destination_hash)
    do update set expires_at = excluded.expires_at, label = excluded.label
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function private.eva_whatsapp_transactional_test_destination_add(uuid, text, interval, text)
  from public, anon, authenticated, service_role;

-- ── 8. Destinatário interno (o dono roda no SQL do Supabase) ─────────────────────────────
-- SECURITY DEFINER (justificativa): grava em tabela private; sem GRANT a nenhum papel da API.
create or replace function private.eva_whatsapp_internal_recipient_add(
  p_empresa_id uuid,
  p_destination text,
  p_user_id uuid default null,
  p_label text default null
)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_digits text := regexp_replace(coalesce(p_destination, ''), '\D', '', 'g');
  v_id uuid;
begin
  if p_empresa_id is null or char_length(v_digits) < 10 or char_length(v_digits) > 15 then
    raise exception 'invalid internal recipient' using errcode = '22023';
  end if;
  insert into private.eva_whatsapp_internal_recipients (empresa_id, destination_hash, user_id, label)
  values (p_empresa_id, private.eva_whatsapp_destination_hash(v_digits), p_user_id, left(p_label, 80))
  on conflict (empresa_id, destination_hash)
    do update set active = true, user_id = excluded.user_id, label = excluded.label
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function private.eva_whatsapp_internal_recipient_add(uuid, text, uuid, text)
  from public, anon, authenticated, service_role;

-- ── 9. "WhatsApp validado" para quem envia fora da faixa (Flow com o global ligado) ─────────
-- A empresa vem do chip. SECURITY DEFINER (justificativa): chama a checagem private acima;
-- execute só para service_role e a função recusa qualquer outro papel.
create or replace function public.eva_whatsapp_destination_validated(
  p_device_id uuid, p_destination text
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_empresa uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_transactional_denied' using errcode = '42501';
  end if;
  select assignment.empresa_id into v_empresa
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last
   limit 1;
  return private.eva_whatsapp_destination_validated_internal(v_empresa, p_destination);
end;
$$;
revoke all on function public.eva_whatsapp_destination_validated(uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_whatsapp_destination_validated(uuid, text) to service_role;

-- ── 10. Links pedidos pelo funil (F4: eva_funnel_send_link grava crm.lead.link_requested) ─
-- O worker eva-whatsapp-avisos pega cada pedido UMA vez (o registro abaixo é a trava) e manda o
-- link pela faixa: pagamento com o motivo aviso_pagamento, portal com flow_crm. Só pedidos das
-- últimas 48 h de empresas com eva.whatsapp_transacional ligada; o resto do portão é da faixa.
create table if not exists private.eva_whatsapp_link_requests (
  event_id uuid primary key,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null,
  kind text not null check (kind in ('pagamento', 'portal')),
  status text not null default 'pego'
    check (status in ('pego', 'adiado', 'enviado', 'recusado', 'falhou')),
  code text check (code is null or char_length(code) <= 120),
  attempts integer not null default 1 check (attempts between 1 and 20),
  retry_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table private.eva_whatsapp_link_requests enable row level security;
drop policy if exists eva_whatsapp_link_requests_deny on private.eva_whatsapp_link_requests;
create policy eva_whatsapp_link_requests_deny on private.eva_whatsapp_link_requests using (false);
revoke all on private.eva_whatsapp_link_requests from public, anon, authenticated;

-- Núcleo com p_at (só os testes passam outro horário). SECURITY DEFINER (justificativa): lê o
-- ledger, leads e pagamentos de várias empresas e grava a trava em private; sem GRANT.
create or replace function private.eva_whatsapp_link_requests_claim_at(
  p_limit integer, p_at timestamptz
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  -- Fora das 8h-20h de São Paulo nada é pego: o pedido espera a janela em vez de ser recusado.
  if (p_at at time zone 'America/Sao_Paulo')::time < time '08:00'
     or (p_at at time zone 'America/Sao_Paulo')::time >= time '20:00' then
    return '[]'::jsonb;
  end if;
  with candidates as (
    select event.id, event.empresa_id, event.aggregate_id as lead_id, event.payload ->> 'kind' as kind
      from public.eva_event_ledger event
      left join private.eva_whatsapp_link_requests handled on handled.event_id = event.id
     where event.event_type = 'crm.lead.link_requested'
       and event.occurred_at > p_at - interval '48 hours'
       and event.aggregate_id is not null
       and event.payload ->> 'kind' in ('pagamento', 'portal')
       and private.eva_chips_flag(event.empresa_id, 'eva.whatsapp_transacional')
       and (handled.event_id is null
         or (handled.status = 'adiado' and handled.retry_at <= p_at and handled.attempts < 20))
     order by event.occurred_at
     limit greatest(1, least(coalesce(p_limit, 20), 100))
  ), claimed as (
    insert into private.eva_whatsapp_link_requests (event_id, empresa_id, lead_id, kind)
    select c.id, c.empresa_id, c.lead_id, c.kind from candidates c
    on conflict (event_id) do update
      set status = 'pego', attempts = private.eva_whatsapp_link_requests.attempts + 1,
          retry_at = null, updated_at = now()
      where private.eva_whatsapp_link_requests.status = 'adiado'
    returning event_id, empresa_id, lead_id, kind, attempts
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'eventId', claimed.event_id, 'empresaId', claimed.empresa_id, 'leadId', claimed.lead_id,
      'kind', claimed.kind, 'attempt', claimed.attempts, 'destino', lead.contact_number,
      'nome', nullif(btrim(split_part(coalesce(lead.contact_name, ''), ' ', 1)), ''),
      'paymentUrl', case when claimed.kind = 'pagamento' then (
        select pay.payment_url
          from public.eva_finance_customers customer
          join public.eva_finance_contracts contract on contract.customer_id = customer.id
          join public.eva_finance_installments installment on installment.contract_id = contract.id
          join public.eva_finance_payments pay on pay.installment_id = installment.id
         where customer.empresa_id = claimed.empresa_id and customer.source_lead_id = claimed.lead_id
           and pay.status = 'pending' and pay.payment_url is not null
         order by pay.created_at desc limit 1) end)), '[]'::jsonb)
    into v_rows
    from claimed
    left join public.crm_leads lead on lead.id = claimed.lead_id and lead.empresa_id = claimed.empresa_id;
  return v_rows;
end;
$$;
revoke all on function private.eva_whatsapp_link_requests_claim_at(integer, timestamptz)
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): chama o núcleo private acima com now(); execute só para
-- service_role e a função recusa qualquer outro papel.
create or replace function public.eva_whatsapp_link_requests_claim(p_limit integer default 20)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_transactional_denied' using errcode = '42501';
  end if;
  return private.eva_whatsapp_link_requests_claim_at(p_limit, now());
end;
$$;
revoke all on function public.eva_whatsapp_link_requests_claim(integer)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_whatsapp_link_requests_claim(integer) to service_role;

-- SECURITY DEFINER (justificativa): atualiza a trava em private; só service_role.
create or replace function public.eva_whatsapp_link_request_mark(
  p_event_id uuid, p_status text, p_code text default null
)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_transactional_denied' using errcode = '42501';
  end if;
  if p_status not in ('enviado', 'adiado', 'recusado', 'falhou') then
    raise exception 'invalid link request status' using errcode = '22023';
  end if;
  -- 'adiado' (horário, limite, chip, flag): volta para a fila em 30 min, até 20 tentativas.
  update private.eva_whatsapp_link_requests
     set status = p_status, code = left(p_code, 120), updated_at = now(),
         retry_at = case when p_status = 'adiado' then now() + interval '30 minutes' end
   where event_id = p_event_id and status = 'pego';
  return found;
end;
$$;
revoke all on function public.eva_whatsapp_link_request_mark(uuid, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_whatsapp_link_request_mark(uuid, text, text) to service_role;

commit;
