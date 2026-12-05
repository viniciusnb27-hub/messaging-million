-- Aquecimento observado (Automind) fora do funil, revisar sem perder cliente, tela por chip e ciclo.
--
-- Pedido do dono: monitorar as conversas do aquecimento sem encher o funil e saber quando é
-- cliente querendo comprar e quando é chip sendo maturado; o chip aquece enquanto não dispara.
--
-- Hoje (20261020220000) eva_warmup_observe_inbound trata TODA entrada num chip inscrito no
-- Automind como aquecimento: um cliente real que responde num chip em aquecimento some sem lead.
-- Esta migration acrescenta, atrás de flags DESLIGADAS:
--   * eva.aquecimento_observado: eva_warmup_inbound_decide, só para chip no Automind:
--       - cliente (segue o funil): contato conhecido (conversa, lead, destinatário de campanha) ou
--         número marcado como cliente pelo dono;
--       - aquecimento (fora do funil): número parceiro da lista (dono, Automind ou revisão do dono)
--         ou outro chip da mesma empresa. Nada é aprendido sozinho, muito menos pela saída;
--       - revisar: todo o resto. A conversa e o lead nascem normalmente; só a resposta da IA fica
--         segurada (conversa pausada por humano) até o dono decidir ou o prazo de 2 h vencer. No
--         prazo, ou com "é cliente", a IA responde a mensagem segurada; com "é aquecimento", a
--         conversa fecha e o lead é arquivado.
--     O aquecimento grava só em private.eva_warmup_observed_messages (texto até 1000 caracteres,
--     retenção de 15 dias, LGPD) e não cria lead, conversa, resposta de IA nem conta em campanha.
--   * eva.aquecimento_revisar_llm: a sugestão do LLM curto para os itens de revisar sai de uma
--     fila (eva_warmup_review_claim / _suggest), nunca do webhook. Sugestão não decide nada.
--   * eva.aquecimento_ciclo (exige eva.aquecimento_observado): eva_automind_cycle_plan tira do
--     Automind o chip que entrou em disparo (trigger dispatch) e devolve ao aquecimento o chip
--     ocioso há X horas (trigger cycle), nunca com rotação de vendas, campanha agendada ou
--     conversa ao vivo. O efeito externo continua atrás de AUTOMIND_WARMUP_ENABLED e de
--     AUTOMIND_WARMUP_CYCLE_ENABLED.
-- Flag desligada = comportamento de hoje, sem gravação nova.
--
-- SECURITY DEFINER (justificativa): as tabelas ficam no schema private e a Edge roda com
-- service_role; as funções de serviço recusam outro papel e o EXECUTE é só do service_role. As da
-- tela conferem integrations.read (leitura, sem texto) ou o dono C-Level (texto e ações) e o
-- EXECUTE é só do authenticated. Nenhuma recebe GRANT para anon. search_path vazio, tudo
-- qualificado.
-- dono: Ederson (Diretoria) liga e desliga eva.aquecimento_observado, eva.aquecimento_revisar_llm e
-- eva.aquecimento_ciclo com o coordenador.
-- Nenhuma chamada a provedor, mensagem ou cobrança sai desta migration.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled) values
  ('eva.aquecimento_observado', false),
  ('eva.aquecimento_revisar_llm', false),
  ('eva.aquecimento_ciclo', false)
on conflict (flag_key) do nothing;

-- Triggers novos do ciclo: dispatch (saiu porque entrou em disparo) e cycle (voltou ocioso).
alter table private.eva_automind_enrollments
  drop constraint if exists eva_automind_enrollments_last_trigger_check;
alter table private.eva_automind_enrollments
  add constraint eva_automind_enrollments_last_trigger_check
  check (last_trigger in ('manual', 'kill_switch', 'retired', 'ready', 'dispatch', 'cycle'));

-- ── Tabelas ──────────────────────────────────────────────────────────────────────────────────
create table if not exists private.eva_warmup_observed_messages (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  device_id uuid not null references public.devices(id) on delete cascade,
  partner_key text not null check (partner_key ~ '^[0-9]{6,20}$'),
  direction text not null check (direction in ('in', 'out')),
  -- warmup = tráfego do aquecimento; review = número novo num chip em aquecimento, com conversa e
  -- lead no funil e só a IA segurada; customer = alerta de cliente num chip em aquecimento (sem
  -- texto: a mensagem seguiu o funil).
  classification text not null check (classification in ('warmup', 'review', 'customer')),
  review_status text check (review_status in ('pending', 'customer', 'warmup')),
  review_due_at timestamptz,
  resolved_at timestamptz,
  resolved_by uuid references auth.users(id) on delete set null,
  suggestion text check (suggestion in ('robot', 'human', 'unsure')),
  suggestion_source text check (suggestion_source in ('rule', 'llm')),
  conversation_id uuid references public.conversations(id) on delete set null,
  message_id uuid,
  reason text not null check (reason ~ '^[a-z0-9_]{1,60}$'),
  text_content text check (text_content is null or length(text_content) <= 1000),
  external_id text check (external_id is null or length(external_id) between 1 and 200),
  observed_at timestamptz not null default now(),
  check ((classification = 'review') = (review_status is not null)),
  check (classification <> 'review' or review_due_at is not null),
  check (classification <> 'customer' or text_content is null)
);
create unique index if not exists eva_warmup_observed_messages_external_uidx
  on private.eva_warmup_observed_messages (device_id, external_id) where external_id is not null;
create index if not exists eva_warmup_observed_messages_device_idx
  on private.eva_warmup_observed_messages (empresa_id, device_id, observed_at desc);
create index if not exists eva_warmup_observed_messages_partner_idx
  on private.eva_warmup_observed_messages (empresa_id, partner_key, observed_at desc);
create index if not exists eva_warmup_observed_messages_purge_idx
  on private.eva_warmup_observed_messages (observed_at);
create index if not exists eva_warmup_observed_messages_pending_idx
  on private.eva_warmup_observed_messages (review_due_at) where review_status = 'pending';

-- Lista de parceiros: só o dono (manual ou ao revisar) ou a lista do Automind. Nada é aprendido.
create table if not exists private.eva_warmup_partner_numbers (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  partner_key text not null check (partner_key ~ '^[0-9]{6,20}$'),
  kind text not null check (kind in ('partner', 'customer')),
  source text not null check (source in ('manual', 'automind', 'review')),
  reason text check (reason is null or length(reason) between 1 and 500),
  set_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (empresa_id, partner_key)
);

alter table private.eva_warmup_observed_messages enable row level security;
alter table private.eva_warmup_partner_numbers enable row level security;
revoke all on private.eva_warmup_observed_messages from public, anon, authenticated;
revoke all on private.eva_warmup_partner_numbers from public, anon, authenticated;
grant all on private.eva_warmup_observed_messages to service_role;
grant all on private.eva_warmup_partner_numbers to service_role;
drop policy if exists eva_warmup_observed_messages_service_only on private.eva_warmup_observed_messages;
create policy eva_warmup_observed_messages_service_only on private.eva_warmup_observed_messages
  for all to service_role using (true) with check (true);
drop policy if exists eva_warmup_partner_numbers_service_only on private.eva_warmup_partner_numbers;
create policy eva_warmup_partner_numbers_service_only on private.eva_warmup_partner_numbers
  for all to service_role using (true) with check (true);

-- ── Auxiliares ───────────────────────────────────────────────────────────────────────────────
-- Chave do número: só dígitos; celular BR com o 9 vira a forma sem o 9 só quando o helper da faixa
-- de celular devolve esse mesmo 9 (os dois formatos que o WhatsApp devolve casam; fixo fica igual).
create or replace function private.eva_warmup_phone_key(p_phone text)
returns text language sql stable security invoker set search_path = '' as $$
  select case
    when d ~ '^55[0-9]{2}9[0-9]{8}$'
         and private.eva_br_mobile_ninth_digit(left(d, 4) || substr(d, 6)) = d
      then left(d, 4) || substr(d, 6)
    else d end
  from (select pg_catalog.regexp_replace(coalesce(p_phone, ''), '\D', '', 'g') as d) s;
$$;

-- As duas formas (com e sem o 9) de uma chave, para busca por índice em contact_number. O 9 só
-- entra pelo helper da faixa de celular (fixo continua com 12 dígitos).
create or replace function private.eva_warmup_phone_variants(p_key text)
returns text[] language sql stable security invoker set search_path = '' as $$
  select array[p_key, m, '+' || p_key, '+' || m]
  from (select coalesce(private.eva_br_mobile_ninth_digit(p_key), p_key) as m) s;
$$;

-- Chip ainda falando com o Automind (mesma regra de stillInAutomind no TS).
create or replace function private.eva_warmup_in_automind(p_device_id uuid)
returns boolean language sql stable security invoker set search_path = '' as $$
  select exists (select 1 from private.eva_automind_enrollments e
                  where e.device_id = p_device_id
                    and (e.status in ('enrolling', 'enrolled', 'removing', 'unknown')
                         or (e.status = 'error' and e.last_operation = 'remove')));
$$;

revoke all on function private.eva_warmup_phone_key(text) from public, anon, authenticated;
revoke all on function private.eva_warmup_phone_variants(text) from public, anon, authenticated;
revoke all on function private.eva_warmup_in_automind(uuid) from public, anon, authenticated;

-- Fecha os itens de revisar de um número: "customer" devolve a conversa à IA e enfileira a resposta
-- da última mensagem segurada; "warmup" fecha a conversa e arquiva o lead que ela criou.
create or replace function private.eva_warmup_review_release(
  p_empresa_id uuid, p_partner_key text, p_as text, p_user uuid
) returns integer
language plpgsql security invoker set search_path = '' as $$
declare
  v_count integer;
  v_last private.eva_warmup_observed_messages;
  v_conv public.conversations;
begin
  select * into v_last from private.eva_warmup_observed_messages o
   where o.empresa_id = p_empresa_id and o.partner_key = p_partner_key and o.review_status = 'pending'
   order by (o.conversation_id is null), o.observed_at desc limit 1;
  update private.eva_warmup_observed_messages o
     set review_status = p_as, resolved_at = now(), resolved_by = p_user,
         text_content = case when p_as = 'customer' then null else o.text_content end
   where o.empresa_id = p_empresa_id and o.partner_key = p_partner_key and o.review_status = 'pending';
  get diagnostics v_count = row_count;
  if v_count = 0 or v_last.conversation_id is null then
    return v_count;
  end if;
  select * into v_conv from public.conversations c
   where c.id = v_last.conversation_id and c.empresa_id = p_empresa_id;
  if v_conv.id is null then
    return v_count;
  end if;
  if p_as = 'customer' then
    update public.conversations c
       set agent_paused = false, paused_by = 'none'
     where c.id = v_conv.id and c.agent_paused and c.paused_by = 'human';
    if v_last.message_id is not null and v_conv.agent_id is not null and v_conv.archived_at is null then
      perform public.enqueue_agent_message_job(v_last.message_id, v_conv.id, v_conv.agent_id, v_conv.device_id);
    end if;
  else
    update public.conversations c
       set status = 'closed', agent_paused = true, paused_by = 'human', is_waiting_reply = false
     where c.id = v_conv.id;
    update public.crm_leads l
       set lifecycle_status = 'archived', updated_at = now()
     where l.conversation_id = v_conv.id and l.empresa_id = p_empresa_id
       and l.lifecycle_status = 'active';
  end if;
  return v_count;
end;
$$;
revoke all on function private.eva_warmup_review_release(uuid, text, text, uuid) from public, anon, authenticated;

-- Prazo da revisão: vencido, vale "é cliente" (nunca se descarta cliente).
create or replace function private.eva_warmup_review_expire(p_empresa_id uuid)
returns integer
language plpgsql security invoker set search_path = '' as $$
declare
  v_pair record;
  v_total integer := 0;
begin
  for v_pair in
    select distinct o.empresa_id, o.partner_key from private.eva_warmup_observed_messages o
     where o.review_status = 'pending' and o.review_due_at < now()
       and (p_empresa_id is null or o.empresa_id = p_empresa_id)
  loop
    v_total := v_total
      + private.eva_warmup_review_release(v_pair.empresa_id, v_pair.partner_key, 'customer', null);
  end loop;
  return v_total;
end;
$$;
revoke all on function private.eva_warmup_review_expire(uuid) from public, anon, authenticated;

-- ── Entrada: decide aquecimento × cliente × revisar ──────────────────────────────────────────
-- p_verdict é só a dica da regra barata da Edge (regex), guardada como sugestão; não decide nada.
create or replace function public.eva_warmup_inbound_decide(
  p_device_id uuid,
  p_phone text,
  p_direction text,
  p_text text,
  p_external_id text,
  p_verdict text default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_key text := private.eva_warmup_phone_key(p_phone);
  v_variants text[];
  v_empresa uuid;
  v_kind text;
  v_prev private.eva_warmup_observed_messages;
  v_legacy jsonb;
  v_text text := nullif(left(btrim(coalesce(p_text, '')), 1000), '');
  v_ext text := nullif(left(btrim(coalesce(p_external_id, '')), 200), '');
  v_reason text;
  v_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_device_id is null or p_direction is null or p_direction not in ('in', 'out') then
    raise exception 'Invalid warm-up observation' using errcode = '22023';
  end if;
  if p_verdict is not null and p_verdict not in ('robot', 'human', 'unsure') then
    raise exception 'Invalid verdict' using errcode = '22023';
  end if;

  select coalesce(
    (select e.empresa_id from private.eva_automind_enrollments e where e.device_id = p_device_id),
    (select m.empresa_id from private.eva_warmup_pool_members m where m.device_id = p_device_id))
    into v_empresa;

  -- Flag desligada (ou chip fora do aquecimento): exatamente o comportamento de antes.
  if v_empresa is null or not private.eva_patient_plan_flag(v_empresa, 'eva.aquecimento_observado') then
    if p_direction = 'out' then
      return jsonb_build_object('decision', 'ignored', 'reason', 'flag_off');
    end if;
    v_legacy := public.eva_warmup_observe_inbound(p_device_id, p_phone);
    return jsonb_build_object(
      'decision', case when (v_legacy->>'warmup')::boolean then 'warmup' else 'customer' end,
      'reason', 'legacy');
  end if;

  -- Prazo vencido na empresa: libera para a IA antes de decidir a mensagem nova.
  perform private.eva_warmup_review_expire(v_empresa);

  if not private.eva_warmup_in_automind(p_device_id) then
    if p_direction = 'out' then
      return jsonb_build_object('decision', 'ignored', 'reason', 'not_warming');
    end if;
    -- Pool interno (chip para chip, aposentado) continua valendo.
    v_legacy := public.eva_warmup_observe_inbound(p_device_id, p_phone);
    return jsonb_build_object(
      'decision', case when (v_legacy->>'warmup')::boolean then 'warmup' else 'customer' end,
      'reason', 'not_warming');
  end if;

  if v_key = '' or v_key !~ '^[0-9]{6,20}$' then
    return jsonb_build_object('decision', case when p_direction = 'in' then 'customer' else 'ignored' end,
      'reason', 'no_phone');
  end if;
  v_variants := private.eva_warmup_phone_variants(v_key);
  -- Retenção de 15 dias também por chip, mesmo sem o sweep do Automind rodando.
  delete from private.eva_warmup_observed_messages o
   where o.empresa_id = v_empresa and o.device_id = p_device_id
     and o.observed_at < now() - interval '15 days'
     and coalesce(o.review_status, '') <> 'pending';

  -- Reentrega do webhook: mesma decisão de antes, sem gravar de novo.
  if v_ext is not null then
    select * into v_prev from private.eva_warmup_observed_messages o
     where o.device_id = p_device_id and o.external_id = v_ext;
    if v_prev.id is not null then
      return jsonb_build_object('decision',
        case when v_prev.classification = 'review' and v_prev.review_status <> 'pending' then 'customer'
             else v_prev.classification end,
        'reason', 'duplicate', 'observedId', v_prev.id);
    end if;
  end if;

  select p.kind into v_kind from private.eva_warmup_partner_numbers p
   where p.empresa_id = v_empresa and p.partner_key = v_key;

  -- 1. Cliente: marcado pelo dono, ou contato conhecido (conversa, lead, campanha).
  if v_kind = 'customer'
     or exists (select 1 from public.conversations c
                 where c.empresa_id = v_empresa and c.contact_number = any (v_variants))
     or exists (select 1 from public.crm_leads l
                 where l.empresa_id = v_empresa and l.contact_number = any (v_variants))
     or exists (select 1 from public.crm_campaign_snapshot_recipients r
                 where r.empresa_id = v_empresa and r.destination_normalized = any (v_variants)) then
    if p_direction = 'out' then
      return jsonb_build_object('decision', 'ignored', 'reason', 'known_contact');
    end if;
    v_reason := case when v_kind = 'customer' then 'owner_marked_customer' else 'known_contact' end;
    insert into private.eva_warmup_observed_messages(empresa_id, device_id, partner_key, direction,
      classification, reason, external_id)
    values (v_empresa, p_device_id, v_key, 'in', 'customer', v_reason, v_ext)
    on conflict do nothing;
    return jsonb_build_object('decision', 'customer', 'reason', v_reason);
  end if;

  -- 2. Parceiro: só a lista (dono, Automind, revisão) ou outro chip da mesma empresa.
  if v_kind = 'partner' then
    v_reason := 'partner_list';
  elsif exists (select 1 from public.devices d
                  join public.device_empresa_assignments x
                    on x.device_id = d.id and x.empresa_id = v_empresa and x.released_at is null
                 where d.id <> p_device_id
                   and private.eva_warmup_phone_key(d.phone_number) = v_key) then
    v_reason := 'own_chip';
  end if;

  if v_reason is not null or p_direction = 'out' then
    -- Saída para número fora do CRM só é observada (não torna o número parceiro).
    v_reason := coalesce(v_reason, 'outbound_unconfirmed');
    insert into private.eva_warmup_observed_messages(empresa_id, device_id, partner_key, direction,
      classification, reason, text_content, external_id)
    values (v_empresa, p_device_id, v_key, p_direction, 'warmup', v_reason, v_text, v_ext)
    on conflict do nothing;
    return jsonb_build_object('decision', 'warmup', 'reason', v_reason);
  end if;

  -- 3. Todo o resto vai para revisar: a Edge segue o funil (conversa e lead) e segura a IA.
  insert into private.eva_warmup_observed_messages(empresa_id, device_id, partner_key, direction,
    classification, review_status, review_due_at, suggestion, suggestion_source, reason,
    text_content, external_id)
  values (v_empresa, p_device_id, v_key, 'in', 'review', 'pending', now() + interval '2 hours',
    p_verdict, case when p_verdict is not null then 'rule' end, 'new_number_on_warming_chip', v_text, v_ext)
  on conflict do nothing
  returning id into v_id;
  return jsonb_build_object('decision', 'review', 'reason', 'new_number_on_warming_chip', 'observedId', v_id);
end;
$$;

-- Edge, depois de gravar conversa, mensagem e lead: segura a IA da conversa do item de revisar.
create or replace function public.eva_warmup_review_hold(
  p_observed_id uuid, p_conversation_id uuid, p_message_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row private.eva_warmup_observed_messages;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_row from private.eva_warmup_observed_messages o
   where o.id = p_observed_id and o.classification = 'review' for update;
  if v_row.id is null or v_row.review_status <> 'pending'
     or not exists (select 1 from public.conversations c
                     where c.id = p_conversation_id and c.empresa_id = v_row.empresa_id) then
    return jsonb_build_object('held', false);
  end if;
  update private.eva_warmup_observed_messages o
     set conversation_id = p_conversation_id, message_id = p_message_id
   where o.id = v_row.id;
  update public.conversations c
     set agent_paused = true, paused_by = 'human', is_waiting_reply = false
   where c.id = p_conversation_id and not c.agent_paused;
  return jsonb_build_object('held', true, 'dueAt', v_row.review_due_at);
end;
$$;

-- Fila do LLM curto (fora do webhook): itens pendentes sem sugestão do LLM, com a flag ligada.
create or replace function public.eva_warmup_review_claim(p_limit integer default 20)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'text', o.text_content)), '[]'::jsonb)
    from (select o.id, o.text_content from private.eva_warmup_observed_messages o
           where o.review_status = 'pending' and coalesce(o.suggestion_source, '') <> 'llm'
             and o.text_content is not null
             and private.eva_patient_plan_flag(o.empresa_id, 'eva.aquecimento_revisar_llm')
           order by o.observed_at
           limit greatest(1, least(coalesce(p_limit, 20), 50))) o);
end;
$$;

create or replace function public.eva_warmup_review_suggest(p_observed_id uuid, p_verdict text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_verdict is null or p_verdict not in ('robot', 'human', 'unsure') then
    raise exception 'Invalid verdict' using errcode = '22023';
  end if;
  update private.eva_warmup_observed_messages o
     set suggestion = p_verdict, suggestion_source = 'llm'
   where o.id = p_observed_id and o.review_status = 'pending';
  return jsonb_build_object('ok', found);
end;
$$;

-- Retenção curta (LGPD) e prazo da revisão: o sweep chama uma vez por ciclo.
create or replace function public.eva_warmup_observed_purge(p_days integer default 15)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  perform private.eva_warmup_review_expire(null);
  delete from private.eva_warmup_observed_messages
   where observed_at < now() - make_interval(days => greatest(1, least(coalesce(p_days, 15), 15)))
     and coalesce(review_status, '') <> 'pending';
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- ── Tela ─────────────────────────────────────────────────────────────────────────────────────
create or replace function private.eva_warmup_observed_reader(p_empresa_id uuid)
returns boolean language plpgsql stable security invoker set search_path = '' as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role'
     or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user) then
    raise exception 'Warm-up observation access denied' using errcode = '42501';
  end if;
  return coalesce(private.eva_is_c_level_owner(v_user), false)
     and private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user);
end;
$$;
revoke all on function private.eva_warmup_observed_reader(uuid) from public, anon, authenticated;

-- Texto e número completo só para o dono; integrations.read vê volume, estado e alertas.
create or replace function public.eva_warmup_observed_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner boolean := private.eva_warmup_observed_reader(p_empresa_id);
begin
  return jsonb_build_object(
    'enabled', private.eva_patient_plan_flag(p_empresa_id, 'eva.aquecimento_observado'),
    'llmEnabled', private.eva_patient_plan_flag(p_empresa_id, 'eva.aquecimento_revisar_llm'),
    'cycleEnabled', private.eva_patient_plan_flag(p_empresa_id, 'eva.aquecimento_ciclo'),
    'ownerCanManage', v_owner,
    'retentionDays', 15,
    'chips', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'deviceId', d.id, 'name', d.name, 'phoneSuffix', right(coalesce(d.phone_number, ''), 4),
        'connected', d.status = 'connected',
        'state', case when private.eva_warmup_in_automind(d.id) then 'aquecendo'
                      when x.last_dispatch_at > now() - interval '6 hours'
                        or exists (select 1 from public.agent_devices b
                                    where b.device_id = d.id and b.lifecycle in ('active', 'draining'))
                        then 'em_disparo'
                      else 'pausado' end,
        'automindStatus', coalesce(e.status, 'none'),
        'lastDispatchAt', x.last_dispatch_at,
        'perDay', (
          select coalesce(jsonb_agg(jsonb_build_object('day', g.day::date,
            'inbound', (select count(*) from private.eva_warmup_observed_messages o
                         where o.empresa_id = p_empresa_id and o.device_id = d.id
                           and o.classification = 'warmup' and o.direction = 'in'
                           and o.observed_at >= g.day and o.observed_at < g.day + interval '1 day'),
            'outbound', (select count(*) from private.eva_warmup_observed_messages o
                          where o.empresa_id = p_empresa_id and o.device_id = d.id
                            and o.classification = 'warmup' and o.direction = 'out'
                            and o.observed_at >= g.day and o.observed_at < g.day + interval '1 day'))
            order by g.day desc), '[]'::jsonb)
          from pg_catalog.generate_series(date_trunc('day', now()) - interval '6 days',
                                          date_trunc('day', now()), interval '1 day') as g(day)
        ),
        'conversations', (
          select coalesce(jsonb_agg(jsonb_build_object(
            'partnerPhone', case when v_owner then c.partner_key else '••••' || right(c.partner_key, 4) end,
            'lastAt', c.last_at, 'messages', c.n,
            'lastText', case when v_owner then c.last_text end,
            'partnerKind', coalesce(c.kind, 'unconfirmed')) order by c.last_at desc), '[]'::jsonb)
          from (
            select o.partner_key, max(o.observed_at) as last_at, count(*) as n,
                   (array_agg(o.text_content order by o.observed_at desc))[1] as last_text,
                   (select 'partner' from private.eva_warmup_partner_numbers p
                     where p.empresa_id = p_empresa_id and p.partner_key = o.partner_key and p.kind = 'partner') as kind
              from private.eva_warmup_observed_messages o
             where o.empresa_id = p_empresa_id and o.device_id = d.id and o.classification = 'warmup'
             group by o.partner_key
             order by max(o.observed_at) desc
             limit 20
          ) c
        ),
        'alerts', (
          select coalesce(jsonb_agg(a.alert), '[]'::jsonb) from (
            select jsonb_build_object('kind', 'cliente_em_aquecimento', 'at', max(o.observed_at),
              'detail', count(*) || ' mensagem(ns) de cliente neste chip em aquecimento nas últimas 48 h') as alert
              from private.eva_warmup_observed_messages o
             where o.empresa_id = p_empresa_id and o.device_id = d.id and o.classification = 'customer'
               and o.observed_at > now() - interval '48 hours'
            having count(*) > 0
            union all
            select jsonb_build_object('kind', 'revisar', 'at', min(o.review_due_at),
              'detail', count(*) || ' número(s) novo(s) aguardando revisão; a IA responde sozinha no prazo de 2 h')
              from private.eva_warmup_observed_messages o
             where o.empresa_id = p_empresa_id and o.device_id = d.id and o.review_status = 'pending'
               and o.review_due_at >= now()
            having count(*) > 0
            union all
            select jsonb_build_object('kind', 'revisar_atrasado', 'at', min(o.review_due_at),
              'detail', count(*) || ' revisão(ões) com prazo vencido, à espera do próximo ciclo')
              from private.eva_warmup_observed_messages o
             where o.empresa_id = p_empresa_id and o.device_id = d.id and o.review_status = 'pending'
               and o.review_due_at < now()
            having count(*) > 0
            union all
            select jsonb_build_object('kind', 'bloqueio', 'at', d.last_health_check_at,
              'detail', 'Chip ' || coalesce(d.status, 'sem status')
                || coalesce(' (' || d.last_error_code || ')', ''))
             where d.status is distinct from 'connected' or d.last_error_code is not null
                or coalesce(d.failure_streak, 0) > 0
            union all
            select jsonb_build_object('kind', 'sem_trafego', 'at', null,
              'detail', 'Inscrito no Automind sem mensagens de aquecimento nas últimas 24 h')
             where e.status = 'enrolled' and e.enrolled_at < now() - interval '24 hours'
               and not exists (select 1 from private.eva_warmup_observed_messages o
                                where o.device_id = d.id and o.classification = 'warmup'
                                  and o.observed_at > now() - interval '24 hours')
          ) a
        )
      ) order by d.name), '[]'::jsonb)
      from public.devices d
      left join private.eva_automind_enrollments e on e.device_id = d.id
      left join lateral (select max(m.created_at) as last_dispatch_at
                           from public.message_delivery_outbox m where m.device_id = d.id) x on true
      where exists (select 1 from private.eva_warmup_pool_members pm
                     where pm.device_id = d.id and pm.empresa_id = p_empresa_id and pm.active)
         or e.empresa_id = p_empresa_id
    ),
    'reviews', (
      select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'deviceId', r.device_id,
        'partnerPhone', case when v_owner then r.partner_key else '••••' || right(r.partner_key, 4) end,
        'observedAt', r.observed_at, 'dueAt', r.review_due_at,
        'text', case when v_owner then r.text_content end,
        'suggestion', r.suggestion, 'reason', r.reason)
        order by r.observed_at desc), '[]'::jsonb)
      from (select * from private.eva_warmup_observed_messages o
             where o.empresa_id = p_empresa_id and o.review_status = 'pending'
             order by o.observed_at desc limit 50) r
    )
  );
end;
$$;

create or replace function public.eva_warmup_observed_thread(
  p_empresa_id uuid, p_device_id uuid, p_partner_phone text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner boolean := private.eva_warmup_observed_reader(p_empresa_id);
  v_key text := private.eva_warmup_phone_key(p_partner_phone);
begin
  if v_key !~ '^[0-9]{6,20}$' then
    raise exception 'Invalid phone' using errcode = '22023';
  end if;
  -- Quem não é dono só vê o número mascarado na tela; aqui recebe direção e horário, sem texto.
  return jsonb_build_object('messages', (
    select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'direction', t.direction,
      'observedAt', t.observed_at, 'text', case when v_owner then t.text_content end,
      'classification', t.classification)
      order by t.observed_at), '[]'::jsonb)
    from (select * from private.eva_warmup_observed_messages o
           where o.empresa_id = p_empresa_id and o.device_id = p_device_id and o.partner_key = v_key
             and o.classification in ('warmup', 'review')
           order by o.observed_at desc limit 200) t));
end;
$$;

create or replace function public.eva_warmup_review_resolve(
  p_empresa_id uuid, p_observed_id uuid, p_as text, p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := private.eva_chip_pipeline_require_owner(p_empresa_id);
  v_row private.eva_warmup_observed_messages;
  v_count integer;
begin
  if p_as is null or p_as not in ('customer', 'warmup')
     or length(btrim(coalesce(p_reason, ''))) not between 1 and 500 then
    raise exception 'Invalid review resolution' using errcode = '22023';
  end if;
  select * into v_row from private.eva_warmup_observed_messages o
   where o.id = p_observed_id and o.empresa_id = p_empresa_id and o.review_status = 'pending'
   for update;
  if v_row.id is null then
    raise exception 'Review item not found' using errcode = '22023';
  end if;
  insert into private.eva_warmup_partner_numbers(empresa_id, partner_key, kind, source, reason, set_by)
  values (p_empresa_id, v_row.partner_key, case when p_as = 'customer' then 'customer' else 'partner' end,
          'review', btrim(p_reason), v_user)
  on conflict (empresa_id, partner_key) do update
    set kind = excluded.kind, source = 'review', reason = excluded.reason,
        set_by = excluded.set_by, updated_at = now();
  v_count := private.eva_warmup_review_release(p_empresa_id, v_row.partner_key, p_as, v_user);
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa_id, 'warmup_observed', v_row.id, 'WARMUP_REVIEW_RESOLVED', 'CHIP_WARMUP_AUTOMIND',
          jsonb_build_object('deviceId', v_row.device_id, 'as', p_as, 'items', v_count, 'externalEffects', false), v_user);
  return jsonb_build_object('ok', true, 'items', v_count);
end;
$$;

create or replace function public.eva_warmup_partner_set(
  p_empresa_id uuid, p_phone text, p_kind text, p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := private.eva_chip_pipeline_require_owner(p_empresa_id);
  v_key text := private.eva_warmup_phone_key(p_phone);
begin
  if v_key !~ '^[0-9]{6,20}$' or p_kind is null or p_kind not in ('partner', 'customer')
     or length(btrim(coalesce(p_reason, ''))) not between 1 and 500 then
    raise exception 'Invalid partner number' using errcode = '22023';
  end if;
  insert into private.eva_warmup_partner_numbers(empresa_id, partner_key, kind, source, reason, set_by)
  values (p_empresa_id, v_key, p_kind, 'manual', btrim(p_reason), v_user)
  on conflict (empresa_id, partner_key) do update
    set kind = excluded.kind, source = 'manual', reason = excluded.reason,
        set_by = excluded.set_by, updated_at = now();
  return jsonb_build_object('ok', true);
end;
$$;

-- ── Ciclo automático ─────────────────────────────────────────────────────────────────────────
-- Remoção automática aceita também `dispatch` (chip entrou em disparo). Igual a 20261020220000
-- no resto, agora com search_path vazio.
create or replace function public.eva_automind_remove_begin(
  p_empresa_id uuid,
  p_device_id uuid,
  p_attempt_key uuid,
  p_trigger text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid;
  v_e private.eva_automind_enrollments;
begin
  if p_trigger is null or p_trigger not in ('manual', 'kill_switch', 'retired', 'ready', 'dispatch') then
    raise exception 'Invalid removal trigger' using errcode = '22023';
  end if;
  if p_attempt_key is null then
    raise exception 'Attempt key required' using errcode = '22023';
  end if;
  if p_trigger = 'manual' then
    v_user := private.eva_chip_pipeline_require_owner(p_empresa_id);
  elsif coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required for automatic removal' using errcode = '42501';
  end if;

  update private.eva_automind_enrollments e
     set status = 'removing',
         last_operation = 'remove',
         last_trigger = p_trigger,
         attempt_key = p_attempt_key,
         error_code = null,
         actor_user_id = v_user,
         updated_at = now()
   where e.device_id = p_device_id and e.empresa_id = p_empresa_id
     and (e.status = 'enrolled'
          or (p_trigger = 'manual' and (e.status in ('unknown', 'error')
              or (e.status in ('enrolling', 'removing') and e.updated_at < now() - interval '10 minutes'))))
  returning * into v_e;

  if v_e.id is null then
    return jsonb_build_object('allowed', false, 'externalEffects', false,
      'status', coalesce((select x.status from private.eva_automind_enrollments x
                           where x.device_id = p_device_id and x.empresa_id = p_empresa_id), 'none'));
  end if;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa_id, 'automind_enrollment', v_e.id, 'AUTOMIND_REMOVE_REQUESTED', 'CHIP_WARMUP_AUTOMIND',
          jsonb_build_object('deviceId', p_device_id, 'trigger', p_trigger, 'externalEffects', false), v_user);
  return jsonb_build_object('allowed', true, 'attemptKey', v_e.attempt_key, 'deviceId', v_e.device_id,
    'instanceName', v_e.instance_name, 'runtimeProvider', v_e.runtime_provider, 'status', v_e.status,
    'externalEffects', false);
end;
$$;

-- Chip em uso pela venda: rotação ativa ou drenando, campanha pendente/rodando/pausada, ou conversa
-- ativa com mensagem nas últimas p_idle_hours.
create or replace function private.eva_automind_chip_busy(p_device_id uuid, p_idle_hours integer)
returns boolean language sql stable security invoker set search_path = '' as $$
  select exists (select 1 from public.agent_devices b
                  where b.device_id = p_device_id and b.lifecycle in ('active', 'draining'))
      or exists (select 1 from public.blast_campaigns c
                  where c.device_id = p_device_id and c.archived_at is null
                    and c.status in ('pending', 'running', 'paused'))
      or exists (select 1 from public.conversations v
                  where v.device_id = p_device_id and v.status = 'active' and v.archived_at is null
                    and v.last_message_at > now() - make_interval(hours => p_idle_hours))
      or exists (select 1 from public.message_delivery_outbox o
                  where o.device_id = p_device_id
                    and o.created_at > now() - make_interval(hours => p_idle_hours));
$$;
revoke all on function private.eva_automind_chip_busy(uuid, integer) from public, anon, authenticated;

-- Chip apto a voltar ao aquecimento: já esteve no Automind, saiu por disparo ou por ter cumprido
-- os dias (nunca por decisão do dono, orçamento ou aposentadoria), está no pool, conectado,
-- ocioso há p_idle_hours e fora de qualquer uso de venda.
create or replace function private.eva_automind_cycle_idle(
  p_empresa_id uuid, p_device_id uuid, p_idle_hours integer
) returns boolean language sql stable security invoker set search_path = '' as $$
  select private.eva_patient_plan_flag(p_empresa_id, 'eva.aquecimento_ciclo')
     and private.eva_patient_plan_flag(p_empresa_id, 'eva.aquecimento_observado')
     and private.eva_warmup_enabled(p_empresa_id)
     and exists (select 1 from private.eva_automind_enrollments e
                  where e.device_id = p_device_id and e.empresa_id = p_empresa_id
                    and e.status = 'removed' and e.last_trigger in ('dispatch', 'ready')
                    and coalesce(e.removed_at, e.updated_at) < now() - make_interval(hours => p_idle_hours))
     and exists (select 1 from private.eva_warmup_pool_members m
                  where m.device_id = p_device_id and m.empresa_id = p_empresa_id and m.active)
     and exists (select 1 from public.device_empresa_assignments x
                  where x.device_id = p_device_id and x.empresa_id = p_empresa_id and x.released_at is null)
     and exists (select 1 from public.devices d
                  where d.id = p_device_id and d.status = 'connected' and lower(coalesce(d.provider, '')) = 'uazapi')
     and not private.eva_automind_chip_busy(p_device_id, p_idle_hours);
$$;
revoke all on function private.eva_automind_cycle_idle(uuid, uuid, integer) from public, anon, authenticated;

create or replace function public.eva_automind_cycle_plan(p_idle_hours integer default 6, p_limit integer default 20)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_idle integer := greatest(1, least(coalesce(p_idle_hours, 6), 168));
  v_limit integer := greatest(1, least(coalesce(p_limit, 20), 100));
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  return jsonb_build_object(
    -- Entrou em disparo: envio pela EVA nos últimos 30 min ou campanha pendente/rodando no chip.
    'remove', (
      select coalesce(jsonb_agg(jsonb_build_object('empresaId', s.empresa_id, 'deviceId', s.device_id)), '[]'::jsonb)
      from (select e.empresa_id, e.device_id from private.eva_automind_enrollments e
             where e.status = 'enrolled'
               and private.eva_patient_plan_flag(e.empresa_id, 'eva.aquecimento_ciclo')
               and private.eva_patient_plan_flag(e.empresa_id, 'eva.aquecimento_observado')
               and (exists (select 1 from public.message_delivery_outbox o
                             where o.device_id = e.device_id and o.created_at > now() - interval '30 minutes')
                    or exists (select 1 from public.blast_campaigns c
                                where c.device_id = e.device_id and c.archived_at is null
                                  and c.status in ('pending', 'running')))
             order by e.updated_at limit v_limit) s),
    'enroll', (
      select coalesce(jsonb_agg(jsonb_build_object('empresaId', s.empresa_id, 'deviceId', s.device_id)), '[]'::jsonb)
      from (select e.empresa_id, e.device_id from private.eva_automind_enrollments e
             where e.status = 'removed' and e.last_trigger in ('dispatch', 'ready')
               and private.eva_automind_cycle_idle(e.empresa_id, e.device_id, v_idle)
             order by e.updated_at limit v_limit) s));
end;
$$;

-- Volta ao aquecimento sem clique: só o service role, só com o ciclo ligado e só para o chip que
-- o próprio ciclo (ou o fim dos dias) tirou e que está fora de qualquer uso de venda.
create or replace function public.eva_automind_cycle_enroll_begin(
  p_empresa_id uuid, p_device_id uuid, p_attempt_key uuid, p_idle_hours integer default 6
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_e private.eva_automind_enrollments;
  v_idle integer := greatest(1, least(coalesce(p_idle_hours, 6), 168));
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_attempt_key is null then
    raise exception 'Attempt key required' using errcode = '22023';
  end if;
  if not private.eva_automind_cycle_idle(p_empresa_id, p_device_id, v_idle) then
    return jsonb_build_object('allowed', false, 'externalEffects', false,
      'status', coalesce((select x.status from private.eva_automind_enrollments x where x.device_id = p_device_id), 'none'));
  end if;
  update private.eva_automind_enrollments e
     set status = 'enrolling', last_operation = 'enroll', last_trigger = 'cycle',
         attempt_key = p_attempt_key, enrolled_at = null, removed_at = null, error_code = null,
         actor_user_id = null,
         instance_name = coalesce(nullif(btrim((select d.instance_name from public.devices d where d.id = p_device_id)), ''), e.instance_name),
         updated_at = now()
   where e.device_id = p_device_id and e.empresa_id = p_empresa_id and e.status = 'removed'
  returning * into v_e;
  if v_e.id is null then
    return jsonb_build_object('allowed', false, 'externalEffects', false,
      'status', coalesce((select x.status from private.eva_automind_enrollments x where x.device_id = p_device_id), 'none'));
  end if;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa_id, 'automind_enrollment', v_e.id, 'AUTOMIND_ENROLL_REQUESTED', 'CHIP_WARMUP_AUTOMIND',
          jsonb_build_object('deviceId', p_device_id, 'trigger', 'cycle', 'externalEffects', false), null);
  return jsonb_build_object('allowed', true, 'attemptKey', v_e.attempt_key, 'deviceId', v_e.device_id,
    'instanceName', v_e.instance_name, 'runtimeProvider', v_e.runtime_provider, 'status', v_e.status,
    'externalEffects', false);
end;
$$;

-- ── Grants ───────────────────────────────────────────────────────────────────────────────────
revoke all on function public.eva_warmup_inbound_decide(uuid, text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.eva_warmup_review_hold(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_warmup_review_claim(integer) from public, anon, authenticated;
revoke all on function public.eva_warmup_review_suggest(uuid, text) from public, anon, authenticated;
revoke all on function public.eva_warmup_observed_purge(integer) from public, anon, authenticated;
revoke all on function public.eva_warmup_observed_overview(uuid) from public, anon, service_role;
revoke all on function public.eva_warmup_observed_thread(uuid, uuid, text) from public, anon, service_role;
revoke all on function public.eva_warmup_review_resolve(uuid, uuid, text, text) from public, anon, service_role;
revoke all on function public.eva_warmup_partner_set(uuid, text, text, text) from public, anon, service_role;
revoke all on function public.eva_automind_cycle_plan(integer, integer) from public, anon, authenticated;
revoke all on function public.eva_automind_cycle_enroll_begin(uuid, uuid, uuid, integer) from public, anon, authenticated;
revoke all on function public.eva_automind_remove_begin(uuid, uuid, uuid, text) from public, anon;

grant execute on function public.eva_warmup_inbound_decide(uuid, text, text, text, text, text) to service_role;
grant execute on function public.eva_warmup_review_hold(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_warmup_review_claim(integer) to service_role;
grant execute on function public.eva_warmup_review_suggest(uuid, text) to service_role;
grant execute on function public.eva_warmup_observed_purge(integer) to service_role;
grant execute on function public.eva_warmup_observed_overview(uuid) to authenticated;
grant execute on function public.eva_warmup_observed_thread(uuid, uuid, text) to authenticated;
grant execute on function public.eva_warmup_review_resolve(uuid, uuid, text, text) to authenticated;
grant execute on function public.eva_warmup_partner_set(uuid, text, text, text) to authenticated;
grant execute on function public.eva_automind_cycle_plan(integer, integer) to service_role;
grant execute on function public.eva_automind_cycle_enroll_begin(uuid, uuid, uuid, integer) to service_role;
grant execute on function public.eva_automind_remove_begin(uuid, uuid, uuid, text) to authenticated, service_role;

comment on table private.eva_warmup_observed_messages is
  'Aquecimento observado (Automind): tráfego do aquecimento fora do funil, itens de revisar (conversa e lead no funil, IA segurada até o dono ou o prazo de 2 h) e alertas de cliente em chip aquecendo. Retenção de 15 dias. Texto até 1000 caracteres, sem dígitos; alerta de cliente sem texto.';
comment on table private.eva_warmup_partner_numbers is
  'Números do aquecimento: parceiro (dono, revisão do dono ou lista do Automind) ou cliente marcado pelo dono, que nunca vira aquecimento. Nada é aprendido automaticamente.';

commit;
