-- Synthetic database contract only: no patient, provider, or production data.
-- Frente F4 do Trem 47 (20261031233000..233300): funil de 13 etapas por flag com foto de antes,
-- marca "Com vendedor", avanço com as regras novas, perfil vivo (base), prazo por etapa, painel,
-- higiene e preços. Flag desligada = nada muda; isolamento por empresa e por franquia.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Contrato de segurança ──────────────────────────────────────────────────────────────────
select ok((select bool_and(p.prosecdef and p.proconfig=array['search_path=""']) from pg_proc p
  where p.oid in ('public.eva_funnel13_apply(uuid,uuid)'::regprocedure,'public.eva_funnel13_revert(uuid,uuid)'::regprocedure,
    'public.eva_funnel_take_over(uuid)'::regprocedure,'public.eva_funnel_return_to_eva(uuid)'::regprocedure,
    'public.eva_funnel_lead_profiles(uuid,uuid[])'::regprocedure,'public.eva_funnel_lead_history(uuid)'::regprocedure,
    'public.eva_funnel_send_link(uuid,text)'::regprocedure,'public.eva_funnel_panel(uuid)'::regprocedure,
    'public.eva_funnel_stage_config_save(uuid,text,integer,numeric)'::regprocedure,
    'public.eva_funnel_deadlines_check(uuid,integer)'::regprocedure,
    'public.eva_lead_profile_queue_claim(integer)'::regprocedure,'public.eva_lead_profile_ai_write(bigint,uuid,jsonb,text)'::regprocedure,
    'public.eva_crm_duplicate_suggestions(uuid,integer)'::regprocedure,'public.eva_diretoria_lsx_pending(uuid)'::regprocedure,
    'public.eva_crm_lead_family(uuid)'::regprocedure,'public.eva_pricing_mobimedical(uuid)'::regprocedure,
    'public.eva_pricing_consultation_save(uuid,text,bigint,bigint,text)'::regprocedure,
    'public.eva_pricing_special_contract_save(uuid,uuid,text,bigint,jsonb,boolean,text)'::regprocedure,
    'public.eva_pricing_consultation_impact(uuid,text,bigint,bigint)'::regprocedure,
    'public.eva_finance_offers_pause_candidates(uuid)'::regprocedure,'public.eva_finance_offers_pause(uuid,uuid[],text)'::regprocedure)),
  'as RPCs novas da F4 são DEFINER com search_path vazio');
select ok(not exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.proname in ('eva_funnel13_apply','eva_funnel13_revert','eva_funnel_take_over',
    'eva_funnel_return_to_eva','eva_funnel_lead_profiles','eva_funnel_lead_history','eva_funnel_send_link','eva_funnel_panel',
    'eva_funnel_stage_config_save','eva_funnel_deadlines_check','eva_lead_profile_queue_claim','eva_lead_profile_ai_write',
    'eva_crm_duplicate_suggestions','eva_diretoria_lsx_pending','eva_crm_lead_family','eva_pricing_mobimedical',
    'eva_pricing_consultation_save','eva_pricing_special_contract_save','eva_pricing_consultation_impact',
    'eva_finance_offers_pause_candidates','eva_finance_offers_pause')
    and has_function_privilege('anon',p.oid,'execute')),'anon não executa nenhuma RPC nova');
select ok(not has_function_privilege('authenticated','public.eva_lead_profile_queue_claim(integer)','execute')
  and not has_function_privilege('authenticated','public.eva_lead_profile_ai_write(bigint,uuid,jsonb,text)','execute')
  and has_function_privilege('service_role','public.eva_lead_profile_ai_write(bigint,uuid,jsonb,text)','execute'),
  'a fila e a gravação da IA são só do service_role');
select ok(not exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and (p.proname like 'eva_funnel%' or p.proname like 'eva_lead_profile%' or p.proname like 'eva_pricing%')
    and (has_function_privilege('anon',p.oid,'execute') or has_function_privilege('authenticated',p.oid,'execute')
      or has_function_privilege('service_role',p.oid,'execute'))),
  'as funções private da F4 não têm EXECUTE para os papéis da API');
select ok((select bool_and(c.relrowsecurity) from pg_class c where c.oid in ('public.eva_lead_profiles'::regclass,
    'public.eva_funnel_stage_config'::regclass,'public.eva_pricing_special_contracts'::regclass,
    'private.eva_lead_profile_queue'::regclass,'private.eva_funnel13_snapshots'::regclass,
    'private.eva_funnel_deadline_hits'::regclass,'private.eva_pricing_audit'::regclass))
  and (select count(*) from pg_policy where polname='eva_patient_auth_lock' and not polpermissive and polrelid in
    ('public.eva_lead_profiles'::regclass,'public.eva_funnel_stage_config'::regclass,'public.eva_pricing_special_contracts'::regclass))=3,
  'tabelas novas com RLS e as públicas com a trava eva_patient_auth_lock');
select ok(not has_table_privilege('authenticated','public.eva_lead_profiles','select')
  and not has_table_privilege('authenticated','public.eva_funnel_stage_config','select')
  and not has_table_privilege('authenticated','public.eva_pricing_special_contracts','select'),
  'o navegador não lê perfil, prazo nem contratos especiais direto (só pelas RPCs)');
select is((select count(*)::integer from private.eva_feature_flag_defaults where flag_key in
  ('eva.funnel_13_stages','eva.crm_funnel_phases','eva.lead_live_profile','eva.funnel_stage_deadline',
   'eva.finance_offers_cleanup','eva.home_por_perfil','eva.franquia_menu_acesso','eva.menu_sem_legado') and not enabled),8,
  'as 8 flags novas nascem desligadas');

-- ── Fixture: empresa A (Diretoria + vendedor) e empresa B ────────────────────────────────────
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f4710000-0000-4000-8000-000000000001','authenticated','authenticated','dono.f47@example.invalid',now(),now()),
 ('f4710000-0000-4000-8000-000000000002','authenticated','authenticated','vend.f47@example.invalid',now(),now()),
 ('f4710000-0000-4000-8000-000000000003','authenticated','authenticated','b.f47@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('f4710000-0000-4000-8000-000000000001','Synthetic dono',true),
 ('f4710000-0000-4000-8000-000000000002','Synthetic vendedor',true),
 ('f4710000-0000-4000-8000-000000000003','Synthetic B',true) on conflict(id) do update set active=true, name=excluded.name;
insert into public.user_roles(user_id,role) values
 ('f4710000-0000-4000-8000-000000000001','c_level'),('f4710000-0000-4000-8000-000000000002','seller'),
 ('f4710000-0000-4000-8000-000000000003','seller') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'f4710000-0000-4000-8000-000000000001','f4710000-0000-4000-8000-000000000001','Synthetic F47-4; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('f4710000-0000-4000-8000-000000000001','Synthetic dono','dono.f47@example.invalid',null,null,'c_level','active','supabase'),
 ('f4710000-0000-4000-8000-000000000002','Synthetic vendedor','vend.f47@example.invalid',null,null,'seller','active','supabase'),
 ('f4710000-0000-4000-8000-000000000003','Synthetic B','b.f47@example.invalid',null,null,'seller','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values
 ('f4720000-0000-4000-8000-00000000000a','F47 A','f47-a-sintetica',true),
 ('f4720000-0000-4000-8000-00000000000b','F47 B','f47-b-sintetica',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('f4720000-0000-4000-8000-00000000000a','f4710000-0000-4000-8000-000000000001','admin',true),
 ('f4720000-0000-4000-8000-00000000000a','f4710000-0000-4000-8000-000000000002','admin',true),
 ('f4720000-0000-4000-8000-00000000000b','f4710000-0000-4000-8000-000000000003','admin',true);
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('f4730000-0000-4000-8000-00000000000a','Comercial MobiMedical A','f4710000-0000-4000-8000-000000000001','f4720000-0000-4000-8000-00000000000a'),
 ('f4730000-0000-4000-8000-00000000000b','Comercial MobiMedical B','f4710000-0000-4000-8000-000000000003','f4720000-0000-4000-8000-00000000000b');
insert into public.pipeline_stages(id,pipeline_id,name,position,empresa_id) values
 ('f4740000-0000-4000-8000-00000000000a','f4730000-0000-4000-8000-00000000000a','Novo lead',0,'f4720000-0000-4000-8000-00000000000a'),
 ('f4740000-0000-4000-8000-00000000000b','f4730000-0000-4000-8000-00000000000b','Novo lead',0,'f4720000-0000-4000-8000-00000000000b');

create function pg_temp.sem_jwt() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','',true);
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  perform set_config('request.jwt.claim.role','service_role',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.as_user(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user)::text,true);
end; $$;
create function pg_temp.u(n integer) returns uuid language sql immutable as $$
  select ('f4710000-0000-4000-8000-00000000000'||n)::uuid $$;
create function pg_temp.emp(p text) returns uuid language sql immutable as $$
  select ('f4720000-0000-4000-8000-00000000000'||p)::uuid $$;
create function pg_temp.pipe(p text) returns uuid language sql immutable as $$
  select ('f4730000-0000-4000-8000-00000000000'||p)::uuid $$;
create function pg_temp.stage(p text, k text) returns uuid language sql as $$
  select id from public.pipeline_stages where pipeline_id=pg_temp.pipe(p) and funnel_key=k $$;
create function pg_temp.lead(n integer) returns uuid language sql immutable as $$
  select ('f4750000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid $$;
create function pg_temp.etapa(n integer) returns text language sql as $$
  select s.funnel_key from public.crm_leads l join public.pipeline_stages s on s.id=l.stage_id where l.id=pg_temp.lead(n) $$;

select pg_temp.sem_jwt();
select ok(private.eva_funil_instalar(pg_temp.pipe('a'))>0 and private.eva_funil_instalar(pg_temp.pipe('b'))>0,
  'o funil MobiMedical está instalado nas duas empresas');
select is((select count(*)::integer from public.pipeline_stages where pipeline_id=pg_temp.pipe('a') and funnel_key is not null
  and funnel_phase=private.eva_funnel_phase_of(funnel_key)),13,'cada etapa do funil tem a fase como atributo');

-- Dublês só nesta transação: status único e regra de franquia (lead 9 fica fora da franquia do vendedor).
create table public.f47_teste_status(client_id uuid primary key, status text not null);
create or replace function public.eva_client_status_resolve(p_empresa uuid, p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('status',coalesce((select s.status from public.f47_teste_status s where s.client_id=p_client_id),'OPORTUNIDADE'),
    'statusSince','2026-10-20T12:00:00Z')
$$;
create or replace function public.crm_search_lead_visible(p_empresa_id uuid,p_lead_id uuid,p_assigned_seller_id uuid)
returns boolean language plpgsql stable security definer set search_path='' as $$
begin
  if coalesce(auth.jwt()->>'role','')='service_role' then return true; end if;
  if auth.uid() is null or not private.crm_has_empresa_access(p_empresa_id) then return false; end if;
  return not (p_lead_id='f4750000-0000-4000-8000-000000000009'::uuid and auth.uid()='f4710000-0000-4000-8000-000000000002'::uuid);
end $$;

-- Leads de A: 1 Novo lead (vai ter nome+CPF+telefone) · 2 Com vendedor · 3 Em contato · 4 PAGANTE
-- 5 Qualificado · 9 Novo lead (fora da franquia do vendedor). Lead de B: 51 Com vendedor.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number,assigned_seller_id)
select pg_temp.lead(g),pg_temp.emp('a'),pg_temp.pipe('a'),
  pg_temp.stage('a',case g when 2 then 'COM_VENDEDOR' when 3 then 'EM_CONTATO' when 5 then 'QUALIFICADO' else 'NOVO_LEAD' end),
  'Synthetic Lead '||g,'5541999990'||lpad(g::text,3,'0'),null::uuid
from unnest(array[1,2,3,4,5,9]) g;
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 (pg_temp.lead(51),pg_temp.emp('b'),pg_temp.pipe('b'),pg_temp.stage('b','COM_VENDEDOR'),'Synthetic Lead B',null);
insert into public.f47_teste_status values (pg_temp.lead(4),'PAGANTE');
insert into private.eva_customer_documents(empresa_id,lead_id,kind,document,source)
values(pg_temp.emp('a'),pg_temp.lead(1),'cpf','52998224725','synthetic');
select ok((select bool_and(stage_entered_at is not null) from public.crm_leads where empresa_id in (pg_temp.emp('a'),pg_temp.emp('b'))),
  'lead novo ganha stage_entered_at');

-- ── Flags desligadas: nada muda ──────────────────────────────────────────────────────────────
select pg_temp.as_user(pg_temp.u(1));
select throws_ok($$select public.eva_funnel13_apply('f4720000-0000-4000-8000-00000000000a','f4730000-0000-4000-8000-00000000000a')$$,
  '0A000',null,'com a flag desligada a troca para 13 etapas é recusada');
select throws_ok($$select public.eva_funnel_take_over('f4750000-0000-4000-8000-000000000001')$$,'0A000',null,
  'com a flag da tela desligada não dá para marcar Com vendedor');
select is(public.eva_funnel_deadlines_check(pg_temp.emp('a'))->>'ligada','false','prazo desligado: o verificador não faz nada');
select is((select count(*)::integer from public.eva_lead_profiles where empresa_id=pg_temp.emp('a')),0,
  'perfil vivo desligado: nenhum perfil gravado');
select is((select count(*)::integer from public.pipeline_stages where pipeline_id=pg_temp.pipe('a') and funnel_key='DEGUSTACAO_REALIZADA'),0,
  'sem a troca, o funil continua o de antes (sem Degustação realizada)');
select is((select string_agg(name,' | ' order by position) from public.pipeline_stages where pipeline_id=pg_temp.pipe('a') and funnel_key is not null),
  'Novo lead | Em contato | Qualificado | Proposta enviada | Com vendedor | Degustação | Aguardando pagamento | Cliente ativo | Cortesia | Em atraso | Suspenso | Cancelado | Perdido / sem interesse',
  'nomes e ordem das etapas antigas intactos');
select is(pg_temp.etapa(2),'COM_VENDEDOR','lead em Com vendedor continua lá com a flag desligada');
select pg_temp.sem_jwt();
select is(private.eva_flow_move_stage(pg_temp.lead(3),'COM_VENDEDOR'),null,'Flow no funil antigo: move para Com vendedor como antes');
select is(pg_temp.etapa(3),'COM_VENDEDOR','no funil antigo o Flow ainda usa a etapa');
select pg_temp.as_service();
update public.crm_leads set stage_id=pg_temp.stage('a','EM_CONTATO') where id=pg_temp.lead(3);

-- ── Ligar as flags em A ──────────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values
 (pg_temp.emp('a'),'eva.funnel_13_stages',true),(pg_temp.emp('a'),'eva.crm_funnel_phases',true),
 (pg_temp.emp('a'),'eva.crm_etapa_automatica',true),(pg_temp.emp('a'),'eva.lead_live_profile',true),
 (pg_temp.emp('a'),'eva.funnel_stage_deadline',true);

select pg_temp.as_user(pg_temp.u(2));
select throws_ok($$select public.eva_funnel13_apply('f4720000-0000-4000-8000-00000000000a','f4730000-0000-4000-8000-00000000000a')$$,
  '42501',null,'vendedor não troca o funil (só a Diretoria)');
select pg_temp.as_user(pg_temp.u(3));
select throws_ok($$select public.eva_funnel13_apply('f4720000-0000-4000-8000-00000000000a','f4730000-0000-4000-8000-00000000000a')$$,
  '42501',null,'usuário de outra empresa não troca o funil de A');

select pg_temp.as_user(pg_temp.u(1));
select is((public.eva_funnel13_apply(pg_temp.emp('a'),pg_temp.pipe('a'))->>'markedHumanOwner')::integer,1,
  'a Diretoria aplica as 13 etapas; o lead de Com vendedor ganha a marca');
select is((select string_agg(name||':'||funnel_phase,' | ' order by position) from public.pipeline_stages
    where pipeline_id=pg_temp.pipe('a') and funnel_key is not null and archived_at is null),
  'Novo lead:ATRAIR | Em contato:ATRAIR | Qualificado:ATRAIR | Degustação liberada:EXPERIMENTAR | Degustação realizada:EXPERIMENTAR | Proposta enviada:CONVERTER | Aguardando pagamento inicial:CONVERTER | Cliente ativo:CLIENTE | Cortesia:CLIENTE | Em atraso:RETER | Suspenso:RETER | Cancelado:RETER | Perdido:SAIDA',
  '13 etapas em ordem, com a fase de cada uma');
select ok(exists(select 1 from public.pipeline_stages where pipeline_id=pg_temp.pipe('a') and name='Com vendedor'
  and archived_at is not null and funnel_key is null),'a etapa Com vendedor fica arquivada, sem apagar');
select is(pg_temp.etapa(2),'QUALIFICADO','o lead de Com vendedor vai para a etapa real (no mínimo Qualificado)');
select ok((select human_owner_since is not null from public.crm_leads where id=pg_temp.lead(2)),
  'a marca fica no lead (sem responsável no teste: assigned_seller_id exige pipeline_sellers)');
select is((public.eva_funnel13_apply(pg_temp.emp('a'),pg_temp.pipe('a'))->>'replayed')::boolean,true,'aplicar de novo não muda nada');
select ok(exists(select 1 from public.eva_event_ledger where empresa_id=pg_temp.emp('a') and event_type='crm.funnel13.applied'),
  'a troca vira evento no ledger');
select is(pg_temp.etapa(51),'COM_VENDEDOR','empresa B não é tocada pela troca de A');
select is(private.eva_funil_sync_lead(pg_temp.lead(4)),'CLIENTE_ATIVO','no funil novo o cliente pagante segue o status');

-- Flow no funil novo: Com vendedor = só a marca.
select pg_temp.sem_jwt();
select is(private.eva_flow_move_stage(pg_temp.lead(3),'COM_VENDEDOR'),null,'Flow pede Com vendedor no funil novo');
select ok(pg_temp.etapa(3)='EM_CONTATO' and (select human_owner_since is not null from public.crm_leads where id=pg_temp.lead(3)),
  'no funil novo o Flow só põe a marca e o lead fica na etapa');

-- Avanço automático: nome + CPF + telefone -> Qualificado.
select is(private.eva_crm_etapa_avancar(pg_temp.lead(1)),'QUALIFICADO','nome + CPF + telefone leva o lead a Qualificado');
select is(private.eva_crm_etapa_avancar(pg_temp.lead(1)),null,'só para frente: rodar de novo não muda nada');
select is(private.eva_crm_etapa_avancar(pg_temp.lead(5)),null,'sem CPF o lead não avança por dados');

-- Perfil vivo (regras): a troca de etapa gravou próxima ação, origem e prazo, com evento.
select ok((select next_action='Oferecer a consulta grátis' and stage_deadline_at is not null and field_sources->>'next_action'='rule'
  from public.eva_lead_profiles where lead_id=pg_temp.lead(1)),'perfil vivo: próxima ação e prazo vêm das regras');
select ok(exists(select 1 from public.eva_event_ledger where aggregate_id=pg_temp.lead(1) and event_type='lead.profile.changed'
  and payload->>'source'='rule'),'cada mudança do perfil vira evento no ledger');

-- Fila da IA (F4b): mensagem do cliente entra na fila com a flag ligada.
insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('f4770000-0000-4000-8000-00000000000a',pg_temp.u(1),pg_temp.emp('a'),'Agente A','prospecting','active');
insert into public.conversations(id,agent_id,empresa_id,contact_number,status,last_message_at,created_at) values
 ('f4760000-0000-4000-8000-000000000001','f4770000-0000-4000-8000-00000000000a',pg_temp.emp('a'),'synthetic:f47:1','active',now(),now());
update public.crm_leads set conversation_id='f4760000-0000-4000-8000-000000000001' where id=pg_temp.lead(5);
insert into public.messages(conversation_id,role,content) values ('f4760000-0000-4000-8000-000000000001','user','oi');
select is((select count(*)::integer from private.eva_lead_profile_queue where lead_id=pg_temp.lead(5)),1,
  'mensagem nova do cliente entra na fila da IA econômica');
select pg_temp.as_service();
select ok(public.eva_lead_profile_ai_write((select id from private.eva_lead_profile_queue where lead_id=pg_temp.lead(5)),pg_temp.lead(5),
  '{"temperature":"quente","intent":"contratar","stage_deadline_at":"2000-01-01T00:00:00Z"}'::jsonb) ? 'fields',
  'o worker grava o resultado da IA');
select ok((select temperature='quente' and field_sources->>'temperature'='ai' and stage_deadline_at is distinct from '2000-01-01T00:00:00Z'::timestamptz
  from public.eva_lead_profiles where lead_id=pg_temp.lead(5)),'a IA só preenche os campos dela (o prazo é da regra)');

-- Prazo estourado: 1 evento por entrada na etapa; com marca, vai para "Precisa de você".
update public.crm_leads set stage_entered_at=now()-interval '10 days' where id in (pg_temp.lead(2),pg_temp.lead(3));
select pg_temp.as_user(pg_temp.u(2));
select throws_ok($$select public.eva_funnel_deadlines_check('f4720000-0000-4000-8000-00000000000a')$$,'42501',null,
  'vendedor não roda o verificador de prazo da empresa');
select pg_temp.as_service();
select ok((public.eva_funnel_deadlines_check(pg_temp.emp('a'))->>'estourados')::integer>=2,'o verificador grava o prazo estourado');
select is((public.eva_funnel_deadlines_check(pg_temp.emp('a'))->>'estourados')::integer,0,'não repete o evento da mesma entrada');
select ok((select needs_human and priority=50 from public.eva_lead_profiles where lead_id=pg_temp.lead(2)),
  'lead com vendedor e prazo estourado vai para Precisa de você');

-- Leitura do card e isolamento.
select pg_temp.as_user(pg_temp.u(2));
select is((select count(*)::integer from public.eva_funnel_lead_profiles(pg_temp.emp('a'),array[pg_temp.lead(1),pg_temp.lead(2),pg_temp.lead(9)])),2,
  'vendedor não vê o lead fora da sua franquia');
select ok((select (j->>'com_vendedor')::boolean and j->>'atendimento_humano'='Vendedor' and (j->>'estourou_prazo')::boolean
  and j->>'fase'='ATRAIR' and j->>'funnel_key'='QUALIFICADO'
  from public.eva_funnel_lead_profiles(pg_temp.emp('a'),array[pg_temp.lead(2)]) j),'o card traz fase, marca, quem cuida e prazo');
select is((select count(*)::integer from public.eva_funnel_lead_profiles(pg_temp.emp('b'),array[pg_temp.lead(51)])),0,
  'membro de A não lê perfis de B');
select throws_ok($$select public.eva_funnel_lead_history('f4750000-0000-4000-8000-000000000009')$$,'42501',null,
  'histórico de lead fora da franquia é recusado');
select ok((select count(*) from public.eva_funnel_lead_history(pg_temp.lead(2)))>0,'histórico do lead mostra etapa, marca e prazo');
select is((public.eva_funnel_send_link(pg_temp.lead(1),'portal')->>'sent')::boolean,false,'pedir link só grava o pedido (o envio é da F7)');
select ok(public.eva_funnel_take_over(pg_temp.lead(1))->>'humanOwner'='true'
  and public.eva_funnel_return_to_eva(pg_temp.lead(1))->>'humanOwner'='false','marcar e desmarcar Com vendedor pela tela');
select ok((select (x->>'escopo')='visivel' and jsonb_array_length(x->'stages')=13 from (select public.eva_funnel_panel(pg_temp.emp('a')) x) y),
  'painel do vendedor: só o que ele vê, 13 etapas');
select throws_ok($$select public.eva_funnel_panel('f4720000-0000-4000-8000-00000000000b')$$,'42501',null,'painel de outra empresa é recusado');
select throws_ok($$select public.eva_funnel_stage_config_save('f4720000-0000-4000-8000-00000000000a','PROPOSTA',24,60)$$,'42501',null,
  'vendedor não muda prazo nem chance');

select pg_temp.as_user(pg_temp.u(1));
select is(public.eva_funnel_stage_config_save(pg_temp.emp('a'),'PROPOSTA',24,60)->>'funnelKey','PROPOSTA','a Diretoria muda prazo e chance');
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 (pg_temp.emp('a'),'mobimedical','Individual','monthly',4990,true,'eva_mobimedical_plan_control','f47-ind');
select is((select (x->>'previsao_receita_cents')::bigint from (select public.eva_funnel_panel(pg_temp.emp('a')) x) y),
  (select round(sum(4990*coalesce(r.chance_pct,0)/100.0))::bigint from public.crm_leads l join public.pipeline_stages s on s.id=l.stage_id
    cross join lateral private.eva_funnel_stage_rule(l.empresa_id,s.funnel_key) r
   where l.empresa_id=pg_temp.emp('a') and s.funnel_phase in ('ATRAIR','EXPERIMENTAR','CONVERTER')),
  'previsão de receita = chance x valor (plano padrão) nas fases de venda');

-- Preços: fonte única e edição com auditoria.
select is((select jsonb_array_length(x->'consultas') from (select public.eva_pricing_mobimedical(pg_temp.emp('a')) x) y),2,
  'preços: as duas regras da consulta (pagante e não pagante)');
select ok((select bool_and((c->>'nao_assinante_cents')::bigint in (14990,7500) and (c->>'assinante_cents')::bigint in (9990,4990))
  from jsonb_array_elements((public.eva_pricing_mobimedical(pg_temp.emp('a')))->'consultas') c),'valores atuais do banco');
select throws_ok($$select public.eva_pricing_consultation_save('f4720000-0000-4000-8000-00000000000a','ESPECIALISTA',100,200,'teste')$$,
  '22023',null,'assinante não pode pagar mais que o preço cheio');
insert into public.agent_clinic_config(agent_id,pricing_rules) values
 ('f4770000-0000-4000-8000-00000000000a','[{"label":"Consultas com especialista","promo_price":99.90,"original_price":149.90,"specialty_ids":[]}]'::jsonb)
on conflict (agent_id) do update set pricing_rules=excluded.pricing_rules;
select ok((select jsonb_path_exists(x->'empresasAfetadas','$[*] ? (@.empresa_id == $e)',jsonb_build_object('e',pg_temp.emp('a')))
  from (select public.eva_pricing_consultation_impact(pg_temp.emp('a'),'ESPECIALISTA',15990,10990) x) y)
  and (select non_subscriber_cents=14990 from private.eva_consultation_price_rules where rule_code='ESPECIALISTA'),
  'a prévia lista as empresas afetadas e não grava nada');
select is((public.eva_pricing_consultation_save(pg_temp.emp('a'),'ESPECIALISTA',15990,10990,'teste sintético')->>'changed')::boolean,true,
  'C-level muda o preço da consulta');
select ok((select count(*) from private.eva_pricing_audit where kind='consultation_rule' and empresa_id=pg_temp.emp('a')
  and after ? 'empresas_afetadas')>=1,'a auditoria guarda a lista de empresas afetadas');
select ok((select non_subscriber_cents=15990 from private.eva_consultation_price_rules where rule_code='ESPECIALISTA')
  and exists(select 1 from private.eva_pricing_audit where kind='consultation_rule' and ref='ESPECIALISTA')
  and exists(select 1 from public.eva_event_ledger where event_type='pricing.consultation.changed' and empresa_id=pg_temp.emp('a')),
  'a mudança vale na tabela única, com auditoria e evento');
select ok(public.eva_pricing_special_contract_save(pg_temp.emp('a'),null,'Prefeitura sintética',1500,
  '{"ESPECIALISTA":{"non_subscriber_cents":9000,"subscriber_cents":8000}}'::jsonb,true,'licitação sintética') ? 'id',
  'contrato especial com preço por vida e tabela própria');
select pg_temp.as_user(pg_temp.u(2));
select throws_ok($$select public.eva_pricing_consultation_save('f4720000-0000-4000-8000-00000000000a','ESPECIALISTA',100,50,'x x x')$$,
  '42501',null,'vendedor não muda preço');
select pg_temp.as_user(pg_temp.u(3));
select throws_ok($$select public.eva_pricing_mobimedical('f4720000-0000-4000-8000-00000000000a')$$,'42501',null,
  'outra empresa não lê os preços de A');

-- Ofertas NR-1/repetidas: lista para o dono; pausar só com a flag.
select pg_temp.as_user(pg_temp.u(1));
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('f4780000-0000-4000-8000-000000000001',pg_temp.emp('a'),'mobimedical','P.A. + NR-1','monthly',4990,true,'gestor_clinica_catalog','f47-nr1'),
 ('f4780000-0000-4000-8000-000000000002',pg_temp.emp('a'),'mobimedical','P.A. Individual','monthly',4990,true,'gestor_clinica_catalog','f47-pa'),
 ('f4780000-0000-4000-8000-000000000003',pg_temp.emp('a'),'mobimedical','Outra coisa','monthly',4990,true,'gestor_clinica_catalog','f47-outra');
select is((select count(*)::integer from public.eva_finance_offers_pause_candidates(pg_temp.emp('a'))),2,
  'candidatas: a NR-1 e a que repete o plano Individual (a outra fica fora)');
select ok((select bool_and(active) from public.eva_finance_offers where id::text like 'f4780000%'),'a migration não pausa nada');
select throws_ok($$select public.eva_finance_offers_pause('f4720000-0000-4000-8000-00000000000a',array['f4780000-0000-4000-8000-000000000001'::uuid],'aprovado')$$,
  '0A000',null,'com a flag desligada nada é pausado');
select pg_temp.as_service();
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values (pg_temp.emp('a'),'eva.finance_offers_cleanup',true);
select pg_temp.as_user(pg_temp.u(1));
select is((public.eva_finance_offers_pause(pg_temp.emp('a'),array['f4780000-0000-4000-8000-000000000001'::uuid,
  'f4780000-0000-4000-8000-000000000003'::uuid],'aprovado pelo dono')->>'count')::integer,1,
  'pausa só a aprovada que é candidata (a outra é ignorada)');
select ok((select not active from public.eva_finance_offers where id='f4780000-0000-4000-8000-000000000001')
  and (select active from public.eva_finance_offers where id='f4780000-0000-4000-8000-000000000003'),
  'pausada sem apagar; a não candidata continua ativa');

-- Higiene.
select pg_temp.as_user(pg_temp.u(1));
insert into public.crm_lead_duplicate_links(empresa_id,lead_id,canonical_lead_id,matched_on,source)
values(pg_temp.emp('a'),pg_temp.lead(5),pg_temp.lead(1),'phone_br','synthetic');
select is((select count(*)::integer from public.eva_crm_duplicate_suggestions(pg_temp.emp('a'))),1,'sugestão de duplicado (não junta sozinho)');
select is(pg_temp.etapa(5) is not null and (select lifecycle_status from public.crm_leads where id=pg_temp.lead(5))<>'archived',true,
  'a sugestão não arquiva nem mescla nada');
select lives_ok($$select * from public.eva_diretoria_lsx_pending('f4720000-0000-4000-8000-00000000000a')$$,'Diretoria lista as pendências da LSX');
select pg_temp.as_user(pg_temp.u(2));
select throws_ok($$select * from public.eva_diretoria_lsx_pending('f4720000-0000-4000-8000-00000000000a')$$,'42501',null,
  'pendências da LSX só para a Diretoria');
select ok((public.eva_crm_lead_family(pg_temp.lead(1))->>'ehTitular')::boolean,'família: sem vínculo o lead é o próprio titular');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do nothing;
insert into public.eva_client_relationships(empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type)
select pg_temp.emp('a'),p.id,pg_temp.lead(1),pg_temp.lead(9),'DEPENDENT' from public.eva_products p where p.code='MOBIMEDICAL';
select ok((select d->>'name' is null and d->>'id'=pg_temp.lead(9)::text
  from jsonb_array_elements(public.eva_crm_lead_family(pg_temp.lead(1))->'dependentes') d),
  'família: dependente de outra franquia aparece sem nome');

-- ── Reverter: tudo volta como na foto ────────────────────────────────────────────────────────
select pg_temp.as_user(pg_temp.u(1));
select is((public.eva_funnel13_revert(pg_temp.emp('a'),pg_temp.pipe('a'))->>'reverted')::boolean,true,'a Diretoria reverte a troca');
select is((select string_agg(name,' | ' order by position) from public.pipeline_stages where pipeline_id=pg_temp.pipe('a') and funnel_key is not null),
  'Novo lead | Em contato | Qualificado | Proposta enviada | Com vendedor | Degustação | Aguardando pagamento | Cliente ativo | Cortesia | Em atraso | Suspenso | Cancelado | Perdido / sem interesse',
  'as 13 etapas antigas voltam com nome e ordem');
select is(pg_temp.etapa(2),'COM_VENDEDOR','o lead que estava em Com vendedor volta para lá');
select ok(pg_temp.etapa(3)='COM_VENDEDOR' and (select human_owner_since is not null from public.crm_leads where id=pg_temp.lead(3)),
  'marca posta depois da troca é preservada (e o lead vai para Com vendedor)');
select ok((select human_owner_since is null from public.crm_leads where id=pg_temp.lead(1)),'quem voltou para a Eva continua sem marca');
select ok(exists(select 1 from public.pipeline_stages where pipeline_id=pg_temp.pipe('a') and name='Degustação realizada'
  and archived_at is not null and funnel_key is null),'a etapa criada pela troca fica arquivada, sem apagar');
select is((public.eva_funnel13_revert(pg_temp.emp('a'),pg_temp.pipe('a'))->>'reverted')::boolean,false,'reverter de novo não faz nada');
select is((public.eva_funnel13_apply(pg_temp.emp('a'),pg_temp.pipe('a'))->>'createdStages')::integer,1,
  'aplicar de novo reaproveita a etapa arquivada');
select is((select count(*)::integer from public.pipeline_stages where pipeline_id=pg_temp.pipe('a') and name='Degustação realizada'),1,
  'sem etapa duplicada depois de aplicar, reverter e aplicar');

select * from finish();
rollback;
