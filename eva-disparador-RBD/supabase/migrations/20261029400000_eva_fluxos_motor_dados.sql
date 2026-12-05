-- Fluxos e Agentes, frente W1 (26/10): dados e RPCs da Diretoria.
--
-- O que cria (contrato fluxos-contrato.md):
--   * public.eva_flows: um fluxo por empresa e produto (SISTEMA espelha o que já existe; CUSTOM é
--     criado pela Diretoria). Status RASCUNHO, PUBLICADO ou PAUSADO.
--   * public.eva_flow_versions: cada "Salvar rascunho" grava uma versão nova e imutável (update e
--     delete recusados). Publicar aponta o fluxo para uma versão; desfazer é publicar uma anterior.
--   * public.eva_flow_runs e public.eva_flow_run_steps: a execução por lead (versão fixa, nó atual,
--     espera) e o histórico de cada passo, com chave de idempotência.
--   * Validação do graph (nós, ligações, config por tipo), em PT-BR, para rascunho (só estrutura)
--     e para publicação (completo).
--   * RPCs só da Diretoria: eva_flows_list, eva_flow_get, eva_flow_create, eva_flow_save_draft,
--     eva_flow_publish, eva_flow_pause, eva_flow_simulate (sem efeito nenhum), eva_flow_live_counts,
--     eva_flow_catalog (tipos, gatilhos e campos para a tela), eva_flow_runs_list e eva_flow_run_get
--     (aba Execuções).
--   * Etapa "Com vendedor" (COM_VENDEDOR, LIVRE, bloco Venda) no funil MobiMedical do #886, sem
--     mexer nas 12 etapas: o catálogo ganha a 13ª, a constraint aceita a chave nova, a decisão
--     status -> etapa mantém o lead nela como em qualquer etapa livre, e a instalação idempotente
--     roda de novo nos pipelines que já têm o funil (cria só a etapa que falta).
--
-- Diretoria = C-Level. Usa private.eva_is_diretoria (frente A1) quando existir; até lá, a mesma
-- regra escrita aqui (usuário ativo, membro ativo da empresa e com papel c_level).
--
-- Nada é enviado aqui: o executor (20261029400100) só age com fluxo PUBLICADO, do tipo CUSTOM, e a
-- flag eva.fluxos_execucao LIGADA, que nasce DESLIGADA.
--
-- SECURITY DEFINER (justificativa): as RPCs públicas leem e gravam as tabelas de fluxo, agentes e
-- o funil (crm_leads, pipeline_stages), e conferem a Diretoria lendo auth.users, user_roles e
-- crm_empresa_members, que o authenticated não lê. search_path vazio, EXECUTE só para
-- authenticated (revoke de public, anon e service_role); os helpers private não têm EXECUTE para
-- nenhum papel da API.

begin;

-- ── 1. Diretoria ─────────────────────────────────────────────────────────────────────────────
create function private.eva_flows_is_diretoria(p_empresa uuid, p_user uuid)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare v_ok boolean;
begin
  if p_empresa is null or p_user is null then return false; end if;
  if pg_catalog.to_regprocedure('private.eva_is_diretoria(uuid,uuid)') is not null then
    execute 'select private.eva_is_diretoria($1,$2)' into v_ok using p_empresa, p_user;
    return coalesce(v_ok,false);
  end if;
  return coalesce(
    exists(select 1 from public.profiles pr where pr.id=p_user and pr.active)
    and exists(select 1 from auth.users u where u.id=p_user and u.deleted_at is null
      and (u.banned_until is null or u.banned_until<=pg_catalog.now()) and not coalesce(u.is_anonymous,false))
    and coalesce(private.eva_is_member(p_empresa,p_user),false)
    and (exists(select 1 from public.user_roles r where r.user_id=p_user and r.role::text='c_level')
      or exists(select 1 from public.crm_empresa_members m where m.empresa_id=p_empresa and m.user_id=p_user
        and m.active and m.role='c_level')),
    false);
end $$;
revoke all on function private.eva_flows_is_diretoria(uuid,uuid) from public,anon,authenticated,service_role;

create function private.eva_flows_assert_diretoria(p_empresa uuid)
returns void language plpgsql stable security definer set search_path='' as $$
begin
  if not private.eva_flows_is_diretoria(p_empresa, auth.uid()) then
    raise exception 'Só a Diretoria acessa os fluxos.' using errcode='42501', hint='fluxos_so_diretoria';
  end if;
end $$;
revoke all on function private.eva_flows_assert_diretoria(uuid) from public,anon,authenticated,service_role;

-- Para as policies de leitura: só o próprio usuário (auth.uid()), nunca um id passado.
create function public.eva_flows_viewer_is_diretoria(p_empresa uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select private.eva_flows_is_diretoria(p_empresa, auth.uid())
$$;
revoke all on function public.eva_flows_viewer_is_diretoria(uuid) from public,anon,service_role;
grant execute on function public.eva_flows_viewer_is_diretoria(uuid) to authenticated;

-- ── 2. Tabelas ───────────────────────────────────────────────────────────────────────────────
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
comment on table public.eva_flows is
  'Fluxos e Agentes (W1, 20261029400000). SISTEMA espelha os motores que já existem (o executor de fluxos não os executa); CUSTOM é executado pelo eva-flow-engine com a flag eva.fluxos_execucao.';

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

create table public.eva_flow_runs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  flow_id uuid not null references public.eva_flows(id) on delete restrict,
  version_id uuid not null references public.eva_flow_versions(id) on delete restrict,
  lead_id uuid not null,
  conversation_id uuid,
  status text not null default 'ATIVO'
    check (status in ('ATIVO','ESPERANDO','CONCLUIDO','CANCELADO','FALHOU')),
  current_node_id text not null,
  wait_kind text check (wait_kind is null or wait_kind in ('TEMPO','JANELA','VENDEDOR','EXECUCAO','RESPOSTA')),
  wake_at timestamptz,
  locked_until timestamptz,
  trigger_event text not null,
  trigger_ref text not null check (char_length(trigger_ref) between 1 and 200),
  sends_messages boolean not null default false,
  resultado text check (resultado is null or resultado in ('ganho','perdido','concluido')),
  context jsonb not null default '{}'::jsonb check (jsonb_typeof(context)='object'),
  steps_count integer not null default 0,
  last_error text check (last_error is null or char_length(last_error) <= 300),
  started_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  finished_at timestamptz,
  unique (flow_id, trigger_ref)
);
-- O mesmo lead não está duas vezes no mesmo fluxo ao mesmo tempo.
create unique index eva_flow_runs_one_active_per_flow on public.eva_flow_runs(flow_id, lead_id)
  where status in ('ATIVO','ESPERANDO');
-- Trava por lead: no máximo UM fluxo que manda mensagem ativo por lead (dois fluxos nunca
-- disputam a mesma conversa). Fluxo só de CRM pode rodar junto.
create unique index eva_flow_runs_one_messaging_per_lead on public.eva_flow_runs(empresa_id, lead_id)
  where status in ('ATIVO','ESPERANDO') and sends_messages;
create index eva_flow_runs_due_idx on public.eva_flow_runs(wake_at)
  where status in ('ATIVO','ESPERANDO');
create index eva_flow_runs_flow_node_idx on public.eva_flow_runs(flow_id, current_node_id)
  where status in ('ATIVO','ESPERANDO');
create index eva_flow_runs_flow_started_idx on public.eva_flow_runs(flow_id, started_at desc);
create index eva_flow_runs_lead_idx on public.eva_flow_runs(empresa_id, lead_id, started_at desc);

create table public.eva_flow_run_steps (
  id uuid primary key default gen_random_uuid(),
  run_id uuid not null references public.eva_flow_runs(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  flow_id uuid not null references public.eva_flows(id) on delete restrict,
  node_id text not null,
  node_type text not null,
  status text not null check (status in ('EXECUTANDO','OK','PULADO','ADIADO','BLOQUEADO','FALHOU','ESPERANDO')),
  reason text check (reason is null or char_length(reason) <= 120),
  detail jsonb not null default '{}'::jsonb check (jsonb_typeof(detail)='object'),
  idempotency_key text not null unique check (char_length(idempotency_key) between 8 and 240),
  device_id uuid,
  sent boolean not null default false,
  created_at timestamptz not null default now(),
  finished_at timestamptz
);
create index eva_flow_run_steps_run_idx on public.eva_flow_run_steps(run_id, created_at);
create index eva_flow_run_steps_flow_node_idx on public.eva_flow_run_steps(flow_id, node_id);
create index eva_flow_run_steps_device_day_idx on public.eva_flow_run_steps(device_id, created_at)
  where sent;

-- Leitura: só a Diretoria da empresa. Escrita: só pelas RPCs (DEFINER) e pelo service_role.
alter table public.eva_flows enable row level security;
create policy eva_flows_diretoria_select on public.eva_flows for select to authenticated
  using ((select public.eva_flows_viewer_is_diretoria(empresa_id)));
create policy eva_patient_auth_lock on public.eva_flows as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate())) with check ((select public.eva_patient_auth_session_gate()));
create policy eva_flows_service_all on public.eva_flows for all to service_role using (true) with check (true);
revoke all on public.eva_flows from public, anon, authenticated;
grant select on public.eva_flows to authenticated;
grant select, insert, update on public.eva_flows to service_role;
alter table public.eva_flow_versions enable row level security;
create policy eva_flows_diretoria_select on public.eva_flow_versions for select to authenticated
  using ((select public.eva_flows_viewer_is_diretoria(empresa_id)));
create policy eva_patient_auth_lock on public.eva_flow_versions as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate())) with check ((select public.eva_patient_auth_session_gate()));
create policy eva_flows_service_all on public.eva_flow_versions for all to service_role using (true) with check (true);
revoke all on public.eva_flow_versions from public, anon, authenticated;
grant select on public.eva_flow_versions to authenticated;
grant select, insert, update on public.eva_flow_versions to service_role;
alter table public.eva_flow_runs enable row level security;
create policy eva_flows_diretoria_select on public.eva_flow_runs for select to authenticated
  using ((select public.eva_flows_viewer_is_diretoria(empresa_id)));
create policy eva_patient_auth_lock on public.eva_flow_runs as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate())) with check ((select public.eva_patient_auth_session_gate()));
create policy eva_flows_service_all on public.eva_flow_runs for all to service_role using (true) with check (true);
revoke all on public.eva_flow_runs from public, anon, authenticated;
grant select on public.eva_flow_runs to authenticated;
grant select, insert, update on public.eva_flow_runs to service_role;
alter table public.eva_flow_run_steps enable row level security;
create policy eva_flows_diretoria_select on public.eva_flow_run_steps for select to authenticated
  using ((select public.eva_flows_viewer_is_diretoria(empresa_id)));
create policy eva_patient_auth_lock on public.eva_flow_run_steps as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate())) with check ((select public.eva_patient_auth_session_gate()));
create policy eva_flows_service_all on public.eva_flow_run_steps for all to service_role using (true) with check (true);
revoke all on public.eva_flow_run_steps from public, anon, authenticated;
grant select on public.eva_flow_run_steps to authenticated;
grant select, insert, update on public.eva_flow_run_steps to service_role;

-- Versão é imutável; nada de fluxo é apagado (pausar ou arquivar, nunca apagar).
create function private.eva_flow_versions_immutable()
returns trigger language plpgsql set search_path='' as $$
begin
  raise exception 'Versão de fluxo não muda nem é apagada. Salve uma versão nova.'
    using errcode='42501', hint='fluxo_versao_imutavel';
end $$;
revoke all on function private.eva_flow_versions_immutable() from public,anon,authenticated,service_role;
create trigger eva_flow_versions_immutable before update or delete on public.eva_flow_versions
  for each row execute function private.eva_flow_versions_immutable();

create function private.eva_flows_no_delete()
returns trigger language plpgsql set search_path='' as $$
begin
  raise exception 'Fluxo e execução não são apagados. Pause o fluxo.' using errcode='42501', hint='fluxo_sem_apagar';
end $$;
revoke all on function private.eva_flows_no_delete() from public,anon,authenticated,service_role;
create trigger eva_flows_no_delete before delete on public.eva_flows
  for each row execute function private.eva_flows_no_delete();
create trigger eva_flow_runs_no_delete before delete on public.eva_flow_runs
  for each row execute function private.eva_flows_no_delete();
create trigger eva_flow_run_steps_no_delete before delete on public.eva_flow_run_steps
  for each row execute function private.eva_flows_no_delete();

-- ── 3. Flag (nasce DESLIGADA) ────────────────────────────────────────────────────────────────
-- dono: a Diretoria liga eva.fluxos_execucao por empresa pela RPC oficial de flags.
insert into private.eva_feature_flag_defaults(flag_key, enabled)
values ('eva.fluxos_execucao', false) on conflict (flag_key) do nothing;

create function private.eva_flow_execution_enabled(p_empresa uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select coalesce(
    (select o.enabled from private.eva_feature_flag_overrides o
      where o.empresa_id=p_empresa and o.flag_key='eva.fluxos_execucao'),
    (select d.enabled from private.eva_feature_flag_defaults d where d.flag_key='eva.fluxos_execucao'),
    false)
$$;
revoke all on function private.eva_flow_execution_enabled(uuid) from public,anon,authenticated,service_role;

-- ── 4. Etapa "Com vendedor" no funil MobiMedical (#886) ──────────────────────────────────────
alter table public.pipeline_stages drop constraint if exists pipeline_stages_funnel_chk;
alter table public.pipeline_stages add constraint pipeline_stages_funnel_chk check (
  (funnel_key is null and funnel_block is null and funnel_mode is null)
  or (funnel_key in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO','PROPOSTA','COM_VENDEDOR','DEGUSTACAO',
        'AGUARDANDO_PAGAMENTO','CLIENTE_ATIVO','CORTESIA','EM_ATRASO','SUSPENSO','CANCELADO','PERDIDO')
      and funnel_block in ('VENDA','CLIENTES','ENCERRADOS')
      and funnel_mode in ('LIVRE','ACAO','AUTOMATICA')));

create or replace function private.eva_funil_etapas()
returns table(funnel_key text, name text, funnel_block text, funnel_mode text, "position" integer, color text)
language sql immutable set search_path='' as $$
  values
    ('NOVO_LEAD','Novo lead','VENDA','LIVRE',0,'slate'),
    ('EM_CONTATO','Em contato','VENDA','LIVRE',1,'blue'),
    ('QUALIFICADO','Qualificado','VENDA','LIVRE',2,'blue'),
    ('PROPOSTA','Proposta enviada','VENDA','LIVRE',3,'amber'),
    ('COM_VENDEDOR','Com vendedor','VENDA','LIVRE',4,'blue'),
    ('DEGUSTACAO','Degustação','VENDA','ACAO',5,'mint'),
    ('AGUARDANDO_PAGAMENTO','Aguardando pagamento','VENDA','AUTOMATICA',6,'amber'),
    ('CLIENTE_ATIVO','Cliente ativo','CLIENTES','AUTOMATICA',7,'mint'),
    ('CORTESIA','Cortesia','CLIENTES','ACAO',8,'mint'),
    ('EM_ATRASO','Em atraso','CLIENTES','AUTOMATICA',9,'amber'),
    ('SUSPENSO','Suspenso','CLIENTES','AUTOMATICA',10,'red'),
    ('CANCELADO','Cancelado','ENCERRADOS','ACAO',11,'red'),
    ('PERDIDO','Perdido / sem interesse','ENCERRADOS','LIVRE',12,'slate')
$$;
revoke all on function private.eva_funil_etapas() from public,anon,authenticated,service_role;

-- Igual à 20261026910000, com COM_VENDEDOR entre as etapas livres em que o lead fica.
create or replace function private.eva_funil_etapa_alvo(p_status text, p_atual text, p_optout boolean,
  p_perdido boolean, p_aguardando boolean)
returns text language sql immutable set search_path='' as $$
  select case
    when p_status in ('PAGANTE','DEPENDENTE') then 'CLIENTE_ATIVO'
    when p_status='CORTESIA' then 'CORTESIA'
    when p_status='DEGUSTACAO' then 'DEGUSTACAO'
    when p_status='INADIMPLENTE' then 'EM_ATRASO'
    when p_status='SUSPENSO' then 'SUSPENSO'
    when p_status='CANCELADO' then 'CANCELADO'
    when p_status is null or coalesce(p_optout,false) or coalesce(p_perdido,false) then 'PERDIDO'
    when coalesce(p_aguardando,false) then 'AGUARDANDO_PAGAMENTO'
    when p_atual in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO','PROPOSTA','COM_VENDEDOR','PERDIDO') then p_atual
    when p_atual is null then 'NOVO_LEAD'
    else 'EM_CONTATO' end
$$;
revoke all on function private.eva_funil_etapa_alvo(text,text,boolean,boolean,boolean) from public,anon,authenticated,service_role;

-- Cria a etapa nova nos pipelines que já têm o funil (idempotente; não move nenhum lead).
do $$
declare v_pipeline uuid; v_total integer:=0;
begin
  for v_pipeline in select distinct s.pipeline_id from public.pipeline_stages s where s.funnel_key is not null loop
    v_total:=v_total+private.eva_funil_instalar(v_pipeline);
  end loop;
  raise notice 'funil MobiMedical: etapas criadas (Com vendedor)=%', v_total;
end $$;

-- ── 5. Catálogo (tipos de nó, gatilhos, campos) ──────────────────────────────────────────────
create function private.eva_flow_node_types()
returns text[] language sql immutable set search_path='' as $$
  select array['gatilho','agente','mensagem','espera','condicao','intencao','etapa_crm','financeiro','humano','vendedor','fim']
$$;
revoke all on function private.eva_flow_node_types() from public,anon,authenticated,service_role;

create function private.eva_flow_trigger_catalog()
returns table(event text, label text, grupo text, disponivel boolean, fonte text)
language sql immutable set search_path='' as $$
  values
    ('lead_novo','Lead novo','EVENTO',true,'crm_leads'),
    ('resposta_recebida','Cliente respondeu','EVENTO',true,'conversations/messages'),
    ('sem_resposta_horas','Sem resposta há X horas','TEMPO',true,'conversations/messages'),
    ('link_gerado_nao_pago','Link gerado e não pago','TEMPO',true,'eva_finance_payments'),
    ('pagamento_confirmado','Pagamento confirmado','EVENTO',true,'eva_event_ledger'),
    ('vencimento_proximo','Vencimento próximo','TEMPO',true,'eva_finance_installments'),
    ('em_atraso_dias','Em atraso há X dias','TEMPO',true,'eva_finance_installments'),
    ('consulta_concluida','Consulta concluída','EVENTO',true,'eva_event_ledger'),
    ('cancelado','Cancelou','EVENTO',true,'eva_event_ledger'),
    ('manual','Início manual','MANUAL',true,'eva_flow_enroll_lead'),
    ('entrada_disparo','Campanha (disparo)','ENTRADA',true,'crm_leads/conversations.campaign_id'),
    ('entrada_whatsapp','Mensagem no WhatsApp','ENTRADA',true,'eva_lead_attribution WHATSAPP'),
    ('entrada_instagram','Instagram','ENTRADA',false,'sem integração de mensagens do Instagram'),
    ('entrada_facebook','Facebook','ENTRADA',false,'sem integração de mensagens do Facebook'),
    ('entrada_lead_ads','Formulário Meta (Lead Ads)','ENTRADA',true,'crm_lead_origins (meta-leads-webhook)'),
    ('entrada_google_ads','Google Ads','ENTRADA',true,'eva_lead_attribution ANUNCIO_GOOGLE'),
    ('entrada_site','Site e landing page','ENTRADA',true,'eva_lead_attribution SITE/LANDING'),
    ('entrada_indicacao','Indicação (código IND)','ENTRADA',true,'eva_lead_attribution INDICACAO'),
    ('entrada_importacao','Importação (LSX ou Base de Leads)','ENTRADA',true,'eva_lead_attribution IMPORTACAO_LSX'),
    ('entrada_revenda','Revenda ou franquia','ENTRADA',true,'eva_lead_attribution REVENDA/FRANQUIA'),
    ('entrada_vendedor','Cadastro pelo vendedor','ENTRADA',true,'eva_lead_attribution VENDEDOR'),
    ('entrada_email','E-mail','ENTRADA',false,'sem entrada de lead por e-mail')
$$;
revoke all on function private.eva_flow_trigger_catalog() from public,anon,authenticated,service_role;

-- Gatilho de entrada pelo canal da atribuição (fonte única do ROAS) e pela origem crua.
create function private.eva_flow_entry_event(p_channel text, p_source text, p_campaign uuid)
returns text language sql immutable set search_path='' as $$
  select case
    when p_campaign is not null then 'entrada_disparo'
    when lower(coalesce(p_source,'')) ~ '(lead_?ads|leadgen|meta_lead|meta-leads|facebook_lead)' then 'entrada_lead_ads'
    when p_channel='ANUNCIO_META' then 'entrada_lead_ads'
    when p_channel='ANUNCIO_GOOGLE' then 'entrada_google_ads'
    when p_channel in ('SITE','LANDING') then 'entrada_site'
    when p_channel='REDES' and lower(coalesce(p_source,'')) ~ 'instagram' then 'entrada_instagram'
    when p_channel='REDES' then 'entrada_facebook'
    when p_channel='WHATSAPP' then 'entrada_whatsapp'
    when p_channel='INDICACAO' then 'entrada_indicacao'
    when p_channel='IMPORTACAO_LSX' or lower(coalesce(p_source,'')) ~ '(import|base_de_leads|csv)' then 'entrada_importacao'
    when p_channel in ('REVENDA','FRANQUIA') then 'entrada_revenda'
    when p_channel='VENDEDOR' then 'entrada_vendedor'
    when lower(coalesce(p_source,'')) ~ 'e-?mail' then 'entrada_email'
  end
$$;
revoke all on function private.eva_flow_entry_event(text,text,uuid) from public,anon,authenticated,service_role;

-- ── 6. Validação do graph ────────────────────────────────────────────────────────────────────
-- p_strict=false (rascunho): estrutura e tipos. p_strict=true (publicar): também o obrigatório.
create function private.eva_flow_graph_errors(p_graph jsonb, p_strict boolean)
returns jsonb language plpgsql immutable set search_path='' as $$
declare
  v_err text[]:='{}'; n jsonb; e jsonb; c jsonb; v_type text; v_id text; v_label text;
  v_ids text[]:='{}'; v_types jsonb:='{}'::jsonb; v_edge_ids text[]:='{}';
  v_events text[]; v_cond text; v_src_type text; v_gatilhos integer:=0; v_out integer; v_k text; x jsonb;
  v_livres constant text[]:=array['NOVO_LEAD','EM_CONTATO','QUALIFICADO','PROPOSTA','COM_VENDEDOR','PERDIDO'];
  v_campos constant text[]:=array['status_cliente','etapa','produto','vidas','respondeu','pagou','nota','consultou','motivo_cancelamento'];
  v_ops constant text[]:=array['igual','diferente','maior','menor','maior_igual','menor_igual'];
  v_vend_saidas constant text[]:=array['proposta_enviada','perdido','devolver_eva','sla','nao_elegivel'];
  v_criterios constant text[]:=array['b2b_vidas','pediu_humano','reclamacao','revenda','objecao_voltas','link_nao_pago_horas','voltou_sem_fechar','plano_anual_familia','valor_alto','proposta_parada_horas'];
  v_intencoes constant text[]:=array['interesse','objecao','preco','humano','sair'];
  v_int_saidas constant text[]:=array['interesse','objecao','preco','humano','sair','outro','sem_resposta'];
  v_saidas_auto constant text[]:=array['pagou','respondeu','agendou','sair','cancelou'];
begin
  if p_graph is null or jsonb_typeof(p_graph)<>'object' then
    return jsonb_build_array('O fluxo precisa de uma lista de nós e de ligações.');
  end if;
  if jsonb_typeof(p_graph->'nodes') is distinct from 'array'
     or jsonb_typeof(coalesce(p_graph->'edges','[]'::jsonb))<>'array' then
    return jsonb_build_array('O fluxo precisa de uma lista de nós e de ligações.');
  end if;
  if pg_catalog.octet_length(p_graph::text) > 512000 then
    return jsonb_build_array('O fluxo ficou grande demais (limite de 500 KB).');
  end if;
  if jsonb_array_length(p_graph->'nodes') > 200 then v_err:=v_err||'O fluxo pode ter até 200 nós.'::text; end if;
  if jsonb_array_length(coalesce(p_graph->'edges','[]'::jsonb)) > 400 then v_err:=v_err||'O fluxo pode ter até 400 ligações.'::text; end if;
  select array_agg(t.event) into v_events from private.eva_flow_trigger_catalog() t;
  -- "Sai quando" do fluxo inteiro (settings.sai_quando) e de cada nó (config.sai_quando).
  if p_graph ? 'settings' and jsonb_typeof(p_graph->'settings')<>'object' then
    v_err:=v_err||'As regras gerais do fluxo são inválidas.'::text;
  elsif p_graph->'settings' ? 'sai_quando' and (jsonb_typeof(p_graph->'settings'->'sai_quando')<>'array'
      or exists(select 1 from jsonb_array_elements_text(p_graph->'settings'->'sai_quando') i where i.value <> all(v_saidas_auto))) then
    v_err:=v_err||'"Sai quando" aceita: pagou, respondeu, agendou, SAIR e cancelou.'::text;
  end if;

  for n in select value from jsonb_array_elements(p_graph->'nodes') loop
    v_id:=case when jsonb_typeof(n)='object' and jsonb_typeof(n->'id')='string' then n->>'id' end;
    if v_id is null or v_id !~ '^[A-Za-z0-9_-]{1,64}$' then
      v_err:=v_err||'Há um nó sem identificação válida.'::text; continue;
    end if;
    if v_id = any(v_ids) then v_err:=v_err||format('O nó %s aparece duas vezes.', v_id); continue; end if;
    v_ids:=v_ids||v_id;
    v_type:=n->>'type';
    v_label:=coalesce(nullif(btrim(n->>'label'),''), v_id);
    if v_type is null or not (v_type = any(private.eva_flow_node_types())) then
      v_err:=v_err||format('O nó "%s" tem um tipo desconhecido.', v_label); continue;
    end if;
    v_types:=v_types||jsonb_build_object(v_id, v_type);
    if n ? 'label' and (jsonb_typeof(n->'label')<>'string' or char_length(n->>'label')>120) then
      v_err:=v_err||format('O nome do nó "%s" deve ser um texto de até 120 letras.', v_id);
    end if;
    if n ? 'position' and (jsonb_typeof(n->'position')<>'object'
        or jsonb_typeof(n->'position'->'x')<>'number' or jsonb_typeof(n->'position'->'y')<>'number') then
      v_err:=v_err||format('A posição do nó "%s" é inválida.', v_label);
    end if;
    c:=coalesce(n->'config','{}'::jsonb);
    if jsonb_typeof(c)<>'object' then
      v_err:=v_err||format('A configuração do nó "%s" é inválida.', v_label); continue;
    end if;
    if c ? 'sai_quando' and (jsonb_typeof(c->'sai_quando')<>'array'
        or exists(select 1 from jsonb_array_elements_text(c->'sai_quando') i where i.value <> all(v_saidas_auto))) then
      v_err:=v_err||format('"Sai quando" do nó "%s" aceita: pagou, respondeu, agendou, SAIR e cancelou.', v_label);
    end if;
    case v_type
      when 'gatilho' then
        v_gatilhos:=v_gatilhos+1;
        if (c ? 'event' or p_strict) and not coalesce(c->>'event' = any(v_events), false) then
          v_err:=v_err||format('Escolha o que inicia o fluxo no nó "%s".', v_label);
        end if;
        if c ? 'params' and jsonb_typeof(c->'params')<>'object' then
          v_err:=v_err||format('Os detalhes do gatilho "%s" são inválidos.', v_label);
        end if;
        if c->'params' ? 'horas' and not (jsonb_typeof(c->'params'->'horas')='number'
            and (c->'params'->>'horas')::numeric between 1 and 720) then
          v_err:=v_err||format('As horas do gatilho "%s" vão de 1 a 720.', v_label);
        end if;
        if c->'params' ? 'dias' and not (jsonb_typeof(c->'params'->'dias')='number'
            and (c->'params'->>'dias')::numeric between 0 and 90) then
          v_err:=v_err||format('Os dias do gatilho "%s" vão de 0 a 90.', v_label);
        end if;
      when 'agente' then
        if (c ? 'agent_id' or p_strict) and coalesce(c->>'agent_id','') !~ '^[0-9a-fA-F-]{36}$' then
          v_err:=v_err||format('Escolha o agente do nó "%s".', v_label);
        end if;
        if c ? 'objetivo' and (jsonb_typeof(c->'objetivo')<>'string' or char_length(c->>'objetivo')>500) then
          v_err:=v_err||format('O objetivo do agente "%s" deve ter até 500 letras.', v_label);
        end if;
      when 'mensagem' then
        if c ? 'template_key' and coalesce(c->>'template_key','') !~ '^(n2_(horario|codigo|link_portal)|followup:[a-z_]{2,40}:[0-9]{1,2})$' then
          v_err:=v_err||format('O modelo de mensagem do nó "%s" não existe.', v_label);
        end if;
        if c ? 'texto' and (jsonb_typeof(c->'texto')<>'string' or char_length(btrim(c->>'texto')) not between 1 and 1000) then
          v_err:=v_err||format('O texto do nó "%s" deve ter de 1 a 1000 letras.', v_label);
        end if;
        if p_strict and not (c ? 'template_key' or c ? 'texto') then
          v_err:=v_err||format('Escreva o texto ou escolha um modelo no nó "%s".', v_label);
        end if;
        if c ? 'canal' and coalesce(c->>'canal','') not in ('whatsapp','email') then
          v_err:=v_err||format('O canal do nó "%s" é WhatsApp ou e-mail.', v_label);
        end if;
        if c ? 'voz' and jsonb_typeof(c->'voz')<>'boolean' then
          v_err:=v_err||format('A opção de voz do nó "%s" é sim ou não.', v_label);
        end if;
      when 'espera' then
        if c ? 'horas' and not (jsonb_typeof(c->'horas')='number' and (c->>'horas')::numeric > 0 and (c->>'horas')::numeric <= 720) then
          v_err:=v_err||format('A espera "%s" vai de alguns minutos até 720 horas.', v_label);
        end if;
        if c ? 'dias' and not (jsonb_typeof(c->'dias')='number' and (c->>'dias')::numeric between 1 and 90) then
          v_err:=v_err||format('A espera "%s" vai de 1 a 90 dias.', v_label);
        end if;
        if p_strict and not (c ? 'horas' or c ? 'dias') then
          v_err:=v_err||format('Diga quanto tempo a espera "%s" dura.', v_label);
        end if;
      when 'condicao' then
        if (c ? 'campo' or p_strict) and not coalesce(c->>'campo' = any(v_campos), false) then
          v_err:=v_err||format('Escolha o que a condição "%s" confere.', v_label);
        end if;
        if c ? 'operador' and not coalesce(c->>'operador' = any(v_ops), false) then
          v_err:=v_err||format('A comparação da condição "%s" é inválida.', v_label);
        end if;
        if p_strict and c->>'campo' in ('status_cliente','etapa','produto','vidas','nota','motivo_cancelamento') and not (c ? 'valor') then
          v_err:=v_err||format('Diga o valor que a condição "%s" compara.', v_label);
        end if;
      when 'intencao' then
        if c ? 'intencoes' and (jsonb_typeof(c->'intencoes')<>'array' or exists(select 1 from jsonb_array_elements_text(c->'intencoes') i
            where i.value <> all(v_intencoes))) then
          v_err:=v_err||format('As intenções do nó "%s" são: interesse, objeção, preço, humano e SAIR.', v_label);
        end if;
        if c ? 'aguardar_horas' and not (jsonb_typeof(c->'aguardar_horas')='number' and (c->>'aguardar_horas')::numeric between 1 and 168) then
          v_err:=v_err||format('A espera pela resposta no nó "%s" vai de 1 a 168 horas.', v_label);
        end if;
      when 'etapa_crm' then
        if (c ? 'funnel_key' or p_strict) and not coalesce(c->>'funnel_key' = any(v_livres), false) then
          v_err:=v_err||format('O nó "%s" só leva para etapas livres do funil (as outras seguem o status do cliente).', v_label);
        end if;
      when 'financeiro' then
        if (c ? 'acao' or p_strict) and coalesce(c->>'acao','') not in ('gerar_link_pagamento','segunda_via','suspender','reativar') then
          v_err:=v_err||format('Escolha a ação financeira do nó "%s".', v_label);
        end if;
      when 'humano' then
        if c ? 'fila' and (jsonb_typeof(c->'fila')<>'string' or char_length(c->>'fila')>80) then
          v_err:=v_err||format('A fila do nó "%s" é inválida.', v_label);
        end if;
        if c ? 'vendedor' and coalesce(c->>'vendedor','') !~ '^[0-9a-fA-F-]{36}$' then
          v_err:=v_err||format('O vendedor do nó "%s" é inválido.', v_label);
        end if;
      when 'vendedor' then
        if c ? 'criterios' then
          if jsonb_typeof(c->'criterios')<>'array' then
            v_err:=v_err||format('Os critérios do nó "%s" são inválidos.', v_label);
          else
            for x in select value from jsonb_array_elements(c->'criterios') loop
              if jsonb_typeof(x)<>'object' or not coalesce(x->>'tipo' = any(v_criterios), false)
                 or (x ? 'valor' and jsonb_typeof(x->'valor')<>'number') then
                v_err:=v_err||format('Há um critério inválido no nó "%s".', v_label);
              end if;
            end loop;
          end if;
        end if;
        if c ? 'sla_horas' and not (jsonb_typeof(c->'sla_horas')='number' and (c->>'sla_horas')::numeric between 1 and 168) then
          v_err:=v_err||format('O prazo do vendedor no nó "%s" vai de 1 a 168 horas.', v_label);
        end if;
        if c ? 'sla_destino' and coalesce(c->>'sla_destino','') not in ('eva','diretoria') then
          v_err:=v_err||format('Sem ação do vendedor, o nó "%s" volta para a Eva ou sobe para a Diretoria.', v_label);
        end if;
        if c ? 'vendedor_id' and coalesce(c->>'vendedor_id','') !~ '^[0-9a-fA-F-]{36}$' then
          v_err:=v_err||format('O vendedor do nó "%s" é inválido.', v_label);
        end if;
      when 'fim' then
        if (c ? 'resultado' or p_strict) and coalesce(c->>'resultado','') not in ('ganho','perdido','concluido') then
          v_err:=v_err||format('Escolha o resultado do fim "%s".', v_label);
        end if;
      else null;
    end case;
  end loop;

  for e in select value from jsonb_array_elements(coalesce(p_graph->'edges','[]'::jsonb)) loop
    if jsonb_typeof(e)<>'object' or coalesce(e->>'id','') !~ '^[A-Za-z0-9_-]{1,80}$' then
      v_err:=v_err||'Há uma ligação sem identificação válida.'::text; continue;
    end if;
    if e->>'id' = any(v_edge_ids) then v_err:=v_err||format('A ligação %s aparece duas vezes.', e->>'id'); continue; end if;
    v_edge_ids:=v_edge_ids||(e->>'id');
    if not (v_types ? coalesce(e->>'source','')) or not (v_types ? coalesce(e->>'target','')) then
      v_err:=v_err||format('A ligação %s aponta para um nó que não existe.', e->>'id'); continue;
    end if;
    if e->>'source' = e->>'target' then v_err:=v_err||format('A ligação %s liga o nó a ele mesmo.', e->>'id'); end if;
    v_src_type:=v_types->>(e->>'source');
    v_cond:=nullif(btrim(coalesce(e->>'condition','')),'');
    if v_types->>(e->>'target') = 'gatilho' then v_err:=v_err||'Nenhuma ligação chega num gatilho: ele só inicia o fluxo.'::text; end if;
    if v_src_type = 'fim' then v_err:=v_err||'O fim não tem saída.'::text; end if;
    if v_src_type = 'condicao' then
      if (v_cond is not null or p_strict) and coalesce(v_cond,'') not in ('sim','nao') then
        v_err:=v_err||format('A saída %s de uma condição é "sim" ou "não".', e->>'id');
      end if;
    elsif v_src_type = 'vendedor' then
      if (v_cond is not null or p_strict) and not coalesce(v_cond = any(v_vend_saidas), false) then
        v_err:=v_err||format('A saída %s do vendedor é proposta enviada, perdido, devolve para a Eva, prazo estourado ou não elegível.', e->>'id');
      end if;
    elsif v_src_type = 'intencao' then
      if (v_cond is not null or p_strict) and not coalesce(v_cond = any(v_int_saidas), false) then
        v_err:=v_err||format('A saída %s da leitura da resposta é interesse, objeção, preço, humano, SAIR, outro ou sem resposta.', e->>'id');
      end if;
    elsif v_cond is not null then
      v_err:=v_err||format('Só condição, leitura da resposta e vendedor têm saídas com rótulo (ligação %s).', e->>'id');
    end if;
  end loop;

  if p_strict then
    if v_gatilhos = 0 then v_err:=v_err||'O fluxo precisa de pelo menos um gatilho.'::text; end if;
    foreach v_k in array v_ids loop
      select count(*) into v_out from jsonb_array_elements(coalesce(p_graph->'edges','[]'::jsonb)) e2 where e2.value->>'source' = v_k;
      if v_types->>v_k <> 'fim' and v_out = 0 then
        v_err:=v_err||format('O nó "%s" não tem saída (termine com um nó de fim).', v_k);
      end if;
      if v_types->>v_k = 'intencao' and (select count(*) from jsonb_array_elements(p_graph->'edges') e2
          where e2.value->>'source'=v_k and e2.value->>'condition' in ('outro','sem_resposta')) = 0 then
        v_err:=v_err||format('A leitura da resposta "%s" precisa da saída "outro" ou "sem resposta".', v_k);
      end if;
      if v_types->>v_k not in ('condicao','vendedor','intencao') and v_out > 1 then
        v_err:=v_err||format('O nó "%s" tem mais de uma saída; use uma condição para dividir.', v_k);
      end if;
      if v_types->>v_k = 'condicao' and (
          (select count(*) from jsonb_array_elements(p_graph->'edges') e2 where e2.value->>'source'=v_k and e2.value->>'condition'='sim') <> 1
          or (select count(*) from jsonb_array_elements(p_graph->'edges') e2 where e2.value->>'source'=v_k and e2.value->>'condition'='nao') <> 1) then
        v_err:=v_err||format('A condição "%s" precisa de uma saída "sim" e uma "não".', v_k);
      end if;
      if v_types->>v_k = 'vendedor' and (select count(*) from jsonb_array_elements(p_graph->'edges') e2
          where e2.value->>'source'=v_k and e2.value->>'condition'='devolver_eva') = 0 then
        v_err:=v_err||format('O vendedor "%s" precisa da saída "devolve para a Eva".', v_k);
      end if;
    end loop;
  end if;
  return to_jsonb(v_err);
end $$;
revoke all on function private.eva_flow_graph_errors(jsonb,boolean) from public,anon,authenticated,service_role;

-- ── 7. Navegação no graph ────────────────────────────────────────────────────────────────────
create function private.eva_flow_node(p_graph jsonb, p_node text)
returns jsonb language sql immutable set search_path='' as $$
  select n.value from jsonb_array_elements(coalesce(p_graph->'nodes','[]'::jsonb)) n where n.value->>'id'=p_node limit 1
$$;
revoke all on function private.eva_flow_node(jsonb,text) from public,anon,authenticated,service_role;

-- Próximo nó: a saída com o rótulo pedido; sem rótulo, a saída sem rótulo (ou a única).
create function private.eva_flow_next(p_graph jsonb, p_node text, p_condition text default null)
returns text language sql immutable set search_path='' as $$
  select e.value->>'target' from jsonb_array_elements(coalesce(p_graph->'edges','[]'::jsonb)) e
   where e.value->>'source'=p_node
     and (case when p_condition is null then nullif(btrim(coalesce(e.value->>'condition','')),'') is null
               else e.value->>'condition'=p_condition end)
   order by e.value->>'id' limit 1
$$;
revoke all on function private.eva_flow_next(jsonb,text,text) from public,anon,authenticated,service_role;

create function private.eva_flow_sends_messages(p_graph jsonb)
returns boolean language sql immutable set search_path='' as $$
  select exists(select 1 from jsonb_array_elements(coalesce(p_graph->'nodes','[]'::jsonb)) n
    where n.value->>'type' in ('mensagem','agente','humano','vendedor')
       or (n.value->>'type'='financeiro' and n.value->'config'->>'acao' in ('gerar_link_pagamento','segunda_via')))
$$;
revoke all on function private.eva_flow_sends_messages(jsonb) from public,anon,authenticated,service_role;

-- ── 8. Regras compartilhadas pelo simulador e pelo executor ──────────────────────────────────
-- Os dois usam as MESMAS funções sobre "fatos" do lead: o simulador recebe os fatos fictícios;
-- o executor monta os fatos reais (20261029400100). Assim a simulação mostra o que aconteceria.
create function private.eva_flow_condition_eval(p_config jsonb, p_facts jsonb)
returns boolean language plpgsql immutable set search_path='' as $$
declare v_campo text:=p_config->>'campo'; v_op text:=coalesce(p_config->>'operador','igual');
  v_val jsonb:=p_config->'valor'; v_fact jsonb; v_a numeric; v_b numeric;
begin
  v_fact:=p_facts->v_campo;
  if v_campo in ('respondeu','pagou','consultou') then
    return case when v_op='diferente' then coalesce((v_fact)::text,'false')::boolean is distinct from coalesce((v_val)::text,'true')::boolean
                else coalesce((v_fact)::text,'false')::boolean = coalesce((v_val)::text,'true')::boolean end;
  end if;
  if v_fact is null or jsonb_typeof(v_fact)='null' then return v_op='diferente'; end if;
  if v_campo in ('vidas','nota') or (jsonb_typeof(v_fact)='number' and jsonb_typeof(v_val)='number') then
    begin
      v_a:=(v_fact#>>'{}')::numeric; v_b:=(v_val#>>'{}')::numeric;
    exception when others then return false;
    end;
    return case v_op when 'igual' then v_a=v_b when 'diferente' then v_a<>v_b when 'maior' then v_a>v_b
      when 'menor' then v_a<v_b when 'maior_igual' then v_a>=v_b when 'menor_igual' then v_a<=v_b else false end;
  end if;
  return case v_op when 'diferente' then upper(v_fact#>>'{}') <> upper(coalesce(v_val#>>'{}',''))
    else upper(v_fact#>>'{}') = upper(coalesce(v_val#>>'{}','')) end;
end $$;
revoke all on function private.eva_flow_condition_eval(jsonb,jsonb) from public,anon,authenticated,service_role;

-- Critérios padrão do nó vendedor (contrato, 26/10). A Eva vende sozinha; o vendedor entra só:
--   na hora: B2B com 5+ vidas, pediu uma pessoa, reclamação, lead de revenda/franquia;
--   depois que a Eva tentou: objeção em 3 voltas, link não pago em 48 h (depois da recuperação
--   de 30 min e 24 h), cliente que voltou 3 vezes sem fechar;
--   opcional, desligado: plano anual ou família com 4+ vidas.
create function private.eva_flow_vendedor_criterios_padrao()
returns table(tipo text, valor numeric, momento text, ativo boolean, label text)
language sql immutable set search_path='' as $$
  values
    ('b2b_vidas',5::numeric,'na_hora',true,'Empresa com 5 ou mais vidas'),
    ('pediu_humano',null,'na_hora',true,'Pediu para falar com uma pessoa'),
    ('reclamacao',null,'na_hora',true,'Reclamação ou insatisfação'),
    ('revenda',null,'na_hora',true,'Lead de revenda ou franquia'),
    ('objecao_voltas',3,'apos_tentativa',true,'Objeção não resolvida em 3 voltas'),
    ('link_nao_pago_horas',48,'apos_tentativa',true,'Link não pago em 48 h'),
    ('voltou_sem_fechar',3,'apos_tentativa',true,'Voltou 3 vezes sem fechar'),
    ('plano_anual_familia',4,'opcional',false,'Plano anual ou família com 4 ou mais vidas')
$$;
revoke all on function private.eva_flow_vendedor_criterios_padrao() from public,anon,authenticated,service_role;

-- Vendedor: entra se QUALQUER critério ativo bate. Sem critérios no nó, valem os padrão;
-- config.sempre=true entra sempre. Devolve o motivo (ou null).
create function private.eva_flow_vendedor_criterio(p_config jsonb, p_facts jsonb)
returns text language plpgsql immutable set search_path='' as $$
declare x jsonb; v numeric; v_list jsonb;
begin
  if coalesce((p_config->>'sempre')::boolean,false) then return 'sempre'; end if;
  v_list:=case when jsonb_typeof(p_config->'criterios')='array' and jsonb_array_length(p_config->'criterios')>0 then p_config->'criterios'
    else (select jsonb_agg(jsonb_build_object('tipo',d.tipo,'valor',d.valor,'ativo',d.ativo)) from private.eva_flow_vendedor_criterios_padrao() d) end;
  for x in select value from jsonb_array_elements(v_list) loop
    continue when coalesce((x->>'ativo')::boolean,true)=false;
    v:=case when jsonb_typeof(x->'valor')='number' then (x->>'valor')::numeric end;
    if x->>'tipo'='b2b_vidas' and coalesce((p_facts->>'vidas')::numeric,0) >= coalesce(v,5) then return 'b2b_vidas'; end if;
    if x->>'tipo'='pediu_humano' and coalesce((p_facts->>'pediu_humano')::boolean,false) then return 'pediu_humano'; end if;
    if x->>'tipo'='reclamacao' and coalesce((p_facts->>'reclamacao')::boolean,false) then return 'reclamacao'; end if;
    if x->>'tipo'='revenda' and coalesce((p_facts->>'revenda')::boolean,false) then return 'revenda'; end if;
    if x->>'tipo'='objecao_voltas' and coalesce((p_facts->>'objecao_voltas')::numeric,0) >= coalesce(v,3) then return 'objecao_voltas'; end if;
    if x->>'tipo'='link_nao_pago_horas' and coalesce((p_facts->>'link_nao_pago_horas')::numeric,0) >= coalesce(v,48) then return 'link_nao_pago'; end if;
    if x->>'tipo'='voltou_sem_fechar' and coalesce((p_facts->>'voltou_vezes')::numeric,0) >= coalesce(v,3)
       and not coalesce((p_facts->>'pagou')::boolean,false) then return 'voltou_sem_fechar'; end if;
    if x->>'tipo'='plano_anual_familia' and (coalesce((p_facts->>'plano_anual')::boolean,false)
       or coalesce((p_facts->>'vidas')::numeric,0) >= coalesce(v,4)) then return 'plano_anual_familia'; end if;
    if x->>'tipo'='valor_alto' and coalesce((p_facts->>'valor')::numeric,0) >= coalesce(v,1000) then return 'valor_alto'; end if;
    if x->>'tipo'='proposta_parada_horas' and coalesce((p_facts->>'proposta_parada_horas')::numeric,0) >= coalesce(v,24) then return 'proposta_parada'; end if;
  end loop;
  return null;
end $$;
revoke all on function private.eva_flow_vendedor_criterio(jsonb,jsonb) from public,anon,authenticated,service_role;

-- Horas de espera de um nó "espera".
create function private.eva_flow_wait_interval(p_config jsonb)
returns interval language sql immutable set search_path='' as $$
  select case
    when jsonb_typeof(p_config->'dias')='number' then make_interval(days => greatest(1, least(90, (p_config->>'dias')::integer)))
    when jsonb_typeof(p_config->'horas')='number' then make_interval(secs => greatest(60, least(720*3600, ((p_config->>'horas')::numeric*3600)::integer)))
    else interval '1 hour' end
$$;
revoke all on function private.eva_flow_wait_interval(jsonb) from public,anon,authenticated,service_role;

-- Bloqueios de envio e de cobrança a partir dos fatos (o executor ainda confere na hora do envio).
create function private.eva_flow_effect_block(p_type text, p_config jsonb, p_facts jsonb)
returns text language sql immutable set search_path='' as $$
  select case
    when p_type='financeiro' and p_config->>'acao' in ('gerar_link_pagamento','segunda_via')
         and coalesce(p_facts->>'status_cliente','') in ('CORTESIA','DEGUSTACAO','DEPENDENTE','CANCELADO')
      then 'nao_cobrado'
    when p_type in ('mensagem','agente','humano','vendedor')
         or (p_type='financeiro' and p_config->>'acao' in ('gerar_link_pagamento','segunda_via')) then
      case when coalesce((p_facts->>'optout')::boolean,false) then 'pediu_para_sair'
           when coalesce(p_facts->>'status_cliente','')='CANCELADO' and p_type<>'humano' then 'cliente_cancelado'
           when coalesce((p_facts->>'tem_conversa')::boolean,true)=false then 'sem_conversa'
      end
  end
$$;
revoke all on function private.eva_flow_effect_block(text,jsonb,jsonb) from public,anon,authenticated,service_role;

create function private.eva_flow_reason_label(p_reason text)
returns text language sql immutable set search_path='' as $$
  select case p_reason
    when 'nao_cobrado' then 'Não é cobrado (cortesia, degustação, dependente ou cancelado).'
    when 'pediu_para_sair' then 'Pediu para sair (SAIR): não recebe mensagem.'
    when 'cliente_cancelado' then 'Cliente cancelado não recebe mensagem.'
    when 'sem_conversa' then 'Sem conversa com a Eva: nunca mandamos para contato frio.'
    when 'fora_da_janela' then 'Fora da janela de 8h às 20h: fica para as 8h.'
    when 'limite_do_chip' then 'O chip chegou ao limite do dia: tenta mais tarde.'
    when 'email_em_preparacao' then 'Envio por e-mail ainda em preparação.'
    when 'encaminhado_financeiro' then 'Encaminhado ao financeiro (não é feito sozinho).'
    when 'sem_cobranca_aberta' then 'Não há cobrança em aberto.'
    when 'etapa_segue_status' then 'A etapa segue o status do cliente.'
    when 'nao_elegivel' then 'Não bate com os critérios do vendedor.'
    when 'intervalo_minimo' then 'A Eva acabou de falar com o cliente: espera 15 minutos.'
    when 'saida_automatica' then 'Objetivo alcançado: o cliente saiu do fluxo na hora.'
    else p_reason end
$$;
revoke all on function private.eva_flow_reason_label(text) from public,anon,authenticated,service_role;

-- Próximo horário de envio: null se o momento já está dentro de 8h-20h (São Paulo).
create function private.eva_flow_window_next(p_now timestamptz)
returns timestamptz language sql stable set search_path='' as $$
  select case
    when (p_now at time zone 'America/Sao_Paulo')::time < time '08:00'
      then ((p_now at time zone 'America/Sao_Paulo')::date + time '08:00') at time zone 'America/Sao_Paulo'
    when (p_now at time zone 'America/Sao_Paulo')::time >= time '20:00'
      then ((p_now at time zone 'America/Sao_Paulo')::date + 1 + time '08:00') at time zone 'America/Sao_Paulo'
  end
$$;
revoke all on function private.eva_flow_window_next(timestamptz) from public,anon,authenticated,service_role;

-- Soma horas úteis (8h às 20h, São Paulo) a um momento: o prazo (SLA) do vendedor.
create function private.eva_flow_add_business_hours(p_from timestamptz, p_hours numeric)
returns timestamptz language plpgsql stable set search_path='' as $$
declare v_t timestamptz:=coalesce(private.eva_flow_window_next(p_from), p_from); v_left numeric:=greatest(0,coalesce(p_hours,0))*3600;
  v_end timestamptz; v_avail numeric; v_i integer:=0;
begin
  while v_left > 0 and v_i < 400 loop
    v_i:=v_i+1;
    v_end:=((v_t at time zone 'America/Sao_Paulo')::date + time '20:00') at time zone 'America/Sao_Paulo';
    v_avail:=extract(epoch from v_end - v_t);
    if v_avail >= v_left then return v_t + make_interval(secs => v_left); end if;
    v_left:=v_left - greatest(v_avail,0);
    v_t:=private.eva_flow_window_next(v_end);
  end loop;
  return v_t;
end $$;
revoke all on function private.eva_flow_add_business_hours(timestamptz,numeric) from public,anon,authenticated,service_role;

-- Espera inteligente: o fim da espera cai dentro de 8h-20h e, se o cliente tem um horário em que
-- costuma responder (p_pref_hour entre 8 e 19), no próximo desse horário (no máximo 24 h depois).
create function private.eva_flow_smart_wake(p_target timestamptz, p_pref_hour integer, p_smart boolean default true)
returns timestamptz language plpgsql stable set search_path='' as $$
declare v_local timestamp:=p_target at time zone 'America/Sao_Paulo'; v_cand timestamp;
begin
  if not coalesce(p_smart,true) then return p_target; end if;
  if p_pref_hour between 8 and 19 then
    v_cand:=v_local::date + make_time(p_pref_hour,0,0);
    if v_cand < v_local then v_cand:=v_cand + interval '1 day'; end if;
    return v_cand at time zone 'America/Sao_Paulo';
  end if;
  return coalesce(private.eva_flow_window_next(p_target), p_target);
end $$;
revoke all on function private.eva_flow_smart_wake(timestamptz,integer,boolean) from public,anon,authenticated,service_role;

-- Saída automática por objetivo: o fluxo (settings.sai_quando) ou o nó atual (config.sai_quando)
-- declaram quando o lead sai; devolve o objetivo alcançado ou null.
create function private.eva_flow_exit_reason(p_graph jsonb, p_node jsonb, p_facts jsonb)
returns text language sql immutable set search_path='' as $$
  select x.k from (
    select value k from jsonb_array_elements_text(case when jsonb_typeof(p_graph->'settings'->'sai_quando')='array' then p_graph->'settings'->'sai_quando' else '[]'::jsonb end)
    union
    select value from jsonb_array_elements_text(case when jsonb_typeof(p_node->'config'->'sai_quando')='array' then p_node->'config'->'sai_quando' else '[]'::jsonb end)) x
  where (x.k='pagou' and coalesce((p_facts->>'pagou')::boolean,false))
     or (x.k='respondeu' and coalesce((p_facts->>'respondeu')::boolean,false))
     or (x.k='agendou' and coalesce((p_facts->>'agendou')::boolean,false))
     or (x.k='sair' and coalesce((p_facts->>'optout')::boolean,false))
     or (x.k='cancelou' and coalesce(p_facts->>'status_cliente','')='CANCELADO')
  order by array_position(array['sair','cancelou','pagou','agendou','respondeu'], x.k) limit 1
$$;
revoke all on function private.eva_flow_exit_reason(jsonb,jsonb,jsonb) from public,anon,authenticated,service_role;

create function private.eva_flow_exit_result(p_reason text)
returns text language sql immutable set search_path='' as $$
  select case p_reason when 'pagou' then 'ganho' when 'sair' then 'perdido' when 'cancelou' then 'perdido' else 'concluido' end
$$;
revoke all on function private.eva_flow_exit_result(text) from public,anon,authenticated,service_role;

-- Leitura da resposta sem IA (regras): SAIR e casos claros. O que sobra vai para o gpt-4o-mini
-- no executor; no simulador, sobra "outro".
create function private.eva_flow_intent_rule(p_text text)
returns text language sql immutable set search_path='' as $$
  select case
    when t ~ '^\s*(sair|parar|pare|stop|remover|descadastrar)\s*[.!]*\s*$' or t ~ '(nao|não) (quero|desejo) (mais )?(receber|mensagens?)' then 'sair'
    when t ~ '(falar com|quero|chama|chamar) (um |uma |o |a )?(humano|atendente|pessoa|vendedor|consultor)' then 'humano'
    when t ~ '(quanto (custa|e|é|fica)|qual (o )?(valor|preco|preço)|\mpre[cç]o\M|\mvalores?\M|mensalidade)' then 'preco'
    when t ~ '(caro|vou pensar|depois eu|(ja|já) tenho|sem dinheiro|n(a|ã)o confio|desconto)' then 'objecao'
    when t ~ '^\s*(sim|quero|tenho interesse|pode mandar|como (faço|faco)|bora|vamos)\M' then 'interesse'
  end
  from (select lower(coalesce(p_text,'')) t) x
$$;
revoke all on function private.eva_flow_intent_rule(text) from public,anon,authenticated,service_role;

create function private.eva_flow_duration_label(p_hours numeric)
returns text language sql immutable set search_path='' as $$
  select case when coalesce(p_hours,0) <= 0 then 'na hora'
    when p_hours < 1 then round(p_hours*60)::text||' min'
    when p_hours < 24 then round(p_hours,1)::text||' h'
    else floor(p_hours/24)::text||' d'||case when round(mod(p_hours,24)) > 0 then ' '||round(mod(p_hours,24))::text||' h' else '' end end
$$;
revoke all on function private.eva_flow_duration_label(numeric) from public,anon,authenticated,service_role;

-- ── 9. Leitura de um fluxo ───────────────────────────────────────────────────────────────────
create function private.eva_flow_json(p_flow uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object(
    'id', f.id, 'empresaId', f.empresa_id, 'productKey', f.product_key, 'name', f.name, 'kind', f.kind,
    'systemKey', f.system_key, 'status', f.status, 'currentVersionId', f.current_version_id,
    'publishedAt', f.published_at, 'createdAt', f.created_at, 'updatedAt', f.updated_at,
    'executa', f.kind='CUSTOM',
    'execucaoLigada', private.eva_flow_execution_enabled(f.empresa_id),
    'currentVersion', (select v.version from public.eva_flow_versions v where v.id=f.current_version_id),
    'latestVersion', (select max(v.version) from public.eva_flow_versions v where v.flow_id=f.id),
    'runsAtivos', (select count(*) from public.eva_flow_runs r where r.flow_id=f.id and r.status in ('ATIVO','ESPERANDO')),
    'runsTotal', (select count(*) from public.eva_flow_runs r where r.flow_id=f.id))
  from public.eva_flows f where f.id=p_flow
$$;
revoke all on function private.eva_flow_json(uuid) from public,anon,authenticated,service_role;

create function public.eva_flows_list(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  perform private.eva_flows_assert_diretoria(p_empresa);
  return coalesce((select jsonb_agg(private.eva_flow_json(f.id) order by f.kind desc, f.name)
    from public.eva_flows f where f.empresa_id=p_empresa), '[]'::jsonb);
end $$;
revoke all on function public.eva_flows_list(uuid) from public,anon,service_role;
grant execute on function public.eva_flows_list(uuid) to authenticated;

create function public.eva_flow_get(p_flow uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare f public.eva_flows; v_latest public.eva_flow_versions; v_current public.eva_flow_versions;
begin
  select * into f from public.eva_flows where id=p_flow;
  if f.id is null then raise exception 'Fluxo não encontrado.' using errcode='P0002', hint='fluxo_nao_encontrado'; end if;
  perform private.eva_flows_assert_diretoria(f.empresa_id);
  select * into v_latest from public.eva_flow_versions where flow_id=f.id order by version desc limit 1;
  select * into v_current from public.eva_flow_versions where id=f.current_version_id;
  return private.eva_flow_json(f.id) || jsonb_build_object(
    'draft', case when v_latest.id is null then null else jsonb_build_object('id',v_latest.id,'version',v_latest.version,
      'graph',v_latest.graph,'note',v_latest.note,'createdAt',v_latest.created_at,
      'errosParaPublicar', private.eva_flow_graph_errors(v_latest.graph,true)) end,
    'published', case when v_current.id is null then null else jsonb_build_object('id',v_current.id,'version',v_current.version,
      'graph',v_current.graph,'note',v_current.note,'createdAt',v_current.created_at) end,
    'versions', coalesce((select jsonb_agg(jsonb_build_object('id',x.id,'version',x.version,'note',x.note,'graph',x.graph,
        'createdAt',x.created_at,'createdBy',x.created_by,'publicada',x.id=f.current_version_id) order by x.version desc)
      from (select * from public.eva_flow_versions v where v.flow_id=f.id order by v.version desc limit 30) x), '[]'::jsonb));
end $$;
revoke all on function public.eva_flow_get(uuid) from public,anon,service_role;
grant execute on function public.eva_flow_get(uuid) to authenticated;

-- ── 10. Criar, salvar rascunho, publicar, pausar ─────────────────────────────────────────────
create function private.eva_flow_default_graph()
returns jsonb language sql immutable set search_path='' as $$
  select jsonb_build_object(
    'nodes', jsonb_build_array(
      jsonb_build_object('id','inicio','type','gatilho','label','Início','position',jsonb_build_object('x',0,'y',0),
        'config',jsonb_build_object('event','manual','params','{}'::jsonb)),
      jsonb_build_object('id','fim','type','fim','label','Fim','position',jsonb_build_object('x',0,'y',160),
        'config',jsonb_build_object('resultado','concluido'))),
    'edges', jsonb_build_array(jsonb_build_object('id','e-inicio-fim','source','inicio','target','fim')))
$$;
revoke all on function private.eva_flow_default_graph() from public,anon,authenticated,service_role;

-- p_kind/p_system_key/p_graph são opcionais (a frente W4 cria os fluxos SISTEMA; idempotente
-- pelo system_key: chamar de novo devolve o que já existe).
create function public.eva_flow_create(p_empresa uuid, p_name text, p_product text default 'MOBIMEDICAL',
  p_kind text default 'CUSTOM', p_system_key text default null, p_graph jsonb default null)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_flow uuid; v_product text:=upper(btrim(coalesce(p_product,'MOBIMEDICAL'))); v_errs jsonb;
  v_kind text:=upper(coalesce(p_kind,'CUSTOM')); v_key text:=nullif(upper(btrim(coalesce(p_system_key,''))),'');
begin
  perform private.eva_flows_assert_diretoria(p_empresa);
  if char_length(btrim(coalesce(p_name,''))) not between 2 and 120 then
    raise exception 'Dê um nome de 2 a 120 letras ao fluxo.' using errcode='22023', hint='fluxo_nome';
  end if;
  if v_product !~ '^[A-Z0-9_]{2,40}$' then
    raise exception 'Produto inválido.' using errcode='22023', hint='fluxo_produto';
  end if;
  if v_kind not in ('SISTEMA','CUSTOM') or ((v_kind='SISTEMA') <> (v_key is not null)) then
    raise exception 'Fluxo do sistema precisa da chave do sistema; fluxo novo não tem.' using errcode='22023', hint='fluxo_tipo';
  end if;
  if v_key is not null then
    select id into v_flow from public.eva_flows where empresa_id=p_empresa and product_key=v_product and system_key=v_key;
    if v_flow is not null then return private.eva_flow_json(v_flow) || jsonb_build_object('replayed',true); end if;
  end if;
  v_errs:=private.eva_flow_graph_errors(coalesce(p_graph, private.eva_flow_default_graph()), false);
  if jsonb_array_length(v_errs) > 0 then
    raise exception '%', v_errs->>0 using errcode='22023', hint='fluxo_invalido', detail=v_errs::text;
  end if;
  insert into public.eva_flows(empresa_id, product_key, name, kind, system_key, created_by)
  values (p_empresa, v_product, btrim(p_name), v_kind, v_key, auth.uid()) returning id into v_flow;
  insert into public.eva_flow_versions(flow_id, empresa_id, version, graph, note, created_by)
  values (v_flow, p_empresa, 1, coalesce(p_graph, private.eva_flow_default_graph()), 'Versão inicial', auth.uid());
  return private.eva_flow_json(v_flow) || jsonb_build_object('replayed',false);
end $$;
revoke all on function public.eva_flow_create(uuid,text,text,text,text,jsonb) from public,anon,service_role;
grant execute on function public.eva_flow_create(uuid,text,text,text,text,jsonb) to authenticated;

create function public.eva_flow_save_draft(p_flow uuid, p_graph jsonb, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare f public.eva_flows; v_errs jsonb; v_version integer; v_id uuid;
begin
  select * into f from public.eva_flows where id=p_flow for update;
  if f.id is null then raise exception 'Fluxo não encontrado.' using errcode='P0002', hint='fluxo_nao_encontrado'; end if;
  perform private.eva_flows_assert_diretoria(f.empresa_id);
  if p_note is not null and char_length(p_note) > 500 then
    raise exception 'A anotação da versão tem até 500 letras.' using errcode='22023', hint='fluxo_nota';
  end if;
  v_errs:=private.eva_flow_graph_errors(p_graph, false);
  if jsonb_array_length(v_errs) > 0 then
    raise exception '%', v_errs->>0 using errcode='22023', hint='fluxo_invalido', detail=v_errs::text;
  end if;
  select coalesce(max(version),0)+1 into v_version from public.eva_flow_versions where flow_id=f.id;
  insert into public.eva_flow_versions(flow_id, empresa_id, version, graph, note, created_by)
  values (f.id, f.empresa_id, v_version, p_graph, nullif(btrim(coalesce(p_note,'')),''), auth.uid()) returning id into v_id;
  update public.eva_flows set updated_at=now() where id=f.id;
  return jsonb_build_object('ok',true,'flowId',f.id,'versionId',v_id,'version',v_version,
    'errosParaPublicar', private.eva_flow_graph_errors(p_graph,true), 'externalEffects',false);
end $$;
revoke all on function public.eva_flow_save_draft(uuid,jsonb,text) from public,anon,service_role;
grant execute on function public.eva_flow_save_draft(uuid,jsonb,text) to authenticated;

create function public.eva_flow_publish(p_flow uuid, p_version uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare f public.eva_flows; v public.eva_flow_versions; v_errs jsonb; v_agent text;
begin
  select * into f from public.eva_flows where id=p_flow for update;
  if f.id is null then raise exception 'Fluxo não encontrado.' using errcode='P0002', hint='fluxo_nao_encontrado'; end if;
  perform private.eva_flows_assert_diretoria(f.empresa_id);
  select * into v from public.eva_flow_versions where id=p_version and flow_id=f.id;
  if v.id is null then raise exception 'Versão não encontrada neste fluxo.' using errcode='P0002', hint='fluxo_versao_nao_encontrada'; end if;
  v_errs:=private.eva_flow_graph_errors(v.graph, true);
  if jsonb_array_length(v_errs) > 0 then
    raise exception '%', v_errs->>0 using errcode='22023', hint='fluxo_invalido', detail=v_errs::text;
  end if;
  -- Agente e vendedor citados existem, estão ativos e são desta empresa.
  for v_agent in select n.value->'config'->>'agent_id' from jsonb_array_elements(v.graph->'nodes') n where n.value->>'type'='agente' loop
    if not exists(select 1 from public.agents a where a.id=v_agent::uuid and a.empresa_id=f.empresa_id and a.status::text='active') then
      raise exception 'Um agente do fluxo não está ativo nesta empresa.' using errcode='22023', hint='fluxo_agente_invalido';
    end if;
  end loop;
  for v_agent in select coalesce(n.value->'config'->>'vendedor_id', n.value->'config'->>'vendedor') from jsonb_array_elements(v.graph->'nodes') n
      where n.value->>'type' in ('vendedor','humano') and coalesce(n.value->'config'->>'vendedor_id', n.value->'config'->>'vendedor') is not null loop
    if not coalesce(private.eva_is_member(f.empresa_id, v_agent::uuid), false) then
      raise exception 'O vendedor escolhido não faz parte desta empresa.' using errcode='22023', hint='fluxo_vendedor_invalido';
    end if;
  end loop;
  update public.eva_flows set status='PUBLICADO', current_version_id=v.id, published_at=now(), published_by=auth.uid(), updated_at=now()
   where id=f.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
  values (f.empresa_id, 'flow', f.id, 'flow.published',
    jsonb_build_object('version', v.version, 'version_id', v.id, 'previous_status', f.status, 'kind', f.kind, 'external_effects', false), auth.uid());
  return private.eva_flow_json(f.id) || jsonb_build_object('ok',true,'externalEffects',false);
end $$;
revoke all on function public.eva_flow_publish(uuid,uuid) from public,anon,service_role;
grant execute on function public.eva_flow_publish(uuid,uuid) to authenticated;

-- Pausar: o executor deixa de avançar os leads deste fluxo (eles ficam onde estão e voltam a
-- andar quando o fluxo for publicado de novo). Nada é apagado.
create function public.eva_flow_pause(p_flow uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare f public.eva_flows;
begin
  select * into f from public.eva_flows where id=p_flow for update;
  if f.id is null then raise exception 'Fluxo não encontrado.' using errcode='P0002', hint='fluxo_nao_encontrado'; end if;
  perform private.eva_flows_assert_diretoria(f.empresa_id);
  if f.status='PAUSADO' then return private.eva_flow_json(f.id) || jsonb_build_object('ok',true,'replayed',true); end if;
  update public.eva_flows set status='PAUSADO', updated_at=now() where id=f.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
  values (f.empresa_id, 'flow', f.id, 'flow.paused', jsonb_build_object('previous_status', f.status, 'external_effects', false), auth.uid());
  return private.eva_flow_json(f.id) || jsonb_build_object('ok',true,'replayed',false);
end $$;
revoke all on function public.eva_flow_pause(uuid) from public,anon,service_role;
grant execute on function public.eva_flow_pause(uuid) to authenticated;

-- ── 11. Simular (sem efeito nenhum) ──────────────────────────────────────────────────────────
-- Lê o graph e devolve os passos que aconteceriam com um lead fictício, com o tempo previsto de
-- cada um (horasDesdeInicio, tempoPrevisto e previstoEm). Não grava nada, não lê dado de cliente
-- e não chama nenhum provedor. Usa as MESMAS regras do executor (condição, critérios do vendedor,
-- bloqueios, janela, espera inteligente, saída automática, leitura da resposta). Campos aceitos
-- em p_lead_ficticio:
--   evento, nome, status_cliente, etapa, produto, vidas, respondeu, pagou, agendou, optout,
--   tem_conversa, hora (0 a 23, hora de início), hora_preferida (8 a 19), cliente_chamou (o
--   cliente escreveu e espera resposta: a Eva responde na hora, sem esperar a janela),
--   resposta (texto) ou intencao, pediu_humano, reclamacao, objecao_voltas,
--   link_nao_pago_horas, voltou_vezes, plano_anual, valor, proposta_parada_horas, revenda,
--   vendedor_acao ('proposta' | 'perdido' | 'devolver' | 'nada').
create function public.eva_flow_simulate(p_flow uuid, p_version uuid default null, p_lead_ficticio jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare f public.eva_flows; v public.eva_flow_versions; g jsonb; lf jsonb:=coalesce(p_lead_ficticio,'{}'::jsonb);
  v_steps jsonb:='[]'::jsonb; v_node text; n jsonb; c jsonb; v_type text; v_next text; v_cond text; v_block text;
  v_t0 timestamptz; v_t timestamptz; v_i integer:=0; v_res text; v_txt text; v_crit text; v_acao text; v_nome text;
  v_label text; v_status text; v_pref integer; v_reativo boolean; v_exit text; v_w timestamptz; v_int text;
begin
  select * into f from public.eva_flows where id=p_flow;
  if f.id is null then raise exception 'Fluxo não encontrado.' using errcode='P0002', hint='fluxo_nao_encontrado'; end if;
  perform private.eva_flows_assert_diretoria(f.empresa_id);
  if jsonb_typeof(lf) is distinct from 'object' then
    raise exception 'O lead de teste é inválido.' using errcode='22023', hint='fluxo_lead_teste';
  end if;
  select * into v from public.eva_flow_versions where flow_id=f.id
    and id=coalesce(p_version, f.current_version_id, (select x.id from public.eva_flow_versions x where x.flow_id=f.id order by x.version desc limit 1));
  if v.id is null then raise exception 'Versão não encontrada neste fluxo.' using errcode='P0002', hint='fluxo_versao_nao_encontrada'; end if;
  g:=v.graph;
  v_nome:=coalesce(nullif(btrim(lf->>'nome'),''),'cliente');
  v_t0:=case when jsonb_typeof(lf->'hora')='number'
    then ((now() at time zone 'America/Sao_Paulo')::date + make_time(greatest(0,least(23,(lf->>'hora')::integer)),0,0)) at time zone 'America/Sao_Paulo'
    else date_trunc('minute', now()) end;
  v_t:=v_t0;
  v_pref:=case when jsonb_typeof(lf->'hora_preferida')='number' then (lf->>'hora_preferida')::integer end;
  v_reativo:=coalesce((lf->>'cliente_chamou')::boolean,false);
  v_status:=upper(coalesce(lf->>'status_cliente','OPORTUNIDADE'));
  lf:=lf||jsonb_build_object('status_cliente',v_status);

  select n2.value->>'id' into v_node from jsonb_array_elements(g->'nodes') with ordinality n2(value, ordinality)
   where n2.value->>'type'='gatilho' and (lf->>'evento' is null or n2.value->'config'->>'event'=lf->>'evento')
   order by n2.ordinality limit 1;
  if v_node is null then
    return jsonb_build_object('simulado',true,'externalEffects',false,'steps','[]'::jsonb,'resultado',null,
      'aviso','Nenhum gatilho deste fluxo começa com esse evento.','avisos',private.eva_flow_graph_errors(g,true));
  end if;

  while v_node is not null and v_i < 60 loop
    v_i:=v_i+1;
    n:=private.eva_flow_node(g, v_node);
    if n is null then exit; end if;
    v_type:=n->>'type'; c:=coalesce(n->'config','{}'::jsonb);
    v_label:=coalesce(nullif(n->>'label',''), v_node);
    v_res:='OK'; v_txt:=null; v_cond:=null;
    -- Saída automática: o objetivo já aconteceu.
    v_exit:=private.eva_flow_exit_reason(g, n, lf);
    if v_exit is not null then
      v_steps:=v_steps||jsonb_build_object('ordem',v_i,'nodeId',v_node,'type',v_type,'label',v_label,'status','SAIDA',
        'motivo',private.eva_flow_reason_label('saida_automatica')||' ('||v_exit||')',
        'horasDesdeInicio',round(extract(epoch from v_t-v_t0)/3600,2),
        'tempoPrevisto',private.eva_flow_duration_label(extract(epoch from v_t-v_t0)/3600),'previstoEm',v_t);
      return jsonb_build_object('simulado',true,'externalEffects',false,'steps',v_steps,'resultado',private.eva_flow_exit_result(v_exit),
        'saidaAutomatica',v_exit,'duracaoPrevista',private.eva_flow_duration_label(extract(epoch from v_t-v_t0)/3600),
        'avisos',private.eva_flow_graph_errors(g,true));
    end if;
    v_block:=private.eva_flow_effect_block(v_type, c, lf);
    -- Janela 8h-20h só para o que a Eva inicia; a resposta a quem chamou sai na hora. O vendedor
    -- sempre assume no horário (fora dele, a Eva segue atendendo e ele assume às 8h).
    if v_type in ('mensagem','agente','humano','vendedor','financeiro') and v_block is null
       and (not v_reativo or v_type='vendedor')
       and (v_type<>'financeiro' or c->>'acao' in ('gerar_link_pagamento','segunda_via'))
       and (v_type<>'vendedor' or private.eva_flow_vendedor_criterio(c, lf) is not null) then
      v_w:=private.eva_flow_window_next(v_t);
      if v_w is not null then
        v_steps:=v_steps||jsonb_build_object('ordem',v_i,'nodeId',v_node,'type',v_type,'label',v_label,'status','ADIADO',
          'motivo',case when v_type='vendedor' then 'Fora do horário: a Eva segue atendendo e o vendedor assume às 8h com o resumo.'
            else private.eva_flow_reason_label('fora_da_janela') end,
          'horasDesdeInicio',round(extract(epoch from v_t-v_t0)/3600,2),
          'tempoPrevisto',private.eva_flow_duration_label(extract(epoch from v_t-v_t0)/3600),'previstoEm',v_t);
        v_t:=v_w;
      end if;
    end if;
    case v_type
      when 'gatilho' then
        v_txt:=coalesce((select t.label from private.eva_flow_trigger_catalog() t where t.event=c->>'event'),'Gatilho');
      when 'mensagem' then
        if v_block is not null then v_res:='BLOQUEADO'; v_txt:=private.eva_flow_reason_label(v_block);
        elsif c->>'canal'='email' then v_res:='PULADO'; v_txt:=private.eva_flow_reason_label('email_em_preparacao');
        else
          v_txt:='Enviaria pelo WhatsApp'||case when coalesce((c->>'voz')::boolean,false) then ' (em áudio, se a voz estiver liberada)' else '' end
            ||': '||coalesce(replace(replace(replace(replace(replace(replace(c->>'texto','{{nome}}',v_nome),'{nome}',v_nome),'{{plano}}',coalesce(nullif(lf->>'plano',''),'seu plano')),'{plano}',coalesce(nullif(lf->>'plano',''),'seu plano')),'{{valor}}',coalesce(nullif(lf->>'valor_texto',''),'o valor combinado')),'{valor}',coalesce(nullif(lf->>'valor_texto',''),'o valor combinado')), 'modelo '||coalesce(c->>'template_key','?'));
          v_reativo:=false;  -- depois de falar, o próximo envio já é da Eva
        end if;
      when 'agente' then
        if v_block is not null then v_res:='BLOQUEADO'; v_txt:=private.eva_flow_reason_label(v_block);
        else v_txt:='Passaria a conversa para o agente '||coalesce((select a.name from public.agents a where a.id::text=c->>'agent_id' and a.empresa_id=f.empresa_id),'escolhido')
          ||coalesce(', com o objetivo: '||nullif(c->>'objetivo',''),'')||'. Ele responde quando o cliente escrever, a qualquer hora.';
        end if;
      when 'espera' then
        v_w:=private.eva_flow_smart_wake(v_t+private.eva_flow_wait_interval(c), v_pref, coalesce((c->>'janela')::boolean,true));
        v_txt:='Esperaria '||case when c ? 'dias' then (c->>'dias')||' dia(s)' else coalesce(c->>'horas','1')||' hora(s)' end
          ||case when v_w <> v_t+private.eva_flow_wait_interval(c) then ' e seguiria às '||to_char(v_w at time zone 'America/Sao_Paulo','HH24:MI')
            ||case when v_pref is not null then ' (horário em que o cliente costuma responder)' else ' (dentro da janela de 8h às 20h)' end else '' end;
        v_t:=v_w; v_reativo:=false;
      when 'condicao' then
        v_cond:=case when private.eva_flow_condition_eval(c, lf) then 'sim' else 'nao' end;
        v_txt:='Confere '||coalesce(c->>'campo','?')||': '||case when v_cond='sim' then 'sim' else 'não' end;
      when 'intencao' then
        v_int:=coalesce(nullif(lf->>'intencao',''), private.eva_flow_intent_rule(lf->>'resposta'));
        if v_int is null and nullif(lf->>'resposta','') is null and not coalesce((lf->>'respondeu')::boolean,false) then
          v_t:=v_t+make_interval(hours => coalesce(nullif(c->>'aguardar_horas','')::integer,24));
          v_cond:='sem_resposta'; v_txt:='Sem resposta em '||coalesce(c->>'aguardar_horas','24')||' h.';
        else
          v_cond:=coalesce(v_int,'outro'); v_reativo:=true;
          v_txt:='Leria a resposta: '||v_cond||case when v_int is null then ' (no motor, o gpt-4o-mini decide)' else '' end;
        end if;
        if private.eva_flow_next(g, v_node, v_cond) is null then
          v_cond:=case when private.eva_flow_next(g, v_node, 'outro') is not null then 'outro' end;
        end if;
      when 'etapa_crm' then
        if v_status<>'OPORTUNIDADE' then v_res:='PULADO'; v_txt:=private.eva_flow_reason_label('etapa_segue_status');
        elsif coalesce((lf->>'optout')::boolean,false) and c->>'funnel_key'<>'PERDIDO' then v_res:='PULADO'; v_txt:='Quem pediu para sair fica em Perdido.';
        else v_txt:='Moveria no CRM para '||coalesce((select e.name from private.eva_funil_etapas() e where e.funnel_key=c->>'funnel_key'),'?');
        end if;
      when 'financeiro' then
        v_acao:=c->>'acao';
        if v_block is not null then v_res:='BLOQUEADO'; v_txt:=private.eva_flow_reason_label(v_block);
        elsif v_acao='gerar_link_pagamento' then v_txt:='Enviaria o link do portal: o cliente gera e paga a cobrança lá (o vendedor só pré-monta).';
        elsif v_acao='segunda_via' then v_txt:='Enviaria a 2ª via da cobrança que já está em aberto (nenhuma cobrança nova).';
        else v_res:='PULADO'; v_txt:=private.eva_flow_reason_label('encaminhado_financeiro');
        end if;
      when 'humano' then
        if v_block is not null then v_res:='BLOQUEADO'; v_txt:=private.eva_flow_reason_label(v_block);
        else v_txt:='Passaria para uma pessoa'||coalesce(' (fila '||nullif(c->>'fila','')||')','')||', com o resumo da conversa.';
        end if;
      when 'vendedor' then
        v_crit:=private.eva_flow_vendedor_criterio(c, lf);
        if v_crit is null then v_res:='PULADO'; v_txt:=private.eva_flow_reason_label('nao_elegivel')||' A Eva segue vendendo.';
          v_cond:=case when private.eva_flow_next(g, v_node, 'nao_elegivel') is not null then 'nao_elegivel' else 'devolver_eva' end;
        elsif v_block is not null then v_res:='BLOQUEADO'; v_txt:=private.eva_flow_reason_label(v_block); v_cond:='devolver_eva';
        else
          v_acao:=coalesce(lf->>'vendedor_acao','nada');
          v_cond:=case v_acao when 'proposta' then 'proposta_enviada' when 'perdido' then 'perdido' when 'devolver' then 'devolver_eva' else 'sla' end;
          v_txt:='Iria para o vendedor ('||v_crit||'; etapa Com vendedor) com o resumo pronto; prazo de '
            ||coalesce(c->>'sla_horas','2')||' h úteis (8h às 20h). '
            ||case v_cond when 'proposta_enviada' then 'O vendedor pré-monta a proposta e o cliente paga no portal ou no chat.'
               when 'perdido' then 'O vendedor marca como perdido, com motivo.'
               when 'devolver_eva' then 'O vendedor devolve para a Eva.'
               else case when c->>'sla_destino'='diretoria' then 'Sem ação no prazo: sobe para a Diretoria.'
                 else 'Sem ação no prazo: volta para a Eva, que segue vendendo, e o Supervisor avisa a Diretoria.' end end;
          if v_cond='sla' then
            v_t:=private.eva_flow_add_business_hours(v_t, coalesce(nullif(c->>'sla_horas','')::numeric,2));
            if private.eva_flow_next(g, v_node, 'sla') is null then
              v_cond:=case when c->>'sla_destino'='diretoria' then null else 'devolver_eva' end;
            end if;
          end if;
          v_reativo:=false;
        end if;
      when 'fim' then
        v_txt:='Fim: '||coalesce(c->>'resultado','concluido');
      else null;
    end case;
    v_steps:=v_steps||jsonb_build_object('ordem',v_i,'nodeId',v_node,'type',v_type,'label',v_label,'status',v_res,
      'motivo',v_txt,'saida',v_cond,'horasDesdeInicio',round(extract(epoch from v_t-v_t0)/3600,2),
      'tempoPrevisto',private.eva_flow_duration_label(extract(epoch from v_t-v_t0)/3600),'previstoEm',v_t);
    if v_type='fim' then
      return jsonb_build_object('simulado',true,'externalEffects',false,'steps',v_steps,'resultado',coalesce(c->>'resultado','concluido'),
        'duracaoPrevista',private.eva_flow_duration_label(extract(epoch from v_t-v_t0)/3600),'avisos',private.eva_flow_graph_errors(g,true));
    end if;
    if v_type='vendedor' and v_cond is null then
      return jsonb_build_object('simulado',true,'externalEffects',false,'steps',v_steps,'resultado',null,
        'aviso','O lead fica com a Diretoria.','avisos',private.eva_flow_graph_errors(g,true));
    end if;
    v_next:=private.eva_flow_next(g, v_node, v_cond);
    if v_next is null and v_cond is not null and v_type='vendedor' then v_next:=private.eva_flow_next(g, v_node, 'devolver_eva'); end if;
    if v_next is null and v_type='intencao' then v_next:=private.eva_flow_next(g, v_node); end if;
    v_node:=v_next;
  end loop;
  return jsonb_build_object('simulado',true,'externalEffects',false,'steps',v_steps,'resultado',null,
    'aviso',case when v_i>=60 then 'O fluxo passou de 60 passos: confira se há um ciclo sem fim.' else 'O fluxo terminou sem um nó de fim.' end,
    'avisos',private.eva_flow_graph_errors(g,true));
end $$;
revoke all on function public.eva_flow_simulate(uuid,uuid,jsonb) from public,anon,service_role;
grant execute on function public.eva_flow_simulate(uuid,uuid,jsonb) to authenticated;

-- ── 11b. Comparar duas versões ───────────────────────────────────────────────────────────────
-- O que mudou de p_from para p_to: nós e ligações incluídos, removidos e alterados (com os campos
-- que mudaram: tipo, nome, posição e cada chave da configuração) e as regras gerais.
create function public.eva_flow_versions_diff(p_flow uuid, p_from uuid, p_to uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare f public.eva_flows; a jsonb; b jsonb; va integer; vb integer;
begin
  select * into f from public.eva_flows where id=p_flow;
  if f.id is null then raise exception 'Fluxo não encontrado.' using errcode='P0002', hint='fluxo_nao_encontrado'; end if;
  perform private.eva_flows_assert_diretoria(f.empresa_id);
  select x.graph, x.version into a, va from public.eva_flow_versions x where x.id=p_from and x.flow_id=f.id;
  select x.graph, x.version into b, vb from public.eva_flow_versions x where x.id=p_to and x.flow_id=f.id;
  if a is null or b is null then raise exception 'Versão não encontrada neste fluxo.' using errcode='P0002', hint='fluxo_versao_nao_encontrada'; end if;
  return jsonb_build_object('flowId',f.id,'de',va,'para',vb,
    'nosIncluidos', coalesce((select jsonb_agg(jsonb_build_object('id',nb.value->>'id','type',nb.value->>'type','label',nb.value->>'label'))
       from jsonb_array_elements(coalesce(b->'nodes','[]'::jsonb)) nb
       where not exists(select 1 from jsonb_array_elements(coalesce(a->'nodes','[]'::jsonb)) na where na.value->>'id'=nb.value->>'id')),'[]'::jsonb),
    'nosRemovidos', coalesce((select jsonb_agg(jsonb_build_object('id',na.value->>'id','type',na.value->>'type','label',na.value->>'label'))
       from jsonb_array_elements(coalesce(a->'nodes','[]'::jsonb)) na
       where not exists(select 1 from jsonb_array_elements(coalesce(b->'nodes','[]'::jsonb)) nb where nb.value->>'id'=na.value->>'id')),'[]'::jsonb),
    'nosAlterados', coalesce((select jsonb_agg(jsonb_build_object('id',na.value->>'id','label',coalesce(nb.value->>'label',na.value->>'label'),
         'campos', to_jsonb(array_remove(array[
            case when na.value->'type' is distinct from nb.value->'type' then 'type' end,
            case when na.value->'label' is distinct from nb.value->'label' then 'label' end,
            case when na.value->'position' is distinct from nb.value->'position' then 'position' end]::text[] ||
            coalesce((select array_agg('config.'||ks.k order by ks.k) from (
              select jsonb_object_keys(coalesce(na.value->'config','{}'::jsonb)) k
              union select jsonb_object_keys(coalesce(nb.value->'config','{}'::jsonb))) ks
              where na.value->'config'->ks.k is distinct from nb.value->'config'->ks.k), '{}'::text[]), null::text)),
         'antes', na.value->'config', 'depois', nb.value->'config'))
       from jsonb_array_elements(coalesce(a->'nodes','[]'::jsonb)) na
       join jsonb_array_elements(coalesce(b->'nodes','[]'::jsonb)) nb on nb.value->>'id'=na.value->>'id'
       where na.value is distinct from nb.value),'[]'::jsonb),
    'ligacoesIncluidas', coalesce((select jsonb_agg(eb.value) from jsonb_array_elements(coalesce(b->'edges','[]'::jsonb)) eb
       where not exists(select 1 from jsonb_array_elements(coalesce(a->'edges','[]'::jsonb)) ea where ea.value->>'id'=eb.value->>'id')),'[]'::jsonb),
    'ligacoesRemovidas', coalesce((select jsonb_agg(ea.value) from jsonb_array_elements(coalesce(a->'edges','[]'::jsonb)) ea
       where not exists(select 1 from jsonb_array_elements(coalesce(b->'edges','[]'::jsonb)) eb where eb.value->>'id'=ea.value->>'id')),'[]'::jsonb),
    'ligacoesAlteradas', coalesce((select jsonb_agg(jsonb_build_object('id',ea.value->>'id','antes',ea.value,'depois',eb.value))
       from jsonb_array_elements(coalesce(a->'edges','[]'::jsonb)) ea
       join jsonb_array_elements(coalesce(b->'edges','[]'::jsonb)) eb on eb.value->>'id'=ea.value->>'id'
       where ea.value is distinct from eb.value),'[]'::jsonb),
    'regrasGeraisAlteradas', a->'settings' is distinct from b->'settings');
end $$;
revoke all on function public.eva_flow_versions_diff(uuid,uuid,uuid) from public,anon,service_role;
grant execute on function public.eva_flow_versions_diff(uuid,uuid,uuid) to authenticated;

-- ── 12. Números ao vivo ──────────────────────────────────────────────────────────────────────
-- Por nó: leads parados nele agora e quantos já passaram por ele. Por ligação: quantos foram de
-- um nó ao outro e a conversão (% dos que passaram pela origem). Mais as etapas do funil
-- (trilhos) com o total de leads em cada uma.
create function public.eva_flow_live_counts(p_flow uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare f public.eva_flows; g jsonb;
begin
  select * into f from public.eva_flows where id=p_flow;
  if f.id is null then raise exception 'Fluxo não encontrado.' using errcode='P0002', hint='fluxo_nao_encontrado'; end if;
  perform private.eva_flows_assert_diretoria(f.empresa_id);
  select v.graph into g from public.eva_flow_versions v
   where v.id=coalesce(f.current_version_id,(select x.id from public.eva_flow_versions x where x.flow_id=f.id order by x.version desc limit 1));
  return jsonb_build_object(
    'flowId', f.id, 'atualizadoEm', now(),
    'nodes', coalesce((select jsonb_agg(jsonb_build_object('nodeId', n.value->>'id',
        'agora', (select count(*) from public.eva_flow_runs r where r.flow_id=f.id and r.status in ('ATIVO','ESPERANDO') and r.current_node_id=n.value->>'id'),
        'passaram', (select count(distinct s.run_id) from public.eva_flow_run_steps s where s.flow_id=f.id and s.node_id=n.value->>'id'),
        'bloqueados', (select count(*) from public.eva_flow_run_steps s where s.flow_id=f.id and s.node_id=n.value->>'id' and s.status in ('BLOQUEADO','PULADO')))
      ) from jsonb_array_elements(coalesce(g->'nodes','[]'::jsonb)) n), '[]'::jsonb),
    'edges', coalesce((select jsonb_agg(x.j) from (
        select jsonb_build_object('edgeId', e.value->>'id', 'source', e.value->>'source', 'target', e.value->>'target',
          'passaram', t.n, 'conversao', case when o.n>0 then round(100.0*t.n/o.n,1) end) j
        from jsonb_array_elements(coalesce(g->'edges','[]'::jsonb)) e
        cross join lateral (select count(distinct s.run_id) n from public.eva_flow_run_steps s
          where s.flow_id=f.id and s.node_id=e.value->>'source') o
        cross join lateral (select count(distinct s1.run_id) n from public.eva_flow_run_steps s1
          join public.eva_flow_run_steps s2 on s2.run_id=s1.run_id and s2.node_id=e.value->>'target' and s2.created_at>=s1.created_at
          where s1.flow_id=f.id and s1.node_id=e.value->>'source') t) x), '[]'::jsonb),
    'runs', jsonb_build_object(
      'ativos', (select count(*) from public.eva_flow_runs r where r.flow_id=f.id and r.status in ('ATIVO','ESPERANDO')),
      'concluidos', (select count(*) from public.eva_flow_runs r where r.flow_id=f.id and r.status='CONCLUIDO'),
      'ganhos', (select count(*) from public.eva_flow_runs r where r.flow_id=f.id and r.resultado='ganho'),
      'perdidos', (select count(*) from public.eva_flow_runs r where r.flow_id=f.id and r.resultado='perdido'),
      'falhas', (select count(*) from public.eva_flow_runs r where r.flow_id=f.id and r.status='FALHOU')),
    'etapas', coalesce((select jsonb_agg(jsonb_build_object('funnelKey', e.funnel_key, 'nome', e.name, 'bloco', e.funnel_block,
        'leads', (select count(*) from public.crm_leads l join public.pipeline_stages s on s.id=l.stage_id
                   where l.empresa_id=f.empresa_id and s.funnel_key=e.funnel_key)) order by e.position)
      from private.eva_funil_etapas() e), '[]'::jsonb));
end $$;
revoke all on function public.eva_flow_live_counts(uuid) from public,anon,service_role;
grant execute on function public.eva_flow_live_counts(uuid) to authenticated;

-- ── 13. Catálogo e Execuções (para a tela) ───────────────────────────────────────────────────
create function public.eva_flow_catalog(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  perform private.eva_flows_assert_diretoria(p_empresa);
  return jsonb_build_object(
    'tiposDeNo', to_jsonb(private.eva_flow_node_types()),
    'gatilhos', (select jsonb_agg(jsonb_build_object('event',t.event,'label',t.label,'grupo',t.grupo,
        'disponivel',t.disponivel,'emPreparacao',not t.disponivel)) from private.eva_flow_trigger_catalog() t),
    'camposCondicao', jsonb_build_array('status_cliente','etapa','produto','vidas','respondeu','pagou','nota','consultou','motivo_cancelamento'),
    'operadores', jsonb_build_array('igual','diferente','maior','menor','maior_igual','menor_igual'),
    'etapasLivres', (select jsonb_agg(jsonb_build_object('funnelKey',e.funnel_key,'nome',e.name) order by e.position)
        from private.eva_funil_etapas() e where e.funnel_mode='LIVRE'),
    'etapas', (select jsonb_agg(jsonb_build_object('funnelKey',e.funnel_key,'nome',e.name,'bloco',e.funnel_block,'modo',e.funnel_mode) order by e.position)
        from private.eva_funil_etapas() e),
    'acoesFinanceiras', jsonb_build_array('gerar_link_pagamento','segunda_via','suspender','reativar'),
    'modelosMensagem', jsonb_build_array('n2_horario','n2_codigo','n2_link_portal') ||
      coalesce((select jsonb_agg(distinct 'followup:'||t.touch_kind||':'||t.step_no) from private.eva_followup_templates t
        where t.active and (t.empresa_id=p_empresa or t.empresa_id is null)), '[]'::jsonb),
    'criteriosVendedor', (select jsonb_agg(to_jsonb(x)) from private.eva_flow_vendedor_criterios_padrao() x),
    'saidasVendedor', jsonb_build_array('proposta_enviada','perdido','devolver_eva','sla','nao_elegivel'),
    'intencoes', jsonb_build_array('interesse','objecao','preco','humano','sair'),
    'saidasIntencao', jsonb_build_array('interesse','objecao','preco','humano','sair','outro','sem_resposta'),
    'saiQuando', jsonb_build_array('pagou','respondeu','agendou','sair','cancelou'),
    'slaVendedorPadrao', jsonb_build_object('horas',2,'uteis',true,'destino','eva','alertaSupervisor',true),
    'agentes', coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'nome',a.name,'status',a.status) order by a.name)
        from public.agents a where a.empresa_id=p_empresa), '[]'::jsonb),
    'execucaoLigada', private.eva_flow_execution_enabled(p_empresa));
end $$;
revoke all on function public.eva_flow_catalog(uuid) from public,anon,service_role;
grant execute on function public.eva_flow_catalog(uuid) to authenticated;

-- Execuções: o nome do lead aparece só com o primeiro nome.
create function public.eva_flow_runs_list(p_flow uuid, p_status text default null, p_limit integer default 50)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare f public.eva_flows;
begin
  select * into f from public.eva_flows where id=p_flow;
  if f.id is null then raise exception 'Fluxo não encontrado.' using errcode='P0002', hint='fluxo_nao_encontrado'; end if;
  perform private.eva_flows_assert_diretoria(f.empresa_id);
  return coalesce((select jsonb_agg(x.j order by x.started_at desc) from (
    select r.started_at, jsonb_build_object('id',r.id,'leadId',r.lead_id,
      'lead', nullif(split_part(btrim(coalesce(l.contact_name,'')),' ',1),''),
      'status',r.status,'nodeId',r.current_node_id,'esperaAte',r.wake_at,'espera',r.wait_kind,
      'gatilho',r.trigger_event,'resultado',r.resultado,'responsavel',coalesce(r.context->>'responsavel','EVA'),
      'version',(select v.version from public.eva_flow_versions v where v.id=r.version_id),
      'passos',r.steps_count,'inicio',r.started_at,'atualizado',r.updated_at,'fim',r.finished_at,'erro',r.last_error) j
    from public.eva_flow_runs r left join public.crm_leads l on l.id=r.lead_id
    where r.flow_id=f.id and (p_status is null or r.status=upper(p_status))
    order by r.started_at desc limit greatest(1,least(coalesce(p_limit,50),200))) x), '[]'::jsonb);
end $$;
revoke all on function public.eva_flow_runs_list(uuid,text,integer) from public,anon,service_role;
grant execute on function public.eva_flow_runs_list(uuid,text,integer) to authenticated;

create function public.eva_flow_run_get(p_run uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare r public.eva_flow_runs;
begin
  select * into r from public.eva_flow_runs where id=p_run;
  if r.id is null then raise exception 'Execução não encontrada.' using errcode='P0002', hint='fluxo_execucao_nao_encontrada'; end if;
  perform private.eva_flows_assert_diretoria(r.empresa_id);
  return jsonb_build_object('id',r.id,'flowId',r.flow_id,'leadId',r.lead_id,'status',r.status,'nodeId',r.current_node_id,
    'esperaAte',r.wake_at,'espera',r.wait_kind,'gatilho',r.trigger_event,'resultado',r.resultado,
    'responsavel',coalesce(r.context->>'responsavel','EVA'),'responsavelNome',r.context->>'responsavel_nome',
    'comissaoPrevista',r.context->'comissao_prevista','inicio',r.started_at,'fim',r.finished_at,'erro',r.last_error,
    'passos',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'nodeId',s.node_id,'type',s.node_type,'status',s.status,
        'motivo',private.eva_flow_reason_label(s.reason),'enviado',s.sent,'inicio',s.created_at,'fim',s.finished_at) order by s.created_at)
      from public.eva_flow_run_steps s where s.run_id=r.id), '[]'::jsonb));
end $$;
revoke all on function public.eva_flow_run_get(uuid) from public,anon,service_role;
grant execute on function public.eva_flow_run_get(uuid) to authenticated;

commit;
