-- eva_roteador_de_chips_20261021: qualquer chip do grupo responde, dispara e manda OTP, com
-- troca automática de chip quando um cai. PR 4 de 5 do pedido do dono "qualquer chip faz
-- tudo, a EVA controla e o histórico do cliente é único". Empilhado sobre o grupo de chips
-- (20261023130200) e a conversa por cliente (20261023130100).
--
-- Hoje:
--   * a resposta sai do chip da conversa e falha (503 device_circuit_open) se ele cair;
--   * responder exige escopo manual por chip + agente em private.eva_whatsapp_agent_reply_scopes;
--   * chip sem agente receptivo ligado (agent_devices) não atende;
--   * o OTP sai de um chip fixo (private.eva_patient_self_registration_active_route).
--
-- Com a flag 'eva.chips_roteador' LIGADA para a empresa (nasce DESLIGADA):
--   1. Escopo da empresa: um escopo de resposta ativo do agente em qualquer chip do grupo vale
--      para todos os chips da empresa (claim dos jobs, reserva do envio e política de texto).
--      O escopo continua exigido: o dono autoriza o agente uma vez, não chip por chip. A lista
--      de bloqueio (crm_contact_suppressions), opt-out e pausa continuam valendo como hoje.
--   2. Roteador da entrada: mensagem em chip sem agente (ou com conflito de agentes) vai para
--      o agente do roteador da EVA (private.eva_chip_router_settings.default_agent_id). A parte
--      5 troca esse agente pelo agente do tipo de cliente.
--   3. Troca de chip na resposta: public.eva_chip_router_reply_device escolhe o chip da
--      resposta. Fica no chip da conversa se ele está conectado, sem circuito aberto, em rampa
--      ou ativo e com cota de resposta; senão passa a conversa para o próximo chip saudável do
--      grupo e devolve a mensagem de continuidade ("Oi, aqui é a Eva da MobiMedical,
--      continuando seu atendimento por este número."), que a process-message manda antes da
--      resposta.
--   4. OTP: sai do chip mais saudável do grupo dentro da cota de OTP. O chip configurado hoje
--      continua sendo o preferido enquanto estiver saudável e com cota, então nada muda até
--      ele cair ou esgotar. Um código em andamento no chip que caiu expira; o paciente pede
--      outro e ele sai pelo chip novo.
--
-- Com a flag desligada nada muda: as funções comparam o chip exatamente como antes (a
-- comparação nova devolve "igual" só para o mesmo chip) e o roteador e o OTP não trocam nada.
--
-- As quatro funções existentes de escopo (claim_agent_message_job, claim_agent_message_jobs,
-- private.eva_reserve_whatsapp_agent_reply_scope e
-- public.eva_receptive_text_continuous_delivery_required) e a rota do OTP são alteradas a partir
-- da definição que está no banco (pg_get_functiondef), trocando só a comparação do chip. Se o
-- trecho esperado não existir, a migration para com erro em vez de aplicar pela metade.
--
-- Não toca provedor, segredo nem Edge Function (a process-message muda no mesmo PR e chama a
-- RPC nova; sem a migration ela segue como hoje).

begin;

-- ── 1. Flag ──────────────────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.chips_roteador',
  false,
  jsonb_build_object(
    'description', 'Qualquer chip do grupo responde, dispara e manda OTP; troca de chip quando um cai.',
    'release', 'eva_roteador_de_chips_20261021'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Configuração do roteador ──────────────────────────────────────────────────────────
create table if not exists private.eva_chip_router_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  default_agent_id uuid references public.agents(id) on delete set null,
  continuity_message text not null
    default 'Oi, aqui é a Eva da MobiMedical, continuando seu atendimento por este número.'
    check (length(btrim(continuity_message)) between 1 and 500),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);
alter table private.eva_chip_router_settings enable row level security;
drop policy if exists eva_chip_router_settings_service on private.eva_chip_router_settings;
create policy eva_chip_router_settings_service on private.eva_chip_router_settings
  for all to service_role using (true) with check (true);
revoke all on table private.eva_chip_router_settings from public, anon, authenticated;
grant select, insert, update on table private.eva_chip_router_settings to service_role;

create or replace function private.eva_chip_router_continuity_message(p_empresa_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select s.continuity_message from private.eva_chip_router_settings s where s.empresa_id = p_empresa_id),
    'Oi, aqui é a Eva da MobiMedical, continuando seu atendimento por este número.');
$$;
revoke all on function private.eva_chip_router_continuity_message(uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_router_continuity_message(uuid) to service_role;

-- ── 3. Mesmo grupo ───────────────────────────────────────────────────────────────────────
-- Igual ao "=" de antes para o mesmo chip; com a flag ligada, dois chips com atribuição
-- ativa à mesma empresa também contam como o mesmo grupo.
create or replace function private.eva_chip_router_same_pool(p_empresa_id uuid, p_device_a uuid, p_device_b uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_device_a = p_device_b
    or (p_device_a is not null and p_device_b is not null and p_empresa_id is not null
        and private.eva_chips_flag(p_empresa_id, 'eva.chips_roteador')
        and exists (select 1 from public.device_empresa_assignments a
                     where a.device_id = p_device_a and a.empresa_id = p_empresa_id and a.released_at is null)
        and exists (select 1 from public.device_empresa_assignments b
                     where b.device_id = p_device_b and b.empresa_id = p_empresa_id and b.released_at is null));
$$;
revoke all on function private.eva_chip_router_same_pool(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_router_same_pool(uuid, uuid, uuid) to service_role;

-- O chip pode trabalhar neste tipo agora? Conectado, sem circuito aberto, da empresa, em rampa
-- ou ativo e com cota (a cota só vale com a flag do grupo ligada).
create or replace function private.eva_chip_router_device_ok(p_empresa_id uuid, p_device_id uuid, p_kind text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.devices d
      join public.device_empresa_assignments a
        on a.device_id = d.id and a.empresa_id = p_empresa_id and a.released_at is null
      left join private.eva_chip_pool_members m on m.device_id = d.id and m.empresa_id = p_empresa_id
     where d.id = p_device_id
       and d.status = 'connected'
       and (d.circuit_open_until is null or d.circuit_open_until <= now())
       and coalesce(m.stage, 'ativo') in ('rampa', 'ativo')
       and private.eva_chip_pool_allows(d.id, p_kind));
$$;
revoke all on function private.eva_chip_router_device_ok(uuid, uuid, text) from public, anon, authenticated;
grant execute on function private.eva_chip_router_device_ok(uuid, uuid, text) to service_role;

-- Chips saudáveis da empresa para um tipo, do mais saudável para o menos: sem falhas
-- recentes, ativo antes de rampa, preferido (chip atual) primeiro no empate.
create or replace function private.eva_chip_router_candidates(
  p_empresa_id uuid, p_kind text, p_preferred uuid default null, p_exclude uuid default null,
  p_provider text default null)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select d.id
    from public.devices d
    join public.device_empresa_assignments a
      on a.device_id = d.id and a.empresa_id = p_empresa_id and a.released_at is null
    left join private.eva_chip_pool_members m on m.device_id = d.id and m.empresa_id = p_empresa_id
   where (p_exclude is null or d.id <> p_exclude)
     and (p_provider is null or d.provider = p_provider)
     and private.eva_chip_router_device_ok(p_empresa_id, d.id, p_kind)
   order by (d.id = p_preferred) desc nulls last,
            coalesce(d.failure_streak, 0),
            (coalesce(m.stage, 'ativo') = 'ativo') desc,
            d.health_score desc nulls last,
            d.id;
$$;
revoke all on function private.eva_chip_router_candidates(uuid, text, uuid, uuid, text) from public, anon, authenticated;
grant execute on function private.eva_chip_router_candidates(uuid, text, uuid, uuid, text) to service_role;

-- Agente do roteador para uma mensagem nova sem agente. A parte 5 troca por agente do tipo de
-- cliente. Só agente receptivo ativo da própria empresa.
create or replace function private.eva_chip_router_pick_agent(p_empresa_id uuid, p_phone text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select agent.id
    from private.eva_chip_router_settings s
    join public.agents agent
      on agent.id = s.default_agent_id and agent.empresa_id = s.empresa_id
     and agent.status = 'active' and agent.type = 'receptive'
   where s.empresa_id = p_empresa_id;
$$;
revoke all on function private.eva_chip_router_pick_agent(uuid, text) from public, anon, authenticated;
grant execute on function private.eva_chip_router_pick_agent(uuid, text) to service_role;

-- OTP: chip configurado hoje enquanto saudável; senão o mais saudável do grupo (uazapi).
create or replace function private.eva_chip_router_otp_device(p_empresa_id uuid, p_configured uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_empresa_id is null or not private.eva_chips_flag(p_empresa_id, 'eva.chips_roteador') then
    return p_configured;
  end if;
  return (select candidate
            from private.eva_chip_router_candidates(p_empresa_id, 'otp', p_configured, null, 'uazapi') candidate
           limit 1);
end;
$$;
revoke all on function private.eva_chip_router_otp_device(uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_router_otp_device(uuid, uuid) to service_role;

-- ── 4. Chip da resposta (com troca) ──────────────────────────────────────────────────────
-- Chamada pela process-message antes de responder (p_current_failed = false) e de novo quando
-- a checagem ao vivo do chip falha (p_current_failed = true). Só service_role.
create or replace function public.eva_chip_router_reply_device(
  p_conversation_id uuid, p_current_device_id uuid, p_current_failed boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_conversation public.conversations;
  v_candidate uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  select * into v_conversation from public.conversations c where c.id = p_conversation_id for update;
  if not found then
    return jsonb_build_object('routerEnabled', false, 'deviceId', p_current_device_id,
      'switched', false, 'reason', 'conversation_not_found');
  end if;
  if not private.eva_chips_flag(v_conversation.empresa_id, 'eva.chips_roteador') then
    return jsonb_build_object('routerEnabled', false, 'deviceId', p_current_device_id,
      'switched', false, 'reason', 'router_disabled');
  end if;
  if not coalesce(p_current_failed, false)
     and private.eva_chip_router_device_ok(v_conversation.empresa_id, p_current_device_id, 'reply') then
    return jsonb_build_object('routerEnabled', true, 'deviceId', p_current_device_id,
      'switched', false, 'reason', 'current_chip_ok');
  end if;

  for v_candidate in
    select candidate
      from private.eva_chip_router_candidates(v_conversation.empresa_id, 'reply', null, p_current_device_id) candidate
  loop
    begin
      update public.conversations c
         set device_id = v_candidate,
             instance_name = coalesce((select d.instance_name from public.devices d where d.id = v_candidate), c.instance_name)
       where c.id = p_conversation_id;
      return jsonb_build_object('routerEnabled', true, 'deviceId', v_candidate, 'switched', true,
        'previousDeviceId', p_current_device_id, 'reason', 'switched_to_healthy_chip',
        'continuityMessage', private.eva_chip_router_continuity_message(v_conversation.empresa_id));
    exception when unique_violation then
      -- Outra conversa aberta do mesmo agente e cliente já está neste chip: tenta o próximo.
      continue;
    end;
  end loop;

  return jsonb_build_object('routerEnabled', true, 'deviceId', null, 'switched', false,
    'reason', 'no_healthy_chip');
end;
$$;
revoke all on function public.eva_chip_router_reply_device(uuid, uuid, boolean) from public, anon, authenticated;
grant execute on function public.eva_chip_router_reply_device(uuid, uuid, boolean) to service_role;

-- ── 5. Escopo vale para o grupo (só com a flag) ──────────────────────────────────────────
create or replace function pg_temp.eva_chips_patch(
  p_function regprocedure, p_pattern text, p_replacement text, p_expected integer)
returns void
language plpgsql
as $$
declare
  v_definition text := pg_get_functiondef(p_function);
  v_count integer := regexp_count(v_definition, p_pattern);
begin
  if v_count <> p_expected then
    raise exception 'eva_roteador_de_chips: % expected % match(es) of %, found %',
      p_function, p_expected, p_pattern, v_count;
  end if;
  execute regexp_replace(v_definition, p_pattern, p_replacement, 'g');
end;
$$;

do $$
declare
  v_claim regprocedure;
begin
  foreach v_claim in array array[
    'public.claim_agent_message_job(uuid,uuid)'::regprocedure,
    'public.claim_agent_message_jobs(integer,uuid)'::regprocedure]
  loop
    perform pg_temp.eva_chips_patch(v_claim,
      'conversation\.device_id\s*=\s*job\.device_id',
      'private.eva_chip_router_same_pool(conversation.empresa_id, conversation.device_id, job.device_id)', 1);
    perform pg_temp.eva_chips_patch(v_claim,
      'contact\.sent_device_id\s*=\s*job\.device_id',
      'private.eva_chip_router_same_pool(assignment.empresa_id, contact.sent_device_id, job.device_id)', 1);
    perform pg_temp.eva_chips_patch(v_claim,
      'scope\.device_id\s*=\s*job\.device_id',
      'private.eva_chip_router_same_pool(assignment.empresa_id, scope.device_id, job.device_id)', 1);
    perform pg_temp.eva_chips_patch(v_claim,
      'inbound_message\.source_device_id\s*=\s*job\.device_id',
      'private.eva_chip_router_same_pool(assignment.empresa_id, inbound_message.source_device_id, job.device_id)', 1);
  end loop;
end $$;

-- Na reserva do envio o chip que envia continua tendo de ser o chip atual da conversa
-- (conversation.device_id = p_device_id não muda); o escopo, a mensagem de entrada, o job e o
-- contato da campanha podem estar em outro chip do grupo.
select pg_temp.eva_chips_patch(
  'private.eva_reserve_whatsapp_agent_reply_scope(uuid,uuid,uuid,text,text,text,uuid)'::regprocedure,
  'where\s+scope\.device_id\s*=\s*p_device_id',
  'where private.eva_chip_router_same_pool(scope.empresa_id, scope.device_id, p_device_id)', 1);
select pg_temp.eva_chips_patch(
  'private.eva_reserve_whatsapp_agent_reply_scope(uuid,uuid,uuid,text,text,text,uuid)'::regprocedure,
  'inbound_message\.source_device_id\s*=\s*p_device_id',
  'private.eva_chip_router_same_pool(scope.empresa_id, inbound_message.source_device_id, p_device_id)', 1);
select pg_temp.eva_chips_patch(
  'private.eva_reserve_whatsapp_agent_reply_scope(uuid,uuid,uuid,text,text,text,uuid)'::regprocedure,
  'job\.device_id\s*=\s*p_device_id',
  'private.eva_chip_router_same_pool(scope.empresa_id, job.device_id, p_device_id)', 1);
select pg_temp.eva_chips_patch(
  'private.eva_reserve_whatsapp_agent_reply_scope(uuid,uuid,uuid,text,text,text,uuid)'::regprocedure,
  'contact\.sent_device_id\s*=\s*p_device_id',
  'private.eva_chip_router_same_pool(scope.empresa_id, contact.sent_device_id, p_device_id)', 1);

select pg_temp.eva_chips_patch(
  'public.eva_receptive_text_continuous_delivery_required(uuid,uuid,uuid,uuid)'::regprocedure,
  'scope\.device_id\s*=\s*p_device_id',
  'private.eva_chip_router_same_pool(scope.empresa_id, scope.device_id, p_device_id)', 1);
select pg_temp.eva_chips_patch(
  'public.eva_receptive_text_continuous_delivery_required(uuid,uuid,uuid,uuid)'::regprocedure,
  'conversation\.device_id\s*=\s*p_device_id',
  'private.eva_chip_router_same_pool(scope.empresa_id, conversation.device_id, p_device_id)', 1);
select pg_temp.eva_chips_patch(
  'public.eva_receptive_text_continuous_delivery_required(uuid,uuid,uuid,uuid)'::regprocedure,
  'inbound_message\.source_device_id\s*=\s*p_device_id',
  'private.eva_chip_router_same_pool(scope.empresa_id, inbound_message.source_device_id, p_device_id)', 1);
select pg_temp.eva_chips_patch(
  'public.eva_receptive_text_continuous_delivery_required(uuid,uuid,uuid,uuid)'::regprocedure,
  'job\.device_id\s*=\s*p_device_id',
  'private.eva_chip_router_same_pool(scope.empresa_id, job.device_id, p_device_id)', 1);

-- ── 6. OTP pelo chip mais saudável ───────────────────────────────────────────────────────
select pg_temp.eva_chips_patch(
  'private.eva_patient_self_registration_active_route()'::regprocedure,
  'on\s+device\.id\s*=\s*(case\s+when\s+\(config\.metadata->>''patientRegistrationDeviceId''\).*?::uuid\s+end)',
  'on device.id=private.eva_chip_router_otp_device(config.empresa_id, \1)', 1);

-- ── 7. Roteador da entrada ───────────────────────────────────────────────────────────────
-- Sem agente no chip (ou com conflito) e com a flag ligada: agente do roteador.
select pg_temp.eva_chips_patch(
  'public.resolve_inbound_route(uuid,text)'::regprocedure,
  '(\n\s*if fallback_count=1 then return query select null::uuid,fallback_agent_id,)',
  E'\n if fallback_count<>1 and v_empresa_id is not null and private.eva_chips_flag(v_empresa_id, ''eva.chips_roteador'') then\n   v_root_agent := private.eva_chip_router_pick_agent(v_empresa_id, canonical_phone);\n   if v_root_agent is not null then return query select null::uuid, v_root_agent, ''chip_pool_router''::text, false; return; end if;\n end if;\\1',
  1);

drop function pg_temp.eva_chips_patch(regprocedure, text, text, integer);

-- ── 8. C-Level: agente do roteador e mensagem de continuidade ────────────────────────────
create or replace function public.eva_chip_router_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_settings private.eva_chip_router_settings;
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role'
     or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user) then
    raise exception 'Chip router access denied' using errcode = '42501';
  end if;
  select * into v_settings from private.eva_chip_router_settings s where s.empresa_id = p_empresa_id;
  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'enabled', private.eva_chips_flag(p_empresa_id, 'eva.chips_roteador'),
    'ownerCanManage', coalesce(private.eva_is_c_level_owner(v_user), false)
      and private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user),
    'defaultAgentId', v_settings.default_agent_id,
    'continuityMessage', private.eva_chip_router_continuity_message(p_empresa_id),
    'agents', (
      select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'type', a.type)
        order by a.name, a.id), '[]'::jsonb)
        from public.agents a
       where a.empresa_id = p_empresa_id and a.status = 'active' and a.type = 'receptive')
  );
end;
$$;
revoke all on function public.eva_chip_router_overview(uuid) from public, anon;
grant execute on function public.eva_chip_router_overview(uuid) to authenticated;

create or replace function public.eva_chip_router_configure(
  p_empresa_id uuid, p_default_agent_id uuid, p_continuity_message text, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid;
  v_previous jsonb;
begin
  v_user := private.eva_chip_pipeline_require_owner(p_empresa_id);
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'chip_router_reason_required' using errcode = '22023';
  end if;
  if p_default_agent_id is not null and not exists (
    select 1 from public.agents a
     where a.id = p_default_agent_id and a.empresa_id = p_empresa_id
       and a.status = 'active' and a.type = 'receptive') then
    raise exception 'chip_router_agent_invalid' using errcode = '22023';
  end if;
  if nullif(btrim(coalesce(p_continuity_message, '')), '') is null
     or length(btrim(p_continuity_message)) > 500 then
    raise exception 'chip_router_continuity_message_invalid' using errcode = '22023';
  end if;
  select to_jsonb(s) - 'updated_by' - 'updated_at' into v_previous
    from private.eva_chip_router_settings s where s.empresa_id = p_empresa_id;

  insert into private.eva_chip_router_settings as s(empresa_id, default_agent_id, continuity_message, updated_by, updated_at)
  values (p_empresa_id, p_default_agent_id, btrim(p_continuity_message), v_user, now())
  on conflict (empresa_id) do update set
    default_agent_id = excluded.default_agent_id,
    continuity_message = excluded.continuity_message,
    updated_by = excluded.updated_by,
    updated_at = now();

  insert into private.eva_chip_pool_audit(empresa_id, action, previous_value, new_value, reason, actor_user_id)
  values (p_empresa_id, 'settings', v_previous,
    jsonb_build_object('router', jsonb_build_object('defaultAgentId', p_default_agent_id,
      'continuityMessage', btrim(p_continuity_message))),
    btrim(p_reason), v_user);

  return public.eva_chip_router_overview(p_empresa_id);
end;
$$;
revoke all on function public.eva_chip_router_configure(uuid, uuid, text, text) from public, anon;
grant execute on function public.eva_chip_router_configure(uuid, uuid, text, text) to authenticated;

commit;
