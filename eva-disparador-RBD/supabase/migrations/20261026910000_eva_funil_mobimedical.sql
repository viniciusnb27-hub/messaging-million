-- eva_funil_mobimedical_20261026: funil único da MobiMedical ligado ao status do cliente.
--
-- Decisão do dono (26/10): UM funil MobiMedical com 12 etapas em 3 blocos, e etapa e status do
-- cliente (public.eva_client_status_resolve, fonte única da frente Cortesia) sincronizam nos dois
-- sentidos.
--
--   Venda:      Novo lead, Em contato, Qualificado, Proposta enviada, Degustação, Aguardando pagamento
--   Clientes:   Cliente ativo, Cortesia, Em atraso, Suspenso
--   Encerrados: Cancelado, Perdido / sem interesse
--
-- Modo de cada etapa (pipeline_stages.funnel_mode):
--   LIVRE      (Novo lead, Em contato, Qualificado, Proposta enviada, Perdido): o vendedor move à mão,
--              só enquanto o contato é OPORTUNIDADE (cliente segue o status) e sem opt-out (fica
--              em Perdido).
--   ACAO       (Degustação, Cortesia, Cancelado): mover pelo quadro chama a RPC que já existe
--              (eva_clinic_degustacao_grant, eva_clinic_courtesy_set) por public.eva_funil_acao_etapa;
--              a etapa muda quando o status muda. Update direto é recusado.
--   AUTOMATICA (Aguardando pagamento, Cliente ativo, Em atraso, Suspenso): só o pagamento muda.
--              Update direto é recusado, com mensagem em PT-BR.
--
-- Status -> etapa (sempre automático, private.eva_funil_sync_lead, idempotente):
--   PAGANTE e DEPENDENTE -> Cliente ativo; CORTESIA -> Cortesia; DEGUSTACAO -> Degustação;
--   INADIMPLENTE -> Em atraso; SUSPENSO -> Suspenso; CANCELADO -> Cancelado;
--   OPORTUNIDADE com opt-out ativo, ou marcado como perdido (lifecycle lost/archived ou
--   loss_reason_code) -> Perdido; com contrato em rascunho e PIX gerado -> Aguardando pagamento;
--   já numa etapa livre -> fica; vindo de etapa automática ou de ação (degustação ou cortesia que
--   acabou sem pagamento) -> Em contato. Sem status (arquivado) -> Perdido.
-- Quem dispara a sincronia: eventos no eva_event_ledger (status.changed, payment.received,
-- payment.overdue, trial.started, trial.ended, courtesy.granted, courtesy.revoked), a mudança de
-- opt-out (crm_contact_suppressions), parcela com cobrança gerada ou paga (eva_finance_installments)
-- e a mudança de status do contrato (eva_finance_contracts). Para o que muda só com o tempo (fim da
-- carência, cortesia vencida sem evento) há o reconciliador idempotente public.eva_funil_reconciliar,
-- que o quadro chama ao abrir. Nenhuma sincronia derruba a transação de quem a disparou.
-- A sincronia nunca enfileira handoff de agente (eva.crm_lead_materialization_no_handoff) e não
-- tem efeito externo: só troca stage_id.
--
-- Só a MobiMedical: as colunas novas ficam nulas nos outros pipelines, e todas as regras abaixo
-- começam por "a etapa tem funnel_key?". A instalação nas etapas reais é a 20261026910100.
--
-- SECURITY DEFINER (justificativa): a sincronia lê o status único (DEFINER restrito ao tenant),
-- opt-out e contratos de qualquer vendedor, e grava stage_id passando pela guarda; as funções
-- private não têm EXECUTE para nenhum papel da API. As duas RPCs públicas
-- (eva_funil_acao_etapa, eva_funil_reconciliar) exigem membro ativo da empresa (ou service_role)
-- e só têm EXECUTE para authenticated (a ação) e authenticated + service_role (o reconciliador).
-- Área sensível: tenant e status do cliente; revisão humana.

begin;

-- ── 1. Colunas do funil nas etapas ─────────────────────────────────────────────────────────
alter table public.pipeline_stages
  add column if not exists funnel_key text,
  add column if not exists funnel_block text,
  add column if not exists funnel_mode text;

alter table public.pipeline_stages drop constraint if exists pipeline_stages_funnel_chk;
alter table public.pipeline_stages add constraint pipeline_stages_funnel_chk check (
  (funnel_key is null and funnel_block is null and funnel_mode is null)
  or (funnel_key in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO','PROPOSTA','DEGUSTACAO','AGUARDANDO_PAGAMENTO',
        'CLIENTE_ATIVO','CORTESIA','EM_ATRASO','SUSPENSO','CANCELADO','PERDIDO')
      and funnel_block in ('VENDA','CLIENTES','ENCERRADOS')
      and funnel_mode in ('LIVRE','ACAO','AUTOMATICA')));

create unique index if not exists pipeline_stages_funnel_key_unique
  on public.pipeline_stages(pipeline_id, funnel_key) where funnel_key is not null;

comment on column public.pipeline_stages.funnel_key is
  'Etapa do funil MobiMedical ligada ao status do cliente (20261026910000). Nulo nos outros pipelines.';
comment on column public.pipeline_stages.funnel_block is 'Bloco do funil: VENDA, CLIENTES ou ENCERRADOS.';
comment on column public.pipeline_stages.funnel_mode is
  'LIVRE (move à mão), ACAO (move pela RPC da ação) ou AUTOMATICA (muda sozinha pelo pagamento).';

-- ── 2. Catálogo das 12 etapas ──────────────────────────────────────────────────────────────
create or replace function private.eva_funil_etapas()
returns table(funnel_key text, name text, funnel_block text, funnel_mode text, "position" integer, color text)
language sql immutable set search_path='' as $$
  values
    ('NOVO_LEAD','Novo lead','VENDA','LIVRE',0,'slate'),
    ('EM_CONTATO','Em contato','VENDA','LIVRE',1,'blue'),
    ('QUALIFICADO','Qualificado','VENDA','LIVRE',2,'blue'),
    ('PROPOSTA','Proposta enviada','VENDA','LIVRE',3,'amber'),
    ('DEGUSTACAO','Degustação','VENDA','ACAO',4,'mint'),
    ('AGUARDANDO_PAGAMENTO','Aguardando pagamento','VENDA','AUTOMATICA',5,'amber'),
    ('CLIENTE_ATIVO','Cliente ativo','CLIENTES','AUTOMATICA',6,'mint'),
    ('CORTESIA','Cortesia','CLIENTES','ACAO',7,'mint'),
    ('EM_ATRASO','Em atraso','CLIENTES','AUTOMATICA',8,'amber'),
    ('SUSPENSO','Suspenso','CLIENTES','AUTOMATICA',9,'red'),
    ('CANCELADO','Cancelado','ENCERRADOS','ACAO',10,'red'),
    ('PERDIDO','Perdido / sem interesse','ENCERRADOS','LIVRE',11,'slate')
$$;
revoke all on function private.eva_funil_etapas() from public,anon,authenticated,service_role;

-- Status em PT-BR para as mensagens de tela.
create or replace function private.eva_funil_status_rotulo(p_status text)
returns text language sql immutable set search_path='' as $$
  select case p_status
    when 'PAGANTE' then 'cliente ativo' when 'DEPENDENTE' then 'dependente de um cliente ativo'
    when 'CORTESIA' then 'cortesia' when 'DEGUSTACAO' then 'em degustação'
    when 'INADIMPLENTE' then 'em atraso' when 'SUSPENSO' then 'suspenso'
    when 'CANCELADO' then 'cancelado' else 'oportunidade' end
$$;
revoke all on function private.eva_funil_status_rotulo(text) from public,anon,authenticated,service_role;

-- ── 3. Decisão status -> etapa (pura, testável) ────────────────────────────────────────────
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
    -- OPORTUNIDADE (ou sem status: arquivado)
    when p_status is null or coalesce(p_optout,false) or coalesce(p_perdido,false) then 'PERDIDO'
    when coalesce(p_aguardando,false) then 'AGUARDANDO_PAGAMENTO'
    when p_atual in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO','PROPOSTA','PERDIDO') then p_atual
    when p_atual is null then 'NOVO_LEAD'
    -- Saiu de degustação, cortesia, aguardando pagamento ou cliente sem pagar: volta a ser abordado.
    else 'EM_CONTATO' end
$$;
revoke all on function private.eva_funil_etapa_alvo(text,text,boolean,boolean,boolean) from public,anon,authenticated,service_role;

-- ── 4. Status do lead pela função única ────────────────────────────────────────────────────
-- Conexão direta ao banco (migration, pgTAP, psql), sem JWT nenhum: a função única só responde a
-- membro ou service_role, então o papel service_role vale só durante a leitura e o valor anterior
-- volta logo depois (mesmo padrão da 20261008084024). Pedido da API (com JWT) nunca é elevado.
create or replace function private.eva_funil_lead_status(p_empresa uuid, p_lead uuid)
returns text language plpgsql volatile security definer set search_path='' as $$
declare v_role text; v_prev_role text; v_prev_claims text; v_status text;
begin
  v_role:=coalesce(nullif(pg_catalog.current_setting('request.jwt.claim.role',true),''),
    nullif(pg_catalog.current_setting('request.jwt.claims',true),'')::jsonb->>'role');
  if v_role is not null then
    return public.eva_client_status_resolve(p_empresa,p_lead)->>'status';
  end if;
  v_prev_role:=pg_catalog.current_setting('request.jwt.claim.role',true);
  v_prev_claims:=pg_catalog.current_setting('request.jwt.claims',true);
  perform pg_catalog.set_config('request.jwt.claim.role','service_role',true);
  perform pg_catalog.set_config('request.jwt.claims','{"role":"service_role"}',true);
  begin
    v_status:=public.eva_client_status_resolve(p_empresa,p_lead)->>'status';
  exception when others then
    perform pg_catalog.set_config('request.jwt.claim.role',coalesce(v_prev_role,''),true);
    perform pg_catalog.set_config('request.jwt.claims',coalesce(v_prev_claims,''),true);
    raise;
  end;
  perform pg_catalog.set_config('request.jwt.claim.role',coalesce(v_prev_role,''),true);
  perform pg_catalog.set_config('request.jwt.claims',coalesce(v_prev_claims,''),true);
  return v_status;
end; $$;
revoke all on function private.eva_funil_lead_status(uuid,uuid) from public,anon,authenticated,service_role;

create or replace function private.eva_funil_lead_optout(p_empresa uuid, p_lead uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.crm_contact_suppressions s
    where s.empresa_id=p_empresa and s.lead_id=p_lead and s.active
      and upper(coalesce(s.product_key,'MOBIMEDICAL'))='MOBIMEDICAL')
$$;
revoke all on function private.eva_funil_lead_optout(uuid,uuid) from public,anon,authenticated,service_role;

-- Contrato em rascunho com PIX gerado (parcela em aberto com cobrança no gateway).
create or replace function private.eva_funil_lead_aguardando(p_empresa uuid, p_lead uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.eva_finance_contracts c
    join public.eva_finance_installments i on i.contract_id=c.id and i.empresa_id=c.empresa_id
    where c.empresa_id=p_empresa and c.source_lead_id=p_lead and c.status='draft' and c.cancelled_at is null
      and i.status in ('pending','overdue','partial') and i.external_charge_id is not null)
$$;
revoke all on function private.eva_funil_lead_aguardando(uuid,uuid) from public,anon,authenticated,service_role;

-- ── 5. Sincronia de um lead (idempotente) ──────────────────────────────────────────────────
-- Devolve a etapa nova, ou null quando nada mudou ou o lead não está num funil.
create or replace function private.eva_funil_sync_lead(p_lead uuid)
returns text language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads; v_atual text; v_alvo text; v_stage uuid; v_status text;
  v_prev_sync text; v_prev_handoff text;
begin
  if p_lead is null then return null; end if;
  -- Fora de um funil não trava nada (o gatilho da parcela roda para todas as empresas).
  if not exists(select 1 from public.crm_leads x join public.pipeline_stages s on s.pipeline_id=x.pipeline_id
      where x.id=p_lead and s.funnel_key is not null) then
    return null;
  end if;
  select * into l from public.crm_leads where id=p_lead for update;
  if l.id is null then return null; end if;
  select s.funnel_key into v_atual from public.pipeline_stages s where s.id=l.stage_id and s.pipeline_id=l.pipeline_id;
  v_status:=private.eva_funil_lead_status(l.empresa_id,l.id);
  v_alvo:=private.eva_funil_etapa_alvo(v_status,v_atual,
    private.eva_funil_lead_optout(l.empresa_id,l.id),
    l.lifecycle_status in ('lost','archived') or l.loss_reason_code is not null,
    private.eva_funil_lead_aguardando(l.empresa_id,l.id));
  if v_alvo is not distinct from v_atual then return null; end if;
  select s.id into v_stage from public.pipeline_stages s where s.pipeline_id=l.pipeline_id and s.funnel_key=v_alvo;
  if v_stage is null then return null; end if;
  v_prev_sync:=pg_catalog.current_setting('eva.funil_sync',true);
  v_prev_handoff:=pg_catalog.current_setting('eva.crm_lead_materialization_no_handoff',true);
  perform pg_catalog.set_config('eva.funil_sync','on',true);
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff','true',true);
  begin
    update public.crm_leads set stage_id=v_stage,
      position=coalesce((select max(x.position)+1 from public.crm_leads x where x.stage_id=v_stage),0)
      where id=l.id;
  exception when others then
    perform pg_catalog.set_config('eva.funil_sync',coalesce(v_prev_sync,''),true);
    perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff',coalesce(v_prev_handoff,''),true);
    raise;
  end;
  perform pg_catalog.set_config('eva.funil_sync',coalesce(v_prev_sync,''),true);
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff',coalesce(v_prev_handoff,''),true);
  return v_alvo;
end; $$;
revoke all on function private.eva_funil_sync_lead(uuid) from public,anon,authenticated,service_role;

-- Mesma sincronia, mas nunca derruba quem disparou (pagamento, evento, opt-out).
create or replace function private.eva_funil_sync_lead_seguro(p_lead uuid)
returns text language plpgsql volatile security definer set search_path='' as $$
begin
  if p_lead is null then return null; end if;
  begin
    return private.eva_funil_sync_lead(p_lead);
  exception when others then
    return null;
  end;
end; $$;
revoke all on function private.eva_funil_sync_lead_seguro(uuid) from public,anon,authenticated,service_role;

-- ── 6. Guarda da etapa: etapa -> status ────────────────────────────────────────────────────
create or replace function private.eva_funil_guarda_etapa()
returns trigger language plpgsql security definer set search_path='' as $$
declare s public.pipeline_stages; v_status text;
begin
  if pg_catalog.current_setting('eva.funil_sync',true)='on' then return new; end if;
  select * into s from public.pipeline_stages where id=new.stage_id;
  if s.funnel_key is null then return new; end if;
  if s.funnel_mode='AUTOMATICA' then
    raise exception 'A etapa "%" muda sozinha pelo pagamento. Não dá para mover à mão.', s.name
      using errcode='42501', hint='funil_etapa_automatica';
  end if;
  if s.funnel_mode='ACAO' then
    raise exception 'Para levar o contato a "%", use a ação da etapa no quadro do CRM.', s.name
      using errcode='42501', hint='funil_etapa_acao';
  end if;
  begin
    v_status:=private.eva_funil_lead_status(new.empresa_id,new.id);
  exception when others then v_status:=null;
  end;
  if v_status is not null and v_status<>'OPORTUNIDADE' then
    raise exception 'Este contato está como % e a etapa segue o status. Ela não muda à mão.',
      private.eva_funil_status_rotulo(v_status) using errcode='42501', hint='funil_status_cliente';
  end if;
  if s.funnel_key<>'PERDIDO' and private.eva_funil_lead_optout(new.empresa_id,new.id) then
    raise exception 'Este contato pediu para não receber mensagens. Ele fica em "Perdido / sem interesse".'
      using errcode='42501', hint='funil_optout';
  end if;
  return new;
end; $$;
revoke all on function private.eva_funil_guarda_etapa() from public,anon,authenticated,service_role;

drop trigger if exists eva_funil_guarda_etapa on public.crm_leads;
create trigger eva_funil_guarda_etapa
  before update of stage_id on public.crm_leads
  for each row when (old.stage_id is distinct from new.stage_id)
  execute function private.eva_funil_guarda_etapa();

-- As etapas do funil não são apagadas nem trocadas de papel pela tela de configuração.
create or replace function private.eva_funil_guarda_etapa_config()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if pg_catalog.current_setting('eva.funil_sync',true)='on' then
    return case when tg_op='DELETE' then old else new end;
  end if;
  if tg_op='DELETE' and old.funnel_key is not null then
    raise exception 'A etapa "%" faz parte do funil da MobiMedical e não pode ser apagada.', old.name
      using errcode='42501', hint='funil_etapa_fixa';
  end if;
  if tg_op='UPDATE' and (old.funnel_key is distinct from new.funnel_key or old.funnel_block is distinct from new.funnel_block
      or old.funnel_mode is distinct from new.funnel_mode or (old.funnel_key is not null and old.pipeline_id is distinct from new.pipeline_id)) then
    raise exception 'O papel das etapas do funil da MobiMedical é fixo.' using errcode='42501', hint='funil_etapa_fixa';
  end if;
  if tg_op='INSERT' and new.funnel_key is not null then
    raise exception 'As etapas do funil da MobiMedical são criadas só pela instalação do funil.'
      using errcode='42501', hint='funil_etapa_fixa';
  end if;
  return case when tg_op='DELETE' then old else new end;
end; $$;
revoke all on function private.eva_funil_guarda_etapa_config() from public,anon,authenticated,service_role;

drop trigger if exists eva_funil_guarda_etapa_config on public.pipeline_stages;
create trigger eva_funil_guarda_etapa_config
  before insert or update or delete on public.pipeline_stages
  for each row execute function private.eva_funil_guarda_etapa_config();

-- ── 7. Gatilhos de status -> etapa ─────────────────────────────────────────────────────────
create or replace function private.eva_funil_on_evento()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_lead uuid;
begin
  begin
    v_lead:=case when new.aggregate_type='client' then new.aggregate_id
      else coalesce(nullif(new.payload->>'client_id','')::uuid,nullif(new.payload->>'lead_id','')::uuid) end;
  exception when others then v_lead:=null;
  end;
  perform private.eva_funil_sync_lead_seguro(v_lead);
  return null;
end; $$;
revoke all on function private.eva_funil_on_evento() from public,anon,authenticated,service_role;

drop trigger if exists eva_funil_on_evento on public.eva_event_ledger;
create trigger eva_funil_on_evento
  after insert on public.eva_event_ledger
  for each row when (new.event_type in ('status.changed','payment.received','payment.overdue','trial.started',
    'trial.ended','courtesy.granted','courtesy.revoked'))
  execute function private.eva_funil_on_evento();

create or replace function private.eva_funil_on_optout()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  perform private.eva_funil_sync_lead_seguro(new.lead_id);
  return null;
end; $$;
revoke all on function private.eva_funil_on_optout() from public,anon,authenticated,service_role;

drop trigger if exists eva_funil_on_optout on public.crm_contact_suppressions;
create trigger eva_funil_on_optout
  after insert or update of active on public.crm_contact_suppressions
  for each row when (new.lead_id is not null)
  execute function private.eva_funil_on_optout();

create or replace function private.eva_funil_on_parcela()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  perform private.eva_funil_sync_lead_seguro(
    (select c.source_lead_id from public.eva_finance_contracts c where c.id=new.contract_id));
  return null;
end; $$;
revoke all on function private.eva_funil_on_parcela() from public,anon,authenticated,service_role;

drop trigger if exists eva_funil_on_parcela on public.eva_finance_installments;
create trigger eva_funil_on_parcela
  after insert or update of status, external_charge_id on public.eva_finance_installments
  for each row execute function private.eva_funil_on_parcela();

create or replace function private.eva_funil_on_contrato()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  perform private.eva_funil_sync_lead_seguro(new.source_lead_id);
  return null;
end; $$;
revoke all on function private.eva_funil_on_contrato() from public,anon,authenticated,service_role;

drop trigger if exists eva_funil_on_contrato on public.eva_finance_contracts;
create trigger eva_funil_on_contrato
  after insert or update of status, cancelled_at on public.eva_finance_contracts
  for each row when (new.source_lead_id is not null)
  execute function private.eva_funil_on_contrato();

-- ── 8. Instalação do funil num pipeline (idempotente) ──────────────────────────────────────
-- Renomeia as etapas que já existem (mantém o id) e cria as que faltam. Devolve quantas criou.
create or replace function private.eva_funil_instalar(p_pipeline uuid)
returns integer language plpgsql volatile security definer set search_path='' as $$
declare p public.pipelines; e record; s record; v_key text; v_criadas integer:=0;
  v_prev text:=pg_catalog.current_setting('eva.funil_sync',true);
begin
  select * into p from public.pipelines where id=p_pipeline;
  if p.id is null then return 0; end if;
  perform pg_catalog.set_config('eva.funil_sync','on',true);
  -- Etapas antigas reaproveitadas pelo nome (sem acento, minúsculas).
  for s in select st.id, pg_catalog.translate(lower(btrim(st.name)),'áàâãéêíóôõúç','aaaaeeiooouc') nome
      from public.pipeline_stages st where st.pipeline_id=p.id and st.funnel_key is null order by st.position, st.id loop
    v_key:=case
      when s.nome in ('importado','novo','novo lead') then 'NOVO_LEAD'
      when s.nome in ('em contato','contato') then 'EM_CONTATO'
      when s.nome in ('qualificacao','qualificado') then 'QUALIFICADO'
      when s.nome in ('proposta','proposta enviada','negociacao') then 'PROPOSTA'
      when s.nome in ('degustacao','trial ativo') then 'DEGUSTACAO'
      when s.nome in ('aguardando pagamento') then 'AGUARDANDO_PAGAMENTO'
      when s.nome in ('cliente ativo','fechado','ativo / ganho') then 'CLIENTE_ATIVO'
      when s.nome in ('cortesia') then 'CORTESIA'
      when s.nome in ('em atraso') then 'EM_ATRASO'
      when s.nome in ('suspenso') then 'SUSPENSO'
      when s.nome in ('cancelado') then 'CANCELADO'
      when s.nome in ('perdido','perdido / sem interesse','perdido / cancelado') then 'PERDIDO'
    end;
    if v_key is not null and not exists(select 1 from public.pipeline_stages x where x.pipeline_id=p.id and x.funnel_key=v_key) then
      select * into e from private.eva_funil_etapas() c where c.funnel_key=v_key;
      update public.pipeline_stages set funnel_key=e.funnel_key, funnel_block=e.funnel_block, funnel_mode=e.funnel_mode
        where id=s.id;
    end if;
  end loop;
  for e in select * from private.eva_funil_etapas() loop
    if not exists(select 1 from public.pipeline_stages x where x.pipeline_id=p.id and x.funnel_key=e.funnel_key) then
      insert into public.pipeline_stages(pipeline_id,name,position,color,empresa_id,funnel_key,funnel_block,funnel_mode)
      values(p.id,e.name,e.position,e.color,p.empresa_id,e.funnel_key,e.funnel_block,e.funnel_mode);
      v_criadas:=v_criadas+1;
    end if;
    update public.pipeline_stages set name=e.name, position=e.position, color=e.color
      where pipeline_id=p.id and funnel_key=e.funnel_key
        and (name is distinct from e.name or position is distinct from e.position or color is distinct from e.color);
  end loop;
  -- Etapa antiga sem papel no funil vai para o fim (os leads dela saem na redistribuição).
  update public.pipeline_stages set position=100+position
    where pipeline_id=p.id and funnel_key is null and position<100;
  perform pg_catalog.set_config('eva.funil_sync',coalesce(v_prev,''),true);
  return v_criadas;
end; $$;
revoke all on function private.eva_funil_instalar(uuid) from public,anon,authenticated,service_role;

-- ── 9. RPC: reconciliador (o que muda só com o tempo) ──────────────────────────────────────
create or replace function public.eva_funil_reconciliar(p_empresa uuid, p_after uuid default null, p_limit integer default 500)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_lead uuid; v_novo text; v_verificados integer:=0; v_movidos integer:=0; v_ultimo uuid;
  v_limit integer:=least(greatest(coalesce(p_limit,500),1),1000); v_por_etapa jsonb:='{}'::jsonb;
begin
  if p_empresa is null then raise exception 'Empresa obrigatória.' using errcode='22023'; end if;
  if auth.role() is distinct from 'service_role'
    and not coalesce(private.eva_is_member(p_empresa,auth.uid()),false) then
    raise exception 'Você não tem acesso a esta empresa.' using errcode='42501';
  end if;
  for v_lead in select l.id from public.crm_leads l
      where l.empresa_id=p_empresa and (p_after is null or l.id>p_after)
        and exists(select 1 from public.pipeline_stages s where s.pipeline_id=l.pipeline_id and s.funnel_key is not null)
      order by l.id limit v_limit loop
    v_verificados:=v_verificados+1; v_ultimo:=v_lead;
    v_novo:=private.eva_funil_sync_lead_seguro(v_lead);
    if v_novo is not null then
      v_movidos:=v_movidos+1;
      v_por_etapa:=v_por_etapa||jsonb_build_object(v_novo,coalesce((v_por_etapa->>v_novo)::integer,0)+1);
    end if;
  end loop;
  return jsonb_build_object('verificados',v_verificados,'movidos',v_movidos,'porEtapa',v_por_etapa,
    'proximo',case when v_verificados=v_limit then v_ultimo end,'externalEffects',false);
end; $$;
revoke all on function public.eva_funil_reconciliar(uuid,uuid,integer) from public,anon;
grant execute on function public.eva_funil_reconciliar(uuid,uuid,integer) to authenticated, service_role;

-- ── 10. RPC: ação da etapa (Degustação, Cortesia, Cancelado) ───────────────────────────────
create or replace function public.eva_funil_acao_etapa(p_lead uuid, p_etapa text, p_motivo text default null,
  p_confirmar boolean default false)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads; s public.pipeline_stages; v_diretoria boolean:=false; v_resultado jsonb; v_nova text;
begin
  select * into l from public.crm_leads where id=p_lead;
  if l.id is null or not coalesce(private.eva_is_member(l.empresa_id,auth.uid()),false) then
    raise exception 'Contato não encontrado ou fora da sua empresa.' using errcode='42501', hint='funil_sem_acesso';
  end if;
  select * into s from public.pipeline_stages where pipeline_id=l.pipeline_id and funnel_key=upper(btrim(coalesce(p_etapa,'')));
  if s.id is null then
    raise exception 'Etapa do funil inválida.' using errcode='22023', hint='funil_etapa_invalida';
  end if;
  if s.funnel_mode='AUTOMATICA' then
    raise exception 'A etapa "%" muda sozinha pelo pagamento. Não dá para mover à mão.', s.name
      using errcode='42501', hint='funil_etapa_automatica';
  end if;
  if s.funnel_mode<>'ACAO' then
    raise exception 'A etapa "%" é livre: mova o contato direto no quadro.', s.name using errcode='22023', hint='funil_etapa_livre';
  end if;
  begin
    perform private.eva_patient_principal_assert(l.empresa_id);
    v_diretoria:=true;
  exception when others then v_diretoria:=false;
  end;
  if s.funnel_key='DEGUSTACAO' then
    -- Regras de hoje da degustação (flag, carteira do vendedor, ex-cliente, uma por cliente).
    v_resultado:=public.eva_clinic_degustacao_grant(l.empresa_id,l.id,
      case when v_diretoria then 'DIRETORIA' else 'VENDEDOR' end,null,p_motivo);
  elsif s.funnel_key='CORTESIA' then
    if not v_diretoria then
      raise exception 'Só a Diretoria concede cortesia.' using errcode='42501', hint='funil_so_diretoria';
    end if;
    v_resultado:=public.eva_clinic_courtesy_set(l.empresa_id,array[l.id],true,p_motivo,30);
  elsif s.funnel_key='CANCELADO' then
    if not v_diretoria then
      raise exception 'Só a Diretoria cancela um cliente.' using errcode='42501', hint='funil_so_diretoria';
    end if;
    if not coalesce(p_confirmar,false) then
      raise exception 'Confirme o cancelamento antes de continuar.' using errcode='22023', hint='funil_confirmar';
    end if;
    -- Não existe RPC de cancelamento pela Diretoria: o único cancelamento é o do cliente no
    -- portal (eva_patient_plan_cancel, com a multa de fidelidade). Recusa sem efeito até a
    -- frente Financeiro publicar a RPC; a etapa muda sozinha quando o contrato for cancelado.
    raise exception 'O cancelamento pela Diretoria ainda não está disponível. Hoje o cliente cancela pelo portal; a etapa muda sozinha quando isso acontecer.'
      using errcode='0A000', hint='funil_cancelamento_indisponivel';
  end if;
  v_nova:=private.eva_funil_sync_lead(l.id);
  return jsonb_build_object('leadId',l.id,'etapa',s.funnel_key,
    'etapaAtual',coalesce(v_nova,(select x.funnel_key from public.pipeline_stages x join public.crm_leads y on y.stage_id=x.id where y.id=l.id)),
    'resultado',coalesce(v_resultado,'{}'::jsonb));
end; $$;
revoke all on function public.eva_funil_acao_etapa(uuid,text,text,boolean) from public,anon,service_role;
grant execute on function public.eva_funil_acao_etapa(uuid,text,text,boolean) to authenticated;

commit;
