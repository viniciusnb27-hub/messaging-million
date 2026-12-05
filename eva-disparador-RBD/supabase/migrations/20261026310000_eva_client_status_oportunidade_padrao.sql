-- Status do cliente: lead sem plano, cortesia nem degustação é OPORTUNIDADE (contrato da
-- coordenação, seção 0: "sem plano ativo"; spec docs/eden/specs/eva-modelo-integrado-20261026.md).
--
-- Em produção (26/10) public.eva_client_status devolvia status NULL para 18 leads da
-- MobiMedical (13 ativos, 5 arquivados): painéis e filtros de status ficavam sem eles.
-- Agora o lead ativo sem nenhum status vira OPORTUNIDADE (fim da precedência, inativo na
-- LSX, segue recebendo oferta e follow-up, respeitando o opt-out). O lead arquivado saiu do
-- funil e continua sem status.
--
-- LSX: nenhum dos 18 tem vínculo, sync, cortesia ou pronto atendimento (conferido em
-- produção, só contagem). A reconciliação da LSX só age sobre quem tem vínculo, então esta
-- mudança não corta acesso de ninguém.
--
-- Patch do texto vivo de public.eva_client_status_resolve (uma ocorrência exata; mesmo
-- dono, ACL, SECURITY DEFINER e search_path vazio). Só aditiva; sem provedor nem segredo.
begin;

do $$ declare body text; marker text;
begin
 select pg_get_functiondef('public.eva_client_status_resolve(uuid,uuid)'::regprocedure) into body;
 marker:=$m$    if v_since is not null then v_status:='OPORTUNIDADE'; end if;
  end if;
$m$;
 if (length(body)-length(replace(body,marker,'')))/length(marker)<>1 then
  raise exception 'client_status_oportunidade_patch_mismatch';
 end if;
 execute replace(body,marker,marker||$r$  -- 20261026310000: no plan, courtesy or free visit is an opportunity; archived is out.
  if v_status is null and exists(select 1 from public.crm_leads l
      where l.id=p_client_id and l.empresa_id=p_empresa and l.lifecycle_status is distinct from 'archived') then
    v_status:='OPORTUNIDADE';
    select l.created_at into v_since from public.crm_leads l where l.id=p_client_id;
  end if;
$r$);
end; $$;

notify pgrst,'reload schema';
commit;
