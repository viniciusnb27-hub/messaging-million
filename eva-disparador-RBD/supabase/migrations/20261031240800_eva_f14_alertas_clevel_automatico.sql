-- Trem 47 F14 (forward-fix): alertas do C-level para TODOS os C-level da empresa (telefone confirmado)
-- + extras da tela, e chip escolhido na hora do envio com troca automática (mesma regra do OTP).
-- dono: Ederson (Diretoria) liga e desliga eva.alertas_clevel_whatsapp (flag criada em 20261031238500, segue desligada).
-- Aditiva: coluna nova, funções novas e create or replace das que mudam. Nada envia aqui.
begin;

alter table private.eva_clevel_alert_settings
  add column if not exists empresa_id uuid references public.crm_empresas(id) on delete set null;

-- Revisão do trem 49: o número extra pertence a uma empresa (a dos alertas quando foi cadastrado) e só
-- recebe alerta dessa empresa.
alter table private.eva_clevel_alert_recipients
  add column if not exists empresa_id uuid references public.crm_empresas(id) on delete cascade;

-- Empresa dos alertas: a escolhida na tela, senão a do chip preferido, senão a do titular (mesma
-- ordem do ciclo).
-- SECURITY DEFINER (justificativa): lê tabelas private; fica em private, sem GRANT, só chamada pelas funções abaixo.
create or replace function private.eva_clevel_alert_empresa()
returns uuid language plpgsql stable security definer set search_path = '' as $$
declare s private.eva_clevel_alert_settings; v_empresa uuid;
begin
  select * into s from private.eva_clevel_alert_settings where singleton;
  v_empresa := s.empresa_id;
  if v_empresa is null and s.device_id is not null then
    select a.empresa_id into v_empresa from public.device_empresa_assignments a
     where a.device_id = s.device_id and a.released_at is null order by a.assigned_at desc nulls last limit 1;
  end if;
  if v_empresa is null then
    select m.empresa_id into v_empresa from private.eva_c_level_owner o
      join public.crm_empresa_members m on m.user_id = o.user_id and m.active
     where o.singleton and o.active limit 1;
  end if;
  return v_empresa;
end $$;
revoke all on function private.eva_clevel_alert_empresa() from public, anon, authenticated, service_role;

-- Extras que já existem ficam com a empresa atual dos alertas.
update private.eva_clevel_alert_recipients set empresa_id = private.eva_clevel_alert_empresa()
 where empresa_id is null;

-- Quem pediu para sair (SAIR/opt-out, supressão, preferência opted_out, blacklist da empresa ou bloqueio
-- global) não recebe alerta. Mesmas fontes de private.eva_whatsapp_transactional_decide.
-- SECURITY DEFINER (justificativa): lê supressões, preferências, blacklist e bloqueios (tabelas private e de
-- várias áreas); fica em private, sem GRANT, só chamada pelas funções abaixo.
create or replace function private.eva_clevel_alert_destination_opted_out(p_empresa uuid, p_phone text)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  v_digits text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_hash text;
  v_hash_optout text;
  v_variants text[];
begin
  if p_empresa is null or v_digits = '' then return true; end if;
  begin
    v_hash := private.eva_whatsapp_destination_hash(v_digits);
    v_variants := private.eva_whatsapp_destination_variants(v_digits);
  exception when sqlstate '22023' then
    -- Número fora do Brasil: confere a forma crua (sem a regra do nono dígito).
    v_hash := encode(extensions.digest(v_digits, 'sha256'), 'hex');
    v_variants := array[v_digits, '+' || v_digits, v_digits || '@s.whatsapp.net'];
  end;
  v_variants := coalesce(v_variants, array[v_digits]);
  v_hash_optout := encode(extensions.digest(private.eva_br_mobile_ninth_digit(
    case when char_length(v_digits) in (10, 11) then '55' || v_digits else v_digits end), 'sha256'), 'hex');
  return exists (
    select 1 from public.crm_contact_suppressions suppression
     where suppression.empresa_id = p_empresa and suppression.active
       and suppression.channel in ('all', 'whatsapp')
       and (suppression.destination_hash in (v_hash, v_hash_optout)
         or suppression.lead_id in (
           select identity.lead_id from public.crm_lead_identities identity
            where identity.empresa_id = p_empresa and identity.kind = 'phone'
              and identity.canonical_value = any (v_variants)))
  ) or exists (
    select 1 from public.crm_contact_preferences preference
      join public.crm_lead_identities identity
        on identity.lead_id = preference.lead_id and identity.empresa_id = preference.empresa_id
     where preference.empresa_id = p_empresa and preference.channel = 'whatsapp'
       and preference.preference = 'opted_out'
       and identity.kind = 'phone' and identity.canonical_value = any (v_variants)
  ) or exists (
    select 1 from public.blacklist entry
     where regexp_replace(entry.phone, '\D', '', 'g') = any (v_variants)
       and (entry.device_id in (select a.device_id from public.device_empresa_assignments a
                                 where a.empresa_id = p_empresa and a.released_at is null)
         or (entry.device_id is null and entry.user_id in (
           select member.user_id from public.crm_empresa_members member
            where member.empresa_id = p_empresa)))
  ) or exists (
    select 1 from private.crm_global_contact_blocks g
     where g.active and g.channel = 'whatsapp'
       and g.contact_key in (select encode(extensions.digest(v, 'sha256'), 'hex') from unnest(v_variants) v)
  );
end $$;
revoke all on function private.eva_clevel_alert_destination_opted_out(uuid, text) from public, anon, authenticated, service_role;

-- Destinatários de uma empresa: C-level ativos da empresa com telefone confirmado no login, mais os
-- extras ativos DESSA empresa. Quem pediu para sair fica de fora. Um número aparece uma vez.
-- SECURITY DEFINER (justificativa): lê auth.users (telefone confirmado) e tabelas private; fica em private, sem GRANT, só chamada pelas funções abaixo.
create or replace function private.eva_clevel_alert_recipient_phones(p_empresa uuid)
returns table (phone text, label text, source text)
language sql stable security definer set search_path = '' as $$
  select distinct on (r.phone) r.phone, r.label, r.source from (
    select regexp_replace(coalesce(u.phone, ''), '\D', '', 'g') as phone,
           coalesce(pr.name, 'C-level') as label, 'auto'::text as source, 0 as ord
      from public.crm_empresa_members m
      join auth.users u on u.id = m.user_id
      join public.user_roles ur on ur.user_id = m.user_id and ur.role::text = 'c_level'
      left join public.profiles pr on pr.id = m.user_id
     where m.empresa_id = p_empresa and m.active
       and u.phone_confirmed_at is not null and u.deleted_at is null
       and (u.banned_until is null or u.banned_until <= now())
    union all
    select x.phone, x.label, 'extra'::text, 1
      from private.eva_clevel_alert_recipients x where x.active and x.empresa_id = p_empresa
  ) r
  where r.phone ~ '^\d{12,13}$'
    and not private.eva_clevel_alert_destination_opted_out(p_empresa, r.phone)
  order by r.phone, r.ord
$$;
revoke all on function private.eva_clevel_alert_recipient_phones(uuid) from public, anon, authenticated, service_role;

-- Mesmo contrato de 20261031238500; o extra novo nasce com a empresa atual dos alertas.
-- SECURITY DEFINER (justificativa): grava tabela private; confere o C-level titular; GRANT só para authenticated.
create or replace function public.eva_clevel_alert_recipient_save(
  p_id uuid, p_label text, p_phone text, p_active boolean default true) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'); v_id uuid;
  v_empresa uuid;
begin
  perform private.eva_f14_assert_owner();
  if v_phone !~ '^\d{12,13}$' then
    raise exception 'Número inválido. Use DDI+DDD+número, por exemplo 5511999998888.'
      using errcode = '22023', hint = 'numero_invalido';
  end if;
  if p_label is null or char_length(btrim(p_label)) < 2 then
    raise exception 'Informe um nome.' using errcode = '22023', hint = 'nome_obrigatorio';
  end if;
  v_empresa := private.eva_clevel_alert_empresa();
  if p_id is null then
    if (select count(*) from private.eva_clevel_alert_recipients) >= 10 then
      raise exception 'Limite de 10 números.' using errcode = '22023', hint = 'limite_numeros';
    end if;
    insert into private.eva_clevel_alert_recipients(label, phone, active, created_by, empresa_id)
    values (btrim(p_label), v_phone, coalesce(p_active, true), auth.uid(), v_empresa) returning id into v_id;
  else
    update private.eva_clevel_alert_recipients
       set label = btrim(p_label), phone = v_phone, active = coalesce(p_active, true), updated_at = now(),
           empresa_id = coalesce(empresa_id, v_empresa)
     where id = p_id returning id into v_id;
    if v_id is null then
      raise exception 'Número não encontrado.' using errcode = 'P0002', hint = 'numero_nao_encontrado';
    end if;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;
revoke all on function public.eva_clevel_alert_recipient_save(uuid, text, text, boolean) from public, anon, service_role;
grant execute on function public.eva_clevel_alert_recipient_save(uuid, text, text, boolean) to authenticated;

-- SECURITY DEFINER (justificativa): lê tabelas private; confere o C-level titular (eva_f14_assert_owner); GRANT só para authenticated.
create or replace function public.eva_clevel_alert_config() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s private.eva_clevel_alert_settings; v_empresa uuid;
begin
  perform private.eva_f14_assert_owner();
  select * into s from private.eva_clevel_alert_settings where singleton;
  v_empresa := s.empresa_id;
  if v_empresa is null then
    select m.empresa_id into v_empresa from private.eva_c_level_owner o
      join public.crm_empresa_members m on m.user_id = o.user_id and m.active
     where o.singleton and o.active limit 1;
  end if;
  return jsonb_build_object(
    'enabled', coalesce((select d.enabled from private.eva_feature_flag_defaults d
                          where d.flag_key = 'eva.alertas_clevel_whatsapp'), false),
    'flag', 'eva.alertas_clevel_whatsapp',
    'empresaId', v_empresa,
    'deviceId', s.device_id,
    'windowStart', to_char(coalesce(s.window_start, time '07:00'), 'HH24:MI'),
    'windowEnd', to_char(coalesce(s.window_end, time '22:00'), 'HH24:MI'),
    'cooldownMinutes', coalesce(s.cooldown_minutes, 60),
    'autoRecipients', coalesce((select jsonb_agg(jsonb_build_object('label', x.label, 'phone', x.phone) order by x.label)
        from private.eva_clevel_alert_recipient_phones(v_empresa) x where x.source = 'auto'), '[]'::jsonb),
    'recipients', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'label', r.label,
        'phone', r.phone, 'active', r.active) order by r.created_at) from private.eva_clevel_alert_recipients r), '[]'::jsonb),
    'devices', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name,
        'status', d.status::text) order by d.name) from public.devices d), '[]'::jsonb));
end $$;

-- SECURITY DEFINER (justificativa): grava tabela private; confere o C-level titular; GRANT só para authenticated.
create or replace function public.eva_clevel_alert_settings_save(
  p_device_id uuid, p_empresa uuid, p_window_start time, p_window_end time, p_cooldown_minutes integer) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform private.eva_f14_assert_owner();
  if p_window_start is null or p_window_end is null or p_window_start >= p_window_end
     or p_cooldown_minutes is null or p_cooldown_minutes not between 5 and 1440 then
    raise exception 'Horário ou intervalo inválido.' using errcode = '22023', hint = 'config_invalida';
  end if;
  if p_empresa is null or not exists (select 1 from public.crm_empresas e where e.id = p_empresa) then
    raise exception 'Escolha a empresa.' using errcode = '22023', hint = 'empresa_invalida';
  end if;
  -- O chip é opcional (preferido): sem ele, qualquer chip conectado da empresa envia.
  if p_device_id is not null and not exists (select 1 from public.devices where id = p_device_id) then
    raise exception 'Chip não encontrado.' using errcode = 'P0002', hint = 'chip_nao_encontrado';
  end if;
  insert into private.eva_clevel_alert_settings(singleton, device_id, empresa_id, window_start, window_end,
    cooldown_minutes, updated_by)
  values (true, p_device_id, p_empresa, p_window_start, p_window_end, p_cooldown_minutes, auth.uid())
  on conflict (singleton) do update set device_id = excluded.device_id, empresa_id = excluded.empresa_id,
    window_start = excluded.window_start, window_end = excluded.window_end,
    cooldown_minutes = excluded.cooldown_minutes, updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

-- Remove um número extra (os automáticos saem pelo cadastro do usuário, não por aqui).
-- SECURITY DEFINER (justificativa): apaga extra em tabela private; confere o C-level titular; GRANT só para authenticated.
create function public.eva_clevel_alert_recipient_remove(p_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare v_n integer;
begin
  perform private.eva_f14_assert_owner();
  delete from private.eva_clevel_alert_recipients where id = p_id;
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'removed', v_n);
end $$;

revoke all on function public.eva_clevel_alert_config() from public, anon, service_role;
grant execute on function public.eva_clevel_alert_config() to authenticated;
revoke all on function public.eva_clevel_alert_settings_save(uuid, uuid, time, time, integer) from public, anon, service_role;
revoke all on function public.eva_clevel_alert_recipient_remove(uuid) from public, anon, service_role;
grant execute on function public.eva_clevel_alert_settings_save(uuid, uuid, time, time, integer) to authenticated;
grant execute on function public.eva_clevel_alert_recipient_remove(uuid) to authenticated;
-- A versão antiga (sem empresa) fica como invólucro da nova: a tela em cache durante o deploy continua
-- salvando, com a empresa atual dos alertas (eva_clevel_alert_empresa) como valor padrão.
-- SECURITY DEFINER (justificativa): lê a empresa dos alertas em tabela private; confere o C-level titular
-- (a nova confere de novo); GRANT só para authenticated, como antes.
create or replace function public.eva_clevel_alert_settings_save(
  p_device_id uuid, p_window_start time, p_window_end time, p_cooldown_minutes integer) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform private.eva_f14_assert_owner();
  return public.eva_clevel_alert_settings_save(p_device_id, private.eva_clevel_alert_empresa(),
    p_window_start, p_window_end, p_cooldown_minutes);
end $$;
revoke all on function public.eva_clevel_alert_settings_save(uuid, time, time, integer) from public, anon, service_role;
grant execute on function public.eva_clevel_alert_settings_save(uuid, time, time, integer) to authenticated;

-- SECURITY DEFINER (justificativa): lê sinais de saúde e grava a fila em tabelas private; recusa tudo que não for service_role (o agendador); EXECUTE só service_role.
create or replace function public.eva_clevel_alert_cycle(p_at timestamptz default now()) returns jsonb
language plpgsql volatile security definer set search_path = '' set statement_timeout = '10s' as $$
declare
  v_enabled boolean;
  s private.eva_clevel_alert_settings;
  v_signals jsonb;
  v_active jsonb := '[]'::jsonb;
  v_item jsonb;
  v_keys text[] := '{}';
  v_notify jsonb := '[]'::jsonb;
  v_state private.eva_clevel_alert_state;
  v_local time := (p_at at time zone 'America/Sao_Paulo')::time;
  v_in_window boolean;
  v_cooldown interval;
  v_recipients jsonb;
  v_can_send boolean;
  v_recon integer;
  v_stuck integer;
  v_none boolean;
  v_empresa uuid;
  v_text text;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  select coalesce(d.enabled, false) into v_enabled from private.eva_feature_flag_defaults d
   where d.flag_key = 'eva.alertas_clevel_whatsapp';
  v_enabled := coalesce(v_enabled, false);
  select * into s from private.eva_clevel_alert_settings where singleton;
  v_in_window := v_local >= coalesce(s.window_start, time '07:00') and v_local < coalesce(s.window_end, time '22:00');
  v_cooldown := make_interval(mins => coalesce(s.cooldown_minutes, 60));
  -- Empresa dos alertas: a escolhida na tela, senão a do chip preferido, senão a do titular.
  v_empresa := s.empresa_id;
  if v_empresa is null and s.device_id is not null then
    select a.empresa_id into v_empresa from public.device_empresa_assignments a
     where a.device_id = s.device_id and a.released_at is null order by a.assigned_at desc nulls last limit 1;
  end if;
  if v_empresa is null then
    select m.empresa_id into v_empresa from private.eva_c_level_owner o
      join public.crm_empresa_members m on m.user_id = o.user_id and m.active
     where o.singleton and o.active limit 1;
  end if;
  -- Destinatários: todos os C-level da empresa com telefone confirmado + os extras ativos.
  select coalesce(jsonb_agg(jsonb_build_object('phone', x.phone)), '[]'::jsonb)
    into v_recipients from private.eva_clevel_alert_recipient_phones(v_empresa) x;
  -- O chip é escolhido na hora do envio (pegar), com troca automática se cair.
  v_can_send := v_enabled and v_empresa is not null
    and jsonb_array_length(v_recipients) > 0;

  -- Sinais: saúde (Asaas parado, fila travada, erro em massa), chip caiu, divergência, externos.
  v_signals := private.eva_system_health_signals();
  v_none := exists (select 1 from jsonb_array_elements(coalesce(v_signals -> 'critical', '[]'::jsonb)) c
                     where c ->> 'key' = 'chips:none_connected');
  select coalesce(jsonb_agg(jsonb_build_object('key', c ->> 'key', 'label', c ->> 'label')), '[]'::jsonb)
    into v_active from jsonb_array_elements(coalesce(v_signals -> 'critical', '[]'::jsonb)) c
   where (c ->> 'key') ~ '^(queue:|asaas_webhook:|chips:|edge_5xx:)';
  if not v_none then
    v_active := v_active || coalesce((select jsonb_agg(jsonb_build_object(
        'key', 'chip:' || (d ->> 'id'), 'label', 'Chip ' || coalesce(d ->> 'name', '?') || ' caiu (desconectado)'))
      from jsonb_array_elements(coalesce(v_signals #> '{chips,devices}', '[]'::jsonb)) d
      where (d ->> 'id') ~ '^[0-9a-f-]{36}$'), '[]'::jsonb);
  end if;
  select count(*) into v_recon from public.eva_data_quality_issues q
   where q.status = 'OPEN' and q.entity_type in ('finance.daily_reconciliation', 'finance.asaas_reconciliation')
     and q.detected_at >= p_at - interval '3 days';
  if v_recon > 0 then
    v_active := v_active || jsonb_build_array(jsonb_build_object('key', 'recon:asaas_divergencia',
      'label', 'Conciliação com o Asaas com ' || v_recon || ' divergência(s) aberta(s)'));
  end if;
  -- Cobrança travada (F1 grava a issue cobranca_travada e o evento cobranca.travada).
  select count(*) into v_stuck from public.eva_data_quality_issues q
   where q.status = 'OPEN' and q.issue_code = 'cobranca_travada';
  if v_stuck > 0 then
    v_active := v_active || jsonb_build_array(jsonb_build_object('key', 'billing:cobranca_travada',
      'label', 'Cobrança travada: ' || v_stuck || ' item(ns) parado(s) na cobrança'));
  end if;
  v_active := v_active || coalesce((select jsonb_agg(jsonb_build_object('key', x.alert_key, 'label', x.label))
    from private.eva_clevel_alert_raised x where x.resolved_at is null), '[]'::jsonb);

  for v_item in select * from jsonb_array_elements(v_active) loop
    v_keys := v_keys || (v_item ->> 'key');
    select * into v_state from private.eva_clevel_alert_state where alert_key = v_item ->> 'key' for update;
    if not found then
      insert into private.eva_clevel_alert_state(alert_key, status, label, changed_at)
      values (v_item ->> 'key', 'critical', v_item ->> 'label', p_at) returning * into v_state;
    elsif v_state.status <> 'critical' then
      update private.eva_clevel_alert_state set status = 'critical', label = v_item ->> 'label',
        changed_at = p_at, last_notified_at = null where alert_key = v_state.alert_key returning * into v_state;
    else
      update private.eva_clevel_alert_state set label = v_item ->> 'label'
       where alert_key = v_state.alert_key returning * into v_state;
    end if;
    -- Fora do horário o item fica pendente e sai quando a janela abrir.
    if v_can_send and v_in_window
       and (v_state.last_notified_at is null or v_state.last_notified_at < p_at - v_cooldown) then
      update private.eva_clevel_alert_state set last_notified_at = p_at where alert_key = v_state.alert_key;
      v_notify := v_notify || jsonb_build_object('key', v_state.alert_key, 'status', 'critical',
        'label', v_state.label, 'since', v_state.changed_at);
    end if;
  end loop;

  for v_state in
    update private.eva_clevel_alert_state set status = 'ok', changed_at = p_at
     where status = 'critical' and not (alert_key = any(v_keys)) returning *
  loop
    if v_can_send and v_in_window and v_state.last_notified_at is not null
       and v_state.alert_key not like 'spend:%' then
      v_notify := v_notify || jsonb_build_object('key', v_state.alert_key, 'status', 'recovered',
        'label', v_state.label, 'since', p_at);
    end if;
  end loop;
  delete from private.eva_clevel_alert_state where status = 'ok' and changed_at < p_at - interval '30 days';
  delete from private.eva_clevel_alert_raised where resolved_at < p_at - interval '30 days';

  -- Enfileira uma mensagem por número ativo; o worker da F7 envia e marca.
  if jsonb_array_length(v_notify) > 0 then
    select 'EVA · alerta crítico' || chr(10) || string_agg(
        case n ->> 'status' when 'critical' then 'CRÍTICO: ' else 'Normalizado: ' end || (n ->> 'label'),
        chr(10)) || chr(10) || 'Painel: /sistema/saude'
      into v_text from jsonb_array_elements(v_notify) n;
    insert into private.eva_sistema_alertas_whatsapp(empresa_id, device_id, destino, texto)
    select v_empresa, null::uuid, r ->> 'phone', left(v_text, 1000)
      from jsonb_array_elements(v_recipients) r;
  end if;

  return jsonb_build_object('enabled', v_enabled, 'canSend', v_can_send, 'inWindow', v_in_window,
    'queued', case when jsonb_array_length(v_notify) > 0 then jsonb_array_length(v_recipients) else 0 end,
    'notify', v_notify, 'critical', jsonb_array_length(v_active));
end $$;
revoke all on function public.eva_clevel_alert_cycle(timestamptz) from public, anon, authenticated;
grant execute on function public.eva_clevel_alert_cycle(timestamptz) to service_role;

-- pegar: o chip sai da seleção do OTP (preferido -> saudável do roteador -> qualquer conectado da
-- empresa), escolhido AGORA para trocar sozinho se o anterior caiu.
-- SECURITY DEFINER (justificativa): reserva linhas da fila private e lê chips; recusa tudo que não for service_role (worker eva-whatsapp-avisos); EXECUTE só service_role.
create or replace function public.eva_sistema_alertas_whatsapp_pegar(p_limit integer default 20)
returns table (id uuid, empresa_id uuid, destino text, texto text, device_id uuid)
language plpgsql volatile security definer set search_path = '' as $$
declare v_pref uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  select s.device_id into v_pref from private.eva_clevel_alert_settings s where s.singleton;
  return query
  with pick as (
    select q.id from private.eva_sistema_alertas_whatsapp q
     where q.status = 'pendente' or (q.status = 'reservado' and q.reservado_em < now() - interval '15 minutes')
     order by q.created_at
     limit greatest(1, least(coalesce(p_limit, 20), 50))
     for update skip locked),
  taken as (
    update private.eva_sistema_alertas_whatsapp q
       set status = 'reservado', reservado_em = now(), updated_at = now()
      from pick where q.id = pick.id
    returning q.id, q.empresa_id, q.destino, q.texto)
  select t.id, t.empresa_id, t.destino, t.texto,
         coalesce(
           (select d.id from public.devices d
              join public.device_empresa_assignments a on a.device_id = d.id and a.empresa_id = t.empresa_id and a.released_at is null
             where d.id = private.eva_chip_router_otp_device(t.empresa_id, v_pref) and d.status = 'connected'),
           (select d.id from public.devices d
              join public.device_empresa_assignments a on a.device_id = d.id and a.empresa_id = t.empresa_id and a.released_at is null
             where d.status = 'connected' and (d.circuit_open_until is null or d.circuit_open_until <= now())
             order by (d.id = v_pref) desc nulls last, coalesce(d.failure_streak, 0), d.id limit 1)
         )
    from taken t;
end $$;
revoke all on function public.eva_sistema_alertas_whatsapp_pegar(integer) from public, anon, authenticated;
grant execute on function public.eva_sistema_alertas_whatsapp_pegar(integer) to service_role;

commit;
