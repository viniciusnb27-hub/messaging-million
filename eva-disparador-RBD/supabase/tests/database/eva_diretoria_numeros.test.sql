-- Diretoria: números do Cockpit, da Saúde dos sistemas e das contagens de atenção (20261026730000).
-- Dados sintéticos; tudo volta no rollback.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Superfície ------------------------------------------------------------------------------
select ok(
  (select p.prosecdef and p.proconfig = array['search_path=""']
   from pg_proc p where p.oid = 'public.eva_diretoria_atencao(uuid)'::regprocedure),
  'eva_diretoria_atencao é DEFINER com search_path vazio'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_diretoria_atencao(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_diretoria_atencao(uuid)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.eva_diretoria_atencao(uuid)', 'EXECUTE'),
  'só quem está logado chama a contagem de atenção (a autorização é dentro)'
);
select is(
  (select prosecdef from pg_proc where oid = 'public.eva_cockpit_snapshot(uuid,date,date,uuid,text,text)'::regprocedure),
  false,
  'o Cockpit continua SECURITY INVOKER (RLS de quem chama)'
);
select is(
  (select array_agg(k order by k) from jsonb_object_keys(public.eva_cockpit_snapshot(gen_random_uuid()) -> 'chips') k),
  array['down', 'healthy', 'total'],
  'o Cockpit não inventa mais "aquecendo" a partir de chip_warmups'
);

-- Fixture ---------------------------------------------------------------------------------
insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('d7300000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'dir-owner@example.invalid', now(), now()),
  ('d7300000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'dir-outsider@example.invalid', now(), now());
insert into public.profiles(id, name, active) values
  ('d7300000-0000-4000-8000-000000000001', 'Dono sintético', true),
  ('d7300000-0000-4000-8000-000000000002', 'Fora sintético', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('d7300000-0000-4000-8000-000000000001', 'c_level'),
  ('d7300000-0000-4000-8000-000000000002', 'seller')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointed_by, appointment_reason)
values (true, 'd7300000-0000-4000-8000-000000000001', 'd7300000-0000-4000-8000-000000000001', 'Synthetic diretoria numbers; rollback')
on conflict (singleton) do update set user_id = excluded.user_id, appointed_by = excluded.appointed_by,
  appointment_reason = excluded.appointment_reason;
insert into public.crm_empresas(id, name, slug, active) values
  ('d7300000-0000-4000-8000-0000000000e1', 'Diretoria números', 'diretoria-numeros', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('d7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-000000000001', 'admin', true);

-- Dispositivos: 1 conectado, 1 desconectado, 1 conectado com circuito aberto (todos da empresa) e 1 sem empresa.
insert into public.devices(id, user_id, name, instance_name, status, provider, phone_number, circuit_open_until) values
  ('d7300000-0000-4000-8000-0000000000a1', 'd7300000-0000-4000-8000-000000000001', 'Chip ok', 'dir-ok', 'connected', 'uazapi', '5541999900001', null),
  ('d7300000-0000-4000-8000-0000000000a2', 'd7300000-0000-4000-8000-000000000001', 'Chip caído', 'dir-down', 'disconnected', 'uazapi', '5541999900002', null),
  ('d7300000-0000-4000-8000-0000000000a3', 'd7300000-0000-4000-8000-000000000001', 'Chip pausado', 'dir-circuit', 'connected', 'uazapi', '5541999900003', now() + interval '1 hour'),
  ('d7300000-0000-4000-8000-0000000000a4', 'd7300000-0000-4000-8000-000000000001', 'Chip solto', 'dir-free', 'disconnected', 'uazapi', '5541999900004', null);
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('d7300000-0000-4000-8000-0000000000a1', 'd7300000-0000-4000-8000-0000000000e1'),
  ('d7300000-0000-4000-8000-0000000000a2', 'd7300000-0000-4000-8000-0000000000e1'),
  ('d7300000-0000-4000-8000-0000000000a3', 'd7300000-0000-4000-8000-0000000000e1');

-- Financeiro: contrato ativo com uma parcela vencida há 3 dias (carência) e outra há 30 dias (suspenso),
-- mais uma parcela paga no mês e uma a vencer.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, legacy_source, legacy_id) values
  ('d7300000-0000-4000-8000-0000000000f1', 'd7300000-0000-4000-8000-0000000000e1', 'person', 'Cliente sintético 1', 'test', 'dir-c1'),
  ('d7300000-0000-4000-8000-0000000000f2', 'd7300000-0000-4000-8000-0000000000e1', 'person', 'Cliente sintético 2', 'test', 'dir-c2');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, activated_at, legacy_source, legacy_id) values
  ('d7300000-0000-4000-8000-0000000000c1', 'd7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-0000000000f1', 'DIR-1', 'active', 3990, now(), 'test', 'dir-k1'),
  ('d7300000-0000-4000-8000-0000000000c2', 'd7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-0000000000f2', 'DIR-2', 'active', 3990, now(), 'test', 'dir-k2');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('d7300000-0000-4000-8000-000000000101', 'd7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-0000000000c1', 1,
   (now() at time zone 'America/Sao_Paulo')::date - 3, 1000, 'overdue', 'test', 'dir-i1'),
  ('d7300000-0000-4000-8000-000000000102', 'd7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-0000000000c2', 1,
   (now() at time zone 'America/Sao_Paulo')::date - 30, 2000, 'pending', 'test', 'dir-i2'),
  ('d7300000-0000-4000-8000-000000000103', 'd7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-0000000000c2', 2,
   (now() at time zone 'America/Sao_Paulo')::date - 31 + 365, 4000, 'pending', 'test', 'dir-i3');

-- Grupo de chips: um em aquecimento e um ativo.
insert into private.eva_chip_pool_members(device_id, empresa_id, stage, reason, updated_by) values
  ('d7300000-0000-4000-8000-0000000000a1', 'd7300000-0000-4000-8000-0000000000e1', 'aquecimento', 'pgTAP', 'd7300000-0000-4000-8000-000000000001'),
  ('d7300000-0000-4000-8000-0000000000a2', 'd7300000-0000-4000-8000-0000000000e1', 'ativo', 'pgTAP', 'd7300000-0000-4000-8000-000000000001');

-- Cortesia, degustação, nota fiscal e pendências: linhas sintéticas (sem FK, só para contar).
set local session_replication_role = replica;
insert into private.eva_clinic_courtesies(empresa_id, product_id, client_id, status, starts_at, ends_at, reason,
  granted_via, grant_command_id, paid_externally_at, paid_externally_reason, closed_at, close_reason) values
  ('d7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-0000000000b1', 'd7300000-0000-4000-8000-0000000000d1',
   'ATIVA', now() - interval '27 days', now() + interval '3 days', 'pgTAP vencendo', 'CLEVEL', gen_random_uuid(), null, null, null, null),
  ('d7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-0000000000b1', 'd7300000-0000-4000-8000-0000000000d2',
   'ATIVA', now() - interval '10 days', now() + interval '20 days', 'pgTAP folgada', 'CLEVEL', gen_random_uuid(), null, null, null, null),
  ('d7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-0000000000b1', 'd7300000-0000-4000-8000-0000000000d3',
   'ATIVA', now() - interval '27 days', now() + interval '3 days', 'pgTAP paga por fora', 'CLEVEL', gen_random_uuid(),
   now(), 'paga por fora pela clínica', null, null),
  ('d7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-0000000000b1', 'd7300000-0000-4000-8000-0000000000d4',
   'ENCERRADA', now() - interval '40 days', now() - interval '10 days', 'pgTAP encerrada', 'CLEVEL', gen_random_uuid(),
   null, null, now() - interval '10 days', 'encerrada no prazo');
insert into private.eva_clinic_degustacoes(empresa_id, product_id, client_id, status, kind, consultations_granted, days_granted,
  phone_sha256, cpf_sha256, granted_via, granted_by_ref, reason, grant_command_id, portal_activated_at, ends_at) values
  ('d7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-0000000000b1', 'd7300000-0000-4000-8000-0000000000d5',
   'ATIVA', 'DIAS', 1, 7, repeat('a', 64), repeat('b', 64), 'DIRETORIA', 'pgTAP fixture', 'pgTAP ativa', gen_random_uuid(),
   now() - interval '1 day', now() + interval '6 days'),
  ('d7300000-0000-4000-8000-0000000000e1', 'd7300000-0000-4000-8000-0000000000b1', 'd7300000-0000-4000-8000-0000000000d6',
   'CONCEDIDA', 'CONSULTA', 1, 7, repeat('c', 64), null, 'DIRETORIA', 'pgTAP fixture', 'pgTAP aguardando', gen_random_uuid(),
   null, null);
insert into public.eva_nfse_invoices(empresa_id, payment_id, ambiente, status, amount_cents, competence_date) values
  ('d7300000-0000-4000-8000-0000000000e1', gen_random_uuid(), 'HOMOLOGACAO', 'ERRO', 3990, current_date),
  ('d7300000-0000-4000-8000-0000000000e1', gen_random_uuid(), 'HOMOLOGACAO', 'PENDENTE', 3990, current_date),
  ('d7300000-0000-4000-8000-0000000000e1', gen_random_uuid(), 'HOMOLOGACAO', 'PENDENTE', 3990, current_date);
insert into public.eva_data_quality_issues(empresa_id, entity_type, entity_id, issue_code, severity, status) values
  ('d7300000-0000-4000-8000-0000000000e1', 'clinic.courtesy', gen_random_uuid(), 'clinic_courtesy_ending_soon', 'WARNING', 'OPEN'),
  ('d7300000-0000-4000-8000-0000000000e1', 'clinic.courtesy', gen_random_uuid(), 'clinic_courtesy_ending_soon', 'WARNING', 'RESOLVED'),
  ('d7300000-0000-4000-8000-0000000000e1', 'clinic.degustacao', gen_random_uuid(), 'clinic_degustacao_identity_review', 'WARNING', 'OPEN');
set local session_replication_role = origin;

-- Cockpit: a base da taxa de inadimplência é o que já venceu até hoje (sem as parcelas futuras).
select is(
  (public.eva_cockpit_snapshot('d7300000-0000-4000-8000-0000000000e1') #>> '{delinquency,billed_to_date_cents}')::bigint,
  3000::bigint,
  'a base da inadimplência soma só o que já venceu (1000 + 2000), não a parcela futura'
);
select is(
  (public.eva_cockpit_snapshot('d7300000-0000-4000-8000-0000000000e1') #>> '{delinquency,overdue_cents}')::bigint,
  3000::bigint,
  'o atraso soma as duas parcelas vencidas'
);
select is(
  public.eva_cockpit_snapshot('d7300000-0000-4000-8000-0000000000e1') -> 'chips',
  jsonb_build_object('healthy', 1, 'down', 2, 'total', 3),
  'Cockpit: conectado com circuito aberto conta como caído; chip sem empresa fica de fora'
);

-- Contas independentes (como superusuário, sem RLS) para comparar com a Saúde depois.
select set_config('test.exp_connected', (select count(*)::text from public.devices d
  where d.status = 'connected' and not coalesce(d.circuit_open_until > now(), false)), true);
select set_config('test.exp_failing', (select count(*)::text from public.devices d
  where d.status <> 'connected' or coalesce(d.circuit_open_until > now(), false)), true);
select set_config('test.exp_unassigned', (select count(*)::text from public.devices d
  where not exists (select 1 from public.device_empresa_assignments a where a.device_id = d.id and a.released_at is null)), true);

-- Atenção: quem não é da empresa não vê.
select set_config('request.jwt.claims', '{"sub":"d7300000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1')$$,
  '42501',
  'eva_diretoria_atencao_forbidden',
  'quem não é da empresa não lê as contagens da Diretoria'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"d7300000-0000-4000-8000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1')$$,
  'o dono lê as contagens da própria empresa'
);
select is(
  public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1') #>> '{overdue,in_grace}',
  '1',
  'carência: contrato vencido há 3 dias ainda está na carência de 10 dias'
);
select is(
  public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1') #>> '{overdue,suspended}',
  '1',
  'carência: contrato vencido há 30 dias passou da carência e está suspenso'
);
select is(
  public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1') -> 'courtesy',
  jsonb_build_object('active', 3, 'ending_7d', 1, 'paid_externally', 1, 'alerts_open', 1),
  'cortesia: 3 ativas, 1 vence em 7 dias (a paga por fora e a encerrada não contam), 1 alerta aberto'
);
select is(
  public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1') -> 'trial',
  jsonb_build_object('active', 1, 'waiting_portal', 1, 'identity_review', 1),
  'degustação: 1 ativa, 1 esperando o portal, 1 revisão de identidade'
);
select is(
  public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1') #>> '{nfse,error}',
  '1',
  'nota fiscal: uma com erro'
);
select is(
  public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1') #>> '{nfse,pending}',
  '2',
  'nota fiscal: duas na fila'
);
select is(
  public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1') #>> '{data_quality_open}',
  '2',
  'pendências de dados abertas (a resolvida não conta)'
);
select is(
  public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1') #>> '{chips,warming}',
  '1',
  'chips aquecendo vêm da etapa do grupo de chips'
);
select is(
  (select array_agg(k order by k) from jsonb_object_keys(public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1')) k),
  array['chips', 'courtesy', 'data_quality_open', 'finance_reconciliation', 'generated_at', 'nfse', 'overdue', 'trial'],
  'a contagem traz cortesia, degustação, carência, nota fiscal, chips e pendências'
);
select ok(
  position('phone' in public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1')::text) = 0
  and position('cpf' in public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1')::text) = 0
  and position('email' in public.eva_diretoria_atencao('d7300000-0000-4000-8000-0000000000e1')::text) = 0,
  'nenhum dado pessoal sai nas contagens'
);

-- Saúde dos sistemas: mesma conta de chip da Visão geral e do Cockpit (confere contra uma conta
-- independente sobre a própria tabela, sem depender de dispositivos que outros testes deixem).
select is(
  (public.eva_c_level_system_health() #>> '{chips,connected}')::integer,
  current_setting('test.exp_connected')::integer,
  'Saúde: conectado exclui o circuito aberto'
);
select is(
  (public.eva_c_level_system_health() #>> '{chips,failing}')::integer,
  current_setting('test.exp_failing')::integer,
  'Saúde: fora do ar = não conectado ou circuito aberto'
);
select is(
  (public.eva_c_level_system_health() #>> '{chips,unassigned}')::integer,
  current_setting('test.exp_unassigned')::integer,
  'Saúde: diz quantos chips não estão em nenhuma empresa'
);
select ok(
  (public.eva_c_level_system_health() #>> '{chips,unassigned}')::integer >= 1,
  'Saúde: o chip solto do teste aparece como sem empresa'
);
reset role;

select * from finish();
rollback;
