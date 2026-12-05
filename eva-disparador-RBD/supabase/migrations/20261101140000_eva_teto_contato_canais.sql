-- Teto de contato proativo por pessoa somando canais (flag eva.teto_contato_canais, nasce
-- DESLIGADA). Hoje cada canal tem seu próprio limite (follow-up por conversa/chip, disparo por
-- chip, e-mail por minuto), mas nada impede a mesma pessoa de receber disparo, follow-up e
-- e-mail no mesmo dia: risco de banimento do chip e de reclamação (LGPD).
--
--   1. private.eva_contact_proactive_log: cada contato proativo ENVIADO (WhatsApp do disparo,
--      follow-up e e-mail de campanha de marketing). Receptivo e transacional não entram.
--      O destino é guardado só como hash, o mesmo de crm_contact_suppressions
--      (WhatsApp: private.eva_whatsapp_destination_hash; e-mail: sha256 do e-mail minúsculo),
--      junto com os leads do CRM daquele destino, para somar telefone e e-mail da mesma pessoa.
--   2. private.eva_contact_frequency_settings: teto por empresa (padrão 1 por dia, no dia de
--      America/Sao_Paulo, e 3 em 7 dias) e modo ('shadow' ou 'enforce').
--   3. private.eva_contact_frequency_allowed(empresa, hash, canal) devolve {allowed, reason}.
--      Modo sombra: com a flag desligada (ou mode = 'shadow'), devolve allowed = true e
--      wouldBlock = true quando bloquearia; a Edge grava isso no log. Só bloqueia de fato com a
--      flag ligada na empresa E mode = 'enforce'. Erro na checagem: libera no modo sombra e
--      bloqueia no modo enforce.
--   4. Bounce e reclamação de e-mail (email_suppressions) passam a gravar supressão de e-mail
--      no CRM (crm_contact_suppressions, channel = 'email'), por hash e pelos leads do e-mail.
--
-- Nenhuma linha existente muda. Nada é enviado por esta migration.

-- dono: Ederson liga eva.teto_contato_canais por empresa e troca mode para 'enforce' depois de
-- olhar o modo sombra (wouldBlock no log).

-- SECURITY DEFINER (justificativa): as funções públicas abaixo leem e gravam tabelas private
-- (log e configuração) e as identidades do CRM de qualquer empresa, o que o service_role não
-- alcança direto no schema private; conferem service_role (auth.role()), têm search_path vazio
-- e REVOKE de public/anon/authenticated.

begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.teto_contato_canais', false)
on conflict (flag_key) do nothing;

-- ── 1. Configuração por empresa ─────────────────────────────────────────────────────────
create table if not exists private.eva_contact_frequency_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  max_per_day integer not null default 1 check (max_per_day between 1 and 20),
  max_per_week integer not null default 3 check (max_per_week between 1 and 50),
  mode text not null default 'shadow' check (mode in ('shadow', 'enforce')),
  updated_at timestamptz not null default now(),
  constraint eva_contact_frequency_settings_week_covers_day check (max_per_week >= max_per_day)
);
alter table private.eva_contact_frequency_settings enable row level security;
revoke all on table private.eva_contact_frequency_settings from public, anon, authenticated;
grant select, insert, update, delete on table private.eva_contact_frequency_settings to service_role;
drop policy if exists eva_contact_frequency_settings_service_role
  on private.eva_contact_frequency_settings;
create policy eva_contact_frequency_settings_service_role
  on private.eva_contact_frequency_settings
  for all to service_role using (true) with check (true);

-- ── 2. Log de contatos proativos enviados ───────────────────────────────────────────────
create table if not exists private.eva_contact_proactive_log (
  id bigint generated always as identity primary key,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  channel text not null check (channel in ('whatsapp', 'email')),
  source text not null check (source in ('blast', 'followup', 'email_campaign')),
  lead_ids uuid[] not null default '{}'::uuid[],
  would_block boolean not null default false,
  sent_at timestamptz not null default now()
);
create index if not exists eva_contact_proactive_log_destination_idx
  on private.eva_contact_proactive_log (empresa_id, destination_hash, sent_at desc);
create index if not exists eva_contact_proactive_log_leads_idx
  on private.eva_contact_proactive_log using gin (lead_ids);
alter table private.eva_contact_proactive_log enable row level security;
revoke all on table private.eva_contact_proactive_log from public, anon, authenticated;
grant select, insert on table private.eva_contact_proactive_log to service_role;
drop policy if exists eva_contact_proactive_log_service_role on private.eva_contact_proactive_log;
create policy eva_contact_proactive_log_service_role
  on private.eva_contact_proactive_log
  for all to service_role using (true) with check (true);

-- ── 3. Hash e leads do destino ──────────────────────────────────────────────────────────
-- Mesmo hash de crm_contact_suppressions. Telefone inválido devolve null.
create or replace function private.eva_contact_destination_hash(p_channel text, p_destination text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
begin
  if p_channel = 'email' then
    if coalesce(btrim(p_destination), '') = '' then
      return null;
    end if;
    return encode(extensions.digest(lower(btrim(p_destination)), 'sha256'), 'hex');
  elsif p_channel = 'whatsapp' then
    return private.eva_whatsapp_destination_hash(p_destination);
  end if;
  return null;
exception when others then
  return null;
end;
$$;
revoke all on function private.eva_contact_destination_hash(text, text)
  from public, anon, authenticated;
grant execute on function private.eva_contact_destination_hash(text, text) to service_role;

-- Leads do CRM daquele destino na empresa (telefone em todas as formas; e-mail minúsculo).
create or replace function private.eva_contact_destination_leads(
  p_empresa_id uuid,
  p_channel text,
  p_destination text
)
returns uuid[]
language sql
stable
set search_path = ''
as $$
  select coalesce(array_agg(distinct identity_row.lead_id), '{}'::uuid[])
  from public.crm_lead_identities identity_row
  where identity_row.empresa_id = p_empresa_id
    and (
      (p_channel = 'email' and identity_row.kind = 'email'
        and identity_row.canonical_value = lower(btrim(coalesce(p_destination, ''))))
      or (p_channel = 'whatsapp' and identity_row.kind in ('phone', 'phone_br')
        and identity_row.canonical_value = any (private.eva_phone_variants(p_destination)))
    )
$$;
revoke all on function private.eva_contact_destination_leads(uuid, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_contact_destination_leads(uuid, text, text) to service_role;

-- ── 4. Decisão ──────────────────────────────────────────────────────────────────────────
-- Conta os envios proativos da pessoa (mesmo hash ou mesmo lead) em todos os canais: hoje
-- (dia de America/Sao_Paulo) e nos últimos 7 dias. O canal pedido não muda o teto; entra só
-- para validar a chamada.
create or replace function private.eva_contact_frequency_allowed(
  p_empresa_id uuid,
  p_destination_hash text,
  p_channel text,
  p_lead_ids uuid[] default '{}'::uuid[]
)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_flag boolean := false;
  v_mode text := 'shadow';
  v_max_day integer := 1;
  v_max_week integer := 3;
  v_enforce boolean := false;
  v_day_start timestamptz;
  v_day integer;
  v_week integer;
  v_oldest timestamptz;
  v_reason text;
  v_retry integer;
begin
  begin
    select coalesce(
      (select o.enabled from private.eva_feature_flag_overrides o
        where o.empresa_id = p_empresa_id and o.flag_key = 'eva.teto_contato_canais'),
      (select d.enabled from private.eva_feature_flag_defaults d
        where d.flag_key = 'eva.teto_contato_canais'),
      false
    ) into v_flag;
    select s.mode, s.max_per_day, s.max_per_week into v_mode, v_max_day, v_max_week
    from private.eva_contact_frequency_settings s
    where s.empresa_id = p_empresa_id;
    if not found then
      v_mode := 'shadow';
      v_max_day := 1;
      v_max_week := 3;
    end if;
  exception when others then
    -- Sem ler flag e configuração não há como saber o modo: fica no sombra (comportamento atual).
    return jsonb_build_object('allowed', true, 'reason', 'check_unavailable', 'mode', 'shadow',
      'wouldBlock', false);
  end;
  v_enforce := v_flag and v_mode = 'enforce';

  begin
    if p_empresa_id is null or p_channel is null or p_channel not in ('whatsapp', 'email')
       or p_destination_hash is null or p_destination_hash !~ '^[0-9a-f]{64}$' then
      return jsonb_build_object('allowed', not v_enforce, 'reason', 'invalid_destination',
        'mode', case when v_enforce then 'enforce' else 'shadow' end, 'wouldBlock', false);
    end if;

    v_day_start := ((now() at time zone 'America/Sao_Paulo')::date)::timestamp
      at time zone 'America/Sao_Paulo';
    select
      count(*) filter (where log_row.sent_at >= v_day_start),
      count(*),
      min(log_row.sent_at)
      into v_day, v_week, v_oldest
    from private.eva_contact_proactive_log log_row
    where log_row.empresa_id = p_empresa_id
      and log_row.sent_at >= now() - interval '7 days'
      and (log_row.destination_hash = p_destination_hash
        or log_row.lead_ids && coalesce(p_lead_ids, '{}'::uuid[]));

    if v_day >= v_max_day then
      v_reason := 'daily_limit';
      v_retry := greatest(60, ceil(extract(epoch from (v_day_start + interval '1 day' - now())))::integer);
    elsif v_week >= v_max_week then
      v_reason := 'weekly_limit';
      v_retry := greatest(60, ceil(extract(epoch from (v_oldest + interval '7 days' - now())))::integer);
    end if;

    return jsonb_build_object(
      'allowed', v_reason is null or not v_enforce,
      'reason', v_reason,
      'mode', case when v_enforce then 'enforce' else 'shadow' end,
      'wouldBlock', v_reason is not null,
      'dayCount', v_day,
      'weekCount', v_week,
      'retryAfterSeconds', v_retry
    );
  exception when others then
    return jsonb_build_object('allowed', not v_enforce, 'reason', 'check_unavailable',
      'mode', case when v_enforce then 'enforce' else 'shadow' end, 'wouldBlock', false);
  end;
end;
$$;
revoke all on function private.eva_contact_frequency_allowed(uuid, text, text, uuid[])
  from public, anon, authenticated;
grant execute on function private.eva_contact_frequency_allowed(uuid, text, text, uuid[])
  to service_role;

-- ── 5. Superfície das Edge Functions ────────────────────────────────────────────────────
-- SECURITY DEFINER: lê o log e a configuração (private) e as identidades do CRM. Só service_role.
create or replace function public.eva_contact_frequency_check(
  p_empresa_id uuid,
  p_channel text,
  p_destination text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'contact_frequency_denied' using errcode = '42501';
  end if;
  return private.eva_contact_frequency_allowed(
    p_empresa_id,
    private.eva_contact_destination_hash(p_channel, p_destination),
    p_channel,
    private.eva_contact_destination_leads(p_empresa_id, p_channel, p_destination)
  );
end;
$$;
revoke all on function public.eva_contact_frequency_check(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_contact_frequency_check(uuid, text, text) to service_role;

-- SECURITY DEFINER: grava no log (private). Só service_role. Chamada depois do envio aceito;
-- devolve false (sem gravar) para destino inválido.
create or replace function public.eva_contact_proactive_record(
  p_empresa_id uuid,
  p_channel text,
  p_destination text,
  p_source text,
  p_would_block boolean default false
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hash text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'contact_frequency_denied' using errcode = '42501';
  end if;
  v_hash := private.eva_contact_destination_hash(p_channel, p_destination);
  if p_empresa_id is null or v_hash is null then
    return false;
  end if;
  insert into private.eva_contact_proactive_log
    (empresa_id, destination_hash, channel, source, lead_ids, would_block)
  values (
    p_empresa_id, v_hash, p_channel, p_source,
    private.eva_contact_destination_leads(p_empresa_id, p_channel, p_destination),
    coalesce(p_would_block, false)
  );
  return true;
end;
$$;
revoke all on function public.eva_contact_proactive_record(uuid, text, text, text, boolean)
  from public, anon, authenticated;
grant execute on function public.eva_contact_proactive_record(uuid, text, text, text, boolean)
  to service_role;

-- ── 6. Bounce e reclamação de e-mail chegam ao CRM ──────────────────────────────────────
-- SECURITY DEFINER (justificativa): gatilho que grava crm_contact_suppressions e lê as
-- identidades do CRM da empresa do próprio registro, independentemente de quem inseriu o
-- bounce/complaint (hoje o resend-webhook). search_path vazio, REVOKE de todos os papéis.
-- Nunca derruba o insert em email_suppressions.
create or replace function private.eva_email_suppression_to_crm()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hash text;
  v_reason text;
  v_lead uuid;
begin
  if new.reason not in ('bounce', 'complaint') then
    return new;
  end if;
  begin
    v_hash := private.eva_contact_destination_hash('email', new.email);
    if v_hash is null then
      return new;
    end if;
    v_reason := case new.reason
      when 'bounce' then 'e-mail devolvido (bounce)'
      else 'reclamação de spam no e-mail'
    end;

    insert into public.crm_contact_suppressions
      (empresa_id, lead_id, destination_hash, channel, reason, source, active)
    select new.empresa_id, null, v_hash, 'email', v_reason, 'email_' || new.reason, true
    where not exists (
      select 1 from public.crm_contact_suppressions suppression
      where suppression.empresa_id = new.empresa_id and suppression.active
        and suppression.channel in ('email', 'all') and suppression.lead_id is null
        and suppression.destination_hash = v_hash and suppression.product_key is null
    )
    on conflict do nothing;

    foreach v_lead in array private.eva_contact_destination_leads(new.empresa_id, 'email', new.email)
    loop
      insert into public.crm_contact_suppressions
        (empresa_id, lead_id, destination_hash, channel, reason, source, active)
      select new.empresa_id, v_lead, v_hash, 'email', v_reason, 'email_' || new.reason, true
      where not exists (
        select 1 from public.crm_contact_suppressions suppression
        where suppression.empresa_id = new.empresa_id and suppression.lead_id = v_lead
          and suppression.channel in ('email', 'all') and suppression.active
          and suppression.product_key is null
      )
      on conflict do nothing;
    end loop;
  exception when others then
    raise warning 'eva_email_suppression_to_crm_failed: %', sqlstate;
  end;
  return new;
end;
$$;
revoke all on function private.eva_email_suppression_to_crm()
  from public, anon, authenticated, service_role;

drop trigger if exists eva_email_suppression_to_crm on public.email_suppressions;
create trigger eva_email_suppression_to_crm
  after insert on public.email_suppressions
  for each row execute function private.eva_email_suppression_to_crm();

commit;
