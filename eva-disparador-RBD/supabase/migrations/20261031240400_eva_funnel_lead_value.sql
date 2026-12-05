-- eva_funnel_lead_value_20261031: valor do card do CRM (forward-fix do teste real do dono, 29/10).
-- O card e a faixa "Em negociação" mostravam "Sem valor" / R$ 0,00 porque crm_leads.value quase nunca é
-- preenchido. A leitura do card (eva_funnel_lead_profiles) passa a trazer valor_cents e valor_origem, com a
-- mesma regra do painel do funil: contrato (cliente ativo = mensalidade do contrato) -> valor do lead ->
-- plano sugerido -> plano MobiMedical mais barato. Só leitura: mesma assinatura, mesmos grants, nada é gravado.
create or replace function public.eva_funnel_lead_profiles(p_empresa_id uuid, p_lead_ids uuid[])
returns setof jsonb language plpgsql stable security definer set search_path='' as $$
declare r record; v_since timestamptz; v_deadline integer; v_value bigint; v_origin text; v_default bigint;
begin
  if p_empresa_id is null or p_lead_ids is null or pg_catalog.cardinality(p_lead_ids)=0 then return; end if;
  if auth.uid() is null or not coalesce(private.crm_has_empresa_access(p_empresa_id),false) then return; end if;
  v_default:=private.eva_funnel_default_plan_cents(p_empresa_id);
  for r in select l.*, s.funnel_key, s.funnel_phase, p.temperature, p.intent, p.objection, p.next_action,
        p.suggested_plan, p.best_time, p.origin, p.segment, p.needs_human, p.priority, p.queue_reason,
        pr.name human_name
      from public.crm_leads l
      left join public.pipeline_stages s on s.id=l.stage_id
      left join public.eva_lead_profiles p on p.lead_id=l.id
      left join public.profiles pr on pr.id=l.human_owner_user_id
     where l.id=any(p_lead_ids[1:1000]) and l.empresa_id=p_empresa_id loop
    if not public.crm_search_lead_visible(r.empresa_id,r.id,r.assigned_seller_id) then continue; end if;
    v_since:=private.eva_funnel_stage_since(r.id);
    v_value:=null; v_origin:=null;
    select o.amount_cents into v_value from public.eva_finance_contracts c
      join public.eva_finance_offers o on o.id=c.offer_id
     where c.empresa_id=r.empresa_id and c.source_lead_id=r.id and c.status in ('draft','active') and c.cancelled_at is null
     order by (c.status='active') desc, c.created_at desc limit 1;
    if v_value is not null then v_origin:='contrato';
    elsif coalesce(r.value,0)>0 then v_value:=(r.value*100)::bigint; v_origin:='lead';
    else
      if r.suggested_plan is not null then
        select min(o.amount_cents) into v_value from public.eva_finance_offers o
         where o.empresa_id=r.empresa_id and o.active and o.billing_interval='monthly' and o.amount_cents>0
           and o.name ilike '%'||r.suggested_plan||'%';
        if v_value is not null then v_origin:='plano_sugerido'; end if;
      end if;
      if v_value is null and coalesce(v_default,0)>0 then v_value:=v_default; v_origin:='plano_padrao'; end if;
    end if;
    v_deadline:=null;
    if r.funnel_key is not null then
      select c.deadline_hours into v_deadline from private.eva_funnel_stage_rule(r.empresa_id,r.funnel_key) c;
    end if;
    return next jsonb_build_object(
      'lead_id',r.id,'funnel_key',r.funnel_key,'fase',r.funnel_phase,
      'temperatura',r.temperature,'intencao',r.intent,'objecao',r.objection,
      'proxima_acao',coalesce(r.next_action,private.eva_funnel_next_action(r.funnel_key)),
      'plano_sugerido',r.suggested_plan,'melhor_horario',r.best_time,'origem',r.origin,'segmento',r.segment,
      'com_vendedor',r.human_owner_since is not null,'com_vendedor_desde',r.human_owner_since,
      'atendimento_humano',case when r.human_owner_since is not null then coalesce(r.human_name,'Vendedor') end,
      'precisa_humano',coalesce(r.needs_human,false),'prioridade',coalesce(r.priority,0),'motivo_fila',r.queue_reason,
      'valor_cents',v_value,'valor_origem',v_origin,
      'stage_since',v_since,'prazo_horas',v_deadline,
      'estourou_prazo',v_deadline is not null and v_since+make_interval(hours=>v_deadline)<pg_catalog.now(),
      'optout',private.eva_funil_lead_optout(r.empresa_id,r.id),
      'duplicado',exists(select 1 from public.crm_lead_duplicate_links d where d.empresa_id=r.empresa_id
        and d.status='PROPOSED' and (d.lead_id=r.id or d.canonical_lead_id=r.id)),
      'titular_id',(select x.responsible_client_id from public.eva_client_relationships x
        where x.empresa_id=r.empresa_id and x.beneficiary_client_id=r.id and x.relationship_type='DEPENDENT'
          and x.status='ACTIVE' order by x.valid_from desc limit 1),
      'dependentes',(select count(*) from public.eva_client_relationships x
        where x.empresa_id=r.empresa_id and x.responsible_client_id=r.id and x.relationship_type='DEPENDENT'
          and x.status='ACTIVE'));
  end loop;
end; $$;
revoke all on function public.eva_funnel_lead_profiles(uuid,uuid[]) from public,anon,service_role;
grant execute on function public.eva_funnel_lead_profiles(uuid,uuid[]) to authenticated;

-- Estado do funil de 13 etapas para o botão da Diretoria no CRM (aplicado em dd/mm / Aplicar).
-- SECURITY DEFINER (justificativa): lê private.eva_funnel13_snapshots, que o cliente não alcança; só a
-- Diretoria passa (private.eva_funnel13_actor -> eva_diretoria_actor_assert, 42501 para os outros); só leitura.
create or replace function public.eva_funnel13_status(p_empresa_id uuid, p_pipeline_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_at timestamptz;
begin
  perform private.eva_funnel13_actor(p_empresa_id);
  select s.applied_at into v_at from private.eva_funnel13_snapshots s
   where s.empresa_id=p_empresa_id and s.pipeline_id=p_pipeline_id and s.reverted_at is null
   order by s.applied_at desc limit 1;
  return jsonb_build_object('pipelineId',p_pipeline_id,'applied',private.eva_funnel13_active(p_pipeline_id),
    'appliedAt',v_at,'flagOn',private.eva_patient_plan_flag(p_empresa_id,'eva.funnel_13_stages'),'externalEffects',false);
end; $$;
revoke all on function public.eva_funnel13_status(uuid,uuid) from public,anon,service_role;
grant execute on function public.eva_funnel13_status(uuid,uuid) to authenticated;
