-- Trem 47 / F8 (bloco I do escopo do MVP, respostas do dono I1–I13).
-- Franquia: só dois papéis (supervisor e vendedor; o supervisor também vende),
-- parâmetros por franquia (comissão, gatilho CLT, meta padrão R$ 5.000, horário
-- comercial), cadastro completo da equipe pelo supervisor da unidade ou pela
-- Diretoria, e a leitura "meu acesso" que a tela usa para montar o menu certo e
-- esconder o Financeiro da Yatta de quem é só de franquia (correção de segurança,
-- sem flag: é só leitura do próprio vínculo).
--
-- Só aditiva. Nada aqui muda dado existente: tabelas novas nascem vazias, os
-- parâmetros têm padrão no código (sem linha = padrão) e toda escrita nova fica
-- atrás de flag DESLIGADA.
--
-- Flags novas (todas enabled=false, por empresa):
--   eva.franquia_equipe            cadastro da equipe, parâmetros e painel da unidade
--   eva.franquia_comissao_regras   comissão prevista pelas regras I2 (20261031235920)
--   eva.distribuicao_franquia      a EVA escolhe o vendedor (20261031235930)
--   eva.franquia_desconto_aprovacao pedido de desconto com aprovação (20261031235940)
--   eva.franquia_aviso_vendedor    aviso ao vendedor que recebeu lead (20261031235930)
--   eva.franquia_redistribuicao    redistribui sem resposta em X min (20261031235930)
-- SECURITY DEFINER (justificativa): as funções leem e gravam tabelas privadas (private.eva_franquia_*,
-- eva_business_units, metas, contratos) que o usuário não lê direto; cada RPC pública confere
-- quem chama (private.eva_franquia_assert_escopo ou auth.uid()) e as de serviço só têm GRANT a service_role.
begin;

-- dono: a Diretoria liga por empresa quando a Juliana validar a tela da equipe.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.franquia_equipe', false, '{}'::jsonb),
  -- dono: liga quando conferir a comissão prevista com a Juliana (a EVA só mostra; quem paga é a franquia).
  ('eva.franquia_comissao_regras', false, '{}'::jsonb),
  -- dono: liga na hora do teste, depois de pausar os outros vendedores e marcar a Juliana disponível.
  ('eva.distribuicao_franquia', false, '{}'::jsonb),
  -- dono: liga quando o fluxo de aprovação de desconto for validado.
  ('eva.franquia_desconto_aprovacao', false, '{}'::jsonb),
  -- dono: liga junto com a distribuição; o aviso por WhatsApp ainda depende de eva.whatsapp_transacional (F7).
  ('eva.franquia_aviso_vendedor', false, '{}'::jsonb),
  -- dono: liga depois de ver a distribuição funcionando; o job do agendador nasce desligado (frente Q).
  ('eva.franquia_redistribuicao', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- Tipo de contrato: CLT, ou indicador PJ/MEI (I2). Só amplia a lista; os valores
-- atuais (CLT, MEI) continuam válidos.
do $$
declare v_name text;
begin
  select c.conname into v_name from pg_catalog.pg_constraint c
   where c.conrelid = 'public.commercial_team_members'::regclass and c.contype = 'c'
     and pg_catalog.pg_get_constraintdef(c.oid) like '%contract_type%';
  if v_name is not null then
    execute format('alter table public.commercial_team_members drop constraint %I', v_name);
  end if;
  alter table public.commercial_team_members
    add constraint commercial_team_members_contract_type_check
    check (contract_type in ('CLT', 'PJ', 'MEI'));
end $$;

-- Papel dentro da franquia e disponibilidade para receber lead. O vínculo com a
-- equipe (ativo/pausado e tipo de contrato) continua em commercial_team_members.
-- Sem linha aqui: vendedor, indisponível.
create table private.eva_franquia_membros (
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  business_unit_id uuid not null references private.eva_business_units(id) on delete restrict,
  user_id uuid not null references public.profiles(id) on delete restrict,
  papel text not null check (papel in ('supervisor','vendedor')),
  disponivel boolean not null default false,
  disponivel_atualizado_em timestamptz,
  -- Número para o aviso interno por WhatsApp (sugestão 14), só dígitos com DDI. Opcional.
  whatsapp_aviso text check (whatsapp_aviso is null or whatsapp_aviso ~ '^[0-9]{10,15}$'),
  cadastrado_por uuid not null references auth.users(id),
  cadastrado_em timestamptz not null default now(),
  atualizado_por uuid not null references auth.users(id),
  atualizado_em timestamptz not null default now(),
  primary key (business_unit_id, user_id)
);
alter table private.eva_franquia_membros enable row level security;
revoke all on table private.eva_franquia_membros from public, anon, authenticated;
-- Leitura e escrita só pelas RPCs SECURITY DEFINER abaixo.
create policy eva_franquia_membros_sem_acesso_direto on private.eva_franquia_membros
  for all to authenticated using (false) with check (false);

-- Parâmetros por franquia. Sem linha = padrão (as funções usam coalesce):
-- comissão 100% da 1ª mensalidade (10000 bps), gatilho CLT R$ 5.000,
-- meta padrão R$ 5.000 por vendedor/mês, horário comercial seg–sex 8h–18h (Brasília).
create table private.eva_franquia_parametros (
  business_unit_id uuid primary key references private.eva_business_units(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  comissao_bps integer not null default 10000 check (comissao_bps between 0 and 10000),
  gatilho_clt_cents bigint not null default 500000 check (gatilho_clt_cents between 0 and 100000000),
  meta_padrao_cents bigint not null default 500000 check (meta_padrao_cents between 0 and 100000000),
  horario_inicio time not null default '08:00',
  horario_fim time not null default '18:00',
  dias_semana smallint[] not null default '{1,2,3,4,5}' check (dias_semana <@ '{1,2,3,4,5,6,7}'::smallint[]),
  -- Sugestão 15: sem resposta do vendedor em X minutos (de horário comercial), a EVA redistribui.
  redistribuir_minutos integer not null default 15 check (redistribuir_minutos between 5 and 240),
  atualizado_por uuid not null references auth.users(id),
  atualizado_em timestamptz not null default now(),
  check (horario_fim > horario_inicio)
);
alter table private.eva_franquia_parametros enable row level security;
revoke all on table private.eva_franquia_parametros from public, anon, authenticated;
create policy eva_franquia_parametros_sem_acesso_direto on private.eva_franquia_parametros
  for all to authenticated using (false) with check (false);

-- Parâmetros efetivos (linha ou padrão).
create function private.eva_franquia_parametros_de(p_business_unit_id uuid)
returns table(comissao_bps integer, gatilho_clt_cents bigint, meta_padrao_cents bigint,
  horario_inicio time, horario_fim time, dias_semana smallint[], redistribuir_minutos integer)
language sql stable security definer set search_path = '' as $$
  select coalesce(p.comissao_bps, 10000), coalesce(p.gatilho_clt_cents, 500000),
    coalesce(p.meta_padrao_cents, 500000), coalesce(p.horario_inicio, time '08:00'),
    coalesce(p.horario_fim, time '18:00'), coalesce(p.dias_semana, '{1,2,3,4,5}'::smallint[]),
    coalesce(p.redistribuir_minutos, 15)
  from (select 1) one
  left join private.eva_franquia_parametros p on p.business_unit_id = p_business_unit_id;
$$;

-- Diretoria: o dono (C-level owner) ou papel global c_level membro ativo da empresa.
create function private.eva_franquia_e_clevel(p_empresa_id uuid, p_user_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_user_id is not null and (
    coalesce(private.eva_is_c_level_owner(p_user_id), false)
    or (exists(select 1 from public.user_roles r where r.user_id = p_user_id and r.role::text = 'c_level')
      and coalesce(private.eva_is_member(p_empresa_id, p_user_id), false)));
$$;

-- Papel de alguém dentro de uma franquia: 'supervisor' (dono/supervisor da unidade,
-- ou membro ativo marcado supervisor), 'vendedor' (membro ativo da equipe) ou null.
-- Pausar o vendedor (commercial_team_members.active=false) tira o papel na hora.
create function private.eva_franquia_papel(p_unit private.eva_business_units, p_user_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when p_user_id is null or not p_unit.active then null
    when p_user_id in (p_unit.franchise_owner_user_id, p_unit.supervisor_user_id) then 'supervisor'
    when exists(select 1 from public.commercial_team_members m
        where m.team_id = p_unit.source_commercial_team_id and m.seller_user_id = p_user_id and m.active) then
      coalesce((select f.papel from private.eva_franquia_membros f
        where f.business_unit_id = p_unit.id and f.user_id = p_user_id), 'vendedor')
    else null end;
$$;

-- Unidades de franquia (MobiMedical revenda) a que a pessoa pertence.
create function private.eva_franquia_unidades_do_usuario(p_empresa_id uuid, p_user_id uuid)
returns table(business_unit_id uuid, nome text, papel text)
language sql stable security definer set search_path = '' as $$
  select u.id, u.name, private.eva_franquia_papel(u, p_user_id)
  from private.eva_business_units u
  where u.empresa_id = p_empresa_id and u.active and u.unit_type = 'franchise_external'
    and u.commercial_model = 'mobimedical_revenda_20261004'
    and private.eva_franquia_papel(u, p_user_id) is not null
  order by u.name, u.id;
$$;

-- Trava única das RPCs novas da franquia. Devolve quem chama, o escopo e a unidade.
-- 'clevel' vê qualquer unidade da empresa; 'supervisor' só a própria; 'vendedor' só
-- a própria e só o que é dele (cada RPC filtra). p_exigir_supervisor recusa vendedor.
create function private.eva_franquia_assert_escopo(
  p_empresa_id uuid, p_business_unit_id uuid, p_exigir_supervisor boolean
) returns table(actor uuid, escopo text, unit_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_actor uuid := private.eva_resolve_profile_user_id(auth.uid());
  v_unit private.eva_business_units;
  v_papel text;
  v_count integer;
begin
  if auth.uid() is null or not coalesce(private.eva_profile_is_active(v_actor), false)
    or not coalesce(private.eva_is_member(p_empresa_id, v_actor), false) then
    raise exception 'franquia_sem_acesso' using errcode = '42501';
  end if;
  if p_business_unit_id is null then
    select count(*) into v_count from private.eva_franquia_unidades_do_usuario(p_empresa_id, v_actor);
    if v_count <> 1 then
      raise exception 'franquia_unidade_obrigatoria' using errcode = '22023';
    end if;
    select x.business_unit_id into p_business_unit_id
      from private.eva_franquia_unidades_do_usuario(p_empresa_id, v_actor) x;
  end if;
  select * into v_unit from private.eva_business_units u
   where u.id = p_business_unit_id and u.empresa_id = p_empresa_id and u.active
     and u.unit_type = 'franchise_external' and u.commercial_model = 'mobimedical_revenda_20261004';
  if not found then
    raise exception 'franquia_nao_encontrada' using errcode = '22023';
  end if;
  if private.eva_franquia_e_clevel(p_empresa_id, v_actor) then
    return query select v_actor, 'clevel'::text, v_unit.id;
    return;
  end if;
  v_papel := private.eva_franquia_papel(v_unit, v_actor);
  if v_papel is null or (p_exigir_supervisor and v_papel <> 'supervisor') then
    raise exception 'franquia_sem_acesso' using errcode = '42501';
  end if;
  return query select v_actor, v_papel, v_unit.id;
end; $$;

-- Meu acesso: o vínculo de quem está logado com a franquia e o que o menu deve
-- mostrar/esconder. Sem flag (segurança). "somenteFranquia": tem vínculo de
-- franquia (ou papel global franchise_manager) e nenhum papel da Yatta
-- (admin, c_level, sales_manager) nem é a Diretoria. Para essa pessoa o
-- Financeiro, a Operação, Pessoas, Produtos, Trabalho e Agentes da Yatta saem.
create function public.eva_franquia_meu_acesso(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_actor uuid := private.eva_resolve_profile_user_id(auth.uid());
  v_unidades jsonb;
  v_count integer;
  v_papel text;
  v_unit uuid;
  v_clevel boolean;
  v_yatta boolean;
  v_franchise_role boolean;
  v_somente boolean;
begin
  if auth.uid() is null or not coalesce(private.eva_is_member(p_empresa_id, v_actor), false) then
    raise exception 'franquia_sem_acesso' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('businessUnitId', x.business_unit_id,
      'nome', x.nome, 'papel', x.papel) order by x.nome, x.business_unit_id), '[]'::jsonb), count(*)
    into v_unidades, v_count
  from private.eva_franquia_unidades_do_usuario(p_empresa_id, v_actor) x;
  if v_count = 1 then
    v_unit := (v_unidades->0->>'businessUnitId')::uuid;
    v_papel := v_unidades->0->>'papel';
  elsif v_count > 1 then
    -- Mais de uma unidade: supervisor se for supervisor em alguma (a tela pede a unidade).
    v_papel := case when exists(select 1 from jsonb_array_elements(v_unidades) e where e->>'papel' = 'supervisor')
      then 'supervisor' else 'vendedor' end;
  end if;
  v_clevel := private.eva_franquia_e_clevel(p_empresa_id, v_actor);
  v_yatta := exists(select 1 from public.user_roles r where r.user_id = v_actor
    and r.role::text in ('admin', 'c_level', 'sales_manager'));
  v_franchise_role := exists(select 1 from public.user_roles r where r.user_id = v_actor
    and r.role::text = 'franchise_manager');
  v_somente := (v_count > 0 or v_franchise_role) and not v_clevel and not v_yatta;
  if v_somente and v_papel is null then
    v_papel := 'supervisor';  -- franchise_manager sem unidade ativa: só a área da franquia, sem dados
  end if;
  return jsonb_build_object(
    'vinculado', v_count > 0,
    'unidades', v_unidades,
    'businessUnitId', v_unit,
    'papel', v_papel,
    'clevel', v_clevel,
    'somenteFranquia', v_somente,
    'ocultarRotas', case when v_somente then
      '["/financeiro","/operacao","/pessoas","/produtos","/trabalho","/agents"]'::jsonb
      else '[]'::jsonb end,
    'menuFranquia', case
      when not v_somente and not (v_count > 0) then '[]'::jsonb
      -- As telas /franquia exigem franchise.own.read (papel global franchise_manager). Um
      -- supervisor promovido sem esse papel usa o painel da unidade (eva_franquia_painel_unidade).
      when v_papel = 'supervisor' and v_franchise_role then
        '["/franquia","/franquia/equipe","/franquia/clientes","/franquia/leads","/franquia/comissao","/crm/meu-dia","/inbox","/crm/vendas","/academy"]'::jsonb
      else '["/crm/meu-dia","/inbox","/crm/clientes","/crm/vendas","/academy"]'::jsonb end,
    'telasFranquia', v_franchise_role and v_somente,
    'externalEffects', false);
end; $$;

-- Cadastro completo de um membro da equipe da franquia: papel, tipo de contrato
-- (CLT ou indicador PJ/MEI) e disponibilidade são obrigatórios. Quem pode: o
-- supervisor da própria unidade ou a Diretoria (escolhendo a unidade). A pessoa
-- já precisa ter login ativo na empresa (criar login continua com o admin, área
-- de login). Não concede papel global nem capacidade: o vínculo é só na franquia.
create function public.eva_franquia_membro_cadastrar(
  p_empresa_id uuid, p_business_unit_id uuid, p_user_id uuid, p_papel text,
  p_tipo_contrato text, p_disponivel boolean, p_ativo boolean, p_motivo text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid; v_escopo text; v_unit_id uuid; v_unit private.eva_business_units;
  v_tipo text := nullif(upper(btrim(coalesce(p_tipo_contrato, ''))), '');
  v_papel text := lower(btrim(coalesce(p_papel, '')));
  v_payload jsonb;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.franquia_equipe') then
    raise exception 'franquia_equipe_desligada' using errcode = '42501';
  end if;
  if p_business_unit_id is null or p_user_id is null or p_disponivel is null or p_ativo is null
    or v_papel not in ('supervisor', 'vendedor') or v_tipo is null or v_tipo not in ('CLT', 'PJ', 'MEI')
    or char_length(btrim(coalesce(p_motivo, ''))) not between 5 and 500 then
    raise exception 'franquia_cadastro_incompleto' using errcode = '22023';
  end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit_id
    from private.eva_franquia_assert_escopo(p_empresa_id, p_business_unit_id, true) a;
  select * into v_unit from private.eva_business_units u where u.id = v_unit_id;
  if v_unit.source_commercial_team_id is null then
    raise exception 'franquia_sem_equipe' using errcode = '22023';
  end if;
  -- Ninguém pausa ou rebaixa a si mesmo nem o dono da unidade por aqui.
  if p_user_id = v_unit.franchise_owner_user_id and v_escopo <> 'clevel'
    and (not p_ativo or v_papel <> 'supervisor') then
    raise exception 'franquia_dono_protegido' using errcode = '42501';
  end if;
  if p_user_id = v_actor and v_escopo <> 'clevel' and (not p_ativo or v_papel <> 'supervisor') then
    raise exception 'franquia_auto_rebaixamento' using errcode = '42501';
  end if;
  if p_ativo and not private.eva_revenda_seller_eligible(p_empresa_id, v_unit, p_user_id) then
    if exists(select 1 from public.commercial_team_members m
        join private.eva_business_units other on other.source_commercial_team_id = m.team_id
         and other.active and other.commercial_model = 'mobimedical_revenda_20261004' and other.id <> v_unit.id
        where m.seller_user_id = p_user_id and m.active) then
      raise exception 'franquia_membro_em_outra_franquia' using errcode = '23505';
    end if;
    raise exception 'franquia_membro_inelegivel' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('revenda-team:' || v_unit.id::text, 0));
  insert into public.commercial_team_members(team_id, seller_user_id, active, contract_type)
  values (v_unit.source_commercial_team_id, p_user_id, p_ativo, v_tipo)
  on conflict (team_id, seller_user_id) do update set active = excluded.active,
    contract_type = excluded.contract_type, updated_at = now();
  insert into private.eva_franquia_membros(empresa_id, business_unit_id, user_id, papel, disponivel,
    disponivel_atualizado_em, cadastrado_por, atualizado_por)
  values (p_empresa_id, v_unit.id, p_user_id, v_papel, p_disponivel and p_ativo, now(), v_actor, v_actor)
  on conflict (business_unit_id, user_id) do update set papel = excluded.papel,
    disponivel = excluded.disponivel, disponivel_atualizado_em = now(),
    atualizado_por = excluded.atualizado_por, atualizado_em = now();
  perform private.eva_revenda_ensure_intake_queue(v_unit.id);

  v_payload := jsonb_build_object('businessUnitId', v_unit.id, 'userId', p_user_id, 'papel', v_papel,
    'tipoContrato', v_tipo, 'disponivel', p_disponivel and p_ativo, 'ativo', p_ativo,
    'motivo', btrim(p_motivo), 'escopo', v_escopo);
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'commercial.business_unit', v_unit.id, 'franquia.membro_cadastrado',
    case when v_escopo = 'clevel' then 'CLEVEL_DECISION' else 'USER_REQUEST' end, v_payload, v_actor);
  return v_payload || jsonb_build_object('externalEffects', false);
end; $$;

-- Disponibilidade para receber lead da EVA: o próprio membro ou o supervisor da
-- unidade / Diretoria. Sem efeito enquanto eva.distribuicao_franquia estiver desligada.
create function public.eva_franquia_disponibilidade_set(
  p_empresa_id uuid, p_business_unit_id uuid, p_user_id uuid, p_disponivel boolean
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid; v_escopo text; v_unit_id uuid; v_unit private.eva_business_units;
begin
  if p_user_id is null or p_disponivel is null then
    raise exception 'franquia_cadastro_incompleto' using errcode = '22023';
  end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit_id
    from private.eva_franquia_assert_escopo(p_empresa_id, p_business_unit_id, false) a;
  if v_escopo = 'vendedor' and p_user_id <> v_actor then
    raise exception 'franquia_sem_acesso' using errcode = '42501';
  end if;
  select * into v_unit from private.eva_business_units u where u.id = v_unit_id;
  if not exists(select 1 from public.commercial_team_members m
      where m.team_id = v_unit.source_commercial_team_id and m.seller_user_id = p_user_id and m.active) then
    raise exception 'franquia_membro_inativo' using errcode = '22023';
  end if;
  insert into private.eva_franquia_membros(empresa_id, business_unit_id, user_id, papel, disponivel,
    disponivel_atualizado_em, cadastrado_por, atualizado_por)
  values (p_empresa_id, v_unit.id, p_user_id,
    case when p_user_id in (v_unit.franchise_owner_user_id, v_unit.supervisor_user_id) then 'supervisor' else 'vendedor' end,
    p_disponivel, now(), v_actor, v_actor)
  on conflict (business_unit_id, user_id) do update set disponivel = excluded.disponivel,
    disponivel_atualizado_em = now(), atualizado_por = excluded.atualizado_por, atualizado_em = now();
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'commercial.business_unit', v_unit.id, 'franquia.disponibilidade_alterada',
    case when v_escopo = 'clevel' then 'CLEVEL_DECISION' else 'USER_REQUEST' end,
    jsonb_build_object('userId', p_user_id, 'disponivel', p_disponivel), v_actor);
  return jsonb_build_object('businessUnitId', v_unit.id, 'userId', p_user_id,
    'disponivel', p_disponivel, 'externalEffects', false);
end; $$;

-- Parâmetros da franquia. Meta padrão e horário: supervisor da unidade ou Diretoria.
-- Percentual de comissão e gatilho CLT (dinheiro): só a Diretoria. null = mantém.
create function public.eva_franquia_parametros_set(
  p_empresa_id uuid, p_business_unit_id uuid, p_comissao_bps integer, p_gatilho_clt_cents bigint,
  p_meta_padrao_cents bigint, p_horario_inicio time, p_horario_fim time, p_dias_semana smallint[],
  p_motivo text, p_redistribuir_minutos integer default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid; v_escopo text; v_unit_id uuid; v_atual record; v_row private.eva_franquia_parametros;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.franquia_equipe') then
    raise exception 'franquia_equipe_desligada' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_motivo, ''))) not between 5 and 500 then
    raise exception 'franquia_cadastro_incompleto' using errcode = '22023';
  end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit_id
    from private.eva_franquia_assert_escopo(p_empresa_id, p_business_unit_id, true) a;
  if v_escopo <> 'clevel' and (p_comissao_bps is not null or p_gatilho_clt_cents is not null) then
    raise exception 'franquia_comissao_so_diretoria' using errcode = '42501';
  end if;
  select * into v_atual from private.eva_franquia_parametros_de(v_unit_id);
  insert into private.eva_franquia_parametros(business_unit_id, empresa_id, comissao_bps,
    gatilho_clt_cents, meta_padrao_cents, horario_inicio, horario_fim, dias_semana, redistribuir_minutos, atualizado_por)
  values (v_unit_id, p_empresa_id, coalesce(p_comissao_bps, v_atual.comissao_bps),
    coalesce(p_gatilho_clt_cents, v_atual.gatilho_clt_cents),
    coalesce(p_meta_padrao_cents, v_atual.meta_padrao_cents),
    coalesce(p_horario_inicio, v_atual.horario_inicio), coalesce(p_horario_fim, v_atual.horario_fim),
    coalesce(p_dias_semana, v_atual.dias_semana),
    coalesce(p_redistribuir_minutos, v_atual.redistribuir_minutos), v_actor)
  on conflict (business_unit_id) do update set comissao_bps = excluded.comissao_bps,
    gatilho_clt_cents = excluded.gatilho_clt_cents, meta_padrao_cents = excluded.meta_padrao_cents,
    horario_inicio = excluded.horario_inicio, horario_fim = excluded.horario_fim,
    dias_semana = excluded.dias_semana, redistribuir_minutos = excluded.redistribuir_minutos,
    atualizado_por = excluded.atualizado_por, atualizado_em = now()
  returning * into v_row;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'commercial.business_unit', v_unit_id, 'franquia.parametros_alterados',
    case when v_escopo = 'clevel' then 'CLEVEL_DECISION' else 'USER_REQUEST' end,
    jsonb_build_object('comissaoBps', v_row.comissao_bps, 'gatilhoCltCents', v_row.gatilho_clt_cents,
      'metaPadraoCents', v_row.meta_padrao_cents, 'horarioInicio', v_row.horario_inicio,
      'horarioFim', v_row.horario_fim, 'diasSemana', v_row.dias_semana, 'motivo', btrim(p_motivo)), v_actor);
  return jsonb_build_object('businessUnitId', v_unit_id, 'comissaoBps', v_row.comissao_bps,
    'gatilhoCltCents', v_row.gatilho_clt_cents, 'metaPadraoCents', v_row.meta_padrao_cents,
    'horarioInicio', v_row.horario_inicio, 'horarioFim', v_row.horario_fim,
    'diasSemana', v_row.dias_semana, 'redistribuirMinutos', v_row.redistribuir_minutos,
    'externalEffects', false);
end; $$;

-- Painel da unidade: equipe (papel, tipo, ativo, disponível), metas efetivas do mês
-- (meta do vendedor gravada ou a meta padrão da franquia) e parâmetros.
-- Supervisor e Diretoria veem a equipe toda; o vendedor vê só a própria linha.
create function public.eva_franquia_painel_unidade(
  p_empresa_id uuid, p_business_unit_id uuid default null, p_period_month date default null
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid; v_escopo text; v_unit_id uuid; v_unit private.eva_business_units;
  v_month date; v_par record; v_equipe jsonb;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.franquia_equipe') then
    return jsonb_build_object('enabled', false, 'externalEffects', false);
  end if;
  v_month := coalesce(p_period_month, date_trunc('month', now() at time zone 'America/Sao_Paulo')::date);
  if date_trunc('month', v_month)::date <> v_month then
    raise exception 'franquia_periodo_invalido' using errcode = '22023';
  end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit_id
    from private.eva_franquia_assert_escopo(p_empresa_id, p_business_unit_id, false) a;
  select * into v_unit from private.eva_business_units u where u.id = v_unit_id;
  select * into v_par from private.eva_franquia_parametros_de(v_unit_id);
  select coalesce(jsonb_agg(jsonb_build_object(
      'userId', m.seller_user_id, 'nome', coalesce(p.name, 'Sem nome'),
      'papel', coalesce(private.eva_franquia_papel(v_unit, m.seller_user_id), 'vendedor'),
      'ativo', m.active, 'tipoContrato', m.contract_type,
      'indicador', m.contract_type in ('PJ', 'MEI'),
      'disponivel', coalesce(f.disponivel, false) and m.active,
      'metaCents', coalesce(g.target_cents, v_par.meta_padrao_cents),
      'metaOrigem', case when g.target_cents is not null then 'vendedor' else 'padrao_franquia' end)
    order by m.active desc, p.name, m.seller_user_id), '[]'::jsonb) into v_equipe
  from public.commercial_team_members m
  left join public.profiles p on p.id = m.seller_user_id
  left join private.eva_franquia_membros f on f.business_unit_id = v_unit.id and f.user_id = m.seller_user_id
  left join private.eva_revenda_seller_goals g on g.business_unit_id = v_unit.id
    and g.seller_user_id = m.seller_user_id and g.period_month = v_month
  where m.team_id = v_unit.source_commercial_team_id
    and (v_escopo <> 'vendedor' or m.seller_user_id = v_actor);
  return jsonb_build_object('enabled', true, 'businessUnitId', v_unit.id, 'unidade', v_unit.name,
    'escopo', v_escopo, 'periodMonth', v_month, 'equipe', v_equipe,
    'parametros', jsonb_build_object('comissaoBps', v_par.comissao_bps,
      'gatilhoCltCents', v_par.gatilho_clt_cents, 'metaPadraoCents', v_par.meta_padrao_cents,
      'horarioInicio', v_par.horario_inicio, 'horarioFim', v_par.horario_fim,
      'diasSemana', v_par.dias_semana, 'redistribuirMinutos', v_par.redistribuir_minutos),
    'externalEffects', false);
end; $$;

-- Meta de um vendedor no mês pelo supervisor da unidade ou Diretoria (a mesma tabela
-- de metas que a supervisão já lê). Atrás de eva.franquia_equipe.
create function public.eva_franquia_meta_set(
  p_empresa_id uuid, p_business_unit_id uuid, p_user_id uuid, p_period_month date,
  p_meta_cents bigint, p_motivo text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid; v_escopo text; v_unit_id uuid; v_unit private.eva_business_units; v_cmd uuid := gen_random_uuid();
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.franquia_equipe') then
    raise exception 'franquia_equipe_desligada' using errcode = '42501';
  end if;
  if p_user_id is null or p_period_month is null or date_trunc('month', p_period_month)::date <> p_period_month
    or p_meta_cents is null or p_meta_cents not between 0 and 100000000
    or char_length(btrim(coalesce(p_motivo, ''))) not between 5 and 500 then
    raise exception 'franquia_cadastro_incompleto' using errcode = '22023';
  end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit_id
    from private.eva_franquia_assert_escopo(p_empresa_id, p_business_unit_id, true) a;
  select * into v_unit from private.eva_business_units u where u.id = v_unit_id;
  if not exists(select 1 from public.commercial_team_members m
      where m.team_id = v_unit.source_commercial_team_id and m.seller_user_id = p_user_id) then
    raise exception 'franquia_membro_fora_da_equipe' using errcode = '22023';
  end if;
  insert into public.eva_commands(id, empresa_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class, external_effect, dry_run,
    reason_code, result, actor_user_id, approved_by, approved_at)
  values (v_cmd, p_empresa_id, 'commercial.revenda.seller-goal', 'commercial.business_unit', v_unit.id,
    'franquia-meta:' || v_cmd::text,
    jsonb_build_object('businessUnitId', v_unit.id, 'sellerUserId', p_user_id, 'periodMonth', p_period_month,
      'targetCents', p_meta_cents, 'reason', btrim(p_motivo)),
    'EXECUTED', 'franchise.own.read', 'MEDIUM', false, false,
    case when v_escopo = 'clevel' then 'CLEVEL_DECISION' else 'USER_REQUEST' end,
    jsonb_build_object('externalEffects', false), v_actor, v_actor, now());
  insert into private.eva_revenda_seller_goals(empresa_id, business_unit_id, seller_user_id, period_month,
    target_cents, command_id, set_by)
  values (p_empresa_id, v_unit.id, p_user_id, p_period_month, p_meta_cents, v_cmd, v_actor)
  on conflict (business_unit_id, seller_user_id, period_month) do update
    set target_cents = excluded.target_cents, command_id = excluded.command_id,
      set_by = excluded.set_by, set_at = now();
  return jsonb_build_object('businessUnitId', v_unit.id, 'userId', p_user_id, 'periodMonth', p_period_month,
    'metaCents', p_meta_cents, 'externalEffects', false);
end; $$;

revoke all on function private.eva_franquia_parametros_de(uuid) from public, anon, authenticated, service_role;
revoke all on function private.eva_franquia_e_clevel(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function private.eva_franquia_papel(private.eva_business_units, uuid) from public, anon, authenticated, service_role;
revoke all on function private.eva_franquia_unidades_do_usuario(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function private.eva_franquia_assert_escopo(uuid, uuid, boolean) from public, anon, authenticated, service_role;
revoke all on function public.eva_franquia_meu_acesso(uuid) from public, anon, service_role;
revoke all on function public.eva_franquia_membro_cadastrar(uuid, uuid, uuid, text, text, boolean, boolean, text) from public, anon, service_role;
revoke all on function public.eva_franquia_disponibilidade_set(uuid, uuid, uuid, boolean) from public, anon, service_role;
revoke all on function public.eva_franquia_parametros_set(uuid, uuid, integer, bigint, bigint, time, time, smallint[], text, integer) from public, anon, service_role;
revoke all on function public.eva_franquia_painel_unidade(uuid, uuid, date) from public, anon, service_role;
revoke all on function public.eva_franquia_meta_set(uuid, uuid, uuid, date, bigint, text) from public, anon, service_role;
grant execute on function public.eva_franquia_meu_acesso(uuid) to authenticated;
grant execute on function public.eva_franquia_membro_cadastrar(uuid, uuid, uuid, text, text, boolean, boolean, text) to authenticated;
grant execute on function public.eva_franquia_disponibilidade_set(uuid, uuid, uuid, boolean) to authenticated;
grant execute on function public.eva_franquia_parametros_set(uuid, uuid, integer, bigint, bigint, time, time, smallint[], text, integer) to authenticated;
grant execute on function public.eva_franquia_painel_unidade(uuid, uuid, date) to authenticated;
grant execute on function public.eva_franquia_meta_set(uuid, uuid, uuid, date, bigint, text) to authenticated;

notify pgrst, 'reload schema';
commit;
