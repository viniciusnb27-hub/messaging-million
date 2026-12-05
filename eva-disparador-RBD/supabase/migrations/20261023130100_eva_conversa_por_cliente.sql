-- eva_conversa_por_cliente_20261021: uma conversa por empresa + cliente, não por chip.
-- PR 2 de 5 do pedido do dono "qualquer chip faz tudo, a EVA controla e o histórico do
-- cliente é único". Empilhado sobre a identidade única (20261023130000).
--
-- Hoje a conversa é única por (agente, chip, empresa, telefone): quando o cliente escreve
-- para outro chip da mesma empresa, nasce outra conversa e o agente perde o histórico.
--
-- Com a flag 'eva.chips_conversa_cliente' LIGADA para a empresa (nasce DESLIGADA):
--   1. A chave do cliente é o telefone canônico (55 + DDD + 9, da identidade única):
--      conversations.customer_key = 'phone:5541999990000'. Só uma conversa "raiz" por
--      empresa + chave (índice único parcial). Telefone é a unidade do WhatsApp: o mesmo
--      CPF com dois números continua com duas conversas, ligadas pela ficha do lead.
--   2. Mensagem que chega em qualquer chip da empresa cai na conversa raiz do cliente. O
--      roteador (public.resolve_inbound_route) passa a conversa para o chip que recebeu
--      (conversations.device_id = chip atual) e a resposta sai por ele.
--   3. O chip vira atributo de cada mensagem: messages.source_device_id continua sendo
--      gravado na entrada, mas a troca de chip da conversa NÃO reescreve mais o chip das
--      mensagens antigas (o gatilho eva_sync_conversation_message_source_device só
--      reescreve com a flag desligada, como hoje).
--   4. Conversas antigas do mesmo cliente são mescladas sem apagar nada: a mais recente
--      (ou a que está com um humano) vira raiz e as outras ganham
--      merged_into_conversation_id = raiz e status 'closed' (o status anterior fica em
--      merged_previous_status). Mensagens, leads e jobs ficam onde estão; o agente e o
--      Inbox leem a raiz + as mescladas como uma linha do tempo só. A ficha do lead da
--      conversa mesclada passa para a raiz quando a raiz ainda não tem ficha.
--      Cada mesclagem fica registrada em private.eva_customer_conversation_merges.
--   5. A mesclagem acontece sozinha, por cliente, quando a mensagem chega ou quando uma
--      conversa nova nasce. Para mesclar tudo de uma vez existe
--      private.eva_customer_conversation_merge_20261021(empresa, apply) — prévia por padrão,
--      só service_role, NÃO roda nesta migration.
--
-- Com a flag desligada nada muda: o roteador, os gatilhos e o Inbox fazem exatamente o que
-- faziam (merged_into_conversation_id é sempre nulo).
--
-- Desfazer uma mesclagem sem perder nada: update public.conversations set
-- merged_into_conversation_id = null, status = merged_previous_status, merged_at = null
-- where id = <mesclada>; e devolver o lead pelo registro em eva_customer_conversation_merges.
--
-- Não toca provedor, WhatsApp, fila, financeiro, segredo nem Edge Function. As Edge
-- Functions process-message (histórico da raiz + mescladas) e o Inbox (linha do tempo com o
-- número de cada mensagem) mudam no mesmo PR e só leem a coluna nova: aplicar esta
-- migration antes de publicar o app e as funções.

begin;

-- ── 1. Flag e leitor de flag dos chips ───────────────────────────────────────────────────
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.chips_conversa_cliente',
  false,
  jsonb_build_object(
    'description', 'Uma conversa por empresa + cliente; qualquer chip da empresa continua a conversa.',
    'release', 'eva_conversa_por_cliente_20261021'
  )
)
on conflict (flag_key) do nothing;

-- Leitor genérico das flags dos chips (partes 2 a 5). Sem empresa ou flag desconhecida = false.
create or replace function private.eva_chips_flag(p_empresa_id uuid, p_flag_key text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select coalesce(override_row.enabled, default_row.enabled, false)
       from private.eva_feature_flag_defaults default_row
       left join private.eva_feature_flag_overrides override_row
         on override_row.flag_key = default_row.flag_key
        and override_row.empresa_id = p_empresa_id
      where default_row.flag_key = p_flag_key
        and p_empresa_id is not null),
    false);
$$;
revoke all on function private.eva_chips_flag(uuid, text) from public, anon, authenticated;
grant execute on function private.eva_chips_flag(uuid, text) to service_role;

-- ── 2. Colunas novas (aditivas) ──────────────────────────────────────────────────────────
alter table public.conversations
  add column if not exists customer_key text,
  add column if not exists merged_into_conversation_id uuid
    references public.conversations(id) on delete set null,
  add column if not exists merged_at timestamptz,
  add column if not exists merged_previous_status public.conversation_status;

do $$
begin
  if not exists (select 1 from pg_constraint
    where conname = 'conversations_customer_key_check'
      and conrelid = 'public.conversations'::regclass) then
    alter table public.conversations
      add constraint conversations_customer_key_check
      check (customer_key is null or customer_key ~ '^phone:55[1-9][1-9][0-9]{8,9}$');
  end if;
  if not exists (select 1 from pg_constraint
    where conname = 'conversations_merged_not_self_check'
      and conrelid = 'public.conversations'::regclass) then
    alter table public.conversations
      add constraint conversations_merged_not_self_check
      check (merged_into_conversation_id is null or merged_into_conversation_id <> id);
  end if;
end $$;

-- Chave do cliente a partir do telefone (null se o telefone não é brasileiro válido).
create or replace function private.eva_customer_conversation_key(p_phone text)
returns text
language sql
immutable
set search_path = ''
as $$
  select 'phone:' || private.eva_phone_br_canonical(p_phone)
   where private.eva_phone_br_canonical(p_phone) is not null;
$$;
revoke all on function private.eva_customer_conversation_key(text) from public, anon, authenticated;
grant execute on function private.eva_customer_conversation_key(text) to service_role;

-- Uma raiz por empresa + cliente.
create unique index if not exists conversations_empresa_customer_key
  on public.conversations (empresa_id, customer_key)
  where customer_key is not null and archived_at is null and merged_into_conversation_id is null;

-- Achar as conversas de um cliente sem varrer a empresa.
create index if not exists conversations_empresa_customer_phone_idx
  on public.conversations (empresa_id, (private.eva_customer_conversation_key(contact_number)))
  where archived_at is null and merged_into_conversation_id is null;

create index if not exists conversations_merged_into_idx
  on public.conversations (merged_into_conversation_id)
  where merged_into_conversation_id is not null;

-- O índice único antigo (agente, chip, empresa, telefone) passa a ignorar as conversas
-- mescladas: a raiz pode receber o chip de uma conversa antiga já mesclada. Com a flag
-- desligada nenhuma conversa é mesclada, então a regra é idêntica à de hoje.
create unique index if not exists conversations_agent_device_empresa_contact_root_key
  on public.conversations (agent_id, device_id, empresa_id, contact_number)
  where contact_number is not null and archived_at is null and merged_into_conversation_id is null;
drop index if exists public.conversations_agent_device_empresa_contact_key;

-- Só o servidor mexe nas colunas de mesclagem (o navegador tem UPDATE na tabela).
create or replace function private.eva_guard_conversation_merge_columns()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if (new.customer_key is distinct from old.customer_key
      or new.merged_into_conversation_id is distinct from old.merged_into_conversation_id
      or new.merged_at is distinct from old.merged_at
      or new.merged_previous_status is distinct from old.merged_previous_status)
    and auth.role() is distinct from 'service_role'
    and current_setting('app.eva_customer_conversation_merge', true) is distinct from 'on' then
    raise exception 'Conversation merge columns are server-managed' using errcode = '42501';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_guard_conversation_merge_columns() from public, anon, authenticated;

drop trigger if exists eva_guard_conversation_merge_columns on public.conversations;
create trigger eva_guard_conversation_merge_columns
  before update of customer_key, merged_into_conversation_id, merged_at, merged_previous_status
  on public.conversations
  for each row execute function private.eva_guard_conversation_merge_columns();

-- Na criação o navegador não escolhe a chave nem a mesclagem.
create or replace function private.eva_guard_conversation_merge_columns_insert()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if (new.customer_key is not null or new.merged_into_conversation_id is not null
      or new.merged_at is not null or new.merged_previous_status is not null)
    and auth.role() is distinct from 'service_role'
    and current_setting('app.eva_customer_conversation_merge', true) is distinct from 'on' then
    raise exception 'Conversation merge columns are server-managed' using errcode = '42501';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_guard_conversation_merge_columns_insert() from public, anon, authenticated;

drop trigger if exists eva_guard_conversation_merge_columns_insert on public.conversations;
create trigger eva_guard_conversation_merge_columns_insert
  before insert on public.conversations
  for each row execute function private.eva_guard_conversation_merge_columns_insert();

-- ── 3. Registro das mesclagens ───────────────────────────────────────────────────────────
create table if not exists private.eva_customer_conversation_merges (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  customer_key text not null,
  root_conversation_id uuid not null references public.conversations(id) on delete cascade,
  merged_conversation_id uuid not null references public.conversations(id) on delete cascade,
  previous_status public.conversation_status not null,
  moved_lead_id uuid references public.crm_leads(id) on delete set null,
  source text not null check (source in ('inbound', 'new_conversation', 'backfill')),
  created_at timestamptz not null default now()
);
create index if not exists eva_customer_conversation_merges_root_idx
  on private.eva_customer_conversation_merges (root_conversation_id, created_at desc);
alter table private.eva_customer_conversation_merges enable row level security;
drop policy if exists eva_customer_conversation_merges_service on private.eva_customer_conversation_merges;
create policy eva_customer_conversation_merges_service
  on private.eva_customer_conversation_merges
  for all to service_role using (true) with check (true);
revoke all on table private.eva_customer_conversation_merges from public, anon, authenticated;
grant select, insert on table private.eva_customer_conversation_merges to service_role;

-- ── 4. Mesclagem de um cliente ───────────────────────────────────────────────────────────
-- Escolhe a raiz e mescla as outras conversas abertas (não arquivadas, não mescladas) do
-- mesmo cliente. Ordem da raiz:
--   1. conversa com humano (transferida, pausada ou com a IA pausada por humano);
--   2. p_prefer (a conversa que acabou de nascer);
--   3. a raiz que já tinha a chave;
--   4. a mais recente.
-- Devolve a raiz (ou null se o cliente não tem conversa).
create or replace function private.eva_customer_conversation_adopt(
  p_empresa_id uuid,
  p_customer_key text,
  p_prefer uuid default null,
  p_source text default 'inbound'
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_root uuid;
  v_merged record;
  v_lead uuid;
begin
  if p_empresa_id is null or p_customer_key is null then
    return null;
  end if;
  perform pg_advisory_xact_lock(
    hashtextextended('eva_customer_conversation:' || p_empresa_id::text || ':' || p_customer_key, 0));
  perform set_config('app.eva_customer_conversation_merge', 'on', true);

  select c.id into v_root
    from public.conversations c
   where c.empresa_id = p_empresa_id
     and c.archived_at is null
     and c.merged_into_conversation_id is null
     and private.eva_customer_conversation_key(c.contact_number) = p_customer_key
   order by
     (c.status in ('transferred', 'paused')
       or (c.status = 'active' and c.agent_paused and c.paused_by = 'human')) desc,
     (c.id = p_prefer) desc nulls last,
     (c.customer_key is not null) desc,
     c.last_message_at desc nulls last,
     c.created_at desc,
     c.id
   limit 1;

  if v_root is null then
    perform set_config('app.eva_customer_conversation_merge', 'off', true);
    return null;
  end if;

  for v_merged in
    select c.id, c.status
      from public.conversations c
     where c.empresa_id = p_empresa_id
       and c.archived_at is null
       and c.merged_into_conversation_id is null
       and c.id <> v_root
       and private.eva_customer_conversation_key(c.contact_number) = p_customer_key
     order by c.created_at, c.id
  loop
    update public.conversations
       set customer_key = null,
           merged_into_conversation_id = v_root,
           merged_at = now(),
           merged_previous_status = status,
           status = 'closed',
           is_waiting_reply = false
     where id = v_merged.id;

    -- Quem já estava mesclado nela passa a apontar para a raiz (um nível só).
    update public.conversations
       set merged_into_conversation_id = v_root
     where merged_into_conversation_id = v_merged.id;

    -- A ficha do lead acompanha a conversa quando a raiz ainda não tem ficha.
    v_lead := null;
    if not exists (select 1 from public.crm_leads lead where lead.conversation_id = v_root) then
      update public.crm_leads
         set conversation_id = v_root
       where conversation_id = v_merged.id
      returning id into v_lead;
    end if;

    insert into private.eva_customer_conversation_merges(
      empresa_id, customer_key, root_conversation_id, merged_conversation_id,
      previous_status, moved_lead_id, source)
    values (p_empresa_id, p_customer_key, v_root, v_merged.id, v_merged.status, v_lead,
      coalesce(p_source, 'inbound'));
  end loop;

  update public.conversations
     set customer_key = p_customer_key
   where id = v_root
     and customer_key is distinct from p_customer_key;

  perform set_config('app.eva_customer_conversation_merge', 'off', true);
  return v_root;
end;
$$;
revoke all on function private.eva_customer_conversation_adopt(uuid, text, uuid, text)
  from public, anon, authenticated;
grant execute on function private.eva_customer_conversation_adopt(uuid, text, uuid, text) to service_role;

-- Conversa nova (inbound, disparo, Inbox) de empresa com a flag ligada: entra na linha do
-- tempo do cliente na hora.
create or replace function private.eva_customer_conversation_after_insert()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_key text;
begin
  if new.archived_at is not null or new.merged_into_conversation_id is not null then
    return null;
  end if;
  if not private.eva_chips_flag(new.empresa_id, 'eva.chips_conversa_cliente') then
    return null;
  end if;
  v_key := private.eva_customer_conversation_key(new.contact_number);
  if v_key is null then
    return null;
  end if;
  perform private.eva_customer_conversation_adopt(new.empresa_id, v_key, new.id, 'new_conversation');
  return null;
end;
$$;
revoke all on function private.eva_customer_conversation_after_insert() from public, anon, authenticated;

drop trigger if exists eva_customer_conversation_after_insert on public.conversations;
create trigger eva_customer_conversation_after_insert
  after insert on public.conversations
  for each row execute function private.eva_customer_conversation_after_insert();

-- ── 5. Troca de chip não reescreve o histórico ───────────────────────────────────────────
create or replace function private.eva_sync_conversation_message_source_device()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  -- Conversa por cliente: cada mensagem guarda o chip por onde passou.
  if private.eva_chips_flag(new.empresa_id, 'eva.chips_conversa_cliente') then
    return new;
  end if;
  update public.messages
  set source_device_id = new.device_id
  where conversation_id = new.id and source_device_id is distinct from new.device_id;
  return new;
end;
$$;

-- ── 6. Roteador da entrada ───────────────────────────────────────────────────────────────
-- Mesmo corpo de 20261020210000 com a flag desligada (mais o filtro das mescladas, que só
-- existem com a flag ligada). Com a flag ligada, antes de tudo procura a raiz do cliente na
-- empresa do chip e passa a conversa para este chip. Passa de STABLE para VOLATILE porque
-- com a flag ligada grava (mesclagem e chip atual).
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
begin
 canonical_phone:=regexp_replace(coalesce(p_phone,''),'\D','','g');
 if canonical_phone !~ '^55[1-9][0-9]9[0-9]{8}$' then return query select null::uuid,null::uuid,'invalid_inbound_phone'::text,false; return; end if;

 select assignment.empresa_id into v_empresa_id
   from public.device_empresa_assignments assignment
  where assignment.device_id = p_device_id and assignment.released_at is null
  order by assignment.assigned_at desc nulls last
  limit 1;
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

 return query select c.id,c.agent_id,'conversation'::text,false from public.conversations c join public.agents a on a.id=c.agent_id and a.status='active' where c.device_id=p_device_id and c.archived_at is null and c.merged_into_conversation_id is null and regexp_replace(c.contact_number,'\D','','g')=canonical_phone and c.status in ('active','paused','transferred') order by c.is_waiting_reply desc,c.last_message_at desc nulls last limit 1;
 if found then return; end if;
 return query select null::uuid,campaign.agent_id,'blast'::text,false from public.blast_contacts contact join public.blast_campaigns campaign on campaign.id=contact.campaign_id join public.agents agent on agent.id=campaign.agent_id and agent.status='active' where contact.sent_device_id=p_device_id and contact.status in ('sent','replied','delivery_unknown') and regexp_replace(contact.phone,'\D','','g')=canonical_phone and not exists(select 1 from public.eva_commands reset_command where reset_command.empresa_id=campaign.empresa_id and reset_command.command_type='conversation.history.reset' and reset_command.status='EXECUTED' and coalesce(contact.sent_at,contact.last_attempt_at,'-infinity'::timestamptz)<=reset_command.created_at) order by contact.sent_at desc nulls last,contact.last_attempt_at desc nulls last limit 1;
 if found then return; end if;
 select count(*),(array_agg(binding.agent_id order by binding.created_at))[1] into fallback_count,fallback_agent_id from public.agent_devices binding join public.agents agent on agent.id=binding.agent_id join public.device_empresa_assignments assignment on assignment.device_id=binding.device_id and assignment.empresa_id=agent.empresa_id and assignment.released_at is null join public.pipelines pipeline on pipeline.id=agent.crm_pipeline_id and pipeline.empresa_id=agent.empresa_id and pipeline.archived_at is null where binding.device_id=p_device_id and binding.lifecycle='active' and agent.status='active' and agent.type='receptive' and assignment.product_key is not null and assignment.product_key=pipeline.product_key;
 if fallback_count=1 then return query select null::uuid,fallback_agent_id,'spontaneous_receptive_product_fallback'::text,false;
 elsif fallback_count>1 then return query select null::uuid,null::uuid,'conflict'::text,true;
 else return query select null::uuid,null::uuid,'inactive_conversation_no_product_agent'::text,false; end if;
end $$;
revoke all on function public.resolve_inbound_route(uuid, text) from public, anon, authenticated;
grant execute on function public.resolve_inbound_route(uuid, text) to service_role;

-- ── 7. Mesclagem em lote (prévia por padrão) ─────────────────────────────────────────────
-- Uma empresa por vez, só service_role, idempotente. p_apply = false só conta.
create or replace function private.eva_customer_conversation_merge_20261021(
  p_empresa_id uuid,
  p_apply boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_key text;
  v_customers integer := 0;
  v_conversations integer := 0;
  v_merged_before integer;
  v_merged_after integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_empresa_id is null then
    raise exception 'empresa_required' using errcode = '22023';
  end if;

  select count(*) into v_merged_before
    from public.conversations c
   where c.empresa_id = p_empresa_id and c.merged_into_conversation_id is not null;

  for v_key in
    select private.eva_customer_conversation_key(c.contact_number)
      from public.conversations c
     where c.empresa_id = p_empresa_id
       and c.archived_at is null
       and c.merged_into_conversation_id is null
       and private.eva_customer_conversation_key(c.contact_number) is not null
     group by 1
    having count(*) > 1
  loop
    v_customers := v_customers + 1;
    select v_conversations + count(*) - 1 into v_conversations
      from public.conversations c
     where c.empresa_id = p_empresa_id
       and c.archived_at is null
       and c.merged_into_conversation_id is null
       and private.eva_customer_conversation_key(c.contact_number) = v_key;
    if p_apply then
      perform private.eva_customer_conversation_adopt(p_empresa_id, v_key, null, 'backfill');
    end if;
  end loop;

  select count(*) into v_merged_after
    from public.conversations c
   where c.empresa_id = p_empresa_id and c.merged_into_conversation_id is not null;

  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'applied', p_apply,
    'customersWithSeveralConversations', v_customers,
    'conversationsToMerge', v_conversations,
    'mergedNow', v_merged_after - v_merged_before
  );
end;
$$;
revoke all on function private.eva_customer_conversation_merge_20261021(uuid, boolean)
  from public, anon, authenticated;
grant execute on function private.eva_customer_conversation_merge_20261021(uuid, boolean) to service_role;

commit;
