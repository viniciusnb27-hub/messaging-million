-- eva_funnel_profile_deadline_panel_20261031 (frente F4 do Trem 47): perfil vivo do lead (base),
-- prazo máximo por etapa, chance por etapa e as RPCs de leitura do quadro e do painel do funil.
-- Contrato: eva-handoff/frentes-28-10/f47-4-interface.md (nomes = src/lib/eva/funnel-phases.ts).
--
-- 1. public.eva_lead_profiles: um perfil por lead. A gravação passa só por
--    private.eva_lead_profile_write (lead, patch, fonte), que grava a diferença e um evento
--    lead.profile.changed no eva_event_ledger (campos, antes, depois, fonte 'rule' ou 'ai').
--    Regras sem custo (flag eva.lead_live_profile): origem (eva_lead_attribution), segmento
--    (empresa/família/individual), próxima ação da Eva pela etapa e prazo da etapa. A cada mensagem
--    nova do cliente, com a flag ligada, entra uma linha em private.eva_lead_profile_queue para a IA
--    econômica (frente F4b: temperatura, intenção, objeção, plano sugerido, melhor horário), que
--    grava por public.eva_lead_profile_ai_write (só service_role).
-- 2. public.eva_funnel_stage_config: prazo máximo (horas) e chance (%) por etapa e empresa;
--    sem linha, valem os padrões de private.eva_funnel_stage_defaults. A Diretoria edita por
--    eva_funnel_stage_config_save (evento crm.funnel.stage_config.changed).
-- 3. public.eva_funnel_deadlines_check (flag eva.funnel_stage_deadline): um evento
--    crm.stage.deadline_exceeded por entrada na etapa (private.eva_funnel_deadline_hits), para o
--    Flow (F5b) agir. Lead com marca "Com vendedor" vai para "Precisa de você" (needs_human).
-- 4. Leitura: eva_funnel_lead_profiles (card), eva_funnel_lead_history (aba do lead),
--    eva_funnel_panel (painel com previsão de receita = chance x valor). Pedido de link:
--    eva_funnel_send_link só grava o evento crm.lead.link_requested; o envio é da F7.
-- Sem efeito externo: nada envia, cobra nem chama IA aqui.
--
-- SECURITY DEFINER (justificativa): o perfil, a fila, o prazo e a chance ficam em tabelas sem
-- leitura direta (RLS fechada) e as RPCs leem sinais de tabelas que o vendedor não lê inteiras
-- (contratos, degustações, documentos, vínculos). Cada RPC confere acesso à empresa no CRM
-- (private.crm_has_empresa_access) e a franquia lead a lead (public.crm_search_lead_visible); a
-- edição de prazo/chance exige a Diretoria (private.eva_diretoria_actor_assert); a gravação da IA
-- e a fila só para service_role. search_path vazio; funções private sem EXECUTE para a API.
-- Área sensível (tenant/franquia): revisão humana.

begin;

-- ── 0. Flags ─────────────────────────────────────────────────────────────────────────────────
-- dono: Diretoria da MobiMedical liga por empresa; eva.lead_live_profile primeiro (só regras),
-- depois a F4b liga o worker da IA; eva.funnel_stage_deadline quando o Flow tiver a receita.
insert into private.eva_feature_flag_defaults (flag_key, enabled) values
  ('eva.lead_live_profile', false),
  ('eva.funnel_stage_deadline', false)
on conflict (flag_key) do nothing;

-- ── 1. Perfil vivo ───────────────────────────────────────────────────────────────────────────
create table if not exists public.eva_lead_profiles (
  lead_id uuid primary key references public.crm_leads(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  temperature text check (temperature in ('quente','morna','fria')),
  intent text check (char_length(intent)<=200),
  objection text check (char_length(objection)<=200),
  segment text check (char_length(segment)<=80),
  suggested_plan text check (char_length(suggested_plan)<=120),
  next_action text check (char_length(next_action)<=200),
  best_time text check (char_length(best_time)<=80),
  origin text check (char_length(origin)<=80),
  stage_deadline_at timestamptz,
  needs_human boolean not null default false,
  priority integer not null default 0 check (priority between 0 and 100),
  queue_reason text check (char_length(queue_reason)<=200),
  field_sources jsonb not null default '{}'::jsonb check (jsonb_typeof(field_sources)='object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists eva_lead_profiles_empresa_idx on public.eva_lead_profiles(empresa_id, needs_human, priority desc);
alter table public.eva_lead_profiles enable row level security;
revoke all on public.eva_lead_profiles from public,anon,authenticated;
drop policy if exists eva_lead_profiles_rpc_only on public.eva_lead_profiles;
create policy eva_lead_profiles_rpc_only on public.eva_lead_profiles
  for all to authenticated using (false) with check (false);
drop policy if exists eva_patient_auth_lock on public.eva_lead_profiles;
create policy eva_patient_auth_lock on public.eva_lead_profiles as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
comment on table public.eva_lead_profiles is
  'Perfil vivo do lead (F4/F4b). Leitura só por eva_funnel_lead_profiles; gravação só por private.eva_lead_profile_write.';

create table if not exists private.eva_lead_profile_queue (
  id bigint generated always as identity primary key,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  message_id uuid not null,
  created_at timestamptz not null default now(),
  claimed_at timestamptz,
  done_at timestamptz,
  attempts integer not null default 0,
  last_error text,
  unique (message_id)
);
create index if not exists eva_lead_profile_queue_pending_idx
  on private.eva_lead_profile_queue(created_at) where done_at is null;
alter table private.eva_lead_profile_queue enable row level security;
drop policy if exists eva_lead_profile_queue_no_direct_access on private.eva_lead_profile_queue;
create policy eva_lead_profile_queue_no_direct_access on private.eva_lead_profile_queue
  for all to public using (false) with check (false);
revoke all on private.eva_lead_profile_queue from public,anon,authenticated,service_role;

create or replace function private.eva_lead_profile_write(p_lead uuid, p_patch jsonb, p_source text)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_empresa uuid; v_old jsonb; v_new jsonb; v_patch jsonb:='{}'::jsonb; k text; v_fields text[]:='{}';
  v_before jsonb:='{}'::jsonb; v_after jsonb:='{}'::jsonb;
  v_allowed constant text[]:=array['temperature','intent','objection','segment','suggested_plan','next_action',
    'best_time','origin','stage_deadline_at','needs_human','priority','queue_reason'];
begin
  if p_lead is null or p_patch is null or jsonb_typeof(p_patch)<>'object' then return null; end if;
  if p_source not in ('rule','ai','human') then raise exception 'fonte inválida' using errcode='22023'; end if;
  select l.empresa_id into v_empresa from public.crm_leads l where l.id=p_lead;
  if v_empresa is null then return null; end if;
  for k in select jsonb_object_keys(p_patch) loop
    if k=any(v_allowed) then v_patch:=v_patch||jsonb_build_object(k,p_patch->k); end if;
  end loop;
  insert into public.eva_lead_profiles(lead_id,empresa_id) values(p_lead,v_empresa) on conflict (lead_id) do nothing;
  select to_jsonb(p) into v_old from public.eva_lead_profiles p where p.lead_id=p_lead for update;
  v_new:=v_old||v_patch;
  foreach k in array v_allowed loop
    if (v_old->k) is distinct from (v_new->k) then
      v_fields:=v_fields||k;
      v_before:=v_before||jsonb_build_object(k,v_old->k);
      v_after:=v_after||jsonb_build_object(k,v_new->k);
    end if;
  end loop;
  if pg_catalog.cardinality(v_fields)=0 then return null; end if;
  update public.eva_lead_profiles t set
      temperature=r.temperature, intent=r.intent, objection=r.objection, segment=r.segment,
      suggested_plan=r.suggested_plan, next_action=r.next_action, best_time=r.best_time, origin=r.origin,
      stage_deadline_at=r.stage_deadline_at, needs_human=coalesce(r.needs_human,false),
      priority=coalesce(r.priority,0), queue_reason=r.queue_reason,
      field_sources=t.field_sources||(select coalesce(jsonb_object_agg(f,p_source),'{}'::jsonb) from unnest(v_fields) f),
      updated_at=pg_catalog.now()
    from jsonb_populate_record(null::public.eva_lead_profiles, v_new) r
   where t.lead_id=p_lead;
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload,actor_user_id)
  values(v_empresa,'client',p_lead,'lead.profile.changed',
    jsonb_build_object('fields',to_jsonb(v_fields),'before',v_before,'after',v_after,'source',p_source,
      'externalEffects',false),auth.uid());
  return jsonb_build_object('fields',to_jsonb(v_fields));
end; $$;
revoke all on function private.eva_lead_profile_write(uuid,jsonb,text) from public,anon,authenticated,service_role;

-- ── 2. Prazo e chance por etapa ──────────────────────────────────────────────────────────────
create table if not exists public.eva_funnel_stage_config (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  funnel_key text not null check (funnel_key ~ '^[A-Z_]{3,40}$'),
  deadline_hours integer check (deadline_hours between 1 and 8760),
  chance_pct numeric(5,2) check (chance_pct between 0 and 100),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (empresa_id, funnel_key)
);
alter table public.eva_funnel_stage_config enable row level security;
revoke all on public.eva_funnel_stage_config from public,anon,authenticated;
drop policy if exists eva_funnel_stage_config_rpc_only on public.eva_funnel_stage_config;
create policy eva_funnel_stage_config_rpc_only on public.eva_funnel_stage_config
  for all to authenticated using (false) with check (false);
drop policy if exists eva_patient_auth_lock on public.eva_funnel_stage_config;
create policy eva_patient_auth_lock on public.eva_funnel_stage_config as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

-- Padrões sugeridos (editáveis): prazo em horas e chance de virar cliente a partir da etapa.
create or replace function private.eva_funnel_stage_defaults(p_key text)
returns table(deadline_hours integer, chance_pct numeric) language sql immutable set search_path='' as $$
  select v.h::integer, v.c::numeric from (values
    ('NOVO_LEAD',24,5.0),('EM_CONTATO',48,10.0),('QUALIFICADO',48,20.0),('DEGUSTACAO',168,35.0),
    ('DEGUSTACAO_REALIZADA',48,45.0),('PROPOSTA',48,55.0),('COM_VENDEDOR',48,50.0),
    ('AGUARDANDO_PAGAMENTO',24,70.0),('CLIENTE_ATIVO',null,100.0),('CORTESIA',720,30.0),
    ('EM_ATRASO',72,60.0),('SUSPENSO',72,30.0),('CANCELADO',null,5.0),('PERDIDO',null,0.0)
  ) v(k,h,c) where v.k=p_key
$$;
revoke all on function private.eva_funnel_stage_defaults(text) from public,anon,authenticated,service_role;

create or replace function private.eva_funnel_stage_rule(p_empresa uuid, p_key text)
returns table(deadline_hours integer, chance_pct numeric) language sql stable security definer set search_path='' as $$
  select case when c.funnel_key is not null then c.deadline_hours else d.deadline_hours end,
         coalesce(c.chance_pct,d.chance_pct)
    from (select 1) x
    left join private.eva_funnel_stage_defaults(p_key) d on true
    left join public.eva_funnel_stage_config c on c.empresa_id=p_empresa and c.funnel_key=p_key
$$;
revoke all on function private.eva_funnel_stage_rule(uuid,text) from public,anon,authenticated,service_role;

create or replace function public.eva_funnel_stage_config_save(p_empresa_id uuid, p_funnel_key text,
  p_deadline_hours integer, p_chance_pct numeric)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_actor uuid; v_key text:=upper(btrim(coalesce(p_funnel_key,''))); v_old jsonb;
begin
  v_actor:=private.eva_diretoria_actor_assert(p_empresa_id);
  if private.eva_funnel_phase_of(v_key) is null then
    raise exception 'Etapa do funil inválida.' using errcode='22023', hint='funil_etapa_invalida';
  end if;
  if p_deadline_hours is not null and (p_deadline_hours<1 or p_deadline_hours>8760) then
    raise exception 'O prazo vai de 1 hora a 365 dias.' using errcode='22023', hint='funil_prazo_invalido';
  end if;
  if p_chance_pct is not null and (p_chance_pct<0 or p_chance_pct>100) then
    raise exception 'A chance vai de 0 a 100%%.' using errcode='22023', hint='funil_chance_invalida';
  end if;
  select to_jsonb(r) into v_old from private.eva_funnel_stage_rule(p_empresa_id,v_key) r;
  insert into public.eva_funnel_stage_config(empresa_id,funnel_key,deadline_hours,chance_pct,updated_by,updated_at)
  values(p_empresa_id,v_key,p_deadline_hours,p_chance_pct,v_actor,pg_catalog.now())
  on conflict (empresa_id,funnel_key) do update set deadline_hours=excluded.deadline_hours,
    chance_pct=excluded.chance_pct, updated_by=excluded.updated_by, updated_at=excluded.updated_at;
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload,actor_user_id)
  values(p_empresa_id,'funnel',null,'crm.funnel.stage_config.changed',
    jsonb_build_object('funnelKey',v_key,'before',v_old,'after',jsonb_build_object('deadline_hours',p_deadline_hours,
      'chance_pct',p_chance_pct),'externalEffects',false),v_actor);
  return jsonb_build_object('funnelKey',v_key,'deadlineHours',p_deadline_hours,'chancePct',p_chance_pct);
end; $$;
revoke all on function public.eva_funnel_stage_config_save(uuid,text,integer,numeric) from public,anon,service_role;
grant execute on function public.eva_funnel_stage_config_save(uuid,text,integer,numeric) to authenticated;

-- Quando o lead entrou na etapa atual: a coluna nova, a última troca no histórico ou a criação.
create or replace function private.eva_funnel_stage_since(p_lead uuid)
returns timestamptz language sql stable security definer set search_path='' as $$
  select coalesce(l.stage_entered_at,
    (select max(e.created_at) from public.crm_lead_audit_events e
      where e.lead_id=l.id and e.empresa_id=l.empresa_id and e.metadata->>'to_stage_id'=l.stage_id::text),
    l.created_at)
  from public.crm_leads l where l.id=p_lead
$$;
revoke all on function private.eva_funnel_stage_since(uuid) from public,anon,authenticated,service_role;

-- ── 3. Regras do perfil (sem custo) ──────────────────────────────────────────────────────────
create or replace function private.eva_funnel_next_action(p_key text)
returns text language sql immutable set search_path='' as $$
  select case p_key
    when 'NOVO_LEAD' then 'Fazer o primeiro contato'
    when 'EM_CONTATO' then 'Pedir nome e CPF para qualificar'
    when 'QUALIFICADO' then 'Oferecer a consulta grátis'
    when 'DEGUSTACAO' then 'Acompanhar a consulta grátis'
    when 'DEGUSTACAO_REALIZADA' then 'Explicar os planos e os valores'
    when 'PROPOSTA' then 'Mandar o link de pagamento'
    when 'AGUARDANDO_PAGAMENTO' then 'Lembrar do pagamento pendente'
    when 'CLIENTE_ATIVO' then 'Dar boas-vindas e ensinar a usar'
    when 'CORTESIA' then 'Converter em plano pago'
    when 'EM_ATRASO' then 'Lembrar da mensalidade em atraso'
    when 'SUSPENSO' then 'Regularizar o pagamento'
    when 'CANCELADO' then 'Oferecer a volta'
  end
$$;
revoke all on function private.eva_funnel_next_action(text) from public,anon,authenticated,service_role;

create or replace function private.eva_lead_profile_apply_rules(p_lead uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads; v_key text; v_origin text; v_segment text; v_deadline integer; v_since timestamptz;
begin
  select * into l from public.crm_leads where id=p_lead;
  if l.id is null or l.empresa_id is null then return null; end if;
  if not private.eva_patient_plan_flag(l.empresa_id,'eva.lead_live_profile') then return null; end if;
  select s.funnel_key into v_key from public.pipeline_stages s where s.id=l.stage_id;
  if v_key is null then return null; end if;
  select pg_catalog.lower(a.channel) into v_origin from public.eva_lead_attribution a
   where a.lead_id=l.id and a.empresa_id=l.empresa_id;
  v_origin:=coalesce(nullif(v_origin,'nao_informado'),nullif(pg_catalog.lower(l.routing_source),''));
  v_segment:=case
    when exists(select 1 from private.eva_customer_documents d where d.empresa_id=l.empresa_id and d.lead_id=l.id and d.kind='cnpj') then 'empresa'
    when exists(select 1 from public.eva_client_relationships r where r.empresa_id=l.empresa_id and r.status='ACTIVE'
        and r.relationship_type='DEPENDENT' and (r.responsible_client_id=l.id or r.beneficiary_client_id=l.id)) then 'familia'
    else 'individual' end;
  select r.deadline_hours into v_deadline from private.eva_funnel_stage_rule(l.empresa_id,v_key) r;
  v_since:=private.eva_funnel_stage_since(l.id);
  return private.eva_lead_profile_write(l.id, jsonb_build_object(
    'origin',v_origin,'segment',v_segment,'next_action',private.eva_funnel_next_action(v_key),
    'stage_deadline_at',case when v_deadline is not null then v_since+make_interval(hours=>v_deadline) end),'rule');
end; $$;
revoke all on function private.eva_lead_profile_apply_rules(uuid) from public,anon,authenticated,service_role;

-- Retorno rápido dos gatilhos: a flag está ligada em alguma empresa (ou no padrão)?
create or replace function private.eva_flag_enabled_anywhere(p_flag text)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from private.eva_feature_flag_defaults d where d.flag_key=p_flag and d.enabled)
      or exists(select 1 from private.eva_feature_flag_overrides o where o.flag_key=p_flag and o.enabled)
$$;
revoke all on function private.eva_flag_enabled_anywhere(text) from public,anon,authenticated,service_role;

create or replace function private.eva_lead_profile_on_lead()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if not private.eva_flag_enabled_anywhere('eva.lead_live_profile') then return null; end if;
  begin
    perform private.eva_lead_profile_apply_rules(new.id);
  exception when others then null;
  end;
  return null;
end; $$;
revoke all on function private.eva_lead_profile_on_lead() from public,anon,authenticated,service_role;

drop trigger if exists eva_lead_profile_on_lead on public.crm_leads;
create trigger eva_lead_profile_on_lead
  after insert or update of stage_id on public.crm_leads
  for each row execute function private.eva_lead_profile_on_lead();

-- Mensagem nova do cliente: fila da IA econômica (F4b). Nunca derruba a mensagem.
create or replace function private.eva_lead_profile_on_message()
returns trigger language plpgsql security definer set search_path='' as $$
declare l record;
begin
  if not private.eva_flag_enabled_anywhere('eva.lead_live_profile') then return null; end if;
  begin
    select x.id, x.empresa_id into l from public.crm_leads x where x.conversation_id=new.conversation_id limit 1;
    if l.id is not null and private.eva_patient_plan_flag(l.empresa_id,'eva.lead_live_profile') then
      insert into private.eva_lead_profile_queue(empresa_id,lead_id,message_id)
      values(l.empresa_id,l.id,new.id) on conflict (message_id) do nothing;
    end if;
  exception when others then null;
  end;
  return null;
end; $$;
revoke all on function private.eva_lead_profile_on_message() from public,anon,authenticated,service_role;

drop trigger if exists eva_lead_profile_on_message on public.messages;
create trigger eva_lead_profile_on_message
  after insert on public.messages
  for each row when (new.role='user' and new.conversation_id is not null)
  execute function private.eva_lead_profile_on_message();

-- F4b: pega mensagens da fila (service_role) e grava o resultado da IA.
create or replace function public.eva_lead_profile_queue_claim(p_limit integer default 50)
returns table(queue_id bigint, empresa_id uuid, lead_id uuid, message_id uuid)
language plpgsql volatile security definer set search_path='' as $$
#variable_conflict use_column
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Só o worker da Eva.' using errcode='42501';
  end if;
  return query
  with c as (
    select q.id from private.eva_lead_profile_queue q
     where q.done_at is null and (q.claimed_at is null or q.claimed_at<pg_catalog.now()-interval '10 minutes')
       and q.attempts<5 and private.eva_patient_plan_flag(q.empresa_id,'eva.lead_live_profile')
     order by q.created_at limit least(greatest(coalesce(p_limit,50),1),500)
     for update skip locked)
  update private.eva_lead_profile_queue q set claimed_at=pg_catalog.now(), attempts=q.attempts+1
    from c where q.id=c.id
  returning q.id, q.empresa_id, q.lead_id, q.message_id;
end; $$;
revoke all on function public.eva_lead_profile_queue_claim(integer) from public,anon,authenticated;
grant execute on function public.eva_lead_profile_queue_claim(integer) to service_role;

create or replace function public.eva_lead_profile_ai_write(p_queue_id bigint, p_lead_id uuid, p_patch jsonb, p_error text default null)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_res jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Só o worker da Eva.' using errcode='42501';
  end if;
  if p_error is null and p_patch is not null then
    -- A IA só preenche os campos dela; prazo e origem são das regras.
    v_res:=private.eva_lead_profile_write(p_lead_id,
      (select coalesce(jsonb_object_agg(k,p_patch->k),'{}'::jsonb) from jsonb_object_keys(p_patch) k
        where k in ('temperature','intent','objection','suggested_plan','best_time','needs_human','priority','queue_reason')),'ai');
  end if;
  update private.eva_lead_profile_queue set done_at=case when p_error is null then pg_catalog.now() end,
    claimed_at=case when p_error is null then claimed_at end, last_error=left(p_error,500)
   where id=p_queue_id and lead_id=p_lead_id;
  return coalesce(v_res,'{}'::jsonb)||jsonb_build_object('externalEffects',false);
end; $$;
revoke all on function public.eva_lead_profile_ai_write(bigint,uuid,jsonb,text) from public,anon,authenticated;
grant execute on function public.eva_lead_profile_ai_write(bigint,uuid,jsonb,text) to service_role;

-- ── 4. Prazo estourado ───────────────────────────────────────────────────────────────────────
create table if not exists private.eva_funnel_deadline_hits (
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  stage_id uuid not null,
  entered_at timestamptz not null,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  hit_at timestamptz not null default now(),
  primary key (lead_id, stage_id, entered_at)
);
alter table private.eva_funnel_deadline_hits enable row level security;
drop policy if exists eva_funnel_deadline_hits_no_direct_access on private.eva_funnel_deadline_hits;
create policy eva_funnel_deadline_hits_no_direct_access on private.eva_funnel_deadline_hits
  for all to public using (false) with check (false);
revoke all on private.eva_funnel_deadline_hits from public,anon,authenticated,service_role;

create or replace function public.eva_funnel_deadlines_check(p_empresa_id uuid, p_limit integer default 500)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare r record; v_hits integer:=0; v_checked integer:=0; v_limit integer:=least(greatest(coalesce(p_limit,500),1),2000);
begin
  if p_empresa_id is null then raise exception 'Empresa obrigatória.' using errcode='22023'; end if;
  -- Grava evento e "Precisa de você" para a empresa inteira: só o agendador ou a Diretoria.
  if auth.role() is distinct from 'service_role' then
    perform private.eva_diretoria_actor_assert(p_empresa_id);
  end if;
  if not private.eva_patient_plan_flag(p_empresa_id,'eva.funnel_stage_deadline') then
    return jsonb_build_object('ligada',false,'verificados',0,'estourados',0,'externalEffects',false);
  end if;
  for r in
    select l.id, l.stage_id, l.human_owner_since, s.funnel_key, x.since, cfg.deadline_hours
      from public.crm_leads l
      join public.pipeline_stages s on s.id=l.stage_id and s.funnel_key is not null and s.archived_at is null
      cross join lateral (select private.eva_funnel_stage_since(l.id) since) x
      cross join lateral private.eva_funnel_stage_rule(l.empresa_id,s.funnel_key) cfg
     where l.empresa_id=p_empresa_id and cfg.deadline_hours is not null
       and l.lifecycle_status not in ('lost','archived')
       and x.since+make_interval(hours=>cfg.deadline_hours)<pg_catalog.now()
       and not exists(select 1 from private.eva_funnel_deadline_hits h
         where h.lead_id=l.id and h.stage_id=l.stage_id and h.entered_at=x.since)
     order by x.since limit v_limit
  loop
    v_checked:=v_checked+1;
    insert into private.eva_funnel_deadline_hits(lead_id,stage_id,entered_at,empresa_id)
    values(r.id,r.stage_id,r.since,p_empresa_id) on conflict do nothing;
    if found then
      v_hits:=v_hits+1;
      insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload)
      values(p_empresa_id,'client',r.id,'crm.stage.deadline_exceeded',
        jsonb_build_object('funnelKey',r.funnel_key,'stageId',r.stage_id,'enteredAt',r.since,
          'deadlineHours',r.deadline_hours,'humanOwner',r.human_owner_since is not null,'externalEffects',false));
      if r.human_owner_since is not null then
        perform private.eva_lead_profile_write(r.id,jsonb_build_object('needs_human',true,'priority',50,
          'queue_reason','Passou do prazo da etapa'),'rule');
      end if;
    end if;
  end loop;
  return jsonb_build_object('ligada',true,'verificados',v_checked,'estourados',v_hits,'externalEffects',false);
end; $$;
revoke all on function public.eva_funnel_deadlines_check(uuid,integer) from public,anon;
grant execute on function public.eva_funnel_deadlines_check(uuid,integer) to authenticated, service_role;

-- ── 5. Leitura do card ───────────────────────────────────────────────────────────────────────
create or replace function public.eva_funnel_lead_profiles(p_empresa_id uuid, p_lead_ids uuid[])
returns setof jsonb language plpgsql stable security definer set search_path='' as $$
declare r record; v_since timestamptz; v_deadline integer;
begin
  if p_empresa_id is null or p_lead_ids is null or pg_catalog.cardinality(p_lead_ids)=0 then return; end if;
  if auth.uid() is null or not coalesce(private.crm_has_empresa_access(p_empresa_id),false) then return; end if;
  for r in select l.*, s.funnel_key, s.funnel_phase, p.temperature, p.intent, p.objection, p.next_action,
        p.suggested_plan, p.best_time, p.origin, p.segment, p.needs_human, p.priority, p.queue_reason,
        pr.name human_name
      from public.crm_leads l
      left join public.pipeline_stages s on s.id=l.stage_id
      left join public.eva_lead_profiles p on p.lead_id=l.id
      left join public.profiles pr on pr.id=l.human_owner_user_id
     where l.id=any(p_lead_ids[1:1000]) and l.empresa_id=p_empresa_id loop
    if not public.crm_search_lead_visible(r.empresa_id,r.id,r.assigned_seller_id) then continue; end if;
    v_since:=private.eva_funnel_stage_since(r.id);
    v_deadline:=null;
    if r.funnel_key is not null then
      select c.deadline_hours into v_deadline from private.eva_funnel_stage_rule(r.empresa_id,r.funnel_key) c;
    end if;
    return next jsonb_build_object(
      'lead_id',r.id,'funnel_key',r.funnel_key,'fase',r.funnel_phase,
      'temperatura',r.temperature,'intencao',r.intent,'objecao',r.objection,
      'proxima_acao',coalesce(r.next_action,private.eva_funnel_next_action(r.funnel_key)),
      'plano_sugerido',r.suggested_plan,'melhor_horario',r.best_time,'origem',r.origin,'segmento',r.segment,
      'com_vendedor',r.human_owner_since is not null,'com_vendedor_desde',r.human_owner_since,
      'atendimento_humano',case when r.human_owner_since is not null then coalesce(r.human_name,'Vendedor') end,
      'precisa_humano',coalesce(r.needs_human,false),'prioridade',coalesce(r.priority,0),'motivo_fila',r.queue_reason,
      'stage_since',v_since,'prazo_horas',v_deadline,
      'estourou_prazo',v_deadline is not null and v_since+make_interval(hours=>v_deadline)<pg_catalog.now(),
      'optout',private.eva_funil_lead_optout(r.empresa_id,r.id),
      'duplicado',exists(select 1 from public.crm_lead_duplicate_links d where d.empresa_id=r.empresa_id
        and d.status='PROPOSED' and (d.lead_id=r.id or d.canonical_lead_id=r.id)),
      'titular_id',(select x.responsible_client_id from public.eva_client_relationships x
        where x.empresa_id=r.empresa_id and x.beneficiary_client_id=r.id and x.relationship_type='DEPENDENT'
          and x.status='ACTIVE' order by x.valid_from desc limit 1),
      'dependentes',(select count(*) from public.eva_client_relationships x
        where x.empresa_id=r.empresa_id and x.responsible_client_id=r.id and x.relationship_type='DEPENDENT'
          and x.status='ACTIVE'));
  end loop;
end; $$;
revoke all on function public.eva_funnel_lead_profiles(uuid,uuid[]) from public,anon,service_role;
grant execute on function public.eva_funnel_lead_profiles(uuid,uuid[]) to authenticated;

-- ── 6. Histórico do lead (etapa, perfil, prazo, marca, link) ─────────────────────────────────
create or replace function public.eva_funnel_lead_history(p_lead_id uuid)
returns setof jsonb language plpgsql stable security definer set search_path='' as $$
declare l public.crm_leads;
begin
  l:=private.eva_funnel_lead_assert(p_lead_id);
  return query
  select x.j from (
    select e.created_at em, jsonb_build_object('id',e.id,'em',e.created_at,
        'acao','Etapa: '||coalesce(s.name,'(etapa removida)'),
        'motivo',case when e.actor_user_id is null and e.source='eva'
          then 'Eva ('||coalesce(private.eva_crm_sinal_rotulo(e.metadata->>'eva_sinal'),'regra do funil')||')'
          else coalesce(pr.name,'Equipe') end) j
      from public.crm_lead_audit_events e
      left join public.pipeline_stages s on s.id=nullif(e.metadata->>'to_stage_id','')::uuid
      left join public.profiles pr on pr.id=e.actor_user_id
     where e.lead_id=l.id and e.empresa_id=l.empresa_id and e.metadata ? 'to_stage_id'
    union all
    select v.occurred_at, jsonb_build_object('id',v.id,'em',v.occurred_at,
        'acao',case v.event_type
          when 'lead.profile.changed' then 'Perfil atualizado'
          when 'crm.stage.deadline_exceeded' then 'Passou do prazo da etapa'
          when 'crm.lead.human_owner' then case when (v.payload->>'on')::boolean then 'Com vendedor' else 'Voltou para a Eva' end
          when 'crm.lead.link_requested' then 'Pedido de link ('||coalesce(v.payload->>'kind','')||')' end,
        'motivo',case v.event_type
          when 'lead.profile.changed' then (select string_agg(f,', ') from jsonb_array_elements_text(v.payload->'fields') f)
            ||case when v.payload->>'source'='ai' then ' (IA)' else ' (regra)' end
          when 'crm.stage.deadline_exceeded' then (v.payload->>'deadlineHours')||' h'
          else null end)
      from public.eva_event_ledger v
     where v.empresa_id=l.empresa_id and v.aggregate_type='client' and v.aggregate_id=l.id
       and v.event_type in ('lead.profile.changed','crm.stage.deadline_exceeded','crm.lead.human_owner','crm.lead.link_requested')
  ) x order by x.em desc limit 200;
end; $$;
revoke all on function public.eva_funnel_lead_history(uuid) from public,anon,service_role;
grant execute on function public.eva_funnel_lead_history(uuid) to authenticated;

-- ── 7. Pedido de link (o envio é da F7) ──────────────────────────────────────────────────────
create or replace function public.eva_funnel_send_link(p_lead_id uuid, p_kind text)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads; v_id uuid;
begin
  l:=private.eva_funnel_lead_assert(p_lead_id);
  if p_kind not in ('pagamento','portal') then
    raise exception 'Tipo de link inválido.' using errcode='22023', hint='funil_link_invalido';
  end if;
  if not private.eva_patient_plan_flag(l.empresa_id,'eva.crm_funnel_phases') then
    raise exception 'O funil por fases ainda não está ligado nesta empresa.' using errcode='0A000', hint='funil_fases_desligado';
  end if;
  if private.eva_funil_lead_optout(l.empresa_id,l.id) then
    raise exception 'Este contato pediu para não receber mensagens.' using errcode='42501', hint='funil_optout';
  end if;
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload,actor_user_id)
  values(l.empresa_id,'client',l.id,'crm.lead.link_requested',
    jsonb_build_object('kind',p_kind,'status','PENDING','externalEffects',false),auth.uid())
  returning id into v_id;
  return jsonb_build_object('leadId',l.id,'requestId',v_id,'kind',p_kind,'requested',true,'sent',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_funnel_send_link(uuid,text) from public,anon,service_role;
grant execute on function public.eva_funnel_send_link(uuid,text) to authenticated;

-- ── 8. Painel do funil (Diretoria vê tudo; os outros, só o que enxergam) ─────────────────────
create or replace function private.eva_funnel_default_plan_cents(p_empresa uuid)
returns bigint language sql stable security definer set search_path='' as $$
  select min(o.amount_cents) from public.eva_finance_offers o
   where o.empresa_id=p_empresa and o.active and o.billing_interval='monthly' and o.amount_cents>0
     and o.legacy_source='eva_mobimedical_plan_control'
$$;
revoke all on function private.eva_funnel_default_plan_cents(uuid) from public,anon,authenticated,service_role;

create or replace function public.eva_funnel_panel(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_all boolean:=false; v_default bigint; v_stages jsonb; v_forecast numeric;
begin
  if p_empresa_id is null or auth.uid() is null or not coalesce(private.crm_has_empresa_access(p_empresa_id),false) then
    raise exception 'Você não tem acesso a esta empresa.' using errcode='42501';
  end if;
  begin
    perform private.eva_diretoria_actor_assert(p_empresa_id);
    v_all:=true;
  exception when others then v_all:=false;
  end;
  v_default:=coalesce(private.eva_funnel_default_plan_cents(p_empresa_id),0);
  with st as (
    select s.id, s.name, s.funnel_key, s.funnel_phase, s.position, cfg.deadline_hours, cfg.chance_pct
      from public.pipeline_stages s
      join public.pipelines p on p.id=s.pipeline_id and p.empresa_id=p_empresa_id and p.archived_at is null
      cross join lateral private.eva_funnel_stage_rule(p_empresa_id,s.funnel_key) cfg
     where s.funnel_key is not null and s.archived_at is null
  ), ld as (
    select l.id, l.stage_id, coalesce(l.stage_entered_at,l.updated_at) since,
      coalesce((select o.amount_cents from public.eva_finance_contracts c join public.eva_finance_offers o on o.id=c.offer_id
          where c.empresa_id=l.empresa_id and c.source_lead_id=l.id and c.status in ('draft','active') and c.cancelled_at is null
          order by c.created_at desc limit 1),
        case when coalesce(l.value,0)>0 then (l.value*100)::bigint end, v_default) value_cents
      from public.crm_leads l join st on st.id=l.stage_id
     where l.empresa_id=p_empresa_id
       and (v_all or public.crm_search_lead_visible(l.empresa_id,l.id,l.assigned_seller_id))
  ), entr as (
    select (e.metadata->>'to_stage_id')::uuid stage_id, e.lead_id
      from public.crm_lead_audit_events e
     where e.empresa_id=p_empresa_id and e.created_at>pg_catalog.now()-interval '30 days'
       and e.metadata ? 'to_stage_id' and e.lead_id in (select id from ld union select x.id from public.crm_leads x
         where x.empresa_id=p_empresa_id and v_all)
  ), agg as (
    select st.*, count(ld.id) leads, coalesce(sum(ld.value_cents),0) value_cents,
      avg(extract(epoch from pg_catalog.now()-ld.since)/3600.0) stalled,
      count(ld.id) filter (where st.deadline_hours is not null and ld.since+make_interval(hours=>st.deadline_hours)<pg_catalog.now()) overdue,
      (select count(distinct en.lead_id) from entr en where en.stage_id=st.id) entraram,
      (select count(distinct en.lead_id) from entr en
         join public.crm_leads cl on cl.id=en.lead_id join st s2 on s2.id=cl.stage_id
        where en.stage_id=st.id and s2.position>st.position and s2.funnel_phase not in ('SAIDA')
          and s2.funnel_key<>'CANCELADO') avancaram
      from st left join ld on ld.stage_id=st.id
     group by st.id, st.name, st.funnel_key, st.funnel_phase, st.position, st.deadline_hours, st.chance_pct
  )
  select coalesce(jsonb_agg(jsonb_build_object('stage_id',a.id,'name',a.name,'funnel_key',a.funnel_key,'fase',a.funnel_phase,
      'leads',a.leads,'value_cents',a.value_cents,'entraram',a.entraram,'avancaram',a.avancaram,
      'tempo_parado_horas',round(a.stalled::numeric,1),'parados_alem_prazo',a.overdue,'prazo_horas',a.deadline_hours,
      'chance',a.chance_pct) order by a.position),'[]'::jsonb),
    coalesce(sum(a.value_cents*coalesce(a.chance_pct,0)/100.0) filter (where a.funnel_phase in ('ATRAIR','EXPERIMENTAR','CONVERTER')),0)
    into v_stages, v_forecast
    from agg a;
  return jsonb_build_object('stages',v_stages,'previsao_receita_cents',round(v_forecast)::bigint,
    'plano_padrao_cents',v_default,'escopo',case when v_all then 'empresa' else 'visivel' end,'externalEffects',false);
end; $$;
revoke all on function public.eva_funnel_panel(uuid) from public,anon,service_role;
grant execute on function public.eva_funnel_panel(uuid) to authenticated;

commit;
