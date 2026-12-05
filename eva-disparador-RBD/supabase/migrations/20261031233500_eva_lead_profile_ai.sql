-- eva_lead_profile_ai_20261031 (frente F4b do Trem 47): IA econômica do perfil vivo do lead.
-- Depende da base da F4 (public.eva_lead_profiles, private.eva_lead_profile_queue,
-- private.eva_lead_profile_write; migration 20261031233100). Contrato: f47-4-interface.md.
--
-- 1. Flag eva.lead_live_profile_ai (nasce OFF): sem ela o claim devolve fila vazia e o worker
--    (supabase/functions/eva-lead-profile-worker) não chama IA nenhuma.
-- 2. eva_lead_profile_ai_claim: pega a mensagem mais nova de cada lead (as anteriores do mesmo
--    lead na fila são marcadas "superseded": 1 chamada de IA por lead, não por mensagem).
--    Só pega o lead depois de 3 minutos sem mensagem nova do cliente: uma rajada de
--    mensagens vira uma chamada só, feita quando ele para de falar.
-- 3. eva_lead_profile_ai_context: conversa recente, etapa, perfil atual e planos ativos.
-- 4. eva_lead_profile_ai_apply: valida e grava o resultado pelo caminho único
--    private.eva_lead_profile_write (evento lead.profile.changed, fonte 'ai') e copia o perfil
--    para conversations.lead_data.perfil_vivo (formato que a conversa da F13 lê).
-- Sem efeito externo: o banco não envia nem cobra; a chamada ao modelo é do worker.
--
-- SECURITY DEFINER (justificativa): a fila e o perfil ficam em tabelas sem acesso direto
-- (RLS fechada, sem GRANT) e o contexto lê mensagens/planos de várias tabelas. As três RPCs só
-- aceitam service_role (auth.role()), têm search_path vazio e o GRANT só para service_role.
-- Área sensível (tenant/franquia): revisão humana.
-- dono: Diretoria da MobiMedical liga eva.lead_live_profile_ai por empresa, depois de
-- eva.lead_live_profile (regras) estar ligada.

begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled) values
  ('eva.lead_live_profile_ai', false)
on conflict (flag_key) do nothing;

create or replace function public.eva_lead_profile_ai_claim(p_limit integer default 25)
returns table(queue_id bigint, empresa_id uuid, lead_id uuid, message_id uuid)
language plpgsql volatile security definer set search_path='' as $$
#variable_conflict use_column
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Só o worker da Eva.' using errcode='42501';
  end if;
  -- 1 chamada por lead: mensagens antigas do mesmo lead saem da fila sem custo.
  update private.eva_lead_profile_queue q
     set done_at=pg_catalog.now(), last_error='superseded'
   where q.done_at is null
     and (q.claimed_at is null or q.claimed_at<pg_catalog.now()-interval '10 minutes')
     and private.eva_patient_plan_flag(q.empresa_id,'eva.lead_live_profile_ai')
     and exists(select 1 from private.eva_lead_profile_queue n
                 where n.lead_id=q.lead_id and n.done_at is null
                   and (n.created_at,n.id)>(q.created_at,q.id));
  return query
  with c as (
    select q.id from private.eva_lead_profile_queue q
     where q.done_at is null and (q.claimed_at is null or q.claimed_at<pg_catalog.now()-interval '10 minutes')
       and q.attempts<5 and private.eva_patient_plan_flag(q.empresa_id,'eva.lead_live_profile_ai')
       -- Espera o cliente parar de falar (economia de IA).
       and q.created_at<pg_catalog.now()-interval '3 minutes'
     order by q.created_at limit least(greatest(coalesce(p_limit,25),1),200)
     for update skip locked)
  update private.eva_lead_profile_queue q set claimed_at=pg_catalog.now(), attempts=q.attempts+1
    from c where q.id=c.id
  returning q.id, q.empresa_id, q.lead_id, q.message_id;
end; $$;
revoke all on function public.eva_lead_profile_ai_claim(integer) from public,anon,authenticated;
grant execute on function public.eva_lead_profile_ai_claim(integer) to service_role;

create or replace function public.eva_lead_profile_ai_context(p_queue_id bigint)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare q private.eva_lead_profile_queue; l public.crm_leads; v_stage record; v_prof jsonb;
  v_msgs jsonb; v_plans jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Só o worker da Eva.' using errcode='42501';
  end if;
  select * into q from private.eva_lead_profile_queue x where x.id=p_queue_id and x.done_at is null;
  if q.id is null or not private.eva_patient_plan_flag(q.empresa_id,'eva.lead_live_profile_ai') then
    return jsonb_build_object('enabled',false);
  end if;
  select * into l from public.crm_leads x where x.id=q.lead_id and x.empresa_id=q.empresa_id;
  if l.id is null then return jsonb_build_object('enabled',false); end if;
  select s.name, s.funnel_key into v_stage from public.pipeline_stages s where s.id=l.stage_id;
  select jsonb_build_object('segment',p.segment,'origin',p.origin,'temperature',p.temperature,
      'intent',p.intent,'objection',p.objection,'suggested_plan',p.suggested_plan,
      'best_time',p.best_time,'next_action',p.next_action)
    into v_prof from public.eva_lead_profiles p where p.lead_id=l.id;
  select coalesce(jsonb_agg(jsonb_build_object('role',m.role,'content',left(m.content,800),'at',m.created_at)
      order by m.created_at),'[]'::jsonb)
    into v_msgs
    from (select x.role::text role, x.content, x.created_at from public.messages x
           where x.conversation_id=l.conversation_id and x.role::text in ('user','assistant')
             and x.content is not null and pg_catalog.btrim(x.content)<>''
           order by x.created_at desc limit 12) m;
  select coalesce(jsonb_agg(jsonb_build_object('name',o.name,'amount_cents',o.amount_cents,
      'interval',o.billing_interval) order by o.amount_cents),'[]'::jsonb)
    into v_plans from public.eva_finance_offers o
   where o.empresa_id=l.empresa_id and o.active and o.amount_cents>0
     and o.legacy_source='eva_mobimedical_plan_control';
  return jsonb_build_object('enabled',true,'queue_id',q.id,'lead_id',l.id,'empresa_id',l.empresa_id,
    'conversation_id',l.conversation_id,'optout',private.eva_funil_lead_optout(l.empresa_id,l.id),
    'stage',jsonb_build_object('name',v_stage.name,'funnel_key',v_stage.funnel_key),
    'profile',coalesce(v_prof,'{}'::jsonb),'messages',v_msgs,'plans',v_plans);
end; $$;
revoke all on function public.eva_lead_profile_ai_context(bigint) from public,anon,authenticated;
grant execute on function public.eva_lead_profile_ai_context(bigint) to service_role;

create or replace function public.eva_lead_profile_ai_apply(
  p_queue_id bigint, p_lead_id uuid, p_patch jsonb default null,
  p_skip_reason text default null, p_error text default null)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare q private.eva_lead_profile_queue; v_patch jsonb:='{}'::jsonb; k text; v_res jsonb; p public.eva_lead_profiles;
  v_conv uuid;
  v_keys constant text[]:=array['temperature','intent','objection','suggested_plan','next_action','best_time',
    'needs_human','priority','queue_reason'];
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Só o worker da Eva.' using errcode='42501';
  end if;
  select * into q from private.eva_lead_profile_queue x where x.id=p_queue_id and x.lead_id=p_lead_id for update;
  if q.id is null then raise exception 'Fila inexistente.' using errcode='22023'; end if;
  if q.done_at is not null then
    return jsonb_build_object('replayed',true,'externalEffects',false);
  end if;
  if p_error is not null then
    -- Devolve à fila (nova tentativa até 5).
    update private.eva_lead_profile_queue set claimed_at=null, last_error=left(p_error,500) where id=q.id;
    return jsonb_build_object('released',true,'externalEffects',false);
  end if;
  if p_skip_reason is not null or p_patch is null then
    update private.eva_lead_profile_queue
       set done_at=pg_catalog.now(), last_error=left('skip:'||coalesce(p_skip_reason,'empty'),500) where id=q.id;
    return jsonb_build_object('skipped',true,'externalEffects',false);
  end if;
  if jsonb_typeof(p_patch)<>'object' then raise exception 'Perfil inválido.' using errcode='22023'; end if;
  for k in select jsonb_object_keys(p_patch) loop
    if k<>all(v_keys) then raise exception 'Campo fora do perfil: %', k using errcode='22023'; end if;
    v_patch:=v_patch||jsonb_build_object(k,p_patch->k);
  end loop;
  if (v_patch ? 'temperature' and (v_patch->>'temperature') not in ('quente','morna','fria'))
     or (v_patch ? 'intent' and (v_patch->>'intent') not in
        ('comprar','preco','duvida','degustacao','suporte','cancelar','reclamar','sem_intencao'))
     or (v_patch->>'objection' is not null and (v_patch->>'objection') not in
        ('preco','tempo','confianca','ja_tem','decisor','outra'))
     or (v_patch->>'best_time' is not null and (v_patch->>'best_time') not in
        ('manha','tarde','noite','comercial'))
     or (v_patch ? 'priority' and (jsonb_typeof(v_patch->'priority')<>'number'
        or (v_patch->>'priority')::numeric not between 0 and 100))
     or (v_patch ? 'needs_human' and jsonb_typeof(v_patch->'needs_human')<>'boolean') then
    raise exception 'Valor fora da lista do perfil.' using errcode='22023';
  end if;
  -- Caminho único: grava a diferença e o evento lead.profile.changed (fonte 'ai').
  v_res:=private.eva_lead_profile_write(q.lead_id,v_patch,'ai');
  -- Formato que a conversa de venda (F13) lê: conversations.lead_data.perfil_vivo.
  select * into p from public.eva_lead_profiles x where x.lead_id=q.lead_id;
  select l.conversation_id into v_conv from public.crm_leads l where l.id=q.lead_id and l.empresa_id=q.empresa_id;
  if v_conv is not null and p.lead_id is not null then
    update public.conversations c
       set lead_data=coalesce(c.lead_data,'{}'::jsonb)||jsonb_build_object('perfil_vivo',
         jsonb_strip_nulls(jsonb_build_object('temperatura',p.temperature,'intencao',p.intent,
           'objecao',p.objection,'plano_sugerido',p.suggested_plan,'melhor_horario',p.best_time,
           'proxima_acao',p.next_action,'segmento',p.segment)))
     where c.id=v_conv;
  end if;
  update private.eva_lead_profile_queue set done_at=pg_catalog.now(), last_error=null where id=q.id;
  return coalesce(v_res,'{}'::jsonb)||jsonb_build_object('externalEffects',false);
end; $$;
revoke all on function public.eva_lead_profile_ai_apply(bigint,uuid,jsonb,text,text) from public,anon,authenticated;
grant execute on function public.eva_lead_profile_ai_apply(bigint,uuid,jsonb,text,text) to service_role;

commit;
