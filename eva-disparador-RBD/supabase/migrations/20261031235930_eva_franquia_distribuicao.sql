-- Trem 47 / F8: distribuição pela EVA (I3, I4, I11).
-- Quando o Flow do CRM (ou a passagem para humano da IA) precisa de uma pessoa, a
-- EVA escolhe a franquia e o vendedor sozinha: rodízio entre membros ATIVOS
-- (commercial_team_members.active) e DISPONÍVEIS (private.eva_franquia_membros.disponivel)
-- de franquias liberadas para venda, só dentro do horário comercial da franquia.
-- Sem disponibilidade não recebe. Ninguém disponível: o lead fica com a EVA e a
-- resposta diz o próximo horário comercial (a EVA oferece aguardar ou seguir com ela).
--
-- Tudo atrás de eva.distribuicao_franquia (nasce desligada). Desligada, o rodízio
-- atual (private.eva_revenda_pick_handoff_seller, corpo de produção) não muda.
-- SECURITY DEFINER (justificativa): as funções leem e gravam tabelas privadas (private.eva_franquia_*,
-- eva_business_units, metas, contratos) que o usuário não lê direto; cada RPC pública confere
-- quem chama (private.eva_franquia_assert_escopo ou auth.uid()) e as de serviço só têm GRANT a service_role.
begin;

-- Horário comercial da franquia (fuso de Brasília). dias_semana: 1=segunda … 7=domingo.
create function private.eva_franquia_em_horario(p_business_unit_id uuid, p_at timestamptz)
returns boolean language sql stable security definer set search_path = '' as $$
  select extract(isodow from (p_at at time zone 'America/Sao_Paulo'))::smallint = any(par.dias_semana)
     and (p_at at time zone 'America/Sao_Paulo')::time >= par.horario_inicio
     and (p_at at time zone 'America/Sao_Paulo')::time < par.horario_fim
  from private.eva_franquia_parametros_de(p_business_unit_id) par;
$$;

-- Próximo início de horário comercial da franquia (até 8 dias à frente).
create function private.eva_franquia_proximo_horario(p_business_unit_id uuid, p_at timestamptz)
returns timestamptz language sql stable security definer set search_path = '' as $$
  select min(((d::date + par.horario_inicio)::timestamp) at time zone 'America/Sao_Paulo')
  from private.eva_franquia_parametros_de(p_business_unit_id) par
  cross join lateral generate_series((p_at at time zone 'America/Sao_Paulo')::date,
    (p_at at time zone 'America/Sao_Paulo')::date + 8, interval '1 day') d
  where extract(isodow from d)::smallint = any(par.dias_semana)
    and ((d::date + par.horario_inicio)::timestamp) at time zone 'America/Sao_Paulo' > p_at;
$$;

-- Escolha do vendedor: primeiro a franquia que recebeu há mais tempo, depois o
-- membro que recebeu há mais tempo. Só ativos, disponíveis, liberados pela
-- Academy, no horário. Atualiza os cursores do rodízio (os mesmos de hoje).
create function private.eva_franquia_escolher_vendedor(
  p_empresa_id uuid, p_at timestamptz default now(), p_excluir uuid[] default '{}'::uuid[]
)
returns table(seller_user_id uuid, queue_id uuid, business_unit_id uuid)
language plpgsql security definer set search_path = '' as $$
declare v_seller uuid; v_queue uuid; v_unit uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('revenda-handoff:' || p_empresa_id::text, 0));
  select pool.member_id, pool.member_queue_id, pool.member_unit_id into v_seller, v_queue, v_unit
  from (
    select m.seller_user_id as member_id, q.id as member_queue_id, u.id as member_unit_id,
      cursor_row.last_assigned_at, unit_cursor.last_assigned_at as unit_last_assigned_at
    from private.eva_business_units u
    join public.commercial_team_members m on m.team_id = u.source_commercial_team_id and m.active
    join private.eva_franquia_membros f on f.business_unit_id = u.id and f.user_id = m.seller_user_id and f.disponivel
    join public.profiles p on p.id = m.seller_user_id and p.active
    join public.crm_empresa_members em on em.empresa_id = u.empresa_id and em.user_id = m.seller_user_id and em.active
    cross join lateral (select queue.id from public.crm_lead_intake_queues queue
      where queue.empresa_id = u.empresa_id and queue.commercial_team_id = u.source_commercial_team_id and queue.active
      order by queue.created_at, queue.id limit 1) q
    join public.crm_lead_intake_queue_members qm on qm.queue_id = q.id and qm.seller_user_id = m.seller_user_id and qm.active
    left join private.eva_revenda_handoff_cursor cursor_row
      on cursor_row.empresa_id = p_empresa_id and cursor_row.seller_user_id = m.seller_user_id
    left join private.eva_revenda_handoff_unit_cursor unit_cursor
      on unit_cursor.empresa_id = p_empresa_id and unit_cursor.business_unit_id = u.id
    where u.empresa_id = p_empresa_id and u.active and u.unit_type = 'franchise_external'
      and u.commercial_model = 'mobimedical_revenda_20261004' and u.revenda_sales_ready
      and academy.lead_release_allowed(p_empresa_id, m.seller_user_id)
      and private.eva_franquia_em_horario(u.id, p_at)
      and not (m.seller_user_id = any(coalesce(p_excluir, '{}'::uuid[])))
      and (select count(*) from private.eva_business_units mapped
        where mapped.empresa_id = u.empresa_id and mapped.source_commercial_team_id = u.source_commercial_team_id) = 1
  ) pool
  order by pool.unit_last_assigned_at asc nulls first, pool.member_unit_id,
    pool.last_assigned_at asc nulls first, pool.member_id
  limit 1;
  if v_seller is null then return; end if;
  insert into private.eva_revenda_handoff_cursor(empresa_id, seller_user_id, last_assigned_at)
  values (p_empresa_id, v_seller, clock_timestamp())
  on conflict on constraint eva_revenda_handoff_cursor_pkey do update set last_assigned_at = excluded.last_assigned_at;
  insert into private.eva_revenda_handoff_unit_cursor(empresa_id, business_unit_id, last_assigned_at)
  values (p_empresa_id, v_unit, clock_timestamp())
  on conflict on constraint eva_revenda_handoff_unit_cursor_pkey do update set last_assigned_at = excluded.last_assigned_at;
  return query select v_seller, v_queue, v_unit;
end; $$;

-- Passagem da IA (create_crm_lead_for_transfer): com a flag ligada, usa a escolha
-- nova. Corpo de produção (20261023100300) copiado sem mudança abaixo do desvio.
CREATE OR REPLACE FUNCTION private.eva_revenda_pick_handoff_seller(p_empresa_id uuid)
 RETURNS TABLE(seller_user_id uuid, queue_id uuid, business_unit_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_seller uuid; v_queue uuid; v_unit uuid;
begin
  -- Trem 47 / F8: a EVA escolhe só entre ativos e disponíveis, no horário.
  if private.eva_chips_flag(p_empresa_id, 'eva.distribuicao_franquia') then
    return query select pick.seller_user_id, pick.queue_id, pick.business_unit_id
      from private.eva_franquia_escolher_vendedor(p_empresa_id, now()) pick;
    return;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('revenda-handoff:'||p_empresa_id::text,0));
  select pool.member_id,pool.member_queue_id,pool.member_unit_id into v_seller,v_queue,v_unit
  from (
    select m.seller_user_id as member_id,q.id as member_queue_id,u.id as member_unit_id,
      exists(select 1 from private.eva_sales_seller_routing_presence presence
        where presence.empresa_id=p_empresa_id and presence.seller_user_id=m.seller_user_id
          and presence.status='available'
          and (presence.available_until is null or presence.available_until>now())) as present,
      cursor_row.last_assigned_at,unit_cursor.last_assigned_at as unit_last_assigned_at
    from private.eva_business_units u
    join public.commercial_team_members m on m.team_id=u.source_commercial_team_id and m.active
    join public.profiles p on p.id=m.seller_user_id and p.active
    join public.crm_empresa_members em on em.empresa_id=u.empresa_id and em.user_id=m.seller_user_id and em.active
    cross join lateral (select queue.id from public.crm_lead_intake_queues queue
      where queue.empresa_id=u.empresa_id and queue.commercial_team_id=u.source_commercial_team_id and queue.active
      order by queue.created_at,queue.id limit 1) q
    join public.crm_lead_intake_queue_members qm on qm.queue_id=q.id and qm.seller_user_id=m.seller_user_id and qm.active
    left join private.eva_revenda_handoff_cursor cursor_row
      on cursor_row.empresa_id=p_empresa_id and cursor_row.seller_user_id=m.seller_user_id
    left join private.eva_revenda_handoff_unit_cursor unit_cursor
      on unit_cursor.empresa_id=p_empresa_id and unit_cursor.business_unit_id=u.id
    where u.empresa_id=p_empresa_id and u.active and u.unit_type='franchise_external'
      and academy.lead_release_allowed(p_empresa_id, m.seller_user_id) -- Yatta Academy
      and u.commercial_model='mobimedical_revenda_20261004' and u.revenda_sales_ready
      and (select count(*) from private.eva_business_units mapped
        where mapped.empresa_id=u.empresa_id and mapped.source_commercial_team_id=u.source_commercial_team_id)=1
  ) pool
  order by pool.unit_last_assigned_at asc nulls first,pool.member_unit_id,
    pool.present desc,pool.last_assigned_at asc nulls first,pool.member_id
  limit 1;
  if v_seller is null then return; end if;
  insert into private.eva_revenda_handoff_cursor(empresa_id,seller_user_id,last_assigned_at)
  values(p_empresa_id,v_seller,clock_timestamp())
  on conflict on constraint eva_revenda_handoff_cursor_pkey do update set last_assigned_at=excluded.last_assigned_at;
  insert into private.eva_revenda_handoff_unit_cursor(empresa_id,business_unit_id,last_assigned_at)
  values(p_empresa_id,v_unit,clock_timestamp())
  on conflict on constraint eva_revenda_handoff_unit_cursor_pkey do update set last_assigned_at=excluded.last_assigned_at;
  return query select v_seller,v_queue,v_unit;
end; $function$;

-- Sugestão 15: cada atribuição pela EVA fica registrada para saber se o vendedor
-- respondeu. "Respondeu" = assumiu pelo aviso (eva_franquia_lead_assumir), mexeu no
-- lead (crm_lead_audit_events com ele como autor) ou abriu venda para o lead.
create table private.eva_franquia_atribuicoes (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  business_unit_id uuid not null references private.eva_business_units(id) on delete restrict,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  seller_user_id uuid not null references public.profiles(id) on delete restrict,
  tentativa integer not null default 1 check (tentativa between 1 and 20),
  atribuido_em timestamptz not null default now(),
  assumido_em timestamptz,
  encerrado_em timestamptz,
  encerramento text check (encerramento in ('assumido','redistribuido','sem_alternativa','reatribuido_manual')),
  check ((encerrado_em is null) = (encerramento is null))
);
create unique index eva_franquia_atribuicoes_uma_aberta on private.eva_franquia_atribuicoes(lead_id)
  where encerrado_em is null;
create index eva_franquia_atribuicoes_abertas_idx on private.eva_franquia_atribuicoes(empresa_id, atribuido_em)
  where encerrado_em is null;
alter table private.eva_franquia_atribuicoes enable row level security;
revoke all on table private.eva_franquia_atribuicoes from public, anon, authenticated;
create policy eva_franquia_atribuicoes_sem_acesso_direto on private.eva_franquia_atribuicoes
  for all to authenticated using (false) with check (false);

-- Sugestão 14: aviso ao vendedor que recebeu (ou perdeu) um lead. Sempre no sistema
-- (sino/lista); por WhatsApp pelo worker eva-whatsapp-avisos da F7 (motivo
-- aviso_vendedor, contrato f47-7-motivos.md): o aviso entra como whatsapp_status=
-- 'pendente' e o worker pega por eva_franquia_avisos_whatsapp_pegar. Sem dado do cliente.
create table private.eva_franquia_avisos (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  business_unit_id uuid not null references private.eva_business_units(id) on delete restrict,
  user_id uuid not null references public.profiles(id) on delete restrict,
  lead_id uuid references public.crm_leads(id) on delete set null,
  tipo text not null check (tipo in ('lead_recebido','lead_redistribuido')),
  whatsapp_motivo text not null default 'aviso_vendedor' check (whatsapp_motivo = 'aviso_vendedor'),
  whatsapp_status text not null default 'pendente'
    check (whatsapp_status in ('pendente','enviando','enviado','recusado','falhou','nao_enviar')),
  whatsapp_tentativas integer not null default 0 check (whatsapp_tentativas between 0 and 5),
  whatsapp_codigo text check (whatsapp_codigo is null or char_length(whatsapp_codigo) <= 80),
  whatsapp_atualizado_em timestamptz,
  criado_em timestamptz not null default now(),
  lido_em timestamptz
);
create index eva_franquia_avisos_usuario_idx on private.eva_franquia_avisos(user_id, criado_em desc);
create index eva_franquia_avisos_whatsapp_idx on private.eva_franquia_avisos(criado_em)
  where whatsapp_status in ('pendente', 'enviando');
alter table private.eva_franquia_avisos enable row level security;
revoke all on table private.eva_franquia_avisos from public, anon, authenticated;
create policy eva_franquia_avisos_sem_acesso_direto on private.eva_franquia_avisos
  for all to authenticated using (false) with check (false);

create function private.eva_franquia_avisar(
  p_empresa_id uuid, p_unit uuid, p_user uuid, p_lead uuid, p_tipo text
) returns void language sql security definer set search_path = '' as $$
  insert into private.eva_franquia_avisos(empresa_id, business_unit_id, user_id, lead_id, tipo, whatsapp_status)
  select p_empresa_id, p_unit, p_user, p_lead, p_tipo,
    case when private.eva_chips_flag(p_empresa_id, 'eva.whatsapp_transacional') then 'pendente' else 'nao_enviar' end
  where private.eva_chips_flag(p_empresa_id, 'eva.franquia_aviso_vendedor');
$$;

-- Grava a atribuição da EVA (lead, fila, auditoria, registro e aviso).
create function private.eva_franquia_gravar_atribuicao(
  p_lead public.crm_leads, p_seller uuid, p_queue uuid, p_unit uuid, p_tentativa integer, p_origem text
) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_revenda_ensure_pipeline_seller(p_lead.pipeline_id, p_seller);
  update public.crm_leads set assigned_seller_id = p_seller,
    claimed_from_queue_id = p_queue, lead_queue_id = null,
    claimed_at = coalesce(claimed_at, now()), updated_at = now()
  where id = p_lead.id;
  insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (p_lead.empresa_id, p_lead.id, null, 'eva_revenda', 'eva_distribuicao_franquia',
    jsonb_build_object('businessUnitId', p_unit, 'sellerUserId', p_seller,
      'anterior', p_lead.assigned_seller_id, 'tentativa', p_tentativa, 'origem', left(coalesce(p_origem, 'flow'), 40)));
  insert into private.eva_franquia_atribuicoes(empresa_id, business_unit_id, lead_id, seller_user_id, tentativa)
  values (p_lead.empresa_id, p_unit, p_lead.id, p_seller, p_tentativa);
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
  values (p_lead.empresa_id, 'crm.lead', p_lead.id, 'franquia.lead_distribuido',
    jsonb_build_object('businessUnitId', p_unit, 'sellerUserId', p_seller, 'tentativa', p_tentativa,
      'origem', left(coalesce(p_origem, 'flow'), 40), 'externalEffects', false));
  perform private.eva_franquia_avisar(p_lead.empresa_id, p_unit, p_seller, p_lead.id, 'lead_recebido');
end; $$;

-- Entrada única para o Flow do CRM: "preciso de humano para este lead".
-- Só service_role (o executor do Flow). Devolve:
--   desligado                  flag off, nada muda
--   ja_atribuido               o lead já tem dono (devolve o vendedor atual)
--   atribuido                  a EVA escolheu e gravou o vendedor (fica na fila da franquia)
--   sem_vendedor_disponivel    ninguém ativo+disponível no horário; o lead fica com a EVA,
--                              proximoHorario = próximo início de horário comercial;
--                              opções: aguardar o horário comercial ou seguir com a EVA (I11)
create function public.eva_franquia_distribuir_lead(p_empresa_id uuid, p_lead_id uuid, p_origem text default 'flow')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_lead public.crm_leads; v_seller uuid; v_queue uuid; v_unit uuid; v_next timestamptz;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.distribuicao_franquia') then
    return jsonb_build_object('status', 'desligado', 'externalEffects', false);
  end if;
  select * into v_lead from public.crm_leads l where l.id = p_lead_id and l.empresa_id = p_empresa_id for update;
  if not found then raise exception 'franquia_lead_nao_encontrado' using errcode = '22023'; end if;
  if v_lead.assigned_seller_id is not null and v_lead.claimed_from_queue_id is not null then
    return jsonb_build_object('status', 'ja_atribuido', 'vendedorId', v_lead.assigned_seller_id,
      'externalEffects', false);
  end if;
  select pick.seller_user_id, pick.queue_id, pick.business_unit_id into v_seller, v_queue, v_unit
    from private.eva_franquia_escolher_vendedor(p_empresa_id, now()) pick;
  if v_seller is null then
    select min(private.eva_franquia_proximo_horario(u.id, now())) into v_next
      from private.eva_business_units u
     where u.empresa_id = p_empresa_id and u.active and u.unit_type = 'franchise_external'
       and u.commercial_model = 'mobimedical_revenda_20261004' and u.revenda_sales_ready;
    insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
    values (p_empresa_id, 'crm.lead', v_lead.id, 'franquia.distribuicao_sem_vendedor',
      jsonb_build_object('origem', left(coalesce(p_origem, 'flow'), 40), 'proximoHorario', v_next,
        'externalEffects', false));
    return jsonb_build_object('status', 'sem_vendedor_disponivel', 'proximoHorario', v_next,
      'opcoes', '["aguardar_horario_comercial","seguir_com_eva"]'::jsonb, 'externalEffects', false);
  end if;
  perform private.eva_franquia_gravar_atribuicao(v_lead, v_seller, v_queue, v_unit, 1, p_origem);
  return jsonb_build_object('status', 'atribuido', 'vendedorId', v_seller, 'businessUnitId', v_unit,
    'queueId', v_queue, 'externalEffects', false);
end; $$;

-- O vendedor diz "assumi" (botão do aviso). Só o dono atual do lead.
create function public.eva_franquia_lead_assumir(p_empresa_id uuid, p_lead_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := private.eva_resolve_profile_user_id(auth.uid()); v_id uuid;
begin
  if auth.uid() is null or not coalesce(private.eva_is_member(p_empresa_id, v_actor), false) then
    raise exception 'franquia_sem_acesso' using errcode = '42501';
  end if;
  update private.eva_franquia_atribuicoes a set assumido_em = now(), encerrado_em = now(), encerramento = 'assumido'
   where a.lead_id = p_lead_id and a.empresa_id = p_empresa_id and a.encerrado_em is null
     and a.seller_user_id = v_actor
     and exists(select 1 from public.crm_leads l where l.id = a.lead_id and l.assigned_seller_id = v_actor)
  returning a.id into v_id;
  if v_id is null then raise exception 'franquia_lead_nao_encontrado' using errcode = '22023'; end if;
  update private.eva_franquia_avisos set lido_em = coalesce(lido_em, now())
   where user_id = v_actor and lead_id = p_lead_id and lido_em is null;
  return jsonb_build_object('leadId', p_lead_id, 'assumido', true, 'externalEffects', false);
end; $$;

-- Avisos do próprio usuário (sino). Sem texto do cliente: só o nome do lead.
create function public.eva_franquia_meus_avisos(p_empresa_id uuid, p_somente_nao_lidos boolean default true)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid := private.eva_resolve_profile_user_id(auth.uid()); v_rows jsonb;
begin
  if auth.uid() is null or not coalesce(private.eva_is_member(p_empresa_id, v_actor), false) then
    raise exception 'franquia_sem_acesso' using errcode = '42501';
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.franquia_aviso_vendedor') then
    return jsonb_build_object('enabled', false, 'avisos', '[]'::jsonb, 'externalEffects', false);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('avisoId', a.id, 'tipo', a.tipo, 'leadId', a.lead_id,
      'lead', coalesce(l.contact_name, 'Lead'), 'criadoEm', a.criado_em, 'lidoEm', a.lido_em)
    order by a.criado_em desc), '[]'::jsonb) into v_rows
  from (select * from private.eva_franquia_avisos x
         where x.user_id = v_actor and x.empresa_id = p_empresa_id
           and (not coalesce(p_somente_nao_lidos, true) or x.lido_em is null)
         order by x.criado_em desc limit 50) a
  left join public.crm_leads l on l.id = a.lead_id;
  return jsonb_build_object('enabled', true, 'avisos', v_rows, 'externalEffects', false);
end; $$;

create function public.eva_franquia_aviso_lido(p_empresa_id uuid, p_aviso_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := private.eva_resolve_profile_user_id(auth.uid());
begin
  if auth.uid() is null then raise exception 'franquia_sem_acesso' using errcode = '42501'; end if;
  update private.eva_franquia_avisos set lido_em = coalesce(lido_em, now())
   where id = p_aviso_id and user_id = v_actor and empresa_id = p_empresa_id;
  if not found then raise exception 'franquia_aviso_nao_encontrado' using errcode = '22023'; end if;
  return jsonb_build_object('avisoId', p_aviso_id, 'lido', true, 'externalEffects', false);
end; $$;

-- Número do aviso interno: o próprio membro ou o supervisor da unidade / Diretoria.
-- Também cadastra o destinatário interno da faixa da F7 (só o hash), quando ela existir.
create function public.eva_franquia_whatsapp_aviso_set(
  p_empresa_id uuid, p_business_unit_id uuid, p_user_id uuid, p_numero text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid; v_escopo text; v_unit_id uuid;
  v_digits text := nullif(regexp_replace(coalesce(p_numero, ''), '\D', '', 'g'), '');
begin
  if p_user_id is null or (v_digits is not null and v_digits !~ '^[0-9]{10,15}$') then
    raise exception 'franquia_numero_invalido' using errcode = '22023';
  end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit_id
    from private.eva_franquia_assert_escopo(p_empresa_id, p_business_unit_id, false) a;
  if v_escopo = 'vendedor' and p_user_id <> v_actor then
    raise exception 'franquia_sem_acesso' using errcode = '42501';
  end if;
  update private.eva_franquia_membros set whatsapp_aviso = v_digits, atualizado_por = v_actor,
    atualizado_em = now()
   where business_unit_id = v_unit_id and user_id = p_user_id;
  if not found then raise exception 'franquia_membro_fora_da_equipe' using errcode = '22023'; end if;
  if v_digits is not null
    and pg_catalog.to_regprocedure('private.eva_whatsapp_internal_recipient_add(uuid,text,uuid,text)') is not null then
    execute 'select private.eva_whatsapp_internal_recipient_add($1,$2,$3,$4)'
      using p_empresa_id, v_digits, p_user_id, 'Franquia: aviso de lead';
  end if;
  return jsonb_build_object('userId', p_user_id, 'cadastrado', v_digits is not null, 'externalEffects', false);
end; $$;

-- Fila do worker eva-whatsapp-avisos (F7, contrato f47-7-motivos.md): devolve até p_limit
-- avisos já reservados {id, empresa_id, destino, texto, device_id}. Não devolve a mesma
-- linha 2x antes de marcar; reentrega depois de 15 min sem marcar. Sem número cadastrado,
-- o aviso fica só no sistema (nao_enviar). Texto sem dado do cliente.
create function public.eva_franquia_avisos_whatsapp_pegar(p_limit integer default 20)
returns table(id uuid, empresa_id uuid, destino text, texto text, device_id uuid)
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
begin
  update private.eva_franquia_avisos a set whatsapp_status = 'nao_enviar', whatsapp_atualizado_em = now()
   where a.whatsapp_status = 'pendente'
     and not exists(select 1 from private.eva_franquia_membros f
       where f.business_unit_id = a.business_unit_id and f.user_id = a.user_id and f.whatsapp_aviso is not null);
  return query
  with pegos as (
    select a.id from private.eva_franquia_avisos a
     where a.criado_em > now() - interval '1 day'
       and (a.whatsapp_status = 'pendente'
         or (a.whatsapp_status = 'enviando' and a.whatsapp_atualizado_em < now() - interval '15 minutes'))
       and a.whatsapp_tentativas < 5
       and private.eva_chips_flag(a.empresa_id, 'eva.franquia_aviso_vendedor')
       and private.eva_chips_flag(a.empresa_id, 'eva.whatsapp_transacional')
     order by a.criado_em
     limit greatest(1, least(coalesce(p_limit, 20), 100))
     for update skip locked
  ), marcados as (
    update private.eva_franquia_avisos a set whatsapp_status = 'enviando',
      whatsapp_tentativas = a.whatsapp_tentativas + 1, whatsapp_atualizado_em = now()
    from pegos where a.id = pegos.id
    returning a.id, a.empresa_id, a.business_unit_id, a.user_id, a.tipo
  )
  select m.id, m.empresa_id, f.whatsapp_aviso,
    case when m.tipo = 'lead_recebido'
      then 'EVA: você recebeu um novo lead em ' || coalesce(u.name, 'sua franquia') || '. Abra a EVA para atender.'
      else 'EVA: um lead seu passou para outro vendedor por falta de resposta.' end,
    null::uuid
  from marcados m
  join private.eva_franquia_membros f on f.business_unit_id = m.business_unit_id and f.user_id = m.user_id
  left join private.eva_business_units u on u.id = m.business_unit_id;
end; $$;

-- p_status: enviado | recusado | falhou; p_codigo: código da faixa (ou provider_*).
-- recusado não volta no mesmo dia; falhou volta para a fila até 5 tentativas.
create function public.eva_franquia_avisos_whatsapp_marcar(p_id uuid, p_status text, p_codigo text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_status not in ('enviado', 'recusado', 'falhou') then
    raise exception 'franquia_status_invalido' using errcode = '22023';
  end if;
  update private.eva_franquia_avisos
     set whatsapp_status = case when p_status = 'falhou' and whatsapp_tentativas < 5 then 'pendente'
           else p_status end,
         whatsapp_codigo = left(nullif(btrim(coalesce(p_codigo, '')), ''), 80),
         whatsapp_atualizado_em = now()
   where id = p_id and whatsapp_status = 'enviando';
end; $$;

-- Sugestão 15: o agendador chama a cada minuto (job desligado, registrado pela Q).
-- Para cada atribuição aberta da EVA, com a franquia no horário comercial: se o
-- vendedor não respondeu em X minutos (redistribuir_minutos; contados a partir do
-- início do horário de hoje quando o lead chegou antes), passa para o próximo
-- ativo+disponível que ainda não recebeu este lead. Sem outro: fica com o atual.
create function public.eva_franquia_redistribuir_tick(p_limite integer default 50, p_agora timestamptz default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_agora timestamptz := coalesce(p_agora, now());
  a record; v_lead public.crm_leads; v_seller uuid; v_queue uuid; v_unit uuid;
  v_ja uuid[]; v_respondeu boolean; v_desde timestamptz; v_par record;
  v_redistribuidos integer := 0; v_assumidos integer := 0; v_sem integer := 0;
begin
  for a in
    select x.* from private.eva_franquia_atribuicoes x
     where x.encerrado_em is null
       and private.eva_chips_flag(x.empresa_id, 'eva.franquia_redistribuicao')
       and private.eva_chips_flag(x.empresa_id, 'eva.distribuicao_franquia')
       and private.eva_franquia_em_horario(x.business_unit_id, v_agora)
     order by x.atribuido_em
     limit greatest(1, least(coalesce(p_limite, 50), 500))
     for update skip locked
  loop
    select * into v_lead from public.crm_leads l where l.id = a.lead_id for update;
    -- Outro dono (reatribuição manual) ou lead fechado: encerra sem mexer.
    if v_lead.id is null or v_lead.assigned_seller_id is distinct from a.seller_user_id
      or v_lead.lifecycle_status in ('converted', 'lost', 'archived') then
      update private.eva_franquia_atribuicoes set encerrado_em = now(), encerramento = 'reatribuido_manual'
       where id = a.id;
      continue;
    end if;
    v_respondeu := exists(select 1 from public.crm_lead_audit_events e
        where e.lead_id = a.lead_id and e.actor_user_id = a.seller_user_id and e.created_at > a.atribuido_em)
      or exists(select 1 from public.eva_finance_contracts k
        where k.source_lead_id = a.lead_id and k.empresa_id = a.empresa_id and k.created_at > a.atribuido_em);
    if v_respondeu then
      update private.eva_franquia_atribuicoes set assumido_em = now(), encerrado_em = now(), encerramento = 'assumido'
       where id = a.id;
      v_assumidos := v_assumidos + 1;
      continue;
    end if;
    select * into v_par from private.eva_franquia_parametros_de(a.business_unit_id);
    v_desde := greatest(a.atribuido_em,
      ((((v_agora at time zone 'America/Sao_Paulo')::date + v_par.horario_inicio)::timestamp) at time zone 'America/Sao_Paulo'));
    if v_agora < v_desde + make_interval(mins => v_par.redistribuir_minutos) then
      continue;
    end if;
    select coalesce(array_agg(distinct t.seller_user_id), '{}'::uuid[]) into v_ja
      from private.eva_franquia_atribuicoes t where t.lead_id = a.lead_id;
    v_seller := null;
    select pick.seller_user_id, pick.queue_id, pick.business_unit_id into v_seller, v_queue, v_unit
      from private.eva_franquia_escolher_vendedor(a.empresa_id, v_agora, v_ja) pick;
    if v_seller is null then
      update private.eva_franquia_atribuicoes set encerrado_em = now(), encerramento = 'sem_alternativa'
       where id = a.id;
      v_sem := v_sem + 1;
      continue;
    end if;
    update private.eva_franquia_atribuicoes set encerrado_em = now(), encerramento = 'redistribuido'
     where id = a.id;
    perform private.eva_franquia_avisar(a.empresa_id, a.business_unit_id, a.seller_user_id, a.lead_id,
      'lead_redistribuido');
    perform private.eva_franquia_gravar_atribuicao(v_lead, v_seller, v_queue, v_unit,
      least(a.tentativa + 1, 20), 'redistribuicao');
    v_redistribuidos := v_redistribuidos + 1;
  end loop;
  return jsonb_build_object('redistribuidos', v_redistribuidos, 'assumidos', v_assumidos,
    'semAlternativa', v_sem, 'externalEffects', false);
end; $$;

revoke all on function private.eva_franquia_em_horario(uuid, timestamptz) from public, anon, authenticated, service_role;
revoke all on function private.eva_franquia_proximo_horario(uuid, timestamptz) from public, anon, authenticated, service_role;
revoke all on function private.eva_franquia_escolher_vendedor(uuid, timestamptz, uuid[]) from public, anon, authenticated, service_role;
revoke all on function private.eva_franquia_avisar(uuid, uuid, uuid, uuid, text) from public, anon, authenticated, service_role;
revoke all on function private.eva_franquia_gravar_atribuicao(public.crm_leads, uuid, uuid, uuid, integer, text) from public, anon, authenticated, service_role;
revoke all on function public.eva_franquia_lead_assumir(uuid, uuid) from public, anon, service_role;
revoke all on function public.eva_franquia_meus_avisos(uuid, boolean) from public, anon, service_role;
revoke all on function public.eva_franquia_aviso_lido(uuid, uuid) from public, anon, service_role;
grant execute on function public.eva_franquia_lead_assumir(uuid, uuid) to authenticated;
grant execute on function public.eva_franquia_meus_avisos(uuid, boolean) to authenticated;
grant execute on function public.eva_franquia_aviso_lido(uuid, uuid) to authenticated;
revoke all on function public.eva_franquia_whatsapp_aviso_set(uuid, uuid, uuid, text) from public, anon, service_role;
grant execute on function public.eva_franquia_whatsapp_aviso_set(uuid, uuid, uuid, text) to authenticated;
revoke all on function public.eva_franquia_avisos_whatsapp_pegar(integer) from public, anon, authenticated;
revoke all on function public.eva_franquia_avisos_whatsapp_marcar(uuid, text, text) from public, anon, authenticated;
revoke all on function public.eva_franquia_redistribuir_tick(integer, timestamptz) from public, anon, authenticated;
grant execute on function public.eva_franquia_avisos_whatsapp_pegar(integer) to service_role;
grant execute on function public.eva_franquia_avisos_whatsapp_marcar(uuid, text, text) to service_role;
grant execute on function public.eva_franquia_redistribuir_tick(integer, timestamptz) to service_role;
revoke all on function private.eva_revenda_pick_handoff_seller(uuid) from public, anon, authenticated, service_role;
revoke all on function public.eva_franquia_distribuir_lead(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.eva_franquia_distribuir_lead(uuid, uuid, text) to service_role;

notify pgrst, 'reload schema';
commit;
