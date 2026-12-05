-- W3 (Fluxos e Agentes, 28/10): aba "Agentes juntos". Um lugar só para ver e editar o texto de
-- cada agente e de cada robô (follow-up, cobrança, pós-consulta, conciliação, humano B2B,
-- supervisor), com versão e "voltar à anterior".
--
-- O que muda de verdade:
--   * private.eva_postconsult_templates: os dois textos da pós-consulta estavam fixos dentro de
--     eva_postconsult_candidates; agora vêm da tabela (padrão = o texto de antes) e a função é
--     recriada lendo dela.
--   * private.eva_robot_runtime: modelo de IA (econômico), teto de tokens e voz por agente/robô.
--   * private.eva_robot_versions: histórico imutável de cada edição; "voltar" regrava a versão
--     escolhida nas tabelas reais e registra uma nova versão.
--   * RPCs da Diretoria (eva_patient_principal_assert, igual ao follow-up da N1).
-- Nenhuma flag é ligada aqui e nada é enviado: salvar texto/horário/limite não liga robô.
-- A janela de envio fica travada entre 8h e 20h; variáveis desconhecidas ({{xxx}}) são recusadas.
-- SECURITY DEFINER (justificativa): leem e gravam tabelas private sem acesso da API; cada RPC
-- confere a Diretoria dentro e o EXECUTE fica só em authenticated.
begin;

-- dono: Diretoria (Ederson) liga e desliga eva.agentes_voz_resposta pela RPC oficial de flags; desligar = flag em false.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.agentes_voz_resposta', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create table private.eva_postconsult_templates (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid references public.crm_empresas(id) on delete cascade,
  kind text not null check (kind in ('satisfaction_survey', 'referral_request')),
  body text not null check (char_length(btrim(body)) between 10 and 900),
  updated_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id, kind)
);
alter table private.eva_postconsult_templates enable row level security;
revoke all on private.eva_postconsult_templates from public, anon, authenticated, service_role;
create policy eva_postconsult_templates_deny on private.eva_postconsult_templates using (false);
insert into private.eva_postconsult_templates (empresa_id, kind, body) values
  (null, 'satisfaction_survey', 'Oi{{nome}}! Como foi sua consulta? De 0 a 10, que nota você dá para o atendimento? É só responder com o número. 🙏'),
  (null, 'referral_request', 'Oi{{nome}}! Que bom que sua consulta deu certo. Se você conhece alguém que também precisa de atendimento médico por vídeo, é só encaminhar este link: {{link}} 💙');

create table private.eva_robot_runtime (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  subject_key text not null check (subject_key ~ '^(agent:[0-9a-f-]{36}|followup|cobranca|pos_consulta|conciliacao|humano_b2b|supervisor)$'),
  ai_model text not null default 'gpt-4o-mini' check (ai_model in ('gpt-4o-mini', 'gpt-4.1-mini')),
  max_tokens integer not null default 400 check (max_tokens between 50 and 1500),
  voice_enabled boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (empresa_id, subject_key)
);
alter table private.eva_robot_runtime enable row level security;
revoke all on private.eva_robot_runtime from public, anon, authenticated, service_role;
create policy eva_robot_runtime_deny on private.eva_robot_runtime using (false);

create table private.eva_robot_versions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  subject_key text not null check (subject_key ~ '^(agent:[0-9a-f-]{36}|followup|cobranca|pos_consulta|conciliacao|humano_b2b|supervisor)$'),
  version integer not null check (version >= 1),
  payload jsonb not null,
  note text check (note is null or char_length(note) <= 300),
  created_by uuid,
  created_at timestamptz not null default now(),
  unique (empresa_id, subject_key, version)
);
alter table private.eva_robot_versions enable row level security;
revoke all on private.eva_robot_versions from public, anon, authenticated, service_role;
create policy eva_robot_versions_deny on private.eva_robot_versions using (false);
-- Imutável: só insere.
create function private.eva_robot_versions_immutable() returns trigger
language plpgsql set search_path = '' as $$
begin
  raise exception 'robot_versions_immutable' using errcode = '42501';
end $$;
revoke all on function private.eva_robot_versions_immutable() from public, anon, authenticated, service_role;
create trigger eva_robot_versions_no_change before update or delete on private.eva_robot_versions
  for each row execute function private.eva_robot_versions_immutable();

-- ── Pós-consulta lendo os textos da tabela ───────────────────────────────────────────────
create or replace function public.eva_postconsult_candidates(p_limit integer default 20)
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
             coalesce((select t.body from private.eva_postconsult_templates t where t.kind = 'satisfaction_survey' and (t.empresa_id = e.empresa_id or t.empresa_id is null) order by t.empresa_id is null limit 1), 'Oi{{nome}}! Como foi sua consulta? De 0 a 10, que nota você dá para o atendimento? É só responder com o número. 🙏'::text)::text,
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
             coalesce((select t.body from private.eva_postconsult_templates t where t.kind = 'referral_request' and (t.empresa_id = e.empresa_id or t.empresa_id is null) order by t.empresa_id is null limit 1), 'Oi{{nome}}! Que bom que sua consulta deu certo. Se você conhece alguém que também precisa de atendimento médico por vídeo, é só encaminhar este link: {{link}} 💙'::text)::text,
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


-- ── Auxiliares (private) ─────────────────────────────────────────────────────────────────
create function private.eva_robot_valid(p_robot text) returns boolean
language sql immutable set search_path = '' as $$
  select p_robot in ('followup', 'cobranca', 'pos_consulta', 'conciliacao', 'humano_b2b', 'supervisor');
$$;
revoke all on function private.eva_robot_valid(text) from public, anon, authenticated, service_role;

-- Liga/desliga REAL de cada robô (só leitura). null = regra sempre ativa (sem chave própria).
create function private.eva_robot_enabled(p_empresa uuid, p_robot text) returns boolean
language sql stable security definer set search_path = '' as $$
  select case p_robot
    when 'followup' then coalesce((select s.enabled from private.eva_followup_settings s where s.empresa_id = p_empresa), false)
    when 'cobranca' then private.eva_chips_flag(p_empresa, 'eva.billing_dunning')
    when 'pos_consulta' then private.eva_chips_flag(p_empresa, 'eva.satisfaction_survey')
                          or private.eva_chips_flag(p_empresa, 'eva.referral_request')
    when 'conciliacao' then private.eva_chips_flag(p_empresa, 'eva.finance_daily_reconciliation')
    else null end;
$$;
revoke all on function private.eva_robot_enabled(uuid, text) from public, anon, authenticated, service_role;

create function private.eva_robot_texts(p_empresa uuid, p_robot text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if p_robot = 'followup' then
    return coalesce((select jsonb_agg(jsonb_build_object(
        'key', d.touch_kind || '.' || d.step_no, 'body', coalesce(o.body, d.body), 'custom', o.id is not null)
        order by d.touch_kind, d.step_no)
      from private.eva_followup_templates d
      left join private.eva_followup_templates o
        on o.empresa_id = p_empresa and o.touch_kind = d.touch_kind and o.step_no = d.step_no and o.active
      where d.empresa_id is null), '[]'::jsonb);
  elsif p_robot = 'cobranca' then
    return coalesce((select jsonb_agg(jsonb_build_object(
        'key', d.template_key, 'body', coalesce(o.body, d.body), 'custom', o.id is not null)
        order by d.template_key)
      from private.eva_billing_message_templates d
      left join private.eva_billing_message_templates o
        on o.empresa_id = p_empresa and o.template_key = d.template_key
      where d.empresa_id is null), '[]'::jsonb);
  elsif p_robot = 'pos_consulta' then
    return coalesce((select jsonb_agg(jsonb_build_object(
        'key', d.kind, 'body', coalesce(o.body, d.body), 'custom', o.id is not null)
        order by d.kind)
      from private.eva_postconsult_templates d
      left join private.eva_postconsult_templates o on o.empresa_id = p_empresa and o.kind = d.kind
      where d.empresa_id is null), '[]'::jsonb);
  end if;
  return '[]'::jsonb;
end $$;
revoke all on function private.eva_robot_texts(uuid, text) from public, anon, authenticated, service_role;

create function private.eva_robot_settings(p_empresa uuid, p_robot text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare f private.eva_followup_settings; b private.eva_billing_dunning_settings;
begin
  if p_robot = 'followup' then
    select * into f from private.eva_followup_settings s where s.empresa_id = p_empresa;
    if not found then
      return jsonb_build_object('business_start', '09:00', 'business_end', '19:00', 'max_per_chip_day', 30, 'max_touches', 6);
    end if;
    return jsonb_build_object('business_start', to_char(f.business_start, 'HH24:MI'),
      'business_end', to_char(f.business_end, 'HH24:MI'),
      'max_per_chip_day', f.max_per_chip_day, 'max_touches', f.max_touches);
  elsif p_robot = 'cobranca' then
    b := private.eva_billing_settings_for(p_empresa);
    return jsonb_build_object('business_start', lpad(b.send_start_hour::text, 2, '0') || ':00',
      'business_end', lpad(b.send_end_hour::text, 2, '0') || ':00',
      'max_per_chip_day', b.max_per_chip_day);
  end if;
  return '{}'::jsonb;
end $$;
revoke all on function private.eva_robot_settings(uuid, text) from public, anon, authenticated, service_role;

create function private.eva_robot_runtime_get(p_empresa uuid, p_subject text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('ai_model', coalesce(r.ai_model, 'gpt-4o-mini'),
    'max_tokens', coalesce(r.max_tokens, 400), 'voice_enabled', coalesce(r.voice_enabled, false))
  from (select 1) x left join private.eva_robot_runtime r
    on r.empresa_id = p_empresa and r.subject_key = p_subject;
$$;
revoke all on function private.eva_robot_runtime_get(uuid, text) from public, anon, authenticated, service_role;

create function private.eva_robot_runtime_apply(p_empresa uuid, p_subject text, p_runtime jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare cur jsonb := private.eva_robot_runtime_get(p_empresa, p_subject);
begin
  if p_runtime is null or jsonb_typeof(p_runtime) <> 'object' then return; end if;
  insert into private.eva_robot_runtime (empresa_id, subject_key, ai_model, max_tokens, voice_enabled)
  values (p_empresa, p_subject,
    coalesce(p_runtime ->> 'ai_model', cur ->> 'ai_model'),
    coalesce((p_runtime ->> 'max_tokens')::integer, (cur ->> 'max_tokens')::integer),
    coalesce((p_runtime ->> 'voice_enabled')::boolean, (cur ->> 'voice_enabled')::boolean))
  on conflict (empresa_id, subject_key) do update
    set ai_model = excluded.ai_model, max_tokens = excluded.max_tokens,
        voice_enabled = excluded.voice_enabled, updated_at = now();
end $$;
revoke all on function private.eva_robot_runtime_apply(uuid, text, jsonb) from public, anon, authenticated, service_role;

create function private.eva_robot_snapshot(p_empresa uuid, p_robot text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'texts', coalesce((select jsonb_object_agg(t ->> 'key', t ->> 'body')
                         from jsonb_array_elements(private.eva_robot_texts(p_empresa, p_robot)) t), '{}'::jsonb),
    'settings', private.eva_robot_settings(p_empresa, p_robot),
    'runtime', private.eva_robot_runtime_get(p_empresa, p_robot));
$$;
revoke all on function private.eva_robot_snapshot(uuid, text) from public, anon, authenticated, service_role;

create function private.eva_robot_record(p_empresa uuid, p_subject text, p_payload jsonb, p_note text) returns integer
language plpgsql security definer set search_path = '' as $$
declare v integer;
begin
  perform pg_advisory_xact_lock(hashtext(p_empresa::text || p_subject));
  select coalesce(max(version), 0) + 1 into v
    from private.eva_robot_versions where empresa_id = p_empresa and subject_key = p_subject;
  insert into private.eva_robot_versions (empresa_id, subject_key, version, payload, note, created_by)
  values (p_empresa, p_subject, v, p_payload, nullif(btrim(p_note), ''), auth.uid());
  return v;
end $$;
revoke all on function private.eva_robot_record(uuid, text, jsonb, text) from public, anon, authenticated, service_role;

-- Grava na configuração REAL (templates e limites). Nunca mexe em flag/ligado.
create function private.eva_robot_apply(p_empresa uuid, p_robot text, p_payload jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  k text; body text; v text; d text; v_kind text; stp integer;
  allowed text[];
  minlen integer; maxlen integer;
  st jsonb := p_payload -> 'settings';
  s_start time; s_end time; s_chip integer; s_touch integer;
begin
  if p_robot = 'followup' then
    allowed := array['nome', 'link', 'campanha', 'oferta']; minlen := 5; maxlen := 900;
  elsif p_robot = 'cobranca' then
    allowed := array['nome', 'valor', 'vencimento', 'link', 'data_suspensao', 'valor_com_desconto', 'desconto', 'meses'];
    minlen := 10; maxlen := 1000;
  elsif p_robot = 'pos_consulta' then
    allowed := array['nome', 'link']; minlen := 10; maxlen := 900;
  end if;

  if p_robot in ('followup', 'cobranca', 'pos_consulta') and jsonb_typeof(p_payload -> 'texts') = 'object' then
    for k, body in select e.key, e.value from jsonb_each_text(p_payload -> 'texts') e loop
      body := btrim(body);
      if char_length(body) < minlen or char_length(body) > maxlen then
        raise exception 'robot_text_length' using errcode = '22023';
      end if;
      for v in select m[1] from regexp_matches(body, '\{\{([^}]*)\}\}', 'g') m loop
        if not (v = any (allowed)) then
          raise exception 'robot_text_unknown_variable' using errcode = '22023';
        end if;
      end loop;
      if p_robot = 'followup' then
        v_kind := split_part(k, '.', 1); stp := nullif(split_part(k, '.', 2), '')::integer;
        select t.body into d from private.eva_followup_templates t
          where t.empresa_id is null and t.touch_kind = v_kind and t.step_no = stp;
        if d is null then raise exception 'robot_text_unknown_key' using errcode = '22023'; end if;
        if d = body then
          delete from private.eva_followup_templates where empresa_id = p_empresa and touch_kind = v_kind and step_no = stp;
        else
          insert into private.eva_followup_templates (empresa_id, touch_kind, step_no, body, active)
          values (p_empresa, v_kind, stp, body, true)
          on conflict (empresa_id, touch_kind, step_no)
          do update set body = excluded.body, active = true, updated_at = now();
        end if;
      elsif p_robot = 'cobranca' then
        select t.body into d from private.eva_billing_message_templates t
          where t.empresa_id is null and t.template_key = k;
        if d is null then raise exception 'robot_text_unknown_key' using errcode = '22023'; end if;
        if d = body then
          delete from private.eva_billing_message_templates where empresa_id = p_empresa and template_key = k;
        else
          insert into private.eva_billing_message_templates (empresa_id, template_key, body)
          values (p_empresa, k, body)
          on conflict (empresa_id, template_key) do update set body = excluded.body, updated_at = now();
        end if;
      else
        select t.body into d from private.eva_postconsult_templates t
          where t.empresa_id is null and t.kind = k;
        if d is null then raise exception 'robot_text_unknown_key' using errcode = '22023'; end if;
        if d = body then
          delete from private.eva_postconsult_templates where empresa_id = p_empresa and kind = k;
        else
          insert into private.eva_postconsult_templates (empresa_id, kind, body)
          values (p_empresa, k, body)
          on conflict (empresa_id, kind) do update set body = excluded.body, updated_at = now();
        end if;
      end if;
    end loop;
  end if;

  if jsonb_typeof(st) = 'object' and p_robot in ('followup', 'cobranca') then
    s_start := nullif(st ->> 'business_start', '')::time;
    s_end := nullif(st ->> 'business_end', '')::time;
    s_chip := nullif(st ->> 'max_per_chip_day', '')::integer;
    s_touch := nullif(st ->> 'max_touches', '')::integer;
    if (s_start is not null and s_start < time '08:00') or (s_end is not null and s_end > time '20:00')
       or (s_start is not null and s_end is not null and s_start >= s_end) then
      raise exception 'robot_window_8_20' using errcode = '22023';
    end if;
    if p_robot = 'followup' then
      insert into private.eva_followup_settings (empresa_id) values (p_empresa) on conflict do nothing;
      update private.eva_followup_settings
         set business_start = coalesce(s_start, business_start),
             business_end = coalesce(s_end, business_end),
             max_per_chip_day = coalesce(s_chip, max_per_chip_day),
             max_touches = coalesce(s_touch, max_touches),
             updated_at = now()
       where empresa_id = p_empresa;
    else
      insert into private.eva_billing_dunning_settings (empresa_id) values (p_empresa) on conflict do nothing;
      update private.eva_billing_dunning_settings
         set send_start_hour = coalesce(extract(hour from s_start)::integer, send_start_hour),
             send_end_hour = coalesce(extract(hour from s_end)::integer, send_end_hour),
             max_per_chip_day = coalesce(s_chip, max_per_chip_day),
             updated_at = now()
       where empresa_id = p_empresa;
    end if;
  end if;

  perform private.eva_robot_runtime_apply(p_empresa, p_robot, p_payload -> 'runtime');
end $$;
revoke all on function private.eva_robot_apply(uuid, text, jsonb) from public, anon, authenticated, service_role;

-- ── RPCs da Diretoria ────────────────────────────────────────────────────────────────────
create function public.eva_robot_get(p_empresa uuid, p_robot text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if not private.eva_robot_valid(p_robot) then raise exception 'robot_unknown' using errcode = '22023'; end if;
  return jsonb_build_object(
    'robot', p_robot,
    'enabled', private.eva_robot_enabled(p_empresa, p_robot),
    'texts', private.eva_robot_texts(p_empresa, p_robot),
    'settings', private.eva_robot_settings(p_empresa, p_robot),
    'runtime', private.eva_robot_runtime_get(p_empresa, p_robot),
    'versions', coalesce((select jsonb_agg(jsonb_build_object('version', v.version, 'note', v.note,
        'created_at', v.created_at) order by v.version desc)
      from (select * from private.eva_robot_versions x
             where x.empresa_id = p_empresa and x.subject_key = p_robot
             order by x.version desc limit 20) v), '[]'::jsonb));
end $$;

create function public.eva_robot_save(p_empresa uuid, p_robot text, p_payload jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v integer;
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if not private.eva_robot_valid(p_robot) then raise exception 'robot_unknown' using errcode = '22023'; end if;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'robot_payload_invalid' using errcode = '22023';
  end if;
  if not exists (select 1 from private.eva_robot_versions x where x.empresa_id = p_empresa and x.subject_key = p_robot) then
    perform private.eva_robot_record(p_empresa, p_robot, private.eva_robot_snapshot(p_empresa, p_robot), 'Texto original');
  end if;
  perform private.eva_robot_apply(p_empresa, p_robot, p_payload);
  v := private.eva_robot_record(p_empresa, p_robot, private.eva_robot_snapshot(p_empresa, p_robot), p_note);
  return jsonb_build_object('ok', true, 'version', v, 'externalEffects', false);
end $$;

create function public.eva_robot_restore(p_empresa uuid, p_robot text, p_version integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare pl jsonb; v integer;
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if not private.eva_robot_valid(p_robot) then raise exception 'robot_unknown' using errcode = '22023'; end if;
  select x.payload into pl from private.eva_robot_versions x
   where x.empresa_id = p_empresa and x.subject_key = p_robot and x.version = p_version;
  if pl is null then raise exception 'robot_version_not_found' using errcode = 'P0002'; end if;
  perform private.eva_robot_apply(p_empresa, p_robot, pl);
  v := private.eva_robot_record(p_empresa, p_robot, private.eva_robot_snapshot(p_empresa, p_robot),
                                'Voltou para a versão ' || p_version);
  return jsonb_build_object('ok', true, 'version', v, 'externalEffects', false);
end $$;

-- Modelo de IA, teto de tokens e voz de um agente real (agent:<id>) ou robô.
create function public.eva_robot_runtime_save(p_empresa uuid, p_subject text, p_runtime jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if p_subject like 'agent:%' then
    if not exists (select 1 from public.agents a
                    where a.id::text = substr(p_subject, 7) and coalesce(a.empresa_id, p_empresa) = p_empresa) then
      raise exception 'agent_not_found' using errcode = 'P0002';
    end if;
  elsif not private.eva_robot_valid(p_subject) then
    raise exception 'robot_unknown' using errcode = '22023';
  end if;
  perform private.eva_robot_runtime_apply(p_empresa, p_subject, p_runtime);
  return jsonb_build_object('ok', true, 'runtime', private.eva_robot_runtime_get(p_empresa, p_subject),
                            'externalEffects', false);
end $$;

-- Agentes reais: o editor da F13 grava o texto em agents.prompt_compiled; aqui só se registra a versão.
create function public.eva_agent_prompt_snapshot(p_empresa uuid, p_agent uuid, p_prompt text,
  p_previous text default null, p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v integer; k text := 'agent:' || p_agent::text;
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if not exists (select 1 from public.agents a where a.id = p_agent and coalesce(a.empresa_id, p_empresa) = p_empresa) then
    raise exception 'agent_not_found' using errcode = 'P0002';
  end if;
  if p_prompt is null or char_length(p_prompt) > 20000 then
    raise exception 'robot_text_length' using errcode = '22023';
  end if;
  if p_previous is not null
     and not exists (select 1 from private.eva_robot_versions x where x.empresa_id = p_empresa and x.subject_key = k) then
    perform private.eva_robot_record(p_empresa, k, jsonb_build_object('prompt', p_previous), 'Texto original');
  end if;
  v := private.eva_robot_record(p_empresa, k, jsonb_build_object('prompt', p_prompt), p_note);
  return jsonb_build_object('ok', true, 'version', v, 'externalEffects', false);
end $$;

create function public.eva_agent_prompt_restore(p_empresa uuid, p_agent uuid, p_version integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare pl jsonb; v integer; k text := 'agent:' || p_agent::text;
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if not exists (select 1 from public.agents a where a.id = p_agent and coalesce(a.empresa_id, p_empresa) = p_empresa) then
    raise exception 'agent_not_found' using errcode = 'P0002';
  end if;
  select x.payload into pl from private.eva_robot_versions x
   where x.empresa_id = p_empresa and x.subject_key = k and x.version = p_version;
  if pl is null or pl ->> 'prompt' is null then raise exception 'robot_version_not_found' using errcode = 'P0002'; end if;
  update public.agents set prompt_compiled = pl ->> 'prompt', custom_prompt_enabled = true where id = p_agent;
  v := private.eva_robot_record(p_empresa, k, pl, 'Voltou para a versão ' || p_version);
  return jsonb_build_object('ok', true, 'version', v, 'externalEffects', false);
end $$;

create function public.eva_agent_versions(p_empresa uuid, p_agent uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare k text := 'agent:' || p_agent::text;
begin
  perform private.eva_patient_principal_assert(p_empresa);
  return jsonb_build_object(
    'runtime', private.eva_robot_runtime_get(p_empresa, k),
    'versions', coalesce((select jsonb_agg(jsonb_build_object('version', v.version, 'note', v.note,
        'created_at', v.created_at) order by v.version desc)
      from (select * from private.eva_robot_versions x
             where x.empresa_id = p_empresa and x.subject_key = k
             order by x.version desc limit 20) v), '[]'::jsonb));
end $$;

-- Cartões: ligado/desligado real e números de hoje (dia de São Paulo).
create function public.eva_agentes_unificados_overview(p_empresa uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_day timestamptz := (now() at time zone 'America/Sao_Paulo')::date::timestamp at time zone 'America/Sao_Paulo';
  v_brl numeric := coalesce((select s.usd_brl from public.eva_cost_settings s where s.empresa_id = p_empresa), 5.50);
  v_robots jsonb;
  v_agents jsonb;
begin
  perform private.eva_patient_principal_assert(p_empresa);
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', r.k,
      'enabled', private.eva_robot_enabled(p_empresa, r.k),
      'sent_today', r.sent, 'conversations_today', r.convs, 'extra_today', r.extra,
      'runtime', private.eva_robot_runtime_get(p_empresa, r.k)) order by r.ord), '[]'::jsonb)
    into v_robots
    from (values
      (1, 'followup',
        (select count(*) from private.eva_followup_touches t where t.empresa_id = p_empresa and t.status = 'SENT' and t.finished_at >= v_day),
        (select count(distinct t.conversation_id) from private.eva_followup_touches t where t.empresa_id = p_empresa and t.status = 'SENT' and t.finished_at >= v_day),
        null::bigint),
      (2, 'cobranca',
        (select count(*) from private.eva_billing_dunning_messages m where m.empresa_id = p_empresa and m.status = 'SENT' and m.sent_at >= v_day),
        (select count(distinct m.conversation_id) from private.eva_billing_dunning_messages m where m.empresa_id = p_empresa and m.status = 'SENT' and m.sent_at >= v_day),
        null::bigint),
      (3, 'pos_consulta',
        (select count(*) from private.eva_postconsult_touches t where t.empresa_id = p_empresa and t.status = 'SENT' and t.finished_at >= v_day),
        (select count(distinct t.conversation_id) from private.eva_postconsult_touches t where t.empresa_id = p_empresa and t.status = 'SENT' and t.finished_at >= v_day),
        null::bigint),
      (4, 'conciliacao', null::bigint, null::bigint,
        (select count(*) from public.eva_data_quality_issues q where q.empresa_id = p_empresa and q.status = 'OPEN'
            and q.issue_code in (select c.code from private.eva_finance_daily_reconciliation_codes() c))),
      (5, 'humano_b2b',
        (select count(*) from public.ai_sales_events e where e.empresa_id = p_empresa and e.event_type = 'human_transfer' and e.occurred_at >= v_day),
        (select count(distinct e.conversation_id) from public.ai_sales_events e where e.empresa_id = p_empresa and e.event_type = 'human_transfer' and e.occurred_at >= v_day),
        null::bigint)
    ) as r(ord, k, sent, convs, extra);

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', a.id,
      'conversations_today', (select count(*) from public.conversations c where c.agent_id = a.id and c.last_message_at >= v_day),
      'sales_today', (select count(*) from public.ai_sales_events e where e.agent_id = a.id and e.event_type = 'sale_won' and e.occurred_at >= v_day),
      'ai_cost_cents_today', (select round(coalesce(sum(u.estimated_cost_usd), 0) * v_brl * 100)::bigint
                               from public.ai_llm_usage u where u.agent_id = a.id and u.occurred_at >= v_day),
      'runtime', private.eva_robot_runtime_get(p_empresa, 'agent:' || a.id::text))), '[]'::jsonb)
    into v_agents
    from public.agents a where a.empresa_id = p_empresa and a.status <> 'inactive';

  return jsonb_build_object('robots', v_robots, 'agents', v_agents,
    'voice_flag', private.eva_chips_flag(p_empresa, 'eva.agentes_voz_resposta'),
    'generated_at', now());
end $$;

revoke all on function public.eva_robot_get(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_robot_get(uuid, text) to authenticated;
revoke all on function public.eva_robot_save(uuid, text, jsonb, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_robot_save(uuid, text, jsonb, text) to authenticated;
revoke all on function public.eva_robot_restore(uuid, text, integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_robot_restore(uuid, text, integer) to authenticated;
revoke all on function public.eva_robot_runtime_save(uuid, text, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_robot_runtime_save(uuid, text, jsonb) to authenticated;
revoke all on function public.eva_agent_prompt_snapshot(uuid, uuid, text, text, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_agent_prompt_snapshot(uuid, uuid, text, text, text) to authenticated;
revoke all on function public.eva_agent_prompt_restore(uuid, uuid, integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_agent_prompt_restore(uuid, uuid, integer) to authenticated;
revoke all on function public.eva_agent_versions(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_agent_versions(uuid, uuid) to authenticated;
revoke all on function public.eva_agentes_unificados_overview(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_agentes_unificados_overview(uuid) to authenticated;
revoke all on function public.eva_postconsult_candidates(integer) from public, anon, authenticated;
grant execute on function public.eva_postconsult_candidates(integer) to service_role;

commit;
