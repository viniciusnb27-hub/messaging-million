-- eva_funnel13_stages_20261031 (frente F4 do Trem 47): funil "Comercial MobiMedical" em 13 etapas e
-- 5 fases, trocado por flag e com foto de antes. Contrato: eva-handoff/frentes-28-10/f47-4-interface.md.
--
-- Etapas (chave, nome, fase):
--   ATRAIR       NOVO_LEAD Novo lead · EM_CONTATO Em contato (respondeu) · QUALIFICADO Qualificado
--                (nome + CPF + telefone; o telefone pode ser o WhatsApp)
--   EXPERIMENTAR DEGUSTACAO Degustação liberada · DEGUSTACAO_REALIZADA Degustação realizada
--   CONVERTER    PROPOSTA Proposta enviada (explicou e entendeu, sem cobrança) ·
--                AGUARDANDO_PAGAMENTO Aguardando pagamento inicial (carrinho abandonado)
--   CLIENTE      CLIENTE_ATIVO Cliente ativo · CORTESIA Cortesia
--   RETER        EM_ATRASO Em atraso · SUSPENSO Suspenso · CANCELADO Cancelado
--   SAIDA        PERDIDO Perdido (motivos, incl. NAO_CONTRATOU): coluna de saída, fora das 5 fases.
-- "Com vendedor" deixa de ser etapa e vira marca no card (crm_leads.human_owner_since /
-- human_owner_user_id): o lead fica na etapa real e a marca diz que um humano está cuidando.
--
-- O que muda sem flag (só metadado, a tela não lê ainda): pipeline_stages.funnel_phase e
-- archived_at, crm_leads.stage_entered_at (gatilho) e as colunas da marca, todas novas e nulas.
-- Nenhuma linha de crm_leads é reescrita por esta migration.
-- O que muda só com a flag eva.funnel_13_stages ligada E a Diretoria chamando eva_funnel13_apply:
-- o pipeline ganha "Degustação realizada", as etapas trocam de nome/posição, os leads de "Com
-- vendedor" vão para a etapa real com a marca, e a etapa "Com vendedor" é arquivada (archived_at,
-- sem funnel_key; nada é apagado). A foto de antes fica em private.eva_funnel13_snapshots e
-- eva_funnel13_revert devolve tudo (etapas e marca) e passa cada lead pela sincronia do status.
-- Num pipeline sem "Degustação realizada" (o de hoje), toda regra antiga continua igual.
--
-- Avanço automático (flag eva.crm_etapa_automatica, já existe), no pipeline de 13 etapas:
--   respondeu -> Em contato; nome + CPF + telefone ou portal ativo -> Qualificado; consulta grátis
--   usada -> Degustação realizada; plano escolhido sem PIX -> Proposta enviada. Só para frente;
--   a marca "Com vendedor" não trava o avanço (a etapa diz o fato, a marca diz quem cuida).
-- Sincronia do status (sem flag, como já era): ao sair da degustação sem pagar, o lead vai para
-- "Degustação realizada" se a consulta grátis foi usada (antes: Em contato).
-- O Flow (private.eva_flow_move_stage com 'COM_VENDEDOR') no pipeline de 13 etapas só põe a marca.
-- O funil antigo "Mobimedical" (40458c2a) já está arquivado desde a 20261026910100; aqui só se
-- confere e, se ainda houver lead nele, ele vai para o "Comercial MobiMedical" (sem apagar nada).
--
-- SECURITY DEFINER (justificativa): a troca de etapas grava pipeline_stages e crm_leads passando
-- pelas guardas do funil (eva.funil_sync) e lê sinais de tabelas private (degustações, CPF); as
-- RPCs de aplicar/reverter exigem a Diretoria (private.eva_diretoria_actor_assert) ou service_role;
-- marcar/desmarcar "Com vendedor" exige membro com acesso ao lead (crm_search_lead_visible).
-- search_path vazio; funções private sem EXECUTE para nenhum papel da API. Área sensível
-- (tenant/franquia e status do cliente): revisão humana.

begin;

-- ── 0. Flags ─────────────────────────────────────────────────────────────────────────────────
-- dono: Diretoria da MobiMedical liga eva.funnel_13_stages por empresa e depois chama
-- eva_funnel13_apply; eva.crm_funnel_phases é a da tela (F5a), ligada junto.
insert into private.eva_feature_flag_defaults (flag_key, enabled) values
  ('eva.funnel_13_stages', false),
  ('eva.crm_funnel_phases', false)
on conflict (flag_key) do nothing;
-- dono: Diretoria liga por empresa as flags de tela da F5a-2 (tela inicial por perfil, menu da
-- franquia, menu sem as telas legadas). Só a tela lê; nada muda no banco com elas.
insert into private.eva_feature_flag_defaults (flag_key, enabled) values
  ('eva.home_por_perfil', false),
  ('eva.franquia_menu_acesso', false),
  ('eva.menu_sem_legado', false)
on conflict (flag_key) do nothing;

-- ── 1. Colunas novas (aditivas, nulas) ───────────────────────────────────────────────────────
alter table public.pipeline_stages
  add column if not exists funnel_phase text,
  add column if not exists archived_at timestamptz;
alter table public.pipeline_stages drop constraint if exists pipeline_stages_funnel_phase_chk;
alter table public.pipeline_stages add constraint pipeline_stages_funnel_phase_chk check (
  funnel_phase is null or funnel_phase in ('ATRAIR','EXPERIMENTAR','CONVERTER','CLIENTE','RETER','SAIDA'));
comment on column public.pipeline_stages.funnel_phase is
  'Fase do funil MobiMedical (ATRAIR, EXPERIMENTAR, CONVERTER, CLIENTE, RETER; SAIDA = Perdido). Nulo fora do funil.';
comment on column public.pipeline_stages.archived_at is
  'Etapa arquivada (ex.: "Com vendedor" no funil de 13 etapas). A tela não mostra; nada é apagado.';

alter table public.pipeline_stages drop constraint if exists pipeline_stages_funnel_chk;
alter table public.pipeline_stages add constraint pipeline_stages_funnel_chk check (
  (funnel_key is null and funnel_block is null and funnel_mode is null)
  or (funnel_key in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO','PROPOSTA','COM_VENDEDOR','DEGUSTACAO',
        'DEGUSTACAO_REALIZADA','AGUARDANDO_PAGAMENTO','CLIENTE_ATIVO','CORTESIA','EM_ATRASO','SUSPENSO',
        'CANCELADO','PERDIDO')
      and funnel_block in ('VENDA','CLIENTES','ENCERRADOS')
      and funnel_mode in ('LIVRE','ACAO','AUTOMATICA')));

alter table public.crm_leads
  add column if not exists stage_entered_at timestamptz,
  add column if not exists human_owner_since timestamptz,
  -- Sem FK: pode vir do assigned_seller_id (que também não tem FK) ou do usuário logado.
  add column if not exists human_owner_user_id uuid;
comment on column public.crm_leads.stage_entered_at is 'Quando o lead entrou na etapa atual (gatilho; nulo = antes da 20261031233000).';
comment on column public.crm_leads.human_owner_since is 'Marca "Com vendedor": desde quando um humano cuida do lead. Nulo = a Eva cuida.';
comment on column public.crm_leads.human_owner_user_id is 'Marca "Com vendedor": quem cuida.';

create or replace function private.eva_crm_stage_entered_touch()
returns trigger language plpgsql set search_path='' as $$
begin
  if tg_op='INSERT' then
    new.stage_entered_at:=coalesce(new.stage_entered_at,pg_catalog.now());
  elsif new.stage_id is distinct from old.stage_id then
    new.stage_entered_at:=pg_catalog.now();
  end if;
  return new;
end $$;
revoke all on function private.eva_crm_stage_entered_touch() from public,anon,authenticated,service_role;

drop trigger if exists eva_crm_stage_entered_touch on public.crm_leads;
create trigger eva_crm_stage_entered_touch
  before insert or update of stage_id on public.crm_leads
  for each row execute function private.eva_crm_stage_entered_touch();

-- ── 2. Catálogos ─────────────────────────────────────────────────────────────────────────────
create or replace function private.eva_funnel13_stages()
returns table(funnel_key text, name text, funnel_block text, funnel_mode text, "position" integer,
  color text, funnel_phase text)
language sql immutable set search_path='' as $$
  values
    ('NOVO_LEAD','Novo lead','VENDA','LIVRE',0,'slate','ATRAIR'),
    ('EM_CONTATO','Em contato','VENDA','LIVRE',1,'blue','ATRAIR'),
    ('QUALIFICADO','Qualificado','VENDA','LIVRE',2,'blue','ATRAIR'),
    ('DEGUSTACAO','Degustação liberada','VENDA','ACAO',3,'mint','EXPERIMENTAR'),
    ('DEGUSTACAO_REALIZADA','Degustação realizada','VENDA','LIVRE',4,'mint','EXPERIMENTAR'),
    ('PROPOSTA','Proposta enviada','VENDA','LIVRE',5,'amber','CONVERTER'),
    ('AGUARDANDO_PAGAMENTO','Aguardando pagamento inicial','VENDA','AUTOMATICA',6,'amber','CONVERTER'),
    ('CLIENTE_ATIVO','Cliente ativo','CLIENTES','AUTOMATICA',7,'mint','CLIENTE'),
    ('CORTESIA','Cortesia','CLIENTES','ACAO',8,'mint','CLIENTE'),
    ('EM_ATRASO','Em atraso','CLIENTES','AUTOMATICA',9,'amber','RETER'),
    ('SUSPENSO','Suspenso','CLIENTES','AUTOMATICA',10,'red','RETER'),
    ('CANCELADO','Cancelado','ENCERRADOS','ACAO',11,'red','RETER'),
    ('PERDIDO','Perdido','ENCERRADOS','LIVRE',12,'slate','SAIDA')
$$;
revoke all on function private.eva_funnel13_stages() from public,anon,authenticated,service_role;

create or replace function private.eva_funnel_phase_of(p_key text)
returns text language sql immutable set search_path='' as $$
  select case
    when p_key in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO') then 'ATRAIR'
    when p_key in ('DEGUSTACAO','DEGUSTACAO_REALIZADA') then 'EXPERIMENTAR'
    when p_key in ('PROPOSTA','COM_VENDEDOR','AGUARDANDO_PAGAMENTO') then 'CONVERTER'
    when p_key in ('CLIENTE_ATIVO','CORTESIA') then 'CLIENTE'
    when p_key in ('EM_ATRASO','SUSPENSO','CANCELADO') then 'RETER'
    when p_key='PERDIDO' then 'SAIDA' end
$$;
revoke all on function private.eva_funnel_phase_of(text) from public,anon,authenticated,service_role;

-- Fase nas etapas que já existem (metadado; a guarda de configuração ainda não olha a fase).
update public.pipeline_stages set funnel_phase=private.eva_funnel_phase_of(funnel_key)
 where funnel_key is not null and funnel_phase is distinct from private.eva_funnel_phase_of(funnel_key);

-- Pipeline já trocado para as 13 etapas?
create or replace function private.eva_funnel13_active(p_pipeline uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.pipeline_stages s
    where s.pipeline_id=p_pipeline and s.funnel_key='DEGUSTACAO_REALIZADA')
$$;
revoke all on function private.eva_funnel13_active(uuid) from public,anon,authenticated,service_role;

-- Motivos de perda (NAO_CONTRATOU = 30 dias sem o 1º pagamento, gravado pela F1).
create or replace function public.eva_funnel_loss_reasons()
returns table(code text, label text) language sql immutable security invoker set search_path='' as $$
  values ('NAO_CONTRATOU','Não contratou (30 dias sem o 1º pagamento)'),
    ('SEM_INTERESSE','Sem interesse'),('PRECO','Achou caro'),('JA_TEM_PLANO','Já tem plano'),
    ('SEM_RESPOSTA','Parou de responder'),('PEDIU_SAIR','Pediu para não receber mensagens'),
    ('DADOS_INVALIDOS','Contato inválido'),('OUTRO','Outro motivo')
$$;
revoke all on function public.eva_funnel_loss_reasons() from public,anon;
grant execute on function public.eva_funnel_loss_reasons() to authenticated, service_role;

-- ── 3. Guarda da configuração: a fase também é fixa ──────────────────────────────────────────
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
      or old.funnel_mode is distinct from new.funnel_mode or old.funnel_phase is distinct from new.funnel_phase
      or old.archived_at is distinct from new.archived_at
      or (old.funnel_key is not null and old.pipeline_id is distinct from new.pipeline_id)) then
    raise exception 'O papel das etapas do funil da MobiMedical é fixo.' using errcode='42501', hint='funil_etapa_fixa';
  end if;
  if tg_op='INSERT' and (new.funnel_key is not null or new.funnel_phase is not null) then
    raise exception 'As etapas do funil da MobiMedical são criadas só pela instalação do funil.'
      using errcode='42501', hint='funil_etapa_fixa';
  end if;
  return case when tg_op='DELETE' then old else new end;
end; $$;
revoke all on function private.eva_funil_guarda_etapa_config() from public,anon,authenticated,service_role;

-- ── 4. Sincronia do status: "Degustação realizada" ───────────────────────────────────────────
-- Igual à 20261029400000, com DEGUSTACAO_REALIZADA entre as etapas livres em que o lead fica.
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
    when p_atual in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO','PROPOSTA','COM_VENDEDOR','DEGUSTACAO_REALIZADA','PERDIDO') then p_atual
    when p_atual is null then 'NOVO_LEAD'
    else 'EM_CONTATO' end
$$;
revoke all on function private.eva_funil_etapa_alvo(text,text,boolean,boolean,boolean) from public,anon,authenticated,service_role;

create or replace function private.eva_funnel_trial_used(p_empresa uuid, p_lead uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from private.eva_clinic_degustacoes d
    where d.empresa_id=p_empresa and d.client_id=p_lead
      and not private.eva_clinic_degustacao_live(d) and private.eva_clinic_degustacao_used(d)>0)
$$;
revoke all on function private.eva_funnel_trial_used(uuid,uuid) from public,anon,authenticated,service_role;

-- Igual à 20261026910000; no pipeline de 13 etapas, quem sai da degustação sem pagar e usou a
-- consulta grátis vai para "Degustação realizada" (não para "Em contato").
create or replace function private.eva_funil_sync_lead(p_lead uuid)
returns text language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads; v_atual text; v_alvo text; v_stage uuid; v_status text;
  v_prev_sync text; v_prev_handoff text;
begin
  if p_lead is null then return null; end if;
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
  if v_alvo='EM_CONTATO' and v_atual is distinct from 'EM_CONTATO'
     and private.eva_funnel13_active(l.pipeline_id) and private.eva_funnel_trial_used(l.empresa_id,l.id) then
    v_alvo:='DEGUSTACAO_REALIZADA';
  end if;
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

-- A instalação (20261026910000) num pipeline já trocado não pode recriar "Com vendedor" nem voltar
-- os nomes antigos: nesse caso ela só confere o catálogo de 13 etapas.
create or replace function private.eva_funil_instalar(p_pipeline uuid)
returns integer language plpgsql volatile security definer set search_path='' as $$
declare p public.pipelines; e record; s record; v_key text; v_criadas integer:=0;
  v_prev text:=pg_catalog.current_setting('eva.funil_sync',true);
begin
  select * into p from public.pipelines where id=p_pipeline;
  if p.id is null then return 0; end if;
  perform pg_catalog.set_config('eva.funil_sync','on',true);
  if private.eva_funnel13_active(p.id) then
    for e in select * from private.eva_funnel13_stages() loop
      update public.pipeline_stages set name=e.name, position=e.position, color=e.color, funnel_phase=e.funnel_phase
        where pipeline_id=p.id and funnel_key=e.funnel_key
          and (name is distinct from e.name or position is distinct from e.position
            or color is distinct from e.color or funnel_phase is distinct from e.funnel_phase);
    end loop;
    perform pg_catalog.set_config('eva.funil_sync',coalesce(v_prev,''),true);
    return 0;
  end if;
  for s in select st.id, pg_catalog.translate(lower(btrim(st.name)),'áàâãéêíóôõúç','aaaaeeiooouc') nome
      from public.pipeline_stages st where st.pipeline_id=p.id and st.funnel_key is null
        and st.archived_at is null order by st.position, st.id loop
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
      update public.pipeline_stages set funnel_key=e.funnel_key, funnel_block=e.funnel_block, funnel_mode=e.funnel_mode,
        funnel_phase=private.eva_funnel_phase_of(e.funnel_key)
        where id=s.id;
    end if;
  end loop;
  for e in select * from private.eva_funil_etapas() loop
    if not exists(select 1 from public.pipeline_stages x where x.pipeline_id=p.id and x.funnel_key=e.funnel_key) then
      insert into public.pipeline_stages(pipeline_id,name,position,color,empresa_id,funnel_key,funnel_block,funnel_mode,funnel_phase)
      values(p.id,e.name,e.position,e.color,p.empresa_id,e.funnel_key,e.funnel_block,e.funnel_mode,private.eva_funnel_phase_of(e.funnel_key));
      v_criadas:=v_criadas+1;
    end if;
    update public.pipeline_stages set name=e.name, position=e.position, color=e.color,
        funnel_phase=private.eva_funnel_phase_of(e.funnel_key)
      where pipeline_id=p.id and funnel_key=e.funnel_key
        and (name is distinct from e.name or position is distinct from e.position or color is distinct from e.color
          or funnel_phase is distinct from private.eva_funnel_phase_of(e.funnel_key));
  end loop;
  update public.pipeline_stages set position=100+position
    where pipeline_id=p.id and funnel_key is null and position<100;
  perform pg_catalog.set_config('eva.funil_sync',coalesce(v_prev,''),true);
  return v_criadas;
end; $$;
revoke all on function private.eva_funil_instalar(uuid) from public,anon,authenticated,service_role;

-- ── 5. Marca "Com vendedor" ──────────────────────────────────────────────────────────────────
create or replace function private.eva_funnel_human_owner_set(p_lead uuid, p_on boolean, p_user uuid, p_source text)
returns boolean language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads; v_prev text;
begin
  select * into l from public.crm_leads where id=p_lead for update;
  if l.id is null then return false; end if;
  if coalesce(p_on,false) and l.human_owner_since is not null
     and l.human_owner_user_id is not distinct from coalesce(p_user,l.human_owner_user_id) then
    return false;
  end if;
  if not coalesce(p_on,false) and l.human_owner_since is null then return false; end if;
  v_prev:=pg_catalog.current_setting('eva.crm_lead_materialization_no_handoff',true);
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff','true',true);
  update public.crm_leads set
      human_owner_since=case when p_on then coalesce(l.human_owner_since,pg_catalog.now()) end,
      human_owner_user_id=case when p_on then coalesce(p_user,l.human_owner_user_id) end
    where id=l.id;
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff',coalesce(v_prev,''),true);
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload,actor_user_id)
  values(l.empresa_id,'client',l.id,'crm.lead.human_owner',
    jsonb_build_object('on',coalesce(p_on,false),'userId',case when p_on then coalesce(p_user,l.human_owner_user_id) end,
      'source',coalesce(p_source,'eva'),'externalEffects',false),auth.uid());
  return true;
end; $$;
revoke all on function private.eva_funnel_human_owner_set(uuid,boolean,uuid,text) from public,anon,authenticated,service_role;

create or replace function private.eva_funnel_lead_assert(p_lead uuid)
returns public.crm_leads language plpgsql stable security definer set search_path='' as $$
declare l public.crm_leads;
begin
  select * into l from public.crm_leads where id=p_lead;
  if l.id is null or l.empresa_id is null or auth.uid() is null
     or not coalesce(private.crm_has_empresa_access(l.empresa_id),false)
     or not public.crm_search_lead_visible(l.empresa_id,l.id,l.assigned_seller_id) then
    raise exception 'Contato não encontrado ou fora da sua empresa.' using errcode='42501', hint='funil_sem_acesso';
  end if;
  return l;
end; $$;
revoke all on function private.eva_funnel_lead_assert(uuid) from public,anon,authenticated,service_role;

create or replace function public.eva_funnel_take_over(p_lead_id uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads;
begin
  l:=private.eva_funnel_lead_assert(p_lead_id);
  if not private.eva_patient_plan_flag(l.empresa_id,'eva.crm_funnel_phases') then
    raise exception 'O funil por fases ainda não está ligado nesta empresa.' using errcode='0A000', hint='funil_fases_desligado';
  end if;
  perform private.eva_funnel_human_owner_set(l.id,true,coalesce(private.eva_resolve_profile_user_id(auth.uid()),auth.uid()),'tela');
  return jsonb_build_object('leadId',l.id,'humanOwner',true,'externalEffects',false);
end; $$;
revoke all on function public.eva_funnel_take_over(uuid) from public,anon,service_role;
grant execute on function public.eva_funnel_take_over(uuid) to authenticated;

create or replace function public.eva_funnel_return_to_eva(p_lead_id uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads;
begin
  l:=private.eva_funnel_lead_assert(p_lead_id);
  if not private.eva_patient_plan_flag(l.empresa_id,'eva.crm_funnel_phases') then
    raise exception 'O funil por fases ainda não está ligado nesta empresa.' using errcode='0A000', hint='funil_fases_desligado';
  end if;
  perform private.eva_funnel_human_owner_set(l.id,false,null,'tela');
  return jsonb_build_object('leadId',l.id,'humanOwner',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_funnel_return_to_eva(uuid) from public,anon,service_role;
grant execute on function public.eva_funnel_return_to_eva(uuid) to authenticated;

-- Flow: no pipeline de 13 etapas, "Com vendedor" é a marca (o lead fica na etapa real).
create or replace function private.eva_flow_move_stage(p_lead uuid, p_key text)
returns text language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads; v_stage uuid; v_prev text;
begin
  select * into l from public.crm_leads where id=p_lead;
  if l.id is null then return 'lead_inexistente'; end if;
  if p_key='COM_VENDEDOR' and private.eva_funnel13_active(l.pipeline_id) then
    perform private.eva_funnel_human_owner_set(l.id,true,l.assigned_seller_id,'flow');
    return null;
  end if;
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

-- ── 6. Avanço automático com as regras novas ─────────────────────────────────────────────────
create or replace function private.eva_crm_etapa_ordem(p_key text)
returns integer language sql immutable set search_path='' as $$
  select case p_key when 'NOVO_LEAD' then 0 when 'EM_CONTATO' then 1
    when 'QUALIFICADO' then 2 when 'DEGUSTACAO_REALIZADA' then 3 when 'PROPOSTA' then 4 end
$$;
revoke all on function private.eva_crm_etapa_ordem(text) from public,anon,authenticated,service_role;

-- Nome + CPF + telefone (o telefone pode ser o do WhatsApp da conversa).
create or replace function private.eva_funnel_lead_data_complete(p_empresa uuid, p_lead uuid)
returns timestamptz language sql stable security definer set search_path='' as $$
  select greatest(l.updated_at, d.last_seen_at)
    from public.crm_leads l
    join private.eva_customer_documents d on d.empresa_id=l.empresa_id and d.lead_id=l.id and d.kind='cpf'
   where l.id=p_lead and l.empresa_id=p_empresa
     and pg_catalog.length(pg_catalog.btrim(coalesce(l.contact_name,'')))>=2
     and pg_catalog.btrim(l.contact_name) !~ '^[0-9 +()-]+$'
     and (private.eva_phone_br_canonical(l.contact_number) is not null
       or exists(select 1 from public.crm_lead_identities i
         where i.empresa_id=l.empresa_id and i.lead_id=l.id and i.kind in ('phone','phone_br')))
   order by d.last_seen_at desc limit 1
$$;
revoke all on function private.eva_funnel_lead_data_complete(uuid,uuid) from public,anon,authenticated,service_role;

-- Igual à 20261031170000; no pipeline de 13 etapas a consulta grátis usada leva a "Degustação
-- realizada", nome + CPF + telefone leva a "Qualificado" e a marca "Com vendedor" não trava.
create or replace function private.eva_crm_etapa_avancar(p_lead uuid)
returns text language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads; v_atual text; v_status text; v_chave text; v_alvo text; v_em timestamptz;
  v_stage uuid; v_prev_handoff text; v_audit uuid; v_f13 boolean; v_dados timestamptz;
begin
  if p_lead is null then return null; end if;
  select * into l from public.crm_leads where id=p_lead;
  if l.id is null or l.empresa_id is null then return null; end if;
  if not private.eva_patient_plan_flag(l.empresa_id,'eva.crm_etapa_automatica') then return null; end if;
  select s.funnel_key into v_atual from public.pipeline_stages s
   where s.id=l.stage_id and s.pipeline_id=l.pipeline_id and s.funnel_mode='LIVRE';
  if private.eva_crm_etapa_ordem(v_atual) is null then return null; end if;
  if l.lifecycle_status in ('lost','archived') or l.loss_reason_code is not null then return null; end if;
  if private.eva_funil_lead_optout(l.empresa_id,l.id) then return null; end if;
  begin
    v_status:=private.eva_funil_lead_status(l.empresa_id,l.id);
  exception when others then v_status:=null;
  end;
  if v_status is distinct from 'OPORTUNIDADE' then return null; end if;
  v_f13:=private.eva_funnel13_active(l.pipeline_id);
  if v_f13 then v_dados:=private.eva_funnel_lead_data_complete(l.empresa_id,l.id); end if;
  select x.chave, x.etapa, x.em into v_chave, v_alvo, v_em
    from (
      select s.chave, case when v_f13 and s.chave='CONSULTA_GRATIS_USADA' then 'DEGUSTACAO_REALIZADA' else s.etapa end etapa,
        s.prioridade, s.em
        from private.eva_crm_sinais(l.empresa_id,l.id) s
      union all
      select 'DADOS_COMPLETOS', 'QUALIFICADO', 30, v_dados where v_dados is not null
    ) x
   where private.eva_crm_etapa_ordem(x.etapa) is not null
   order by private.eva_crm_etapa_ordem(x.etapa) desc, x.prioridade desc
   limit 1;
  if v_alvo is null or private.eva_crm_etapa_ordem(v_alvo)<=private.eva_crm_etapa_ordem(v_atual) then
    return null;
  end if;
  select s.id into v_stage from public.pipeline_stages s
   where s.pipeline_id=l.pipeline_id and s.funnel_key=v_alvo and s.funnel_mode='LIVRE';
  if v_stage is null then return null; end if;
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

-- Igual à 20261031170000, olhando também "Degustação realizada".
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
       and s.funnel_key in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO','DEGUSTACAO_REALIZADA')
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

-- ── 7. Foto de antes, aplicar e reverter ─────────────────────────────────────────────────────
create table if not exists private.eva_funnel13_snapshots (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  pipeline_id uuid not null references public.pipelines(id) on delete cascade,
  stages jsonb not null,
  leads jsonb not null,
  created_stage_ids uuid[] not null default '{}',
  applied_by uuid references auth.users(id) on delete set null,
  applied_at timestamptz not null default now(),
  reverted_by uuid references auth.users(id) on delete set null,
  reverted_at timestamptz
);
create unique index if not exists eva_funnel13_snapshots_open
  on private.eva_funnel13_snapshots(pipeline_id) where reverted_at is null;
alter table private.eva_funnel13_snapshots enable row level security;
drop policy if exists eva_funnel13_snapshots_no_direct_access on private.eva_funnel13_snapshots;
create policy eva_funnel13_snapshots_no_direct_access on private.eva_funnel13_snapshots
  for all to public using (false) with check (false);
revoke all on private.eva_funnel13_snapshots from public,anon,authenticated,service_role;

create or replace function private.eva_funnel13_actor(p_empresa uuid)
returns uuid language plpgsql stable security definer set search_path='' as $$
begin
  if auth.role()='service_role' then return null; end if;
  return private.eva_diretoria_actor_assert(p_empresa);
end; $$;
revoke all on function private.eva_funnel13_actor(uuid) from public,anon,authenticated,service_role;

create or replace function public.eva_funnel13_apply(p_empresa_id uuid, p_pipeline_id uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_actor uuid; p public.pipelines; v_snap uuid; e record; v_stage uuid; v_com uuid; r record;
  v_alvo text; v_created uuid[]:='{}'; v_moved integer:=0; v_marked integer:=0;
  v_prev_sync text:=pg_catalog.current_setting('eva.funil_sync',true);
  v_prev_handoff text:=pg_catalog.current_setting('eva.crm_lead_materialization_no_handoff',true);
begin
  v_actor:=private.eva_funnel13_actor(p_empresa_id);
  if not private.eva_patient_plan_flag(p_empresa_id,'eva.funnel_13_stages') then
    raise exception 'O funil de 13 etapas ainda não está ligado nesta empresa.' using errcode='0A000', hint='funil13_desligado';
  end if;
  select * into p from public.pipelines where id=p_pipeline_id and empresa_id=p_empresa_id for update;
  if p.id is null or not exists(select 1 from public.pipeline_stages s where s.pipeline_id=p.id and s.funnel_key is not null) then
    raise exception 'Funil da MobiMedical não encontrado nesta empresa.' using errcode='22023', hint='funil13_sem_funil';
  end if;
  if private.eva_funnel13_active(p.id) then
    return jsonb_build_object('pipelineId',p.id,'applied',true,'replayed',true,'externalEffects',false);
  end if;
  -- Etapas que faltam no funil antigo (idempotente).
  perform private.eva_funil_instalar(p.id);

  insert into private.eva_funnel13_snapshots(empresa_id,pipeline_id,stages,leads,applied_by)
  select p_empresa_id, p.id,
    coalesce((select jsonb_agg(to_jsonb(s) order by s.position) from public.pipeline_stages s where s.pipeline_id=p.id),'[]'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object('id',l.id,'stage_id',l.stage_id,'position',l.position,
        'human_owner_since',l.human_owner_since,'human_owner_user_id',l.human_owner_user_id))
      from public.crm_leads l where l.pipeline_id=p.id),'[]'::jsonb),
    v_actor
  returning id into v_snap;

  perform pg_catalog.set_config('eva.funil_sync','on',true);
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff','true',true);
  begin
    for e in select * from private.eva_funnel13_stages() loop
      select s.id into v_stage from public.pipeline_stages s where s.pipeline_id=p.id and s.funnel_key=e.funnel_key;
      if v_stage is null then
        -- Reaproveita a etapa arquivada por uma reversão anterior (nada é apagado).
        select s.id into v_stage from public.pipeline_stages s
         where s.pipeline_id=p.id and s.archived_at is not null and s.funnel_key is null and s.name=e.name
         order by s.archived_at desc limit 1;
        if v_stage is null then
          insert into public.pipeline_stages(pipeline_id,name,position,color,empresa_id,funnel_key,funnel_block,funnel_mode,funnel_phase)
          values(p.id,e.name,e.position,e.color,p.empresa_id,e.funnel_key,e.funnel_block,e.funnel_mode,e.funnel_phase)
          returning id into v_stage;
        else
          update public.pipeline_stages set funnel_key=e.funnel_key, funnel_block=e.funnel_block, funnel_mode=e.funnel_mode,
            funnel_phase=e.funnel_phase, archived_at=null where id=v_stage;
        end if;
        v_created:=v_created||v_stage;
      end if;
      update public.pipeline_stages set name=e.name, position=e.position, color=e.color, funnel_phase=e.funnel_phase,
        funnel_block=e.funnel_block, funnel_mode=e.funnel_mode, archived_at=null
       where id=v_stage;
    end loop;

    -- "Com vendedor": cada lead ganha a marca e vai para a etapa real (no mínimo Qualificado).
    select s.id into v_com from public.pipeline_stages s where s.pipeline_id=p.id and s.funnel_key='COM_VENDEDOR';
    if v_com is not null then
      for r in select l.* from public.crm_leads l where l.stage_id=v_com order by l.position, l.id loop
        select x.etapa into v_alvo from (
          select 'QUALIFICADO'::text etapa
          union all
          select case when s.chave='CONSULTA_GRATIS_USADA' then 'DEGUSTACAO_REALIZADA' else s.etapa end
            from private.eva_crm_sinais(r.empresa_id,r.id) s) x
         where private.eva_crm_etapa_ordem(x.etapa) is not null
         order by private.eva_crm_etapa_ordem(x.etapa) desc limit 1;
        update public.crm_leads set stage_id=(select s.id from public.pipeline_stages s where s.pipeline_id=p.id and s.funnel_key=v_alvo),
            position=coalesce((select max(x.position)+1 from public.crm_leads x join public.pipeline_stages s on s.id=x.stage_id
              where s.pipeline_id=p.id and s.funnel_key=v_alvo),0),
            human_owner_since=coalesce(r.human_owner_since,pg_catalog.now()),
            human_owner_user_id=coalesce(r.human_owner_user_id,r.assigned_seller_id)
         where id=r.id;
        v_moved:=v_moved+1; v_marked:=v_marked+1;
      end loop;
      update public.pipeline_stages set funnel_key=null, funnel_block=null, funnel_mode=null, funnel_phase=null,
        archived_at=pg_catalog.now(), position=900+least(position,99) where id=v_com;
    end if;
  exception when others then
    perform pg_catalog.set_config('eva.funil_sync',coalesce(v_prev_sync,''),true);
    perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff',coalesce(v_prev_handoff,''),true);
    raise;
  end;
  perform pg_catalog.set_config('eva.funil_sync',coalesce(v_prev_sync,''),true);
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff',coalesce(v_prev_handoff,''),true);
  update private.eva_funnel13_snapshots set created_stage_ids=v_created where id=v_snap;

  -- Quem saiu da degustação sem pagar e usou a consulta vai para "Degustação realizada".
  for r in select l.id from public.crm_leads l join public.pipeline_stages s on s.id=l.stage_id
      where l.pipeline_id=p.id and s.funnel_key='EM_CONTATO' loop
    if private.eva_funnel_trial_used(p_empresa_id,r.id) and private.eva_funil_sync_lead_seguro(r.id) is not null then
      v_moved:=v_moved+1;
    end if;
  end loop;

  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload,actor_user_id)
  values(p_empresa_id,'pipeline',p.id,'crm.funnel13.applied',
    jsonb_build_object('snapshotId',v_snap,'createdStages',pg_catalog.cardinality(v_created),'movedLeads',v_moved,
      'markedHumanOwner',v_marked,'externalEffects',false),v_actor);
  return jsonb_build_object('pipelineId',p.id,'applied',true,'snapshotId',v_snap,'createdStages',pg_catalog.cardinality(v_created),
    'movedLeads',v_moved,'markedHumanOwner',v_marked,'externalEffects',false);
end; $$;
revoke all on function public.eva_funnel13_apply(uuid,uuid) from public,anon;
grant execute on function public.eva_funnel13_apply(uuid,uuid) to authenticated, service_role;

create or replace function public.eva_funnel13_revert(p_empresa_id uuid, p_pipeline_id uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_actor uuid; v_snap private.eva_funnel13_snapshots; s jsonb; r record; v_back uuid; v_moved integer:=0;
  v_prev_sync text:=pg_catalog.current_setting('eva.funil_sync',true);
  v_prev_handoff text:=pg_catalog.current_setting('eva.crm_lead_materialization_no_handoff',true);
begin
  v_actor:=private.eva_funnel13_actor(p_empresa_id);
  select * into v_snap from private.eva_funnel13_snapshots
   where empresa_id=p_empresa_id and pipeline_id=p_pipeline_id and reverted_at is null for update;
  if v_snap.id is null then
    return jsonb_build_object('pipelineId',p_pipeline_id,'reverted',false,'reason','sem_foto','externalEffects',false);
  end if;
  perform pg_catalog.set_config('eva.funil_sync','on',true);
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff','true',true);
  begin
    -- Etapas criadas pela troca: arquivadas (sem funnel_key), nunca apagadas.
    update public.pipeline_stages set funnel_key=null, funnel_block=null, funnel_mode=null, funnel_phase=null,
      archived_at=pg_catalog.now(), position=900+least(position,99)
     where id=any(v_snap.created_stage_ids) and pipeline_id=p_pipeline_id;
    -- Etapas da foto voltam como eram (papel, nome, posição, cor, arquivamento).
    for s in select * from jsonb_array_elements(v_snap.stages) loop
      update public.pipeline_stages set name=s->>'name', position=(s->>'position')::integer, color=s->>'color',
          funnel_key=s->>'funnel_key', funnel_block=s->>'funnel_block', funnel_mode=s->>'funnel_mode',
          funnel_phase=s->>'funnel_phase', archived_at=nullif(s->>'archived_at','')::timestamptz
       where id=(s->>'id')::uuid and pipeline_id=p_pipeline_id;
    end loop;
    -- Leads: a marca "Com vendedor" de AGORA é preservada (inclusive a posta depois da troca). Quem
    -- tem a marca e está numa etapa livre de venda (ou arquivada) volta para a etapa "Com vendedor";
    -- quem não tem a marca e está numa etapa arquivada volta para a etapa da foto (ou Qualificado).
    -- O status do cliente corrige as etapas de ação e pagamento logo depois (sincronia).
    for r in select l.id, l.stage_id, l.human_owner_since, st.funnel_key, st.funnel_mode, st.archived_at, f.value f
        from public.crm_leads l
        join public.pipeline_stages st on st.id=l.stage_id
        left join lateral (select x.value from jsonb_array_elements(v_snap.leads) x where (x.value->>'id')::uuid=l.id) f on true
       where l.pipeline_id=p_pipeline_id loop
      v_back:=null;
      if r.human_owner_since is not null and (r.archived_at is not null
          or (r.funnel_mode='LIVRE' and r.funnel_key in ('NOVO_LEAD','EM_CONTATO','QUALIFICADO','PROPOSTA'))) then
        v_back:=(select st.id from public.pipeline_stages st where st.pipeline_id=p_pipeline_id and st.funnel_key='COM_VENDEDOR');
      end if;
      if v_back is null and r.archived_at is not null then
        v_back:=coalesce((select st.id from public.pipeline_stages st where st.id=(r.f->>'stage_id')::uuid and st.archived_at is null),
          (select st.id from public.pipeline_stages st where st.pipeline_id=p_pipeline_id and st.funnel_key='QUALIFICADO'));
      end if;
      if v_back is not null and v_back is distinct from r.stage_id then
        update public.crm_leads set stage_id=v_back where id=r.id;
      end if;
      if v_back is not null and v_back is distinct from r.stage_id then v_moved:=v_moved+1; end if;
    end loop;
  exception when others then
    perform pg_catalog.set_config('eva.funil_sync',coalesce(v_prev_sync,''),true);
    perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff',coalesce(v_prev_handoff,''),true);
    raise;
  end;
  perform pg_catalog.set_config('eva.funil_sync',coalesce(v_prev_sync,''),true);
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff',coalesce(v_prev_handoff,''),true);
  update private.eva_funnel13_snapshots set reverted_at=pg_catalog.now(), reverted_by=v_actor where id=v_snap.id;
  -- O status manda nas etapas de ação e pagamento.
  for r in select l.id from public.crm_leads l where l.pipeline_id=p_pipeline_id loop
    perform private.eva_funil_sync_lead_seguro(r.id);
  end loop;
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload,actor_user_id)
  values(p_empresa_id,'pipeline',p_pipeline_id,'crm.funnel13.reverted',
    jsonb_build_object('snapshotId',v_snap.id,'movedLeads',v_moved,'externalEffects',false),v_actor);
  return jsonb_build_object('pipelineId',p_pipeline_id,'reverted',true,'snapshotId',v_snap.id,'movedLeads',v_moved,'externalEffects',false);
end; $$;
revoke all on function public.eva_funnel13_revert(uuid,uuid) from public,anon;
grant execute on function public.eva_funnel13_revert(uuid,uuid) to authenticated, service_role;

-- ── 8. Funil antigo "Mobimedical": conferir arquivado e sem leads ────────────────────────────
do $$
declare
  v_empresa constant uuid:='8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_pipeline constant uuid:='48d97eb1-78eb-443c-bd27-6cda0b39ae93';
  v_antigo constant uuid:='40458c2a-0493-4e48-aad1-fcde5036d23d';
  v_novo uuid; v_n integer:=0; v_lead uuid;
begin
  if not exists(select 1 from public.pipelines where id=v_antigo and empresa_id=v_empresa) then
    raise notice 'funil antigo Mobimedical ausente neste banco, nada a fazer';
    return;
  end if;
  update public.pipelines set archived_at=coalesce(archived_at,now()), merged_into_id=coalesce(merged_into_id,v_pipeline)
   where id=v_antigo and (archived_at is null or merged_into_id is null);
  select s.id into v_novo from public.pipeline_stages s where s.pipeline_id=v_pipeline and s.funnel_key='NOVO_LEAD';
  if v_novo is null then return; end if;
  -- Hoje são 0 leads (20261026910100); se aparecer algum, ele entra em Novo lead e a sincronia
  -- do status leva para a etapa certa. Sem handoff de agente e sem efeito externo.
  for v_lead in select l.id from public.crm_leads l where l.pipeline_id=v_antigo order by l.id loop
    perform pg_catalog.set_config('eva.funil_sync','on',true);
    perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff','true',true);
    update public.crm_leads set pipeline_id=v_pipeline, stage_id=v_novo,
      position=coalesce((select max(x.position)+1 from public.crm_leads x where x.stage_id=v_novo),0)
     where id=v_lead;
    perform pg_catalog.set_config('eva.funil_sync','',true);
    perform private.eva_funil_sync_lead_seguro(v_lead);
    v_n:=v_n+1;
  end loop;
  perform pg_catalog.set_config('eva.funil_sync','',true);
  perform pg_catalog.set_config('eva.crm_lead_materialization_no_handoff','',true);
  raise notice 'funil antigo Mobimedical: arquivado; leads movidos para o Comercial MobiMedical=%', v_n;
end $$;

commit;
