-- WhatsApp: o C-Level cria e renova escopos de resposta e a allowlist pela tela.
--
-- Até aqui, ligar a resposta da IA num chip ou autorizar os números de uma campanha
-- só se fazia por SQL manual ou workflow. Esta migration dá ao dono (C-Level com '*')
-- quatro ações auditadas (eva_commands + eva_event_ledger) e uma leitura com alertas:
--
--   eva_whatsapp_reply_scope_overview      leitura: chips, agentes, escopos, campanhas e alertas
--   eva_whatsapp_receptive_scope_activate  liga o atendimento receptivo contínuo num chip
--   eva_whatsapp_reply_scope_renew         estende a validade de um escopo vivo
--   eva_whatsapp_campaign_reply_authorize  IA responde quem recebeu a campanha (contatos já enviados)
--   eva_whatsapp_campaign_allowlist_authorize  autoriza os números de uma campanha antes de iniciar
--
-- Nenhuma ação liga flag, provedor, agendador ou efeito externo: os controles
-- whatsapp / whatsapp_agent_reply e as variáveis do agendador continuam com o dono.
-- Aplicar esta migration não lê nem grava dados de clientes.
begin;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('WHATSAPP_REPLY_SCOPE_ADMIN', 'INTEGRATIONS', 'Escopo de resposta do WhatsApp pela tela do C-Level', 'HIGH')
on conflict (code) do nothing;

insert into public.eva_command_catalog(command_type, domain, record_type, mutation_mode,
  required_capability, risk_class, requires_human_approval, external_effect)
values
  ('whatsapp.reply_scope.renew', 'INTEGRATIONS', 'whatsapp_reply_scope', 'COMPLETE_ACTION', '*', 'HIGH', true, true),
  ('whatsapp.campaign_reply.authorize', 'INTEGRATIONS', 'blast_campaign', 'COMPLETE_ACTION', '*', 'HIGH', true, true),
  ('whatsapp.campaign_allowlist.authorize', 'INTEGRATIONS', 'blast_campaign', 'COMPLETE_ACTION', '*', 'HIGH', true, true)
on conflict (command_type) do nothing;

-- Quem age pela tela: dono C-Level ativo com '*' na empresa.
create or replace function private.eva_whatsapp_scope_admin_actor(p_empresa_id uuid)
returns uuid language plpgsql stable security definer set search_path = pg_catalog, private, public as $$
declare v_actor uuid := auth.uid();
begin
  if p_empresa_id is null or v_actor is null
    or not coalesce(private.eva_profile_is_active(v_actor), false)
    or not coalesce(private.eva_is_c_level_owner(v_actor), false)
    or not coalesce('*' = any(private.eva_effective_capabilities(p_empresa_id, v_actor)), false) then
    raise exception 'whatsapp_scope_admin_c_level_required' using errcode = '42501';
  end if;
  return v_actor;
end $$;
revoke all on function private.eva_whatsapp_scope_admin_actor(uuid) from public, anon, authenticated, service_role;

-- Lê um controle de efeito externo sem quebrar a tela quando ele não existe.
create or replace function private.eva_whatsapp_scope_effect_allowed(p_effect text, p_empresa_id uuid)
returns boolean language plpgsql stable security definer set search_path = pg_catalog, private as $$
begin
  return coalesce(private.eva_external_effect_allowed_internal(p_effect, p_empresa_id), false);
exception when others then
  return false;
end $$;
revoke all on function private.eva_whatsapp_scope_effect_allowed(text, uuid) from public, anon, authenticated, service_role;

-- A ativação receptiva existente (20260915050000) só aceita service_role. A tela
-- chama a mesma função, pelo wrapper abaixo, com o ator marcado na transação.
-- Patch de um trecho exato: o resto da função (validações, auditoria) não muda.
do $$
declare
  v_def text;
  v_old constant text := $frag$  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_actor_user_id is null$frag$;
  v_new constant text := $frag$  if coalesce(auth.role(), '') <> 'service_role'
    and coalesce(current_setting('eva.whatsapp_scope_admin_actor', true), '')
      is distinct from coalesce(p_actor_user_id::text, '-') then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_actor_user_id is null$frag$;
begin
  v_def := pg_get_functiondef(
    'private.eva_receptive_text_continuous_activate_for_actor(uuid,uuid,uuid,uuid,timestamptz,text,text)'::regprocedure);
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'receptive activation body changed; review before patching';
  end if;
  execute replace(v_def, v_old, v_new);
end $$;
revoke all on function private.eva_receptive_text_continuous_activate_for_actor(uuid, uuid, uuid, uuid, timestamptz, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_receptive_text_continuous_activate_for_actor(uuid, uuid, uuid, uuid, timestamptz, text, text)
  to service_role;

create or replace function public.eva_whatsapp_receptive_scope_activate(
  p_empresa_id uuid, p_agent_id uuid, p_device_id uuid, p_expires_at timestamptz,
  p_idempotency_key text, p_reason text
) returns jsonb language plpgsql security definer set search_path = pg_catalog, private, public as $$
declare v_actor uuid; v_result jsonb;
begin
  v_actor := private.eva_whatsapp_scope_admin_actor(p_empresa_id);
  perform set_config('eva.whatsapp_scope_admin_actor', v_actor::text, true);
  v_result := private.eva_receptive_text_continuous_activate_for_actor(
    v_actor, p_empresa_id, p_agent_id, p_device_id, p_expires_at, p_idempotency_key, p_reason);
  perform set_config('eva.whatsapp_scope_admin_actor', '', true);
  return v_result;
end $$;
revoke all on function public.eva_whatsapp_receptive_scope_activate(uuid, uuid, uuid, timestamptz, text, text) from public, anon;
grant execute on function public.eva_whatsapp_receptive_scope_activate(uuid, uuid, uuid, timestamptz, text, text) to authenticated;

-- Renova (estende) a validade de um escopo vivo. O atendimento receptivo contínuo
-- vai até 366 dias; o escopo de resposta de campanha, até 7 dias. Nada mais muda:
-- contatos aprovados, tentativas usadas e histórico ficam como estão.
create or replace function public.eva_whatsapp_reply_scope_renew(
  p_empresa_id uuid, p_scope_id uuid, p_expires_at timestamptz,
  p_idempotency_key text, p_reason text
) returns jsonb language plpgsql security definer set search_path = pg_catalog, private, public as $$
declare
  v_actor uuid; v_scope private.eva_whatsapp_agent_reply_scopes; v_command public.eva_commands;
  v_payload jsonb; v_result jsonb; v_limit interval;
begin
  v_actor := private.eva_whatsapp_scope_admin_actor(p_empresa_id);
  if p_scope_id is null or p_expires_at is null
    or char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
    or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'whatsapp_reply_scope_renew_invalid_request' using errcode = '22023';
  end if;
  v_payload := jsonb_build_object('scopeId', p_scope_id, 'expiresAt', p_expires_at,
    'reason', btrim(p_reason), 'actorUserId', v_actor);
  perform pg_advisory_xact_lock(hashtextextended('whatsapp.reply_scope:' || p_empresa_id::text, 0));
  select * into v_command from public.eva_commands
   where empresa_id = p_empresa_id and command_type = 'whatsapp.reply_scope.renew'
     and idempotency_key = btrim(p_idempotency_key) for update;
  if found then
    if v_command.payload is distinct from v_payload or v_command.status <> 'EXECUTED' then
      raise exception 'whatsapp_reply_scope_renew_idempotency_conflict' using errcode = '22023';
    end if;
    return v_command.result || jsonb_build_object('replayed', true);
  end if;

  select * into v_scope from private.eva_whatsapp_agent_reply_scopes
   where id = p_scope_id and empresa_id = p_empresa_id and active for update;
  if not found then
    raise exception 'whatsapp_reply_scope_not_found' using errcode = '22023';
  end if;
  if v_scope.scope_policy = 'fresh_inbound_continuous' then
    v_limit := interval '366 days';
  elsif v_scope.route_kind = 'campaign_reply' then
    v_limit := interval '7 days';
    if v_scope.used_attempts >= v_scope.max_attempts then
      raise exception 'whatsapp_reply_scope_exhausted' using errcode = '55000';
    end if;
  else
    -- Escopo receptivo antigo (por tentativas): use a ativação contínua.
    raise exception 'whatsapp_reply_scope_use_receptive_activation' using errcode = '55000';
  end if;
  if p_expires_at <= now() or p_expires_at > now() + v_limit or p_expires_at <= v_scope.expires_at then
    raise exception 'whatsapp_reply_scope_renew_invalid_expiration' using errcode = '22023';
  end if;
  if not private.eva_whatsapp_scope_effect_allowed('whatsapp_agent_reply', p_empresa_id) then
    raise exception 'whatsapp_reply_scope_reply_effect_disabled' using errcode = '55000';
  end if;

  update private.eva_whatsapp_agent_reply_scopes set expires_at = p_expires_at where id = v_scope.id;

  insert into public.eva_commands(empresa_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class, external_effect,
    dry_run, reason_code, actor_user_id, approved_by, approved_at)
  values (p_empresa_id, 'whatsapp.reply_scope.renew', 'whatsapp_reply_scope', v_scope.id,
    btrim(p_idempotency_key), v_payload, 'EXECUTED', '*', 'HIGH', true, false,
    'WHATSAPP_REPLY_SCOPE_ADMIN', v_actor, v_actor, now()) returning * into v_command;
  v_result := jsonb_build_object('commandId', v_command.id, 'status', 'EXECUTED',
    'scopeId', v_scope.id, 'routeKind', v_scope.route_kind, 'scopePolicy', v_scope.scope_policy,
    'deviceId', v_scope.device_id, 'agentId', v_scope.agent_id, 'campaignId', v_scope.campaign_id,
    'previousExpiresAt', v_scope.expires_at, 'expiresAt', p_expires_at,
    'providerNetworkAttempted', false, 'replayed', false);
  update public.eva_commands set result = v_result, updated_at = now() where id = v_command.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'whatsapp_reply_scope', v_scope.id, 'WHATSAPP_REPLY_SCOPE_RENEWED',
    'WHATSAPP_REPLY_SCOPE_ADMIN', v_result, v_actor);
  return v_result;
end $$;
revoke all on function public.eva_whatsapp_reply_scope_renew(uuid, uuid, timestamptz, text, text) from public, anon;
grant execute on function public.eva_whatsapp_reply_scope_renew(uuid, uuid, timestamptz, text, text) to authenticated;

-- A IA de prospecção responde quem recebeu a campanha. Pode ser autorizado antes de
-- iniciar: aprova os contatos da campanha que ainda não saíram ou saíram pelo chip
-- da campanha (foto do momento, como no piloto de 20260908003357), até 1000 contatos
-- e 7 dias. A resposta continua exigindo, na hora, que o contato tenha sido enviado
-- por este chip (eva_reserve_whatsapp_agent_reply_scope). Número inválido fica de
-- fora. Autorizar de novo substitui o escopo vivo da mesma campanha por um novo com
-- a foto atualizada; o antigo fica inativo e o histórico não muda.
create or replace function private.eva_whatsapp_scope_blast_hash(p_phone text)
returns text language plpgsql immutable security definer set search_path = pg_catalog, extensions, private as $$
begin
  return encode(extensions.digest(private.eva_canonical_blast_contact_phone_strict(p_phone), 'sha256'), 'hex');
exception when others then
  return null;
end $$;
revoke all on function private.eva_whatsapp_scope_blast_hash(text) from public, anon, authenticated, service_role;

create or replace function public.eva_whatsapp_campaign_reply_authorize(
  p_empresa_id uuid, p_campaign_id uuid, p_expires_at timestamptz, p_max_attempts integer,
  p_idempotency_key text, p_reason text
) returns jsonb language plpgsql security definer set search_path = pg_catalog, private, public as $$
declare
  v_actor uuid; v_command public.eva_commands; v_campaign public.blast_campaigns;
  v_payload jsonb; v_result jsonb; v_scope_id uuid; v_replaced uuid;
  v_contact_count integer; v_contact_uuids uuid[]; v_destination_hashes jsonb;
begin
  v_actor := private.eva_whatsapp_scope_admin_actor(p_empresa_id);
  if p_campaign_id is null or p_expires_at is null
    or p_max_attempts is null or p_max_attempts not between 1 and 1000
    or char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
    or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'whatsapp_campaign_reply_invalid_request' using errcode = '22023';
  end if;
  v_payload := jsonb_build_object('campaignId', p_campaign_id, 'expiresAt', p_expires_at,
    'maxAttempts', p_max_attempts, 'reason', btrim(p_reason), 'actorUserId', v_actor,
    'routeKind', 'campaign_reply');
  perform pg_advisory_xact_lock(hashtextextended('campaign.reply:' || p_empresa_id::text, 0));
  select * into v_command from public.eva_commands
   where empresa_id = p_empresa_id and command_type = 'whatsapp.campaign_reply.authorize'
     and idempotency_key = btrim(p_idempotency_key) for update;
  if found then
    if v_command.payload is distinct from v_payload or v_command.status <> 'EXECUTED' then
      raise exception 'whatsapp_campaign_reply_idempotency_conflict' using errcode = '22023';
    end if;
    return v_command.result || jsonb_build_object('replayed', true);
  end if;
  if p_expires_at <= now() or p_expires_at > now() + interval '7 days' then
    raise exception 'whatsapp_campaign_reply_invalid_expiration' using errcode = '22023';
  end if;

  select * into v_campaign from public.blast_campaigns
   where id = p_campaign_id and empresa_id = p_empresa_id and channel = 'whatsapp'
     and status::text in ('pending', 'running', 'paused', 'completed') and device_id is not null for update;
  if not found then raise exception 'whatsapp_campaign_reply_campaign_not_eligible' using errcode = '42501'; end if;
  perform 1 from public.agents where id = v_campaign.agent_id and empresa_id = p_empresa_id
    and type = 'prospecting' and status = 'active' for share;
  if not found then raise exception 'whatsapp_campaign_reply_agent_not_eligible' using errcode = '42501'; end if;
  perform 1 from public.devices where id = v_campaign.device_id and status = 'connected'
    and lower(coalesce(provider, '')) = 'uazapi' for share;
  if not found then raise exception 'whatsapp_campaign_reply_device_not_eligible' using errcode = '42501'; end if;
  perform 1 from public.device_empresa_assignments where device_id = v_campaign.device_id
    and empresa_id = p_empresa_id and released_at is null for share;
  if not found then raise exception 'whatsapp_campaign_reply_assignment_missing' using errcode = '42501'; end if;
  if not private.eva_whatsapp_scope_effect_allowed('whatsapp_agent_reply', p_empresa_id) then
    raise exception 'whatsapp_campaign_reply_effect_disabled' using errcode = '55000';
  end if;

  perform 1 from public.blast_contacts where campaign_id = p_campaign_id order by id for share;
  select count(*), array_agg(c.id order by c.id), jsonb_object_agg(c.id::text, c.hash)
    into v_contact_count, v_contact_uuids, v_destination_hashes
    from (select id, private.eva_whatsapp_scope_blast_hash(phone) as hash
            from public.blast_contacts
           where campaign_id = p_campaign_id
             and (sent_device_id is null or sent_device_id = v_campaign.device_id)) c
   where c.hash is not null;
  if v_contact_count not between 1 and 1000 then
    raise exception 'whatsapp_campaign_reply_contact_count_out_of_range' using errcode = '55000';
  end if;

  update private.eva_whatsapp_agent_reply_scopes set active = false
   where empresa_id = p_empresa_id and campaign_id = p_campaign_id
     and device_id = v_campaign.device_id and agent_id = v_campaign.agent_id
     and route_kind = 'campaign_reply' and active
  returning id into v_replaced;

  insert into private.eva_whatsapp_agent_reply_scopes(empresa_id, device_id, agent_id,
    route_kind, campaign_id, conversation_id, active, starts_at, expires_at,
    max_attempts, used_attempts, reason, approved_contact_ids, approved_destination_hashes)
  values (p_empresa_id, v_campaign.device_id, v_campaign.agent_id, 'campaign_reply', p_campaign_id, null,
    true, now(), p_expires_at, p_max_attempts, 0, btrim(p_reason), v_contact_uuids, v_destination_hashes)
  returning id into v_scope_id;

  insert into public.eva_commands(empresa_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class, external_effect,
    dry_run, reason_code, actor_user_id, approved_by, approved_at)
  values (p_empresa_id, 'whatsapp.campaign_reply.authorize', 'blast_campaign', p_campaign_id,
    btrim(p_idempotency_key), v_payload, 'EXECUTED', '*', 'HIGH', true, false,
    'WHATSAPP_REPLY_SCOPE_ADMIN', v_actor, v_actor, now()) returning * into v_command;
  v_result := jsonb_build_object('commandId', v_command.id, 'status', 'EXECUTED',
    'scopeId', v_scope_id, 'replacedScopeId', v_replaced, 'campaignId', p_campaign_id,
    'deviceId', v_campaign.device_id, 'agentId', v_campaign.agent_id,
    'approvedContacts', v_contact_count, 'expiresAt', p_expires_at, 'maxAttempts', p_max_attempts,
    'providerNetworkAttempted', false, 'replayed', false);
  update public.eva_commands set result = v_result, updated_at = now() where id = v_command.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'blast_campaign', p_campaign_id, 'WHATSAPP_CAMPAIGN_REPLY_AUTHORIZED',
    'WHATSAPP_REPLY_SCOPE_ADMIN', v_result, v_actor);
  return v_result;
end $$;
revoke all on function public.eva_whatsapp_campaign_reply_authorize(uuid, uuid, timestamptz, integer, text, text) from public, anon;
grant execute on function public.eva_whatsapp_campaign_reply_authorize(uuid, uuid, timestamptz, integer, text, text) to authenticated;

-- Autoriza os números de uma campanha ainda não concluída (allowlist do efeito
-- whatsapp em modo 'allowlist'). Guarda só o hash do número. Renovar = chamar de
-- novo: a validade passa a ser a nova, as tentativas usadas ficam, o limite só sobe.
create or replace function public.eva_whatsapp_campaign_allowlist_authorize(
  p_empresa_id uuid, p_campaign_id uuid, p_expires_at timestamptz, p_max_attempts integer,
  p_idempotency_key text, p_reason text
) returns jsonb language plpgsql security definer set search_path = pg_catalog, private, public as $$
declare
  v_actor uuid; v_command public.eva_commands; v_campaign public.blast_campaigns;
  v_payload jsonb; v_result jsonb; v_contact record; v_hash text;
  v_total integer := 0; v_invalid integer := 0; v_authorized integer := 0;
begin
  v_actor := private.eva_whatsapp_scope_admin_actor(p_empresa_id);
  if p_campaign_id is null or p_expires_at is null
    or p_max_attempts is null or p_max_attempts not between 1 and 10
    or char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
    or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'whatsapp_campaign_allowlist_invalid_request' using errcode = '22023';
  end if;
  v_payload := jsonb_build_object('campaignId', p_campaign_id, 'expiresAt', p_expires_at,
    'maxAttempts', p_max_attempts, 'reason', btrim(p_reason), 'actorUserId', v_actor);
  perform pg_advisory_xact_lock(hashtextextended('whatsapp.allowlist:' || p_empresa_id::text, 0));
  select * into v_command from public.eva_commands
   where empresa_id = p_empresa_id and command_type = 'whatsapp.campaign_allowlist.authorize'
     and idempotency_key = btrim(p_idempotency_key) for update;
  if found then
    if v_command.payload is distinct from v_payload or v_command.status <> 'EXECUTED' then
      raise exception 'whatsapp_campaign_allowlist_idempotency_conflict' using errcode = '22023';
    end if;
    return v_command.result || jsonb_build_object('replayed', true);
  end if;
  if p_expires_at <= now() or p_expires_at > now() + interval '7 days' then
    raise exception 'whatsapp_campaign_allowlist_invalid_expiration' using errcode = '22023';
  end if;
  select * into v_campaign from public.blast_campaigns
   where id = p_campaign_id and empresa_id = p_empresa_id and channel = 'whatsapp'
     and status::text in ('pending', 'paused', 'running') for update;
  if not found then raise exception 'whatsapp_campaign_allowlist_campaign_not_eligible' using errcode = '42501'; end if;
  select count(*) into v_total from public.blast_contacts where campaign_id = p_campaign_id;
  if v_total not between 1 and 1000 then
    raise exception 'whatsapp_campaign_allowlist_contact_count_out_of_range' using errcode = '55000';
  end if;

  for v_contact in
    select id, phone from public.blast_contacts where campaign_id = p_campaign_id order by id
  loop
    begin
      v_hash := private.eva_whatsapp_destination_hash(v_contact.phone);
    exception when others then
      v_hash := null;
    end;
    if v_hash is null then
      v_invalid := v_invalid + 1;
      continue;
    end if;
    insert into private.eva_whatsapp_destination_allowlist as allowlist(
      empresa_id, campaign_id, destination_hash, active, max_attempts, used_attempts,
      expires_at, allowed_by, reason)
    values (p_empresa_id, p_campaign_id, v_hash, true, p_max_attempts, 0,
      p_expires_at, v_actor, btrim(p_reason))
    on conflict (empresa_id, campaign_id, destination_hash) do update
      set active = true, expires_at = excluded.expires_at,
          max_attempts = greatest(allowlist.max_attempts, excluded.max_attempts),
          allowed_by = excluded.allowed_by, reason = excluded.reason, updated_at = now();
    v_authorized := v_authorized + 1;
  end loop;

  insert into public.eva_commands(empresa_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class, external_effect,
    dry_run, reason_code, actor_user_id, approved_by, approved_at)
  values (p_empresa_id, 'whatsapp.campaign_allowlist.authorize', 'blast_campaign', p_campaign_id,
    btrim(p_idempotency_key), v_payload, 'EXECUTED', '*', 'HIGH', true, false,
    'WHATSAPP_REPLY_SCOPE_ADMIN', v_actor, v_actor, now()) returning * into v_command;
  v_result := jsonb_build_object('commandId', v_command.id, 'status', 'EXECUTED',
    'campaignId', p_campaign_id, 'contacts', v_total, 'authorizedDestinations', v_authorized,
    'invalidDestinations', v_invalid, 'expiresAt', p_expires_at, 'maxAttempts', p_max_attempts,
    'campaignStarted', false, 'providerNetworkAttempted', false, 'replayed', false);
  update public.eva_commands set result = v_result, updated_at = now() where id = v_command.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'blast_campaign', p_campaign_id, 'WHATSAPP_CAMPAIGN_ALLOWLIST_AUTHORIZED',
    'WHATSAPP_REPLY_SCOPE_ADMIN', v_result, v_actor);
  return v_result;
end $$;
revoke all on function public.eva_whatsapp_campaign_allowlist_authorize(uuid, uuid, timestamptz, integer, text, text) from public, anon;
grant execute on function public.eva_whatsapp_campaign_allowlist_authorize(uuid, uuid, timestamptz, integer, text, text) to authenticated;

-- Leitura da tela: chips da empresa, agentes ligados, escopos vivos, campanhas
-- recentes e alertas (sem atendente, escopo vencido ou perto de vencer, produto
-- do agente diferente do produto do chip, efeito desligado). Sem número de cliente.
create or replace function public.eva_whatsapp_reply_scope_overview(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, private, public as $$
declare
  v_reply_allowed boolean; v_whatsapp_mode text; v_devices jsonb; v_campaigns jsonb;
  v_alerts jsonb := '[]'::jsonb; v_device jsonb; v_campaign jsonb; v_receptive jsonb; v_scope jsonb;
begin
  perform private.eva_whatsapp_scope_admin_actor(p_empresa_id);
  v_reply_allowed := private.eva_whatsapp_scope_effect_allowed('whatsapp_agent_reply', p_empresa_id);
  select mode into v_whatsapp_mode from private.eva_external_effect_controls where effect = 'whatsapp';

  select coalesce(jsonb_agg(jsonb_build_object(
      'deviceId', d.id, 'name', d.name, 'status', d.status, 'productKey', a.product_key,
      'agents', coalesce((
        select jsonb_agg(jsonb_build_object('agentId', ag.id, 'name', ag.name, 'type', ag.type,
            'status', ag.status, 'lifecycle', b.lifecycle,
            'productKey', p.product_key,
            'productMatches', p.product_key is not null and p.product_key = a.product_key)
          order by ag.type, ag.name)
        from public.agent_devices b
        join public.agents ag on ag.id = b.agent_id and ag.empresa_id = p_empresa_id
        left join public.pipelines p on p.id = ag.crm_pipeline_id and p.archived_at is null
        where b.device_id = d.id), '[]'::jsonb),
      'receptiveScope', (
        select jsonb_build_object('scopeId', s.id, 'agentId', s.agent_id, 'startsAt', s.starts_at,
            'expiresAt', s.expires_at, 'scopePolicy', s.scope_policy,
            'expired', s.expires_at <= now())
        from private.eva_whatsapp_agent_reply_scopes s
        where s.empresa_id = p_empresa_id and s.device_id = d.id and s.active
          and s.route_kind = 'spontaneous_inbound'
        order by s.expires_at desc limit 1)
    ) order by d.name), '[]'::jsonb)
    into v_devices
    from public.device_empresa_assignments a
    join public.devices d on d.id = a.device_id
   where a.empresa_id = p_empresa_id and a.released_at is null;

  select coalesce(jsonb_agg(c.item order by c.created_at desc), '[]'::jsonb) into v_campaigns from (
    select bc.created_at, jsonb_build_object(
      'campaignId', bc.id, 'name', bc.name, 'status', bc.status, 'createdAt', bc.created_at,
      'agentId', bc.agent_id, 'agentName', ag.name, 'deviceId', bc.device_id,
      'contacts', (select count(*) from public.blast_contacts x where x.campaign_id = bc.id),
      'sentContacts', (select count(*) from public.blast_contacts x where x.campaign_id = bc.id
        and x.status::text in ('sent', 'replied', 'delivery_unknown')),
      'allowlist', (select jsonb_build_object('valid', count(*),
          'expiresAt', min(w.expires_at))
        from private.eva_whatsapp_destination_allowlist w
        where w.empresa_id = p_empresa_id and w.campaign_id = bc.id and w.active
          and w.expires_at > now() and w.used_attempts < w.max_attempts),
      'replyScope', (select jsonb_build_object('scopeId', s.id, 'expiresAt', s.expires_at,
          'usedAttempts', s.used_attempts, 'maxAttempts', s.max_attempts,
          'approvedContacts', coalesce(cardinality(s.approved_contact_ids), 0),
          'expired', s.expires_at <= now())
        from private.eva_whatsapp_agent_reply_scopes s
        where s.empresa_id = p_empresa_id and s.campaign_id = bc.id and s.active
          and s.route_kind = 'campaign_reply'
        order by s.expires_at desc limit 1)
    ) as item
    from public.blast_campaigns bc
    left join public.agents ag on ag.id = bc.agent_id
    where bc.empresa_id = p_empresa_id and bc.channel = 'whatsapp'
      and bc.created_at > now() - interval '60 days'
    order by bc.created_at desc limit 20
  ) c;

  if not v_reply_allowed then
    v_alerts := v_alerts || jsonb_build_object('level', 'critical', 'code', 'agent_reply_effect_disabled',
      'message', 'A resposta da IA no WhatsApp está desligada para esta empresa (controle whatsapp_agent_reply).');
  end if;
  for v_device in select value from jsonb_array_elements(v_devices) loop
    continue when v_device->>'status' is distinct from 'connected';
    select value into v_receptive from jsonb_array_elements(v_device->'agents')
     where value->>'type' = 'receptive' and value->>'lifecycle' = 'active' and value->>'status' = 'active'
     limit 1;
    v_scope := nullif(v_device->'receptiveScope', 'null'::jsonb);
    if v_receptive is null then
      v_alerts := v_alerts || jsonb_build_object('level', 'critical', 'code', 'no_receptive_agent',
        'deviceId', v_device->'deviceId',
        'message', format('Chip %s: nenhum agente receptivo ativo. Quem escreve sem ter recebido campanha fica sem resposta da IA.', v_device->>'name'));
    elsif not coalesce((v_receptive->>'productMatches')::boolean, false) then
      v_alerts := v_alerts || jsonb_build_object('level', 'critical', 'code', 'receptive_product_mismatch',
        'deviceId', v_device->'deviceId',
        'message', format('Chip %s: o funil do agente %s não é do produto do chip. A mensagem nova não chega ao agente.', v_device->>'name', v_receptive->>'name'));
    end if;
    if v_receptive is not null and (v_scope is null or v_scope->>'agentId' is distinct from v_receptive->>'agentId') then
      v_alerts := v_alerts || jsonb_build_object('level', 'critical', 'code', 'receptive_scope_missing',
        'deviceId', v_device->'deviceId',
        'message', format('Chip %s: falta autorizar a resposta da IA (escopo receptivo).', v_device->>'name'));
    elsif v_scope is not null and (v_scope->>'expiresAt')::timestamptz <= now() then
      v_alerts := v_alerts || jsonb_build_object('level', 'critical', 'code', 'receptive_scope_expired',
        'deviceId', v_device->'deviceId', 'scopeId', v_scope->'scopeId',
        'message', format('Chip %s: o escopo de resposta venceu em %s.', v_device->>'name',
          to_char((v_scope->>'expiresAt')::timestamptz at time zone 'America/Sao_Paulo', 'DD/MM/YYYY')));
    elsif v_scope is not null and (v_scope->>'expiresAt')::timestamptz <= now() + interval '7 days' then
      v_alerts := v_alerts || jsonb_build_object('level', 'warning', 'code', 'receptive_scope_expiring',
        'deviceId', v_device->'deviceId', 'scopeId', v_scope->'scopeId',
        'message', format('Chip %s: o escopo de resposta vence em %s. Renove.', v_device->>'name',
          to_char((v_scope->>'expiresAt')::timestamptz at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI')));
    end if;
    v_receptive := null;
  end loop;
  for v_campaign in select value from jsonb_array_elements(v_campaigns) loop
    if v_campaign->>'status' in ('running', 'paused', 'completed')
      and v_campaign->'replyScope' is not null and v_campaign->'replyScope' <> 'null'::jsonb
      and (v_campaign->'replyScope'->>'expiresAt')::timestamptz <= now() + interval '12 hours' then
      v_alerts := v_alerts || jsonb_build_object('level', 'warning', 'code', 'campaign_reply_scope_expiring',
        'campaignId', v_campaign->'campaignId', 'scopeId', v_campaign->'replyScope'->'scopeId',
        'message', format('Campanha %s: a IA para de responder os contatos em %s.', v_campaign->>'name',
          to_char((v_campaign->'replyScope'->>'expiresAt')::timestamptz at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI')));
    end if;
    if v_campaign->>'status' in ('pending', 'paused', 'running') and v_whatsapp_mode = 'allowlist'
      and coalesce((v_campaign->'allowlist'->>'valid')::integer, 0) < coalesce((v_campaign->>'contacts')::integer, 0) then
      v_alerts := v_alerts || jsonb_build_object('level', 'warning', 'code', 'campaign_allowlist_incomplete',
        'campaignId', v_campaign->'campaignId',
        'message', format('Campanha %s: %s de %s números autorizados para envio.', v_campaign->>'name',
          coalesce(v_campaign->'allowlist'->>'valid', '0'), v_campaign->>'contacts'));
    end if;
  end loop;

  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'generatedAt', now(),
    'effects', jsonb_build_object(
      'agentReplyAllowed', v_reply_allowed,
      'whatsappMode', coalesce(v_whatsapp_mode, 'missing'),
      'whatsappDispatchAllowed', private.eva_whatsapp_scope_effect_allowed('whatsapp', p_empresa_id)),
    'devices', v_devices,
    'campaigns', v_campaigns,
    'alerts', v_alerts);
end $$;
revoke all on function public.eva_whatsapp_reply_scope_overview(uuid) from public, anon;
grant execute on function public.eva_whatsapp_reply_scope_overview(uuid) to authenticated;

commit;
