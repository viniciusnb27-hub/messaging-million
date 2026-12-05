-- Fluxos: gatilhos novos do Flow do CRM (F5b, Trem 47), 29/10.
--
-- O catálogo de gatilhos ganha 7 eventos e a matrícula (private.eva_flow_enroll_company) passa a lê-los:
--   lead.perfil.changed            ledger (perfil vivo da F4). Filtros opcionais no gatilho: params.campo, params.depois.
--   crm.stage.deadline_exceeded    ledger (prazo da etapa, F4). Filtro opcional: params.funnel_key.
--   billing.nonpayment.cancelled   ledger (cancelamento por falta de pagamento, F1). Filtro opcional: params.kind
--   billing.nonpayment.suspended   ledger (suspensão por falta de pagamento, F1).     (NEW_PURCHASE_CANCEL = não contratou, CANCEL = mensalidade).
--   troca_numero                   ledger identity.phone.changed (troca de número concluída, F3).
--   fora_horario                   mensagem do cliente fora das 8h às 20h (mesma janela do motor).
--   pix_vencido                    PIX gerado e não pago depois do vencimento.
-- Só o que o motor lê muda. Nada dispara sozinho: o motor só roda fluxo PUBLICADO e com a flag eva.fluxos_execucao (desligada).
-- Remendo por fragmento exato (falha fechado se o corpo publicado for diferente), mesmo método de 20261031150100.
begin;

create function private.eva_f5b_flow_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path = '' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid = p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old) = 0 or (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'f5b_flow_definition_mismatch: %', p_target;
  end if;
  execute replace(d, p_old, p_new);
  select * into strict a from pg_catalog.pg_proc where oid = p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'f5b_flow_security_changed: %', p_target;
  end if;
end;
$$;
revoke all on function private.eva_f5b_flow_patch(regprocedure, text, text) from public, anon, authenticated, service_role;

-- Filtros do gatilho (params do nó) conferidos contra o evento do ledger. SECURITY INVOKER: só é chamada pela matrícula.
create function private.eva_flow_trigger_filtro(p_flow uuid, p_event text, p_payload jsonb)
returns boolean language sql stable set search_path = '' as $$
  select exists (
    select 1
      from public.eva_flows fl
      join public.eva_flow_versions v on v.id = fl.current_version_id
     cross join lateral jsonb_array_elements(v.graph->'nodes') n
     where fl.id = p_flow and n.value->>'type' = 'gatilho' and n.value->'config'->>'event' = p_event
       and (coalesce(n.value->'config'->'params'->>'funnel_key', '') = ''
            or n.value->'config'->'params'->>'funnel_key' = p_payload->>'funnelKey')
       and (coalesce(n.value->'config'->'params'->>'kind', '') = ''
            or n.value->'config'->'params'->>'kind' = p_payload->>'kind')
       and (coalesce(n.value->'config'->'params'->>'campo', '') = ''
            or (jsonb_typeof(p_payload->'campos') = 'array' and (p_payload->'campos') ? (n.value->'config'->'params'->>'campo')))
       and (coalesce(n.value->'config'->'params'->>'depois', '') = ''
            or p_payload->'depois'->>(n.value->'config'->'params'->>'campo') = n.value->'config'->'params'->>'depois'))
$$;
revoke all on function private.eva_flow_trigger_filtro(uuid, text, jsonb) from public, anon, authenticated, service_role;

-- Catálogo.
select private.eva_f5b_flow_patch('private.eva_flow_trigger_catalog()',
 $old$    ('consulta_concluida','Consulta concluída','EVENTO',true,'eva_event_ledger'),$old$,
 $new$    ('consulta_concluida','Consulta concluída','EVENTO',true,'eva_event_ledger'),
    ('lead.perfil.changed','Perfil do lead mudou','EVENTO',true,'eva_event_ledger lead.perfil.changed'),
    ('crm.stage.deadline_exceeded','Passou do prazo da etapa','EVENTO',true,'eva_event_ledger crm.stage.deadline_exceeded'),
    ('billing.nonpayment.cancelled','Cancelado por falta de pagamento','EVENTO',true,'eva_event_ledger billing.nonpayment.cancelled'),
    ('billing.nonpayment.suspended','Suspenso por falta de pagamento','EVENTO',true,'eva_event_ledger billing.nonpayment.suspended'),
    ('troca_numero','Troca de número concluída','EVENTO',true,'eva_event_ledger identity.phone.changed'),
    ('fora_horario','Mensagem fora do horário','EVENTO',true,'conversations/messages fora das 8h às 20h'),
    ('pix_vencido','PIX vencido','TEMPO',true,'eva_finance_payments'),$new$);

-- Lead da troca de número: o evento aponta para a conta; o lead é o cliente ligado a ela.
select private.eva_f5b_flow_patch('private.eva_flow_lead_of_event(text,uuid,jsonb)',
 $old$if p_aggregate_type='client' then return p_aggregate; end if;$old$,
 $new$if p_aggregate_type='client' then return p_aggregate; end if;
  if p_aggregate_type='identity.phone' then
    return (select l.client_id from public.eva_client_auth_links l
             where l.user_id=p_aggregate and l.status='ACTIVE' order by l.created_at desc limit 1);
  end if;$new$);

-- Matrícula: leitura do ledger (eventos e mapeamento).
select private.eva_f5b_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$'cadastro_portal_concluido','consulta_gratis_liberada','consulta_solicitada'] then$old$,
 $new$'cadastro_portal_concluido','consulta_gratis_liberada','consulta_solicitada',
      'lead.perfil.changed','crm.stage.deadline_exceeded','billing.nonpayment.cancelled','billing.nonpayment.suspended','troca_numero'] then$new$);
select private.eva_f5b_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$'registration.completed','trial.started','clinic.emergency_session.claimed'$old$,
 $new$'registration.completed','trial.started','clinic.emergency_session.claimed',
                'lead.perfil.changed','crm.stage.deadline_exceeded','billing.nonpayment.cancelled','billing.nonpayment.suspended','identity.phone.changed'$new$);
select private.eva_f5b_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$ev:=case when x.event_type='registration.completed' then 'cadastro_portal_concluido'$old$,
 $new$ev:=case when x.event_type in ('lead.perfil.changed','crm.stage.deadline_exceeded','billing.nonpayment.cancelled','billing.nonpayment.suspended') then x.event_type
               when x.event_type='identity.phone.changed' then 'troca_numero'
               when x.event_type='registration.completed' then 'cadastro_portal_concluido'$new$);
-- Os filtros do gatilho (etapa, campo do perfil, tipo do cancelamento) valem antes de matricular.
select private.eva_f5b_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$if (ev<>'consulta_solicitada' or not exists(select 1 from public.eva_flow_runs r$old$,
 $new$if private.eva_flow_trigger_filtro(f.id, ev, x.payload)
             and (ev<>'consulta_solicitada' or not exists(select 1 from public.eva_flow_runs r$new$);

-- Cliente escreveu fora do horário (mesma janela de 8h às 20h do motor).
select private.eva_f5b_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$-- Eventos do ledger: pagou, cancelou, consulta concluída.$old$,
 $new$-- Cliente escreveu fora do horário comercial (8h às 20h, São Paulo).
  if 'fora_horario'=any(v_events) then
    v_from:=private.eva_flow_cursor_take(p_empresa,'replies_fora_horario',v_until);
    for x in select l.id lead_id, m.id msg_id
        from public.conversations c
        join public.crm_leads l on l.conversation_id=c.id and l.empresa_id=c.empresa_id
        cross join lateral (select m.id, m.role, m.created_at from public.messages m where m.conversation_id=c.id order by m.created_at desc limit 1) m
       where c.empresa_id=p_empresa and c.last_message_at > v_from and c.last_message_at <= v_until and m.role::text='user'
         and private.eva_flow_window_next(m.created_at) is not null
       limit 500 loop
      for f in select fl.id from public.eva_flows fl where fl.empresa_id=p_empresa and fl.status='PUBLICADO' and fl.kind='CUSTOM' loop
        if private.eva_flow_enroll(f.id, x.lead_id, 'fora_horario', 'fh:'||x.msg_id) is not null then v_n:=v_n+1; end if;
      end loop;
    end loop;
  end if;

  -- Eventos do ledger: pagou, cancelou, consulta concluída.$new$);

-- PIX vencido: gatilho por tempo.
select private.eva_f5b_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$in ('sem_resposta_horas','link_gerado_nao_pago','vencimento_proximo','em_atraso_dias') loop$old$,
 $new$in ('sem_resposta_horas','link_gerado_nao_pago','vencimento_proximo','em_atraso_dias','pix_vencido') loop$new$);
select private.eva_f5b_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$elsif f.ev='em_atraso_dias' then$old$,
 $new$elsif f.ev='pix_vencido' then
      for x in select k.source_lead_id lead_id, pay.id pay_id from public.eva_finance_payments pay
          join public.eva_finance_installments i on i.id=pay.installment_id
          join public.eva_finance_contracts k on k.id=i.contract_id
         where pay.empresa_id=p_empresa and pay.status='pending' and pay.payment_url is not null and k.source_lead_id is not null
           and pay.created_at > v_pub and i.status in ('pending','overdue','partial')
           and i.due_date < (now() at time zone 'America/Sao_Paulo')::date
           -- Só o 1º pagamento: contrato sem nenhuma parcela paga (mensalidade é da régua única de cobrança).
           and not exists(select 1 from public.eva_finance_installments i2
                            join public.eva_finance_payments p2 on p2.installment_id=i2.id
                           where i2.contract_id=k.id and p2.status='confirmed')
           and coalesce(public.eva_client_status_resolve(p_empresa, k.source_lead_id)->>'status','')
               not in ('CANCELADO','CORTESIA','DEGUSTACAO','DEPENDENTE')
         limit 500 loop
        if private.eva_flow_enroll(f.id, x.lead_id, f.ev, 'pixvenc:'||x.pay_id) is not null then v_n:=v_n+1; end if;
      end loop;
    elsif f.ev='em_atraso_dias' then$new$);

-- Uma matrícula por contrato e tipo de evento da cobrança: reentrega do mesmo cancelamento não manda aviso de novo.
select private.eva_f5b_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$case when ev='cancelado' then 'cancelado:'||x.lead_id else 'ev:'||x.id end$old$,
 $new$case when ev='cancelado' then 'cancelado:'||x.lead_id
                 when ev like 'billing.nonpayment.%' then 'np:'||ev||':'||coalesce(x.payload->>'contract_id', x.id::text)
                 else 'ev:'||x.id end$new$);

-- Motivo legível quando o número ainda não é WhatsApp validado (a mensagem é pulada).
select private.eva_f5b_flow_patch('private.eva_flow_reason_label(text)',
 $old$when 'saida_automatica' then 'Objetivo alcançado: o cliente saiu do fluxo na hora.'$old$,
 $new$when 'saida_automatica' then 'Objetivo alcançado: o cliente saiu do fluxo na hora.'
    when 'destination_whatsapp_not_validated' then 'WhatsApp ainda não validado: o contato nunca escreveu para a Eva.'
    when 'sem_vendedor_disponivel' then 'Nenhum vendedor disponível: a conversa segue com a Eva.'$new$);

drop function private.eva_f5b_flow_patch(regprocedure, text, text);

commit;
