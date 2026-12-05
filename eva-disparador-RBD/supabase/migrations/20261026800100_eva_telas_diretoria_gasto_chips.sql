-- Telas (F1, 26/10): Diretoria igual ao dono também no gasto com chips.
--
-- Decisão do dono (26/10): Daniel e Michael (papel global c_level E admin)
-- ficam iguais a ele, inclusive em comprar, ativar e aquecer chips.
-- Regra: quem opera chips é o dono OU quem tem os papéis globais c_level e
-- admin, perfil ativo e é membro ativo da empresa (a capacidade
-- integrations.salvy.manage vem de 20261026800000 só para esse grupo).
-- Vendedor, supervisor, franqueado, gerente de vendas, operador e cliente
-- continuam fora: não têm c_level + admin.
--
-- O que muda:
--   1. private.eva_is_chip_director(user) e private.eva_chip_can_manage(empresa, user);
--   2. public.eva_my_chip_management(empresa) para as Edges (antes elas olhavam
--      ownerCLevel do contexto);
--   3. private.eva_chip_pipeline_require_owner aceita a Diretoria;
--   4. 'ownerCanManage' das 6 telas de chips passa a usar eva_chip_can_manage;
--   5. eva_salvy_provision_batch_approve aceita a Diretoria na primeira trava
--      (a segunda, integrations.salvy.manage na empresa do lote, continua).
-- 4 e 5 trocam UM trecho exato do texto vivo (conferido em produção: uma
-- ocorrência em cada) e conferem que dono, ACL, SECURITY DEFINER, search_path
-- e volatilidade não mudaram.

begin;

-- SECURITY DEFINER (justificativa): lê user_roles e private.eva_c_level_owner,
-- que o chamador não lê direto. Sem EXECUTE para papéis da API.
create or replace function private.eva_is_chip_director(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null
    and (
      coalesce(private.eva_is_c_level_owner(p_user_id), false)
      or (
        private.eva_profile_is_active(p_user_id)
        and exists (select 1 from public.user_roles r where r.user_id = p_user_id and r.role::text = 'c_level')
        and exists (select 1 from public.user_roles r where r.user_id = p_user_id and r.role::text = 'admin')
      )
    );
$$;
revoke all on function private.eva_is_chip_director(uuid) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): combina eva_is_chip_director com
-- eva_has_capability, ambas privadas. Sem EXECUTE para papéis da API.
create or replace function private.eva_chip_can_manage(p_empresa_id uuid, p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select coalesce(
    p_empresa_id is not null
      and private.eva_is_chip_director(p_user_id)
      and private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', p_user_id),
    false
  );
$$;
revoke all on function private.eva_chip_can_manage(uuid, uuid) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): responde só sobre o próprio usuário
-- (auth.uid()) se ele opera chips na empresa; as Edges usam no lugar de
-- ownerCLevel. Não revela nada de outros usuários.
create or replace function public.eva_my_chip_management(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select coalesce(private.eva_chip_can_manage(p_empresa_id, (select auth.uid())), false);
$$;
revoke all on function public.eva_my_chip_management(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_my_chip_management(uuid) to authenticated;

create or replace function private.eva_chip_pipeline_require_owner(p_empresa_id uuid)
returns uuid
language plpgsql
stable
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role' then
    raise exception 'Authenticated owner required' using errcode = '42501';
  end if;
  if not coalesce(private.eva_chip_can_manage(p_empresa_id, v_user), false) then
    raise exception 'Chip pipeline is restricted to the active C-Level owner or directorate' using errcode = '42501';
  end if;
  return v_user;
end;
$$;
revoke all on function private.eva_chip_pipeline_require_owner(uuid) from public, anon, authenticated;

create function private.eva_telas_chip_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path = '' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid = p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old) = 0 or (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'telas_chip_patch_mismatch: %', p_target;
  end if;
  execute replace(d, p_old, p_new);
  select * into strict a from pg_catalog.pg_proc where oid = p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'telas_chip_patch_security_changed: %', p_target;
  end if;
end; $$;
revoke all on function private.eva_telas_chip_patch(regprocedure, text, text) from public, anon, authenticated, service_role;

do $$
declare
  v_fn text;
begin
  foreach v_fn in array array[
    'public.eva_chip_pipeline_overview(uuid)',
    'public.eva_warmup_overview(uuid)',
    'public.eva_chip_pool_overview(uuid)',
    'public.eva_chip_router_overview(uuid)',
    'public.eva_customer_type_agents_overview(uuid)',
    'public.eva_whatsapp_official_overview(uuid)'
  ] loop
    perform private.eva_telas_chip_patch(
      v_fn::regprocedure,
      $old$'ownerCanManage', coalesce(private.eva_is_c_level_owner(v_user), false)$old$,
      $new$'ownerCanManage', coalesce(private.eva_chip_can_manage(p_empresa_id, v_user), false)$new$
    );
  end loop;

  perform private.eva_telas_chip_patch(
    'public.eva_salvy_provision_batch_approve(uuid,text)'::regprocedure,
    $old$if v_user is null or not coalesce(private.eva_is_c_level_owner(v_user), false) then$old$,
    $new$if v_user is null or not coalesce(private.eva_is_chip_director(v_user), false) then$new$
  );
end $$;

drop function private.eva_telas_chip_patch(regprocedure, text, text);

notify pgrst, 'reload schema';
commit;
