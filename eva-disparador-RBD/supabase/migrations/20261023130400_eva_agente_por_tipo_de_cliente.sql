-- eva_agente_por_tipo_de_cliente_20261021: a EVA escolhe o agente pelo tipo de cliente.
-- PR 5 de 5 do pedido do dono "qualquer chip faz tudo, a EVA controla e o histórico do
-- cliente é único". Empilhado sobre o roteador de chips (20261023130300).
--
-- Com a flag 'eva.chips_agente_por_tipo' LIGADA para a empresa (nasce DESLIGADA), na chegada
-- de cada mensagem:
--   1. A EVA acha a ficha do cliente pela identidade única (telefone 55+DDD+9; a ficha pode ter
--      CPF e CNPJ) e junta as fichas repetidas ligadas a ela (crm_lead_duplicate_links que não
--      foram rejeitados).
--   2. Classifica o cliente:
--        * cliente_ativo  — tem contrato ativo ou suspenso (eva_finance_contracts): venda
--                           continuada e suporte;
--        * ex_cliente     — só tem contratos cancelados ou encerrados;
--        * cadastrado     — sem contrato, mas com conta no portal (eva_client_auth_links,
--                           vínculo do paciente ou direito clínico): cadastrado sem compra;
--        * novo           — nada disso (ou ainda sem ficha).
--   3. Marca o tipo na ficha (public.crm_lead_customer_types, leitura sob a mesma regra de
--      empresa das conversas; só o servidor grava).
--   4. Escolhe o agente configurado para o tipo (private.eva_customer_type_agents, por empresa,
--      só agente receptivo ativo). Sem agente para o tipo, usa o agente do roteador (parte 4);
--      sem nenhum, a mensagem fica sem agente e vai para o Inbox "Sem atendente" (#627).
--   5. Conversa já aberta com agente receptivo, sem humano, troca para o agente do tipo atual
--      (ex.: o cliente comprou e passa do agente de venda para o de suporte). Conversa de
--      campanha (agente de prospecção), transferida ou pausada não troca de agente.
--
-- O agente escolhido continua precisando de escopo de resposta (com a parte 4, um escopo em
-- qualquer chip da empresa). Com a flag desligada nada muda: o roteador é o mesmo de
-- 20261023130300.
--
-- Tabelas novas com RLS ligada e policy. RPCs públicas SECURITY DEFINER porque leem tabelas do
-- schema private e conferem a permissão por dentro (leitura 'integrations.read', escrita só do
-- dono C-Level, como no plano de chips); GRANT só para authenticated. Não toca provedor,
-- WhatsApp, fila, financeiro, segredo nem Edge Function.

begin;

-- ── 1. Flag ──────────────────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.chips_agente_por_tipo',
  false,
  jsonb_build_object(
    'description', 'A EVA escolhe o agente pelo tipo de cliente (novo, cadastrado, cliente ativo, ex-cliente).',
    'release', 'eva_agente_por_tipo_de_cliente_20261021'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Tipo do cliente na ficha ──────────────────────────────────────────────────────────
create table if not exists public.crm_lead_customer_types (
  lead_id uuid primary key references public.crm_leads(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  customer_type text not null check (customer_type in ('novo', 'cadastrado', 'cliente_ativo', 'ex_cliente')),
  classified_at timestamptz not null default now(),
  changed_at timestamptz not null default now(),
  evidence jsonb not null default '{}'::jsonb
);
create index if not exists crm_lead_customer_types_empresa_idx
  on public.crm_lead_customer_types (empresa_id, customer_type);
alter table public.crm_lead_customer_types enable row level security;
drop policy if exists crm_lead_customer_types_tenant_read on public.crm_lead_customer_types;
create policy crm_lead_customer_types_tenant_read on public.crm_lead_customer_types
  for select to authenticated
  using (empresa_id = any((select private.crm_accessible_empresa_ids())::uuid[]));
-- Same independent patient-session lock as every public RLS table (20261004045830).
drop policy if exists eva_patient_auth_lock on public.crm_lead_customer_types;
create policy eva_patient_auth_lock on public.crm_lead_customer_types
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
drop policy if exists crm_lead_customer_types_service on public.crm_lead_customer_types;
create policy crm_lead_customer_types_service on public.crm_lead_customer_types
  for all to service_role using (true) with check (true);
revoke all on table public.crm_lead_customer_types from public, anon, authenticated;
grant select on table public.crm_lead_customer_types to authenticated;
grant select, insert, update on table public.crm_lead_customer_types to service_role;

-- ── 3. Agente por tipo ───────────────────────────────────────────────────────────────────
create table if not exists private.eva_customer_type_agents (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  customer_type text not null check (customer_type in ('novo', 'cadastrado', 'cliente_ativo', 'ex_cliente')),
  agent_id uuid not null references public.agents(id) on delete cascade,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (empresa_id, customer_type)
);
alter table private.eva_customer_type_agents enable row level security;
drop policy if exists eva_customer_type_agents_service on private.eva_customer_type_agents;
create policy eva_customer_type_agents_service on private.eva_customer_type_agents
  for all to service_role using (true) with check (true);
revoke all on table private.eva_customer_type_agents from public, anon, authenticated;
grant select, insert, update, delete on table private.eva_customer_type_agents to service_role;

-- ── 4. Classificação ─────────────────────────────────────────────────────────────────────
-- Fichas do mesmo cliente: a ficha e as repetidas ligadas a ela (não rejeitadas).
create or replace function private.eva_customer_lead_family(p_empresa_id uuid, p_lead_id uuid)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select p_lead_id where p_lead_id is not null
  union
  select case when link.lead_id = p_lead_id then link.canonical_lead_id else link.lead_id end
    from public.crm_lead_duplicate_links link
    join public.crm_leads lead on lead.id = case when link.lead_id = p_lead_id then link.canonical_lead_id else link.lead_id end
   where p_lead_id is not null
     and (link.lead_id = p_lead_id or link.canonical_lead_id = p_lead_id)
     and link.status <> 'REJECTED'
     and lead.empresa_id = p_empresa_id;
$$;
revoke all on function private.eva_customer_lead_family(uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_customer_lead_family(uuid, uuid) to service_role;

create or replace function private.eva_customer_type_classify(p_empresa_id uuid, p_lead_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_leads uuid[];
  v_active integer := 0;
  v_ended integer := 0;
  v_portal boolean := false;
  v_type text;
begin
  if p_empresa_id is null or p_lead_id is null then
    return jsonb_build_object('customerType', 'novo', 'leadId', null);
  end if;
  select coalesce(array_agg(family_lead), array[]::uuid[]) into v_leads
    from private.eva_customer_lead_family(p_empresa_id, p_lead_id) family_lead;

  select count(*) filter (where contract.status in ('active', 'suspended')),
         count(*) filter (where contract.status in ('cancelled', 'completed'))
    into v_active, v_ended
    from public.eva_finance_contracts contract
    left join public.eva_finance_customers customer on customer.id = contract.customer_id
   where contract.empresa_id = p_empresa_id
     and coalesce(contract.source_lead_id, customer.source_lead_id) = any(v_leads);

  v_portal := exists (
      select 1 from public.eva_client_auth_links link
       where link.empresa_id = p_empresa_id and link.client_id = any(v_leads) and link.status = 'ACTIVE')
    or exists (
      select 1 from private.eva_patient_principal_bindings binding
       where binding.empresa_id = p_empresa_id and binding.client_id = any(v_leads)
         and binding.status in ('PENDING', 'ACTIVE'))
    or exists (
      select 1 from public.eva_clinic_entitlements entitlement
       where entitlement.empresa_id = p_empresa_id and entitlement.client_id = any(v_leads));

  v_type := case
    when v_active > 0 then 'cliente_ativo'
    when v_ended > 0 then 'ex_cliente'
    when v_portal then 'cadastrado'
    else 'novo' end;

  return jsonb_build_object(
    'customerType', v_type,
    'leadId', p_lead_id,
    'leads', to_jsonb(v_leads),
    'activeContracts', v_active,
    'endedContracts', v_ended,
    'portalAccount', v_portal);
end;
$$;
revoke all on function private.eva_customer_type_classify(uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_customer_type_classify(uuid, uuid) to service_role;

-- Classifica pelo telefone, marca a ficha e devolve o agente do tipo (ou null).
create or replace function private.eva_customer_type_agent_for(p_empresa_id uuid, p_phone text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lead uuid;
  v_classification jsonb;
  v_type text;
  v_agent uuid;
begin
  if p_empresa_id is null or not private.eva_chips_flag(p_empresa_id, 'eva.chips_agente_por_tipo') then
    return null;
  end if;
  v_lead := nullif(private.eva_customer_identity_resolve(p_empresa_id, p_phone, null, null)->>'leadId', '')::uuid;
  v_classification := private.eva_customer_type_classify(p_empresa_id, v_lead);
  v_type := v_classification->>'customerType';

  if v_lead is not null then
    insert into public.crm_lead_customer_types as mark(lead_id, empresa_id, customer_type, classified_at, changed_at, evidence)
    values (v_lead, p_empresa_id, v_type, now(), now(), v_classification - 'leadId')
    on conflict (lead_id) do update set
      customer_type = excluded.customer_type,
      classified_at = now(),
      changed_at = case when mark.customer_type = excluded.customer_type then mark.changed_at else now() end,
      evidence = excluded.evidence;
  end if;

  select agent.id into v_agent
    from private.eva_customer_type_agents mapping
    join public.agents agent
      on agent.id = mapping.agent_id and agent.empresa_id = mapping.empresa_id
     and agent.status = 'active' and agent.type = 'receptive'
   where mapping.empresa_id = p_empresa_id and mapping.customer_type = v_type;
  return v_agent;
end;
$$;
revoke all on function private.eva_customer_type_agent_for(uuid, text) from public, anon, authenticated;
grant execute on function private.eva_customer_type_agent_for(uuid, text) to service_role;

-- Conversa aberta com agente receptivo e sem humano passa para o agente do tipo atual.
-- Devolve o agente que fica na conversa.
create or replace function private.eva_customer_type_switch_agent(p_conversation_id uuid, p_type_agent uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_agent uuid;
begin
  select conversation.agent_id into v_agent
    from public.conversations conversation
    join public.agents current_agent on current_agent.id = conversation.agent_id
   where conversation.id = p_conversation_id
     and conversation.status = 'active'
     and not conversation.agent_paused
     and current_agent.type = 'receptive';
  if not found then
    return (select conversation.agent_id from public.conversations conversation where conversation.id = p_conversation_id);
  end if;
  if p_type_agent is null or p_type_agent = v_agent then
    return v_agent;
  end if;
  begin
    update public.conversations set agent_id = p_type_agent where id = p_conversation_id;
    return p_type_agent;
  exception when unique_violation then
    -- Já existe outra conversa aberta deste agente com o cliente neste chip: mantém.
    return v_agent;
  end;
end;
$$;
revoke all on function private.eva_customer_type_switch_agent(uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_customer_type_switch_agent(uuid, uuid) to service_role;

-- ── 5. Roteador da entrada ───────────────────────────────────────────────────────────────
-- Mesmo corpo de 20261023130300 com a flag desligada. Com a flag ligada:
--   * conversa do cliente (raiz ou do chip) troca para o agente do tipo, se for o caso;
--   * conversa de campanha continua com o agente da campanha;
--   * mensagem nova vai para o agente do tipo; sem ele, para o agente do roteador; sem
--     nenhum, fica sem agente (Inbox "Sem atendente"). O agente fixo do chip não é usado.
create or replace function public.resolve_inbound_route(p_device_id uuid, p_phone text)
returns table(conversation_id uuid, agent_id uuid, route_reason text, routing_conflict boolean)
language plpgsql
volatile
security definer
set search_path = pg_catalog, public, private
as $$
declare
  canonical_phone text;
  fallback_count integer;
  fallback_agent_id uuid;
  v_empresa_id uuid;
  v_key text;
  v_root uuid;
  v_root_agent uuid;
  v_root_device uuid;
  v_by_type boolean := false;
  v_type_agent uuid;
begin
 canonical_phone:=regexp_replace(coalesce(p_phone,''),'\D','','g');
 if canonical_phone !~ '^55[1-9][0-9]9[0-9]{8}$' then return query select null::uuid,null::uuid,'invalid_inbound_phone'::text,false; return; end if;

 select assignment.empresa_id into v_empresa_id
   from public.device_empresa_assignments assignment
  where assignment.device_id = p_device_id and assignment.released_at is null
  order by assignment.assigned_at desc nulls last
  limit 1;
 if v_empresa_id is not null and private.eva_chips_flag(v_empresa_id, 'eva.chips_agente_por_tipo') then
   v_by_type := true;
   v_type_agent := private.eva_customer_type_agent_for(v_empresa_id, canonical_phone);
 end if;

 if v_empresa_id is not null and private.eva_chips_flag(v_empresa_id, 'eva.chips_conversa_cliente') then
   v_key := private.eva_customer_conversation_key(canonical_phone);
   v_root := private.eva_customer_conversation_adopt(v_empresa_id, v_key, null, 'inbound');
   if v_root is not null then
     select c.agent_id, c.device_id into v_root_agent, v_root_device
       from public.conversations c
       join public.agents a on a.id = c.agent_id and a.status = 'active'
      where c.id = v_root and c.archived_at is null
        and c.status in ('active','paused','transferred');
     if found then
       if v_by_type then
         v_root_agent := private.eva_customer_type_switch_agent(v_root, v_type_agent);
       end if;
       if v_root_device is distinct from p_device_id then
         update public.conversations c
            set device_id = p_device_id,
                instance_name = coalesce(d.instance_name, c.instance_name)
           from public.devices d
          where c.id = v_root and d.id = p_device_id;
       end if;
       return query select v_root, v_root_agent, 'customer_conversation'::text, false;
       return;
     end if;
   end if;
 end if;

 select c.id, c.agent_id into v_root, v_root_agent from public.conversations c join public.agents a on a.id=c.agent_id and a.status='active' where c.device_id=p_device_id and c.archived_at is null and c.merged_into_conversation_id is null and regexp_replace(c.contact_number,'\D','','g')=canonical_phone and c.status in ('active','paused','transferred') order by c.is_waiting_reply desc,c.last_message_at desc nulls last limit 1;
 if found then
   if v_by_type then
     v_root_agent := private.eva_customer_type_switch_agent(v_root, v_type_agent);
   end if;
   return query select v_root, v_root_agent, 'conversation'::text, false;
   return;
 end if;
 return query select null::uuid,campaign.agent_id,'blast'::text,false from public.blast_contacts contact join public.blast_campaigns campaign on campaign.id=contact.campaign_id join public.agents agent on agent.id=campaign.agent_id and agent.status='active' where contact.sent_device_id=p_device_id and contact.status in ('sent','replied','delivery_unknown') and regexp_replace(contact.phone,'\D','','g')=canonical_phone and not exists(select 1 from public.eva_commands reset_command where reset_command.empresa_id=campaign.empresa_id and reset_command.command_type='conversation.history.reset' and reset_command.status='EXECUTED' and coalesce(contact.sent_at,contact.last_attempt_at,'-infinity'::timestamptz)<=reset_command.created_at) order by contact.sent_at desc nulls last,contact.last_attempt_at desc nulls last limit 1;
 if found then return; end if;

 if v_by_type then
   v_type_agent := coalesce(v_type_agent, private.eva_chip_router_pick_agent(v_empresa_id, canonical_phone));
   if v_type_agent is not null then
     return query select null::uuid, v_type_agent, 'customer_type_agent'::text, false;
   else
     return query select null::uuid, null::uuid, 'customer_type_without_agent'::text, false;
   end if;
   return;
 end if;

 select count(*),(array_agg(binding.agent_id order by binding.created_at))[1] into fallback_count,fallback_agent_id from public.agent_devices binding join public.agents agent on agent.id=binding.agent_id join public.device_empresa_assignments assignment on assignment.device_id=binding.device_id and assignment.empresa_id=agent.empresa_id and assignment.released_at is null join public.pipelines pipeline on pipeline.id=agent.crm_pipeline_id and pipeline.empresa_id=agent.empresa_id and pipeline.archived_at is null where binding.device_id=p_device_id and binding.lifecycle='active' and agent.status='active' and agent.type='receptive' and assignment.product_key is not null and assignment.product_key=pipeline.product_key;
 if fallback_count<>1 and v_empresa_id is not null and private.eva_chips_flag(v_empresa_id, 'eva.chips_roteador') then
   v_root_agent := private.eva_chip_router_pick_agent(v_empresa_id, canonical_phone);
   if v_root_agent is not null then return query select null::uuid, v_root_agent, 'chip_pool_router'::text, false; return; end if;
 end if;
 if fallback_count=1 then return query select null::uuid,fallback_agent_id,'spontaneous_receptive_product_fallback'::text,false;
 elsif fallback_count>1 then return query select null::uuid,null::uuid,'conflict'::text,true;
 else return query select null::uuid,null::uuid,'inactive_conversation_no_product_agent'::text,false; end if;
end $$;
revoke all on function public.resolve_inbound_route(uuid, text) from public, anon, authenticated;
grant execute on function public.resolve_inbound_route(uuid, text) to service_role;

-- ── 6. C-Level: agente por tipo ──────────────────────────────────────────────────────────
create or replace function public.eva_customer_type_agents_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role'
     or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user) then
    raise exception 'Customer type agents access denied' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'enabled', private.eva_chips_flag(p_empresa_id, 'eva.chips_agente_por_tipo'),
    'ownerCanManage', coalesce(private.eva_is_c_level_owner(v_user), false)
      and private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user),
    'agents', (
      select coalesce(jsonb_object_agg(mapping.customer_type, mapping.agent_id), '{}'::jsonb)
        from private.eva_customer_type_agents mapping
       where mapping.empresa_id = p_empresa_id),
    'counts', (
      select coalesce(jsonb_object_agg(mark.customer_type, mark.total), '{}'::jsonb)
        from (select t.customer_type, count(*) total from public.crm_lead_customer_types t
               where t.empresa_id = p_empresa_id group by t.customer_type) mark)
  );
end;
$$;
revoke all on function public.eva_customer_type_agents_overview(uuid) from public, anon;
grant execute on function public.eva_customer_type_agents_overview(uuid) to authenticated;

-- p_agents: {"novo": "<agent uuid>" | null, "cadastrado": ..., "cliente_ativo": ..., "ex_cliente": ...}.
-- Tipo ausente fica como está; null tira o agente do tipo.
create or replace function public.eva_customer_type_agents_configure(p_empresa_id uuid, p_agents jsonb, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid;
  v_previous jsonb;
  v_type text;
  v_agent uuid;
begin
  v_user := private.eva_chip_pipeline_require_owner(p_empresa_id);
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'customer_type_reason_required' using errcode = '22023';
  end if;
  if p_agents is null or jsonb_typeof(p_agents) <> 'object' then
    raise exception 'customer_type_agents_invalid' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_object_keys(p_agents) key
              where key not in ('novo', 'cadastrado', 'cliente_ativo', 'ex_cliente')) then
    raise exception 'customer_type_invalid' using errcode = '22023';
  end if;
  select coalesce(jsonb_object_agg(m.customer_type, m.agent_id), '{}'::jsonb) into v_previous
    from private.eva_customer_type_agents m where m.empresa_id = p_empresa_id;

  for v_type in select jsonb_object_keys(p_agents) loop
    if jsonb_typeof(p_agents->v_type) = 'null' then
      delete from private.eva_customer_type_agents m
       where m.empresa_id = p_empresa_id and m.customer_type = v_type;
      continue;
    end if;
    v_agent := (p_agents->>v_type)::uuid;
    if not exists (select 1 from public.agents a
                    where a.id = v_agent and a.empresa_id = p_empresa_id
                      and a.status = 'active' and a.type = 'receptive') then
      raise exception 'customer_type_agent_invalid' using errcode = '22023';
    end if;
    insert into private.eva_customer_type_agents as m(empresa_id, customer_type, agent_id, updated_by, updated_at)
    values (p_empresa_id, v_type, v_agent, v_user, now())
    on conflict (empresa_id, customer_type) do update set
      agent_id = excluded.agent_id, updated_by = excluded.updated_by, updated_at = now();
  end loop;

  insert into private.eva_chip_pool_audit(empresa_id, action, previous_value, new_value, reason, actor_user_id)
  values (p_empresa_id, 'settings', jsonb_build_object('customerTypeAgents', v_previous),
    jsonb_build_object('customerTypeAgents', p_agents), btrim(p_reason), v_user);

  return public.eva_customer_type_agents_overview(p_empresa_id);
end;
$$;
revoke all on function public.eva_customer_type_agents_configure(uuid, jsonb, text) from public, anon;
grant execute on function public.eva_customer_type_agents_configure(uuid, jsonb, text) to authenticated;

commit;
