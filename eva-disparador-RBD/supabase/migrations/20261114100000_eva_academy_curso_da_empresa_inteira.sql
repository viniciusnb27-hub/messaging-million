-- Academy: curso sem produto e sem unidade vale para a empresa toda.
-- Causa: private.eva_academy_can_access_course_scope (20261015060300) só liberava curso sem unidade
-- a quem tem academy.company.read (Diretoria). O único curso publicado ("Formação de vendedores
-- Yatta") não tem unidade nem produto, então vendedor, supervisor e franquia recebiam courses=[]
-- em eva_academy_snapshot.
-- Regra nova: p_product_id e p_business_unit_id nulos + academy.learn NA empresa do curso
-- (p_empresa_id). Curso com unidade ou com produto segue restrito como antes. Mesmo search_path e
-- mesmos grants da definição anterior (a única, 20261015060300).

-- SECURITY DEFINER (justificativa): lê eva_products, eva_user_product_access, commercial_teams e private.eva_business_units,
-- que o authenticated não alcança, para decidir a visibilidade do curso. Só é chamada por RPCs do Academy
-- (snapshot, matrícula, aula, certificação) com a empresa do próprio curso; confere o contexto único e
-- academy.learn/company.read na empresa informada. EXECUTE revogado de public, anon e authenticated abaixo.
create or replace function private.eva_academy_can_access_course_scope(
  p_empresa_id uuid,p_user_id uuid,p_product_id uuid,p_business_unit_id uuid
) returns boolean language sql stable security definer
set search_path=pg_catalog,public,private
as $$
  select private.eva_can_access_single_eva_context(p_empresa_id,p_user_id)
    and (p_product_id is null or exists(
      select 1 from public.eva_products product
      where product.id=p_product_id and product.status='active' and product.academy_enabled
        and (private.eva_academy_has_capability(p_empresa_id,p_user_id,'academy.content.publish')
          or exists(select 1 from public.eva_user_product_access access_row
            where access_row.empresa_id=p_empresa_id and access_row.user_id=p_user_id
              and access_row.product_id=product.id and access_row.access_status='enabled'
              and access_row.can_open and access_row.valid_from<=now()
              and (access_row.valid_until is null or access_row.valid_until>=now())))))
    and (
      private.eva_academy_has_capability(p_empresa_id,p_user_id,'academy.company.read')
      or (p_product_id is null and p_business_unit_id is null
        and private.eva_academy_has_capability(p_empresa_id,p_user_id,'academy.learn'))
      or (p_business_unit_id is not null and (
        (private.eva_academy_has_capability(p_empresa_id,p_user_id,'academy.franchise.read')
          and private.eva_business_unit_has_assigned_scope(p_empresa_id,p_user_id,p_business_unit_id)
          and private.eva_academy_unit_scope_is_unambiguous(p_empresa_id,p_business_unit_id))
        or exists(select 1 from private.eva_business_units unit
          join public.commercial_teams team on team.id=unit.source_commercial_team_id and team.active
          where unit.id=p_business_unit_id and unit.empresa_id=p_empresa_id and unit.active
            and private.eva_academy_unit_scope_is_unambiguous(p_empresa_id,unit.id)
            and (team.supervisor_user_id=p_user_id or exists(select 1 from public.commercial_team_members member
              where member.team_id=team.id and member.seller_user_id=p_user_id and member.active)))
      )));
$$;
revoke all on function private.eva_academy_can_access_course_scope(uuid,uuid,uuid,uuid) from public,anon,authenticated;
