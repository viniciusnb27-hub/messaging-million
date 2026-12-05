-- Trem de Públicos (10/11/2026), frente A: cadastro de Públicos em árvore e um único escolhedor
-- de agente (plano "Públicos, agentes e a EVA como maestro", aprovado pelo dono).
--
-- O que muda:
--   * public.eva_publicos: cada público tem papel (venda, suporte, pós-venda), porte (MEI,
--     Empresa ou qualquer), prefixos de CNAE (só dígitos; vazio casa tudo), público-pai e,
--     opcionalmente, um agente. Quem não tem agente ativo herda o do pai. Leitura por membro da
--     empresa; escrita só pela RPC da Diretoria. Gatilho garante pai e agente da mesma empresa
--     e nenhum ciclo.
--   * public.agents.role_group: grupo do agente na tela (venda, suporte, pós-venda), com valor
--     inicial: prospecção ou nome com "vend"/"agend" = venda; os demais = suporte.
--   * public.blast_campaigns.lote_publico_id: público que escolheu o agente do lote (frente E grava).
--   * private.eva_agent_resolve(empresa, papel, porte, cnae): público ativo mais específico
--     (prefixo de CNAE mais longo; empate: porte específico antes de "qualquer"; depois a ordem)
--     e sobe a árvore até achar agente ativo. Sem nenhum, o agente padrão do roteador de chips
--     (private.eva_chip_router_settings.default_agent_id); sem ele, "nenhum". Flag desligada:
--     source 'desligado' e quem chama mantém o comportamento de hoje.
--   * RPCs: eva_agent_resolve_preview (membro da empresa), eva_publicos_overview (membro),
--     eva_publicos_configure e eva_agent_set_group (só o dono C-Level, mesma checagem de
--     eva_customer_type_agents_configure: private.eva_chip_pipeline_require_owner).
--
-- Flag eva.agentes_publicos nasce DESLIGADA: com ela desligada nenhum envio, lote ou Flow muda.
-- Não toca provedor, WhatsApp, fila, financeiro, segredo nem Edge Function.
-- SECURITY DEFINER (justificativa): o navegador não tem USAGE no schema private; as RPCs públicas
-- leem tabelas e funções de private (flags, roteador, auditoria) e conferem a empresa ou a
-- Diretoria no corpo; GRANT só para authenticated. As funções private são só do service_role.
begin;

-- ── 1. Flag ──────────────────────────────────────────────────────────────────────────────
-- dono: Diretoria (Ederson) liga e desliga eva.agentes_publicos por empresa pela RPC oficial de flags; desligar = flag em false.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.agentes_publicos',
  false,
  jsonb_build_object(
    'description', 'A EVA escolhe o agente pelo público (porte e CNAE) nos lotes e no Flow.',
    'release', 'eva_publicos_agentes_20261118'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Públicos ──────────────────────────────────────────────────────────────────────────
create table if not exists public.eva_publicos (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  nome text not null check (length(btrim(nome)) between 1 and 120),
  papel text not null default 'venda' check (papel in ('venda', 'suporte', 'pos_venda')),
  porte text not null default 'qualquer' check (porte in ('mei', 'empresa', 'qualquer')),
  cnae_prefixes text[] not null default '{}'::text[]
    check (array_position(cnae_prefixes, null) is null
       and array_to_string(cnae_prefixes, ',') ~ '^([0-9]{1,7}(,[0-9]{1,7})*)?$'),
  parent_id uuid references public.eva_publicos(id) on delete set null,
  agent_id uuid references public.agents(id) on delete set null,
  ativo boolean not null default true,
  ordem integer not null default 0,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint eva_publicos_parent_not_self check (parent_id is null or parent_id <> id)
);
create index if not exists eva_publicos_empresa_papel_idx
  on public.eva_publicos (empresa_id, papel, ativo, ordem);
create index if not exists eva_publicos_parent_idx
  on public.eva_publicos (parent_id) where parent_id is not null;
create index if not exists eva_publicos_agent_idx
  on public.eva_publicos (agent_id) where agent_id is not null;

alter table public.eva_publicos enable row level security;
drop policy if exists eva_publicos_tenant_read on public.eva_publicos;
create policy eva_publicos_tenant_read on public.eva_publicos
  for select to authenticated
  using (empresa_id = any((select private.crm_accessible_empresa_ids())::uuid[]));
-- Same independent patient-session lock as every public RLS table (20261004045830).
drop policy if exists eva_patient_auth_lock on public.eva_publicos;
create policy eva_patient_auth_lock on public.eva_publicos
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
drop policy if exists eva_publicos_service on public.eva_publicos;
create policy eva_publicos_service on public.eva_publicos
  for all to service_role using (true) with check (true);
revoke all on table public.eva_publicos from public, anon, authenticated;
grant select on table public.eva_publicos to authenticated;
grant select, insert, update, delete on table public.eva_publicos to service_role;

-- Pai e agente da mesma empresa, empresa imutável e nenhum ciclo na árvore.
create or replace function private.eva_publicos_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_cur uuid;
  v_depth integer := 0;
  v_parent_empresa uuid;
begin
  if tg_op = 'UPDATE' and new.empresa_id is distinct from old.empresa_id then
    raise exception 'publico_empresa_immutable' using errcode = '22023';
  end if;
  new.nome := btrim(new.nome);
  new.updated_at := now();
  if new.parent_id is not null then
    if new.parent_id = new.id then
      raise exception 'publico_cycle' using errcode = '22023';
    end if;
    select p.empresa_id into v_parent_empresa from public.eva_publicos p where p.id = new.parent_id;
    if v_parent_empresa is distinct from new.empresa_id then
      raise exception 'publico_parent_empresa' using errcode = '22023';
    end if;
    v_cur := new.parent_id;
    while v_cur is not null loop
      if v_cur = new.id then
        raise exception 'publico_cycle' using errcode = '22023';
      end if;
      v_depth := v_depth + 1;
      if v_depth > 32 then
        raise exception 'publico_depth' using errcode = '22023';
      end if;
      select p.parent_id into v_cur from public.eva_publicos p where p.id = v_cur;
    end loop;
  end if;
  if new.agent_id is not null and not exists (
       select 1 from public.agents a where a.id = new.agent_id and a.empresa_id = new.empresa_id) then
    raise exception 'publico_agent_empresa' using errcode = '22023';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_publicos_guard() from public, anon, authenticated, service_role;

drop trigger if exists eva_publicos_guard on public.eva_publicos;
create trigger eva_publicos_guard
  before insert or update on public.eva_publicos
  for each row execute function private.eva_publicos_guard();

-- Pedidos já atendidos da RPC de configuração (idempotência por empresa + chave).
create table if not exists private.eva_publicos_requests (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  idempotency_key text not null check (length(idempotency_key) between 1 and 200),
  action text not null,
  payload jsonb not null,
  result jsonb not null,
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (empresa_id, idempotency_key)
);
alter table private.eva_publicos_requests enable row level security;
drop policy if exists eva_publicos_requests_service on private.eva_publicos_requests;
create policy eva_publicos_requests_service on private.eva_publicos_requests
  for all to service_role using (true) with check (true);
revoke all on table private.eva_publicos_requests from public, anon, authenticated;
grant select, insert on table private.eva_publicos_requests to service_role;

-- ── 3. Grupo do agente e público do lote ─────────────────────────────────────────────────
alter table public.agents add column if not exists role_group text;
do $$
begin
  if not exists (select 1 from pg_constraint
    where conname = 'agents_role_group_check' and conrelid = 'public.agents'::regclass) then
    alter table public.agents
      add constraint agents_role_group_check
      check (role_group is null or role_group in ('venda', 'suporte', 'pos_venda'));
  end if;
end $$;
-- Valor inicial (só onde ainda está vazio): prospecção ou nome de venda/agendamento = venda.
update public.agents
   set role_group = case
     when type::text = 'prospecting' or name ilike '%vend%' or name ilike '%agend%' then 'venda'
     else 'suporte' end
 where role_group is null;

alter table public.blast_campaigns
  add column if not exists lote_publico_id uuid references public.eva_publicos(id) on delete set null;
create index if not exists blast_campaigns_lote_publico_idx
  on public.blast_campaigns (lote_publico_id) where lote_publico_id is not null;

-- ── 4. Escolhedor ────────────────────────────────────────────────────────────────────────
-- Sobe a árvore a partir de um público até achar agente ativo da empresa. Ancestral desligado
-- não empresta o agente (a subida continua até o próximo). Devolve null se ninguém tiver.
create or replace function private.eva_publicos_inherit(p_empresa uuid, p_publico uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_cur uuid := p_publico;
  v_depth integer := 0;
  v_row record;
begin
  while v_cur is not null and v_depth <= 32 loop
    select p.id, p.nome, p.ativo, p.parent_id, a.id as agent_id, a.name as agent_name
      into v_row
      from public.eva_publicos p
      left join public.agents a
        on a.id = p.agent_id and a.empresa_id = p.empresa_id and a.status = 'active'
     where p.id = v_cur and p.empresa_id = p_empresa;
    exit when not found;
    if v_row.agent_id is not null and (v_row.ativo or v_cur = p_publico) then
      return jsonb_build_object(
        'agent_id', v_row.agent_id,
        'agent_name', v_row.agent_name,
        'source', case when v_cur = p_publico then 'publico' else 'herdado' end,
        'herdado_de', case when v_cur = p_publico then null else v_row.id end,
        'herdado_de_nome', case when v_cur = p_publico then null else v_row.nome end);
    end if;
    v_cur := v_row.parent_id;
    v_depth := v_depth + 1;
  end loop;
  return null;
end;
$$;
revoke all on function private.eva_publicos_inherit(uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_publicos_inherit(uuid, uuid) to service_role;

-- p_porte: 'mei' | 'empresa' ('b2b' é aceito como empresa); outro valor casa só 'qualquer'.
-- p_cnae: qualquer formato (pontuação é ignorada); vazio casa só público sem prefixo.
-- p_papel fora de venda/suporte/pos_venda devolve 'nenhum' (não cai no agente padrão de venda).
create or replace function private.eva_agent_resolve(p_empresa uuid, p_papel text, p_porte text, p_cnae text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_papel text := lower(btrim(coalesce(p_papel, '')));
  v_porte text := lower(btrim(coalesce(p_porte, '')));
  v_cnae text := regexp_replace(coalesce(p_cnae, ''), '\D', '', 'g');
  v_match_id uuid;
  v_match_nome text;
  v_inherit jsonb;
  v_default uuid;
begin
  if p_empresa is null or not private.eva_chips_flag(p_empresa, 'eva.agentes_publicos') then
    return jsonb_build_object('agent_id', null, 'publico_id', null, 'publico_nome', null,
      'source', 'desligado', 'herdado_de', null);
  end if;
  if v_papel = '' then
    v_papel := 'venda';
  end if;
  if v_papel not in ('venda', 'suporte', 'pos_venda') then
    return jsonb_build_object('agent_id', null, 'publico_id', null, 'publico_nome', null,
      'source', 'nenhum', 'herdado_de', null);
  end if;
  if v_porte = 'b2b' then
    v_porte := 'empresa';
  end if;

  select p.id, p.nome into v_match_id, v_match_nome
    from public.eva_publicos p
    cross join lateral (
      select coalesce(max(length(prefix)),
                      case when cardinality(p.cnae_prefixes) = 0 then 0 end) as len
        from unnest(p.cnae_prefixes) prefix
       where v_cnae <> '' and left(v_cnae, length(prefix)) = prefix
    ) m
   where p.empresa_id = p_empresa
     and p.ativo
     and p.papel = v_papel
     and (p.porte = 'qualquer' or p.porte = v_porte)
     and m.len is not null
   order by m.len desc, (p.porte <> 'qualquer') desc, p.ordem, p.created_at, p.id
   limit 1;

  if v_match_id is not null then
    v_inherit := private.eva_publicos_inherit(p_empresa, v_match_id);
    if v_inherit is not null then
      return jsonb_build_object(
        'agent_id', v_inherit->'agent_id',
        'agent_name', v_inherit->'agent_name',
        'publico_id', v_match_id,
        'publico_nome', v_match_nome,
        'source', v_inherit->'source',
        'herdado_de', v_inherit->'herdado_de',
        'herdado_de_nome', v_inherit->'herdado_de_nome');
    end if;
  end if;

  select a.id into v_default
    from private.eva_chip_router_settings s
    join public.agents a on a.id = s.default_agent_id and a.empresa_id = s.empresa_id and a.status = 'active'
   where s.empresa_id = p_empresa;
  return jsonb_build_object(
    'agent_id', v_default,
    'publico_id', v_match_id,
    'publico_nome', v_match_nome,
    'source', case when v_default is null then 'nenhum' else 'padrao' end,
    'herdado_de', null);
end;
$$;
revoke all on function private.eva_agent_resolve(uuid, text, text, text) from public, anon, authenticated;
grant execute on function private.eva_agent_resolve(uuid, text, text, text) to service_role;

-- Prévia na tela: mesmo retorno, para quem é da empresa.
create or replace function public.eva_agent_resolve_preview(p_empresa uuid, p_papel text, p_porte text, p_cnae text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not coalesce(private.crm_has_empresa_access(p_empresa), false) then
    raise exception 'publicos_access_denied' using errcode = '42501';
  end if;
  return private.eva_agent_resolve(p_empresa, p_papel, p_porte, p_cnae);
end;
$$;
revoke all on function public.eva_agent_resolve_preview(uuid, text, text, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_agent_resolve_preview(uuid, text, text, text) to authenticated;

-- ── 5. Tela: visão e configuração ────────────────────────────────────────────────────────
create or replace function private.eva_publicos_overview_build(p_empresa uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'empresa_id', p_empresa,
    'flag_enabled', private.eva_chips_flag(p_empresa, 'eva.agentes_publicos'),
    'publicos', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', p.id,
          'nome', p.nome,
          'papel', p.papel,
          'porte', p.porte,
          'cnae_prefixes', to_jsonb(p.cnae_prefixes),
          'parent_id', p.parent_id,
          'agent_id', p.agent_id,
          'agent_name', a.name,
          'agent_status', a.status,
          'resolved_agent_id', r.v->'agent_id',
          'resolved_agent_name', r.v->'agent_name',
          'resolved_source', coalesce(r.v->>'source', 'nenhum'),
          'herdado_de', r.v->'herdado_de',
          'herdado_de_nome', r.v->'herdado_de_nome',
          'ativo', p.ativo,
          'ordem', p.ordem)
        order by p.papel, p.ordem, p.nome, p.id)
        from public.eva_publicos p
        left join public.agents a on a.id = p.agent_id
        cross join lateral (select private.eva_publicos_inherit(p.empresa_id, p.id) as v) r
       where p.empresa_id = p_empresa), '[]'::jsonb));
$$;
revoke all on function private.eva_publicos_overview_build(uuid) from public, anon, authenticated;
grant execute on function private.eva_publicos_overview_build(uuid) to service_role;

create or replace function public.eva_publicos_overview(p_empresa uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or not coalesce(private.crm_has_empresa_access(p_empresa), false) then
    raise exception 'publicos_access_denied' using errcode = '42501';
  end if;
  return private.eva_publicos_overview_build(p_empresa)
    || jsonb_build_object('owner_can_manage', coalesce(private.eva_chip_can_manage(p_empresa, v_user), false));
end;
$$;
revoke all on function public.eva_publicos_overview(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_publicos_overview(uuid) to authenticated;

-- p_action: 'upsert' (sem id cria; com id altera só as chaves enviadas; parent_id/agent_id
-- null tiram o pai/agente), 'disable' (ativo = false) ou 'delete' (os filhos sobem para o avô).
-- p_publico: {id?, nome, papel, porte, cnae_prefixes: [..], parent_id, agent_id, ativo, ordem}.
-- A mesma chave de idempotência com o mesmo pedido devolve o resultado anterior.
create or replace function public.eva_publicos_configure(
  p_empresa uuid, p_action text, p_publico jsonb, p_idempotency_key text, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid;
  v_action text := lower(btrim(coalesce(p_action, '')));
  v_key text := nullif(btrim(coalesce(p_idempotency_key, '')), '');
  v_prev private.eva_publicos_requests;
  v_id uuid;
  v_row public.eva_publicos;
  v_before jsonb;
  v_cnae text[];
  v_result jsonb;
begin
  v_user := private.eva_chip_pipeline_require_owner(p_empresa);
  if v_action not in ('upsert', 'disable', 'delete') then
    raise exception 'publico_action_invalid' using errcode = '22023';
  end if;
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'publico_reason_required' using errcode = '22023';
  end if;
  if v_key is null or length(v_key) > 200 then
    raise exception 'publico_idempotency_key_required' using errcode = '22023';
  end if;
  if p_publico is null or jsonb_typeof(p_publico) <> 'object' then
    raise exception 'publico_invalid' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_empresa::text || ':' || v_key, 0));
  select * into v_prev from private.eva_publicos_requests r
   where r.empresa_id = p_empresa and r.idempotency_key = v_key;
  if found then
    if v_prev.action <> v_action or v_prev.payload <> p_publico then
      raise exception 'publico_idempotency_conflict' using errcode = '22023';
    end if;
    return v_prev.result;
  end if;

  if p_publico ? 'papel' and coalesce(p_publico->>'papel', '') not in ('venda', 'suporte', 'pos_venda') then
    raise exception 'publico_papel_invalid' using errcode = '22023';
  end if;
  if p_publico ? 'porte' and coalesce(p_publico->>'porte', '') not in ('mei', 'empresa', 'qualquer') then
    raise exception 'publico_porte_invalid' using errcode = '22023';
  end if;
  if p_publico ? 'cnae_prefixes' then
    if jsonb_typeof(p_publico->'cnae_prefixes') <> 'array' then
      raise exception 'publico_cnae_invalid' using errcode = '22023';
    end if;
    select coalesce(array_agg(distinct s.d order by s.d), '{}'::text[]) into v_cnae
      from (select regexp_replace(x.v, '\D', '', 'g') as d
              from jsonb_array_elements_text(p_publico->'cnae_prefixes') as x(v)) s
     where s.d <> '';
    if exists (select 1 from unnest(v_cnae) d where length(d) > 7) then
      raise exception 'publico_cnae_invalid' using errcode = '22023';
    end if;
  end if;

  v_id := nullif(p_publico->>'id', '')::uuid;
  if v_id is not null then
    select * into v_row from public.eva_publicos p
     where p.id = v_id and p.empresa_id = p_empresa
     for update;
    if not found then
      raise exception 'publico_not_found' using errcode = '22023';
    end if;
    v_before := to_jsonb(v_row);
  elsif v_action <> 'upsert' then
    raise exception 'publico_not_found' using errcode = '22023';
  end if;

  if v_action = 'upsert' and v_id is null then
    if nullif(btrim(coalesce(p_publico->>'nome', '')), '') is null then
      raise exception 'publico_nome_required' using errcode = '22023';
    end if;
    insert into public.eva_publicos(empresa_id, nome, papel, porte, cnae_prefixes, parent_id, agent_id,
                                    ativo, ordem, updated_by)
    values (p_empresa,
            btrim(p_publico->>'nome'),
            coalesce(p_publico->>'papel', 'venda'),
            coalesce(p_publico->>'porte', 'qualquer'),
            coalesce(v_cnae, '{}'::text[]),
            nullif(p_publico->>'parent_id', '')::uuid,
            nullif(p_publico->>'agent_id', '')::uuid,
            coalesce((p_publico->>'ativo')::boolean, true),
            coalesce((p_publico->>'ordem')::integer, 0),
            v_user)
    returning * into v_row;
    v_id := v_row.id;
  elsif v_action = 'upsert' then
    update public.eva_publicos p set
      nome = coalesce(nullif(btrim(p_publico->>'nome'), ''), p.nome),
      papel = coalesce(p_publico->>'papel', p.papel),
      porte = coalesce(p_publico->>'porte', p.porte),
      cnae_prefixes = case when p_publico ? 'cnae_prefixes' then v_cnae else p.cnae_prefixes end,
      parent_id = case when p_publico ? 'parent_id' then nullif(p_publico->>'parent_id', '')::uuid else p.parent_id end,
      agent_id = case when p_publico ? 'agent_id' then nullif(p_publico->>'agent_id', '')::uuid else p.agent_id end,
      ativo = coalesce((p_publico->>'ativo')::boolean, p.ativo),
      ordem = coalesce((p_publico->>'ordem')::integer, p.ordem),
      updated_by = v_user
     where p.id = v_id
    returning * into v_row;
  elsif v_action = 'disable' then
    update public.eva_publicos p set ativo = false, updated_by = v_user
     where p.id = v_id
    returning * into v_row;
  else
    update public.eva_publicos p set parent_id = v_row.parent_id, updated_by = v_user
     where p.parent_id = v_id;
    delete from public.eva_publicos p where p.id = v_id;
  end if;

  insert into private.eva_chip_pool_audit(empresa_id, action, previous_value, new_value, reason, actor_user_id)
  values (p_empresa, 'settings', jsonb_build_object('publico', v_before),
    jsonb_build_object('publicoAction', v_action, 'publico',
      case when v_action = 'delete' then jsonb_build_object('id', v_id, 'deleted', true) else to_jsonb(v_row) end),
    btrim(p_reason), v_user);

  v_result := private.eva_publicos_overview_build(p_empresa)
    || jsonb_build_object('action', v_action, 'publico_id', v_id, 'owner_can_manage', true);
  insert into private.eva_publicos_requests(empresa_id, idempotency_key, action, payload, result, actor_user_id)
  values (p_empresa, v_key, v_action, p_publico, v_result, v_user);
  return v_result;
end;
$$;
revoke all on function public.eva_publicos_configure(uuid, text, jsonb, text, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_publicos_configure(uuid, text, jsonb, text, text) to authenticated;

-- Grupo do agente na tela (venda, suporte, pos_venda; null limpa). Só o dono C-Level.
create or replace function public.eva_agent_set_group(p_empresa uuid, p_agent uuid, p_group text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid;
  v_group text := nullif(lower(btrim(coalesce(p_group, ''))), '');
  v_previous text;
begin
  v_user := private.eva_chip_pipeline_require_owner(p_empresa);
  if v_group is not null and v_group not in ('venda', 'suporte', 'pos_venda') then
    raise exception 'agent_group_invalid' using errcode = '22023';
  end if;
  select a.role_group into v_previous from public.agents a
   where a.id = p_agent and a.empresa_id = p_empresa
   for update;
  if not found then
    raise exception 'agent_not_found' using errcode = '22023';
  end if;
  update public.agents a set role_group = v_group where a.id = p_agent;
  insert into private.eva_chip_pool_audit(empresa_id, action, previous_value, new_value, reason, actor_user_id)
  values (p_empresa, 'settings', jsonb_build_object('agentId', p_agent, 'roleGroup', v_previous),
    jsonb_build_object('agentId', p_agent, 'roleGroup', v_group), 'agent_role_group', v_user);
  return jsonb_build_object('agent_id', p_agent, 'role_group', v_group, 'previous_role_group', v_previous);
end;
$$;
revoke all on function public.eva_agent_set_group(uuid, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_agent_set_group(uuid, uuid, text) to authenticated;

commit;
