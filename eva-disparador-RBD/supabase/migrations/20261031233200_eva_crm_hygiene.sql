-- eva_crm_hygiene_20261031 (frente F4 do Trem 47): higiene do CRM, só leitura e sugestão.
--
-- 1. public.eva_crm_duplicate_suggestions(empresa): os pares PROPOSED de
--    public.crm_lead_duplicate_links (mesmo telefone, CPF ou CNPJ, gravados pela 20261023130000),
--    com nome, etapa e status de cada lado. Juntar continua sendo a decisão da Diretoria, um par por
--    vez, pela RPC que já existe (public.eva_diretoria_merge_leads). Nada é juntado sozinho.
-- 2. public.eva_diretoria_lsx_pending(empresa): as pendências OPEN/ACKNOWLEDGED de
--    public.eva_data_quality_issues (CPF, e-mail ou telefone usado por outro cliente na LSX e
--    acesso LSX não confirmado), para a Diretoria decidir uma a uma. Só a Diretoria.
-- 3. public.eva_crm_lead_family(lead): titular e dependentes (public.eva_client_relationships); nome só
--    dos leads que o usuário enxerga pela regra da franquia.
-- O opt-out aparece no card por eva_funnel_lead_profiles (campo optout), com a mesma regra do funil.
-- Sem efeito externo e sem escrita.
--
-- SECURITY DEFINER (justificativa): os vínculos de duplicado e de família ligam leads de
-- vendedores diferentes e as pendências da LSX ficam fora da leitura do vendedor. A lista de
-- duplicados exige acesso à empresa no CRM e mostra só pares em que os dois leads são visíveis
-- para quem pergunta (franquia); as pendências exigem a Diretoria
-- (private.eva_diretoria_actor_assert); a família exige acesso ao lead. Não devolve CPF.

begin;

create or replace function public.eva_crm_duplicate_suggestions(p_empresa_id uuid, p_limit integer default 200)
returns setof jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if p_empresa_id is null or auth.uid() is null or not coalesce(private.crm_has_empresa_access(p_empresa_id),false) then
    raise exception 'Você não tem acesso a esta empresa.' using errcode='42501';
  end if;
  return query
  select jsonb_build_object('link_id',d.id,'matched_on',d.matched_on,'created_at',d.created_at,
      'lead',jsonb_build_object('id',a.id,'name',a.contact_name,'stage',sa.name,'created_at',a.created_at),
      'keep',jsonb_build_object('id',b.id,'name',b.contact_name,'stage',sb.name,'created_at',b.created_at),
      'action','eva_diretoria_merge_leads')
    from public.crm_lead_duplicate_links d
    join public.crm_leads a on a.id=d.lead_id and a.empresa_id=d.empresa_id
    join public.crm_leads b on b.id=d.canonical_lead_id and b.empresa_id=d.empresa_id
    left join public.pipeline_stages sa on sa.id=a.stage_id
    left join public.pipeline_stages sb on sb.id=b.stage_id
   where d.empresa_id=p_empresa_id and d.status='PROPOSED'
     and a.lifecycle_status<>'archived' and b.lifecycle_status<>'archived'
     and public.crm_search_lead_visible(a.empresa_id,a.id,a.assigned_seller_id)
     and public.crm_search_lead_visible(b.empresa_id,b.id,b.assigned_seller_id)
   order by d.created_at desc
   limit least(greatest(coalesce(p_limit,200),1),1000);
end; $$;
revoke all on function public.eva_crm_duplicate_suggestions(uuid,integer) from public,anon,service_role;
grant execute on function public.eva_crm_duplicate_suggestions(uuid,integer) to authenticated;

create or replace function public.eva_diretoria_lsx_pending(p_empresa_id uuid)
returns setof jsonb language plpgsql stable security definer set search_path='' as $$
begin
  perform private.eva_diretoria_actor_assert(p_empresa_id);
  return query
  select jsonb_build_object('issue_id',q.id,'issue_code',q.issue_code,'severity',q.severity,'status',q.status,
      'entity_type',q.entity_type,'entity_id',q.entity_id,'detected_at',q.detected_at,
      'lead',case when l.id is not null then jsonb_build_object('id',l.id,'name',l.contact_name) end,
      'tipo',case
        when q.issue_code ilike '%cpf%' then 'CPF usado por outro cliente'
        when q.issue_code ilike '%email%' then 'E-mail usado por outro cliente'
        when q.issue_code ilike '%phone%' then 'Telefone usado por outro cliente'
        when q.issue_code ilike '%lsx_access%' then 'Acesso na LSX não confirmado'
        else q.issue_code end,
      'acoes',jsonb_build_array('eva_diretoria_merge_leads','eva_diretoria_archive_lead'))
    from public.eva_data_quality_issues q
    left join public.crm_leads l on l.id=q.entity_id and l.empresa_id=q.empresa_id
   where q.empresa_id=p_empresa_id and q.status in ('OPEN','ACKNOWLEDGED')
   order by case q.severity when 'BLOCKING' then 0 when 'ERROR' then 1 when 'WARNING' then 2 else 3 end, q.detected_at
   limit 500;
end; $$;
revoke all on function public.eva_diretoria_lsx_pending(uuid) from public,anon,service_role;
grant execute on function public.eva_diretoria_lsx_pending(uuid) to authenticated;

create or replace function public.eva_crm_lead_family(p_lead_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare l public.crm_leads; v_titular uuid;
begin
  l:=private.eva_funnel_lead_assert(p_lead_id);
  select r.responsible_client_id into v_titular from public.eva_client_relationships r
   where r.empresa_id=l.empresa_id and r.beneficiary_client_id=l.id and r.relationship_type='DEPENDENT' and r.status='ACTIVE'
   order by r.valid_from desc limit 1;
  v_titular:=coalesce(v_titular,l.id);
  return jsonb_build_object(
    -- Nome só de quem o usuário enxerga (franquia); os outros aparecem só com o id.
    'titular',(select jsonb_build_object('id',t.id,'name',case when public.crm_search_lead_visible(t.empresa_id,t.id,t.assigned_seller_id)
        then t.contact_name end) from public.crm_leads t
      where t.id=v_titular and t.empresa_id=l.empresa_id),
    'dependentes',coalesce((select jsonb_agg(jsonb_build_object('id',d.id,'name',case when public.crm_search_lead_visible(d.empresa_id,d.id,d.assigned_seller_id)
        then d.contact_name end,'desde',r.valid_from)
        order by r.valid_from)
      from public.eva_client_relationships r join public.crm_leads d on d.id=r.beneficiary_client_id and d.empresa_id=r.empresa_id
     where r.empresa_id=l.empresa_id and r.responsible_client_id=v_titular and r.relationship_type='DEPENDENT'
       and r.status='ACTIVE'),'[]'::jsonb),
    'ehTitular',v_titular=l.id);
end; $$;
revoke all on function public.eva_crm_lead_family(uuid) from public,anon,service_role;
grant execute on function public.eva_crm_lead_family(uuid) to authenticated;

commit;
