-- 20261029450000_eva_supervisor_flow (W7): Agente Supervisor do Flow.
--
-- Um vigia que confere o Flow inteiro de hora em hora e avisa quando um lead ou cliente está no
-- lugar errado. As checagens são regras em SQL (sem IA); a IA (gpt-4o-mini) só resume o dia, atrás
-- de uma flag desligada. Cada checagem devolve o lead/cliente, o problema, a regra violada (texto
-- em PT-BR), a sugestão de correção e se dá para corrigir com segurança.
--
-- Checagens (chave -> o que confere):
--   etapa_status          etapa do CRM x status do cliente divergentes (usa a decisão do funil)
--   pagou_sem_lsx         pagou e está sem acesso na LSX                      (conciliação N4)
--   acesso_sem_pagamento  acesso ativo na LSX sem pagamento                   (conciliação N4)
--   cobranca_indevida     cobrança para quem não paga                         (conciliação N4)
--   conciliacao           Asaas x parcelas x LSX, o resto da conciliação      (conciliação N4)
--   mensagem_indevida     CANCELADO ou SAIR recebendo mensagem
--   lead_parado           lead parado além do limite da etapa
--   sla_vendedor          prazo do vendedor estourado
--   sem_responsavel       lead sem responsável (nem Eva, nem vendedor)
--   duplicado             mesmo telefone em dois leads ativos
--   fluxo_erro            fluxo publicado com erro de execução (só se o motor de fluxos existir)
--
-- A CONCILIAÇÃO não é refeita aqui: a checagem chama private.eva_finance_daily_reconciliation_build
-- (20261027190000, a mesma conta do relatório diário) e só traduz cada item para um problema com
-- lead. Enquanto a flag eva.finance_daily_reconciliation estiver ligada, ela já avisa a Diretoria
-- sozinha; por isso o Supervisor não abre um segundo alerta igual (os problemas ficam no Flow, o
-- alerta em "Precisa de atenção" continua sendo um só).
--
-- Alertas idempotentes: um alerta por checagem em eva_data_quality_issues (entity_type
-- 'flow.supervisor'), que a Diretoria já soma em "Precisa de atenção". Só abre alerta NOVO, só
-- atualiza o que MUDOU (impressão digital) e fecha o que sumiu.
--
-- Correção: eva_supervisor_corrigir (1 clique, Diretoria) e a auto-correção do tick só mexem em
-- casos seguros: hoje, mover a etapa do CRM para bater com o status (private.eva_funil_sync_lead,
-- idempotente, sem mensagem, cobrança nem LSX). Os demais ficam como sugestão.
--
-- Flags (todas nascem DESLIGADAS):
--   eva.supervisor_checagens     liga as checagens por empresa (e o gate EVA_SUPERVISOR_WORKER_ENABLED do agendador)
--   eva.supervisor_autocorrecao  deixa o tick corrigir sozinho os casos seguros
--   eva.supervisor_resumo_ia  resumo diário curto pela Edge eva-supervisor-resumo (gpt-4o-mini)
--
-- SECURITY DEFINER: as funções leem o schema private (status, LSX, financeiro) e gravam alertas;
-- cada RPC confere o papel por dentro e o EXECUTE fica só em quem precisa. Sem dado pessoal nas
-- evidências: só ids, códigos e contagens.
begin;

-- dono: Diretoria (Ederson) liga e desliga eva.supervisor_checagens, eva.supervisor_autocorrecao e eva.supervisor_resumo_ia
-- pela RPC oficial de flags (e os gates EVA_SUPERVISOR_* do agendador); desligar = flag em false.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.supervisor_checagens', false, '{}'::jsonb),
  ('eva.supervisor_autocorrecao', false, '{}'::jsonb),
  ('eva.supervisor_resumo_ia', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- ── Tabelas (schema private; só as funções abaixo leem e gravam) ───────────────────────────
create table private.eva_supervisor_problemas (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  check_key text not null,
  lead_id uuid,
  ref_id uuid,
  subject_key text not null,
  status text not null default 'ABERTO' check (status in ('ABERTO','CORRIGIDO','RESOLVIDO','IGNORADO')),
  severidade text not null check (severidade in ('INFO','WARNING','ERROR','BLOCKING')),
  problema text not null,
  regra text not null,
  sugestao text not null,
  autocorrigivel boolean not null default false,
  correcao_key text,
  evidence jsonb not null default '{}'::jsonb,
  fingerprint text not null,
  last_run_id uuid,
  detected_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  changed_at timestamptz,
  resolved_at timestamptz,
  corrected_at timestamptz,
  corrected_by uuid,
  corrected_mode text check (corrected_mode in ('MANUAL','AUTO')),
  ignored_reason text,
  check (autocorrigivel = (correcao_key is not null))
);
create unique index eva_supervisor_problemas_aberto_uq
  on private.eva_supervisor_problemas (empresa_id, check_key, subject_key) where status = 'ABERTO';
create index eva_supervisor_problemas_empresa_status_idx
  on private.eva_supervisor_problemas (empresa_id, status, check_key);
create index eva_supervisor_problemas_lead_idx
  on private.eva_supervisor_problemas (lead_id) where status = 'ABERTO';
alter table private.eva_supervisor_problemas enable row level security;
revoke all on private.eva_supervisor_problemas from public, anon, authenticated, service_role;

create table private.eva_supervisor_runs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  run_at timestamptz not null default now(),
  checks_run integer not null default 0 check (checks_run >= 0),
  opened integer not null default 0,
  changed integer not null default 0,
  resolved integer not null default 0,
  autocorrected integer not null default 0,
  open_by_check jsonb not null default '{}'::jsonb,
  errors jsonb not null default '[]'::jsonb
);
create index eva_supervisor_runs_empresa_idx on private.eva_supervisor_runs (empresa_id, run_at desc);
alter table private.eva_supervisor_runs enable row level security;
revoke all on private.eva_supervisor_runs from public, anon, authenticated, service_role;

-- Limites que a Diretoria ajusta (horas). Sem linha: vale o padrão de private.eva_supervisor_limite_padrao.
create table private.eva_supervisor_limites (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  chave text not null check (chave in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO','PROPOSTA','AGUARDANDO_PAGAMENTO',
    'SLA_VENDEDOR','SEM_RESPONSAVEL')),
  horas numeric not null check (horas >= 1 and horas <= 720),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  primary key (empresa_id, chave)
);
alter table private.eva_supervisor_limites enable row level security;
revoke all on private.eva_supervisor_limites from public, anon, authenticated, service_role;

create table private.eva_supervisor_resumos (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  dia date not null,
  texto text not null check (char_length(texto) between 1 and 800),
  model text not null,
  tokens_in integer not null default 0 check (tokens_in >= 0),
  tokens_out integer not null default 0 check (tokens_out >= 0),
  created_at timestamptz not null default now(),
  unique (empresa_id, dia)
);
alter table private.eva_supervisor_resumos enable row level security;
revoke all on private.eva_supervisor_resumos from public, anon, authenticated, service_role;

-- ── Catálogo das checagens (texto em PT-BR; a regra continua no banco, o Flow só mostra) ─────
create function private.eva_supervisor_registry()
returns table(check_key text, titulo text, severidade text, regra text, sugestao text,
  autocorrigivel boolean, correcao_key text, ordem integer, conciliacao boolean)
language sql immutable set search_path='' as $$
  values
  ('etapa_status','Etapa do Flow diferente do status do cliente','WARNING',
   'A etapa do lead no Flow acompanha o status do cliente: quem manda é o status.',
   'Mover o lead para a etapa que bate com o status (1 clique).',
   true,'sync_etapa',10,false),
  ('pagou_sem_lsx','Pagou e está sem acesso na LSX','ERROR',
   'Quem paga tem acesso confirmado na LSX em até 2 horas.',
   'Conferir o cadastro e a sincronização da LSX do cliente.',
   false,null,20,true),
  ('acesso_sem_pagamento','Acesso ativo sem pagamento','ERROR',
   'Quem está suspenso, cancelado ou sem plano não mantém acesso ativo na LSX.',
   'Conferir a sincronização da LSX do cliente.',
   false,null,30,true),
  ('mensagem_indevida','Cancelado ou que pediu SAIR recebendo mensagem','BLOCKING',
   'CANCELADO não recebe nada, e quem pediu SAIR não recebe mensagem em nenhum chip.',
   'Parar o envio e conferir o opt-out e o status do contato.',
   false,null,40,false),
  ('cobranca_indevida','Cobrança para quem não paga','BLOCKING',
   'CORTESIA, DEGUSTAÇÃO e DEPENDENTE não são cobrados, e CANCELADO não recebe cobrança.',
   'Cancelar a cobrança pelo fluxo do financeiro.',
   false,null,50,true),
  ('conciliacao','Conciliação Asaas × contratos × LSX','ERROR',
   'O que o Asaas recebeu, o que o contrato registra e o que a LSX libera precisam bater.',
   'Abrir a conciliação e conferir cada item.',
   false,null,60,true),
  ('lead_parado','Lead parado além do limite da etapa','WARNING',
   'Cada etapa de venda tem um prazo máximo sem movimento.',
   'Retomar o contato ou marcar o lead como perdido.',
   false,null,70,false),
  ('sla_vendedor','Prazo do vendedor estourado','WARNING',
   'O vendedor tem prazo para agir; sem ação, o lead volta para a Eva ou sobe para a Diretoria.',
   'Devolver o lead para a Eva ou chamar o vendedor.',
   false,null,80,false),
  ('sem_responsavel','Lead sem responsável','WARNING',
   'Todo lead tem um responsável: a Eva ou um vendedor.',
   'Atribuir o lead a um vendedor ou devolvê-lo para a Eva.',
   false,null,90,false),
  ('duplicado','Lead duplicado','WARNING',
   'Um telefone, um lead: o mesmo contato não fica em dois leads ativos.',
   'Mesclar os dois leads pela Diretoria.',
   false,null,100,false),
  ('fluxo_erro','Fluxo publicado com erro de execução','ERROR',
   'Um fluxo publicado roda sem erro; se falhar, a Diretoria é avisada.',
   'Abrir o fluxo, ver o passo com erro e corrigir ou pausar.',
   false,null,110,false)
$$;
revoke all on function private.eva_supervisor_registry() from public, anon, authenticated, service_role;

-- Quem encontra o quê: cada função devolve achados de uma ou mais checagens.
create function private.eva_supervisor_finders()
returns table(fn text, keys text[])
language sql immutable set search_path='' as $$
  values
  ('eva_supervisor_find_etapa_status', array['etapa_status']),
  ('eva_supervisor_find_lead_parado', array['lead_parado']),
  ('eva_supervisor_find_vendedor', array['sla_vendedor','sem_responsavel']),
  ('eva_supervisor_find_duplicado', array['duplicado']),
  ('eva_supervisor_find_mensagem', array['mensagem_indevida']),
  ('eva_supervisor_find_conciliacao', array['pagou_sem_lsx','acesso_sem_pagamento','cobranca_indevida','conciliacao']),
  ('eva_supervisor_find_fluxo_erro', array['fluxo_erro'])
$$;
revoke all on function private.eva_supervisor_finders() from public, anon, authenticated, service_role;

create function private.eva_supervisor_limite_padrao(p_chave text)
returns numeric language sql immutable set search_path='' as $$
  select case p_chave
    when 'NOVO_LEAD' then 48 when 'EM_CONTATO' then 72 when 'QUALIFICADO' then 96
    when 'PROPOSTA' then 72 when 'AGUARDANDO_PAGAMENTO' then 72
    when 'SLA_VENDEDOR' then 2 when 'SEM_RESPONSAVEL' then 2 end
$$;
revoke all on function private.eva_supervisor_limite_padrao(text) from public, anon, authenticated, service_role;

create function private.eva_supervisor_limite(p_empresa uuid, p_chave text)
returns numeric language sql stable security definer set search_path='' as $$
  select coalesce((select l.horas from private.eva_supervisor_limites l
                    where l.empresa_id = p_empresa and l.chave = p_chave),
                  private.eva_supervisor_limite_padrao(p_chave))
$$;
revoke all on function private.eva_supervisor_limite(uuid, text) from public, anon, authenticated, service_role;

-- ── Achados ────────────────────────────────────────────────────────────────────────────────
-- Todas devolvem (check_key, lead_id, ref_id, evidence). Evidência: só ids, códigos e textos fixos.

-- 1. Etapa do CRM x status. Amostra rotativa (muda a cada hora) mais os leads que já têm problema
--    aberto, para o problema não "sumir" só porque o lead saiu da amostra.
create function private.eva_supervisor_find_etapa_status(p_empresa uuid, p_at timestamptz, p_limit integer)
returns table(check_key text, lead_id uuid, ref_id uuid, evidence jsonb)
language plpgsql volatile security definer set search_path='' as $$
declare
  l record;
  v_atual text;
  v_status text;
  v_alvo text;
  v_hora text := pg_catalog.to_char(p_at at time zone 'America/Sao_Paulo', 'YYYYMMDDHH24');
begin
  for l in
    select x.id, x.pipeline_id, x.stage_id, x.lifecycle_status, x.loss_reason_code from (
      (select c.id, c.pipeline_id, c.stage_id, c.lifecycle_status, c.loss_reason_code
         from public.crm_leads c
         join public.pipeline_stages s on s.id = c.stage_id and s.pipeline_id = c.pipeline_id and s.funnel_key is not null
        where c.empresa_id = p_empresa
        order by pg_catalog.md5(c.id::text || v_hora) limit p_limit)
      union
      (select c.id, c.pipeline_id, c.stage_id, c.lifecycle_status, c.loss_reason_code
         from public.crm_leads c
         join private.eva_supervisor_problemas p on p.lead_id = c.id and p.empresa_id = p_empresa
          and p.check_key = 'etapa_status' and p.status = 'ABERTO'
        where c.empresa_id = p_empresa)
    ) x
  loop
    begin
      select s.funnel_key into v_atual from public.pipeline_stages s where s.id = l.stage_id;
      v_status := private.eva_funil_lead_status(p_empresa, l.id);
      v_alvo := private.eva_funil_etapa_alvo(v_status, v_atual,
        private.eva_funil_lead_optout(p_empresa, l.id),
        l.lifecycle_status in ('lost','archived') or l.loss_reason_code is not null,
        private.eva_funil_lead_aguardando(p_empresa, l.id));
      if v_alvo is distinct from v_atual
         and exists (select 1 from public.pipeline_stages s where s.pipeline_id = l.pipeline_id and s.funnel_key = v_alvo) then
        check_key := 'etapa_status'; lead_id := l.id; ref_id := null;
        evidence := jsonb_build_object('code', 'etapa_status', 'etapa_atual', v_atual, 'etapa_correta', v_alvo,
          'status', coalesce(v_status, 'SEM_STATUS'),
          'problema', pg_catalog.format('O lead está na etapa "%s", mas o status do cliente (%s) pede a etapa "%s".',
            (select e.name from private.eva_funil_etapas() e where e.funnel_key = v_atual),
            private.eva_funil_status_rotulo(v_status),
            (select e.name from private.eva_funil_etapas() e where e.funnel_key = v_alvo)));
        return next;
      end if;
    exception when others then
      null; -- na dúvida, não acusa
    end;
  end loop;
end; $$;
revoke all on function private.eva_supervisor_find_etapa_status(uuid, timestamptz, integer) from public, anon, authenticated, service_role;

-- 2. Lead parado além do limite da etapa (etapas de venda, lead ativo, sem opt-out, sem próxima ação marcada).
create function private.eva_supervisor_find_lead_parado(p_empresa uuid, p_at timestamptz, p_limit integer)
returns table(check_key text, lead_id uuid, ref_id uuid, evidence jsonb)
language plpgsql stable security definer set search_path='' as $$
begin
  return query
  with lim as (
    select k.funnel_key, coalesce(o.horas, private.eva_supervisor_limite_padrao(k.funnel_key)) as horas
      from (values ('NOVO_LEAD'),('EM_CONTATO'),('QUALIFICADO'),('PROPOSTA'),('AGUARDANDO_PAGAMENTO')) k(funnel_key)
      left join private.eva_supervisor_limites o on o.empresa_id = p_empresa and o.chave = k.funnel_key)
  select 'lead_parado'::text, c.id, null::uuid,
         jsonb_build_object('code', 'lead_parado', 'etapa', s.funnel_key, 'limite_horas', lim.horas,
           'problema', pg_catalog.format('Lead sem movimento na etapa "%s" além do limite de %s horas.', s.name,
             pg_catalog.trim_scale(lim.horas)::text))
    from public.crm_leads c
    join public.pipeline_stages s on s.id = c.stage_id and s.pipeline_id = c.pipeline_id
    join lim on lim.funnel_key = s.funnel_key
    left join public.conversations cv on cv.id = c.conversation_id
   where c.empresa_id = p_empresa
     and c.lifecycle_status = 'active' and c.loss_reason_code is null
     -- Só lead que já entrou em conversa ou tem vendedor: a base importada à espera de disparo não conta.
     and (c.conversation_id is not null or c.assigned_seller_id is not null)
     and (c.next_action_at is null or c.next_action_at < p_at)
     and greatest(c.updated_at, coalesce(cv.last_message_at, c.updated_at)) < p_at - pg_catalog.make_interval(hours => lim.horas::integer)
     and not exists (select 1 from public.crm_contact_suppressions u where u.empresa_id = p_empresa and u.lead_id = c.id and u.active)
   order by greatest(c.updated_at, coalesce(cv.last_message_at, c.updated_at))
   limit p_limit;
end; $$;
revoke all on function private.eva_supervisor_find_lead_parado(uuid, timestamptz, integer) from public, anon, authenticated, service_role;

-- 3. Vendedor: prazo estourado e lead sem responsável (etapas de venda, lead ativo).
create function private.eva_supervisor_find_vendedor(p_empresa uuid, p_at timestamptz, p_limit integer)
returns table(check_key text, lead_id uuid, ref_id uuid, evidence jsonb)
language plpgsql stable security definer set search_path='' as $$
declare
  v_sla numeric := private.eva_supervisor_limite(p_empresa, 'SLA_VENDEDOR');
  v_sem numeric := private.eva_supervisor_limite(p_empresa, 'SEM_RESPONSAVEL');
begin
  return query
  select 'sla_vendedor'::text, c.id, null::uuid,
         jsonb_build_object('code', 'sla_vendedor', 'limite_horas', v_sla,
           'problema', pg_catalog.format('O vendedor não agiu no lead dentro do prazo de %s horas.', pg_catalog.trim_scale(v_sla)::text))
    from public.crm_leads c
    join public.pipeline_stages s on s.id = c.stage_id and s.pipeline_id = c.pipeline_id and s.funnel_block = 'VENDA'
   where c.empresa_id = p_empresa and c.lifecycle_status = 'active'
     and c.assigned_seller_id is not null and c.seller_first_action_at is null
     and (c.seller_assigned_at < p_at - pg_catalog.make_interval(secs => (v_sla * 3600)::double precision)
          or c.seller_ownership_expires_at < p_at)
   order by c.seller_assigned_at nulls last
   limit p_limit;

  return query
  select 'sem_responsavel'::text, c.id, null::uuid,
         jsonb_build_object('code', 'sem_responsavel', 'limite_horas', v_sem,
           'problema', 'O lead não tem responsável: nem a Eva nem um vendedor está cuidando dele.')
    from public.crm_leads c
    join public.pipeline_stages s on s.id = c.stage_id and s.pipeline_id = c.pipeline_id and s.funnel_block = 'VENDA'
   where c.empresa_id = p_empresa and c.lifecycle_status = 'active'
     and c.assigned_seller_id is null
     and (c.routing_status = 'overdue'
          or (coalesce(c.operational_owner, '') = 'UNASSIGNED'
              and c.created_at < p_at - pg_catalog.make_interval(secs => (v_sem * 3600)::double precision))
          or (c.sales_ready_at < p_at - pg_catalog.make_interval(secs => (v_sem * 3600)::double precision)
              and coalesce(c.operational_owner, '') <> 'EVA'))
   order by c.created_at
   limit p_limit;
end; $$;
revoke all on function private.eva_supervisor_find_vendedor(uuid, timestamptz, integer) from public, anon, authenticated, service_role;

-- 4. Duplicado: o mesmo telefone (sem DDI 55) em mais de um lead ativo; acusa as cópias, não o principal.
create function private.eva_supervisor_find_duplicado(p_empresa uuid, p_at timestamptz, p_limit integer)
returns table(check_key text, lead_id uuid, ref_id uuid, evidence jsonb)
language plpgsql stable security definer set search_path='' as $$
begin
  return query
  with d as (
    select c.id, c.created_at,
           case when pg_catalog.length(n.digits) >= 12 and pg_catalog.left(n.digits, 2) = '55'
                then pg_catalog.substr(n.digits, 3) else n.digits end as fone
      from public.crm_leads c
      cross join lateral (select pg_catalog.regexp_replace(coalesce(c.contact_number, ''), '\D', '', 'g') as digits) n
     where c.empresa_id = p_empresa and c.lifecycle_status = 'active'
       and pg_catalog.length(n.digits) >= 10
  ), g as (
    select d.id, d.fone,
           pg_catalog.row_number() over w as rn,
           pg_catalog.count(*) over (partition by d.fone) as n,
           pg_catalog.first_value(d.id) over w as principal
      from d
    window w as (partition by d.fone order by d.created_at, d.id)
  )
  select 'duplicado'::text, g.id, g.principal,
         jsonb_build_object('code', 'duplicado', 'principal_id', g.principal, 'copias', g.n,
           'problema', 'Este telefone já tem outro lead ativo; os dois precisam virar um só.')
    from g where g.rn > 1 and g.n > 1
   order by g.principal, g.id
   limit p_limit;
end; $$;
revoke all on function private.eva_supervisor_find_duplicado(uuid, timestamptz, integer) from public, anon, authenticated, service_role;

-- 5. Cancelado ou SAIR recebendo mensagem (fila de envio das últimas 24 horas).
--    SAIR: opt-out ativo de WhatsApp/todos criado antes da mensagem. CANCELADO: status desde antes da mensagem.
create function private.eva_supervisor_find_mensagem(p_empresa uuid, p_at timestamptz, p_limit integer)
returns table(check_key text, lead_id uuid, ref_id uuid, evidence jsonb)
language plpgsql volatile security definer set search_path='' as $$
declare
  m record;
  v_since timestamptz;
  v_status text;
begin
  for m in
    select c.id as lead_id, (array_agg(o.id order by o.created_at desc))[1] as mensagem_id,
           (array_agg(o.source order by o.created_at desc))[1] as origem,
           count(*)::integer as mensagens, min(o.created_at) as primeira, max(o.created_at) as ultima
      from public.message_delivery_outbox o
      join public.crm_leads c on c.conversation_id = o.conversation_id and c.empresa_id = p_empresa
     where o.created_at >= p_at - interval '24 hours' and o.created_at <= p_at
       and o.status in ('pending','sending','sent','accepted','delivered','read')
     group by c.id
     limit p_limit
  loop
    -- SAIR
    if exists (select 1 from public.crm_contact_suppressions s
                where s.empresa_id = p_empresa and s.lead_id = m.lead_id and s.active
                  and s.channel in ('whatsapp','all')
                  and s.created_at < m.ultima - interval '1 minute') then
      check_key := 'mensagem_indevida'; lead_id := m.lead_id; ref_id := m.mensagem_id;
      evidence := jsonb_build_object('code', 'sair_recebendo', 'motivo', 'SAIR', 'origem', m.origem, 'mensagens', m.mensagens,
        'problema', 'O contato pediu SAIR e continua recebendo mensagem.');
      return next;
    end if;
    -- CANCELADO
    begin
      v_status := private.eva_funil_lead_status(p_empresa, m.lead_id);
    exception when others then
      v_status := null;
    end;
    if v_status = 'CANCELADO' then
      select (public.eva_client_status_resolve(p_empresa, m.lead_id)->>'statusSince')::timestamptz into v_since;
      if v_since is not null and v_since < m.ultima - interval '10 minutes' then
        check_key := 'mensagem_indevida'; lead_id := m.lead_id; ref_id := m.mensagem_id;
        evidence := jsonb_build_object('code', 'cancelado_recebendo', 'motivo', 'CANCELADO', 'origem', m.origem,
          'mensagens', m.mensagens, 'problema', 'Cliente cancelado recebendo mensagem.');
        return next;
      end if;
    end if;
  end loop;
end; $$;
revoke all on function private.eva_supervisor_find_mensagem(uuid, timestamptz, integer) from public, anon, authenticated, service_role;

-- 6. Conciliação: traduz o relatório da N4 (mesma conta, nada refeito) em problemas com lead.
create function private.eva_supervisor_find_conciliacao(p_empresa uuid, p_at timestamptz, p_limit integer)
returns table(check_key text, lead_id uuid, ref_id uuid, evidence jsonb)
language plpgsql volatile security definer set search_path='' as $$
declare
  v_report jsonb;
  it jsonb;
  k record;
  v_n integer;
  v_hour integer := extract(hour from (p_at at time zone 'America/Sao_Paulo'))::integer;
  v_report_at timestamptz;
begin
  -- Reaproveita o relatório de hoje quando a conciliação já o montou há menos de 70 minutos (a conciliação
  -- de hora em hora grava last_run_at); senão monta agora com a mesma função, sem refazer a conta.
  select (r.summary || jsonb_build_object('items', r.items)),
         coalesce((to_jsonb(r)->>'last_run_at')::timestamptz, r.generated_at)
    into v_report, v_report_at
    from private.eva_finance_daily_reconciliations r
   where r.empresa_id = p_empresa and r.report_date = (p_at at time zone 'America/Sao_Paulo')::date;
  if v_report is null or v_report_at < p_at - interval '70 minutes' or v_report_at > p_at then
    v_report := private.eva_finance_daily_reconciliation_build(p_empresa, (p_at at time zone 'America/Sao_Paulo')::date, p_at);
  end if;
  for it in select value from jsonb_array_elements(v_report->'items') loop
    select c.* into k from private.eva_finance_daily_reconciliation_codes() c where c.code = it->>'code';
    if not found then continue; end if;
    check_key := case
      when it->>'code' = 'lsx_paying_without_access' then 'pagou_sem_lsx'
      when it->>'code' in ('lsx_access_without_paying','lsx_access_unconfirmed') then 'acesso_sem_pagamento'
      when it->>'code' in ('charge_open_excluded_status','charge_open_cancelled_contract','payment_from_excluded_status') then 'cobranca_indevida'
      else 'conciliacao' end;
    lead_id := nullif(it->>'clientId', '')::uuid;
    ref_id := coalesce(nullif(it->>'installmentId', '')::uuid, nullif(it->>'paymentId', '')::uuid, nullif(it->>'contractId', '')::uuid);
    evidence := jsonb_strip_nulls(jsonb_build_object('code', k.code, 'problema', k.label, 'sugestao', k.action,
      'severidade', k.severity, 'contractId', it->>'contractId', 'installmentId', it->>'installmentId',
      'paymentId', it->>'paymentId'));
    return next;
  end loop;
  -- Contagens sem item (divergências do Asaas de ontem): um achado por tipo.
  for k in select c.* from private.eva_finance_daily_reconciliation_codes() c
            where c.code in ('asaas_divergence','asaas_reconciliation_not_running') loop
    v_n := coalesce((v_report#>>array['counts', k.code])::integer, 0);
    -- O Asaas fecha o dia anterior de manhã: antes das 6h a falta dele ainda não é divergência.
    if v_n > 0 and not (k.code = 'asaas_reconciliation_not_running' and v_hour < 6) then
      check_key := 'conciliacao'; lead_id := null; ref_id := null;
      evidence := jsonb_build_object('code', k.code, 'problema', k.label, 'sugestao', k.action,
        'severidade', k.severity, 'quantidade', v_n);
      return next;
    end if;
  end loop;
end; $$;
revoke all on function private.eva_supervisor_find_conciliacao(uuid, timestamptz, integer) from public, anon, authenticated, service_role;

-- 7. Fluxo publicado com erro de execução. O motor de fluxos (W1) é outra frente: sem a tabela, não
--    acha nada; com ela, lê só colunas pelo contrato (id, flow_id, lead_id, status) via to_jsonb.
create function private.eva_supervisor_find_fluxo_erro(p_empresa uuid, p_at timestamptz, p_limit integer)
returns table(check_key text, lead_id uuid, ref_id uuid, evidence jsonb)
language plpgsql volatile security definer set search_path='' as $$
declare
  r record;
begin
  if pg_catalog.to_regclass('public.eva_flow_runs') is null or pg_catalog.to_regclass('public.eva_flows') is null then
    return;
  end if;
  begin
    for r in execute
      'select j->>''id'' as run_id, j->>''flow_id'' as flow_id, j->>''lead_id'' as lead_id
         from (select to_jsonb(x) as j from public.eva_flow_runs x) q
        where upper(coalesce(j->>''status'', '''')) in (''ERRO'',''ERROR'',''FALHOU'',''FAILED'',''FALHA'')
          and exists (select 1 from public.eva_flows f where f.id::text = j->>''flow_id''
                       and f.empresa_id = $1 and f.status = ''PUBLICADO'')
          and coalesce(nullif(j->>''updated_at'', ''''), nullif(j->>''created_at'', ''''), $2::text)::timestamptz
              >= $2 - interval ''24 hours''
        order by coalesce(nullif(j->>''updated_at'', ''''), nullif(j->>''created_at'', ''''))::timestamptz desc nulls last
        limit $3'
      using p_empresa, p_at, p_limit
    loop
      check_key := 'fluxo_erro';
      lead_id := nullif(r.lead_id, '')::uuid;
      ref_id := nullif(r.run_id, '')::uuid;
      evidence := jsonb_build_object('code', 'fluxo_erro', 'flow_id', r.flow_id,
        'problema', 'Um fluxo publicado falhou na execução deste lead.');
      return next;
    end loop;
  exception when others then
    return; -- o motor de fluxos ainda não segue o contrato: nada a acusar, e não derruba as outras checagens
  end;
end; $$;
revoke all on function private.eva_supervisor_find_fluxo_erro(uuid, timestamptz, integer) from public, anon, authenticated, service_role;

-- ── Alerta único por checagem em "Precisa de atenção" (eva_data_quality_issues) ──────────────
-- Abre se não existe, atualiza se mudou a impressão digital, fecha quando zera. Devolve
-- 'opened', 'changed', 'resolved' ou null (nada a fazer). Checagens de conciliação não abrem
-- alerta próprio enquanto a conciliação diária já avisa a Diretoria (eva.finance_daily_reconciliation).
create function private.eva_supervisor_sync_alert(p_empresa uuid, p_check text, p_at timestamptz)
returns text language plpgsql volatile security definer set search_path='' as $$
declare
  reg record;
  v_n integer;
  v_fp text;
  v_sev text;
  v_sample jsonb;
  v_existing public.eva_data_quality_issues;
  v_code text := 'supervisor_' || p_check;
  v_skip boolean;
begin
  select * into reg from private.eva_supervisor_registry() r where r.check_key = p_check;
  if not found then return null; end if;
  v_skip := reg.conciliacao and private.eva_chips_flag(p_empresa, 'eva.finance_daily_reconciliation');

  select count(*)::integer,
         pg_catalog.md5(coalesce(string_agg(p.subject_key || ':' || p.fingerprint, ',' order by p.subject_key), '')),
         (array['INFO','WARNING','ERROR','BLOCKING'])[max(case p.severidade when 'BLOCKING' then 4 when 'ERROR' then 3 when 'WARNING' then 2 else 1 end)],
         coalesce(jsonb_agg(jsonb_build_object('problemaId', p.id, 'leadId', p.lead_id) order by p.detected_at)
                  filter (where p.rn <= 10), '[]'::jsonb)
    into v_n, v_fp, v_sev, v_sample
    from (select q.*, pg_catalog.row_number() over (order by q.detected_at) as rn
            from private.eva_supervisor_problemas q
           where q.empresa_id = p_empresa and q.check_key = p_check and q.status = 'ABERTO') p;

  select * into v_existing from public.eva_data_quality_issues i
   where i.empresa_id = p_empresa and i.entity_type = 'flow.supervisor' and i.entity_id = p_empresa
     and i.issue_code = v_code and i.status in ('OPEN','ACKNOWLEDGED')
   order by (i.status = 'OPEN') desc limit 1;

  if v_n = 0 or v_skip then
    if found then
      delete from public.eva_data_quality_issues r
       where r.empresa_id = p_empresa and r.entity_type = 'flow.supervisor' and r.entity_id = p_empresa
         and r.issue_code = v_code and r.status = 'RESOLVED';
      update public.eva_data_quality_issues set status = 'RESOLVED', resolved_at = p_at,
        evidence = v_existing.evidence || jsonb_build_object('resolvedBy', 'supervisor')
       where id = v_existing.id;
      return 'resolved';
    end if;
    return null;
  end if;

  if not found then
    insert into public.eva_data_quality_issues(empresa_id, entity_type, entity_id, issue_code, severity, evidence)
    values (p_empresa, 'flow.supervisor', p_empresa, v_code, v_sev,
      jsonb_build_object('checagem', p_check, 'titulo', reg.titulo, 'regra', reg.regra, 'sugestao', reg.sugestao,
        'count', v_n, 'fingerprint', v_fp, 'lastSeenAt', p_at, 'sample', v_sample, 'externalEffects', false))
    on conflict (empresa_id, entity_type, entity_id, issue_code, status) do nothing;
    return 'opened';
  elsif v_existing.evidence->>'fingerprint' is distinct from v_fp then
    update public.eva_data_quality_issues set status = 'OPEN', severity = v_sev,
      evidence = v_existing.evidence || jsonb_build_object('count', v_n, 'fingerprint', v_fp, 'lastSeenAt', p_at,
        'changedAt', p_at, 'sample', v_sample)
     where id = v_existing.id;
    return 'changed';
  end if;
  return null;
end; $$;
revoke all on function private.eva_supervisor_sync_alert(uuid, text, timestamptz) from public, anon, authenticated, service_role;

-- ── Correção segura (usada pelo clique da Diretoria e pela auto-correção) ───────────────────
-- Só a correção 'sync_etapa': mover a etapa do CRM para bater com o status, pela mesma sincronia do
-- funil (idempotente; sem mensagem, cobrança, Asaas nem LSX).
create function private.eva_supervisor_apply(p_problema uuid, p_mode text, p_actor uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
  p private.eva_supervisor_problemas;
  l public.crm_leads;
  v_new text;
  v_atual text;
  v_alvo text;
  v_status text;
begin
  select * into p from private.eva_supervisor_problemas where id = p_problema for update;
  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'nao_encontrado', 'mensagem', 'Problema não encontrado.');
  end if;
  if p.status <> 'ABERTO' then
    return jsonb_build_object('ok', false, 'motivo', 'ja_tratado', 'mensagem', 'Este problema já foi tratado.');
  end if;
  if not p.autocorrigivel or p.correcao_key is distinct from 'sync_etapa' or p.lead_id is null then
    return jsonb_build_object('ok', false, 'motivo', 'sem_correcao_segura',
      'mensagem', 'Este problema não tem correção automática segura. Siga a sugestão.');
  end if;

  select * into l from public.crm_leads where id = p.lead_id and empresa_id = p.empresa_id;
  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'lead_nao_encontrado', 'mensagem', 'O lead não existe mais.');
  end if;

  v_new := private.eva_funil_sync_lead(p.lead_id);

  -- Confere de novo: a etapa tem de bater com o status agora.
  select s.funnel_key into v_atual from public.pipeline_stages s
   where s.id = (select c.stage_id from public.crm_leads c where c.id = p.lead_id);
  v_status := private.eva_funil_lead_status(p.empresa_id, p.lead_id);
  v_alvo := private.eva_funil_etapa_alvo(v_status, v_atual, private.eva_funil_lead_optout(p.empresa_id, p.lead_id),
    l.lifecycle_status in ('lost','archived') or l.loss_reason_code is not null,
    private.eva_funil_lead_aguardando(p.empresa_id, p.lead_id));
  if v_alvo is distinct from v_atual then
    return jsonb_build_object('ok', false, 'motivo', 'nao_corrigiu',
      'mensagem', 'Não foi possível mover o lead para a etapa certa. Confira o funil.');
  end if;

  update private.eva_supervisor_problemas set
    status = case when v_new is null then 'RESOLVIDO' else 'CORRIGIDO' end,
    resolved_at = pg_catalog.now(),
    corrected_at = case when v_new is null then null else pg_catalog.now() end,
    corrected_by = case when v_new is null then null else p_actor end,
    corrected_mode = case when v_new is null then null else p_mode end,
    evidence = evidence || jsonb_build_object('etapa_nova', v_new)
   where id = p.id;

  if v_new is not null then
    insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
    values (p.empresa_id, 'flow.supervisor', p.id, 'supervisor.problem.corrected',
      case when p_mode = 'AUTO' then 'SYSTEM_RECONCILIATION' else 'CLEVEL_DECISION' end,
      jsonb_build_object('check', p.check_key, 'lead_id', p.lead_id, 'mode', p_mode, 'correcao', p.correcao_key,
        'etapa_nova', v_new, 'externalEffects', false), p_actor);
  end if;
  perform private.eva_supervisor_sync_alert(p.empresa_id, p.check_key, pg_catalog.now());

  return jsonb_build_object('ok', true, 'corrigido', v_new is not null, 'etapa_nova', v_new,
    'mensagem', case when v_new is null then 'O lead já estava na etapa certa.'
                     else 'Lead movido para a etapa certa.' end);
end; $$;
revoke all on function private.eva_supervisor_apply(uuid, text, uuid) from public, anon, authenticated, service_role;

-- ── Uma rodada por empresa ─────────────────────────────────────────────────────────────────
create function private.eva_supervisor_run(p_empresa uuid, p_at timestamptz)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
  c_amostra constant integer := 800;
  c_limite constant integer := 1000;
  v_run uuid := gen_random_uuid();
  fr record;
  f record;
  reg record;
  v_p private.eva_supervisor_problemas;
  v_fp text;
  v_subject text;
  v_texto text;
  v_ok_keys text[] := '{}';
  v_errors jsonb := '[]'::jsonb;
  v_opened integer := 0;
  v_changed integer := 0;
  v_resolved integer := 0;
  v_auto integer := 0;
  v_alert text;
  v_open jsonb;
  a record;
  v_res jsonb;
begin
  for fr in select * from private.eva_supervisor_finders() loop
    begin
      for f in execute pg_catalog.format('select * from private.%I($1, $2, $3)', fr.fn)
        using p_empresa, p_at, case when fr.fn = 'eva_supervisor_find_etapa_status' then c_amostra else c_limite end
      loop
        select * into reg from private.eva_supervisor_registry() r where r.check_key = f.check_key;
        if not found then continue; end if;
        v_fp := pg_catalog.md5(coalesce(f.evidence::text, ''));
        v_subject := concat_ws(':', f.lead_id::text, f.ref_id::text, f.evidence->>'code');
        v_texto := coalesce(f.evidence->>'problema', reg.titulo);

        select * into v_p from private.eva_supervisor_problemas q
         where q.empresa_id = p_empresa and q.check_key = f.check_key and q.subject_key = v_subject and q.status = 'ABERTO';
        if found then
          if v_p.fingerprint is distinct from v_fp then
            update private.eva_supervisor_problemas set fingerprint = v_fp, evidence = f.evidence, problema = v_texto,
              severidade = coalesce(f.evidence->>'severidade', reg.severidade), changed_at = p_at,
              last_seen_at = p_at, last_run_id = v_run where id = v_p.id;
            v_changed := v_changed + 1;
          else
            update private.eva_supervisor_problemas set last_seen_at = p_at, last_run_id = v_run where id = v_p.id;
          end if;
        elsif exists (select 1 from private.eva_supervisor_problemas q
                       where q.empresa_id = p_empresa and q.check_key = f.check_key and q.subject_key = v_subject
                         and q.status = 'IGNORADO' and q.fingerprint = v_fp) then
          null; -- a Diretoria já decidiu ignorar exatamente este problema
        else
          insert into private.eva_supervisor_problemas(empresa_id, check_key, lead_id, ref_id, subject_key, severidade,
            problema, regra, sugestao, autocorrigivel, correcao_key, evidence, fingerprint, last_run_id,
            detected_at, last_seen_at)
          values (p_empresa, f.check_key, f.lead_id, f.ref_id, v_subject, coalesce(f.evidence->>'severidade', reg.severidade),
            v_texto, coalesce(f.evidence->>'regra', reg.regra), coalesce(f.evidence->>'sugestao', reg.sugestao),
            reg.autocorrigivel, reg.correcao_key, f.evidence, v_fp, v_run, p_at, p_at);
          v_opened := v_opened + 1;
        end if;
      end loop;
      v_ok_keys := v_ok_keys || fr.keys;
    exception when others then
      v_errors := v_errors || jsonb_build_array(jsonb_build_object('finder', fr.fn, 'sqlstate', sqlstate));
    end;
  end loop;

  -- O que não apareceu mais nesta rodada (nas checagens que rodaram) se resolveu sozinho.
  with u as (
    update private.eva_supervisor_problemas q set status = 'RESOLVIDO', resolved_at = p_at
     where q.empresa_id = p_empresa and q.status = 'ABERTO' and q.check_key = any(v_ok_keys)
       and q.last_run_id is distinct from v_run
     returning 1)
  select count(*)::integer into v_resolved from u;

  -- Auto-correção: só atrás da flag, só os casos seguros.
  if private.eva_chips_flag(p_empresa, 'eva.supervisor_autocorrecao') then
    for a in select q.id from private.eva_supervisor_problemas q
              where q.empresa_id = p_empresa and q.status = 'ABERTO' and q.autocorrigivel
              order by q.detected_at limit 200 loop
      begin
        v_res := private.eva_supervisor_apply(a.id, 'AUTO', null);
        if (v_res->>'ok')::boolean and (v_res->>'corrigido')::boolean then v_auto := v_auto + 1; end if;
      exception when others then
        v_errors := v_errors || jsonb_build_array(jsonb_build_object('finder', 'autocorrecao', 'sqlstate', sqlstate));
      end;
    end loop;
  end if;

  -- Alertas: um por checagem.
  for reg in select * from private.eva_supervisor_registry() loop
    v_alert := private.eva_supervisor_sync_alert(p_empresa, reg.check_key, p_at);
  end loop;

  select coalesce(jsonb_object_agg(g.check_key, g.n), '{}'::jsonb) into v_open
    from (select q.check_key, count(*) as n from private.eva_supervisor_problemas q
           where q.empresa_id = p_empresa and q.status = 'ABERTO' group by q.check_key) g;

  insert into private.eva_supervisor_runs(id, empresa_id, run_at, checks_run, opened, changed, resolved, autocorrected,
    open_by_check, errors)
  values (v_run, p_empresa, p_at, coalesce(array_length(v_ok_keys, 1), 0), v_opened, v_changed, v_resolved, v_auto,
    v_open, v_errors);

  -- Livro de eventos só quando há novidade.
  if v_opened + v_changed + v_resolved + v_auto > 0 then
    insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
    values (p_empresa, 'flow.supervisor', v_run, 'supervisor.run', 'SYSTEM_RECONCILIATION',
      jsonb_build_object('opened', v_opened, 'changed', v_changed, 'resolved', v_resolved, 'autocorrected', v_auto,
        'open_by_check', v_open, 'externalEffects', false));
  end if;

  return jsonb_build_object('empresaId', p_empresa, 'runId', v_run, 'checks', coalesce(array_length(v_ok_keys, 1), 0),
    'opened', v_opened, 'changed', v_changed, 'resolved', v_resolved, 'autocorrected', v_auto,
    'open', v_open, 'errors', v_errors);
end; $$;
revoke all on function private.eva_supervisor_run(uuid, timestamptz) from public, anon, authenticated, service_role;

-- ── Agendador: de hora em hora, só empresas com a flag ligada ────────────────────────────────
-- SECURITY DEFINER (justificativa): grava no schema private e nos alertas; EXECUTE só para
-- service_role (o agendador) e o corpo recusa qualquer outro papel.
create function public.eva_supervisor_tick(p_limit integer default 20, p_at timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
  e record;
  v_done jsonb := '[]'::jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 200 or p_at is null then
    raise exception 'supervisor_invalid_input' using errcode = '22023';
  end if;
  -- Uma rodada por empresa por hora (folga de 5 min para o agendador não perder a hora).
  for e in
    select ce.id from public.crm_empresas ce
     where private.eva_chips_flag(ce.id, 'eva.supervisor_checagens')
       and not exists (select 1 from private.eva_supervisor_runs r
                        where r.empresa_id = ce.id and r.run_at > p_at - interval '55 minutes' and r.run_at <= p_at)
     order by ce.id
     limit p_limit
  loop
    v_done := v_done || jsonb_build_array(private.eva_supervisor_run(e.id, p_at));
  end loop;
  return jsonb_build_object('processed', v_done, 'externalEffects', false);
end; $$;
revoke all on function public.eva_supervisor_tick(integer, timestamptz) from public, anon, authenticated;
grant execute on function public.eva_supervisor_tick(integer, timestamptz) to service_role;
comment on function public.eva_supervisor_tick(integer, timestamptz) is
  'Supervisor do Flow: roda as checagens de hora em hora para as empresas com a flag eva.supervisor_checagens ligada. Só service_role; não chama Asaas, LSX nem WhatsApp.';

-- ── Leitura para o Flow e para a Diretoria ───────────────────────────────────────────────────
create function private.eva_supervisor_reader_assert(p_empresa uuid)
returns uuid language plpgsql stable security definer set search_path='' as $$
declare v_user uuid := auth.uid();
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role' or p_empresa is null
     or not coalesce(private.eva_has_capability(p_empresa, v_user, 'executive.read'), false) then
    raise exception 'Só a Diretoria vê o Supervisor.' using errcode = '42501', hint = 'supervisor_sem_acesso';
  end if;
  return v_user;
end; $$;
revoke all on function private.eva_supervisor_reader_assert(uuid) from public, anon, authenticated, service_role;

-- Problemas abertos, com o lead destacado no fluxograma (por_lead) e a lista para o painel.
create function public.eva_supervisor_problemas(p_empresa uuid, p_lead uuid default null,
  p_check text default null, p_limit integer default 200)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_lista jsonb;
  v_por_lead jsonb;
  v_total integer;
  v_limit integer := least(greatest(coalesce(p_limit, 200), 1), 500);
begin
  perform private.eva_supervisor_reader_assert(p_empresa);

  select count(*)::integer into v_total from private.eva_supervisor_problemas q
   where q.empresa_id = p_empresa and q.status = 'ABERTO'
     and (p_lead is null or q.lead_id = p_lead) and (p_check is null or q.check_key = p_check);

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', x.id, 'checagem', x.check_key, 'titulo', x.titulo, 'lead_id', x.lead_id, 'ref_id', x.ref_id,
      'severidade', x.severidade, 'problema', x.problema, 'regra', x.regra, 'sugestao', x.sugestao,
      'autocorrigivel', x.autocorrigivel, 'detectado_em', x.detected_at, 'mudou_em', x.changed_at,
      'visto_em', x.last_seen_at) order by x.rank desc, x.detected_at), '[]'::jsonb)
    into v_lista
    from (select q.*, r.titulo,
                 case q.severidade when 'BLOCKING' then 4 when 'ERROR' then 3 when 'WARNING' then 2 else 1 end as rank
            from private.eva_supervisor_problemas q
            join private.eva_supervisor_registry() r on r.check_key = q.check_key
           where q.empresa_id = p_empresa and q.status = 'ABERTO'
             and (p_lead is null or q.lead_id = p_lead) and (p_check is null or q.check_key = p_check)
           order by case q.severidade when 'BLOCKING' then 4 when 'ERROR' then 3 when 'WARNING' then 2 else 1 end desc, q.detected_at
           limit v_limit) x;

  select coalesce(jsonb_object_agg(g.lead_id::text, jsonb_build_object('total', g.n, 'severidade', g.sev, 'checagens', g.checks)), '{}'::jsonb)
    into v_por_lead
    from (select q.lead_id, count(*) as n,
                 (array['INFO','WARNING','ERROR','BLOCKING'])[max(case q.severidade when 'BLOCKING' then 4 when 'ERROR' then 3 when 'WARNING' then 2 else 1 end)] as sev,
                 jsonb_agg(distinct q.check_key) as checks
            from private.eva_supervisor_problemas q
           where q.empresa_id = p_empresa and q.status = 'ABERTO' and q.lead_id is not null
             and (p_lead is null or q.lead_id = p_lead) and (p_check is null or q.check_key = p_check)
           group by q.lead_id
           limit 2000) g;

  return jsonb_build_object('ligado', private.eva_chips_flag(p_empresa, 'eva.supervisor_checagens'),
    'total', v_total, 'problemas', v_lista, 'por_lead', v_por_lead);
end; $$;
revoke all on function public.eva_supervisor_problemas(uuid, uuid, text, integer) from public, anon, service_role;
grant execute on function public.eva_supervisor_problemas(uuid, uuid, text, integer) to authenticated;
comment on function public.eva_supervisor_problemas(uuid, uuid, text, integer) is
  'Problemas abertos do Supervisor do Flow (sem dado pessoal: ids, códigos e textos fixos) e o mapa por lead para destacar no fluxograma. SECURITY DEFINER: lê o schema private; exige executive.read na empresa.';

-- Card "Supervisor" da aba Agentes: checagens de hoje, problemas abertos e corrigidos.
create function public.eva_supervisor_resumo(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_hoje date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
  v_checagens integer;
  v_runs integer;
  v_abertos integer;
  v_corrigidos integer;
  v_corrigidos_auto integer;
  v_ultima timestamptz;
  v_por jsonb;
  v_resumo text;
begin
  perform private.eva_supervisor_reader_assert(p_empresa);

  select coalesce(sum(r.checks_run), 0)::integer, count(*)::integer into v_checagens, v_runs
    from private.eva_supervisor_runs r
   where r.empresa_id = p_empresa and (r.run_at at time zone 'America/Sao_Paulo')::date = v_hoje;
  select max(r.run_at) into v_ultima from private.eva_supervisor_runs r where r.empresa_id = p_empresa;
  select count(*)::integer into v_abertos from private.eva_supervisor_problemas q
   where q.empresa_id = p_empresa and q.status = 'ABERTO';
  select count(*)::integer, (count(*) filter (where q.corrected_mode = 'AUTO'))::integer
    into v_corrigidos, v_corrigidos_auto
    from private.eva_supervisor_problemas q
   where q.empresa_id = p_empresa and q.status = 'CORRIGIDO'
     and (q.corrected_at at time zone 'America/Sao_Paulo')::date = v_hoje;

  select coalesce(jsonb_agg(jsonb_build_object('checagem', r.check_key, 'titulo', r.titulo,
      'abertos', coalesce(g.n, 0), 'severidade', coalesce(g.sev, r.severidade)) order by r.ordem), '[]'::jsonb)
    into v_por
    from private.eva_supervisor_registry() r
    left join (select q.check_key, count(*) as n,
                      (array['INFO','WARNING','ERROR','BLOCKING'])[max(case q.severidade when 'BLOCKING' then 4 when 'ERROR' then 3 when 'WARNING' then 2 else 1 end)] as sev
                 from private.eva_supervisor_problemas q
                where q.empresa_id = p_empresa and q.status = 'ABERTO' group by q.check_key) g on g.check_key = r.check_key;

  select s.texto into v_resumo from private.eva_supervisor_resumos s
   where s.empresa_id = p_empresa and s.dia >= v_hoje - 1 order by s.dia desc limit 1;

  return jsonb_build_object(
    'ligado', private.eva_chips_flag(p_empresa, 'eva.supervisor_checagens'),
    'autocorrecao', private.eva_chips_flag(p_empresa, 'eva.supervisor_autocorrecao'),
    'resumo_ia_ligado', private.eva_chips_flag(p_empresa, 'eva.supervisor_resumo_ia'),
    'checagens_hoje', v_checagens,
    'rodadas_hoje', v_runs,
    'problemas_abertos', v_abertos,
    'corrigidos', v_corrigidos,
    'corrigidos_automaticos', v_corrigidos_auto,
    'ultima_execucao', v_ultima,
    'por_checagem', v_por,
    'limites', (select coalesce(jsonb_object_agg(k.chave, private.eva_supervisor_limite(p_empresa, k.chave)), '{}'::jsonb)
                  from (values ('NOVO_LEAD'),('EM_CONTATO'),('QUALIFICADO'),('PROPOSTA'),('AGUARDANDO_PAGAMENTO'),
                               ('SLA_VENDEDOR'),('SEM_RESPONSAVEL')) k(chave)),
    'resumo_ia', v_resumo);
end; $$;
revoke all on function public.eva_supervisor_resumo(uuid) from public, anon, service_role;
grant execute on function public.eva_supervisor_resumo(uuid) to authenticated;
comment on function public.eva_supervisor_resumo(uuid) is
  'Card Supervisor da aba Agentes: checagens de hoje, problemas abertos, corrigidos e resumo do dia. SECURITY DEFINER: lê o schema private; exige executive.read na empresa.';

-- ── Ações da Diretoria ───────────────────────────────────────────────────────────────────────
-- 1 clique: só para os casos seguros (hoje, a etapa do CRM). Os outros devolvem a sugestão.
create function public.eva_supervisor_corrigir(p_problema uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
  v_empresa uuid;
  v_actor uuid;
begin
  select q.empresa_id into v_empresa from private.eva_supervisor_problemas q where q.id = p_problema;
  if v_empresa is null then
    raise exception 'Problema não encontrado.' using errcode = '22023';
  end if;
  v_actor := private.eva_diretoria_actor_assert(v_empresa);
  return private.eva_supervisor_apply(p_problema, 'MANUAL', v_actor);
end; $$;
revoke all on function public.eva_supervisor_corrigir(uuid) from public, anon, service_role;
grant execute on function public.eva_supervisor_corrigir(uuid) to authenticated;
comment on function public.eva_supervisor_corrigir(uuid) is
  'Corrige com 1 clique um problema do Supervisor, só os casos seguros (etapa do CRM igual ao status). SECURITY DEFINER: grava no CRM e no schema private; exige Diretoria (private.eva_diretoria_actor_assert). Sem mensagem, cobrança nem LSX.';

-- Ignorar: a Diretoria decide que este problema, do jeito que está, não vale um alerta.
create function public.eva_supervisor_ignorar(p_problema uuid, p_motivo text)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
  p private.eva_supervisor_problemas;
  v_actor uuid;
  v_motivo text := pg_catalog.btrim(coalesce(p_motivo, ''));
begin
  select * into p from private.eva_supervisor_problemas where id = p_problema for update;
  if not found then
    raise exception 'Problema não encontrado.' using errcode = '22023';
  end if;
  v_actor := private.eva_diretoria_actor_assert(p.empresa_id);
  if pg_catalog.char_length(v_motivo) not between 3 and 200 then
    raise exception 'Informe o motivo (de 3 a 200 letras).' using errcode = '22023';
  end if;
  if p.status <> 'ABERTO' then
    return jsonb_build_object('ok', false, 'motivo', 'ja_tratado', 'mensagem', 'Este problema já foi tratado.');
  end if;
  update private.eva_supervisor_problemas set status = 'IGNORADO', ignored_reason = v_motivo, resolved_at = pg_catalog.now()
   where id = p.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p.empresa_id, 'flow.supervisor', p.id, 'supervisor.problem.ignored', 'CLEVEL_DECISION',
    jsonb_build_object('check', p.check_key, 'lead_id', p.lead_id, 'externalEffects', false), v_actor);
  perform private.eva_supervisor_sync_alert(p.empresa_id, p.check_key, pg_catalog.now());
  return jsonb_build_object('ok', true, 'mensagem', 'Problema ignorado.');
end; $$;
revoke all on function public.eva_supervisor_ignorar(uuid, text) from public, anon, service_role;
grant execute on function public.eva_supervisor_ignorar(uuid, text) to authenticated;
comment on function public.eva_supervisor_ignorar(uuid, text) is
  'Marca um problema do Supervisor como ignorado, com motivo. SECURITY DEFINER: grava no schema private; exige Diretoria.';

-- Limites em horas (por etapa, prazo do vendedor, lead sem responsável).
create function public.eva_supervisor_limite_set(p_empresa uuid, p_chave text, p_horas numeric)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_actor uuid;
begin
  v_actor := private.eva_diretoria_actor_assert(p_empresa);
  if p_chave is null or p_chave not in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO','PROPOSTA','AGUARDANDO_PAGAMENTO',
       'SLA_VENDEDOR','SEM_RESPONSAVEL') then
    raise exception 'Limite desconhecido.' using errcode = '22023';
  end if;
  if p_horas is null or p_horas < 1 or p_horas > 720 then
    raise exception 'Informe um prazo de 1 a 720 horas.' using errcode = '22023';
  end if;
  insert into private.eva_supervisor_limites(empresa_id, chave, horas, updated_by)
  values (p_empresa, p_chave, p_horas, v_actor)
  on conflict (empresa_id, chave) do update set horas = excluded.horas, updated_by = excluded.updated_by, updated_at = pg_catalog.now();
  return jsonb_build_object('ok', true, 'chave', p_chave, 'horas', p_horas);
end; $$;
revoke all on function public.eva_supervisor_limite_set(uuid, text, numeric) from public, anon, service_role;
grant execute on function public.eva_supervisor_limite_set(uuid, text, numeric) to authenticated;
comment on function public.eva_supervisor_limite_set(uuid, text, numeric) is
  'Ajusta os prazos do Supervisor (horas). SECURITY DEFINER: grava no schema private; exige Diretoria.';

-- ── Resumo diário curto com IA (opcional; flag eva.supervisor_resumo_ia, desligada) ───────────
-- A Edge eva-supervisor-resumo pede os números do dia, resume com gpt-4o-mini (_shared/openai-economy.ts)
-- e grava o texto. A entrada é só contagem e título de checagem: nenhum dado pessoal.
create function public.eva_supervisor_resumo_pendentes(p_limit integer default 5)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  e record;
  v_hoje date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
  v_out jsonb := '[]'::jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  for e in
    select ce.id from public.crm_empresas ce
     where private.eva_chips_flag(ce.id, 'eva.supervisor_checagens') and private.eva_chips_flag(ce.id, 'eva.supervisor_resumo_ia')
       and exists (select 1 from private.eva_supervisor_runs r
                    where r.empresa_id = ce.id and (r.run_at at time zone 'America/Sao_Paulo')::date = v_hoje)
       and not exists (select 1 from private.eva_supervisor_resumos s where s.empresa_id = ce.id and s.dia = v_hoje)
     order by ce.id
     limit least(greatest(coalesce(p_limit, 5), 1), 20)
  loop
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'empresa_id', e.id, 'dia', v_hoje,
      'checagens_hoje', (select coalesce(sum(r.checks_run), 0) from private.eva_supervisor_runs r
                          where r.empresa_id = e.id and (r.run_at at time zone 'America/Sao_Paulo')::date = v_hoje),
      'problemas_abertos', (select count(*) from private.eva_supervisor_problemas q where q.empresa_id = e.id and q.status = 'ABERTO'),
      'novos_hoje', (select count(*) from private.eva_supervisor_problemas q
                      where q.empresa_id = e.id and (q.detected_at at time zone 'America/Sao_Paulo')::date = v_hoje),
      'corrigidos_hoje', (select count(*) from private.eva_supervisor_problemas q
                           where q.empresa_id = e.id and q.status = 'CORRIGIDO'
                             and (q.corrected_at at time zone 'America/Sao_Paulo')::date = v_hoje),
      'por_checagem', (select coalesce(jsonb_agg(jsonb_build_object('titulo', r.titulo, 'abertos', g.n, 'severidade', g.sev) order by r.ordem), '[]'::jsonb)
                         from private.eva_supervisor_registry() r
                         join (select q.check_key, count(*) as n, min(q.severidade) as sev from private.eva_supervisor_problemas q
                                where q.empresa_id = e.id and q.status = 'ABERTO' group by q.check_key) g on g.check_key = r.check_key)));
  end loop;
  return v_out;
end; $$;
revoke all on function public.eva_supervisor_resumo_pendentes(integer) from public, anon, authenticated;
grant execute on function public.eva_supervisor_resumo_pendentes(integer) to service_role;
comment on function public.eva_supervisor_resumo_pendentes(integer) is
  'Entrada do resumo diário do Supervisor (só contagens e títulos), para a Edge eva-supervisor-resumo. Só service_role.';

create function public.eva_supervisor_resumo_gravar(p_empresa uuid, p_dia date, p_texto text, p_model text,
  p_tokens_in integer default 0, p_tokens_out integer default 0)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_texto text := pg_catalog.btrim(coalesce(p_texto, ''));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_empresa is null or p_dia is null or pg_catalog.char_length(v_texto) not between 1 and 800
     or coalesce(pg_catalog.btrim(p_model), '') = '' then
    raise exception 'supervisor_resumo_invalid_input' using errcode = '22023';
  end if;
  insert into private.eva_supervisor_resumos(empresa_id, dia, texto, model, tokens_in, tokens_out)
  values (p_empresa, p_dia, v_texto, p_model, greatest(coalesce(p_tokens_in, 0), 0), greatest(coalesce(p_tokens_out, 0), 0))
  on conflict (empresa_id, dia) do nothing;
  return jsonb_build_object('ok', true);
end; $$;
revoke all on function public.eva_supervisor_resumo_gravar(uuid, date, text, text, integer, integer) from public, anon, authenticated;
grant execute on function public.eva_supervisor_resumo_gravar(uuid, date, text, text, integer, integer) to service_role;
comment on function public.eva_supervisor_resumo_gravar(uuid, date, text, text, integer, integer) is
  'Grava o resumo diário do Supervisor feito pela Edge eva-supervisor-resumo (um por empresa e dia). Só service_role.';

notify pgrst, 'reload schema';
commit;
