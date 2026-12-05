-- eva_crm_etapa_automatica_20261031 (frente 44-A): o kanban do /crm mostra o status REAL do cliente e,
-- com a flag ligada, a Eva avança sozinha as etapas de venda que só mudavam à mão.
--
-- O que já existia (20261026910000 e 20261029400000): o status único do cliente
-- (public.eva_client_status_resolve) leva o lead, sempre e sem flag, para as etapas de ação e de
-- pagamento (Degustação, Aguardando pagamento, Cliente ativo, Cortesia, Em atraso, Suspenso,
-- Cancelado, Perdido). As etapas livres (Novo lead, Em contato, Qualificado, Proposta enviada, Com
-- vendedor) ficavam paradas: um lead OPORTUNIDADE que respondeu no WhatsApp, se cadastrou no portal
-- ou escolheu um plano continuava onde o vendedor deixou.
--
-- O que entra:
--  1. private.eva_crm_sinais(empresa, lead): os sinais reais que já estão no banco, com a data do
--     último evento de cada um. Nada novo é gravado para isso.
--       PIX_PENDENTE              contrato em rascunho com parcela aberta e cobrança no gateway
--       PLANO_ESCOLHIDO           contrato em rascunho sem cobrança no gateway        -> Proposta enviada
--       CONSULTA_GRATIS_LIBERADA  degustação viva (private.eva_clinic_degustacoes)
--       CONSULTA_GRATIS_USADA     degustação com consulta feita                       -> Qualificado
--       PORTAL_CADASTRADO         eva_client_auth_links ACTIVE                         -> Qualificado
--       WHATSAPP_RESPONDEU        mensagem do cliente (messages.role = user)           -> Em contato
--       MENSAGEM_ENVIADA          só mensagem da Eva ou do vendedor (sem etapa)
--  2. public.eva_crm_status_real(lead_ids): RPC de leitura para o selo do card. Primeiro o status
--     único (Pago, Cortesia, Pagamento em atraso, Suspenso, Cancelado, Consulta grátis liberada);
--     sem status de cliente, o sinal mais adiantado. Sem flag: só lê. Só devolve lead de empresa a
--     que o usuário tem acesso no CRM (private.crm_has_empresa_access).
--  3. private.eva_crm_etapa_avancar(lead), atrás da flag eva.crm_etapa_automatica (nasce DESLIGADA,
--     por empresa): só para frente e só entre Novo lead -> Em contato -> Qualificado -> Proposta
--     enviada. Nunca rebaixa, nunca tira de Com vendedor, Perdido nem de etapa de ação ou pagamento,
--     nunca mexe em lead perdido/arquivado, com opt-out ou que não seja OPORTUNIDADE (esses seguem o
--     status, pela sincronia que já existe). A troca passa pela guarda do funil e não enfileira
--     handoff de agente. O histórico do lead (crm_lead_audit_events) fica com a troca em nome da Eva
--     (actor nulo, source 'eva', metadata.eva_sinal).
--     Disparo: mensagem do cliente (messages), cadastro no portal (eva_client_auth_links), contrato
--     (eva_finance_contracts) e eventos do eva_event_ledger (fim de degustação ou cortesia, plano
--     ligado, consulta encerrada, troca de status). Os gatilhos rodam depois dos do funil (nome
--     eva_funil_zz_*) e nunca derrubam quem disparou.
--     Para o que já estava no banco antes da flag, public.eva_crm_etapa_automatica_reconciliar
--     (o quadro chama ao abrir; com a flag desligada não faz nada).
--
-- Sem efeito externo: nada envia, cobra nem chama provedor. Só troca stage_id e marca o histórico.
--
-- SECURITY DEFINER (justificativa): os sinais estão em tabelas private (degustações) e em tabelas
-- que o vendedor não lê inteiras (contratos, parcelas, vínculo do portal, mensagens); a troca de
-- etapa grava crm_leads e a auditoria. search_path vazio em todas. EXECUTE: a leitura só para
-- authenticated; o reconciliador para authenticated e service_role, com membro ativo da empresa
-- conferido dentro; as funções private sem EXECUTE para nenhum papel da API. Tudo isolado por
-- empresa_id. Área sensível (tenant e status do cliente): pedir revisão humana.

begin;

-- ── 0. Flag ──────────────────────────────────────────────────────────────────────────────────
-- dono: Diretoria da MobiMedical liga por empresa (private.eva_feature_flag_overrides) depois de
-- conferir os selos no quadro. Desligada, nenhuma etapa muda por esta migration.
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.crm_etapa_automatica', false)
on conflict (flag_key) do nothing;

-- ── 1. Ordem das etapas que a Eva pode avançar ───────────────────────────────────────────────
create or replace function private.eva_crm_etapa_ordem(p_key text)
returns integer language sql immutable set search_path='' as $$
  select case p_key when 'NOVO_LEAD' then 0 when 'EM_CONTATO' then 1
    when 'QUALIFICADO' then 2 when 'PROPOSTA' then 3 end
$$;
revoke all on function private.eva_crm_etapa_ordem(text) from public,anon,authenticated,service_role;

create or replace function private.eva_crm_sinal_rotulo(p_chave text)
returns text language sql immutable set search_path='' as $$
  select case p_chave
    when 'PAGO' then 'Pago'
    when 'CORTESIA' then 'Cortesia'
    when 'EM_ATRASO' then 'Pagamento em atraso'
    when 'SUSPENSO' then 'Suspenso'
    when 'CANCELADO' then 'Cancelado'
    when 'PIX_PENDENTE' then 'PIX pendente'
    when 'PLANO_ESCOLHIDO' then 'Plano escolhido, sem PIX'
    when 'CONSULTA_GRATIS_LIBERADA' then 'Consulta grátis liberada'
    when 'CONSULTA_GRATIS_USADA' then 'Consulta grátis usada'
    when 'PORTAL_CADASTRADO' then 'Cadastrado no portal'
    when 'WHATSAPP_RESPONDEU' then 'Respondeu no WhatsApp'
    when 'MENSAGEM_ENVIADA' then 'Mensagem enviada'
  end
$$;
revoke all on function private.eva_crm_sinal_rotulo(text) from public,anon,authenticated,service_role;

-- ── 2. Sinais reais de um lead (só leitura) ──────────────────────────────────────────────────
create or replace function private.eva_crm_sinais(p_empresa uuid, p_lead uuid)
returns table(chave text, etapa text, prioridade integer, em timestamptz)
language sql stable security definer set search_path='' as $$
  with l as (
    select x.id, x.empresa_id, x.conversation_id from public.crm_leads x
     where x.id=p_lead and x.empresa_id=p_empresa
  ), rascunho as (
    select c.id, c.created_at,
      (select max(i.updated_at) from public.eva_finance_installments i
        where i.contract_id=c.id and i.empresa_id=c.empresa_id
          and i.status in ('pending','overdue','partial') and i.external_charge_id is not null) pix_em
      from l join public.eva_finance_contracts c on c.source_lead_id=l.id and c.empresa_id=l.empresa_id
     where c.status='draft' and c.cancelled_at is null
  ), degustacao as (
    select d.created_at, coalesce(d.closed_at,d.updated_at) fim,
      private.eva_clinic_degustacao_live(d) viva,
      private.eva_clinic_degustacao_used(d) usadas
      from l join private.eva_clinic_degustacoes d on d.empresa_id=l.empresa_id and d.client_id=l.id
  )
  select 'PIX_PENDENTE'::text, null::text, 60, max(r.pix_em) from rascunho r
   where r.pix_em is not null having count(*)>0
  union all
  select 'PLANO_ESCOLHIDO', 'PROPOSTA', 50, max(r.created_at) from rascunho r
   where r.pix_em is null having count(*)>0
  union all
  select 'CONSULTA_GRATIS_LIBERADA', null, 45, max(d.created_at) from degustacao d
   where d.viva having count(*)>0
  union all
  select 'CONSULTA_GRATIS_USADA', 'QUALIFICADO', 40, max(d.fim) from degustacao d
   where not d.viva and d.usadas>0 having count(*)>0
  union all
  select 'PORTAL_CADASTRADO', 'QUALIFICADO', 35, max(a.created_at)
    from l join public.eva_client_auth_links a on a.empresa_id=l.empresa_id and a.client_id=l.id
   where a.status='ACTIVE' having count(*)>0
  union all
  select 'WHATSAPP_RESPONDEU', 'EM_CONTATO', 20, max(m.created_at)
    from l join public.messages m on m.conversation_id=l.conversation_id
   where m.role='user' having count(*)>0
  union all
  select 'MENSAGEM_ENVIADA', null, 10, max(m.created_at)
    from l join public.messages m on m.conversation_id=l.conversation_id
   where m.role<>'user' having count(*)>0
$$;
revoke all on function private.eva_crm_sinais(uuid,uuid) from public,anon,authenticated,service_role;

-- ── 3. Avanço automático de um lead (só para frente, atrás da flag) ──────────────────────────
-- Devolve a etapa nova, ou null quando nada mudou.
create or replace function private.eva_crm_etapa_avancar(p_lead uuid)
returns text language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads; v_atual text; v_status text; v_chave text; v_alvo text; v_em timestamptz;
  v_stage uuid; v_prev_handoff text; v_audit uuid;
begin
  if p_lead is null then return null; end if;
  select * into l from public.crm_leads where id=p_lead;
  if l.id is null or l.empresa_id is null then return null; end if;
  if not private.eva_patient_plan_flag(l.empresa_id,'eva.crm_etapa_automatica') then return null; end if;
  select s.funnel_key into v_atual from public.pipeline_stages s
   where s.id=l.stage_id and s.pipeline_id=l.pipeline_id and s.funnel_mode='LIVRE';
  -- Só Novo lead, Em contato, Qualificado e Proposta enviada. Com vendedor, Perdido e as etapas
  -- de ação ou pagamento ficam com o vendedor ou com a sincronia do status.
  if private.eva_crm_etapa_ordem(v_atual) is null then return null; end if;
  if l.lifecycle_status in ('lost','archived') or l.loss_reason_code is not null then return null; end if;
  if private.eva_funil_lead_optout(l.empresa_id,l.id) then return null; end if;
  begin
    v_status:=private.eva_funil_lead_status(l.empresa_id,l.id);
  exception when others then v_status:=null;
  end;
  -- Cliente (pagante, cortesia, degustação, atraso, cancelado) segue o status, não o sinal.
  if v_status is distinct from 'OPORTUNIDADE' then return null; end if;
  select x.chave, x.etapa, x.em into v_chave, v_alvo, v_em
    from private.eva_crm_sinais(l.empresa_id,l.id) x
   where private.eva_crm_etapa_ordem(x.etapa) is not null
   order by private.eva_crm_etapa_ordem(x.etapa) desc, x.prioridade desc
   limit 1;
  if v_alvo is null or private.eva_crm_etapa_ordem(v_alvo)<=private.eva_crm_etapa_ordem(v_atual) then
    return null;
  end if;
  select s.id into v_stage from public.pipeline_stages s
   where s.pipeline_id=l.pipeline_id and s.funnel_key=v_alvo and s.funnel_mode='LIVRE';
  if v_stage is null then return null; end if;
  -- Trava e confere que ninguém mexeu na etapa entre a leitura e a troca.
  perform 1 from public.crm_leads x where x.id=l.id and x.stage_id=l.stage_id for update;
  if not found then return null; end if;
  v_prev_handoff:=pg_catalog.current_setting('eva.crm_lead_materialization_no_handoff',true);
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff','true',true);
  begin
    update public.crm_leads set stage_id=v_stage,
      position=coalesce((select max(x.position)+1 from public.crm_leads x where x.stage_id=v_stage),0)
     where id=l.id;
  exception when others then
    perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff',coalesce(v_prev_handoff,''),true);
    raise;
  end;
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff',coalesce(v_prev_handoff,''),true);
  -- Histórico: o gatilho de auditoria já gravou a troca (com quem estava logado, se alguém).
  -- A troca é da Eva: actor nulo ("Eva" no quadro e no feed do dia) e o sinal que a causou.
  select e.id into v_audit from public.crm_lead_audit_events e
   where e.lead_id=l.id and e.empresa_id=l.empresa_id and e.created_at=pg_catalog.now()
     and e.action='lead_updated' and e.metadata->>'to_stage_id'=v_stage::text
   order by e.created_at desc limit 1;
  if v_audit is not null then
    update public.crm_lead_audit_events e set actor_user_id=null, source='eva',
      metadata=e.metadata||jsonb_build_object('ator','Eva','eva_sinal',v_chave,'eva_sinal_em',v_em,
        'eva_regra','eva.crm_etapa_automatica')
     where e.id=v_audit;
  else
    insert into public.crm_lead_audit_events(empresa_id,lead_id,actor_user_id,source,action,metadata)
    values(l.empresa_id,l.id,null,'eva','lead_updated',jsonb_build_object('from_stage_id',l.stage_id,
      'to_stage_id',v_stage,'ator','Eva','eva_sinal',v_chave,'eva_sinal_em',v_em,
      'eva_regra','eva.crm_etapa_automatica'));
  end if;
  return v_alvo;
end; $$;
revoke all on function private.eva_crm_etapa_avancar(uuid) from public,anon,authenticated,service_role;

-- Mesmo avanço, mas nunca derruba quem disparou (mensagem, portal, contrato, evento).
create or replace function private.eva_crm_etapa_avancar_seguro(p_lead uuid)
returns text language plpgsql volatile security definer set search_path='' as $$
begin
  if p_lead is null then return null; end if;
  begin
    return private.eva_crm_etapa_avancar(p_lead);
  exception when others then
    return null;
  end;
end; $$;
revoke all on function private.eva_crm_etapa_avancar_seguro(uuid) from public,anon,authenticated,service_role;

-- ── 4. Gatilhos (depois dos do funil: nome eva_funil_zz_*) ───────────────────────────────────
create or replace function private.eva_crm_etapa_auto_on_mensagem()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if new.conversation_id is not null then
    perform private.eva_crm_etapa_avancar_seguro(
      (select l.id from public.crm_leads l where l.conversation_id=new.conversation_id limit 1));
  end if;
  return null;
end; $$;
revoke all on function private.eva_crm_etapa_auto_on_mensagem() from public,anon,authenticated,service_role;

drop trigger if exists eva_funil_zz_etapa_auto_mensagem on public.messages;
create trigger eva_funil_zz_etapa_auto_mensagem
  after insert on public.messages
  for each row when (new.role='user')
  execute function private.eva_crm_etapa_auto_on_mensagem();

create or replace function private.eva_crm_etapa_auto_on_portal()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  perform private.eva_crm_etapa_avancar_seguro(new.client_id);
  return null;
end; $$;
revoke all on function private.eva_crm_etapa_auto_on_portal() from public,anon,authenticated,service_role;

drop trigger if exists eva_funil_zz_etapa_auto_portal on public.eva_client_auth_links;
create trigger eva_funil_zz_etapa_auto_portal
  after insert or update of status on public.eva_client_auth_links
  for each row when (new.status='ACTIVE')
  execute function private.eva_crm_etapa_auto_on_portal();

create or replace function private.eva_crm_etapa_auto_on_contrato()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  perform private.eva_crm_etapa_avancar_seguro(new.source_lead_id);
  return null;
end; $$;
revoke all on function private.eva_crm_etapa_auto_on_contrato() from public,anon,authenticated,service_role;

drop trigger if exists eva_funil_zz_etapa_auto_contrato on public.eva_finance_contracts;
create trigger eva_funil_zz_etapa_auto_contrato
  after insert or update of status, cancelled_at on public.eva_finance_contracts
  for each row when (new.source_lead_id is not null)
  execute function private.eva_crm_etapa_auto_on_contrato();

create or replace function private.eva_crm_etapa_auto_on_evento()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_lead uuid;
begin
  begin
    v_lead:=case when new.aggregate_type='client' then new.aggregate_id
      else coalesce(nullif(new.payload->>'client_id','')::uuid,nullif(new.payload->>'lead_id','')::uuid,
        nullif(new.payload->>'clientId','')::uuid) end;
  exception when others then v_lead:=null;
  end;
  perform private.eva_crm_etapa_avancar_seguro(v_lead);
  return null;
end; $$;
revoke all on function private.eva_crm_etapa_auto_on_evento() from public,anon,authenticated,service_role;

drop trigger if exists eva_funil_zz_etapa_auto_evento on public.eva_event_ledger;
create trigger eva_funil_zz_etapa_auto_evento
  after insert on public.eva_event_ledger
  for each row when (new.event_type in ('status.changed','trial.ended','courtesy.revoked',
    'patient.plan.client.linked','patient.plan.prepared','patient.clinic.consultation.terminal'))
  execute function private.eva_crm_etapa_auto_on_evento();

-- ── 5. RPC: reconciliador (o que já estava no banco antes da flag) ───────────────────────────
create or replace function public.eva_crm_etapa_automatica_reconciliar(p_empresa uuid, p_limit integer default 500)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_lead uuid; v_nova text; v_verificados integer:=0; v_movidos integer:=0; v_por_etapa jsonb:='{}'::jsonb;
  v_limit integer:=least(greatest(coalesce(p_limit,500),1),1000);
begin
  if p_empresa is null then raise exception 'Empresa obrigatória.' using errcode='22023'; end if;
  if auth.role() is distinct from 'service_role'
    and not coalesce(private.eva_is_member(p_empresa,auth.uid()),false) then
    raise exception 'Você não tem acesso a esta empresa.' using errcode='42501';
  end if;
  if not private.eva_patient_plan_flag(p_empresa,'eva.crm_etapa_automatica') then
    return jsonb_build_object('ligada',false,'verificados',0,'movidos',0,'porEtapa','{}'::jsonb,'externalEffects',false);
  end if;
  for v_lead in select l.id from public.crm_leads l
      join public.pipeline_stages s on s.id=l.stage_id and s.pipeline_id=l.pipeline_id
     where l.empresa_id=p_empresa and s.funnel_mode='LIVRE'
       and s.funnel_key in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO')
     order by l.updated_at desc, l.id limit v_limit loop
    v_verificados:=v_verificados+1;
    v_nova:=private.eva_crm_etapa_avancar_seguro(v_lead);
    if v_nova is not null then
      v_movidos:=v_movidos+1;
      v_por_etapa:=v_por_etapa||jsonb_build_object(v_nova,coalesce((v_por_etapa->>v_nova)::integer,0)+1);
    end if;
  end loop;
  return jsonb_build_object('ligada',true,'verificados',v_verificados,'movidos',v_movidos,
    'porEtapa',v_por_etapa,'externalEffects',false);
end; $$;
revoke all on function public.eva_crm_etapa_automatica_reconciliar(uuid,integer) from public,anon;
grant execute on function public.eva_crm_etapa_automatica_reconciliar(uuid,integer) to authenticated, service_role;

-- ── 6. RPC: status real para o selo do card (só leitura, sem flag) ───────────────────────────
create or replace function public.eva_crm_status_real(p_lead_ids uuid[])
returns table(lead_id uuid, chave text, rotulo text, em timestamptz, etapa_sinal text)
language plpgsql stable security definer set search_path='' as $$
#variable_conflict use_column
declare r record; v_acesso jsonb:='{}'::jsonb; v_st jsonb; v_status text; v_since timestamptz;
  v_chave text; v_em timestamptz; v_etapa text;
begin
  if p_lead_ids is null or pg_catalog.cardinality(p_lead_ids)=0 then return; end if;
  for r in select x.id, x.empresa_id, x.assigned_seller_id from public.crm_leads x
      where x.id=any(p_lead_ids[1:1000]) and x.empresa_id is not null loop
    if not (v_acesso ? r.empresa_id::text) then
      v_acesso:=v_acesso||jsonb_build_object(r.empresa_id::text,coalesce(private.crm_has_empresa_access(r.empresa_id),false));
    end if;
    if not (v_acesso->>r.empresa_id::text)::boolean then continue; end if;
    -- Mesma regra de franquia da leitura de crm_leads: vendedor de uma franquia não vê lead de outra.
    if not public.crm_search_lead_visible(r.empresa_id, r.id, r.assigned_seller_id) then continue; end if;

    -- 1º o status único do cliente; se o usuário não puder lê-lo, o que o contrato mostra.
    v_status:=null; v_since:=null;
    begin
      v_st:=public.eva_client_status_resolve(r.empresa_id,r.id);
      v_status:=v_st->>'status';
      v_since:=nullif(v_st->>'statusSince','')::timestamptz;
    exception when others then
      v_st:=null;
      select 'PAGANTE', coalesce(c.activated_at,c.created_at) into v_status, v_since
        from public.eva_finance_contracts c
       where c.empresa_id=r.empresa_id and c.source_lead_id=r.id and c.status='active'
       order by c.created_at desc limit 1;
      if v_status is null then
        select 'CANCELADO', coalesce(c.cancelled_at,c.updated_at) into v_status, v_since
          from public.eva_finance_contracts c
         where c.empresa_id=r.empresa_id and c.source_lead_id=r.id and c.status='cancelled'
         order by c.updated_at desc limit 1;
      end if;
    end;

    v_chave:=case v_status when 'PAGANTE' then 'PAGO' when 'DEPENDENTE' then 'PAGO'
      when 'CORTESIA' then 'CORTESIA' when 'INADIMPLENTE' then 'EM_ATRASO' when 'SUSPENSO' then 'SUSPENSO'
      when 'CANCELADO' then 'CANCELADO' when 'DEGUSTACAO' then 'CONSULTA_GRATIS_LIBERADA' end;
    v_em:=v_since; v_etapa:=null;

    -- A etapa mais adiantada que os sinais indicam (a mesma regra do avanço automático).
    select x.etapa into v_etapa from private.eva_crm_sinais(r.empresa_id,r.id) x
     where private.eva_crm_etapa_ordem(x.etapa) is not null
     order by private.eva_crm_etapa_ordem(x.etapa) desc, x.prioridade desc limit 1;

    if v_chave is null then
      select x.chave, x.em into v_chave, v_em from private.eva_crm_sinais(r.empresa_id,r.id) x
       order by x.prioridade desc limit 1;
    elsif v_em is null then
      select max(x.em) into v_em from private.eva_crm_sinais(r.empresa_id,r.id) x;
    end if;
    if v_chave is null then continue; end if;

    lead_id:=r.id; chave:=v_chave; rotulo:=private.eva_crm_sinal_rotulo(v_chave); em:=v_em; etapa_sinal:=v_etapa;
    return next;
  end loop;
end; $$;
revoke all on function public.eva_crm_status_real(uuid[]) from public,anon,service_role;
grant execute on function public.eva_crm_status_real(uuid[]) to authenticated;

commit;
