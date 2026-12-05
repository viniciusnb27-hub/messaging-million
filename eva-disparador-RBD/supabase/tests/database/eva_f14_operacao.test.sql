-- Synthetic database contract only: no patient, provider, or production data.
-- Trem 47 F14: alertas do C-level (34), limites de gasto (36), pausar Flows (37), robôs (38).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
  ('f1400000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'f14-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('f1400000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'f14-other@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('f1400000-0000-4000-8000-000000000001', 'F14 owner', 'f14-owner@example.test', true),
  ('f1400000-0000-4000-8000-000000000002', 'F14 other', 'f14-other@example.test', true)
on conflict (id) do update set active = true;
insert into public.user_roles (user_id, role) values
  ('f1400000-0000-4000-8000-000000000001', 'c_level'),
  ('f1400000-0000-4000-8000-000000000002', 'admin')
on conflict do nothing;
insert into private.eva_c_level_owner (singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f1400000-0000-4000-8000-000000000001', true, 'f1400000-0000-4000-8000-000000000001', 'pgTAP F14 fixture')
on conflict (singleton) do update
  set user_id = excluded.user_id, active = true, appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason;
insert into public.crm_empresas (id, name, slug, active) values
  ('f1500000-0000-4000-8000-000000000001', 'F14 sintética', 'f14-sintetica', true);
insert into public.crm_empresa_members (empresa_id, user_id, role, active) values
  ('f1500000-0000-4000-8000-000000000001', 'f1400000-0000-4000-8000-000000000001', 'c_level', true)
on conflict do nothing;

create function pg_temp.as_user(p_id text) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', p_id, true);
  perform set_config('request.jwt.claims', jsonb_build_object('role', 'authenticated', 'sub', p_id)::text, true);
end; $$;
create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);
end; $$;

-- ── Permissões ─────────────────────────────────────────────────────────────
select ok(not has_function_privilege('anon', 'public.eva_clevel_alert_config()', 'EXECUTE'), 'anon não lê a config de alertas');
select ok(not has_function_privilege('authenticated', 'public.eva_clevel_alert_cycle(timestamptz)', 'EXECUTE'), 'o ciclo de alertas é só do service_role');
select ok(not has_function_privilege('authenticated', 'public.eva_integration_spend_gate(uuid,text)', 'EXECUTE'), 'a consulta de pausa é só do service_role');
select ok(not has_function_privilege('authenticated', 'public.eva_sistema_alertas_whatsapp_pegar(integer)', 'EXECUTE'), 'a fila dos alertas é só do service_role');
select ok(has_function_privilege('service_role', 'public.eva_sistema_alertas_whatsapp_marcar(uuid,text,text)', 'EXECUTE'), 'o worker marca os alertas');
select ok(not has_function_privilege('authenticated', 'public.eva_scheduler_status_report(jsonb)', 'EXECUTE'), 'o relato do agendador é só do service_role');
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.alertas_clevel_whatsapp'), false, 'alertas nascem desligados');
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.limites_gasto_integracao'), false, 'limites nascem desligados');

-- ── 34. Números do C-level ─────────────────────────────────────────────────
select pg_temp.as_user('f1400000-0000-4000-8000-000000000002');
select throws_ok($$select public.eva_clevel_alert_config()$$, '42501', 'eva_f14_c_level_owner_required', 'quem não é o dono do C-level é recusado');
select pg_temp.as_user('f1400000-0000-4000-8000-000000000001');
select throws_ok($$select public.eva_clevel_alert_recipient_save(null, 'X', '123', true)$$, '22023', null, 'número inválido é recusado');
select lives_ok($$select public.eva_clevel_alert_recipient_save(null, 'Ederson', '+55 (41) 99999-8888', true)$$, 'o C-level cadastra um número');
select is(public.eva_clevel_alert_config() -> 'recipients' -> 0 ->> 'phone', '5541999998888', 'o número é guardado só com dígitos');
select is(public.eva_clevel_alert_config() ->> 'enabled', 'false', 'a config mostra a flag desligada');

-- Ciclo: sem chip escolhido e com a flag desligada nada sai, mas o estado é registrado.
select pg_temp.as_service();
select public.eva_clevel_alert_raise('billing:cobranca_travada', 'Cobrança travada há 2 dias');
select is((public.eva_clevel_alert_cycle('2026-10-31 15:00:00+00') ->> 'canSend'), 'false', 'flag desligada: não envia');
select is(jsonb_array_length(public.eva_clevel_alert_cycle('2026-10-31 15:00:00+00') -> 'notify'), 0, 'flag desligada: nada para avisar');
select is((select status from private.eva_clevel_alert_state where alert_key = 'billing:cobranca_travada'), 'critical', 'o item crítico fica registrado');

-- Liga só dentro da transação.
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.alertas_clevel_whatsapp';
insert into public.devices (id, user_id, name, instance_name, status) values ('f1600000-0000-4000-8000-000000000001', 'f1400000-0000-4000-8000-000000000001', 'Chip F14', 'f14-chip', 'connected')
on conflict (id) do nothing;
insert into public.device_empresa_assignments (device_id, empresa_id) values
  ('f1600000-0000-4000-8000-000000000001', 'f1500000-0000-4000-8000-000000000001');
select pg_temp.as_user('f1400000-0000-4000-8000-000000000001');
select lives_ok($$select public.eva_clevel_alert_settings_save('f1600000-0000-4000-8000-000000000001', 'f1500000-0000-4000-8000-000000000001', '07:00', '22:00', 60)$$, 'o C-level escolhe chip, horário e intervalo');
select throws_ok($$select public.eva_clevel_alert_settings_save(null, 'f1500000-0000-4000-8000-000000000001', '22:00', '07:00', 60)$$, '22023', null, 'horário invertido é recusado');
-- Trem 49: a versão antiga (sem empresa) continua existindo para a tela em cache e mantém a empresa atual.
select ok(has_function_privilege('authenticated', 'public.eva_clevel_alert_settings_save(uuid,time,time,integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_clevel_alert_settings_save(uuid,time,time,integer)', 'EXECUTE'),
  'a assinatura antiga segue só para authenticated');
select is(public.eva_clevel_alert_settings_save('f1600000-0000-4000-8000-000000000001', '07:00', '22:00', 60) ->> 'ok', 'true',
  'a tela antiga (sem empresa) ainda salva');
select is((select empresa_id from private.eva_clevel_alert_settings where singleton), 'f1500000-0000-4000-8000-000000000001'::uuid,
  'a assinatura antiga usa a empresa atual dos alertas');
select throws_ok($$select public.eva_clevel_alert_settings_save(null, '22:00', '07:00', 60)$$, '22023', null,
  'a assinatura antiga valida como a nova');
select pg_temp.as_service();
-- 03:00 em São Paulo (06:00 UTC): fora do horário, o item espera.
select is(jsonb_array_length(public.eva_clevel_alert_cycle('2026-11-01 06:00:00+00') -> 'notify'), 0, 'fora do horário não avisa');
-- 12:00 em São Paulo: avisa uma vez.
select is(jsonb_array_length(public.eva_clevel_alert_cycle('2026-11-01 15:00:00+00') -> 'notify'), 1, 'dentro do horário avisa o item pendente');
select is(jsonb_array_length(public.eva_clevel_alert_cycle('2026-11-01 15:10:00+00') -> 'notify'), 0, 'deduplica dentro do intervalo');
select is(jsonb_array_length(public.eva_clevel_alert_cycle('2026-11-01 16:10:00+00') -> 'notify'), 1, 'repete depois do intervalo');
select is((select count(*)::int from private.eva_sistema_alertas_whatsapp), 2, 'cada aviso entra na fila uma vez por número (2 avisos)');
select is((select count(*)::int from public.eva_sistema_alertas_whatsapp_pegar(1)), 1, 'o worker pega um item');
select is((select count(*)::int from public.eva_sistema_alertas_whatsapp_pegar(10)), 1, 'o item já reservado não volta');
select is((select destino from private.eva_sistema_alertas_whatsapp order by created_at limit 1), '5541999998888', 'a fila leva o número ativo');
select public.eva_sistema_alertas_whatsapp_marcar((select id from private.eva_sistema_alertas_whatsapp order by created_at limit 1), 'enviado', 'ok');
select is((select status from private.eva_sistema_alertas_whatsapp order by created_at limit 1), 'enviado', 'marcar fecha o item');
select throws_ok($$select public.eva_sistema_alertas_whatsapp_marcar(gen_random_uuid(), 'x', null)$$, '22023', null, 'status inválido é recusado');
select public.eva_clevel_alert_resolve('billing:cobranca_travada');
insert into public.eva_data_quality_issues (empresa_id, entity_type, entity_id, issue_code, severity, evidence)
values ('f1500000-0000-4000-8000-000000000001', 'finance.asaas_event_inbox', 'f1900000-0000-4000-8000-000000000001', 'cobranca_travada', 'ERROR', '{}'::jsonb);
select public.eva_clevel_alert_cycle('2026-11-01 17:00:00+00');
select is((select status from private.eva_clevel_alert_state where alert_key = 'billing:cobranca_travada'), 'critical', 'a issue cobranca_travada da F1 mantém o alerta crítico');
update public.eva_data_quality_issues set status = 'RESOLVED', resolved_at = now() where issue_code = 'cobranca_travada';
select is((public.eva_clevel_alert_cycle('2026-11-01 17:00:00+00') -> 'notify' -> 0 ->> 'status'), 'recovered', 'avisa quando normaliza');

-- ── 36. Limites de gasto ───────────────────────────────────────────────────
select pg_temp.as_user('f1400000-0000-4000-8000-000000000002');
select throws_ok($$select public.eva_integration_spend_status('f1500000-0000-4000-8000-000000000001', 'openai')$$, '42501', null, 'só a Diretoria vê os limites');
select throws_ok($$select public.eva_integration_spend_limit_save('f1500000-0000-4000-8000-000000000001', 'openai', 1000, 20000, true, null)$$, '42501', 'eva_f14_c_level_owner_required', 'só o C-level titular salva limite de gasto');
select throws_ok($$select public.eva_integration_spend_resume('f1500000-0000-4000-8000-000000000001', 'openai')$$, '42501', 'eva_f14_c_level_owner_required', 'só o C-level titular libera integração pausada');
select pg_temp.as_user('f1400000-0000-4000-8000-000000000001');
select throws_ok($$select public.eva_integration_spend_limit_save('f1500000-0000-4000-8000-000000000001', 'openai', 5000, 1000, true, null)$$, '22023', null, 'diário maior que o mensal é recusado');
select lives_ok($$select public.eva_integration_spend_limit_save('f1500000-0000-4000-8000-000000000001', 'openai', 1000, 20000, true, null)$$, 'a Diretoria grava os limites');
select pg_temp.as_service();
insert into public.ai_llm_usage (empresa_id, provider, model, estimated_cost_usd, idempotency_key, occurred_at) values
  ('f1500000-0000-4000-8000-000000000001', 'openai', 'gpt', 2.0, 'f14-a', now());
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.limites_gasto_integracao';
select is((public.eva_integration_spend_cycle() ->> 'paused')::int, 1, 'ao estourar o diário a integração é pausada');
select is(public.eva_integration_spend_gate('f1500000-0000-4000-8000-000000000001', 'openai'), false, 'a consulta de pausa devolve falso');
select is((public.eva_integration_spend_cycle() ->> 'raised')::int, 0, 'o aviso de 100% não se repete');
select ok(exists (select 1 from private.eva_clevel_alert_raised where alert_key like 'spend:%:openai:diario:100:%'), 'o estouro vira alerta do C-level');
select pg_temp.as_user('f1400000-0000-4000-8000-000000000001');
select lives_ok($$select public.eva_integration_spend_resume('f1500000-0000-4000-8000-000000000001', 'openai')$$, 'a Diretoria libera a integração');
select pg_temp.as_service();
select is(public.eva_integration_spend_gate('f1500000-0000-4000-8000-000000000001', 'openai'), true, 'liberada, a consulta devolve verdadeiro');

-- ── 37. Pausar Flows ───────────────────────────────────────────────────────
insert into public.eva_flows (id, empresa_id, name, kind) values
  ('f1700000-0000-4000-8000-000000000001', 'f1500000-0000-4000-8000-000000000001', 'Flow F14', 'CUSTOM');
insert into public.eva_flow_versions (id, flow_id, empresa_id, version, graph) values
  ('f1800000-0000-4000-8000-000000000001', 'f1700000-0000-4000-8000-000000000001', 'f1500000-0000-4000-8000-000000000001', 1, '{}'::jsonb);
update public.eva_flows set status = 'PUBLICADO', current_version_id = 'f1800000-0000-4000-8000-000000000001'
 where id = 'f1700000-0000-4000-8000-000000000001';
select pg_temp.as_user('f1400000-0000-4000-8000-000000000002');
select throws_ok($$select public.eva_flow_pause_all('f1500000-0000-4000-8000-000000000001', null)$$, '42501', null, 'só a Diretoria pausa os Flows');
select pg_temp.as_user('f1400000-0000-4000-8000-000000000001');
select is((public.eva_flow_pause_all('f1500000-0000-4000-8000-000000000001', 'teste') ->> 'pausedFlows')::int, 1, 'pausa os Flows publicados');
select is((select status from public.eva_flows where id = 'f1700000-0000-4000-8000-000000000001'), 'PAUSADO', 'o Flow fica pausado');
select is(public.eva_flow_pause_status('f1500000-0000-4000-8000-000000000001') ->> 'pausedBy', 'F14 owner', 'registra quem pausou');
select is((public.eva_flow_resume_all('f1500000-0000-4000-8000-000000000001') ->> 'resumedFlows')::int, 1, 'retoma só o que ele pausou');
select is((select status from public.eva_flows where id = 'f1700000-0000-4000-8000-000000000001'), 'PUBLICADO', 'o Flow volta a publicado');
select is((public.eva_flow_resume_all('f1500000-0000-4000-8000-000000000001') ->> 'replayed')::boolean, true, 'retomar de novo é inofensivo');
-- Dois Flows publicados; um deles é pausado de propósito por alguém depois da pausa geral.
select pg_temp.as_service();
insert into public.eva_flows (id, empresa_id, name, kind) values
  ('f1700000-0000-4000-8000-000000000002', 'f1500000-0000-4000-8000-000000000001', 'Flow F14 b', 'CUSTOM'),
  ('f1700000-0000-4000-8000-000000000003', 'f1500000-0000-4000-8000-000000000001', 'Flow F14 c', 'CUSTOM');
insert into public.eva_flow_versions (id, flow_id, empresa_id, version, graph) values
  ('f1800000-0000-4000-8000-000000000002', 'f1700000-0000-4000-8000-000000000002', 'f1500000-0000-4000-8000-000000000001', 1, '{}'::jsonb),
  ('f1800000-0000-4000-8000-000000000003', 'f1700000-0000-4000-8000-000000000003', 'f1500000-0000-4000-8000-000000000001', 1, '{}'::jsonb);
update public.eva_flows set status = 'PUBLICADO', current_version_id = 'f1800000-0000-4000-8000-000000000002' where id = 'f1700000-0000-4000-8000-000000000002';
update public.eva_flows set status = 'PUBLICADO', current_version_id = 'f1800000-0000-4000-8000-000000000003' where id = 'f1700000-0000-4000-8000-000000000003';
select pg_temp.as_user('f1400000-0000-4000-8000-000000000001');
select is((public.eva_flow_pause_all('f1500000-0000-4000-8000-000000000001', 'teste 2') ->> 'pausedFlows')::int, 3, 'pausa geral de 3 Flows publicados');
select pg_temp.as_service();
update public.eva_flows set updated_at = clock_timestamp() where id = 'f1700000-0000-4000-8000-000000000003';
select pg_temp.as_user('f1400000-0000-4000-8000-000000000001');
select is((public.eva_flow_resume_all('f1500000-0000-4000-8000-000000000001') ->> 'resumedFlows')::int, 2, 'retomar todos não republica o Flow mexido depois da pausa geral');
select is((select status from public.eva_flows where id = 'f1700000-0000-4000-8000-000000000003'), 'PAUSADO', 'o Flow mexido continua pausado');

-- ── 38. Robôs ──────────────────────────────────────────────────────────────
select pg_temp.as_service();
select is(public.eva_scheduler_status_report('[{"job":"eva-flow-engine","enabled":true,"intervalMs":60000,"lastRunAt":"2026-11-01T15:00:00Z","lastStatus":"failure","failureKind":"http_error","failureStatus":500,"consecutiveFailures":2},{"job":"BAD NAME","enabled":true}]'::jsonb), 1, 'grava o robô válido e ignora nome inválido');
select pg_temp.as_user('f1400000-0000-4000-8000-000000000002');
select throws_ok($$select public.eva_c_level_scheduler_robots()$$, '42501', 'eva_f14_c_level_owner_required', 'o painel dos robôs é do C-level');
select pg_temp.as_user('f1400000-0000-4000-8000-000000000001');
select is(public.eva_c_level_scheduler_robots() -> 'robots' -> 0 ->> 'lastStatus', 'failure', 'o painel mostra o erro do robô');

-- ── Fila de disparos ATIVA / PAUSADA ───────────────────────────────────────
select pg_temp.as_user('f1400000-0000-4000-8000-000000000002');
select throws_ok($$select public.eva_clevel_dispatch_queue_set(true, 'f1500000-0000-4000-8000-000000000001', 'x')$$, '42501', 'eva_f14_c_level_owner_required', 'só o C-level muda a fila de disparos');
select throws_ok($$select public.eva_clevel_dispatch_queue_status()$$, '42501', null, 'só o C-level lê o estado da fila');
select pg_temp.as_user('f1400000-0000-4000-8000-000000000001');
select is((public.eva_clevel_dispatch_queue_status() ->> 'active')::boolean, false, 'a fila nasce PAUSADA');
select pg_temp.as_service();
update private.eva_external_effect_controls set mode = 'enabled', global_allowed = true where effect = 'whatsapp';
select is(private.eva_whatsapp_global_dispatch_enabled('f1500000-0000-4000-8000-000000000001'), false, 'pausada: o disparo global (campanha/follow-up) fica bloqueado');
select is(public.eva_whatsapp_destination_allowed('f1500000-0000-4000-8000-000000000001', null, '5541988887777'), false, 'pausada: follow-up e primeiro contato do Flow (sem campanha) são recusados no guarda de destino');
select pg_temp.as_user('f1400000-0000-4000-8000-000000000001');
select is((public.eva_clevel_dispatch_queue_set(true, 'f1500000-0000-4000-8000-000000000001', 'liberar rampa') ->> 'changed')::boolean, true, 'o C-level ativa a fila');
select is((public.eva_clevel_dispatch_queue_status() ->> 'changedBy'), 'F14 owner', 'mostra quem mudou');
select is((public.eva_clevel_dispatch_queue_status() ->> 'effective')::boolean, true, 'ativa e com o efeito externo liberado: efetiva');
select is((select count(*)::int from public.eva_event_ledger where event_type = 'dispatch_queue.activated' and actor_user_id = 'f1400000-0000-4000-8000-000000000001'), 1, 'a mudança vai para o ledger');
select pg_temp.as_service();
select is(private.eva_whatsapp_global_dispatch_enabled('f1500000-0000-4000-8000-000000000001'), true, 'ativa: o disparo global passa a valer (respeitando o resto)');
select is(public.eva_whatsapp_destination_allowed('f1500000-0000-4000-8000-000000000001', null, '5541988887777'), true, 'ativa: o guarda de destino aceita o envio sem campanha');
select pg_temp.as_user('f1400000-0000-4000-8000-000000000001');
select is((public.eva_clevel_dispatch_queue_set(false, 'f1500000-0000-4000-8000-000000000001', null) ->> 'active')::boolean, false, 'o C-level pausa de novo');
select is((public.eva_clevel_dispatch_queue_set(false, 'f1500000-0000-4000-8000-000000000001', null) ->> 'changed')::boolean, false, 'pausar de novo não duplica o registro');
select is((select count(*)::int from private.eva_dispatch_queue_log), 2, 'o registro guarda cada mudança');
select pg_temp.as_service();
select is(private.eva_whatsapp_global_dispatch_enabled('f1500000-0000-4000-8000-000000000001'), false, 'pausada de novo: bloqueado');
select is((select mode from private.eva_external_effect_controls where effect = 'whatsapp'), 'enabled', 'o efeito externo whatsapp (transacional e receptivo) não é tocado pela fila');

select * from finish();
rollback;
