-- F50-U: a supervisora da franquia cadastra os próprios vendedores (Minha Unidade → Equipe →
-- "Adicionar à equipe" → "Cadastrar vendedor novo"). Só aditiva: flag nova desligada e três
-- funções novas; nada muda em dado, tabela, policy ou função existente.
--
-- O login continua nascendo pela edge admin-create-user (o mesmo caminho da Diretoria em
-- Usuários). A edge, com o JWT de quem chama, pergunta ao banco se pode (preparar), cria o
-- convite de primeiro acesso do Supabase Auth (sem senha) e, ainda como quem chama, pede ao
-- banco para pôr a pessoa na equipe (vincular). As duas checagens abaixo valem nas duas
-- chamadas, então chamar a RPC direto do navegador não abre nada a mais:
--   1. quem chama é supervisor ativo DAQUELA unidade (private.eva_franquia_assert_escopo com
--      exigir supervisor; a Diretoria não usa este caminho, ela tem Usuários);
--   2. o alvo é só vendedor (user_roles 'seller' e nenhum papel de gestão; na empresa,
--      seller ou operator; não ativo numa equipe que não é de franquia, ou seja, não é
--      vendedor interno da Yatta) e não é dono nem supervisor da unidade;
--   3. o alvo entra só na empresa e na equipe da unidade de quem chama (e não está ativo em
--      outra franquia: private.eva_revenda_seller_eligible).
-- O preparar separa 'criar' (sem conta) de 'indisponivel' (fora da empresa, outro papel) só para
-- a edge, que convida apenas no 'criar' e responde à supervisora a MESMA mensagem nos dois
-- casos; no vincular, todo alvo indisponível recebe a mesma recusa (franquia_vendedor_indisponivel).
--
-- SECURITY DEFINER (justificativa): as funções leem private.eva_business_units,
-- private.eva_franquia_membros, auth.users e as flags privadas, que o usuário logado não lê, e
-- gravam a equipe e o evento de auditoria; cada uma confere quem chama por auth.uid() dentro de
-- private.eva_franquia_supervisor_ator. GRANT só para authenticated (a edge chama com o JWT da
-- supervisora); a função privada não tem GRANT para ninguém.
begin;

-- dono: a Diretoria liga por empresa quando quiser que a supervisora cadastre vendedor sozinha.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.franquia_supervisor_cadastra_vendedor', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- Quem chama: supervisor ativo da unidade, com a flag da empresa ligada.
create function private.eva_franquia_supervisor_ator(p_empresa_id uuid, p_business_unit_id uuid)
returns table(actor uuid, unit_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid; v_escopo text; v_unit uuid;
begin
  if p_empresa_id is null or p_business_unit_id is null
    or not private.eva_chips_flag(p_empresa_id, 'eva.franquia_supervisor_cadastra_vendedor') then
    raise exception 'franquia_supervisor_cadastro_desligado' using errcode = '42501';
  end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit
    from private.eva_franquia_assert_escopo(p_empresa_id, p_business_unit_id, true) a;
  if v_escopo is distinct from 'supervisor' then
    raise exception 'franquia_sem_acesso' using errcode = '42501';
  end if;
  return query select v_actor, v_unit;
end; $$;

-- Alvo só vendedor: tem 'seller' e nenhum papel de gestão; na empresa é seller ou operator ativo.
create function private.eva_franquia_alvo_so_vendedor(p_empresa_id uuid, p_user_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.profiles p where p.id = p_user_id and p.active)
    and exists(select 1 from public.crm_empresa_members em
      where em.empresa_id = p_empresa_id and em.user_id = p_user_id and em.active
        and em.role in ('seller', 'operator'))
    and exists(select 1 from public.user_roles r where r.user_id = p_user_id and r.role::text = 'seller')
    and not exists(select 1 from public.user_roles r where r.user_id = p_user_id
      and r.role::text in ('admin', 'c_level', 'sales_manager', 'franchise_manager', 'supervisor'))
    -- Vendedor interno da Yatta (ativo numa equipe que não é de franquia) não entra por aqui.
    and not exists(select 1 from public.commercial_team_members m
      join public.commercial_teams t on t.id = m.team_id and t.active
      where m.seller_user_id = p_user_id and m.active
        and not exists(select 1 from private.eva_business_units u
          where u.source_commercial_team_id = t.id and u.unit_type = 'franchise_external'));
$$;

-- Antes de criar o convite: diz à edge se cria conta nova, se só vincula alguém da mesma
-- empresa ou se recusa com mensagem neutra. Não grava nada.
create function public.eva_franquia_supervisor_convite_preparar(
  p_empresa_id uuid, p_business_unit_id uuid, p_email text
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_actor uuid; v_unit_id uuid; v_unit private.eva_business_units; v_user uuid;
  v_email text := lower(btrim(coalesce(p_email, '')));
begin
  select a.actor, a.unit_id into v_actor, v_unit_id
    from private.eva_franquia_supervisor_ator(p_empresa_id, p_business_unit_id) a;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or char_length(v_email) > 254 then
    raise exception 'franquia_cadastro_incompleto' using errcode = '22023';
  end if;
  select * into v_unit from private.eva_business_units u where u.id = v_unit_id;
  if v_unit.source_commercial_team_id is null then
    raise exception 'franquia_sem_equipe' using errcode = '22023';
  end if;
  select u.id into v_user from auth.users u where lower(u.email) = v_email limit 1;
  if v_user is null then
    select p.id into v_user from public.profiles p where lower(p.email) = v_email limit 1;
  end if;
  -- 'criar' (e-mail sem conta) e 'indisponivel' (outra empresa, outro papel, outra franquia,
  -- vendedor interno da Yatta) são resposta interna para a edge: ela SÓ convida no 'criar' e
  -- devolve à supervisora a MESMA mensagem nos dois casos. Conta que já existe nunca é
  -- convidada, provisionada nem apagada por este caminho.
  if v_user is null then
    return jsonb_build_object('acao', 'criar', 'externalEffects', false);
  end if;
  if exists(select 1 from public.commercial_team_members m
      where m.team_id = v_unit.source_commercial_team_id and m.seller_user_id = v_user and m.active) then
    return jsonb_build_object('acao', 'ja_na_equipe', 'externalEffects', false);
  end if;
  if v_user in (v_actor, v_unit.franchise_owner_user_id, v_unit.supervisor_user_id)
    or not private.eva_franquia_alvo_so_vendedor(p_empresa_id, v_user)
    or not private.eva_revenda_seller_eligible(p_empresa_id, v_unit, v_user) then
    -- Neutro: sem id, sem dizer de qual empresa é nem qual papel tem.
    return jsonb_build_object('acao', 'indisponivel', 'externalEffects', false);
  end if;
  return jsonb_build_object('acao', 'vincular', 'userId', v_user, 'externalEffects', false);
end; $$;

-- Põe o vendedor (novo ou já da empresa) na equipe da unidade de quem chama e audita.
create function public.eva_franquia_supervisor_vendedor_vincular(
  p_empresa_id uuid, p_business_unit_id uuid, p_user_id uuid, p_tipo_contrato text, p_novo boolean
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid; v_unit_id uuid; v_unit private.eva_business_units; v_payload jsonb;
  v_tipo text := nullif(upper(btrim(coalesce(p_tipo_contrato, ''))), '');
begin
  select a.actor, a.unit_id into v_actor, v_unit_id
    from private.eva_franquia_supervisor_ator(p_empresa_id, p_business_unit_id) a;
  if p_user_id is null or p_novo is null or v_tipo is null or v_tipo not in ('CLT', 'PJ', 'MEI') then
    raise exception 'franquia_cadastro_incompleto' using errcode = '22023';
  end if;
  select * into v_unit from private.eva_business_units u where u.id = v_unit_id;
  if v_unit.source_commercial_team_id is null then
    raise exception 'franquia_sem_equipe' using errcode = '22023';
  end if;
  -- Uma recusa só para todo alvo indisponível (não existe, outra empresa, outro papel, outra
  -- franquia, vendedor interno da Yatta): a supervisora não distingue um caso do outro.
  if p_user_id = v_actor or p_user_id in (v_unit.franchise_owner_user_id, v_unit.supervisor_user_id)
    or not private.eva_franquia_alvo_so_vendedor(p_empresa_id, p_user_id)
    or not private.eva_revenda_seller_eligible(p_empresa_id, v_unit, p_user_id) then
    raise exception 'franquia_vendedor_indisponivel' using errcode = '42501';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('revenda-team:' || v_unit.id::text, 0));
  insert into public.commercial_team_members(team_id, seller_user_id, active, contract_type)
  values (v_unit.source_commercial_team_id, p_user_id, true, v_tipo)
  on conflict (team_id, seller_user_id) do update set active = true,
    contract_type = excluded.contract_type, updated_at = now();
  -- Papel sempre vendedor. Nasce indisponível para leads: a pessoa ainda não fez o primeiro
  -- acesso; a supervisora marca a disponibilidade depois, na equipe.
  insert into private.eva_franquia_membros(empresa_id, business_unit_id, user_id, papel, disponivel,
    disponivel_atualizado_em, cadastrado_por, atualizado_por)
  values (p_empresa_id, v_unit.id, p_user_id, 'vendedor', false, now(), v_actor, v_actor)
  on conflict (business_unit_id, user_id) do update set papel = 'vendedor',
    atualizado_por = excluded.atualizado_por, atualizado_em = now();
  perform private.eva_revenda_ensure_intake_queue(v_unit.id);

  -- Auditoria: quem cadastrou (actor_user_id), quando (occurred_at do ledger) e qual unidade.
  -- Sem e-mail, celular ou nome no evento.
  v_payload := jsonb_build_object('businessUnitId', v_unit.id, 'userId', p_user_id, 'papel', 'vendedor',
    'tipoContrato', v_tipo, 'origem', case when p_novo then 'convite_novo' else 'vinculo_existente' end);
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'commercial.business_unit', v_unit.id, 'franquia.supervisor_cadastrou_vendedor',
    'USER_REQUEST', v_payload, v_actor);
  return v_payload || jsonb_build_object('externalEffects', false);
end; $$;

revoke all on function private.eva_franquia_supervisor_ator(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function private.eva_franquia_alvo_so_vendedor(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.eva_franquia_supervisor_convite_preparar(uuid, uuid, text) from public, anon, service_role;
revoke all on function public.eva_franquia_supervisor_vendedor_vincular(uuid, uuid, uuid, text, boolean) from public, anon, service_role;
grant execute on function public.eva_franquia_supervisor_convite_preparar(uuid, uuid, text) to authenticated;
grant execute on function public.eva_franquia_supervisor_vendedor_vincular(uuid, uuid, uuid, text, boolean) to authenticated;

notify pgrst, 'reload schema';
commit;
