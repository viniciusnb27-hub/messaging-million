-- 20261031236500_eva_f11_clinica_whatsapp_portal: flags desligadas, isolamento do histórico
-- (só o próprio paciente e os dependentes ativos dele), acessos das RPCs novas e lembrete de retorno.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, mensagem ou cobrança real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- flags nascem desligadas
select extensions.is(
  (select count(*)::int from private.eva_feature_flag_defaults
    where flag_key in ('eva.whatsapp_dependente_chat', 'eva.portal_historico_consultas', 'eva.clinic_retorno_lembrete')
      and enabled is false),
  3, 'as três flags da F11 nascem desligadas');

-- acessos
select extensions.ok(has_function_privilege('authenticated', 'public.eva_patient_consultation_history(integer)', 'EXECUTE'),
  'paciente logado executa o histórico');
select extensions.ok(not has_function_privilege('anon', 'public.eva_patient_consultation_history(integer)', 'EXECUTE'),
  'anônimo não executa o histórico');
select extensions.ok(not has_function_privilege('authenticated', 'private.eva_patient_consultation_history_core(uuid,uuid,uuid,integer)', 'EXECUTE'),
  'o núcleo do histórico não é chamável pelo navegador');
select extensions.ok(not has_function_privilege('authenticated', 'public.eva_whatsapp_dependente_vagas(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_whatsapp_dependente_event(uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_whatsapp_retorno_info(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_clinic_return_reminder_register(uuid,uuid,text,timestamptz,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_clinic_return_reminder_claim_due(integer)', 'EXECUTE'),
  'RPCs do chat e do lembrete não são do navegador');
select extensions.ok(has_function_privilege('service_role', 'public.eva_whatsapp_dependente_vagas(uuid)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_clinic_return_reminder_register(uuid,uuid,text,timestamptz,text)', 'EXECUTE'),
  'service_role executa as RPCs do chat e do lembrete');
select extensions.ok((select relrowsecurity from pg_class where oid = 'private.eva_clinic_return_reminders'::regclass),
  'tabela de lembretes com RLS ligada');

-- sem sessão de portal, o histórico é recusado
select extensions.throws_ok($$select public.eva_patient_consultation_history()$$, '42501', null, 'sem sessão do portal não lê histórico');

-- fixtures: empresa, titular, dependente, pessoa de fora
insert into public.crm_empresas(id, name, slug, active) values
  ('f1100000-0000-4000-8000-000000000001', 'F11 fixture', 'f11-fixture', true);
insert into auth.users(id, email) values ('f1000000-0000-4000-8000-000000000001', 'f11@example.invalid');
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('f1900000-0000-4000-8000-000000000001', 'Funil', 'f1000000-0000-4000-8000-000000000001', 0, 'f1100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('f1910000-0000-4000-8000-000000000001', 'f1900000-0000-4000-8000-000000000001', 'Novo', 0, '#64748b', 'f1100000-0000-4000-8000-000000000001');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('f1600000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001', 'f1900000-0000-4000-8000-000000000001', 'f1910000-0000-4000-8000-000000000001', 'Titular Teste', '5541988887001'),
  ('f1600000-0000-4000-8000-000000000002', 'f1100000-0000-4000-8000-000000000001', 'f1900000-0000-4000-8000-000000000001', 'f1910000-0000-4000-8000-000000000001', 'Ana Dependente', '5541988887002'),
  ('f1600000-0000-4000-8000-000000000003', 'f1100000-0000-4000-8000-000000000001', 'f1900000-0000-4000-8000-000000000001', 'f1910000-0000-4000-8000-000000000001', 'Pessoa de Fora', '5541988887003');
insert into public.eva_client_relationships(empresa_id, product_id, responsible_client_id, beneficiary_client_id, relationship_type, status)
values ('f1100000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'),
        'f1600000-0000-4000-8000-000000000001', 'f1600000-0000-4000-8000-000000000002', 'DEPENDENT', 'ACTIVE');

insert into public.eva_clinic_appointment_requests(id, empresa_id, product_id, beneficiary_client_id,
  requested_specialty, requested_date, requested_time, logical_key, idempotency_key, status)
select ('f1300000-0000-4000-8000-00000000000' || n)::uuid, 'f1100000-0000-4000-8000-000000000001',
       (select id from public.eva_products where code = 'MOBIMEDICAL'),
       ('f1600000-0000-4000-8000-00000000000' || n)::uuid, '8',
       (now() at time zone 'America/Sao_Paulo')::date + 3, '10:00', 'f11-' || n, 'f11-' || n,
       case n when 1 then 'CONFIRMED' else 'AWAITING_PROVIDER_RECHECK' end
  from generate_series(1, 3) n;

-- titular vê a sua e a do dependente, nunca a de fora
select extensions.is(
  (select jsonb_array_length(private.eva_patient_consultation_history_core(
    'f1100000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'),
    'f1600000-0000-4000-8000-000000000001', 50))),
  2, 'titular vê as duas consultas (a dele e a do dependente)');
select extensions.is(
  (select string_agg(i->>'requestId', ',' order by i->>'requestId')
     from jsonb_array_elements(private.eva_patient_consultation_history_core(
    'f1100000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'),
    'f1600000-0000-4000-8000-000000000001', 50)) i),
  'f1300000-0000-4000-8000-000000000001,f1300000-0000-4000-8000-000000000002',
  'a consulta da pessoa de fora não aparece para o titular');
select extensions.is(
  (select i->>'firstName' from jsonb_array_elements(private.eva_patient_consultation_history_core(
    'f1100000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'),
    'f1600000-0000-4000-8000-000000000001', 50)) i where i->>'who' = 'dependent'),
  'Ana', 'dependente aparece só pelo primeiro nome');
-- o dependente não enxerga a consulta do titular; a pessoa de fora só a dela
select extensions.is(
  (select jsonb_array_length(private.eva_patient_consultation_history_core(
    'f1100000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'),
    'f1600000-0000-4000-8000-000000000002', 50))),
  1, 'dependente vê só a própria consulta');
select extensions.is(
  (select jsonb_array_length(private.eva_patient_consultation_history_core(
    'f1100000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'),
    'f1600000-0000-4000-8000-000000000003', 50))),
  1, 'pessoa de fora vê só a própria consulta');
-- relação encerrada tira o dependente do histórico do titular
update public.eva_client_relationships set status = 'ENDED' where beneficiary_client_id = 'f1600000-0000-4000-8000-000000000002';
select extensions.is(
  (select jsonb_array_length(private.eva_patient_consultation_history_core(
    'f1100000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'),
    'f1600000-0000-4000-8000-000000000001', 50))),
  1, 'dependente desligado do plano some do histórico do titular');
select extensions.is(
  (select i->>'status' from jsonb_array_elements(private.eva_patient_consultation_history_core(
    'f1100000-0000-4000-8000-000000000001', (select id from public.eva_products where code = 'MOBIMEDICAL'),
    'f1600000-0000-4000-8000-000000000001', 50)) i),
  'CONFIRMED', 'o andamento sai do pedido');

-- lembrete de retorno: flag desligada não registra; ligada registra uma vez e entrega uma vez
set local request.jwt.claims = '{"role":"service_role"}';
select extensions.is(
  public.eva_clinic_return_reminder_register('f1100000-0000-4000-8000-000000000001', 'f1600000-0000-4000-8000-000000000001',
    'lsx-ret-1', now() + interval '3 days', 'Dermatologia')->>'reason',
  'DESLIGADO', 'flag desligada não registra retorno');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f1100000-0000-4000-8000-000000000001', 'eva.clinic_retorno_lembrete', true);
select extensions.is(
  (public.eva_clinic_return_reminder_register('f1100000-0000-4000-8000-000000000001', 'f1600000-0000-4000-8000-000000000001',
    'lsx-ret-1', now() + interval '3 days', 'Dermatologia')->>'registered')::boolean,
  true, 'flag ligada registra o retorno agendado pela LSX');
select extensions.is(
  (select count(*)::int from private.eva_clinic_return_reminders where provider_reference = 'lsx-ret-1'),
  1, 'mesma referência da LSX não duplica');
select extensions.is(
  (select count(*)::int from public.eva_event_ledger where event_type = 'clinic.retorno.agendado'
    and payload->>'motivo' = 'lembrete_consulta' and (payload->>'patientMessage')::boolean is false),
  1, 'evento com motivo lembrete_consulta e sem envio');
select extensions.is(
  public.eva_clinic_return_reminder_register('f1100000-0000-4000-8000-000000000001', 'f1600000-0000-4000-8000-000000000001',
    'lsx-ret-passado', now() - interval '1 day')->>'reason',
  'PASSADO', 'retorno no passado não vira lembrete');
select extensions.throws_ok(
  $$select public.eva_clinic_return_reminder_register('f1100000-0000-4000-8000-000000000001', 'f1600000-0000-4000-8000-0000000000ff', 'lsx-x', now() + interval '2 days')$$,
  '22023', null, 'cliente de outra empresa ou inexistente é recusado');
-- o lembrete só vence perto do horário: 3 dias à frente, janela de 24h, ainda não é devido
select extensions.is(public.eva_clinic_return_reminder_claim_due(10), '[]'::jsonb, 'ainda não venceu');
update private.eva_clinic_return_reminders set remind_at = now() - interval '1 minute' where provider_reference = 'lsx-ret-1';
select extensions.is(jsonb_array_length(public.eva_clinic_return_reminder_claim_due(10)), 1, 'vencido é entregue à faixa transacional');
select extensions.is(public.eva_clinic_return_reminder_claim_due(10), '[]'::jsonb, 'e só uma vez');

-- devolver à fila: volta com nova tentativa futura e só sai de novo depois dela
select extensions.ok(has_function_privilege('service_role', 'public.eva_clinic_return_reminder_release(uuid,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_clinic_return_reminder_release(uuid,integer)', 'EXECUTE'),
  'release é só do service_role');
select extensions.is(
  public.eva_clinic_return_reminder_release((select id from private.eva_clinic_return_reminders where provider_reference = 'lsx-ret-1'), 30),
  true, 'lembrete recusado volta para a fila');
select extensions.is(public.eva_clinic_return_reminder_claim_due(10), '[]'::jsonb, 'não sai de novo antes da próxima tentativa');
select extensions.is(
  public.eva_clinic_return_reminder_release((select id from private.eva_clinic_return_reminders where provider_reference = 'lsx-ret-1'), 30),
  false, 'devolver o que não está pego não faz nada');
update private.eva_clinic_return_reminders set remind_at = now() - interval '1 minute' where provider_reference = 'lsx-ret-1';
select extensions.is(jsonb_array_length(public.eva_clinic_return_reminder_claim_due(10)), 1, 'depois da próxima tentativa sai de novo');

-- papel comum é recusado
set local request.jwt.claims = '{"role":"authenticated"}';
select extensions.throws_ok($$select public.eva_clinic_return_reminder_claim_due(1)$$, '42501', null, 'papel comum é recusado no lembrete');
select extensions.throws_ok($$select public.eva_clinic_return_reminder_release(gen_random_uuid(), 5)$$, '42501', null, 'papel comum é recusado no release');

select * from extensions.finish();
rollback;
