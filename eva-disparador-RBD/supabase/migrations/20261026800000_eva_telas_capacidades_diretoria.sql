-- Telas (F1, 26/10): capacidades da Diretoria no vocabulário V11.
--
-- Problema: as capacidades executive.read, org.read, bi.executive.read,
-- integrations.read e campaigns:manage só chegavam ao dono pelo curinga "*"
-- (private.eva_is_c_level_owner). A Diretoria (papel global c_level, membro
-- ativo da empresa) ficava sem Visão geral, Cockpit, BI, Integrações,
-- Aquecimento e Plano de chips. Os templates de cargo nunca carregam "*".
--
-- Correção: private.eva_effective_capabilities passa a conceder um conjunto
-- explícito de LEITURA da Diretoria a quem tem papel global c_level E é
-- membro ativo da empresa (private.eva_is_member), e integrations.read a
-- quem tem papel global admin e é membro ativo. Nada muda para vendedor,
-- supervisor, gerente de vendas, franqueado, operador ou cliente.
-- Overrides "deny" continuam valendo sobre esses grants.
--
-- Gasto com chips: integrations.salvy.manage vai para quem tem c_level E
-- admin globais e é membro ativo (decisão do dono, 26/10); a trava de quem
-- opera chips fica em 20261026800100. Ações "manage" de finanças/RH/org
-- não são concedidas aqui.
--
-- Corpo idêntico à segunda definição de 20260901220000 (a que está em produção; md5 do prosrc conferido), mais os blocos
-- marcados com "F1 26/10". Mesma assinatura, dono, ACL e SECURITY DEFINER.

begin;

-- SECURITY DEFINER (justificativa): lê user_roles, eva_org_positions, templates e
-- overrides, que o usuário não lê direto; só é chamada por outras funções
-- SECURITY DEFINER (eva_has_capability, eva_my_runtime_context). Sem EXECUTE
-- para papéis da API, igual à ACL atual de produção (só postgres).
create or replace function private.eva_effective_capabilities(p_empresa_id uuid, p_user_id uuid)
returns text[]
language sql
security definer
set search_path = pg_catalog, private
as $$
with owner_caps(capability) as (
  select '*' where private.eva_is_c_level_owner(p_user_id)
), role_caps(capability) as (
  select 'sales.workspace.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('sales_manager','supervisor','seller'))
  union all select 'sales.claim' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('supervisor','seller'))
  union all select 'sales.followup.manage' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('supervisor','seller'))
  union all select 'sales.proposal.manage' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='seller')
  union all select 'sales.pipeline.manage' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='seller')
  union all select 'goals.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('sales_manager','supervisor','seller','franchise_manager'))
  union all select 'franchise.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'franchise.finance.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'franchise.bi.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'supervision.workspace.read'
    where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='supervisor')
      and private.eva_has_supervised_team(p_empresa_id, p_user_id)
  union all select 'supervision.team.read'
    where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='supervisor')
      and private.eva_has_supervised_team(p_empresa_id, p_user_id)
  union all select 'supervision.results.read'
    where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='supervisor')
      and private.eva_has_supervised_team(p_empresa_id, p_user_id)
  union all select 'goals.read' where private.eva_is_c_level_owner(p_user_id)
  union all select 'executive.read' where private.eva_is_c_level_owner(p_user_id)
  union all select 'org.read' where private.eva_is_c_level_owner(p_user_id)
  union all select 'finance.management.read' where private.eva_is_c_level_owner(p_user_id)
  union all select 'finance.dre.read' where private.eva_is_c_level_owner(p_user_id)
  union all select 'bi.executive.read' where private.eva_is_c_level_owner(p_user_id)
  -- F1 26/10: Diretoria (papel global c_level, membro ativo da empresa).
  union all select directorate.capability
    from unnest(array[
      'executive.read', 'org.read', 'goals.read',
      'finance.management.read', 'finance.dre.read', 'finance.cash.read',
      'finance.centers.read', 'finance.units.read', 'finance.debt.read',
      'finance.budget.read', 'finance.planning.read', 'finance.receivables.read',
      'franchise.read.all', 'bi.executive.read', 'bi.finance.read',
      'hr.read', 'legal.tenders.read', 'sales.workspace.read',
      'integrations.read', 'orchestration.read', 'campaigns:manage'
    ]) as directorate(capability)
    where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
      and private.eva_is_member(p_empresa_id, p_user_id)
  -- F1 26/10: admin global, membro ativo, lê a central de integrações
  -- (Aquecimento e Plano de chips em modo leitura).
  union all select 'integrations.read'
    where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='admin')
      and private.eva_is_member(p_empresa_id, p_user_id)
  -- F1 26/10: Diretoria igual ao dono no gasto com chips (c_level E admin
  -- globais, membro ativo). A trava completa está em
  -- private.eva_chip_can_manage (20261026800100).
  union all select 'integrations.salvy.manage'
    where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
      and exists(select 1 from public.user_roles where user_id=p_user_id and role::text='admin')
      and private.eva_is_member(p_empresa_id, p_user_id)
), template_caps(capability) as (
  select capability
  from private.eva_org_positions position
  join private.eva_capability_templates template
    on template.template_key=position.capability_template_key and template.active
  cross join lateral unnest(template.capabilities) capability
  where position.empresa_id=p_empresa_id and position.user_id=p_user_id and position.active
    and position.active_from <= current_date and (position.active_until is null or position.active_until>=current_date)
    and capability <> '*'
    and capability <> 'supervision'
    and capability not like 'supervision.%'
), grants(capability) as (
  select capability from private.eva_user_capability_overrides
  where empresa_id=p_empresa_id and user_id=p_user_id and effect='grant' and capability <> '*'
    and capability <> 'supervision'
    and capability not like 'supervision.%'
), denies(capability) as (
  select capability from private.eva_user_capability_overrides
  where empresa_id=p_empresa_id and user_id=p_user_id and effect='deny' and capability <> '*'
), all_caps as (
  select capability from owner_caps
  union select capability from role_caps
  union select capability from template_caps
  union select capability from grants
)
select coalesce(
  array_agg(distinct capability order by capability)
    filter (where capability not in(select capability from denies)),
  '{}'::text[]
)
from all_caps;
$$;

revoke all on function private.eva_effective_capabilities(uuid,uuid) from public, anon, authenticated, service_role;

comment on function private.eva_effective_capabilities(uuid,uuid) is
  'EVA capability authority. Only the active supervisor role with an active company membership and assigned active commercial team derives supervision reads; templates and overrides may deny but never grant supervision scope. Directorate (global c_level + active membership) gets an explicit read set plus campaigns:manage, and integrations.salvy.manage when also global admin; global admin + active membership gets integrations.read (F1 26/10).';

commit;
