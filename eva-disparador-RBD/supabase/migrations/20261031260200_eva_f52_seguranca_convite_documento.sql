-- F52-S (29/10): correções de segurança das revisões do Trem 51. Só aditiva: nada muda em
-- tabela, dado, policy ou flag; troca o GRANT de uma RPC, cria uma função nova e dá uma versão
-- nova (CREATE OR REPLACE, mesma assinatura) a duas funções existentes. As migrations do 51
-- (20261031241200 e 20261031242100) vão para produção antes desta e não são editadas.
--
-- 1. Convite da supervisora (20261031241200): o "preparar" separava 'criar' (e-mail sem conta)
--    de 'indisponivel' (conta existente) e era executável pelo authenticated. A supervisora
--    chamando o banco direto descobria se um e-mail existe na EVA. Agora:
--      - a versão de 3 argumentos perde o EXECUTE de todos e passa a recusar sempre;
--      - a versão nova, com p_actor_user_id, é EXECUTE só do service_role. A edge
--        admin-create-user confere antes, com o JWT de quem chama (eva_franquia_meu_acesso),
--        que a pessoa é supervisora da unidade, e chama esta função com o service_role
--        passando o id já validado no servidor. Aqui a checagem é refeita com o id recebido
--        (private.eva_franquia_supervisor_ator_de): flag da empresa, perfil ativo, membro da
--        empresa, unidade de franquia ativa, não Diretoria e papel supervisor na unidade.
--      - a resposta traz dbNowMs (now() do banco, em ms): a edge usa este horário, e não o
--        relógio dela, para conferir que a conta do Auth foi criada nesta requisição.
--    O vincular continua como estava (authenticated, recusa única para todo alvo indisponível).
-- 2. Nova venda do vendedor (20261031242100): private.eva_customer_identity_attach confere o
--    dígito verificador (eva_clinic_valid_cpf / eva_cnpj_canonical), mas devolve
--    {"status":"invalid"} e o eva_vendedor_venda_documento descartava o retorno (perform): a
--    venda nascia com documento inválido ignorado em silêncio. A versão nova recusa CPF/CNPJ
--    com dígito errado ('CPF ou CNPJ inválido.', hint documento_invalido) antes de gravar; como
--    roda dentro de eva_vendedor_venda_criar, o lead recém-inserido volta junto (mesma transação).
--
-- SECURITY DEFINER (justificativa): as funções leem private.eva_business_units, auth.users e as
-- flags privadas, que nenhum papel da API lê. O preparar novo e o ator_de são EXECUTE só do
-- service_role (o ator_de, de ninguém); o documento continua só do authenticated, conferindo o
-- vendedor dono do lead por auth.uid().
begin;

-- Quem chama, a partir de um id já validado no servidor (sem auth.uid(): roda sob service_role).
create or replace function private.eva_franquia_supervisor_ator_de(
  p_empresa_id uuid, p_business_unit_id uuid, p_actor_user_id uuid
) returns table(actor uuid, unit_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid; v_unit private.eva_business_units;
begin
  if p_empresa_id is null or p_business_unit_id is null
    or not private.eva_chips_flag(p_empresa_id, 'eva.franquia_supervisor_cadastra_vendedor') then
    raise exception 'franquia_supervisor_cadastro_desligado' using errcode = '42501';
  end if;
  v_actor := private.eva_resolve_profile_user_id(p_actor_user_id);
  if p_actor_user_id is null or v_actor is null
    or not coalesce(private.eva_profile_is_active(v_actor), false)
    or not coalesce(private.eva_is_member(p_empresa_id, v_actor), false) then
    raise exception 'franquia_sem_acesso' using errcode = '42501';
  end if;
  select * into v_unit from private.eva_business_units u
   where u.id = p_business_unit_id and u.empresa_id = p_empresa_id and u.active
     and u.unit_type = 'franchise_external' and u.commercial_model = 'mobimedical_revenda_20261004';
  if not found then
    raise exception 'franquia_nao_encontrada' using errcode = '22023';
  end if;
  -- A Diretoria usa Usuários, não este caminho (igual a private.eva_franquia_supervisor_ator).
  if private.eva_franquia_e_clevel(p_empresa_id, v_actor)
    or private.eva_franquia_papel(v_unit, v_actor) is distinct from 'supervisor' then
    raise exception 'franquia_sem_acesso' using errcode = '42501';
  end if;
  return query select v_actor, v_unit.id;
end; $$;

-- Preparar (versão do servidor): mesma decisão da 241200, com o ator recebido da edge.
create or replace function public.eva_franquia_supervisor_convite_preparar(
  p_empresa_id uuid, p_business_unit_id uuid, p_email text, p_actor_user_id uuid
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_actor uuid; v_unit_id uuid; v_unit private.eva_business_units; v_user uuid;
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_now jsonb := jsonb_build_object('dbNowMs', floor(extract(epoch from now()) * 1000)::bigint);
begin
  select a.actor, a.unit_id into v_actor, v_unit_id
    from private.eva_franquia_supervisor_ator_de(p_empresa_id, p_business_unit_id, p_actor_user_id) a;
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
  if v_user is null then
    return jsonb_build_object('acao', 'criar', 'externalEffects', false) || v_now;
  end if;
  if exists(select 1 from public.commercial_team_members m
      where m.team_id = v_unit.source_commercial_team_id and m.seller_user_id = v_user and m.active) then
    return jsonb_build_object('acao', 'ja_na_equipe', 'externalEffects', false) || v_now;
  end if;
  if v_user in (v_actor, v_unit.franchise_owner_user_id, v_unit.supervisor_user_id)
    or not private.eva_franquia_alvo_so_vendedor(p_empresa_id, v_user)
    or not private.eva_revenda_seller_eligible(p_empresa_id, v_unit, v_user) then
    return jsonb_build_object('acao', 'indisponivel', 'externalEffects', false) || v_now;
  end if;
  return jsonb_build_object('acao', 'vincular', 'userId', v_user, 'externalEffects', false) || v_now;
end; $$;

-- A versão de 3 argumentos (chamada como a supervisora) não responde mais a ninguém.
create or replace function public.eva_franquia_supervisor_convite_preparar(
  p_empresa_id uuid, p_business_unit_id uuid, p_email text
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  raise exception 'franquia_sem_acesso' using errcode = '42501';
end; $$;

-- Documento da nova venda: dígito verificador conferido antes de gravar.
create or replace function public.eva_vendedor_venda_documento(
  p_empresa_id uuid, p_lead_id uuid, p_cpf text, p_cnpj text)
returns void language plpgsql volatile security definer set search_path='' as $$
declare
  v_cpf text := nullif(regexp_replace(coalesce(p_cpf, ''), '[^0-9]', '', 'g'), '');
begin
  if auth.uid() is null or p_empresa_id is null or p_lead_id is null
     or not private.eva_patient_plan_flag(p_empresa_id,'eva.vendedor_nova_venda')
     or not exists (select 1 from public.crm_leads l where l.id=p_lead_id and l.empresa_id=p_empresa_id
                     and l.assigned_seller_id=auth.uid()) then
    raise exception 'Você não tem acesso a esta venda.' using errcode='42501';
  end if;
  if (p_cpf is not null and not private.eva_clinic_valid_cpf(v_cpf))
     or (p_cnpj is not null and private.eva_cnpj_canonical(p_cnpj) is null) then
    raise exception 'CPF ou CNPJ inválido.' using errcode='22023', hint='documento_invalido';
  end if;
  if p_cpf is not null then
    perform private.eva_customer_identity_attach(p_empresa_id,p_lead_id,'cpf',p_cpf,'vendedor_nova_venda');
  end if;
  if p_cnpj is not null then
    perform private.eva_customer_identity_attach(p_empresa_id,p_lead_id,'cnpj',p_cnpj,'vendedor_nova_venda');
  end if;
end; $$;

revoke all on function private.eva_franquia_supervisor_ator_de(uuid, uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.eva_franquia_supervisor_convite_preparar(uuid, uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.eva_franquia_supervisor_convite_preparar(uuid, uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.eva_franquia_supervisor_convite_preparar(uuid, uuid, text, uuid) to service_role;
revoke all on function public.eva_vendedor_venda_documento(uuid,uuid,text,text) from public,anon,service_role;
grant execute on function public.eva_vendedor_venda_documento(uuid,uuid,text,text) to authenticated;

notify pgrst, 'reload schema';
commit;
