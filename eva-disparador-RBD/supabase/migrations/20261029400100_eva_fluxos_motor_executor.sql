-- Fluxos e Agentes, frente W1 (26/10): o executor (motor) dos fluxos.
--
-- Quem chama: a Edge eva-flow-engine, pelo agendador (job novo EVA_FLOW_ENGINE_ENABLED, que
-- nasce DESLIGADO). Tudo aqui é service_role.
--
-- Só anda fluxo PUBLICADO, do tipo CUSTOM (os SISTEMA espelham motores que já existem, como o
-- follow-up e a régua, e não são executados de novo aqui), de empresa com a flag
-- eva.fluxos_execucao LIGADA (nasce DESLIGADA). Pausar o fluxo para tudo na hora.
--
-- Como anda:
--   1. Entrada (eva_flow_engine_tick): observa, sem mexer no caminho de entrada, o que já é
--      gravado hoje: crm_leads (lead novo e porta de entrada pela atribuição, a fonte única do
--      ROAS), crm_lead_origins (lead que volta por outra porta), conversas (cliente respondeu),
--      eva_event_ledger (pagou, cancelou, consulta concluída) e, por tempo, sem resposta, link
--      gerado e não pago, vencimento próximo e atraso. Cada empresa tem cursor próprio que nasce
--      em "agora" (publicar não dispara para o histórico) e os gatilhos por tempo só olham o que
--      aconteceu depois da publicação. Idempotente pela chave (fluxo, origem).
--   2. Avanço: nós sem efeito externo (gatilho, espera, condição, etapa do CRM, fim) andam no
--      banco. Nós com efeito (mensagem, agente, humano, vendedor, financeiro) viram uma AÇÃO com
--      chave de idempotência, que a Edge executa SÓ pelos caminhos que já existem (outbox,
--      process-message, ElevenLabs, passagem para humano) e devolve em eva_flow_engine_finish.
--   3. Travas, sempre: janela 8h-20h (São Paulo), opt-out/SAIR em todos os chips, CANCELADO
--      não recebe, CORTESIA/DEGUSTACAO/DEPENDENTE/CANCELADO não são cobrados, limite por chip
--      (o mesmo teto do follow-up, 30 por dia, e a capacidade do grupo de chips), intervalo
--      mínimo de 10 min entre mensagens na mesma conversa, só conversa que já existe (nunca
--      contato frio), idempotência por passo e trava por lead (um único fluxo que manda
--      mensagem ativo por lead: índice eva_flow_runs_one_messaging_per_lead).
--   4. Financeiro: "gerar link" manda o link do portal (o cliente gera e paga lá; o vendedor só
--      pré-monta); "segunda via" reenvia o link da cobrança que JÁ está em aberto. Nenhuma
--      cobrança nova é criada aqui. "Suspender" e "reativar" não são feitos sozinhos: viram um
--      pedido para o financeiro (evento flow.financeiro.pedido) e o passo segue.
--   5. Vendedor: entra pelos critérios do nó; recebe o resumo (passagem para humano dentro da Eva),
--      o lead vai para a etapa "Com vendedor" e o motor acompanha: proposta enviada, perdido,
--      devolvido para a Eva ou prazo (SLA) estourado, que devolve para a Eva (só se quem pausou
--      foi a própria Eva e nenhum humano assumiu) ou sobe para a Diretoria.
--
-- SECURITY DEFINER (justificativa): o motor lê e grava as tabelas de fluxo e lê conversas,
-- mensagens, leads, status do cliente (eva_client_status_resolve), opt-out e cobranças de todas as
-- empresas; grava stage_id do lead pela guarda do funil. Funções private sem EXECUTE para papéis
-- da API; as públicas recusam papel diferente de service_role e só têm EXECUTE para ele (a
-- matrícula manual é da Diretoria e só tem EXECUTE para authenticated).

begin;

-- dono: liga por empresa pela RPC oficial de flags (a W3 cria a mesma flag; idempotente).
insert into private.eva_feature_flag_defaults(flag_key, enabled) values ('eva.agentes_voz_resposta', false)
on conflict (flag_key) do nothing;

create table private.eva_flow_cursors (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  source text not null check (source in ('leads','origins','replies','ledger')),
  last_at timestamptz not null,
  updated_at timestamptz not null default now(),
  primary key (empresa_id, source)
);
alter table private.eva_flow_cursors enable row level security;
create policy eva_flow_cursors_deny on private.eva_flow_cursors using (false);
revoke all on private.eva_flow_cursors from public, anon, authenticated;
grant select, insert, update on private.eva_flow_cursors to service_role;

-- Índices para ler só o que é novo (tabelas pequenas hoje; prontos para escala).
create index if not exists eva_event_ledger_empresa_occurred_idx on public.eva_event_ledger(empresa_id, occurred_at);
create index if not exists crm_lead_origins_empresa_created_idx on public.crm_lead_origins(empresa_id, created_at);

-- ── 1. Básicos ───────────────────────────────────────────────────────────────────────────────
create function private.eva_flow_assert_service()
returns void language plpgsql stable set search_path='' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'flow_engine_denied' using errcode='42501';
  end if;
end $$;
revoke all on function private.eva_flow_assert_service() from public,anon,authenticated,service_role;


create function private.eva_flow_lead_of_event(p_aggregate_type text, p_aggregate uuid, p_payload jsonb)
returns uuid language plpgsql immutable set search_path='' as $$
begin
  if p_aggregate_type='client' then return p_aggregate; end if;
  return coalesce(nullif(p_payload->>'client_id','')::uuid, nullif(p_payload->>'clientId','')::uuid, nullif(p_payload->>'lead_id','')::uuid);
exception when others then return null;
end $$;
revoke all on function private.eva_flow_lead_of_event(text,uuid,jsonb) from public,anon,authenticated,service_role;

-- Fatos reais do lead (os mesmos campos que o simulador recebe do lead fictício).
create function private.eva_flow_lead_facts(p_run uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare r public.eva_flow_runs; l public.crm_leads; c public.conversations; v_status text; v_etapa text;
  v_vidas numeric; v_produto text; v_blocked boolean; v_optout boolean;
begin
  select * into r from public.eva_flow_runs where id=p_run;
  select * into l from public.crm_leads where id=r.lead_id and empresa_id=r.empresa_id;
  if l.id is null then return jsonb_build_object('lead_existe',false,'tem_conversa',false,'optout',true); end if;
  select * into c from public.conversations where id=coalesce(l.conversation_id, r.conversation_id) and empresa_id=r.empresa_id;
  begin
    v_status:=public.eva_client_status_resolve(l.empresa_id, l.id)->>'status';
  exception when others then v_status:=null;
  end;
  select s.funnel_key into v_etapa from public.pipeline_stages s where s.id=l.stage_id;
  begin
    v_vidas:=coalesce(nullif(c.lead_data->>'vidas','')::numeric, nullif(c.lead_data->>'lives','')::numeric,
      nullif(c.lead_data->>'quantidade_vidas','')::numeric);
  exception when others then v_vidas:=null;
  end;
  select p.code into v_produto from public.eva_products p where p.id=l.routed_product_id;
  begin
    v_blocked:=private.eva_contact_whatsapp_blocked(l.empresa_id, coalesce(c.contact_number, l.contact_number));
  exception when others then v_blocked:=true;  -- sem saber, não envia
  end;
  v_optout:=coalesce(v_blocked,true) and coalesce(v_status,'') <> 'CANCELADO'
    or exists(select 1 from public.crm_contact_suppressions s where s.empresa_id=l.empresa_id and s.lead_id=l.id and s.active);
  return jsonb_build_object(
    'lead_existe', true,
    'nome', nullif(split_part(btrim(coalesce(c.contact_name, l.contact_name, '')),' ',1),''),
    'status_cliente', v_status,
    'status_indisponivel', v_status is null,
    'etapa', v_etapa,
    'produto', coalesce(v_produto, (select f.product_key from public.eva_flows f where f.id=r.flow_id)),
    'vidas', v_vidas,
    'respondeu', c.id is not null and exists(select 1 from public.messages m where m.conversation_id=c.id and m.role::text='user' and m.created_at > r.started_at),
    'pagou', coalesce(v_status,'') in ('PAGANTE','DEPENDENTE') or exists(select 1 from public.eva_finance_payments pay
        join public.eva_finance_installments i on i.id=pay.installment_id
        join public.eva_finance_contracts k on k.id=i.contract_id
       where k.source_lead_id=l.id and k.empresa_id=l.empresa_id and pay.status='confirmed'),
    'optout', v_optout,
    'tem_conversa', c.id is not null and c.archived_at is null and c.device_id is not null,
    'pediu_humano', c.id is not null and (c.status::text='transferred' or exists(select 1 from (select m.content from public.messages m
        where m.conversation_id=c.id and m.role::text='user' order by m.created_at desc limit 30) x
        where lower(coalesce(x.content,'')) ~ '(falar com (um|uma)? ?(humano|pessoa|atendente|vendedor|consultor)|quero (um|uma)? ?(atendente|humano|pessoa))')),
    'objecao_voltas', case when c.id is null then 0 else (select count(*) from (select m.content from public.messages m
        where m.conversation_id=c.id and m.role::text='user' order by m.created_at desc limit 50) x
        where lower(coalesce(x.content,'')) ~ '(caro|vou pensar|depois eu|ja tenho|já tenho|desconto|nao confio|não confio|fidelidade)') end,
    'valor', l.value,
    'valor_texto', case when l.value is not null and l.value>0 then 'R$ '||replace(to_char(l.value,'FM999999990.00'),'.',',') end,
    'plano', nullif(btrim(coalesce(c.lead_data->>'plano', c.lead_data->>'plan')),''),
    'nota', (select s.score from public.eva_satisfaction_responses s where s.empresa_id=l.empresa_id and s.lead_id=l.id order by s.answered_at desc limit 1),
    'consultou', exists(select 1 from public.eva_event_ledger e where e.empresa_id=l.empresa_id and e.event_type='patient.clinic.consultation.terminal'
        and private.eva_flow_lead_of_event(e.aggregate_type,e.aggregate_id,e.payload)=l.id)
      or exists(select 1 from public.eva_satisfaction_responses s where s.empresa_id=l.empresa_id and s.lead_id=l.id),
    'motivo_cancelamento', (select k.cancellation_reason from public.eva_finance_contracts k where k.source_lead_id=l.id and k.empresa_id=l.empresa_id
        and k.cancelled_at is not null order by k.cancelled_at desc limit 1),
    'proposta_parada_horas', case when v_etapa='PROPOSTA' then round(extract(epoch from now()-l.updated_at)/3600) end,
    'revenda', exists(select 1 from public.eva_lead_attribution a where a.lead_id=l.id and a.owner_kind in ('REVENDA','FRANQUIA')),
    'agendou', (c.id is not null and exists(select 1 from public.appointments ap where ap.conversation_id=c.id and ap.created_at > r.started_at))
      or exists(select 1 from public.eva_clinic_appointment_requests ar where ar.beneficiary_client_id=l.id and ar.empresa_id=l.empresa_id and ar.created_at > r.started_at),
    'reclamacao', c.id is not null and exists(select 1 from (select m.content from public.messages m
        where m.conversation_id=c.id and m.role::text='user' order by m.created_at desc limit 20) x
        where lower(coalesce(x.content,'')) ~ '(reclama|insatisfeit|p[ée]ssim|absurdo|horr[íi]vel|procon|vergonha|n(a|ã)o funciona)'),
    'link_nao_pago_horas', (select round(extract(epoch from now()-min(pay.created_at))/3600) from public.eva_finance_payments pay
        join public.eva_finance_installments i on i.id=pay.installment_id join public.eva_finance_contracts k on k.id=i.contract_id
       where k.source_lead_id=l.id and k.empresa_id=l.empresa_id and pay.status='pending' and pay.payment_url is not null
         and i.status in ('pending','overdue','partial')),
    'voltou_vezes', case when c.id is null then 0 else (select count(distinct (m.created_at at time zone 'America/Sao_Paulo')::date)
        from public.messages m where m.conversation_id=c.id and m.role::text='user' and m.created_at > now()-interval '60 days') end,
    'plano_anual', coalesce(lower(c.lead_data->>'plano') ~ 'anual', false),
    -- O cliente escreveu e espera resposta (última mensagem é dele, há menos de 1 h): a Eva
    -- responde e vende a qualquer hora; só o que a Eva inicia respeita 8h-20h.
    'cliente_aguardando', c.id is not null and exists(select 1 from (select m.role, m.created_at from public.messages m
        where m.conversation_id=c.id order by m.created_at desc limit 1) x where x.role::text='user' and x.created_at > now()-interval '1 hour'),
    'hora_preferida', case when c.id is null then null else (select h from (
        select extract(hour from m.created_at at time zone 'America/Sao_Paulo')::integer h, count(*) n
          from public.messages m where m.conversation_id=c.id and m.role::text='user' and m.created_at > now()-interval '90 days'
         group by 1) x where h between 8 and 19 and n >= 3 order by n desc, h limit 1) end,
    'conversation_id', c.id, 'device_id', c.device_id, 'lifecycle', l.lifecycle_status);
end $$;
revoke all on function private.eva_flow_lead_facts(uuid) from public,anon,authenticated,service_role;

-- ── 2. Matrícula ─────────────────────────────────────────────────────────────────────────────
-- Põe o lead no fluxo a partir do gatilho do evento. Recusa (devolve null) se o lead não é da
-- empresa, se já está neste fluxo, se a mesma origem já entrou ou se ele já está em outro fluxo
-- que manda mensagem (trava por lead).
create function private.eva_flow_enroll(p_flow uuid, p_lead uuid, p_event text, p_ref text)
returns uuid language plpgsql volatile security definer set search_path='' as $$
declare f public.eva_flows; v public.eva_flow_versions; v_node text; v_run uuid; v_conv uuid;
begin
  select * into f from public.eva_flows where id=p_flow and status='PUBLICADO' and kind='CUSTOM';
  if f.id is null or p_lead is null then return null; end if;
  select * into v from public.eva_flow_versions where id=f.current_version_id;
  select n.value->>'id' into v_node from jsonb_array_elements(v.graph->'nodes') with ordinality n(value, ord)
   where n.value->>'type'='gatilho' and n.value->'config'->>'event'=p_event order by n.ord limit 1;
  if v_node is null then return null; end if;
  select l.conversation_id into v_conv from public.crm_leads l where l.id=p_lead and l.empresa_id=f.empresa_id;
  if not found then return null; end if;
  insert into public.eva_flow_runs(empresa_id, flow_id, version_id, lead_id, conversation_id, status, current_node_id,
    wake_at, trigger_event, trigger_ref, sends_messages, context)
  values (f.empresa_id, f.id, v.id, p_lead, v_conv, 'ATIVO', v_node, now(), p_event, left(p_ref,200),
    private.eva_flow_sends_messages(v.graph), jsonb_build_object('responsavel','EVA'))
  on conflict do nothing
  returning id into v_run;
  return v_run;
end $$;
revoke all on function private.eva_flow_enroll(uuid,uuid,text,text) from public,anon,authenticated,service_role;

create function private.eva_flow_cursor_take(p_empresa uuid, p_source text, p_until timestamptz)
returns timestamptz language plpgsql volatile security definer set search_path='' as $$
declare v_last timestamptz;
begin
  insert into private.eva_flow_cursors(empresa_id, source, last_at) values (p_empresa, p_source, p_until)
  on conflict (empresa_id, source) do nothing;
  if found then return p_until; end if;  -- primeira vez: começa agora, sem histórico
  select last_at into v_last from private.eva_flow_cursors where empresa_id=p_empresa and source=p_source for update;
  update private.eva_flow_cursors set last_at=greatest(last_at, p_until), updated_at=now() where empresa_id=p_empresa and source=p_source;
  return v_last;
end $$;
revoke all on function private.eva_flow_cursor_take(uuid,text,timestamptz) from public,anon,authenticated,service_role;

-- Lê as fontes de uma empresa e matricula nos fluxos publicados. Devolve quantos entraram.
create function private.eva_flow_enroll_company(p_empresa uuid)
returns integer language plpgsql volatile security definer set search_path='' as $$
declare f record; v_events text[]; v_n integer:=0; v_from timestamptz; v_until timestamptz:=now()-interval '60 seconds';
  x record; v_pub timestamptz; v_horas numeric; v_dias integer; ev text;
begin
  select coalesce(array_agg(distinct n.value->'config'->>'event'), '{}') into v_events
    from public.eva_flows fl join public.eva_flow_versions v on v.id=fl.current_version_id
    cross join lateral jsonb_array_elements(v.graph->'nodes') n
   where fl.empresa_id=p_empresa and fl.status='PUBLICADO' and fl.kind='CUSTOM' and n.value->>'type'='gatilho';
  if cardinality(v_events)=0 then return 0; end if;

  -- Leads novos (e a porta de entrada pela atribuição).
  v_from:=private.eva_flow_cursor_take(p_empresa,'leads',v_until);
  for x in select l.id, a.channel, a.campaign_id attr_campaign,
        (select o.source from public.crm_lead_origins o where o.lead_id=l.id order by o.created_at limit 1) src,
        (select c.campaign_id from public.conversations c where c.id=l.conversation_id) conv_campaign
      from public.crm_leads l left join public.eva_lead_attribution a on a.lead_id=l.id
     where l.empresa_id=p_empresa and l.created_at > v_from and l.created_at <= v_until
     order by l.created_at limit 500 loop
    ev:=private.eva_flow_entry_event(x.channel, x.src, coalesce(x.conv_campaign, x.attr_campaign));
    for f in select fl.id from public.eva_flows fl where fl.empresa_id=p_empresa and fl.status='PUBLICADO' and fl.kind='CUSTOM' loop
      if 'lead_novo'=any(v_events) and private.eva_flow_enroll(f.id, x.id, 'lead_novo', 'lead:'||x.id) is not null then v_n:=v_n+1; end if;
      if ev is not null and ev=any(v_events) and private.eva_flow_enroll(f.id, x.id, ev, 'entrada:'||x.id) is not null then v_n:=v_n+1; end if;
    end loop;
  end loop;

  -- Lead que já existia e voltou por outra porta.
  v_from:=private.eva_flow_cursor_take(p_empresa,'origins',v_until);
  for x in select o.id, o.lead_id, o.source, o.campaign_id,
        private.eva_lead_channel_from_source(o.source, o.attribution->>'utm_source', o.attribution->>'utm_medium') ch,
        upper(nullif(o.attribution->>'channel','')) ch2
      from public.crm_lead_origins o join public.crm_leads l on l.id=o.lead_id
     where o.empresa_id=p_empresa and o.created_at > v_from and o.created_at <= v_until
       and l.created_at < o.created_at - interval '5 minutes'
     order by o.created_at limit 500 loop
    ev:=private.eva_flow_entry_event(coalesce(x.ch2, x.ch), x.source, x.campaign_id);
    if ev is not null and ev=any(v_events) then
      for f in select fl.id from public.eva_flows fl where fl.empresa_id=p_empresa and fl.status='PUBLICADO' and fl.kind='CUSTOM' loop
        if private.eva_flow_enroll(f.id, x.lead_id, ev, 'origem:'||x.id) is not null then v_n:=v_n+1; end if;
      end loop;
    end if;
  end loop;

  -- Cliente respondeu (última mensagem da conversa é do cliente).
  if 'resposta_recebida'=any(v_events) or 'entrada_whatsapp'=any(v_events) then
    v_from:=private.eva_flow_cursor_take(p_empresa,'replies',v_until);
    for x in select l.id lead_id, m.id msg_id
        from public.conversations c
        join public.crm_leads l on l.conversation_id=c.id and l.empresa_id=c.empresa_id
        cross join lateral (select m.id, m.role from public.messages m where m.conversation_id=c.id order by m.created_at desc limit 1) m
       where c.empresa_id=p_empresa and c.last_message_at > v_from and c.last_message_at <= v_until and m.role::text='user'
       limit 500 loop
      for f in select fl.id from public.eva_flows fl where fl.empresa_id=p_empresa and fl.status='PUBLICADO' and fl.kind='CUSTOM' loop
        if 'resposta_recebida'=any(v_events) and private.eva_flow_enroll(f.id, x.lead_id, 'resposta_recebida', 'resp:'||x.msg_id) is not null then v_n:=v_n+1; end if;
      end loop;
    end loop;
  end if;

  -- Eventos do ledger: pagou, cancelou, consulta concluída.
  if v_events && array['pagamento_confirmado','cancelado','consulta_concluida'] then
    v_from:=private.eva_flow_cursor_take(p_empresa,'ledger',v_until);
    for x in select e.id, e.event_type, private.eva_flow_lead_of_event(e.aggregate_type, e.aggregate_id, e.payload) lead_id, e.payload
        from public.eva_event_ledger e
       where e.empresa_id=p_empresa and e.occurred_at > v_from and e.occurred_at <= v_until
         and (e.event_type in ('payment.received','payment.confirmed.internal','plan.cancelled','patient.clinic.consultation.terminal')
           or (e.event_type='status.changed' and e.payload->>'status_after'='CANCELADO'))
       order by e.occurred_at limit 500 loop
      ev:=case when x.event_type in ('payment.received','payment.confirmed.internal') then 'pagamento_confirmado'
               when x.event_type='patient.clinic.consultation.terminal' then 'consulta_concluida'
               else 'cancelado' end;
      if x.lead_id is not null and ev=any(v_events) then
        for f in select fl.id from public.eva_flows fl where fl.empresa_id=p_empresa and fl.status='PUBLICADO' and fl.kind='CUSTOM' loop
          -- Um "cancelado" por lead e fluxo (status.changed e plan.cancelled chegam juntos).
          if private.eva_flow_enroll(f.id, x.lead_id, ev, case when ev='cancelado' then 'cancelado:'||x.lead_id else 'ev:'||x.id end) is not null then v_n:=v_n+1; end if;
        end loop;
      end if;
    end loop;
  end if;

  -- Gatilhos por tempo: só o que aconteceu depois da publicação do fluxo.
  for f in select fl.id, fl.published_at, n.value->'config'->>'event' ev, coalesce(n.value->'config'->'params','{}'::jsonb) params
      from public.eva_flows fl join public.eva_flow_versions v on v.id=fl.current_version_id
      cross join lateral jsonb_array_elements(v.graph->'nodes') n
     where fl.empresa_id=p_empresa and fl.status='PUBLICADO' and fl.kind='CUSTOM' and n.value->>'type'='gatilho'
       and n.value->'config'->>'event' in ('sem_resposta_horas','link_gerado_nao_pago','vencimento_proximo','em_atraso_dias') loop
    v_pub:=coalesce(f.published_at, now());
    v_horas:=coalesce(nullif(f.params->>'horas','')::numeric, case f.ev when 'sem_resposta_horas' then 24 else 1 end);
    v_dias:=coalesce(nullif(f.params->>'dias','')::integer, case f.ev when 'vencimento_proximo' then 3 else 1 end);
    if f.ev='sem_resposta_horas' then
      for x in select l.id lead_id, m.id msg_id from public.conversations c
          join public.crm_leads l on l.conversation_id=c.id and l.empresa_id=c.empresa_id
          cross join lateral (select m.id, m.role, m.created_at from public.messages m where m.conversation_id=c.id order by m.created_at desc limit 1) m
         where c.empresa_id=p_empresa and c.archived_at is null and c.last_message_at > v_pub
           and m.role::text='assistant' and m.created_at > v_pub and m.created_at < now()-make_interval(secs => (v_horas*3600)::integer)
         limit 500 loop
        if private.eva_flow_enroll(f.id, x.lead_id, f.ev, 'sem_resposta:'||x.msg_id) is not null then v_n:=v_n+1; end if;
      end loop;
    elsif f.ev='link_gerado_nao_pago' then
      for x in select k.source_lead_id lead_id, pay.id pay_id from public.eva_finance_payments pay
          join public.eva_finance_installments i on i.id=pay.installment_id
          join public.eva_finance_contracts k on k.id=i.contract_id
         where pay.empresa_id=p_empresa and pay.status='pending' and pay.payment_url is not null and k.source_lead_id is not null
           and pay.created_at > v_pub and pay.created_at < now()-make_interval(secs => (v_horas*3600)::integer)
           and i.status in ('pending','overdue','partial')
         limit 500 loop
        if private.eva_flow_enroll(f.id, x.lead_id, f.ev, 'link:'||x.pay_id) is not null then v_n:=v_n+1; end if;
      end loop;
    elsif f.ev='vencimento_proximo' then
      for x in select k.source_lead_id lead_id, i.id inst_id from public.eva_finance_installments i
          join public.eva_finance_contracts k on k.id=i.contract_id
         where i.empresa_id=p_empresa and i.status='pending' and k.source_lead_id is not null
           and i.due_date between (now() at time zone 'America/Sao_Paulo')::date and (now() at time zone 'America/Sao_Paulo')::date + v_dias
           and i.due_date - v_dias >= (v_pub at time zone 'America/Sao_Paulo')::date
         limit 500 loop
        if private.eva_flow_enroll(f.id, x.lead_id, f.ev, 'venc:'||x.inst_id) is not null then v_n:=v_n+1; end if;
      end loop;
    elsif f.ev='em_atraso_dias' then
      for x in select k.source_lead_id lead_id, i.id inst_id from public.eva_finance_installments i
          join public.eva_finance_contracts k on k.id=i.contract_id
         where i.empresa_id=p_empresa and i.status in ('pending','overdue','partial') and k.source_lead_id is not null
           and i.due_date + v_dias <= (now() at time zone 'America/Sao_Paulo')::date
           and i.due_date + v_dias >= (v_pub at time zone 'America/Sao_Paulo')::date
         limit 500 loop
        if private.eva_flow_enroll(f.id, x.lead_id, f.ev, 'atraso:'||x.inst_id||':'||v_dias) is not null then v_n:=v_n+1; end if;
      end loop;
    end if;
  end loop;
  return v_n;
end $$;
revoke all on function private.eva_flow_enroll_company(uuid) from public,anon,authenticated,service_role;

-- ── 3. Passos ────────────────────────────────────────────────────────────────────────────────
create function private.eva_flow_step(p_run public.eva_flow_runs, p_node jsonb, p_status text, p_reason text,
  p_detail jsonb default '{}'::jsonb)
returns uuid language plpgsql volatile security definer set search_path='' as $$
declare v_id uuid;
begin
  insert into public.eva_flow_run_steps(run_id, empresa_id, flow_id, node_id, node_type, status, reason, detail,
    idempotency_key, finished_at)
  values (p_run.id, p_run.empresa_id, p_run.flow_id, p_node->>'id', p_node->>'type', p_status, p_reason,
    coalesce(p_detail,'{}'::jsonb), 'flow:'||p_run.id||':'||(p_node->>'id')||':'||p_run.steps_count||':'||p_status,
    case when p_status in ('EXECUTANDO','ESPERANDO') then null else now() end)
  on conflict (idempotency_key) do nothing
  returning id into v_id;
  update public.eva_flow_runs set steps_count=steps_count+1, updated_at=now() where id=p_run.id;
  return v_id;
end $$;
revoke all on function private.eva_flow_step(public.eva_flow_runs,jsonb,text,text,jsonb) from public,anon,authenticated,service_role;

-- Leva o run ao próximo nó (ou conclui, se não há saída).
create function private.eva_flow_goto(p_run uuid, p_next text)
returns void language plpgsql volatile security definer set search_path='' as $$
begin
  if p_next is null then
    update public.eva_flow_runs set status='CONCLUIDO', resultado=coalesce(resultado,'concluido'), finished_at=now(),
      wait_kind=null, wake_at=null, locked_until=null, updated_at=now() where id=p_run;
  else
    update public.eva_flow_runs set current_node_id=p_next, status='ATIVO', wait_kind=null, wake_at=now(),
      locked_until=null, context=context-'wait_node', updated_at=now() where id=p_run;
  end if;
end $$;
revoke all on function private.eva_flow_goto(uuid,text) from public,anon,authenticated,service_role;

-- Move o lead numa etapa LIVRE do funil, pela mesma guarda do quadro do CRM.
create function private.eva_flow_move_stage(p_lead uuid, p_key text)
returns text language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads; v_stage uuid; v_prev text;
begin
  select * into l from public.crm_leads where id=p_lead;
  if l.id is null then return 'lead_inexistente'; end if;
  select s.id into v_stage from public.pipeline_stages s where s.pipeline_id=l.pipeline_id and s.funnel_key=p_key and s.funnel_mode='LIVRE';
  if v_stage is null then return 'sem_funil'; end if;
  if v_stage=l.stage_id then return null; end if;
  v_prev:=pg_catalog.current_setting('eva.crm_lead_materialization_no_handoff',true);
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff','true',true);
  begin
    update public.crm_leads set stage_id=v_stage,
      position=coalesce((select max(x.position)+1 from public.crm_leads x where x.stage_id=v_stage),0)
     where id=l.id;
  exception when others then
    perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff',coalesce(v_prev,''),true);
    return 'etapa_segue_status';
  end;
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff',coalesce(v_prev,''),true);
  return null;
end $$;
revoke all on function private.eva_flow_move_stage(uuid,text) from public,anon,authenticated,service_role;

-- Texto pronto da mensagem (modelo do follow-up ou texto livre); os modelos N2 a Edge monta.
create function private.eva_flow_render_text(p_empresa uuid, p_config jsonb, p_nome text, p_link text, p_plano text default null, p_valor text default null)
returns text language plpgsql stable security definer set search_path='' as $$
declare v_key text:=p_config->>'template_key'; v_body text;
begin
  if v_key like 'followup:%' then
    select t.body into v_body from private.eva_followup_templates t
     where t.touch_kind=split_part(v_key,':',2) and t.step_no=split_part(v_key,':',3)::integer and t.active
       and (t.empresa_id=p_empresa or t.empresa_id is null)
     order by t.empresa_id nulls last limit 1;
    return replace(replace(replace(replace(v_body,'{{nome}}',coalesce(' '||nullif(p_nome,''),'')),'{{link}}',coalesce(p_link,'')),'{{plano}}',coalesce(nullif(p_plano,''),'seu plano')),'{{valor}}',coalesce(nullif(p_valor,''),'o valor combinado'));
  end if;
  if v_key like 'n2_%' then return null; end if;
  return replace(replace(replace(replace(btrim(p_config->>'texto'),'{{nome}}',coalesce(nullif(p_nome,''),'')),'{{link}}',coalesce(p_link,'')),'{{plano}}',coalesce(nullif(p_plano,''),'seu plano')),'{{valor}}',coalesce(nullif(p_valor,''),'o valor combinado'));
end $$;
revoke all on function private.eva_flow_render_text(uuid,jsonb,text,text,text,text) from public,anon,authenticated,service_role;

-- Link da cobrança que já está em aberto (segunda via): nenhuma cobrança nova.
create function private.eva_flow_open_payment_url(p_empresa uuid, p_lead uuid)
returns text language sql stable security definer set search_path='' as $$
  select pay.payment_url from public.eva_finance_payments pay
    join public.eva_finance_installments i on i.id=pay.installment_id
    join public.eva_finance_contracts k on k.id=i.contract_id
   where k.empresa_id=p_empresa and k.source_lead_id=p_lead and pay.status='pending' and pay.payment_url is not null
     and i.status in ('pending','overdue','partial')
   order by i.due_date, pay.created_at desc limit 1
$$;
revoke all on function private.eva_flow_open_payment_url(uuid,uuid) from public,anon,authenticated,service_role;

-- Teto do chip para envios de fluxo: o mesmo do follow-up (30/dia por padrão) e a capacidade do
-- grupo de chips. Devolve null se pode, ou o motivo.
create function private.eva_flow_chip_gate(p_empresa uuid, p_device uuid, p_conversation uuid)
returns text language plpgsql stable security definer set search_path='' as $$
declare v_cap integer; v_sent integer; v_day timestamptz; v_capacity jsonb;
begin
  if p_device is null then return 'sem_conversa'; end if;
  select coalesce((select s.max_per_chip_day from private.eva_followup_settings s where s.empresa_id=p_empresa),30) into v_cap;
  v_day:=((now() at time zone 'America/Sao_Paulo')::date)::timestamp at time zone 'America/Sao_Paulo';
  select count(*) into v_sent from public.eva_flow_run_steps s where s.device_id=p_device and s.sent and s.created_at >= v_day;
  if v_sent >= v_cap then return 'limite_do_chip'; end if;
  begin
    v_capacity:=private.eva_chip_pool_capacity(p_device, now());
  exception when others then return 'limite_do_chip';
  end;
  if coalesce((v_capacity->>'inPool')::boolean,false) and coalesce((v_capacity#>>'{remaining,reply}')::integer,0) <= 0 then
    return 'limite_do_chip';
  end if;
  if exists(select 1 from public.messages m where m.conversation_id=p_conversation and m.role::text='assistant'
      and m.created_at > now()-interval '10 minutes') then
    return 'intervalo_minimo';
  end if;
  return null;
end $$;
revoke all on function private.eva_flow_chip_gate(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Vendedor: a saída que já aconteceu, ou null se ainda espera.
create function private.eva_flow_vendedor_outcome(p_run public.eva_flow_runs, p_facts jsonb)
returns text language plpgsql stable security definer set search_path='' as $$
declare v_desde timestamptz:=coalesce(nullif(p_run.context->>'vendedor_desde','')::timestamptz, p_run.updated_at);
  c public.conversations;
begin
  if p_facts->>'etapa' in ('PROPOSTA','AGUARDANDO_PAGAMENTO','CLIENTE_ATIVO') or coalesce((p_facts->>'pagou')::boolean,false)
     or exists(select 1 from public.eva_finance_contracts k where k.source_lead_id=p_run.lead_id and k.empresa_id=p_run.empresa_id
       and k.created_at > v_desde) then
    return 'proposta_enviada';
  end if;
  if p_facts->>'etapa'='PERDIDO' or p_facts->>'lifecycle' in ('lost','archived') then return 'perdido'; end if;
  select * into c from public.conversations where id=(p_facts->>'conversation_id')::uuid;
  if c.id is not null and c.status::text='active' and not coalesce(c.agent_paused,false) then return 'devolver_eva'; end if;
  if not coalesce((p_run.context->>'sla_disparado')::boolean,false)
     and now() >= coalesce(nullif(p_run.context->>'sla_ate','')::timestamptz, now()) then
    return 'sla';
  end if;
  return null;
end $$;
revoke all on function private.eva_flow_vendedor_outcome(public.eva_flow_runs,jsonb) from public,anon,authenticated,service_role;

-- Devolve a conversa para a Eva quando quem pausou foi a própria Eva (passagem pelo fluxo) e
-- nenhum humano assumiu depois. Caso contrário, não mexe (o humano é quem devolve).
create function private.eva_flow_return_to_ai(p_run public.eva_flow_runs, p_conversation uuid)
returns boolean language plpgsql volatile security definer set search_path='' as $$
declare c public.conversations;
begin
  select * into c from public.conversations where id=p_conversation and empresa_id=p_run.empresa_id for update;
  if c.id is null or not coalesce(c.agent_paused,false) or c.paused_by::text<>'ai' then return false; end if;
  if exists(select 1 from public.eva_conversation_control_receipts x where x.conversation_id=c.id and x.control_mode='HUMAN'
      and x.created_at > coalesce(nullif(p_run.context->>'vendedor_desde','')::timestamptz, p_run.started_at)) then
    return false;
  end if;
  update public.conversations set agent_paused=false, paused_by='none',
    status=case when status::text in ('transferred','paused') then 'active' else status end
   where id=c.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
  values (p_run.empresa_id, 'conversation', c.id, 'conversation.returned_to_ai',
    jsonb_build_object('source','flow','flow_id',p_run.flow_id,'run_id',p_run.id,'reason','vendedor_sla','external_effects',false));
  return true;
end $$;
revoke all on function private.eva_flow_return_to_ai(public.eva_flow_runs,uuid) from public,anon,authenticated,service_role;

-- ── 4. Avançar um run até a próxima ação, espera ou fim ──────────────────────────────────────
-- Devolve a AÇÃO para a Edge (jsonb) ou null.
create function private.eva_flow_has_exit_rules(p_graph jsonb, p_node jsonb)
returns boolean language sql immutable set search_path='' as $$
  select coalesce(jsonb_array_length(case when jsonb_typeof(p_graph->'settings'->'sai_quando')='array' then p_graph->'settings'->'sai_quando' end),0)
       + coalesce(jsonb_array_length(case when jsonb_typeof(p_node->'config'->'sai_quando')='array' then p_node->'config'->'sai_quando' end),0) > 0
$$;
revoke all on function private.eva_flow_has_exit_rules(jsonb,jsonb) from public,anon,authenticated,service_role;

create function private.eva_flow_run_advance(p_run uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare r public.eva_flow_runs; g jsonb; n jsonb; c jsonb; v_type text; v_facts jsonb; v_block text; v_next text;
  v_cond text; v_i integer:=0; s public.eva_flow_run_steps; v_wait timestamptz; v_gate text; v_url text;
  v_crit text; v_out text; v_res text; v_exit text; v_reativo boolean; v_until timestamptz; v_msg record; v_since timestamptz;
  v_rules boolean;
begin
  while v_i < 25 loop
    v_i:=v_i+1;
    select * into r from public.eva_flow_runs where id=p_run;
    if r.status not in ('ATIVO','ESPERANDO') then return null; end if;
    select v.graph into g from public.eva_flow_versions v where v.id=r.version_id;
    n:=private.eva_flow_node(g, r.current_node_id);
    if n is null then
      update public.eva_flow_runs set status='FALHOU', last_error='no_inexistente', finished_at=now(), updated_at=now() where id=r.id;
      return null;
    end if;
    v_type:=n->>'type'; c:=coalesce(n->'config','{}'::jsonb);
    v_facts:=null;
    v_rules:=private.eva_flow_has_exit_rules(g, n);

    -- Saída automática por objetivo (pagou, respondeu, agendou, SAIR, cancelou): termina na hora.
    if v_rules then
      v_facts:=private.eva_flow_lead_facts(r.id);
      v_exit:=private.eva_flow_exit_reason(g, n, v_facts);
      if v_exit is not null then
        update public.eva_flow_run_steps set status='PULADO', reason='saida_automatica', finished_at=now()
         where run_id=r.id and status='EXECUTANDO';
        perform private.eva_flow_step(r, n, 'OK', 'saida_automatica', jsonb_build_object('objetivo', v_exit));
        update public.eva_flow_runs set status='CONCLUIDO', resultado=private.eva_flow_exit_result(v_exit), finished_at=now(),
          wait_kind=null, wake_at=null, locked_until=null, context=context||jsonb_build_object('saida_automatica', v_exit),
          updated_at=now() where id=r.id;
        return null;
      end if;
    end if;

    -- Ação já emitida e sem resposta (queda no meio): reemite a MESMA chave (o outbox não duplica).
    select * into s from public.eva_flow_run_steps x where x.run_id=r.id and x.node_id=r.current_node_id and x.status='EXECUTANDO'
      order by x.created_at desc limit 1;
    if s.id is not null then
      update public.eva_flow_runs set locked_until=now()+interval '10 minutes', wait_kind='EXECUCAO', updated_at=now() where id=r.id;
      return s.detail->'action' || jsonb_build_object('stepId', s.id, 'idempotencyKey', s.idempotency_key, 'reemitida', true);
    end if;

    case v_type
      when 'gatilho' then
        perform private.eva_flow_step(r, n, 'OK', null, jsonb_build_object('evento', r.trigger_event));
        perform private.eva_flow_goto(r.id, private.eva_flow_next(g, r.current_node_id));
      when 'espera' then
        if r.wait_kind='TEMPO' and r.context->>'wait_node'=r.current_node_id then
          v_until:=coalesce(nullif(r.context->>'espera_ate','')::timestamptz, r.wake_at, now());
          if now() < v_until then
            -- Acordou só para conferir a saída automática: volta a dormir.
            update public.eva_flow_runs set wake_at=least(v_until, now()+interval '15 minutes'), updated_at=now() where id=r.id;
            return null;
          end if;
          perform private.eva_flow_step(r, n, 'OK', null);
          update public.eva_flow_runs set context=context-'espera_ate' where id=r.id;
          perform private.eva_flow_goto(r.id, private.eva_flow_next(g, r.current_node_id));
        else
          -- Espera inteligente: cai dentro de 8h-20h e no horário em que o cliente costuma responder.
          v_facts:=coalesce(v_facts, private.eva_flow_lead_facts(r.id));
          v_until:=private.eva_flow_smart_wake(now()+private.eva_flow_wait_interval(c),
            nullif(v_facts->>'hora_preferida','')::integer, coalesce((c->>'janela')::boolean,true));
          update public.eva_flow_runs set status='ESPERANDO', wait_kind='TEMPO',
            wake_at=case when v_rules then least(v_until, now()+interval '15 minutes') else v_until end,
            context=context||jsonb_build_object('wait_node', r.current_node_id, 'espera_ate', v_until), updated_at=now() where id=r.id;
          perform private.eva_flow_step(r, n, 'ESPERANDO', null, jsonb_build_object('ate', v_until));
          return null;
        end if;
      when 'condicao' then
        v_facts:=coalesce(v_facts, private.eva_flow_lead_facts(r.id));
        v_cond:=case when private.eva_flow_condition_eval(c, v_facts) then 'sim' else 'nao' end;
        perform private.eva_flow_step(r, n, 'OK', null, jsonb_build_object('saida', v_cond));
        perform private.eva_flow_goto(r.id, private.eva_flow_next(g, r.current_node_id, v_cond));
      when 'intencao' then
        -- Lê a próxima resposta do cliente: regra primeiro (SAIR e casos claros, sem IA); o resto
        -- vira ação para a Edge classificar com o gpt-4o-mini.
        v_since:=case when r.wait_kind='RESPOSTA' and r.context->>'wait_node'=r.current_node_id
          then coalesce(nullif(r.context->>'intencao_desde','')::timestamptz, r.updated_at) else null end;
        if v_since is null then
          -- Se o lead entrou porque respondeu, a resposta que o trouxe já vale.
          v_since:=case when r.trigger_event in ('resposta_recebida','entrada_whatsapp') and r.steps_count<=2 then r.started_at-interval '1 hour' else now() end;
          update public.eva_flow_runs set status='ESPERANDO', wait_kind='RESPOSTA', wake_at=now(),
            context=context||jsonb_build_object('wait_node', r.current_node_id, 'intencao_desde', v_since), updated_at=now() where id=r.id;
        end if;
        select m.id, m.content, m.created_at into v_msg from public.messages m
          join public.crm_leads l on l.conversation_id=m.conversation_id
         where l.id=r.lead_id and m.role::text='user' and m.created_at > v_since order by m.created_at limit 1;
        if v_msg.id is null then
          if now() >= v_since + make_interval(hours => greatest(1, least(168, coalesce(nullif(c->>'aguardar_horas','')::integer, 24)))) then
            select * into r from public.eva_flow_runs where id=p_run;
            perform private.eva_flow_step(r, n, 'OK', null, jsonb_build_object('saida','sem_resposta'));
            perform private.eva_flow_goto(r.id, coalesce(private.eva_flow_next(g, r.current_node_id, 'sem_resposta'),
              private.eva_flow_next(g, r.current_node_id, 'outro')));
          else
            update public.eva_flow_runs set wake_at=now()+interval '5 minutes', updated_at=now() where id=r.id;
            return null;
          end if;
        else
          v_cond:=private.eva_flow_intent_rule(v_msg.content);
          select * into r from public.eva_flow_runs where id=p_run;
          if v_cond is not null then
            perform private.eva_flow_step(r, n, 'OK', 'regra', jsonb_build_object('saida', v_cond, 'mensagem', v_msg.id));
            perform private.eva_flow_goto(r.id, coalesce(private.eva_flow_next(g, r.current_node_id, v_cond),
              private.eva_flow_next(g, r.current_node_id, 'outro'), private.eva_flow_next(g, r.current_node_id)));
          else
            v_facts:=coalesce(v_facts, private.eva_flow_lead_facts(r.id));
            return private.eva_flow_emit(r, n, v_facts, jsonb_build_object('messageId', v_msg.id));
          end if;
        end if;
      when 'etapa_crm' then
        v_res:=private.eva_flow_move_stage(r.lead_id, c->>'funnel_key');
        perform private.eva_flow_step(r, n, case when v_res is null then 'OK' else 'PULADO' end, v_res,
          jsonb_build_object('etapa', c->>'funnel_key'));
        perform private.eva_flow_goto(r.id, private.eva_flow_next(g, r.current_node_id));
      when 'fim' then
        perform private.eva_flow_step(r, n, 'OK', null, jsonb_build_object('resultado', coalesce(c->>'resultado','concluido')));
        update public.eva_flow_runs set status='CONCLUIDO', resultado=coalesce(c->>'resultado','concluido'), finished_at=now(),
          wait_kind=null, wake_at=null, locked_until=null, updated_at=now() where id=r.id;
        return null;
      when 'vendedor' then
        v_facts:=coalesce(v_facts, private.eva_flow_lead_facts(r.id));
        if r.wait_kind='VENDEDOR' and r.context->>'wait_node'=r.current_node_id then
          v_out:=private.eva_flow_vendedor_outcome(r, v_facts);
          if v_out is null then
            update public.eva_flow_runs set wake_at=least(coalesce(nullif(context->>'sla_ate','')::timestamptz, now()+interval '15 minutes'),
              now()+interval '15 minutes'), updated_at=now() where id=r.id;
            return null;
          end if;
          if v_out='sla' then
            -- Prazo estourado: o Supervisor avisa a Diretoria (evento) e o lead volta para a Eva
            -- (padrão) ou sobe para a Diretoria.
            update public.eva_flow_runs set context=context||jsonb_build_object('sla_disparado',true) where id=r.id;
            insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
            values (r.empresa_id, 'client', r.lead_id, 'flow.vendedor.sla',
              jsonb_build_object('flow_id', r.flow_id, 'run_id', r.id, 'destino', coalesce(c->>'sla_destino','eva'),
                'alerta', 'supervisor', 'external_effects', false));
            v_next:=private.eva_flow_next(g, r.current_node_id, 'sla');
            if v_next is null and coalesce(c->>'sla_destino','eva')='diretoria' then
              select * into r from public.eva_flow_runs where id=p_run;
              perform private.eva_flow_step(r, n, 'OK', 'sla_diretoria', jsonb_build_object('saida','sla'));
              update public.eva_flow_runs set context=context||jsonb_build_object('responsavel','DIRETORIA'),
                wake_at=now()+interval '15 minutes', updated_at=now() where id=r.id;
              return null;
            end if;
            if v_next is null then
              select * into r from public.eva_flow_runs where id=p_run;
              perform private.eva_flow_return_to_ai(r, (v_facts->>'conversation_id')::uuid);
              v_out:='devolver_eva';
            end if;
          end if;
          select * into r from public.eva_flow_runs where id=p_run;
          perform private.eva_flow_step(r, n, 'OK', null, jsonb_build_object('saida', v_out));
          update public.eva_flow_runs set context=context||jsonb_build_object('responsavel',
            case when v_out='devolver_eva' then 'EVA' else coalesce(context->>'responsavel','VENDEDOR') end) where id=r.id;
          perform private.eva_flow_goto(r.id, coalesce(private.eva_flow_next(g, r.current_node_id, v_out),
            private.eva_flow_next(g, r.current_node_id, 'devolver_eva')));
        else
          v_crit:=private.eva_flow_vendedor_criterio(c, v_facts);
          v_block:=private.eva_flow_effect_block('vendedor', c, v_facts);
          if v_crit is null or v_block is not null then
            perform private.eva_flow_step(r, n, case when v_crit is null then 'PULADO' else 'BLOQUEADO' end,
              coalesce(case when v_crit is null then 'nao_elegivel' end, v_block));
            perform private.eva_flow_goto(r.id, coalesce(
              case when v_crit is null then private.eva_flow_next(g, r.current_node_id, 'nao_elegivel') end,
              private.eva_flow_next(g, r.current_node_id, 'devolver_eva')));
          else
            -- Fora do horário, a Eva segue atendendo (a conversa não é pausada) e o vendedor
            -- assume às 8h com o resumo.
            v_wait:=private.eva_flow_window_next(now());
            if v_wait is not null then
              update public.eva_flow_runs set status='ESPERANDO', wait_kind='JANELA', wake_at=v_wait, updated_at=now() where id=r.id;
              return null;
            end if;
            return private.eva_flow_emit(r, n, v_facts, jsonb_build_object('criterio', v_crit));
          end if;
        end if;
      when 'mensagem', 'agente', 'humano', 'financeiro' then
        v_facts:=coalesce(v_facts, private.eva_flow_lead_facts(r.id));
        if v_type='financeiro' and c->>'acao' in ('suspender','reativar') then
          insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
          values (r.empresa_id, 'client', r.lead_id, 'flow.financeiro.pedido',
            jsonb_build_object('acao', c->>'acao', 'flow_id', r.flow_id, 'run_id', r.id, 'external_effects', false));
          perform private.eva_flow_step(r, n, 'PULADO', 'encaminhado_financeiro', jsonb_build_object('acao', c->>'acao'));
          perform private.eva_flow_goto(r.id, private.eva_flow_next(g, r.current_node_id));
          continue;
        end if;
        if v_type='mensagem' and c->>'canal'='email' then
          perform private.eva_flow_step(r, n, 'PULADO', 'email_em_preparacao');
          perform private.eva_flow_goto(r.id, private.eva_flow_next(g, r.current_node_id));
          continue;
        end if;
        v_block:=private.eva_flow_effect_block(v_type, c, v_facts);
        if v_block is null and v_type='financeiro' and coalesce((v_facts->>'status_indisponivel')::boolean,true) then
          v_block:='nao_cobrado';  -- sem saber o status, não cobra
        end if;
        if v_block is not null then
          perform private.eva_flow_step(r, n, 'BLOQUEADO', v_block);
          perform private.eva_flow_goto(r.id, private.eva_flow_next(g, r.current_node_id));
          continue;
        end if;
        if v_type='financeiro' and c->>'acao'='segunda_via' then
          v_url:=private.eva_flow_open_payment_url(r.empresa_id, r.lead_id);
          if v_url is null then
            perform private.eva_flow_step(r, n, 'PULADO', 'sem_cobranca_aberta');
            perform private.eva_flow_goto(r.id, private.eva_flow_next(g, r.current_node_id));
            continue;
          end if;
        end if;
        -- Regra do dono: a janela 8h-20h e os limites de disparo valem só para o que a Eva inicia.
        -- Se o cliente escreveu e espera resposta, a Eva responde e vende na hora.
        v_reativo:=coalesce((v_facts->>'cliente_aguardando')::boolean,false);
        if not v_reativo then
          v_wait:=private.eva_flow_window_next(now());
          if v_wait is not null then
            update public.eva_flow_runs set status='ESPERANDO', wait_kind='JANELA', wake_at=v_wait, updated_at=now() where id=r.id;
            return null;
          end if;
          if v_type<>'agente' then
            v_gate:=private.eva_flow_chip_gate(r.empresa_id, (v_facts->>'device_id')::uuid, (v_facts->>'conversation_id')::uuid);
            if v_gate is not null then
              update public.eva_flow_runs set status='ESPERANDO', wait_kind='JANELA',
                wake_at=now()+case when v_gate='intervalo_minimo' then interval '15 minutes' else interval '1 hour' end,
                updated_at=now() where id=r.id;
              return null;
            end if;
          end if;
        end if;
        return private.eva_flow_emit(r, n, v_facts, jsonb_build_object('paymentUrl', v_url, 'reativo', v_reativo));
      else
        update public.eva_flow_runs set status='FALHOU', last_error='tipo_desconhecido', finished_at=now(), updated_at=now() where id=r.id;
        return null;
    end case;
  end loop;
  -- Muitos passos sem efeito no mesmo ciclo: continua no próximo (protege de ciclo sem fim).
  update public.eva_flow_runs set wake_at=now()+interval '5 minutes', updated_at=now() where id=p_run and status in ('ATIVO','ESPERANDO');
  return null;
end $$;

-- Cria o passo EXECUTANDO e devolve a ação para a Edge.
create function private.eva_flow_emit(p_run public.eva_flow_runs, p_node jsonb, p_facts jsonb, p_extra jsonb)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_action jsonb; v_step uuid; v_key text; c jsonb:=coalesce(p_node->'config','{}'::jsonb); v_flow_name text;
begin
  select f.name into v_flow_name from public.eva_flows f where f.id=p_run.flow_id;
  v_key:='flow:'||p_run.id||':'||(p_node->>'id')||':'||p_run.steps_count;
  v_action:=jsonb_build_object(
    'runId', p_run.id, 'flowId', p_run.flow_id, 'flowName', v_flow_name, 'empresaId', p_run.empresa_id, 'leadId', p_run.lead_id,
    'conversationId', p_facts->>'conversation_id', 'deviceId', p_facts->>'device_id',
    'nodeId', p_node->>'id', 'nodeLabel', p_node->>'label', 'type', p_node->>'type', 'config', c,
    'nome', p_facts->>'nome',
    'texto', case when p_node->>'type'='mensagem' then private.eva_flow_render_text(p_run.empresa_id, c, p_facts->>'nome', p_extra->>'paymentUrl', p_facts->>'plano', p_facts->>'valor_texto') end,
    'paymentUrl', p_extra->>'paymentUrl', 'criterio', p_extra->>'criterio', 'messageId', p_extra->>'messageId',
    'reativo', coalesce((p_extra->>'reativo')::boolean,false),
    'statusCliente', p_facts->>'status_cliente', 'etapa', p_facts->>'etapa');
  insert into public.eva_flow_run_steps(run_id, empresa_id, flow_id, node_id, node_type, status, detail, idempotency_key, device_id)
  values (p_run.id, p_run.empresa_id, p_run.flow_id, p_node->>'id', p_node->>'type', 'EXECUTANDO',
    jsonb_build_object('action', v_action), v_key, nullif(p_facts->>'device_id','')::uuid)
  on conflict (idempotency_key) do nothing
  returning id into v_step;
  if v_step is null then
    select id into v_step from public.eva_flow_run_steps where idempotency_key=v_key;
  end if;
  update public.eva_flow_runs set locked_until=now()+interval '10 minutes', wait_kind='EXECUCAO', status='ATIVO',
    steps_count=steps_count+1, updated_at=now() where id=p_run.id;
  return v_action || jsonb_build_object('stepId', v_step, 'idempotencyKey', v_key);
end $$;
revoke all on function private.eva_flow_emit(public.eva_flow_runs,jsonb,jsonb,jsonb) from public,anon,authenticated,service_role;
revoke all on function private.eva_flow_run_advance(uuid) from public,anon,authenticated,service_role;

-- ── 5. RPCs do executor (service_role) ───────────────────────────────────────────────────────
-- Um ciclo: matricula e avança. Sem empresa com a flag ligada, não faz nada.
create function public.eva_flow_engine_tick(p_limit integer default 50)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_emp uuid; v_enrolled integer:=0; v_actions jsonb:='[]'::jsonb; v_action jsonb; r record; v_companies integer:=0;
  v_limit integer:=greatest(1, least(coalesce(p_limit,50), 200)); v_advanced integer:=0;
begin
  perform private.eva_flow_assert_service();
  for v_emp in select distinct f.empresa_id from public.eva_flows f
      where f.status='PUBLICADO' and f.kind='CUSTOM' loop
    continue when not private.eva_flow_execution_enabled(v_emp);
    v_companies:=v_companies+1;
    v_enrolled:=v_enrolled+private.eva_flow_enroll_company(v_emp);
  end loop;
  if v_companies=0 then
    return jsonb_build_object('ok',true,'skipped','flag_off','actions','[]'::jsonb);
  end if;
  for r in select x.id from public.eva_flow_runs x join public.eva_flows f on f.id=x.flow_id
      where x.status in ('ATIVO','ESPERANDO') and coalesce(x.wake_at, now()) <= now()
        and (x.locked_until is null or x.locked_until < now())
        and f.status='PUBLICADO' and f.kind='CUSTOM' and private.eva_flow_execution_enabled(x.empresa_id)
      order by x.wake_at nulls first limit v_limit
      for update of x skip locked loop
    begin
      v_action:=private.eva_flow_run_advance(r.id);
      v_advanced:=v_advanced+1;
      if v_action is not null then v_actions:=v_actions||v_action; end if;
    exception when others then
      update public.eva_flow_runs set wake_at=now()+interval '15 minutes', last_error=left('erro_no_avanco: '||sqlstate,300), updated_at=now()
       where id=r.id;
    end;
  end loop;
  return jsonb_build_object('ok',true,'empresas',v_companies,'matriculados',v_enrolled,'avancados',v_advanced,'actions',v_actions);
end $$;
revoke all on function public.eva_flow_engine_tick(integer) from public,anon,authenticated,service_role;
grant execute on function public.eva_flow_engine_tick(integer) to service_role;

-- Resultado de uma ação: OK, PULADO, BLOQUEADO, FALHOU (segue o fluxo) ou ADIADO (tenta de
-- novo no mesmo nó depois de p_retry_minutes, com chave nova; nada foi enviado).
create function public.eva_flow_engine_finish(p_step uuid, p_status text, p_reason text default null,
  p_detail jsonb default '{}'::jsonb, p_retry_minutes integer default 30)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare s public.eva_flow_run_steps; r public.eva_flow_runs; g jsonb; n jsonb; c jsonb; v_status text:=upper(coalesce(p_status,''));
  v_sla numeric; v_vend uuid; v_attr record; v_int text;
begin
  perform private.eva_flow_assert_service();
  if v_status not in ('OK','PULADO','BLOQUEADO','FALHOU','ADIADO') then
    raise exception 'flow_engine_status_invalido' using errcode='22023';
  end if;
  select * into s from public.eva_flow_run_steps where id=p_step for update;
  if s.id is null then raise exception 'flow_engine_step_not_found' using errcode='P0002'; end if;
  if s.status<>'EXECUTANDO' then return jsonb_build_object('ok',true,'replayed',true); end if;
  update public.eva_flow_run_steps set status=v_status, reason=left(p_reason,120), finished_at=now(),
    sent=(v_status='OK' and coalesce((p_detail->>'sent')::boolean,false)),
    detail=detail||jsonb_build_object('resultado', coalesce(p_detail,'{}'::jsonb)-'action')
   where id=s.id;
  select * into r from public.eva_flow_runs where id=s.run_id for update;
  if r.status not in ('ATIVO','ESPERANDO') then return jsonb_build_object('ok',true,'runStatus',r.status); end if;
  select v.graph into g from public.eva_flow_versions v where v.id=r.version_id;
  n:=private.eva_flow_node(g, s.node_id); c:=coalesce(n->'config','{}'::jsonb);
  if v_status='ADIADO' then
    update public.eva_flow_runs set status='ESPERANDO', wait_kind='JANELA', locked_until=null,
      wake_at=now()+make_interval(mins => greatest(5, least(coalesce(p_retry_minutes,30), 1440))), updated_at=now() where id=r.id;
    return jsonb_build_object('ok',true,'runStatus','ESPERANDO');
  end if;
  if s.node_type='vendedor' and v_status='OK' then
    -- SLA padrão: 2 h úteis (8h às 20h).
    v_sla:=greatest(1, least(168, coalesce(nullif(c->>'sla_horas','')::numeric, 2)));
    v_vend:=nullif(coalesce(c->>'vendedor_id', p_detail->>'vendedorId'),'')::uuid;
    if v_vend is not null then
      update public.crm_leads set assigned_seller_id=v_vend where id=r.lead_id and assigned_seller_id is null;
    end if;
    perform private.eva_flow_move_stage(r.lead_id, 'COM_VENDEDOR');
    select a.owner_label, a.generates_commission, a.commission_rule into v_attr from public.eva_lead_attribution a where a.lead_id=r.lead_id;
    update public.eva_flow_runs set status='ESPERANDO', wait_kind='VENDEDOR', locked_until=null,
      wake_at=now()+interval '15 minutes',
      context=context||jsonb_build_object('wait_node', s.node_id, 'vendedor_desde', now(),
        'sla_ate', private.eva_flow_add_business_hours(now(), v_sla), 'sla_disparado', false,
        'responsavel','VENDEDOR',
        'responsavel_nome', coalesce((select p.name from public.profiles p join public.crm_leads l on l.assigned_seller_id=p.id where l.id=r.lead_id), v_attr.owner_label),
        'comissao_prevista', jsonb_build_object('gera', coalesce(v_attr.generates_commission,false), 'regra', coalesce(v_attr.commission_rule,'SEM_COMISSAO'))),
      updated_at=now() where id=r.id;
    return jsonb_build_object('ok',true,'runStatus','ESPERANDO');
  end if;
  if s.node_type='intencao' then
    -- A Edge devolve a intenção lida pelo gpt-4o-mini; fora da lista vira "outro".
    v_int:=case when p_detail->>'intencao' in ('interesse','objecao','preco','humano','sair') then p_detail->>'intencao' else 'outro' end;
    update public.eva_flow_runs set context=(context-'intencao_desde')||jsonb_build_object('ultima_intencao', v_int) where id=r.id;
    perform private.eva_flow_goto(r.id, coalesce(private.eva_flow_next(g, s.node_id, v_int),
      private.eva_flow_next(g, s.node_id, 'outro'), private.eva_flow_next(g, s.node_id)));
    return jsonb_build_object('ok',true,'intencao',v_int);
  end if;
  if s.node_type='vendedor' then
    perform private.eva_flow_goto(r.id, private.eva_flow_next(g, s.node_id, 'devolver_eva'));
    return jsonb_build_object('ok',true);
  end if;
  if s.node_type='humano' and v_status='OK' then
    update public.eva_flow_runs set context=context||jsonb_build_object('responsavel','HUMANO') where id=r.id;
  end if;
  perform private.eva_flow_goto(r.id, private.eva_flow_next(g, s.node_id));
  return jsonb_build_object('ok',true);
end $$;
revoke all on function public.eva_flow_engine_finish(uuid,text,text,jsonb,integer) from public,anon,authenticated,service_role;
grant execute on function public.eva_flow_engine_finish(uuid,text,text,jsonb,integer) to service_role;

-- Configuração de IA do agente (tela de Agentes, frente W3: private.eva_robot_runtime) para
-- process-message e para o motor. Sem configuração: gpt-4o-mini, teto de 400 tokens e voz
-- pela regra de hoje. Lê a tabela da W3 só se ela existir (independe da ordem do merge).
-- Voz por agente só com eva.agentes_voz_resposta LIGADA (nasce desligada) e voz marcada no agente.
create function public.eva_agent_runtime_config(p_empresa uuid, p_agent uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_row jsonb; v_flag boolean;
begin
  perform private.eva_flow_assert_service();
  select coalesce(
      (select o.enabled from private.eva_feature_flag_overrides o where o.empresa_id=p_empresa and o.flag_key='eva.agentes_voz_resposta'),
      (select d.enabled from private.eva_feature_flag_defaults d where d.flag_key='eva.agentes_voz_resposta'),
      false) into v_flag;
  if p_empresa is not null and p_agent is not null and pg_catalog.to_regclass('private.eva_robot_runtime') is not null then
    execute 'select to_jsonb(r) from private.eva_robot_runtime r where r.empresa_id=$1 and r.subject_key=$2'
      into v_row using p_empresa, 'agent:'||p_agent::text;
  end if;
  return jsonb_build_object(
    'configured', v_row is not null,
    'ai_model', case when v_row->>'ai_model' in ('gpt-4o-mini','gpt-4.1-mini','gpt-6-luna') then v_row->>'ai_model' else 'gpt-4o-mini' end,
    'max_tokens', greatest(50, least(1500, coalesce(nullif(v_row->>'max_tokens','')::integer, 400))),
    'voice_enabled', coalesce((v_row->>'voice_enabled')::boolean, false) and v_flag,
    'voice_flag', v_flag);
end $$;
revoke all on function public.eva_agent_runtime_config(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.eva_agent_runtime_config(uuid,uuid) to service_role;

-- Início manual pela Diretoria (gatilho "manual"). Só coloca o lead no fluxo; nenhuma mensagem
-- sai sem a flag eva.fluxos_execucao ligada e sem o agendador rodar o motor.
create function public.eva_flow_enroll_lead(p_flow uuid, p_lead uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare f public.eva_flows; v_run uuid;
begin
  select * into f from public.eva_flows where id=p_flow;
  if f.id is null then raise exception 'Fluxo não encontrado.' using errcode='P0002', hint='fluxo_nao_encontrado'; end if;
  perform private.eva_flows_assert_diretoria(f.empresa_id);
  if f.status<>'PUBLICADO' or f.kind<>'CUSTOM' then
    raise exception 'Só um fluxo novo publicado recebe leads.' using errcode='22023', hint='fluxo_nao_publicado';
  end if;
  if not exists(select 1 from public.crm_leads l where l.id=p_lead and l.empresa_id=f.empresa_id) then
    raise exception 'Contato não encontrado nesta empresa.' using errcode='42501', hint='fluxo_lead_fora';
  end if;
  v_run:=private.eva_flow_enroll(f.id, p_lead, 'manual', 'manual:'||p_lead||':'||to_char(now(),'YYYYMMDDHH24MISS'));
  return jsonb_build_object('ok', v_run is not null, 'runId', v_run,
    'motivo', case when v_run is null then 'O contato já está neste fluxo ou em outro fluxo que manda mensagem, ou o fluxo não tem início manual.' end,
    'execucaoLigada', private.eva_flow_execution_enabled(f.empresa_id), 'externalEffects', false);
end $$;
revoke all on function public.eva_flow_enroll_lead(uuid,uuid) from public,anon,service_role;
grant execute on function public.eva_flow_enroll_lead(uuid,uuid) to authenticated;

commit;
