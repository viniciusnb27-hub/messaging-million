-- 20261120700000_eva_lsx_sync_retentativa: pagamento sem liberação na LSX vira pendência idempotente
-- e aviso único à Diretoria. Fixtures sintéticas, desfeitas no rollback; nenhum provedor nem fila real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('d7000000-0000-4000-8000-0000000000c1', 'lsx-retentativa-dono@example.invalid');
insert into public.crm_empresas(id, name, slug, active) values
  ('d7100000-0000-4000-8000-00000000000a', 'LSX retentativa A', 'lsx-retentativa-a', true),
  ('d7100000-0000-4000-8000-00000000000b', 'LSX retentativa B', 'lsx-retentativa-b', true);
insert into public.eva_products(id, code, name, status)
values ('d7200000-0000-4000-8000-000000000001', 'MOBIMEDICAL', 'MobiMedical', 'active')
on conflict (code) do update set status = 'active';
select set_config('test.produto', (select id::text from public.eva_products where code = 'MOBIMEDICAL'), true);
insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('d7300000-0000-4000-8000-00000000000a', 'LSX A', 'd7000000-0000-4000-8000-0000000000c1', 'd7100000-0000-4000-8000-00000000000a'),
  ('d7300000-0000-4000-8000-00000000000b', 'LSX B', 'd7000000-0000-4000-8000-0000000000c1', 'd7100000-0000-4000-8000-00000000000b');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('d7310000-0000-4000-8000-00000000000a', 'd7300000-0000-4000-8000-00000000000a', 'Pacientes', 'd7100000-0000-4000-8000-00000000000a'),
  ('d7310000-0000-4000-8000-00000000000b', 'd7300000-0000-4000-8000-00000000000b', 'Pacientes', 'd7100000-0000-4000-8000-00000000000b');
-- 1: falhou 2x na LSX; 2: nunca processado há 1 h (env ausente); 3: recém-criado (carência);
-- 4: falhou 6x; 9: empresa B (outro escopo)
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name) values
  ('d7400000-0000-4000-8000-000000000001', 'd7100000-0000-4000-8000-00000000000a', 'd7300000-0000-4000-8000-00000000000a', 'd7310000-0000-4000-8000-00000000000a', 'Paciente 1'),
  ('d7400000-0000-4000-8000-000000000002', 'd7100000-0000-4000-8000-00000000000a', 'd7300000-0000-4000-8000-00000000000a', 'd7310000-0000-4000-8000-00000000000a', 'Paciente 2'),
  ('d7400000-0000-4000-8000-000000000003', 'd7100000-0000-4000-8000-00000000000a', 'd7300000-0000-4000-8000-00000000000a', 'd7310000-0000-4000-8000-00000000000a', 'Paciente 3'),
  ('d7400000-0000-4000-8000-000000000004', 'd7100000-0000-4000-8000-00000000000a', 'd7300000-0000-4000-8000-00000000000a', 'd7310000-0000-4000-8000-00000000000a', 'Paciente 4'),
  ('d7400000-0000-4000-8000-000000000009', 'd7100000-0000-4000-8000-00000000000b', 'd7300000-0000-4000-8000-00000000000b', 'd7310000-0000-4000-8000-00000000000b', 'Paciente 9');
insert into public.eva_clinic_provider_bindings(id, empresa_id, product_id, client_id, provider_key, provider_client_ref_hash, status)
select ('d7500000-0000-4000-8000-00000000000' || n)::uuid, l.empresa_id, current_setting('test.produto')::uuid, l.id,
       'MOBIMEDICAL', repeat(n::text, 64), 'ACTIVE'
  from (values (1), (2), (3), (4), (9)) v(n)
  join public.crm_leads l on l.id = ('d7400000-0000-4000-8000-00000000000' || n)::uuid;
-- Algum gatilho pode ter enfileirado sincronia para os vínculos; a prova usa só as linhas abaixo.
delete from private.eva_clinic_financial_reconciliations
 where binding_id::text like 'd7500000-%';
insert into private.eva_clinic_financial_reconciliations
  (id, binding_id, empresa_id, product_id, client_id, actor_user_id, provider_patient_id, cpf_sha256,
   config_sha256, financial_version, financial_state, status, attempts, created_at)
select ('d7600000-0000-4000-8000-00000000000' || v.n)::uuid, ('d7500000-0000-4000-8000-00000000000' || v.n)::uuid,
       l.empresa_id, current_setting('test.produto')::uuid, l.id, 'd7000000-0000-4000-8000-0000000000c1',
       (100 + v.n)::text, repeat('a', 64), repeat('b', 64), repeat(v.n::text, 64),
       '{"financialStatus":"PAGANTE"}'::jsonb, 'READY', v.attempts, now() - v.idade
  from (values (1, 2, interval '10 minutes'), (2, 0, interval '1 hour'), (3, 0, interval '1 minute'),
               (4, 6, interval '10 minutes'), (9, 0, interval '2 hours')) v(n, attempts, idade)
  join public.crm_leads l on l.id = ('d7400000-0000-4000-8000-00000000000' || v.n)::uuid;
insert into private.eva_clevel_alert_recipients(label, phone, active, empresa_id) values
  ('Dono A', '5541900000701', true, 'd7100000-0000-4000-8000-00000000000a');

create function pg_temp.svc() returns text language sql as $$
  select set_config('request.jwt.claims', '{"role":"service_role"}', true) $$;
create function pg_temp.fila() returns integer language sql as $$
  select count(*)::int from private.eva_sistema_alertas_whatsapp
   where empresa_id = 'd7100000-0000-4000-8000-00000000000a' $$;
create function pg_temp.pendencias(p_status text) returns integer language sql as $$
  select count(*)::int from public.eva_data_quality_issues
   where issue_code = 'lsx_sync_pendente' and status = p_status and entity_id::text like 'd7600000-%' $$;
create function pg_temp.tick() returns jsonb language sql as $$
  select public.eva_clinic_lsx_sync_pendencias_tick('d7100000-0000-4000-8000-00000000000a',
    current_setting('test.produto')::uuid, 'lsx_sync_failed') $$;

-- ── Grants e flag ───────────────────────────────────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('anon', 'public.eva_clinic_lsx_sync_pendencias_tick(uuid,uuid,text,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_clinic_lsx_sync_pendencias_tick(uuid,uuid,text,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_clinic_lsx_sync_pendencias_tick(uuid,uuid,text,integer)', 'EXECUTE'),
  'só service_role executa o tick');
select extensions.ok(
  (select prosecdef and proconfig @> array['search_path=""'] from pg_proc
    where oid = 'public.eva_clinic_lsx_sync_pendencias_tick(uuid,uuid,text,integer)'::regprocedure),
  'tick DEFINER com search_path vazio');
select extensions.ok(
  not has_function_privilege('service_role', 'private.eva_clinic_lsx_sync_pendencia_resolve()', 'EXECUTE'),
  'gatilho de fechamento sem EXECUTE para a API');
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.lsx_sync_retentativa'),
  false, 'eva.lsx_sync_retentativa nasce desligada');

-- ── Sem service_role: recusa ────────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
select extensions.throws_ok($$ select pg_temp.tick() $$, '42501', null, 'recusa quem não é service_role');

-- ── Flag desligada: não muda nada ───────────────────────────────────────────────────────────
select pg_temp.svc();
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.alertas_clevel_whatsapp';
select extensions.is(pg_temp.tick() ->> 'reason', 'flag_off', 'flag desligada: o tick não roda');
select extensions.is(pg_temp.pendencias('OPEN'), 0, 'flag desligada: nenhuma pendência');
select extensions.is(pg_temp.fila(), 0, 'flag desligada: nenhum aviso');

-- ── Flag ligada: pendência idempotente por linha de sincronia ───────────────────────────────
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.lsx_sync_retentativa';
create temp table r1 as select pg_temp.tick() as r;
select extensions.is((select (r ->> 'opened')::int from r1), 3,
  'abre pendência para LSX que falhou, para o não processado há 1 h e para o de 6 tentativas');
select extensions.is(
  (select count(*)::int from public.eva_data_quality_issues
    where issue_code = 'lsx_sync_pendente' and entity_id = 'd7600000-0000-4000-8000-000000000003'),
  0, 'linha ainda na carência não vira pendência');
select extensions.is(
  (select count(*)::int from public.eva_data_quality_issues
    where issue_code = 'lsx_sync_pendente' and entity_id = 'd7600000-0000-4000-8000-000000000009'),
  0, 'outra empresa não é tocada');
select extensions.is((select (r ->> 'alertDue')::int from r1), 2,
  'passaram do limite: 6 tentativas (4) e mais de 30 min (2)');
select extensions.is(pg_temp.fila(), 1, 'um aviso só, para o destinatário da empresa');
select extensions.ok(
  (select texto not like '%Paciente%' and texto like '%2 pagamento(s)%'
     from private.eva_sistema_alertas_whatsapp where empresa_id = 'd7100000-0000-4000-8000-00000000000a'),
  'aviso com a contagem e sem dado do cliente');
select extensions.is(
  (select evidence ->> 'reason' from public.eva_data_quality_issues
    where issue_code = 'lsx_sync_pendente' and entity_id = 'd7600000-0000-4000-8000-000000000001'),
  'lsx_sync_failed', 'pendência guarda o motivo');

create temp table r2 as select pg_temp.tick() as r;
select extensions.is((select (r ->> 'opened')::int from r2), 0, 'segunda rodada não duplica pendência');
select extensions.is(pg_temp.pendencias('OPEN'), 3, 'continuam 3 pendências abertas');
select extensions.is(pg_temp.fila(), 1, 'o aviso não se repete');

-- A linha 1 passa de 30 min: entra num aviso novo, só ela.
update private.eva_clinic_financial_reconciliations set created_at = now() - interval '2 hours'
 where id = 'd7600000-0000-4000-8000-000000000001';
select extensions.is((pg_temp.tick() ->> 'alertDue')::int, 1, 'só a pendência ainda não avisada entra');
select extensions.is(pg_temp.fila(), 2, 'um aviso por pendência, nunca repetido');

-- ── Sucesso fecha a pendência (gatilho) ─────────────────────────────────────────────────────
-- Comando sintético para as FKs do recibo (mesmo molde de eva_clinic_lsx_cadastro_pos_consulta).
set local session_replication_role = replica;
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code)
values ('d7700000-0000-4000-8000-000000000001','d7100000-0000-4000-8000-00000000000a',current_setting('test.produto')::uuid,
  'patient.clinic.financial.reconcile','patient.clinic.financial','d7600000-0000-4000-8000-000000000004',
  'g1-lsx-retentativa-4','{}','EXECUTED','patient.plan.self','HIGH',false,'CLINIC_LSX_SYNC');
set local session_replication_role = origin;
select set_config('test.cmd', 'd7700000-0000-4000-8000-000000000001', true);
update private.eva_clinic_financial_reconciliations
   set status = 'VERIFIED', tag_id = '1', receipt_hash = repeat('c', 64),
       dispatch_command_id = current_setting('test.cmd')::uuid, receipt_command_id = current_setting('test.cmd')::uuid
 where id = 'd7600000-0000-4000-8000-000000000004';
select extensions.is(
  (select status from public.eva_data_quality_issues
    where issue_code = 'lsx_sync_pendente' and entity_id = 'd7600000-0000-4000-8000-000000000004'),
  'RESOLVED', 'linha verificada fecha a pendência');
select extensions.is(pg_temp.pendencias('OPEN'), 2, 'as outras continuam abertas');
select extensions.is((pg_temp.tick() ->> 'opened')::int, 0, 'linha verificada não reabre pendência');

-- ── Fila de avisos desligada: nada é marcado, a próxima rodada tenta de novo ────────────────
update private.eva_feature_flag_defaults set enabled = false where flag_key = 'eva.alertas_clevel_whatsapp';
update private.eva_clinic_financial_reconciliations set created_at = now() - interval '2 hours'
 where id = 'd7600000-0000-4000-8000-000000000003';
create temp table r3 as select pg_temp.tick() as r;
select extensions.is((select (r ->> 'alertsQueued')::int from r3), 0, 'fila recusada: nada enfileirado');
select extensions.ok(
  (select evidence ->> 'alertedAt' is null from public.eva_data_quality_issues
    where issue_code = 'lsx_sync_pendente' and entity_id = 'd7600000-0000-4000-8000-000000000003'),
  'fila recusada: a pendência continua sem aviso');

-- ── RESOLVED gêmea: fechar a pendência não estoura o unique ─────────────────────────────────
insert into public.eva_data_quality_issues (empresa_id, product_id, entity_type, entity_id, issue_code, severity, status, resolved_at)
select i.empresa_id, i.product_id, i.entity_type, i.entity_id, i.issue_code, 'WARNING', 'RESOLVED', now()
  from public.eva_data_quality_issues i
 where i.issue_code = 'lsx_sync_pendente' and i.entity_id = 'd7600000-0000-4000-8000-000000000001' and i.status = 'OPEN';
select extensions.is(
  private.eva_lsx_sync_pendencia_close((select array_agg(id) from public.eva_data_quality_issues
    where issue_code = 'lsx_sync_pendente' and entity_id = 'd7600000-0000-4000-8000-000000000001' and status = 'OPEN')),
  1, 'com RESOLVED gêmea a pendência aberta é apagada e conta como fechada (sem unique_violation)');
select extensions.is(
  (select count(*)::int from public.eva_data_quality_issues
    where issue_code = 'lsx_sync_pendente' and entity_id = 'd7600000-0000-4000-8000-000000000001' and status = 'OPEN'),
  0, 'nenhuma aberta sobra');
select extensions.is(
  (select count(*)::int from public.eva_data_quality_issues
    where issue_code = 'lsx_sync_pendente' and entity_id = 'd7600000-0000-4000-8000-000000000001' and status = 'RESOLVED'),
  1, 'a RESOLVED gêmea continua única');

select * from extensions.finish();
rollback;
