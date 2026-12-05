-- Telas F7 (26/10): a Diretoria mescla leads duplicados, arquiva um lead e encerra um vínculo.
--
-- Antes: só existia o arquivamento em lote único da MobiMedical (já executado e travado) e a
-- remoção de dependente pelo próprio paciente. Os 3 duplicados (lead da importação LSX + lead
-- antigo do WhatsApp com o mesmo telefone), os demos e os 3 vínculos de demonstração ficaram sem
-- ação (limpeza-crm-duplicados, ações A e B).
--
-- RPCs (só Diretoria: perfil ativo, membro ativo da empresa com org.manage e C-Level,
-- re-checado no banco por private.eva_diretoria_actor_assert):
-- * public.eva_diretoria_merge_leads(empresa, fica, sai, motivo): o lead que fica recebe
--   identidades (telefone/e-mail), conversa, preferências de contato (opt-out sempre vence),
--   bloqueios ativos, tarefas abertas, etiquetas, dono comercial, atribuição de anúncio, origens
--   e toques de captação; o que sai é arquivado com o vínculo em crm_lead_duplicate_links
--   (CONFIRMED) e o aviso lsx_phone_used_by_other_client do par é resolvido. Recusa se o que sai
--   tem plano, cortesia, degustação, vínculo, cadastro na clínica ou contrato (mescle ao
--   contrário). Exige o mesmo telefone, um aviso de telefone repetido entre os dois ou um
--   vínculo de duplicado já proposto.
-- * public.eva_diretoria_archive_lead(empresa, lead, motivo): arquiva um lead que não é cliente
--   (status OPORTUNIDADE, CANCELADO ou sem status), sem vínculo ativo, contrato vivo ou bloqueio
--   legal; tira o dono comercial ativo e fecha tarefas abertas.
-- * public.eva_diretoria_end_link(empresa, vínculo, motivo): encerra um vínculo
--   (eva_client_relationships: status ENDED e valid_until agora, sem DELETE). Recusa vínculo de
--   plano pago (esse sai pelo plano do cliente).
-- Tudo idempotente (repetir devolve replayed=true), com comando em eva_commands (motivo no
-- payload), evento no eva_event_ledger sem dado pessoal, e restaurável: o arquivamento grava o
-- estado anterior em private.eva_crm_lead_archive_items, como o arquivamento em lote.
-- A trava do arquivamento da MobiMedical (private.eva_crm_mobimedical_lead_archive_state_guard)
-- passa a aceitar os dois comandos novos, além do lote (troca exata de texto).
--
-- SECURITY DEFINER (justificativa): leem e gravam tabelas de private (dono comercial, atribuição, itens de
-- arquivamento) e da trava; o ator é checado no corpo. search_path vazio; EXECUTE só para
-- authenticated. Sem provedor, sem flag, sem DELETE.

begin;

create function private.eva_f7_patch(p_fn regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path='' as $$
declare v_def text:=pg_catalog.pg_get_functiondef(p_fn); v_count integer;
begin
  v_count:=(pg_catalog.length(v_def)-pg_catalog.length(pg_catalog.replace(v_def,p_old,'')))/greatest(pg_catalog.length(p_old),1);
  if v_count<>1 then raise exception 'eva_f7_patch_anchor_% (found % in %)',pg_catalog.left(p_old,40),v_count,p_fn; end if;
  execute pg_catalog.replace(v_def,p_old,p_new);
end; $$;
revoke all on function private.eva_f7_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

insert into public.eva_reason_codes(code,domain,title,risk_class,active) values
 ('CRM_LEAD_MERGE','CRM','Mesclagem de leads duplicados pela Diretoria','HIGH',true),
 ('CRM_LEAD_ARCHIVE_ONE','CRM','Arquivamento de um lead pela Diretoria','HIGH',true),
 ('CLIENT_RELATIONSHIP_END','CRM','Vínculo encerrado pela Diretoria','HIGH',true)
on conflict(code) do nothing;
insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,
  requires_human_approval,external_effect,active) values
 ('crm.lead.diretoria.merge','CRM','CRM_LEAD','CUSTOM','org.manage','HIGH',true,false,true),
 ('crm.lead.diretoria.archive_one','CRM','CRM_LEAD','CUSTOM','org.manage','HIGH',true,false,true),
 ('client.relationship.diretoria.end','CRM','CLIENT_RELATIONSHIP','CUSTOM','org.manage','HIGH',true,false,true)
on conflict(command_type) do nothing;

-- Diretoria de qualquer empresa (sem exigir a MobiMedical).
create function private.eva_diretoria_actor_assert(p_empresa uuid)
returns uuid language plpgsql stable security definer set search_path='' as $$
declare v_actor uuid:=auth.uid();
begin
  if p_empresa is null or v_actor is null
    or not exists(select 1 from public.profiles where id=v_actor and active)
    or not exists(select 1 from auth.users where id=v_actor and deleted_at is null
      and (banned_until is null or banned_until<=now()) and not coalesce(is_anonymous,false))
    or not exists(select 1 from public.crm_empresas where id=p_empresa and active)
    or not coalesce(private.eva_is_member(p_empresa,v_actor),false)
    or not coalesce(private.eva_has_capability(p_empresa,'org.manage',v_actor),false)
    or not coalesce(private.eva_command_actor_is_clevel(v_actor),false) then
    raise exception 'Só a Diretoria pode fazer esta ação.' using errcode='42501', hint='diretoria_sem_acesso';
  end if;
  return v_actor;
end; $$;
revoke all on function private.eva_diretoria_actor_assert(uuid) from public,anon,authenticated,service_role;

-- A trava do arquivamento aceita os comandos da Diretoria (mesmo item de arquivamento).
select private.eva_f7_patch('private.eva_crm_mobimedical_lead_archive_state_guard()'::regprocedure,
$o$      where command_row.command_type = 'crm.lead.mobimedical.archive_unlinked'$o$,
$n$      where command_row.command_type in ('crm.lead.mobimedical.archive_unlinked',
          'crm.lead.diretoria.archive_one','crm.lead.diretoria.merge')$n$);

-- Arquiva um lead já travado pelo chamador: comando, item restaurável e lifecycle archived.
create function private.eva_diretoria_lead_archive_apply(p_empresa uuid, p_lead uuid, p_actor uuid,
  p_command_type text, p_reason_code text, p_payload jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare l public.crm_leads; v_cmd uuid;
begin
  select * into l from public.crm_leads where id=p_lead and empresa_id=p_empresa;
  insert into public.eva_commands(empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
    required_capability,risk_class,external_effect,dry_run,reason_code,actor_user_id,approved_by,approved_at)
  values(p_empresa,p_command_type,'crm_lead',p_lead,p_lead::text||':'||(extract(epoch from clock_timestamp())*1000000)::bigint::text,
    p_payload||jsonb_build_object('previousConversationId',l.conversation_id,'externalEffects',false),'EXECUTING',
    'org.manage','HIGH',false,false,p_reason_code,p_actor,p_actor,now())
  returning id into v_cmd;
  insert into private.eva_crm_lead_archive_items(batch_id,lead_id,previous_lifecycle_status,previous_updated_at,archived_updated_at)
  values(v_cmd,p_lead,l.lifecycle_status,l.updated_at,now());
  -- Lead arquivado da MobiMedical não fica com conversa (trava do arquivamento).
  update public.crm_leads set lifecycle_status='archived',conversation_id=null,updated_at=now()
    where id=p_lead and empresa_id=p_empresa;
  update public.eva_commands set status='EXECUTED',result=jsonb_build_object('leadId',p_lead,'archived',true),updated_at=now()
    where id=v_cmd;
  return v_cmd;
end; $$;
revoke all on function private.eva_diretoria_lead_archive_apply(uuid,uuid,uuid,text,text,jsonb) from public,anon,authenticated,service_role;

-- ── Arquivar um lead ─────────────────────────────────────────────────────────────────────
create function public.eva_diretoria_archive_lead(p_empresa uuid, p_lead uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_actor uuid:=private.eva_diretoria_actor_assert(p_empresa); l public.crm_leads; v_status text; v_cmd uuid;
  v_tasks integer:=0; v_owner integer:=0;
begin
  if length(btrim(coalesce(p_reason,''))) not between 3 and 500 then
    raise exception 'Escreva o motivo do arquivamento.' using errcode='22023', hint='diretoria_arquivar_motivo';
  end if;
  select * into l from public.crm_leads where id=p_lead and empresa_id=p_empresa for update;
  if l.id is null then
    raise exception 'Contato não encontrado nesta empresa.' using errcode='42501', hint='diretoria_arquivar_sem_acesso';
  end if;
  if l.lifecycle_status='archived' then
    return jsonb_build_object('leadId',l.id,'archived',true,'replayed',true,'externalEffects',false);
  end if;
  v_status:=public.eva_client_status_resolve(p_empresa,l.id)->>'status';
  if v_status is not null and v_status not in ('OPORTUNIDADE','CANCELADO') then
    raise exception 'Este contato é cliente (%). Cancele o plano antes de arquivar.', v_status
      using errcode='22023', hint='diretoria_arquivar_cliente_ativo';
  end if;
  if exists(select 1 from public.eva_client_relationships r where r.empresa_id=p_empresa and r.status='ACTIVE'
      and (r.responsible_client_id=l.id or r.beneficiary_client_id=l.id)) then
    raise exception 'Este contato tem vínculo ativo. Encerre o vínculo antes de arquivar.'
      using errcode='22023', hint='diretoria_arquivar_vinculo_ativo';
  end if;
  if exists(select 1 from public.eva_finance_contracts c where c.empresa_id=p_empresa and c.source_lead_id=l.id
      and c.cancelled_at is null and c.status in ('draft','active','suspended')) then
    raise exception 'Este contato tem contrato aberto. Cancele o plano antes de arquivar.'
      using errcode='22023', hint='diretoria_arquivar_contrato_aberto';
  end if;
  if exists(select 1 from public.eva_legal_holds h where h.empresa_id=p_empresa and h.scope_key=l.id::text and h.status='ACTIVE') then
    raise exception 'Este contato está sob guarda legal e não pode ser arquivado.'
      using errcode='22023', hint='diretoria_arquivar_guarda_legal';
  end if;
  update private.eva_lead_commercial_assignments set active=false,updated_at=now()
    where lead_id=l.id and empresa_id=p_empresa and active;
  get diagnostics v_owner=row_count;
  update public.lead_tasks set done=true,done_by=v_actor,done_at=now(),updated_at=now() where lead_id=l.id and not done;
  get diagnostics v_tasks=row_count;
  v_cmd:=private.eva_diretoria_lead_archive_apply(p_empresa,l.id,v_actor,'crm.lead.diretoria.archive_one','CRM_LEAD_ARCHIVE_ONE',
    jsonb_build_object('leadId',l.id,'reason',btrim(p_reason),'statusBefore',v_status,'closedTasks',v_tasks,'ownerRemoved',v_owner>0));
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(p_empresa,'client',l.id,'lead.archived','CRM_LEAD_ARCHIVE_ONE',jsonb_build_object('empresa_id',p_empresa,'lead_id',l.id,
    'actor',v_actor,'source','diretoria','command_id',v_cmd,'status_before',v_status),v_cmd,v_actor);
  return jsonb_build_object('leadId',l.id,'archived',true,'commandId',v_cmd,'closedTasks',v_tasks,'ownerRemoved',v_owner>0,
    'replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_diretoria_archive_lead(uuid,uuid,text) from public,anon,service_role;
grant execute on function public.eva_diretoria_archive_lead(uuid,uuid,text) to authenticated;

-- ── Encerrar um vínculo ─────────────────────────────────────────────────────────────────
create function public.eva_diretoria_end_link(p_empresa uuid, p_link uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_actor uuid:=private.eva_diretoria_actor_assert(p_empresa); r public.eva_client_relationships; v_cmd uuid;
  v_before text; v_after text;
begin
  if length(btrim(coalesce(p_reason,''))) not between 3 and 500 then
    raise exception 'Escreva o motivo para encerrar o vínculo.' using errcode='22023', hint='diretoria_vinculo_motivo';
  end if;
  select * into r from public.eva_client_relationships where id=p_link and empresa_id=p_empresa for update;
  if r.id is null then
    raise exception 'Vínculo não encontrado nesta empresa.' using errcode='42501', hint='diretoria_vinculo_sem_acesso';
  end if;
  if r.status='ENDED' then
    return jsonb_build_object('linkId',r.id,'status','ENDED','validUntil',r.valid_until,'replayed',true,'externalEffects',false);
  end if;
  if r.metadata ? 'patientPlanContractId' or exists(select 1 from private.eva_patient_plan_slots s
      join public.eva_finance_contracts c on c.id=s.contract_id and c.cancelled_at is null and c.status in ('draft','active','suspended')
      where s.empresa_id=p_empresa and s.holder_client_id=r.responsible_client_id and s.beneficiary_client_id=r.beneficiary_client_id) then
    raise exception 'Este vínculo faz parte de um plano pago. Remova o dependente pelo plano do cliente.'
      using errcode='22023', hint='diretoria_vinculo_de_plano';
  end if;
  v_before:=public.eva_client_status_resolve(p_empresa,r.beneficiary_client_id)->>'status';
  insert into public.eva_commands(empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
    required_capability,risk_class,external_effect,dry_run,reason_code,actor_user_id,approved_by,approved_at,result)
  values(p_empresa,r.product_id,'client.relationship.diretoria.end','client_relationship',r.id,r.id::text,
    jsonb_build_object('linkId',r.id,'reason',btrim(p_reason),'previousStatus',r.status,'previousValidUntil',r.valid_until,
      'externalEffects',false),'EXECUTED','org.manage','HIGH',false,false,'CLIENT_RELATIONSHIP_END',v_actor,v_actor,now(),
    jsonb_build_object('linkId',r.id,'status','ENDED'))
  returning id into v_cmd;
  update public.eva_client_relationships set status='ENDED',valid_until=greatest(valid_from,now()),updated_by=v_actor,updated_at=now()
    where id=r.id returning * into r;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(p_empresa,r.product_id,'client',r.beneficiary_client_id,'relationship.ended','CLIENT_RELATIONSHIP_END',
    jsonb_build_object('empresa_id',p_empresa,'client_id',r.beneficiary_client_id,'holder_client_id',r.responsible_client_id,
      'link_id',r.id,'relationship_type',r.relationship_type,'actor',v_actor,'source','diretoria','command_id',v_cmd),v_cmd,v_actor);
  v_after:=private.eva_client_status_record_change(p_empresa,r.beneficiary_client_id,v_before,v_cmd,'diretoria');
  return jsonb_build_object('linkId',r.id,'status','ENDED','validUntil',r.valid_until,'commandId',v_cmd,
    'statusBefore',v_before,'statusAfter',v_after,'replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_diretoria_end_link(uuid,uuid,text) from public,anon,service_role;
grant execute on function public.eva_diretoria_end_link(uuid,uuid,text) to authenticated;

-- ── Mesclar duplicados ──────────────────────────────────────────────────────────────────
create function public.eva_diretoria_merge_leads(p_empresa uuid, p_keep uuid, p_merge uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_actor uuid:=private.eva_diretoria_actor_assert(p_empresa); k public.crm_leads; mg public.crm_leads;
  v_conv uuid; v_moved jsonb:='{}'::jsonb; v_n integer; v_cmd uuid; v_phone_k text; v_phone_m text; pref record;
begin
  if length(btrim(coalesce(p_reason,''))) not between 3 and 500 then
    raise exception 'Escreva o motivo da mesclagem.' using errcode='22023', hint='diretoria_mesclar_motivo';
  end if;
  if p_keep is null or p_merge is null or p_keep=p_merge then
    raise exception 'Escolha dois contatos diferentes.' using errcode='22023', hint='diretoria_mesclar_mesmo_lead';
  end if;
  -- Trava os dois na mesma ordem.
  perform 1 from public.crm_leads where id in (p_keep,p_merge) and empresa_id=p_empresa order by id for update;
  select * into k from public.crm_leads where id=p_keep and empresa_id=p_empresa;
  select * into mg from public.crm_leads where id=p_merge and empresa_id=p_empresa;
  if k.id is null or mg.id is null then
    raise exception 'Contato não encontrado nesta empresa.' using errcode='42501', hint='diretoria_mesclar_sem_acesso';
  end if;
  if mg.lifecycle_status='archived' and exists(select 1 from public.crm_lead_duplicate_links d where d.empresa_id=p_empresa
      and d.lead_id=mg.id and d.canonical_lead_id=k.id and d.status='CONFIRMED' and d.source='DIRETORIA_MERGE') then
    return jsonb_build_object('keepLeadId',k.id,'mergedLeadId',mg.id,'replayed',true,'externalEffects',false);
  end if;
  if k.lifecycle_status='archived' or mg.lifecycle_status='archived' then
    raise exception 'Um dos contatos já está arquivado.' using errcode='22023', hint='diretoria_mesclar_arquivado';
  end if;
  v_phone_k:=nullif(regexp_replace(regexp_replace(coalesce(k.contact_number,''),'\D','','g'),'^55(\d{10,11})$','\1'),'');
  v_phone_m:=nullif(regexp_replace(regexp_replace(coalesce(mg.contact_number,''),'\D','','g'),'^55(\d{10,11})$','\1'),'');
  if not (coalesce(v_phone_k=v_phone_m,false)
    or exists(select 1 from public.eva_data_quality_issues i where i.empresa_id=p_empresa
      and i.issue_code='lsx_phone_used_by_other_client' and i.status in ('OPEN','ACKNOWLEDGED')
      and ((i.entity_id=k.id and i.evidence->>'otherLeadId'=mg.id::text) or (i.entity_id=mg.id and i.evidence->>'otherLeadId'=k.id::text)))
    or exists(select 1 from public.crm_lead_duplicate_links d where d.empresa_id=p_empresa
      and ((d.lead_id=mg.id and d.canonical_lead_id=k.id) or (d.lead_id=k.id and d.canonical_lead_id=mg.id)) and d.status<>'REJECTED')) then
    raise exception 'Os dois contatos não têm o mesmo telefone nem aviso de duplicado.' using errcode='22023',
      hint='diretoria_mesclar_sem_evidencia';
  end if;
  -- Quem sai não pode carregar plano, cortesia, degustação, vínculo ou cadastro na clínica.
  if exists(select 1 from public.eva_finance_contracts c where c.source_lead_id=mg.id)
    or exists(select 1 from public.eva_finance_customers c where c.source_lead_id=mg.id)
    or exists(select 1 from private.eva_clinic_courtesies c where c.client_id=mg.id)
    or exists(select 1 from private.eva_clinic_degustacoes d where d.client_id=mg.id)
    or exists(select 1 from public.eva_clinic_provider_bindings b where b.client_id=mg.id)
    or exists(select 1 from public.eva_clinic_entitlements e where e.client_id=mg.id and e.status='ACTIVE')
    or exists(select 1 from public.eva_client_relationships r where r.status='ACTIVE'
      and (r.responsible_client_id=mg.id or r.beneficiary_client_id=mg.id))
    or exists(select 1 from public.eva_client_auth_links a where a.client_id=mg.id and a.status='ACTIVE')
    or exists(select 1 from private.eva_patient_principal_bindings p where p.client_id=mg.id)
    or exists(select 1 from private.eva_patient_plan_slots s where s.beneficiary_client_id=mg.id or s.holder_client_id=mg.id) then
    raise exception 'O contato que sai tem plano ou cadastro de cliente. Mescle ao contrário.' using errcode='22023',
      hint='diretoria_mesclar_lead_com_plano';
  end if;
  if exists(select 1 from public.eva_legal_holds h where h.empresa_id=p_empresa and h.scope_key=mg.id::text and h.status='ACTIVE') then
    raise exception 'O contato que sai está sob guarda legal.' using errcode='22023', hint='diretoria_mesclar_guarda_legal';
  end if;

  -- Conversa: vai para quem fica se ele não tem uma (a conversa é única por lead).
  v_conv:=mg.conversation_id;
  if v_conv is not null then
    update public.crm_leads set conversation_id=null,updated_at=now() where id=mg.id;
    if k.conversation_id is null then
      update public.crm_leads set conversation_id=v_conv,updated_at=now() where id=k.id;
      v_moved:=v_moved||jsonb_build_object('conversation',true);
    else
      v_moved:=v_moved||jsonb_build_object('conversation',false);
    end if;
  end if;
  update public.crm_lead_identities set lead_id=k.id,updated_at=now() where lead_id=mg.id and empresa_id=p_empresa;
  get diagnostics v_n=row_count; v_moved:=v_moved||jsonb_build_object('identities',v_n);
  update public.crm_leads set contact_number=coalesce(k.contact_number,mg.contact_number),
    primary_email=coalesce(k.primary_email,mg.primary_email),updated_at=now()
    where id=k.id and (k.contact_number is null or k.primary_email is null);
  -- Preferências: quem fica sem preferência herda; opt-out de quem sai sempre vence.
  for pref in select * from public.crm_contact_preferences where lead_id=mg.id and empresa_id=p_empresa loop
    if not exists(select 1 from public.crm_contact_preferences p where p.lead_id=k.id and p.empresa_id=p_empresa and p.channel=pref.channel) then
      update public.crm_contact_preferences set lead_id=k.id,updated_at=now() where id=pref.id;
    elsif pref.preference='opted_out' then
      update public.crm_contact_preferences set preference='opted_out',updated_at=now()
        where lead_id=k.id and empresa_id=p_empresa and channel=pref.channel and preference<>'opted_out';
    end if;
  end loop;
  insert into public.crm_contact_suppressions(empresa_id,lead_id,channel,reason,source,active,product_key)
  select s.empresa_id,k.id,s.channel,s.reason,'diretoria_merge',true,s.product_key
    from public.crm_contact_suppressions s where s.lead_id=mg.id and s.empresa_id=p_empresa and s.active
      and not exists(select 1 from public.crm_contact_suppressions x where x.empresa_id=p_empresa and x.lead_id=k.id
        and x.channel=s.channel and x.active and coalesce(x.product_key,'')=coalesce(s.product_key,''));
  get diagnostics v_n=row_count; v_moved:=v_moved||jsonb_build_object('suppressions',v_n);
  update public.lead_tasks t set lead_id=k.id,updated_at=now() where t.lead_id=mg.id and not t.done
    and (t.template_id is null or not exists(select 1 from public.lead_tasks x where x.lead_id=k.id and x.template_id=t.template_id));
  get diagnostics v_n=row_count; v_moved:=v_moved||jsonb_build_object('tasks',v_n);
  update public.lead_tasks set done=true,done_by=v_actor,done_at=now(),updated_at=now() where lead_id=mg.id and not done;
  insert into public.crm_lead_tag_links(empresa_id,lead_id,tag_id,created_by)
  select t.empresa_id,k.id,t.tag_id,v_actor from public.crm_lead_tag_links t where t.lead_id=mg.id on conflict do nothing;
  if not exists(select 1 from private.eva_lead_commercial_assignments a where a.lead_id=k.id) then
    update private.eva_lead_commercial_assignments set lead_id=k.id,updated_at=now() where lead_id=mg.id;
  else
    update private.eva_lead_commercial_assignments set active=false,updated_at=now() where lead_id=mg.id and active;
  end if;
  if not exists(select 1 from private.eva_ads_lead_attribution a where a.lead_id=k.id) then
    update private.eva_ads_lead_attribution set lead_id=k.id,updated_at=now() where lead_id=mg.id;
  end if;
  update public.crm_lead_origins set lead_id=k.id where lead_id=mg.id and empresa_id=p_empresa;
  update public.crm_lead_acquisition_touches set lead_id=k.id where lead_id=mg.id and empresa_id=p_empresa;
  insert into public.crm_lead_duplicate_links(empresa_id,lead_id,canonical_lead_id,matched_on,status,source,decided_by,decided_at)
  values(p_empresa,mg.id,k.id,'phone_br','CONFIRMED','DIRETORIA_MERGE',v_actor,now())
  on conflict(empresa_id,lead_id,canonical_lead_id,matched_on) do update set status='CONFIRMED',source='DIRETORIA_MERGE',
    decided_by=excluded.decided_by,decided_at=excluded.decided_at;
  update public.eva_data_quality_issues i set status='RESOLVED',resolved_at=now()
    where i.empresa_id=p_empresa and i.issue_code='lsx_phone_used_by_other_client' and i.status in ('OPEN','ACKNOWLEDGED')
      and ((i.entity_id=k.id and i.evidence->>'otherLeadId'=mg.id::text) or (i.entity_id=mg.id and i.evidence->>'otherLeadId'=k.id::text))
      and not exists(select 1 from public.eva_data_quality_issues r where r.empresa_id=i.empresa_id and r.entity_type=i.entity_type
        and r.entity_id=i.entity_id and r.issue_code=i.issue_code and r.status='RESOLVED');
  get diagnostics v_n=row_count; v_moved:=v_moved||jsonb_build_object('issuesResolved',v_n);
  v_cmd:=private.eva_diretoria_lead_archive_apply(p_empresa,mg.id,v_actor,'crm.lead.diretoria.merge','CRM_LEAD_MERGE',
    jsonb_build_object('keepLeadId',k.id,'mergedLeadId',mg.id,'reason',btrim(p_reason),'moved',v_moved,
      'movedConversationId',v_conv));
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(p_empresa,'client',k.id,'lead.merged','CRM_LEAD_MERGE',jsonb_build_object('empresa_id',p_empresa,'lead_id',k.id,
    'merged_lead_id',mg.id,'actor',v_actor,'source','diretoria','command_id',v_cmd,'moved',v_moved),v_cmd,v_actor);
  return jsonb_build_object('keepLeadId',k.id,'mergedLeadId',mg.id,'commandId',v_cmd,'moved',v_moved,
    'replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_diretoria_merge_leads(uuid,uuid,uuid,text) from public,anon,service_role;
grant execute on function public.eva_diretoria_merge_leads(uuid,uuid,uuid,text) to authenticated;

drop function private.eva_f7_patch(regprocedure,text,text);

commit;
