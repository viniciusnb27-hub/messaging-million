-- Campanhas por cidade em lotes (20261115900000): o lote seguinte só começa se a série da cidade e do
-- segmento estiver em andamento (play do dono) e a flag ligada; B2B não inicia; a pausa para a
-- sequência. Dado sintético; nenhum provedor ou mensagem é tocado; tudo volta no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(96);

insert into auth.users(id, email) values
  ('e8591500-0000-4000-8000-000000000001', 'lotes-owner@example.invalid'),
  ('e8591500-0000-4000-8000-000000000002', 'lotes-reader@example.invalid'),
  ('e8591500-0000-4000-8000-000000000003', 'lotes-outsider@example.invalid');
insert into public.profiles(id, active) values
  ('e8591500-0000-4000-8000-000000000001', true),
  ('e8591500-0000-4000-8000-000000000002', true),
  ('e8591500-0000-4000-8000-000000000003', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('e8591500-0000-4000-8000-000000000001', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e8591500-0000-4000-8000-000000000001', 'Synthetic lotes owner')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug) values
  ('e8591500-0000-4000-8000-000000000010', 'Lotes fixture', 'lotes-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8591500-0000-4000-8000-000000000010', 'e8591500-0000-4000-8000-000000000001', 'admin', true),
  ('e8591500-0000-4000-8000-000000000010', 'e8591500-0000-4000-8000-000000000002', 'admin', true);
-- O leitor vê integrações (a tela) mas não é o dono C-Level.
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('e8591500-0000-4000-8000-000000000010', 'e8591500-0000-4000-8000-000000000002', 'integrations.read', 'grant',
   'Synthetic lotes reader');
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('e8591500-0000-4000-8000-000000000030', 'e8591500-0000-4000-8000-000000000001',
   'e8591500-0000-4000-8000-000000000010', 'Lotes prospecting', 'prospecting', 'active');

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;
create function pg_temp.act_as_maintenance() returns void language sql as $$
  select set_config('request.jwt.claims', '', true);
  select set_config('request.jwt.claim.sub', '', true);
  select set_config('request.jwt.claim.role', '', true);
$$;
create function pg_temp.lote_status(p_name text) returns text language sql as $$
  select status::text from public.blast_campaigns where name = p_name;
$$;

-- Lotes entram sem os gatilhos (rodando exigiria o WhatsApp ligado). Nome no formato do contrato.
set local session_replication_role = replica;
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds)
select gen_random_uuid(), 'e8591500-0000-4000-8000-000000000001', 'e8591500-0000-4000-8000-000000000010',
       'e8591500-0000-4000-8000-000000000030', v.name, v.status::public.campaign_status, 'whatsapp', 90
  from (values
    ('PR · Alfa · MEI · Lote 01', 'completed'), ('PR · Alfa · MEI · Lote 02', 'pending'), ('PR · Alfa · MEI · Lote 03', 'pending'),
    ('PR · Beta · MEI · Lote 01', 'completed'), ('PR · Beta · MEI · Lote 02', 'pending'),
    ('PR · Gama · MEI · Lote 01', 'running'),   ('PR · Gama · MEI · Lote 02', 'pending'),
    ('PR · Delta · MEI · Lote 01', 'completed'), ('PR · Delta · MEI · Lote 02', 'pending'),
    ('PR · Eta · B2B · Lote 01', 'completed'),  ('PR · Eta · B2B · Lote 02', 'pending'),
    ('PR · Teta · Restaurante · Lote 01', 'completed'), ('PR · Teta · Restaurante · Lote 02', 'pending')
  ) v(name, status);
set local session_replication_role = origin;

select is((select count(*)::integer from private.eva_campanha_lotes where empresa_id = 'e8591500-0000-4000-8000-000000000010'),
  13, 'o nome "UF · Cidade · Segmento · Lote NN" vira UF, cidade, segmento e número');
select is((select segmento from private.eva_campanha_lotes where name = 'PR · Teta · Restaurante · Lote 02'),
  'restaurante', 'segmento lido do nome');

-- Séries: Alfa, Beta (parada), Gama (rodando), Delta (pausada), Eta (B2B), Teta.
select private.eva_lote_series_ensure('e8591500-0000-4000-8000-000000000010', 'PR', c.cidade, c.segmento)
  from (values ('Alfa', 'mei'), ('Beta', 'mei'), ('Gama', 'mei'), ('Delta', 'mei'), ('Eta', 'b2b'), ('Teta', 'restaurante')) c(cidade, segmento);
select ok((select blocked from public.blast_lote_series where cidade = 'Eta' and segmento = 'b2b'),
  'B2B nasce bloqueado (não disparar ainda)');
select ok(not (select blocked from public.blast_lote_series where cidade = 'Alfa' and segmento = 'mei'),
  'MEI nasce liberado');
update public.blast_lote_series set status = 'running', updated_by = 'e8591500-0000-4000-8000-000000000001'
 where cidade in ('Alfa', 'Gama', 'Teta');
update public.blast_lote_series set status = 'paused' where cidade = 'Delta';
-- Série B2B marcada como rodando à força: a sequência ainda a ignora enquanto bloqueada.
update public.blast_lote_series set status = 'running', updated_by = 'e8591500-0000-4000-8000-000000000001'
 where cidade = 'Eta';

-- Flag desligada (padrão): nada avança.
select ok(not private.eva_chips_flag('e8591500-0000-4000-8000-000000000010', 'eva.campanhas_lotes_sequencia'),
  'a flag nasce desligada');
select private.eva_campanhas_lotes_advance();
select is(pg_temp.lote_status('PR · Alfa · MEI · Lote 02'), 'pending', 'flag desligada: o lote seguinte não inicia');
select is(pg_temp.lote_status('PR · Teta · Restaurante · Lote 02'), 'pending', 'flag desligada: restaurante também não');

-- Flag ligada: só a série em andamento, sem lote rodando e liberada tenta o próximo lote.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('e8591500-0000-4000-8000-000000000010', 'eva.campanhas_lotes_sequencia', true);
select private.eva_campanhas_lotes_advance();
select ok(
  pg_temp.lote_status('PR · Alfa · MEI · Lote 02') = 'running'
  or (select last_block from public.blast_lote_series where cidade = 'Alfa') in ('aguardando_contatos')
  or (select last_block from public.blast_lote_series where cidade = 'Alfa') like 'blocked:%',
  'série em andamento: o lote 02 é tentado (inicia, espera contatos ou é barrado pelas travas, com o motivo)');
select is(pg_temp.lote_status('PR · Alfa · MEI · Lote 03'), 'pending', 'só o próximo lote é considerado, nunca dois');
select is(pg_temp.lote_status('PR · Beta · MEI · Lote 02'), 'pending',
  'cidade que o dono não pôs em andamento (parada) não inicia sozinha');
select is(pg_temp.lote_status('PR · Gama · MEI · Lote 02'), 'pending', 'com um lote ainda rodando, o seguinte espera');
select is(pg_temp.lote_status('PR · Delta · MEI · Lote 02'), 'pending', 'série pausada não avança');
select is(pg_temp.lote_status('PR · Eta · B2B · Lote 02'), 'pending', 'B2B bloqueado não inicia');
select is((select last_block from public.blast_lote_series where cidade = 'Eta'), null, 'B2B bloqueado nem é tentado');

-- Dono: B2B tem o play bloqueado; a pausa para a sequência.
select pg_temp.act_as('e8591500-0000-4000-8000-000000000001');
select throws_ok(
  $q$select public.eva_campanhas_lotes_control('e8591500-0000-4000-8000-000000000010', 'PR', 'Eta', 'b2b', 'start')$q$,
  '55000', 'campanhas_lotes_segmento_bloqueado',
  'nega com 55000: campanhas_lotes_segmento_bloqueado');
select public.eva_campanhas_lotes_control('e8591500-0000-4000-8000-000000000010', 'PR', 'Gama', 'mei', 'pause');
select pg_temp.act_as_maintenance();
select is((select status from public.blast_lote_series where cidade = 'Gama'), 'paused', 'pausa: a série vai a paused');
select is(pg_temp.lote_status('PR · Gama · MEI · Lote 01'), 'paused', 'pausa: o lote em andamento pausa');
select private.eva_campanhas_lotes_advance();
select is(pg_temp.lote_status('PR · Gama · MEI · Lote 02'), 'pending', 'pausada a série, o lote seguinte não começa');

-- Regra 1: o lote seguinte é GERADO quando o anterior termina (só o lote 01 existe antes).
set local session_replication_role = replica;
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds,
  lote_uf, lote_cidade, lote_segmento, lote_numero)
values ('e8591500-0000-4000-8000-0000000003a1', 'e8591500-0000-4000-8000-000000000001',
  'e8591500-0000-4000-8000-000000000010', 'e8591500-0000-4000-8000-000000000030',
  'PR · Iota · MEI · Lote 01', 'completed', 'whatsapp', 90, 'PR', 'Iota', 'mei', 1);
set local session_replication_role = origin;
select private.eva_lote_series_ensure('e8591500-0000-4000-8000-000000000010', 'PR', 'Iota', 'mei');
update public.blast_lote_series set status = 'running', updated_by = 'e8591500-0000-4000-8000-000000000001'
 where cidade = 'Iota';
select private.eva_campanhas_lotes_advance();
select is(pg_temp.lote_status('PR · Iota · MEI · Lote 02'), 'pending',
  'lote 01 concluído e série em andamento: o lote 02 é gerado em rascunho');
select is((select lote_numero from public.blast_campaigns where name = 'PR · Iota · MEI · Lote 02'), 2,
  'o lote gerado leva o número seguinte');
select is((select last_block from public.blast_lote_series where cidade = 'Iota'), 'aguardando_contatos',
  'lote gerado sem contatos espera a busca no Cofre');
select private.eva_campanhas_lotes_advance();
select is((select count(*)::integer from public.blast_campaigns where name like 'PR · Iota · MEI · Lote%'), 2,
  'enquanto o lote 02 espera contatos, nenhum lote 03 é gerado');
select pg_temp.act_as('e8591500-0000-4000-8000-000000000001');
select is((public.eva_campanhas_lotes_fill_done(
    (select id from public.blast_campaigns where name = 'PR · Iota · MEI · Lote 02')) ->> 'archived')::boolean,
  true, 'busca sem nenhum contato novo: o lote gerado é arquivado');
select pg_temp.act_as_maintenance();
select is((select status from public.blast_lote_series where cidade = 'Iota'), 'completed',
  'sem contatos novos, a série conclui');

-- Regra 4: janela por segmento com mais de um intervalo por dia (seg 09/11/2026, America/Sao_Paulo = UTC-3).
select ok(private.eva_lote_window_open('restaurante', '2026-11-09 09:00-03'), 'restaurante abre às 09:00');
select ok(not private.eva_lote_window_open('restaurante', '2026-11-09 11:30-03'), 'restaurante fecha das 11 às 14');
select ok(not private.eva_lote_window_open('restaurante', '2026-11-09 12:30-03'), 'restaurante segue fechado ao meio-dia');
select ok(private.eva_lote_window_open('restaurante', '2026-11-09 14:00-03'), 'restaurante volta às 14:00');
select ok(not private.eva_lote_window_open('restaurante', '2026-11-09 17:59:30-03'),
  'restaurante fecha 1 minuto antes das 18:00');
select ok(not private.eva_lote_window_open('restaurante', '2026-11-09 18:30-03'), 'restaurante não envia depois das 18h');
select ok(private.eva_lote_window_open('mei', '2026-11-09 12:30-03'), 'MEI envia ao meio-dia');
select ok(private.eva_lote_window_open('mei', '2026-11-09 18:30-03'), 'MEI envia às 18:30');
select ok(not private.eva_lote_window_open('mei', '2026-11-09 19:10-03'), 'MEI fecha às 19:00');
select ok(not private.eva_lote_window_open('mei', '2026-11-14 10:00-03'), 'sábado não envia');
select ok(not private.eva_lote_window_open('b2b', '2026-11-09 10:00-03'), 'B2B não tem janela (fora)');

-- Regra 3: DDD local.
select is(private.eva_device_ddd('5541999990000'), '41', 'DDD do chip com 55');
select is(private.eva_device_ddd('(47) 99999-0000'), '47', 'DDD do chip sem 55');
select is(private.eva_lote_cidade_ddd('PR', 'Curitiba'), '41', 'Curitiba = 41');
select is(private.eva_lote_cidade_ddd('SC', 'Joinville'), '47', 'Joinville = 47');
select is(private.eva_lote_cidade_ddd('SC', 'Florianópolis'), '48', 'Florianópolis = 48');
select is(private.eva_lote_cidade_ddd('RS', 'Porto Alegre'), '51', 'Porto Alegre = 51');
select is(private.eva_lote_cidade_ddd('RS', 'Rio Grande'), '53', 'Rio Grande = 53');
select is(private.eva_lote_cidade_ddd('PR', 'Alfa'), null, 'cidade sem DDD cadastrado não tem regra (não envia)');

insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('e8591500-0000-4000-8000-0000000004a1', 'e8591500-0000-4000-8000-000000000001', 'chip-41', 'chip41', 'uazapi', 'connected', '5541999990001'),
  ('e8591500-0000-4000-8000-0000000004a2', 'e8591500-0000-4000-8000-000000000001', 'chip-51', 'chip51', 'uazapi', 'connected', '5551999990002');
set local session_replication_role = replica;
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds)
values ('e8591500-0000-4000-8000-0000000005a1', 'e8591500-0000-4000-8000-000000000001',
  'e8591500-0000-4000-8000-000000000010', 'e8591500-0000-4000-8000-000000000030',
  'PR · Curitiba · MEI · Lote 01', 'running', 'whatsapp', 90);
set local session_replication_role = origin;
select ok(private.eva_lote_device_blocked('e8591500-0000-4000-8000-0000000005a1', 'e8591500-0000-4000-8000-0000000004a2'),
  'chip DDD 51 não envia lote de Curitiba (41)');
select ok(not private.eva_lote_device_blocked('e8591500-0000-4000-8000-0000000005a1', 'e8591500-0000-4000-8000-0000000004a1'),
  'chip DDD 41 envia lote de Curitiba');
select ok(private.eva_lote_device_blocked('e8591500-0000-4000-8000-0000000003a1', 'e8591500-0000-4000-8000-0000000004a1'),
  'lote de cidade sem DDD cadastrado não libera chip nenhum');
select is(private.eva_lote_gate_reason('e8591500-0000-4000-8000-0000000005a1',
    'e8591500-0000-4000-8000-000000000010', 'PR', 'Curitiba', 'mei'), 'falta_chip_ddd_41',
  'sem chip do DDD ligado ao agente da campanha, o lote espera: falta chip DDD 41');
select private.eva_lote_series_ensure('e8591500-0000-4000-8000-000000000010', 'PR', 'Curitiba', 'mei');
update public.blast_lote_series set status = 'running', updated_by = 'e8591500-0000-4000-8000-000000000001'
 where cidade = 'Curitiba';
select private.eva_campanhas_lotes_advance();
select is(pg_temp.lote_status('PR · Curitiba · MEI · Lote 01'), 'paused', 'sem chip do DDD, o lote em andamento pausa');
select is((select pause_code from public.blast_campaigns where name = 'PR · Curitiba · MEI · Lote 01'), 'lote_ddd',
  'a pausa do sistema leva o código lote_ddd (não é a pausa manual)');
select is((select last_block from public.blast_lote_series where cidade = 'Curitiba'), 'falta_chip_ddd_41',
  'a tela recebe o aviso falta chip DDD 41');
-- Lote marcado nao_disparar não é retomado pelo resume do sistema.
update public.blast_campaigns set source_query = '{"filters":{"meta":{"nao_disparar":true}}}'::jsonb
 where name = 'PR · Curitiba · MEI · Lote 01';
select private.eva_lote_resume((select id from public.blast_campaigns where name = 'PR · Curitiba · MEI · Lote 01'), false);
select is(pg_temp.lote_status('PR · Curitiba · MEI · Lote 01'), 'paused',
  'o resume do sistema não retoma lote marcado nao_disparar');
update public.blast_campaigns set source_query = '{}'::jsonb where name = 'PR · Curitiba · MEI · Lote 01';
select set_config('eva.lote_series_start', 'off', true);

-- Regra 2: 60% restaurante e 40% MEI do que foi enviado hoje; a sobra vai para o outro.
set local session_replication_role = replica;
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds)
values ('e8591500-0000-4000-8000-0000000006a1', 'e8591500-0000-4000-8000-000000000001',
  'e8591500-0000-4000-8000-000000000010', 'e8591500-0000-4000-8000-000000000030',
  'RS · Porto Alegre · Restaurante · Lote 01', 'running', 'whatsapp', 90),
 ('e8591500-0000-4000-8000-0000000006a2', 'e8591500-0000-4000-8000-000000000001',
  'e8591500-0000-4000-8000-000000000010', 'e8591500-0000-4000-8000-000000000030',
  'RS · Porto Alegre · MEI · Lote 01', 'running', 'whatsapp', 90);
set local session_replication_role = origin;
select private.eva_lote_series_ensure('e8591500-0000-4000-8000-000000000010', 'RS', 'Porto Alegre', c.s)
  from (values ('restaurante'), ('mei')) c(s);
update public.blast_lote_series set status = 'running' where cidade = 'Porto Alegre';
insert into public.blast_contacts(id, campaign_id, phone, status, sent_at)
select gen_random_uuid(), 'e8591500-0000-4000-8000-0000000006a1', '55519880100' || g, 'sent', now()
  from generate_series(1, 7) g;
insert into public.blast_contacts(id, campaign_id, phone, status, sent_at)
select gen_random_uuid(), 'e8591500-0000-4000-8000-0000000006a2', '55519880200' || g, 'sent', now()
  from generate_series(1, 3) g;
insert into public.blast_contacts(id, campaign_id, phone, status) values
  (gen_random_uuid(), 'e8591500-0000-4000-8000-0000000006a1', '5551988030001', 'pending'),
  (gen_random_uuid(), 'e8591500-0000-4000-8000-0000000006a2', '5551988030002', 'pending');
select ok(private.eva_lote_share_blocked('e8591500-0000-4000-8000-000000000010', 'restaurante'),
  'restaurante com 70% do dia passa a vez');
select ok(not private.eva_lote_share_blocked('e8591500-0000-4000-8000-000000000010', 'mei'),
  'MEI com 30% do dia segue enviando');
delete from public.blast_contacts
 where campaign_id = 'e8591500-0000-4000-8000-0000000006a2' and status = 'pending';
select ok(not private.eva_lote_share_blocked('e8591500-0000-4000-8000-000000000010', 'restaurante'),
  'MEI sem contato pendente: a sobra vai para o restaurante');
select is((select weight from public.blast_lote_segment_rules where segmento = 'restaurante'), 60,
  'peso do restaurante = 60');
select is((select weight from public.blast_lote_segment_rules where segmento = 'mei'), 40, 'peso do MEI = 40');
select ok(not exists (select 1 from public.blast_lote_segment_rules where segmento = 'b2b'),
  'B2B fica fora da proporção');

-- Revisão de segurança: quem não é dono C-Level, outra empresa e os caminhos de início.
select pg_temp.act_as('e8591500-0000-4000-8000-000000000003');
select throws_ok(
  $q$select public.eva_campanhas_lotes_overview('e8591500-0000-4000-8000-000000000010')$q$,
  '42501', 'campanhas_lotes_access_denied',
  'nega com 42501: campanhas_lotes_access_denied');
select throws_ok(
  $q$select public.eva_campanhas_lotes_control('e8591500-0000-4000-8000-000000000010', 'PR', 'Beta', 'mei', 'pause')$q$,
  '42501', 'whatsapp_scope_admin_c_level_required',
  'nega com 42501: whatsapp_scope_admin_c_level_required');
select throws_ok(
  $q$select public.eva_campaign_offered_take('e8591500-0000-4000-8000-0000000003a1')$q$,
  '42501', 'whatsapp_scope_admin_c_level_required',
  'nega com 42501: whatsapp_scope_admin_c_level_required');
select pg_temp.act_as('e8591500-0000-4000-8000-000000000002');
select throws_ok(
  $q$select public.eva_campanhas_lotes_control('e8591500-0000-4000-8000-000000000010', 'PR', 'Beta', 'mei', 'start')$q$,
  '42501', 'whatsapp_scope_admin_c_level_required',
  'nega com 42501: whatsapp_scope_admin_c_level_required');
select throws_ok(
  $q$select public.eva_campanhas_lotes_control('e8591500-0000-4000-8000-000000000010', 'PR', 'Eta', 'b2b', 'unblock')$q$,
  '42501', 'whatsapp_scope_admin_c_level_required',
  'nega com 42501: whatsapp_scope_admin_c_level_required');
select throws_ok(
  $q$select public.eva_campanhas_lotes_fill_done('e8591500-0000-4000-8000-0000000003a1')$q$,
  '42501', 'whatsapp_scope_admin_c_level_required',
  'nega com 42501: whatsapp_scope_admin_c_level_required');
select throws_ok(
  $q$select public.eva_campaign_offered_take('e8591500-0000-4000-8000-0000000003a1')$q$,
  '42501', 'whatsapp_scope_admin_c_level_required',
  'nega com 42501: whatsapp_scope_admin_c_level_required');
select throws_ok(
  $q$select public.eva_campaign_offered_ack('e8591500-0000-4000-8000-0000000003a1', array['5541988000001'])$q$,
  '42501', 'whatsapp_scope_admin_c_level_required',
  'nega com 42501: whatsapp_scope_admin_c_level_required');
select ok(jsonb_typeof(public.eva_campanhas_lotes_overview('e8591500-0000-4000-8000-000000000010') -> 'lotes') = 'array',
  'quem lê integrações vê a tela, sem poder controlar');
select is((public.eva_campanhas_lotes_overview('e8591500-0000-4000-8000-000000000010') ->> 'canControl')::boolean, false,
  'o leitor não recebe permissão de controle');
select pg_temp.act_as_maintenance();

-- O lançamento normal (e qualquer UPDATE de usuário) não põe lote em execução.
select pg_temp.act_as('e8591500-0000-4000-8000-000000000001');
select throws_ok(
  $q$update public.blast_campaigns set status = 'running' where name = 'PR · Beta · MEI · Lote 02'$q$,
  '55000', 'campaign_lote_series_only',
  'nega com 55000: campaign_lote_series_only');
select throws_ok(
  $q$update public.blast_campaigns set status = 'running' where name = 'PR · Eta · B2B · Lote 02'$q$,
  '55000', 'campaign_lote_series_only',
  'nega com 55000: campaign_lote_series_only');
select pg_temp.act_as_maintenance();

-- B2B bloqueado nunca inicia, nem pelo início do lote.
insert into public.blast_contacts(id, campaign_id, phone, status)
select gen_random_uuid(), id, '5541977000001', 'pending' from public.blast_campaigns where name = 'PR · Eta · B2B · Lote 02';
select is(private.eva_lote_start((select id from public.blast_campaigns where name = 'PR · Eta · B2B · Lote 02'),
    'e8591500-0000-4000-8000-000000000001', 'teste'), 'blocked:segmento_bloqueado',
  'B2B bloqueado não inicia nem pelo início do lote');

-- Lote marcado nao_disparar (source_query.filters.meta.nao_disparar): não inicia e o B2B não é liberado.
update public.blast_campaigns
   set source_query = '{"filters":{"meta":{"nao_disparar":true}}}'::jsonb
 where name = 'PR · Eta · B2B · Lote 02';
select is(private.eva_lote_start((select id from public.blast_campaigns where name = 'PR · Eta · B2B · Lote 02'),
    'e8591500-0000-4000-8000-000000000001', 'teste'), 'blocked:nao_disparar',
  'lote marcado nao_disparar não inicia');
select pg_temp.act_as('e8591500-0000-4000-8000-000000000001');
select throws_ok(
  $q$select public.eva_campanhas_lotes_control('e8591500-0000-4000-8000-000000000010', 'PR', 'Eta', 'b2b', 'unblock')$q$,
  '55000', 'campanhas_lotes_nao_disparar',
  'o B2B não é liberado enquanto houver lote com nao_disparar');
select pg_temp.act_as_maintenance();
update public.blast_campaigns set source_query = '{}'::jsonb where name = 'PR · Eta · B2B · Lote 02';
select pg_temp.act_as('e8591500-0000-4000-8000-000000000001');
select is((public.eva_campanhas_lotes_control('e8591500-0000-4000-8000-000000000010', 'PR', 'Eta', 'b2b', 'unblock')
    ->> 'status'), 'running', 'tirada a marca, o dono libera o B2B');
select pg_temp.act_as_maintenance();
select ok(not (select blocked from public.blast_lote_series where cidade = 'Eta'), 'a série do B2B ficou liberada');
update public.blast_campaigns
   set source_query = '{"filters":{"meta":{"nao_disparar":true}}}'::jsonb
 where name = 'PR · Eta · B2B · Lote 02';

-- "Ofertado" no envio vale só para campanha de lote (campanha comum segue marcando na importação).
set local session_replication_role = replica;
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds)
values ('e8591500-0000-4000-8000-0000000009a1', 'e8591500-0000-4000-8000-000000000001',
  'e8591500-0000-4000-8000-000000000010', 'e8591500-0000-4000-8000-000000000030', 'Campanha comum', 'pending', 'whatsapp', 90);
set local session_replication_role = origin;
select pg_temp.act_as('e8591500-0000-4000-8000-000000000002');
select is((public.eva_campaign_offered_state('e8591500-0000-4000-8000-0000000003a1') ->> 'markOnSend')::boolean, true,
  'campanha de lote marca o ofertado no envio');
select is((public.eva_campaign_offered_state('e8591500-0000-4000-8000-0000000009a1') ->> 'markOnSend')::boolean, false,
  'campanha comum (fora de lote) continua marcando na importação');
select pg_temp.act_as_maintenance();

-- Flag desligada: o play é recusado.
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'e8591500-0000-4000-8000-000000000010' and flag_key = 'eva.campanhas_lotes_sequencia';
select pg_temp.act_as('e8591500-0000-4000-8000-000000000001');
select throws_ok(
  $q$select public.eva_campanhas_lotes_control('e8591500-0000-4000-8000-000000000010', 'PR', 'Beta', 'mei', 'start')$q$,
  '55000', 'campanhas_lotes_flag_desligada',
  'nega com 55000: campanhas_lotes_flag_desligada');
select pg_temp.act_as_maintenance();
update private.eva_feature_flag_overrides set enabled = true
 where empresa_id = 'e8591500-0000-4000-8000-000000000010' and flag_key = 'eva.campanhas_lotes_sequencia';

-- Chip sem atribuição à empresa não conta como chip do DDD; o da empresa conta.
insert into public.crm_empresas(id, name, slug) values
  ('e8591500-0000-4000-8000-000000000011', 'Lotes outra empresa', 'lotes-outra');
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('e8591500-0000-4000-8000-0000000004a3', 'e8591500-0000-4000-8000-000000000001', 'chip-47-outra', 'chip47o', 'uazapi', 'connected', '5547999990003'),
  ('e8591500-0000-4000-8000-0000000004a4', 'e8591500-0000-4000-8000-000000000001', 'chip-47', 'chip47', 'uazapi', 'connected', '5547999990004');
insert into public.device_empresa_assignments(device_id, empresa_id, product_key) values
  ('e8591500-0000-4000-8000-0000000004a3', 'e8591500-0000-4000-8000-000000000011', 'MOBIMEDICAL');
set local session_replication_role = replica;
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds)
values ('e8591500-0000-4000-8000-0000000007a1', 'e8591500-0000-4000-8000-000000000001',
  'e8591500-0000-4000-8000-000000000010', 'e8591500-0000-4000-8000-000000000030',
  'SC · Joinville · MEI · Lote 01', 'pending', 'whatsapp', 90);
set local session_replication_role = origin;
insert into public.blast_contacts(id, campaign_id, phone, status) values
  (gen_random_uuid(), 'e8591500-0000-4000-8000-0000000007a1', '5547988000001', 'pending');
-- O chip DDD 47 da outra empresa não pode ser ligado ao agente desta (trava de tenant) e não conta.
select ok(not private.eva_lote_has_ddd_chip('e8591500-0000-4000-8000-0000000007a1', '47'),
  'chip DDD 47 de outra empresa não vale para a campanha');
insert into public.device_empresa_assignments(device_id, empresa_id, product_key) values
  ('e8591500-0000-4000-8000-0000000004a4', 'e8591500-0000-4000-8000-000000000010', 'MOBIMEDICAL');
insert into public.agent_devices(agent_id, device_id, lifecycle) values
  ('e8591500-0000-4000-8000-000000000030', 'e8591500-0000-4000-8000-0000000004a4', 'active');
select ok(private.eva_lote_has_ddd_chip('e8591500-0000-4000-8000-0000000007a1', '47'),
  'chip DDD 47 da empresa, ligado ao agente, vale');

-- Play fora da janela: o início recusa e o play do dono fica adiado (nada é enfileirado).
update public.blast_lote_segment_rules set weekdays = '{}';
select is(private.eva_lote_start('e8591500-0000-4000-8000-0000000007a1',
    'e8591500-0000-4000-8000-000000000001', 'teste'), 'blocked:fora_da_janela',
  'o início do lote recusa fora da janela do segmento');
select pg_temp.act_as('e8591500-0000-4000-8000-000000000001');
select is((public.eva_campanhas_lotes_control('e8591500-0000-4000-8000-000000000010', 'SC', 'Joinville', 'mei', 'start')
    ->> 'deferred')::boolean, true, 'play fora da janela fica adiado');
select pg_temp.act_as_maintenance();
select is(pg_temp.lote_status('SC · Joinville · MEI · Lote 01'), 'pending',
  'fora da janela o lote continua em rascunho (o planejador não enfileira)');
select private.eva_campanhas_lotes_advance();
select is(pg_temp.lote_status('SC · Joinville · MEI · Lote 01'), 'pending',
  'a sequência também não inicia fora da janela');
select is((select last_block from public.blast_lote_series where cidade = 'Joinville'), 'fora_da_janela',
  'o motivo fica registrado para a tela');
update public.blast_lote_segment_rules set weekdays = '{1,2,3,4,5}';

-- Dono revalidado: série em nome de quem não é mais dono C-Level pausa e nada é gerado.
set local session_replication_role = replica;
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds,
  lote_uf, lote_cidade, lote_segmento, lote_numero)
values ('e8591500-0000-4000-8000-0000000008a1', 'e8591500-0000-4000-8000-000000000001',
  'e8591500-0000-4000-8000-000000000010', 'e8591500-0000-4000-8000-000000000030',
  'PR · Lambda · MEI · Lote 01', 'completed', 'whatsapp', 90, 'PR', 'Lambda', 'mei', 1);
set local session_replication_role = origin;
select private.eva_lote_series_ensure('e8591500-0000-4000-8000-000000000010', 'PR', 'Lambda', 'mei');
update public.blast_lote_series set status = 'running', updated_by = 'e8591500-0000-4000-8000-000000000003'
 where cidade = 'Lambda';
select private.eva_campanhas_lotes_advance();
select is((select status from public.blast_lote_series where cidade = 'Lambda'), 'paused',
  'quem deu o play deixou de ser dono C-Level: a série pausa');
select is((select last_block from public.blast_lote_series where cidade = 'Lambda'), 'dono_invalido',
  'o motivo da pausa é dono_invalido');
select is((select count(*)::integer from public.blast_campaigns where name like 'PR · Lambda · MEI · Lote%'), 1,
  'sem dono válido, nenhum lote novo é gerado');

-- Permissões: tela e play só para quem está logado; a sequência só para o serviço.
select ok(not has_function_privilege('anon', 'public.eva_campanhas_lotes_control(uuid,text,text,text,text)', 'EXECUTE'),
  'anon não controla lotes');
select ok(not has_function_privilege('authenticated', 'public.eva_campanhas_lotes_advance(integer)', 'EXECUTE'),
  'usuário não chama a sequência');
select ok(not has_function_privilege('anon', 'public.eva_campanhas_lotes_overview(uuid)', 'EXECUTE'),
  'anon não lê a tela dos lotes');
select ok(not has_function_privilege('anon', 'public.eva_campanhas_lotes_fill_done(uuid)', 'EXECUTE'),
  'anon não conclui busca de lote');
select ok(not has_function_privilege('anon', 'public.eva_campaign_offered_take(uuid,integer)', 'EXECUTE'),
  'anon não lê telefones do ofertado');
select ok(not has_function_privilege('anon', 'public.eva_campaign_offered_ack(uuid,text[])', 'EXECUTE'),
  'anon não confirma ofertado');
select ok(not has_function_privilege('anon', 'public.eva_campaign_offered_state(uuid)', 'EXECUTE'),
  'anon não lê o estado do ofertado');
select ok(has_function_privilege('authenticated', 'public.eva_campaign_offered_take(uuid,integer)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_campaign_offered_ack(uuid,text[])', 'EXECUTE'),
  'o dono chama o ofertado pela sessão (a função confere o dono)');
select ok(has_function_privilege('service_role', 'public.eva_campanhas_lotes_advance(integer)', 'EXECUTE'),
  'o planejador (service_role) chama a sequência');

select * from finish();
rollback;
