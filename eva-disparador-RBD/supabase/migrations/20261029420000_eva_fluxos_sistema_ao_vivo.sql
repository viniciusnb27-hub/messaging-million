-- Telas: Fluxos (W4) - fluxos SISTEMA gerados da configuração REAL e contadores ao vivo.
-- (Gerado por script a partir de grafos validados com as mesmas regras da validação da W1.)
--
-- O que entra:
--  1. Os 4 fluxos kind='SISTEMA' (system_key ENTRADA, VENDA, POS_VENDA, COBRANCA) de cada empresa com
--     funil MobiMedical: Entrada de leads (12 portas, as sem integração como "Em preparação"), Venda (com o
--     nó vendedor), Pós-venda e Cobrança. O grafo é montado por private.eva_flow_system_graph a partir do que
--     já existe: etapas do funil (#886), agentes reais (eva_customer_type_agents), follow-up da N1
--     (private.eva_followup_settings), pós-consulta da N3, régua da N4 (eva_billing_dunning_settings e
--     templates) e a carência do status do cliente. Cada nó editável leva config.real com a fonte real do valor
--     (é onde a W5 grava). A sincronia private.eva_flow_system_sync é idempotente: só cria versão nova quando
--     o grafo muda.
--  2. public.eva_flow_live_counts(p_flow[, p_days]): por nó, quantos leads/clientes estão ali agora (estoque
--     por etapa do funil, "Com vendedor" por responsável), quantos passaram na janela (entradas por origem
--     real, runs de follow-up, régua, pós-consulta), há quanto tempo estão parados (mapa de calor) e, por seta,
--     a conversão (coorte: dos leads criados na janela, quantos já chegaram a cada etapa; sem base confiável a
--     conversão vem nula). Formato compatível com o da W1 (nodes, edges, runs, etapas).
--  3. Índices para responder em menos de 1 s.
--
-- Fluxo SISTEMA é ESPELHO: descreve o que já roda pelos motores atuais (followup-engine, régua,
-- eva-postconsult-engine, roteador de agentes); o executor da W1 só anda fluxo CUSTOM.
--
-- Ordem com a W1 (2026102840xxxx, roda antes): as tabelas eva_flows e eva_flow_versions só são criadas aqui se
-- a W1 ainda não existir (mesmo desenho do contrato). Se a W1 já tiver a eva_flow_live_counts(uuid), ela é
-- renomeada para eva_flow_live_counts_custom (sem EXECUTE para a API) e continua atendendo os fluxos CUSTOM.
-- Sem efeito externo: nada envia, cobra nem chama provedor.
--
-- SECURITY DEFINER (justificativa): as funções leem schema private (follow-up, régua, indicações, recibos de
-- consulta) e crm_leads de toda a empresa para somar. search_path vazio, revoke de public e anon, e a
-- autorização (Diretoria/C-Level ou service_role) é checada dentro.
begin;

-- ── 1. Tabelas do contrato (W1 é a dona; só se ainda não existirem) ──────────────────────────────
do $t$
begin
  if pg_catalog.to_regclass('public.eva_flows') is null then
    create table public.eva_flows (
      id uuid primary key default gen_random_uuid(),
      empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
      product_key text not null default 'MOBIMEDICAL' check (product_key ~ '^[A-Z0-9_]{2,40}$'),
      name text not null check (char_length(btrim(name)) between 2 and 120),
      kind text not null default 'CUSTOM' check (kind in ('SISTEMA','CUSTOM')),
      system_key text check (system_key is null or system_key ~ '^[A-Z0-9_]{2,40}$'),
      status text not null default 'RASCUNHO' check (status in ('RASCUNHO','PUBLICADO','PAUSADO')),
      current_version_id uuid,
      published_at timestamptz,
      published_by uuid references auth.users(id) on delete set null,
      created_by uuid references auth.users(id) on delete set null,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      check ((kind='SISTEMA') = (system_key is not null)),
      check (status<>'PUBLICADO' or current_version_id is not null)
    );
    create unique index eva_flows_system_key_unique on public.eva_flows(empresa_id, product_key, system_key)
      where system_key is not null;
    create index eva_flows_empresa_idx on public.eva_flows(empresa_id, status);
    create table public.eva_flow_versions (
      id uuid primary key default gen_random_uuid(),
      flow_id uuid not null references public.eva_flows(id) on delete restrict,
      empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
      version integer not null check (version >= 1),
      graph jsonb not null check (jsonb_typeof(graph)='object'),
      note text check (note is null or char_length(note) <= 500),
      created_by uuid references auth.users(id) on delete set null,
      created_at timestamptz not null default now(),
      unique (flow_id, version)
    );
    alter table public.eva_flows add constraint eva_flows_current_version_fk
      foreign key (current_version_id) references public.eva_flow_versions(id) on delete restrict;
    alter table public.eva_flows enable row level security;
    alter table public.eva_flow_versions enable row level security;
    create policy eva_patient_auth_lock on public.eva_flows as restrictive for all to authenticated
      using ((select public.eva_patient_auth_session_gate())) with check ((select public.eva_patient_auth_session_gate()));
    create policy eva_patient_auth_lock on public.eva_flow_versions as restrictive for all to authenticated
      using ((select public.eva_patient_auth_session_gate())) with check ((select public.eva_patient_auth_session_gate()));
    create policy eva_flows_service_all on public.eva_flows for all to service_role using (true) with check (true);
    create policy eva_flows_service_all on public.eva_flow_versions for all to service_role using (true) with check (true);
    revoke all on public.eva_flows, public.eva_flow_versions from public, anon, authenticated;
    grant select, insert, update on public.eva_flows, public.eva_flow_versions to service_role;
  end if;
end $t$;

-- ── 2. Índices dos contadores ────────────────────────────────────────────────────────────────────
create index if not exists eva_billing_dunning_messages_sent_idx
  on private.eva_billing_dunning_messages (empresa_id, step, sent_at) where status = 'SENT';
create index if not exists eva_finance_contracts_empresa_activated_idx
  on public.eva_finance_contracts (empresa_id, activated_at) where activated_at is not null;
create index if not exists eva_clinic_terminal_receipts_empresa_ended_idx
  on private.eva_clinic_consultation_terminal_receipts (empresa_id, ended_at) where status = 'FINISHED';
create index if not exists eva_referrals_empresa_attributed_idx
  on private.eva_referrals (empresa_id, attributed_at) where status = 'attributed';
create index if not exists crm_lead_audit_events_lead_created_idx
  on public.crm_lead_audit_events (lead_id, created_at desc);

-- ── 3. Autorização: Diretoria (usa a definição única da A1 quando existir) ───────────────────────
create or replace function private.eva_flow_is_diretoria(p_empresa uuid, p_user uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $fn$
declare v boolean;
begin
  if p_user is null then return false; end if;
  if pg_catalog.to_regprocedure('private.eva_is_diretoria(uuid,uuid)') is not null then
    execute 'select private.eva_is_diretoria($1,$2)' into v using p_empresa, p_user;
    return coalesce(v, false);
  end if;
  return coalesce(private.eva_is_c_level_owner(p_user), false);
end $fn$;
revoke all on function private.eva_flow_is_diretoria(uuid, uuid) from public, anon, authenticated, service_role;

-- Agentes reais: o do tipo "novo" (venda) e o do tipo "cliente ativo" (atendimento).
create or replace function private.eva_flow_agents(p_empresa uuid)
returns table (venda uuid, suporte uuid) language plpgsql stable security definer set search_path = '' as $fn$
declare v_venda uuid; v_suporte uuid;
begin
  select coalesce(
    (select t.agent_id from private.eva_customer_type_agents t where t.empresa_id = p_empresa and t.customer_type = 'novo'),
    (select x.id from public.agents x where x.empresa_id = p_empresa and x.type::text = 'receptive' order by x.created_at limit 1))
    into v_venda;
  select coalesce(
    (select t.agent_id from private.eva_customer_type_agents t where t.empresa_id = p_empresa and t.customer_type = 'cliente_ativo'),
    v_venda) into v_suporte;
  return query select v_venda, v_suporte;
end $fn$;
revoke all on function private.eva_flow_agents(uuid) from public, anon, authenticated, service_role;

-- Porta de entrada pela origem real (mesma regra nos contadores e na lista de clientes do nó).
create or replace function private.eva_flow_porta(p_campanha boolean, p_channel text, p_utm text, p_email boolean)
returns text language sql immutable set search_path = '' as $fn$
  select case
    when p_campanha then 'disparo'
    when p_channel = 'ANUNCIO_META' then 'lead_ads'
    when p_channel = 'ANUNCIO_GOOGLE' then 'google_ads'
    when p_channel in ('SITE','LANDING') then 'site'
    when p_channel = 'REDES' and lower(coalesce(p_utm,'')) ~ '(instagram|^ig$)' then 'instagram'
    when p_channel = 'REDES' and lower(coalesce(p_utm,'')) ~ '(facebook|^fb$)' then 'facebook'
    when p_channel = 'REDES' then 'redes_outras'
    when p_channel = 'INDICACAO' then 'indicacao'
    when p_channel = 'IMPORTACAO_LSX' then 'importacao'
    when p_channel in ('REVENDA','FRANQUIA') then 'revenda'
    when p_channel = 'VENDEDOR' then 'vendedor'
    when coalesce(p_email, false) then 'email'
    when p_channel = 'WHATSAPP' then 'whatsapp'
    else 'sem_origem' end
$fn$;
revoke all on function private.eva_flow_porta(boolean, text, text, boolean) from public, anon, authenticated, service_role;

-- ── 4. Contadores: uma passada por empresa e janela ──────────────────────────────────────────────
-- Devolve { chave: { agora?, periodo?, coorte?, parado_h?, parados24h?, ... } }. Chaves:
--   entrada:<porta>|entrada:total       periodo (leads criados na janela, origem real)
--   etapa:<FUNNEL_KEY>                  agora (estoque), coorte (chegaram à etapa), parado_h, parados24h
--   bloco:<BLOCO>, rota:*               agora / periodo
--   com_vendedor, venda_com_eva         agora (+ por_responsavel, sla_estourado, parados24h)
--   followup:<tipo>:<passo>             periodo (enviados), agora (reservados), pulados
--   consulta:*, pos:*, satisfacao:*, indicacao:*   N3
--   cobranca:<PASSO>, cobranca:parcelas_atraso, pagamento:ativacoes   N4
create or replace function private.eva_flow_metrics(p_empresa uuid, p_days integer)
returns jsonb language plpgsql stable security definer set search_path = '' as $fn$
declare
  v_since timestamptz := pg_catalog.now() - pg_catalog.make_interval(days => p_days);
  v jsonb;
  v_st jsonb;
  v_sets constant jsonb := jsonb_build_object(
    'NOVO_LEAD', jsonb_build_array('NOVO_LEAD','EM_CONTATO','COM_VENDEDOR','QUALIFICADO','PROPOSTA','DEGUSTACAO','AGUARDANDO_PAGAMENTO','CLIENTE_ATIVO','CORTESIA','EM_ATRASO','SUSPENSO','CANCELADO','PERDIDO'),
    'EM_CONTATO', jsonb_build_array('EM_CONTATO','COM_VENDEDOR','QUALIFICADO','PROPOSTA','DEGUSTACAO','AGUARDANDO_PAGAMENTO','CLIENTE_ATIVO','CORTESIA','EM_ATRASO','SUSPENSO','CANCELADO'),
    'COM_VENDEDOR', jsonb_build_array('COM_VENDEDOR','QUALIFICADO','PROPOSTA','DEGUSTACAO','AGUARDANDO_PAGAMENTO','CLIENTE_ATIVO','CORTESIA','EM_ATRASO','SUSPENSO','CANCELADO'),
    'QUALIFICADO', jsonb_build_array('QUALIFICADO','PROPOSTA','DEGUSTACAO','AGUARDANDO_PAGAMENTO','CLIENTE_ATIVO','CORTESIA','EM_ATRASO','SUSPENSO','CANCELADO'),
    'PROPOSTA', jsonb_build_array('PROPOSTA','AGUARDANDO_PAGAMENTO','CLIENTE_ATIVO','EM_ATRASO','SUSPENSO','CANCELADO'),
    'DEGUSTACAO', jsonb_build_array('DEGUSTACAO'),
    'AGUARDANDO_PAGAMENTO', jsonb_build_array('AGUARDANDO_PAGAMENTO','CLIENTE_ATIVO','EM_ATRASO','SUSPENSO','CANCELADO'),
    'CLIENTE_ATIVO', jsonb_build_array('CLIENTE_ATIVO','EM_ATRASO','SUSPENSO','CANCELADO'),
    'CORTESIA', jsonb_build_array('CORTESIA'),
    'EM_ATRASO', jsonb_build_array('EM_ATRASO','SUSPENSO','CANCELADO'),
    'SUSPENSO', jsonb_build_array('SUSPENSO','CANCELADO'),
    'CANCELADO', jsonb_build_array('CANCELADO'),
    'PERDIDO', jsonb_build_array('PERDIDO'));
  r record;
  v_com integer; v_eva integer; v_sla integer; v_p24 integer; v_ph numeric; v_resp jsonb;
begin
  -- Zeros verdadeiros: chave sem linha na janela é 0, não "sem dado".
  select coalesce(jsonb_object_agg(k, jsonb_build_object('periodo', 0)), '{}'::jsonb) into v
    from unnest(array['entrada:disparo','entrada:whatsapp','entrada:instagram','entrada:facebook','entrada:lead_ads',
      'entrada:google_ads','entrada:site','entrada:indicacao','entrada:importacao','entrada:revenda','entrada:vendedor',
      'entrada:email','entrada:redes_outras','entrada:sem_origem']) k;
  v := v || (select jsonb_object_agg(k, jsonb_build_object('periodo', 0, 'agora', 0, 'pulados', 0))
    from unnest(array['followup:lead_no_reply:1','followup:lead_no_reply:2','followup:lead_no_reply:3',
      'followup:proposal_pending:1','followup:proposal_pending:2','followup:signup_incomplete:1',
      'followup:payment_abandoned:1','cobranca:D_MINUS_3','cobranca:D0','cobranca:D_PLUS_1','cobranca:D_PLUS_3',
      'cobranca:PRE_SUSPENSION']) k);

  -- Etapas do funil: estoque agora, leads criados na janela e tempo parado (só onde "parado" faz sentido).
  select coalesce(jsonb_object_agg(x.k, jsonb_build_object('agora', x.agora, 'cn', x.cn, 'bloco', x.b, 'ph', x.ph, 'p24', x.p24)), '{}'::jsonb)
    into v_st
  from (
    select s.funnel_key k, s.funnel_block b,
           count(l.id)::integer agora,
           (count(l.id) filter (where l.created_at >= v_since))::integer cn,
           coalesce(round((avg(h.horas))::numeric, 1), 0) ph,
           (count(*) filter (where h.horas > 24))::integer p24
      from public.pipeline_stages s
      join public.pipelines p on p.id = s.pipeline_id and p.archived_at is null
      left join public.crm_leads l on l.stage_id = s.id and l.lifecycle_status is distinct from 'archived'
      left join lateral (
        select case when s.funnel_block = 'VENDA' or s.funnel_key in ('EM_ATRASO','SUSPENSO') then
          extract(epoch from (pg_catalog.now() - coalesce(
            (select max(e.created_at) from public.crm_lead_audit_events e
              where e.lead_id = l.id and coalesce(e.metadata->>'to_stage_id', e.metadata->>'stage_id') = l.stage_id::text),
            l.created_at))) / 3600.0 end horas) h on true
     where s.empresa_id = p_empresa and s.funnel_key is not null
     group by s.funnel_key, s.funnel_block
  ) x;

  for r in select key k, value val from jsonb_each(v_st) loop
    v := v || jsonb_build_object('etapa:' || r.k, jsonb_build_object(
      'agora', (r.val->>'agora')::integer,
      'coorte', (select coalesce(sum((v_st->m->>'cn')::integer), 0)::integer
                   from jsonb_array_elements_text(v_sets->r.k) m where jsonb_exists(v_st, m)),
      'parado_h', (r.val->>'ph')::numeric, 'parados24h', (r.val->>'p24')::integer));
  end loop;

  for r in select t.b, sum(t.agora)::integer agora, sum(t.cn)::integer cn
             from (select (value->>'bloco') b, (value->>'agora')::integer agora, (value->>'cn')::integer cn
                     from jsonb_each(v_st)) t group by t.b loop
    v := v || jsonb_build_object('bloco:' || r.b, jsonb_build_object('agora', r.agora, 'periodo', r.cn));
  end loop;
  v := v || jsonb_build_object(
    'rota:cliente', jsonb_build_object('periodo', coalesce((v->'bloco:CLIENTES'->>'periodo')::integer, 0)),
    'rota:venda', jsonb_build_object('periodo', coalesce((v->'bloco:VENDA'->>'periodo')::integer, 0)),
    'rota:encerrado', jsonb_build_object('periodo', coalesce((v->'bloco:ENCERRADOS'->>'periodo')::integer, 0)));

  -- "Com vendedor": leads do bloco Venda com responsável humano (a Eva cuida do resto).
  select (count(*) filter (where h.humano))::integer,
         (count(*) filter (where not h.humano))::integer,
         (count(*) filter (where l.routing_status = 'overdue'))::integer,
         (count(*) filter (where h.humano and x.horas > 24))::integer,
         coalesce(round((avg(x.horas) filter (where h.humano))::numeric, 1), 0)
    into v_com, v_eva, v_sla, v_p24, v_ph
    from public.pipeline_stages s
    join public.pipelines p on p.id = s.pipeline_id and p.archived_at is null
    join public.crm_leads l on l.stage_id = s.id and l.lifecycle_status is distinct from 'archived'
    cross join lateral (select (l.assigned_seller_id is not null or coalesce(l.operational_owner, 'EVA') in ('USER','TEAM')) humano) h
    cross join lateral (select extract(epoch from (pg_catalog.now() - coalesce(
        (select max(e.created_at) from public.crm_lead_audit_events e
          where e.lead_id = l.id and coalesce(e.metadata->>'to_stage_id', e.metadata->>'stage_id') = l.stage_id::text),
        l.created_at))) / 3600.0 horas) x
   where s.empresa_id = p_empresa and s.funnel_block = 'VENDA';
  select coalesce(jsonb_agg(jsonb_build_object('responsavel', t.nome, 'quantidade', t.n) order by t.n desc), '[]'::jsonb)
    into v_resp
    from (
      select coalesce(nullif(btrim(pr.name), ''), 'Equipe') nome, count(*)::integer n
        from public.pipeline_stages s
        join public.pipelines p on p.id = s.pipeline_id and p.archived_at is null
        join public.crm_leads l on l.stage_id = s.id and l.lifecycle_status is distinct from 'archived'
        left join public.profiles pr on pr.id = l.assigned_seller_id
       where s.empresa_id = p_empresa and s.funnel_block = 'VENDA'
         and (l.assigned_seller_id is not null or l.operational_owner in ('USER','TEAM'))
       group by 1 order by 2 desc limit 20) t;
  v := v || jsonb_build_object(
    'com_vendedor', jsonb_build_object('agora', coalesce(v_com, 0), 'sla_estourado', coalesce(v_sla, 0),
      'parado_h', coalesce(v_ph, 0), 'parados24h', coalesce(v_p24, 0), 'por_responsavel', v_resp),
    'venda_com_eva', jsonb_build_object('agora', coalesce(v_eva, 0)),
    'rota:vendedor', jsonb_build_object('periodo', (
      select count(*)::integer
        from public.pipeline_stages s
        join public.pipelines p on p.id = s.pipeline_id and p.archived_at is null
        join public.crm_leads l on l.stage_id = s.id and l.lifecycle_status is distinct from 'archived'
       where s.empresa_id = p_empresa and s.funnel_block = 'VENDA' and l.created_at >= v_since
         and (l.assigned_seller_id is not null or l.operational_owner in ('USER','TEAM'))
    )));

  -- Portas de entrada: origem real (eva_lead_attribution, derivada de crm_lead_origins) dos leads criados na janela.
  for r in
    select e.porta, count(*)::integer n
      from (
        select private.eva_flow_porta(c.campaign_id is not null, a.channel, a.utm_source,
                 exists (select 1 from public.crm_lead_origins o where o.lead_id = l.id and o.source ~* 'e-?mail')) porta
          from public.crm_leads l
          left join public.eva_lead_attribution a on a.lead_id = l.id
          left join public.conversations c on c.id = l.conversation_id
         where l.empresa_id = p_empresa and l.created_at >= v_since
           and l.lifecycle_status is distinct from 'archived'
      ) e group by e.porta
  loop
    v := v || jsonb_build_object('entrada:' || r.porta, jsonb_build_object('periodo', r.n));
  end loop;
  v := v || jsonb_build_object('entrada:total', jsonb_build_object('periodo', (
    select coalesce(sum((value->>'periodo')::integer), 0)::integer from jsonb_each(v) where key like 'entrada:%')));

  -- Follow-up da N1: runs (toques) por tipo e passo.
  for r in
    select t.touch_kind k, t.step_no s,
           (count(*) filter (where t.status = 'SENT'))::integer enviados,
           (count(*) filter (where t.status in ('CLAIMED')))::integer reservados,
           (count(*) filter (where t.status in ('SKIPPED','FAILED')))::integer pulados
      from private.eva_followup_touches t
     where t.empresa_id = p_empresa and t.created_at >= v_since
     group by t.touch_kind, t.step_no
  loop
    v := v || jsonb_build_object('followup:' || r.k || ':' || r.s, jsonb_build_object(
      'periodo', r.enviados, 'agora', r.reservados, 'pulados', r.pulados));
  end loop;

  -- Pós-consulta da N3.
  v := v || jsonb_build_object(
    'consulta:concluida', jsonb_build_object('periodo', (
      select count(*)::integer from private.eva_clinic_consultation_terminal_receipts rc
       where rc.empresa_id = p_empresa and rc.status = 'FINISHED' and rc.ended_at >= v_since)),
    'pos:pesquisa_enviada', jsonb_build_object('periodo', (
      select count(*)::integer from private.eva_postconsult_touches t
       where t.empresa_id = p_empresa and t.kind = 'satisfaction_survey' and t.status = 'SENT' and t.created_at >= v_since)),
    'pos:indicacao_pedida', jsonb_build_object('periodo', (
      select count(*)::integer from private.eva_postconsult_touches t
       where t.empresa_id = p_empresa and t.kind = 'referral_request' and t.status = 'SENT' and t.created_at >= v_since)),
    'satisfacao:respostas', jsonb_build_object('periodo', (
      select count(*)::integer from public.eva_satisfaction_responses s
       where s.empresa_id = p_empresa and s.answered_at >= v_since)),
    'satisfacao:nota_baixa', jsonb_build_object('periodo', (
      select count(*)::integer from public.eva_satisfaction_responses s
       where s.empresa_id = p_empresa and s.low and s.answered_at >= v_since),
      'agora', (select count(*)::integer from public.eva_satisfaction_responses s
       where s.empresa_id = p_empresa and s.alert_status = 'open'),
      'parados24h', (select count(*)::integer from public.eva_satisfaction_responses s
       where s.empresa_id = p_empresa and s.alert_status = 'open' and s.answered_at < pg_catalog.now() - interval '24 hours')),
    'indicacao:atribuida', jsonb_build_object('periodo', (
      select count(*)::integer from private.eva_referrals f
       where f.empresa_id = p_empresa and f.status = 'attributed' and f.attributed_at >= v_since)));

  -- Régua da N4.
  for r in
    select m.step k,
           (count(*) filter (where m.status = 'SENT' and m.sent_at >= v_since))::integer enviados,
           (count(*) filter (where m.status in ('PLANNED','CLAIMED')))::integer planejados,
           (count(*) filter (where m.status in ('PLANNED','CLAIMED') and m.scheduled_for < current_date))::integer atrasados,
           (count(*) filter (where m.status in ('SKIPPED','FAILED','CANCELLED') and m.updated_at >= v_since))::integer pulados
      from private.eva_billing_dunning_messages m
     where m.empresa_id = p_empresa
       and (m.status in ('PLANNED','CLAIMED') or m.updated_at >= v_since or m.sent_at >= v_since)
     group by m.step
  loop
    v := v || jsonb_build_object('cobranca:' || r.k, jsonb_build_object(
      'periodo', r.enviados, 'agora', r.planejados, 'pulados', r.pulados, 'parados24h', r.atrasados));
  end loop;
  v := v || jsonb_build_object(
    'cobranca:parcelas_atraso', jsonb_build_object('agora', (
      select count(*)::integer from public.eva_finance_installments i
       where i.empresa_id = p_empresa and i.status in ('pending','overdue','partial') and i.due_date < current_date)),
    'pagamento:ativacoes', jsonb_build_object('periodo', (
      select count(*)::integer from public.eva_finance_contracts c
       where c.empresa_id = p_empresa and c.activated_at >= v_since)));
  return v;
end $fn$;
revoke all on function private.eva_flow_metrics(uuid, integer) from public, anon, authenticated, service_role;

-- ── 5. Grafos SISTEMA a partir da configuração real ──────────────────────────────────────────────
-- p_flow: ENTRADA | VENDA | POS_VENDA | COBRANCA. Os grafos vêm com fichas "@@NOME@@" trocadas aqui.
create or replace function private.eva_flow_system_graph(p_empresa uuid, p_flow text)
returns jsonb language plpgsql stable security definer set search_path = '' as $fn$
declare
  f jsonb; d jsonb; r record; v_txt text; v_tok jsonb;
  v_lead integer[]; v_prop integer[]; v_pay integer; v_enabled boolean; v_start integer; v_end integer;
  v_susp integer; v_aviso integer; v_graca integer; v_ag record;
begin
  select to_jsonb(s) into f from private.eva_followup_settings s where s.empresa_id = p_empresa;
  v_lead := case when f is null then '{60,1440,4320}'::integer[]
    else array(select x::integer from jsonb_array_elements_text(f->'lead_steps_minutes') x) end;
  v_prop := case when f is null then '{1440,4320}'::integer[]
    else array(select x::integer from jsonb_array_elements_text(f->'proposal_steps_minutes') x) end;
  v_pay := coalesce((f->>'payment_delay_minutes')::integer, 30);
  v_enabled := coalesce((f->>'enabled')::boolean, false);
  v_start := coalesce(nullif(split_part(f->>'business_start', ':', 1), '')::integer, 9);
  v_end := coalesce(nullif(split_part(f->>'business_end', ':', 1), '')::integer, 19);
  d := to_jsonb(private.eva_billing_settings_for(p_empresa));
  v_susp := coalesce((d->>'suspend_after_days')::integer, 10);
  v_aviso := coalesce((d->>'warn_days_before')::integer, 1);
  v_graca := private.eva_client_status_grace_days(p_empresa);
  select * into v_ag from private.eva_flow_agents(p_empresa);

  v_tok := jsonb_build_object(
    'AG_VENDA', to_jsonb(v_ag.venda), 'AG_SUPORTE', to_jsonb(v_ag.suporte),
    'LEAD1_MIN', coalesce(v_lead[1], 60), 'LEAD2_MIN', coalesce(v_lead[2], 1440), 'LEAD3_MIN', coalesce(v_lead[3], 4320),
    'LEAD1_H', least(720, greatest(0.02, round(coalesce(v_lead[1], 60) / 60.0, 2))),
    'LEAD2_H', least(720, greatest(0.02, round(coalesce(v_lead[2], 1440) / 60.0, 2))),
    'LEAD3_H', least(720, greatest(0.02, round(coalesce(v_lead[3], 4320) / 60.0, 2))),
    'PROP1_MIN', coalesce(v_prop[1], 1440), 'PROP2_MIN', coalesce(v_prop[2], 4320),
    'PROP1_H', least(720, greatest(0.02, round(coalesce(v_prop[1], 1440) / 60.0, 2))),
    'PROP2_H', least(720, greatest(0.02, round(coalesce(v_prop[2], 4320) / 60.0, 2))),
    'PAY_MIN', v_pay, 'PAY_H', least(720, greatest(0.02, round(v_pay / 60.0, 2))),
    'FOLLOW_ON', v_enabled, 'BIZ_START', v_start, 'BIZ_END', v_end,
    'DISC1', coalesce((d->>'d_plus_1_discount_bps')::integer, 0), 'DISC3', coalesce((d->>'d_plus_3_discount_bps')::integer, 500),
    'SUSP_D', v_susp, 'WARN_D', greatest(1, v_aviso), 'GRACA_D', v_graca,
    'ATR_D', least(90, greatest(1, v_susp - greatest(v_aviso, 0) - 3)));
  for r in select s.template_key k,
             (select t.body from private.eva_billing_message_templates t
               where t.template_key = s.template_key and (t.empresa_id = p_empresa or t.empresa_id is null)
               order by t.empresa_id nulls last limit 1) body
             from (select unnest(array['dunning.D_MINUS_3','dunning.D0','dunning.D_PLUS_1','dunning.D_PLUS_3','dunning.PRE_SUSPENSION']) template_key) s loop
    v_tok := v_tok || jsonb_build_object('TX_' || substr(r.k, 9), to_jsonb(left(coalesce(r.body, ''), 1000)));
  end loop;

  v_txt := case p_flow
    when 'ENTRADA' then $g${"nodes":[{"id":"in_disparo","type":"gatilho","label":"Disparo (campanha)","position":{"x":0,"y":0},"config":{"event":"entrada_disparo","params":{},"entrada":"disparo","integracao":"ATIVA","lane":"ENTRADA","live":{"key":"entrada:disparo"},"fonte":"conversations.campaign_id"}},{"id":"in_whatsapp","type":"gatilho","label":"Mensagem recebida nos chips","position":{"x":0,"y":130},"config":{"event":"entrada_whatsapp","params":{},"entrada":"whatsapp","integracao":"ATIVA","lane":"ENTRADA","live":{"key":"entrada:whatsapp"},"fonte":"uazapi-webhook / WHATSAPP"}},{"id":"in_instagram","type":"gatilho","label":"Instagram (DM e comentário)","position":{"x":0,"y":260},"config":{"event":"entrada_instagram","params":{},"entrada":"instagram","integracao":"EM_PREPARACAO","estado":"EM_PREPARACAO","lane":"ENTRADA","live":{"key":"entrada:instagram"},"fonte":"sem integração de mensagens do Instagram"}},{"id":"in_facebook","type":"gatilho","label":"Facebook (Messenger e comentário)","position":{"x":0,"y":390},"config":{"event":"entrada_facebook","params":{},"entrada":"facebook","integracao":"EM_PREPARACAO","estado":"EM_PREPARACAO","lane":"ENTRADA","live":{"key":"entrada:facebook"},"fonte":"sem integração de mensagens do Facebook"}},{"id":"in_lead_ads","type":"gatilho","label":"Meta Lead Ads (formulário)","position":{"x":0,"y":520},"config":{"event":"entrada_lead_ads","params":{},"entrada":"lead_ads","integracao":"ATIVA","lane":"ENTRADA","live":{"key":"entrada:lead_ads"},"fonte":"meta-leads-webhook / ANUNCIO_META"}},{"id":"in_google_ads","type":"gatilho","label":"Google Ads","position":{"x":0,"y":650},"config":{"event":"entrada_google_ads","params":{},"entrada":"google_ads","integracao":"ATIVA","lane":"ENTRADA","live":{"key":"entrada:google_ads"},"fonte":"lead-intake com gclid / ANUNCIO_GOOGLE"}},{"id":"in_site","type":"gatilho","label":"Site, landing e WhatsApp com UTM","position":{"x":0,"y":780},"config":{"event":"entrada_site","params":{},"entrada":"site","integracao":"ATIVA","lane":"ENTRADA","live":{"key":"entrada:site"},"fonte":"lead-intake / SITE e LANDING"}},{"id":"in_indicacao","type":"gatilho","label":"Indicação (código IND)","position":{"x":0,"y":910},"config":{"event":"entrada_indicacao","params":{},"entrada":"indicacao","integracao":"ATIVA","lane":"ENTRADA","live":{"key":"entrada:indicacao"},"fonte":"N3 eva_referrals / INDICACAO"}},{"id":"in_importacao","type":"gatilho","label":"Importação (LSX ou Base de Leads)","position":{"x":0,"y":1040},"config":{"event":"entrada_importacao","params":{},"entrada":"importacao","integracao":"ATIVA","lane":"ENTRADA","live":{"key":"entrada:importacao"},"fonte":"IMPORTACAO_LSX"}},{"id":"in_revenda","type":"gatilho","label":"Revenda ou franquia","position":{"x":0,"y":1170},"config":{"event":"entrada_revenda","params":{},"entrada":"revenda","integracao":"ATIVA","lane":"ENTRADA","live":{"key":"entrada:revenda"},"fonte":"REVENDA e FRANQUIA"}},{"id":"in_vendedor","type":"gatilho","label":"Vendedor (cadastro manual)","position":{"x":0,"y":1300},"config":{"event":"entrada_vendedor","params":{},"entrada":"vendedor","integracao":"ATIVA","lane":"ENTRADA","live":{"key":"entrada:vendedor"},"fonte":"VENDEDOR"}},{"id":"in_email","type":"gatilho","label":"E-mail","position":{"x":0,"y":1430},"config":{"event":"entrada_email","params":{},"entrada":"email","integracao":"EM_PREPARACAO","estado":"EM_PREPARACAO","lane":"ENTRADA","live":{"key":"entrada:email"},"fonte":"sem entrada de lead por e-mail"}},{"id":"rot","type":"agente","label":"Roteamento da Eva","position":{"x":280,"y":0},"config":{"agent_id":"@@AG_VENDA@@","objetivo":"Reconhecer lead novo ou existente, produto, e decidir venda, atendimento ou vendedor.","lane":"ENTRADA","live":{"key":"entrada:total"},"real":{"fonte":"private.eva_customer_type_agents","campo":"agent_id","tipo":"novo"}}},{"id":"rot_cliente","type":"condicao","label":"Já é cliente?","position":{"x":560,"y":0},"config":{"campo":"status_cliente","operador":"diferente","valor":"OPORTUNIDADE","lane":"ENTRADA"}},{"id":"rot_atend","type":"agente","label":"Atendimento (cliente existente)","position":{"x":840,"y":0},"config":{"agent_id":"@@AG_SUPORTE@@","objetivo":"Atender quem já é cliente.","lane":"CLIENTES","live":{"key":"rota:cliente"},"real":{"fonte":"private.eva_customer_type_agents","campo":"agent_id","tipo":"cliente_ativo"}}},{"id":"rot_vidas","type":"condicao","label":"B2B com 5 ou mais vidas?","position":{"x":840,"y":130},"config":{"campo":"vidas","operador":"maior_igual","valor":5,"lane":"ENTRADA"}},{"id":"rot_vendedor","type":"vendedor","label":"Vendedor (B2B 5+, pediu humano, revenda)","position":{"x":1120,"y":0},"config":{"criterios":[{"tipo":"b2b_vidas","valor":5},{"tipo":"pediu_humano"},{"tipo":"revenda"}],"sla_horas":2,"sla_destino":"eva","lane":"VENDA","live":{"key":"rota:vendedor"}}},{"id":"rot_venda","type":"agente","label":"Venda (Eva)","position":{"x":1120,"y":130},"config":{"agent_id":"@@AG_VENDA@@","objetivo":"Qualificar e propor ao lead novo.","lane":"VENDA","live":{"key":"rota:venda"}}},{"id":"fim_atend","type":"fim","label":"Segue no Atendimento","position":{"x":1120,"y":260},"config":{"resultado":"concluido","lane":"CLIENTES"}},{"id":"fim_venda","type":"fim","label":"Segue para o fluxo Venda","position":{"x":1400,"y":0},"config":{"resultado":"concluido","lane":"VENDA"}},{"id":"fim_perdido","type":"fim","label":"Encerrado ou perdido","position":{"x":1400,"y":130},"config":{"resultado":"perdido","lane":"ENCERRADOS","live":{"key":"rota:encerrado"}}}],"edges":[{"id":"e_in_disparo_rot","source":"in_disparo","target":"rot"},{"id":"e_in_whatsapp_rot","source":"in_whatsapp","target":"rot"},{"id":"e_in_instagram_rot","source":"in_instagram","target":"rot"},{"id":"e_in_facebook_rot","source":"in_facebook","target":"rot"},{"id":"e_in_lead_ads_rot","source":"in_lead_ads","target":"rot"},{"id":"e_in_google_ads_rot","source":"in_google_ads","target":"rot"},{"id":"e_in_site_rot","source":"in_site","target":"rot"},{"id":"e_in_indicacao_rot","source":"in_indicacao","target":"rot"},{"id":"e_in_importacao_rot","source":"in_importacao","target":"rot"},{"id":"e_in_revenda_rot","source":"in_revenda","target":"rot"},{"id":"e_in_vendedor_rot","source":"in_vendedor","target":"rot"},{"id":"e_in_email_rot","source":"in_email","target":"rot"},{"id":"e_rot_rot_cliente","source":"rot","target":"rot_cliente"},{"id":"e_rot_cliente_rot_atend_sim","source":"rot_cliente","target":"rot_atend","condition":"sim"},{"id":"e_rot_cliente_rot_vidas_nao","source":"rot_cliente","target":"rot_vidas","condition":"nao"},{"id":"e_rot_atend_fim_atend","source":"rot_atend","target":"fim_atend"},{"id":"e_rot_vidas_rot_vendedor_sim","source":"rot_vidas","target":"rot_vendedor","condition":"sim"},{"id":"e_rot_vidas_rot_venda_nao","source":"rot_vidas","target":"rot_venda","condition":"nao"},{"id":"e_rot_vendedor_fim_venda_propostaenviada","source":"rot_vendedor","target":"fim_venda","condition":"proposta_enviada"},{"id":"e_rot_vendedor_fim_perdido_perdido","source":"rot_vendedor","target":"fim_perdido","condition":"perdido"},{"id":"e_rot_vendedor_rot_venda_devolvereva","source":"rot_vendedor","target":"rot_venda","condition":"devolver_eva"},{"id":"e_rot_vendedor_rot_venda_sla","source":"rot_vendedor","target":"rot_venda","condition":"sla"},{"id":"e_rot_vendedor_rot_venda_naoelegivel","source":"rot_vendedor","target":"rot_venda","condition":"nao_elegivel"},{"id":"e_rot_venda_fim_venda","source":"rot_venda","target":"fim_venda"}],"lanes":[{"id":"ENTRADA","label":"Entrada","block":"ENTRADA"},{"id":"VENDA","label":"Venda","block":"VENDA"},{"id":"CLIENTES","label":"Cliente","block":"CLIENTES"},{"id":"COBRANCA","label":"Cobrança","block":"COBRANCA"},{"id":"ENCERRADOS","label":"Encerrado","block":"ENCERRADOS"}],"meta":{"origem":"configuracao_real","espelho":true,"fluxo":"ENTRADA","execucao":"motores_atuais","followup_ligado":"@@FOLLOW_ON@@"}}$g$
    when 'VENDA' then $g${"nodes":[{"id":"v_gat","type":"gatilho","label":"Lead novo (veja Entrada de leads)","position":{"x":0,"y":0},"config":{"event":"lead_novo","params":{},"lane":"ENTRADA","live":{"key":"entrada:total"}}},{"id":"v_nov","type":"etapa_crm","label":"Novo lead","position":{"x":280,"y":0},"config":{"funnel_key":"NOVO_LEAD","lane":"VENDA","live":{"key":"etapa:NOVO_LEAD"}}},{"id":"v_ag","type":"agente","label":"Agente de venda","position":{"x":560,"y":0},"config":{"agent_id":"@@AG_VENDA@@","objetivo":"Qualificar o lead e montar a proposta.","lane":"VENDA","live":{"key":"venda_com_eva"},"real":{"fonte":"private.eva_customer_type_agents","campo":"agent_id","tipo":"novo","prompt":"public.agents.prompt_compiled"}}},{"id":"v_resp","type":"condicao","label":"Respondeu?","position":{"x":840,"y":0},"config":{"campo":"respondeu","operador":"igual","valor":true,"lane":"VENDA"}},{"id":"v_con","type":"etapa_crm","label":"Em contato","position":{"x":1120,"y":0},"config":{"funnel_key":"EM_CONTATO","lane":"VENDA","live":{"key":"etapa:EM_CONTATO"}}},{"id":"v_qual","type":"etapa_crm","label":"Qualificado","position":{"x":1400,"y":0},"config":{"funnel_key":"QUALIFICADO","lane":"VENDA","live":{"key":"etapa:QUALIFICADO"}}},{"id":"v_vend","type":"vendedor","label":"Com vendedor","position":{"x":1680,"y":0},"config":{"criterios":[{"tipo":"b2b_vidas","valor":5},{"tipo":"pediu_humano"},{"tipo":"objecao_voltas","valor":3},{"tipo":"valor_alto"},{"tipo":"proposta_parada_horas","valor":"@@PROP1_H@@"},{"tipo":"revenda"}],"sla_horas":2,"sla_destino":"eva","regra":"O vendedor só pré-monta a proposta; o cliente paga no portal.","mostra":["responsavel","tempo_na_etapa","comissao_prevista"],"lane":"VENDA","live":{"key":"com_vendedor"},"real":{"fonte":"public.crm_leads","campos":["assigned_seller_id","operational_owner","routing_status"],"proposta_parada_minutos":"@@PROP1_MIN@@","fonte_proposta":"private.eva_followup_settings.proposal_steps_minutes","sla":"sem fonte real; valor sugerido, editável"}}},{"id":"v_w1","type":"espera","label":"Espera sem resposta (passo 1)","position":{"x":1120,"y":130},"config":{"horas":"@@LEAD1_H@@","lane":"VENDA","real":{"fonte":"private.eva_followup_settings","campo":"lead_steps_minutes","indice":1,"minutos":"@@LEAD1_MIN@@","motor_ligado":"@@FOLLOW_ON@@","janela":{"inicio_h":"@@BIZ_START@@","fim_h":"@@BIZ_END@@"}}}},{"id":"v_m1","type":"mensagem","label":"Follow-up 1","position":{"x":1400,"y":130},"config":{"template_key":"followup:lead_no_reply:1","canal":"whatsapp","voz":false,"lane":"VENDA","live":{"key":"followup:lead_no_reply:1"},"real":{"fonte":"private.eva_followup_templates","touch_kind":"lead_no_reply","step_no":1}}},{"id":"v_w2","type":"espera","label":"Espera sem resposta (passo 2)","position":{"x":1680,"y":130},"config":{"horas":"@@LEAD2_H@@","lane":"VENDA","real":{"fonte":"private.eva_followup_settings","campo":"lead_steps_minutes","indice":2,"minutos":"@@LEAD2_MIN@@"}}},{"id":"v_m2","type":"mensagem","label":"Follow-up 2","position":{"x":1960,"y":0},"config":{"template_key":"followup:lead_no_reply:2","canal":"whatsapp","voz":false,"lane":"VENDA","live":{"key":"followup:lead_no_reply:2"},"real":{"fonte":"private.eva_followup_templates","touch_kind":"lead_no_reply","step_no":2}}},{"id":"v_w3","type":"espera","label":"Espera sem resposta (passo 3)","position":{"x":2240,"y":0},"config":{"horas":"@@LEAD3_H@@","lane":"VENDA","real":{"fonte":"private.eva_followup_settings","campo":"lead_steps_minutes","indice":3,"minutos":"@@LEAD3_MIN@@"}}},{"id":"v_m3","type":"mensagem","label":"Follow-up 3 (deixa a conversa aberta)","position":{"x":2520,"y":0},"config":{"template_key":"followup:lead_no_reply:3","canal":"whatsapp","voz":false,"lane":"VENDA","live":{"key":"followup:lead_no_reply:3"},"real":{"fonte":"private.eva_followup_templates","touch_kind":"lead_no_reply","step_no":3}}},{"id":"v_fim_aberta","type":"fim","label":"Conversa fica aberta","position":{"x":2800,"y":0},"config":{"resultado":"concluido","lane":"VENDA"}},{"id":"v_prop","type":"etapa_crm","label":"Proposta enviada","position":{"x":1960,"y":130},"config":{"funnel_key":"PROPOSTA","lane":"VENDA","live":{"key":"etapa:PROPOSTA"}}},{"id":"v_link","type":"financeiro","label":"Gerar link de pagamento","position":{"x":2240,"y":130},"config":{"acao":"gerar_link_pagamento","lane":"VENDA"}},{"id":"v_pago","type":"condicao","label":"Pagou? (Aguardando pagamento)","position":{"x":2520,"y":130},"config":{"campo":"pagou","operador":"igual","valor":true,"lane":"VENDA","live":{"key":"etapa:AGUARDANDO_PAGAMENTO"}}},{"id":"v_boas","type":"mensagem","label":"Ativa na LSX e dá boas-vindas","position":{"x":2800,"y":130},"config":{"texto":"Oi, {{nome}}! Seu plano MobiMedical já está ativo. Qualquer dúvida é só responder aqui.","canal":"whatsapp","voz":false,"lane":"CLIENTES","live":{"key":"etapa:CLIENTE_ATIVO","periodo":"pagamento:ativacoes"},"real":{"fonte":"ativação na LSX é automática no pagamento; texto de boas-vindas sem modelo no sistema atual (sugerido)"}}},{"id":"v_ganho","type":"fim","label":"Venda ganha","position":{"x":3080,"y":0},"config":{"resultado":"ganho","lane":"CLIENTES"}},{"id":"v_pe","type":"espera","label":"Espera do link abandonado","position":{"x":2800,"y":260},"config":{"horas":"@@PAY_H@@","lane":"VENDA","real":{"fonte":"private.eva_followup_settings","campo":"payment_delay_minutes","minutos":"@@PAY_MIN@@"}}},{"id":"v_pf","type":"mensagem","label":"Link abandonado","position":{"x":3080,"y":130},"config":{"template_key":"followup:payment_abandoned:1","canal":"whatsapp","voz":false,"lane":"VENDA","live":{"key":"followup:payment_abandoned:1"},"real":{"fonte":"private.eva_followup_templates","touch_kind":"payment_abandoned","step_no":1}}},{"id":"v_pw1","type":"espera","label":"Proposta parada (passo 1)","position":{"x":3360,"y":0},"config":{"horas":"@@PROP1_H@@","lane":"VENDA","real":{"fonte":"private.eva_followup_settings","campo":"proposal_steps_minutes","indice":1,"minutos":"@@PROP1_MIN@@"}}},{"id":"v_pm1","type":"mensagem","label":"Lembrete da proposta 1","position":{"x":3640,"y":0},"config":{"template_key":"followup:proposal_pending:1","canal":"whatsapp","voz":false,"lane":"VENDA","live":{"key":"followup:proposal_pending:1"},"real":{"fonte":"private.eva_followup_templates","touch_kind":"proposal_pending","step_no":1}}},{"id":"v_pw2","type":"espera","label":"Proposta parada (passo 2)","position":{"x":3920,"y":0},"config":{"horas":"@@PROP2_H@@","lane":"VENDA","real":{"fonte":"private.eva_followup_settings","campo":"proposal_steps_minutes","indice":2,"minutos":"@@PROP2_MIN@@"}}},{"id":"v_pm2","type":"mensagem","label":"Lembrete da proposta 2","position":{"x":4200,"y":0},"config":{"template_key":"followup:proposal_pending:2","canal":"whatsapp","voz":false,"lane":"VENDA","live":{"key":"followup:proposal_pending:2"},"real":{"fonte":"private.eva_followup_templates","touch_kind":"proposal_pending","step_no":2}}},{"id":"v_perdido","type":"etapa_crm","label":"Perdido / sem interesse","position":{"x":1960,"y":260},"config":{"funnel_key":"PERDIDO","lane":"ENCERRADOS","live":{"key":"etapa:PERDIDO"}}},{"id":"v_fim_perdido","type":"fim","label":"Venda perdida","position":{"x":2240,"y":260},"config":{"resultado":"perdido","lane":"ENCERRADOS"}}],"edges":[{"id":"e_v_gat_v_nov","source":"v_gat","target":"v_nov"},{"id":"e_v_nov_v_ag","source":"v_nov","target":"v_ag"},{"id":"e_v_ag_v_resp","source":"v_ag","target":"v_resp"},{"id":"e_v_resp_v_con_sim","source":"v_resp","target":"v_con","condition":"sim"},{"id":"e_v_resp_v_w1_nao","source":"v_resp","target":"v_w1","condition":"nao"},{"id":"e_v_w1_v_m1","source":"v_w1","target":"v_m1"},{"id":"e_v_m1_v_w2","source":"v_m1","target":"v_w2"},{"id":"e_v_w2_v_m2","source":"v_w2","target":"v_m2"},{"id":"e_v_m2_v_w3","source":"v_m2","target":"v_w3"},{"id":"e_v_w3_v_m3","source":"v_w3","target":"v_m3"},{"id":"e_v_m3_v_fim_aberta","source":"v_m3","target":"v_fim_aberta"},{"id":"e_v_con_v_qual","source":"v_con","target":"v_qual"},{"id":"e_v_qual_v_vend","source":"v_qual","target":"v_vend"},{"id":"e_v_vend_v_prop_propostaenviada","source":"v_vend","target":"v_prop","condition":"proposta_enviada"},{"id":"e_v_vend_v_prop_naoelegivel","source":"v_vend","target":"v_prop","condition":"nao_elegivel"},{"id":"e_v_vend_v_perdido_perdido","source":"v_vend","target":"v_perdido","condition":"perdido"},{"id":"e_v_vend_v_ag_devolvereva","source":"v_vend","target":"v_ag","condition":"devolver_eva"},{"id":"e_v_vend_v_ag_sla","source":"v_vend","target":"v_ag","condition":"sla"},{"id":"e_v_prop_v_link","source":"v_prop","target":"v_link"},{"id":"e_v_link_v_pago","source":"v_link","target":"v_pago"},{"id":"e_v_pago_v_boas_sim","source":"v_pago","target":"v_boas","condition":"sim"},{"id":"e_v_pago_v_pe_nao","source":"v_pago","target":"v_pe","condition":"nao"},{"id":"e_v_boas_v_ganho","source":"v_boas","target":"v_ganho"},{"id":"e_v_pe_v_pf","source":"v_pe","target":"v_pf"},{"id":"e_v_pf_v_pw1","source":"v_pf","target":"v_pw1"},{"id":"e_v_pw1_v_pm1","source":"v_pw1","target":"v_pm1"},{"id":"e_v_pm1_v_pw2","source":"v_pm1","target":"v_pw2"},{"id":"e_v_pw2_v_pm2","source":"v_pw2","target":"v_pm2"},{"id":"e_v_pm2_v_perdido","source":"v_pm2","target":"v_perdido"},{"id":"e_v_perdido_v_fim_perdido","source":"v_perdido","target":"v_fim_perdido"}],"lanes":[{"id":"ENTRADA","label":"Entrada","block":"ENTRADA"},{"id":"VENDA","label":"Venda","block":"VENDA"},{"id":"CLIENTES","label":"Cliente","block":"CLIENTES"},{"id":"COBRANCA","label":"Cobrança","block":"COBRANCA"},{"id":"ENCERRADOS","label":"Encerrado","block":"ENCERRADOS"}],"meta":{"origem":"configuracao_real","espelho":true,"fluxo":"VENDA","execucao":"motores_atuais","followup_ligado":"@@FOLLOW_ON@@"}}$g$
    when 'POS_VENDA' then $g${"nodes":[{"id":"p_gat","type":"gatilho","label":"Consulta concluída","position":{"x":0,"y":0},"config":{"event":"consulta_concluida","params":{},"lane":"CLIENTES","live":{"key":"consulta:concluida"},"real":{"fonte":"private.eva_clinic_consultation_terminal_receipts","status":"FINISHED"}}},{"id":"p_w1","type":"espera","label":"Espera 1 hora","position":{"x":280,"y":0},"config":{"horas":1,"lane":"CLIENTES","real":{"fonte":"public.eva_postconsult_candidates","regra":"consulta terminada há 1 h a 2 dias, 8h às 20h"}}},{"id":"p_sat","type":"mensagem","label":"Pesquisa de satisfação (0 a 10)","position":{"x":560,"y":0},"config":{"texto":"Oi, {{nome}}! Como foi sua consulta? De 0 a 10, que nota você dá para o atendimento? É só responder com o número.","canal":"whatsapp","voz":false,"lane":"CLIENTES","live":{"key":"pos:pesquisa_enviada"},"real":{"flag":"eva.satisfaction_survey","motor":"eva-postconsult-engine"}}},{"id":"p_resp","type":"agente","label":"Registra a nota","position":{"x":840,"y":0},"config":{"agent_id":"@@AG_SUPORTE@@","objetivo":"Ler a nota de 0 a 10 e gravar no CRM.","lane":"CLIENTES","live":{"key":"satisfacao:respostas"}}},{"id":"p_baixa","type":"condicao","label":"Nota até 6?","position":{"x":1120,"y":0},"config":{"operador":"menor_igual","valor":6,"campo_real":"nota_satisfacao","lane":"CLIENTES"}},{"id":"p_hum","type":"humano","label":"Alerta para a equipe (nota baixa)","position":{"x":1400,"y":0},"config":{"fila":"nota_baixa","lane":"CLIENTES","live":{"key":"satisfacao:nota_baixa"}}},{"id":"p_fim1","type":"fim","label":"Atendido pela equipe","position":{"x":1680,"y":0},"config":{"resultado":"concluido","lane":"CLIENTES"}},{"id":"p_w2","type":"espera","label":"Espera 1 dia","position":{"x":1400,"y":130},"config":{"dias":1,"lane":"CLIENTES","real":{"fonte":"public.eva_postconsult_candidates","regra":"1ª consulta há 1 a 7 dias"}}},{"id":"p_ind","type":"mensagem","label":"Pedido de indicação (link IND)","position":{"x":1680,"y":130},"config":{"texto":"Oi, {{nome}}! Que bom que sua consulta deu certo. Se você conhece alguém que também precisa de atendimento médico por vídeo, é só encaminhar este link: {{link}}","canal":"whatsapp","voz":false,"lane":"CLIENTES","live":{"key":"pos:indicacao_pedida"},"real":{"flag":"eva.referral_request","motor":"eva-postconsult-engine"}}},{"id":"p_fim2","type":"fim","label":"Indicação recebida","position":{"x":1960,"y":0},"config":{"resultado":"ganho","lane":"CLIENTES","live":{"key":"indicacao:atribuida"}}}],"edges":[{"id":"e_p_gat_p_w1","source":"p_gat","target":"p_w1"},{"id":"e_p_w1_p_sat","source":"p_w1","target":"p_sat"},{"id":"e_p_sat_p_resp","source":"p_sat","target":"p_resp"},{"id":"e_p_resp_p_baixa","source":"p_resp","target":"p_baixa"},{"id":"e_p_baixa_p_hum_sim","source":"p_baixa","target":"p_hum","condition":"sim"},{"id":"e_p_baixa_p_w2_nao","source":"p_baixa","target":"p_w2","condition":"nao"},{"id":"e_p_hum_p_fim1","source":"p_hum","target":"p_fim1"},{"id":"e_p_w2_p_ind","source":"p_w2","target":"p_ind"},{"id":"e_p_ind_p_fim2","source":"p_ind","target":"p_fim2"}],"lanes":[{"id":"ENTRADA","label":"Entrada","block":"ENTRADA"},{"id":"VENDA","label":"Venda","block":"VENDA"},{"id":"CLIENTES","label":"Cliente","block":"CLIENTES"},{"id":"COBRANCA","label":"Cobrança","block":"COBRANCA"},{"id":"ENCERRADOS","label":"Encerrado","block":"ENCERRADOS"}],"meta":{"origem":"configuracao_real","espelho":true,"fluxo":"POS_VENDA","execucao":"motores_atuais","followup_ligado":"@@FOLLOW_ON@@"}}$g$
    when 'COBRANCA' then $g${"nodes":[{"id":"c_gat","type":"gatilho","label":"Vencimento próximo (3 dias antes)","position":{"x":0,"y":0},"config":{"event":"vencimento_proximo","params":{"dias":3},"lane":"COBRANCA","travas":["CANCELADO, CORTESIA, DEGUSTACAO e DEPENDENTE não são cobrados","janela de envio","SAIR em todos os chips"],"real":{"fonte":"private.eva_billing_dunning_settings","flag":"eva.billing_dunning"}}},{"id":"c_m3","type":"mensagem","label":"Lembrete 3 dias antes","position":{"x":280,"y":0},"config":{"texto":"@@TX_D_MINUS_3@@","canal":"whatsapp","voz":false,"lane":"COBRANCA","live":{"key":"cobranca:D_MINUS_3"},"real":{"fonte":"private.eva_billing_message_templates","template":"dunning.D_MINUS_3"}}},{"id":"c_w0","type":"espera","label":"Espera até o vencimento","position":{"x":560,"y":0},"config":{"dias":3,"lane":"COBRANCA"}},{"id":"c_m0","type":"mensagem","label":"Vence hoje (2ª via com PIX)","position":{"x":840,"y":0},"config":{"texto":"@@TX_D0@@","canal":"whatsapp","voz":false,"lane":"COBRANCA","live":{"key":"cobranca:D0"},"real":{"fonte":"private.eva_billing_message_templates","template":"dunning.D0"}}},{"id":"c_w1","type":"espera","label":"Espera 1 dia","position":{"x":1120,"y":0},"config":{"dias":1,"lane":"COBRANCA"}},{"id":"c_m1","type":"mensagem","label":"Atraso 1 dia","position":{"x":1400,"y":0},"config":{"texto":"@@TX_D_PLUS_1@@","canal":"whatsapp","voz":false,"lane":"COBRANCA","live":{"key":"cobranca:D_PLUS_1"},"real":{"fonte":"private.eva_billing_message_templates","template":"dunning.D_PLUS_1","desconto_bps":"@@DISC1@@","campo":"d_plus_1_discount_bps"}}},{"id":"c_w3","type":"espera","label":"Espera 2 dias","position":{"x":1680,"y":0},"config":{"dias":2,"lane":"COBRANCA"}},{"id":"c_m3b","type":"mensagem","label":"Atraso 3 dias (negociação)","position":{"x":1960,"y":0},"config":{"texto":"@@TX_D_PLUS_3@@","canal":"whatsapp","voz":false,"lane":"COBRANCA","live":{"key":"cobranca:D_PLUS_3"},"real":{"fonte":"private.eva_billing_message_templates","template":"dunning.D_PLUS_3","desconto_bps":"@@DISC3@@","campo":"d_plus_3_discount_bps"}}},{"id":"c_atr","type":"espera","label":"Em atraso (até o aviso de suspensão)","position":{"x":2240,"y":0},"config":{"dias":"@@ATR_D@@","lane":"COBRANCA","live":{"key":"etapa:EM_ATRASO"},"real":{"fonte":"private.eva_billing_dunning_settings","campos":["suspend_after_days","warn_days_before"],"suspend_after_days":"@@SUSP_D@@","warn_days_before":"@@WARN_D@@"}}},{"id":"c_pago","type":"condicao","label":"Pagou?","position":{"x":2520,"y":0},"config":{"campo":"pagou","operador":"igual","valor":true,"lane":"COBRANCA"}},{"id":"c_reat","type":"financeiro","label":"Reativar (pagamento confirmado)","position":{"x":2800,"y":0},"config":{"acao":"reativar","lane":"COBRANCA"}},{"id":"c_fim","type":"fim","label":"Cliente regularizado","position":{"x":3080,"y":0},"config":{"resultado":"concluido","lane":"CLIENTES"}},{"id":"c_pre","type":"mensagem","label":"Aviso antes de suspender","position":{"x":2800,"y":130},"config":{"texto":"@@TX_PRE_SUSPENSION@@","canal":"whatsapp","voz":false,"lane":"COBRANCA","live":{"key":"cobranca:PRE_SUSPENSION"},"real":{"fonte":"private.eva_billing_message_templates","template":"dunning.PRE_SUSPENSION","suspend_after_days":"@@SUSP_D@@","warn_days_before":"@@WARN_D@@"}}},{"id":"c_ws","type":"espera","label":"Espera até a suspensão","position":{"x":3080,"y":130},"config":{"dias":"@@WARN_D@@","lane":"COBRANCA"}},{"id":"c_susp","type":"financeiro","label":"Suspender na LSX","position":{"x":3360,"y":0},"config":{"acao":"suspender","dias_apos_vencimento":"@@GRACA_D@@","lane":"COBRANCA","live":{"key":"etapa:SUSPENSO"},"real":{"fonte":"private.eva_client_status_settings","campo":"suspension_grace_days","dias":"@@GRACA_D@@"}}},{"id":"c_canc","type":"fim","label":"Cancelado","position":{"x":3640,"y":0},"config":{"resultado":"perdido","lane":"ENCERRADOS","live":{"key":"etapa:CANCELADO"},"real":{"fonte":"public.eva_diretoria_cancelar_plano","regra":"cancelamento pela Diretoria ou pelo cliente; sem prazo automático"}}}],"edges":[{"id":"e_c_gat_c_m3","source":"c_gat","target":"c_m3"},{"id":"e_c_m3_c_w0","source":"c_m3","target":"c_w0"},{"id":"e_c_w0_c_m0","source":"c_w0","target":"c_m0"},{"id":"e_c_m0_c_w1","source":"c_m0","target":"c_w1"},{"id":"e_c_w1_c_m1","source":"c_w1","target":"c_m1"},{"id":"e_c_m1_c_w3","source":"c_m1","target":"c_w3"},{"id":"e_c_w3_c_m3b","source":"c_w3","target":"c_m3b"},{"id":"e_c_m3b_c_atr","source":"c_m3b","target":"c_atr"},{"id":"e_c_atr_c_pago","source":"c_atr","target":"c_pago"},{"id":"e_c_pago_c_reat_sim","source":"c_pago","target":"c_reat","condition":"sim"},{"id":"e_c_pago_c_pre_nao","source":"c_pago","target":"c_pre","condition":"nao"},{"id":"e_c_reat_c_fim","source":"c_reat","target":"c_fim"},{"id":"e_c_pre_c_ws","source":"c_pre","target":"c_ws"},{"id":"e_c_ws_c_susp","source":"c_ws","target":"c_susp"},{"id":"e_c_susp_c_canc","source":"c_susp","target":"c_canc"}],"lanes":[{"id":"ENTRADA","label":"Entrada","block":"ENTRADA"},{"id":"VENDA","label":"Venda","block":"VENDA"},{"id":"CLIENTES","label":"Cliente","block":"CLIENTES"},{"id":"COBRANCA","label":"Cobrança","block":"COBRANCA"},{"id":"ENCERRADOS","label":"Encerrado","block":"ENCERRADOS"}],"meta":{"origem":"configuracao_real","espelho":true,"fluxo":"COBRANCA","execucao":"motores_atuais","followup_ligado":"@@FOLLOW_ON@@"}}$g$
    end;
  if v_txt is null then raise exception 'flow_system_unknown_kind' using errcode = '22023'; end if;
  for r in select key, value from jsonb_each(v_tok) loop
    v_txt := replace(v_txt, '"@@' || r.key || '@@"', r.value::text);
  end loop;
  return jsonb_strip_nulls(v_txt::jsonb);
end $fn$;
revoke all on function private.eva_flow_system_graph(uuid, text) from public, anon, authenticated, service_role;

-- ── 6. Sincronia idempotente dos 4 fluxos SISTEMA de uma empresa ─────────────────────────────────
create or replace function private.eva_flow_system_sync(p_empresa uuid)
returns jsonb language plpgsql security definer set search_path = '' as $fn$
declare
  k text; v_name text; v_flow uuid; v_graph jsonb; v_last record; v_ver uuid; v_product text;
  v_out jsonb := '{}'::jsonb;
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva_flow_system_sync:' || p_empresa::text, 0));
  select upper(p.product_key) into v_product from public.pipelines p
   where p.empresa_id = p_empresa and p.archived_at is null
     and exists (select 1 from public.pipeline_stages s where s.pipeline_id = p.id and s.funnel_key is not null)
   order by p.created_at limit 1;
  if v_product is null or v_product !~ '^[A-Z0-9_]{2,40}$' then v_product := 'MOBIMEDICAL'; end if;
  foreach k in array array['ENTRADA','VENDA','POS_VENDA','COBRANCA'] loop
    v_name := case k when 'ENTRADA' then 'Entrada de leads' when 'VENDA' then 'Venda'
                     when 'POS_VENDA' then 'Pós-venda' else 'Cobrança' end;
    select f.id into v_flow from public.eva_flows f
     where f.empresa_id = p_empresa and f.product_key = v_product and f.system_key = k;
    if v_flow is null then
      insert into public.eva_flows (empresa_id, product_key, name, kind, system_key, status)
      values (p_empresa, v_product, v_name, 'SISTEMA', k, 'RASCUNHO') returning id into v_flow;
    end if;
    v_graph := private.eva_flow_system_graph(p_empresa, k);
    select v.id, v.version, v.graph into v_last from public.eva_flow_versions v
     where v.flow_id = v_flow order by v.version desc limit 1;
    if v_last.id is null or v_last.graph is distinct from v_graph then
      insert into public.eva_flow_versions (flow_id, empresa_id, version, graph, note)
      values (v_flow, p_empresa, coalesce(v_last.version, 0) + 1, v_graph,
              'Gerado da configuração real (funil, agentes, follow-up, régua e pós-consulta)')
      returning id into v_ver;
      update public.eva_flows set current_version_id = v_ver, updated_at = pg_catalog.now(),
        status = case when status = 'RASCUNHO' then 'PUBLICADO' else status end,
        published_at = case when status = 'RASCUNHO' then pg_catalog.now() else published_at end
       where id = v_flow;
      v_out := v_out || jsonb_build_object(k, jsonb_build_object('flow_id', v_flow, 'version', coalesce(v_last.version, 0) + 1, 'nova', true));
    else
      v_out := v_out || jsonb_build_object(k, jsonb_build_object('flow_id', v_flow, 'version', v_last.version, 'nova', false));
      update public.eva_flows set current_version_id = coalesce(current_version_id, v_last.id),
        status = case when status = 'RASCUNHO' then 'PUBLICADO' else status end
       where id = v_flow and (current_version_id is null or status = 'RASCUNHO');
    end if;
  end loop;
  return v_out;
end $fn$;
revoke all on function private.eva_flow_system_sync(uuid) from public, anon, authenticated, service_role;

-- Atualiza os fluxos SISTEMA depois de mudar a configuração real (a W5 chama ao salvar um nó).
create or replace function public.eva_flow_system_sync(p_empresa uuid)
returns jsonb language plpgsql security definer set search_path = '' as $fn$
begin
  if auth.role() is distinct from 'service_role'
     and not private.eva_flow_is_diretoria(p_empresa, auth.uid()) then
    raise exception 'flow_access_denied' using errcode = '42501';
  end if;
  return private.eva_flow_system_sync(p_empresa);
end $fn$;
revoke all on function public.eva_flow_system_sync(uuid) from public, anon;
grant execute on function public.eva_flow_system_sync(uuid) to authenticated, service_role;

-- ── 7. Contadores ao vivo ────────────────────────────────────────────────────────────────────────
-- A W1 (se já existir) tem eva_flow_live_counts(uuid) baseada em execuções: vira _custom e atende os CUSTOM.
do $r$
begin
  if pg_catalog.to_regprocedure('public.eva_flow_live_counts(uuid)') is not null
     and pg_catalog.to_regprocedure('public.eva_flow_live_counts_custom(uuid)') is null then
    alter function public.eva_flow_live_counts(uuid) rename to eva_flow_live_counts_custom;
    revoke all on function public.eva_flow_live_counts_custom(uuid) from public, anon, authenticated, service_role;
  end if;
end $r$;

create or replace function public.eva_flow_live_counts(p_flow uuid, p_days integer)
returns jsonb language plpgsql stable security definer set search_path = '' as $fn$
declare
  v_flow public.eva_flows;
  v_graph jsonb; v_m jsonb; v_days integer := least(greatest(coalesce(p_days, 30), 1), 90);
  v_nodes jsonb; v_edges jsonb; v_etapas jsonb; v_out jsonb;
begin
  select * into v_flow from public.eva_flows where id = p_flow;
  if not found then raise exception 'flow_not_found' using errcode = 'P0002'; end if;
  if auth.role() is distinct from 'service_role'
     and not private.eva_flow_is_diretoria(v_flow.empresa_id, auth.uid()) then
    raise exception 'flow_access_denied' using errcode = '42501';
  end if;

  if v_flow.kind <> 'SISTEMA' then
    -- CUSTOM: números das execuções (W1), quando a W1 existir.
    if pg_catalog.to_regprocedure('public.eva_flow_live_counts_custom(uuid)') is not null then
      execute 'select public.eva_flow_live_counts_custom($1)' into v_out using p_flow;
      return coalesce(v_out, '{}'::jsonb) || jsonb_build_object('janelaDias', v_days);
    end if;
    return jsonb_build_object('flowId', v_flow.id, 'janelaDias', v_days, 'atualizadoEm', pg_catalog.now(),
      'nodes', '[]'::jsonb, 'edges', '[]'::jsonb, 'etapas', '[]'::jsonb, 'externalEffects', false);
  end if;

  select v.graph into v_graph from public.eva_flow_versions v
   where v.id = coalesce(v_flow.current_version_id, (select x.id from public.eva_flow_versions x where x.flow_id = v_flow.id order by x.version desc limit 1));
  v_m := private.eva_flow_metrics(v_flow.empresa_id, v_days);

  -- Nós: estoque (agora), passaram na janela, coorte, tempo parado e calor (a caixa onde mais gente trava).
  with base as (
    select n->>'id' id, n#>>'{config,live,key}' k, n#>>'{config,live,periodo}' kp,
           coalesce(n#>>'{config,estado}', 'ATIVA') estado
      from jsonb_array_elements(coalesce(v_graph->'nodes', '[]'::jsonb)) n
  ), calc as (
    select b.id, b.k, b.estado, m.m, (m.m->>'agora')::integer agora,
           coalesce((m.m->>'periodo')::integer, (case when b.kp is not null then (v_m #>> array[b.kp, 'periodo'])::integer end)) periodo,
           (m.m->>'coorte')::integer coorte, (m.m->>'parado_h')::numeric parado_h, (m.m->>'parados24h')::integer p24
      from base b left join lateral (select coalesce(v_m -> b.k, '{}'::jsonb) m) m on true
  ), mx as (select coalesce(max(p24), 0) m from calc)
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'nodeId', c.id, 'metrica', c.k, 'estado', c.estado,
      'agora', c.agora, 'passaram', c.periodo, 'coorte', c.coorte,
      'valor', coalesce(c.periodo, c.agora),
      'base', case when c.periodo is not null then 'periodo' when c.agora is not null then 'agora' end,
      'bloqueados', (c.m->>'pulados')::integer,
      'paradoHoras', c.parado_h, 'parados24h', c.p24,
      'calor', case when c.p24 is not null and mx.m > 0 then round(c.p24::numeric / mx.m, 2) else 0 end,
      'nivel', case when c.p24 is null or c.p24 = 0 then 'normal'
                    when c.p24::numeric / mx.m >= 0.75 then 'critico'
                    when c.p24::numeric / mx.m >= 0.4 then 'atencao' else 'leve' end,
      'slaEstourado', (c.m->>'sla_estourado')::integer,
      'porResponsavel', c.m->'por_responsavel')) order by c.id), '[]'::jsonb)
    into v_nodes from calc c cross join mx;

  -- Setas: conversão pela coorte (etapas) ou pela janela; sem base nos dois lados, nula.
  select coalesce(jsonb_agg(jsonb_build_object(
      'edgeId', e->>'id', 'source', e->>'source', 'target', e->>'target', 'condicao', e->>'condition',
      'passaram', coalesce(t.coorte, t.periodo, t.agora),
      'base', case when s.coorte is not null and t.coorte is not null then 'coorte'
                   when s.periodo is not null and t.periodo is not null then 'periodo' end,
      'conversao', case
        when s.coorte is not null and t.coorte is not null and s.coorte > 0
          then least(100, round(100.0 * t.coorte / s.coorte, 1))
        when s.periodo is not null and t.periodo is not null and s.periodo > 0
          then least(100, round(100.0 * t.periodo / s.periodo, 1)) end)), '[]'::jsonb) into v_edges
  from jsonb_array_elements(coalesce(v_graph->'edges', '[]'::jsonb)) e
  left join lateral (select (v_m #>> array[g.k, 'coorte'])::integer coorte, (v_m #>> array[g.k, 'periodo'])::integer periodo, (v_m #>> array[g.k, 'agora'])::integer agora
      from (select coalesce((select n#>>'{config,live,key}' from jsonb_array_elements(v_graph->'nodes') n where n->>'id' = e->>'source'), '-') k) g) s on true
  left join lateral (select (v_m #>> array[g.k, 'coorte'])::integer coorte, (v_m #>> array[g.k, 'periodo'])::integer periodo, (v_m #>> array[g.k, 'agora'])::integer agora
      from (select coalesce((select n#>>'{config,live,key}' from jsonb_array_elements(v_graph->'nodes') n where n->>'id' = e->>'target'), '-') k) g) t on true;

  -- Trilhos: as etapas do funil com o estoque e o tempo parado.
  select coalesce(jsonb_agg(jsonb_build_object('funnelKey', e.funnel_key, 'nome', e.name, 'bloco', e.funnel_block,
      'modo', e.funnel_mode, 'leads', coalesce((v_m #>> array['etapa:' || e.funnel_key, 'agora'])::integer, 0),
      'coorte', (v_m #>> array['etapa:' || e.funnel_key, 'coorte'])::integer,
      'paradoHoras', (v_m #>> array['etapa:' || e.funnel_key, 'parado_h'])::numeric,
      'parados24h', (v_m #>> array['etapa:' || e.funnel_key, 'parados24h'])::integer) order by e."position"), '[]'::jsonb)
    into v_etapas from private.eva_funil_etapas() e;

  return jsonb_build_object('flowId', v_flow.id, 'kind', v_flow.kind, 'name', v_flow.name,
    'janelaDias', v_days, 'atualizadoEm', pg_catalog.now(), 'nodes', v_nodes, 'edges', v_edges,
    'runs', jsonb_build_object('ativos', 0, 'concluidos', 0, 'ganhos', 0, 'perdidos', 0, 'falhas', 0),
    'etapas', v_etapas,
    'motores', jsonb_build_object('followupLigado', coalesce((select s.enabled from private.eva_followup_settings s where s.empresa_id = v_flow.empresa_id), false)),
    'externalEffects', false);
end $fn$;
revoke all on function public.eva_flow_live_counts(uuid, integer) from public, anon;
grant execute on function public.eva_flow_live_counts(uuid, integer) to authenticated, service_role;

create or replace function public.eva_flow_live_counts(p_flow uuid)
returns jsonb language sql stable security definer set search_path = '' as $fn$
  select public.eva_flow_live_counts(p_flow, 30)
$fn$;
revoke all on function public.eva_flow_live_counts(uuid) from public, anon;
grant execute on function public.eva_flow_live_counts(uuid) to authenticated, service_role;

-- ── 8. Semente: empresas que já têm o funil MobiMedical ──────────────────────────────────────────
do $seed$
declare r record;
begin
  for r in select distinct s.empresa_id from public.pipeline_stages s
            join public.crm_empresas e on e.id = s.empresa_id where s.funnel_key is not null loop
    perform private.eva_flow_system_sync(r.empresa_id);
  end loop;
end $seed$;

notify pgrst, 'reload schema';
commit;
