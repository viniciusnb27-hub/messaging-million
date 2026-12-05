-- G4 / GES-01: Empresa → Usuários aparecia para a Diretoria (capability
-- org.manage), mas a Edge Function admin-create-user só aceitava Super Admin:
-- a lista vinha vazia ("0 usuários") e salvar dava 403. Não havia outro jeito
-- de criar vendedor.
--
-- A Edge Function passa a ter um modo por empresa para quem não é Super Admin:
-- lista, cria e altera só membros ativos da empresa escolhida, só papéis
-- comerciais (seller, supervisor, sales_manager, franchise_manager), nunca
-- contas admin/c_level nem a própria. Esta RPC é a trava: diz se o usuário
-- logado tem org.manage na empresa, pela regra canônica
-- private.eva_has_capability (membro ativo + capabilities, ou o dono único).
--
-- SECURITY DEFINER (justificativa): authenticated não tem USAGE no schema
-- private, onde está private.eva_has_capability. A função só responde sobre o
-- próprio chamador (auth.uid(), sem parâmetro de usuário), devolve só um
-- boolean, recusa quem não vem com JWT authenticated (a service role passaria
-- sempre em eva_has_capability) e tem search_path vazio. EXECUTE só para
-- authenticated. A Edge Function chama com o token do usuário.
-- Nenhuma tabela, policy ou flag muda.
begin;

create or replace function public.eva_company_users_manage_allowed(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid() is not null
    and p_empresa_id is not null
    and coalesce(auth.role(), '') = 'authenticated'
    and coalesce(private.eva_has_capability(p_empresa_id, 'org.manage', auth.uid()), false);
$$;

revoke all on function public.eva_company_users_manage_allowed(uuid) from public, anon, service_role;
grant execute on function public.eva_company_users_manage_allowed(uuid) to authenticated;

commit;
