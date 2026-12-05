-- Synthetic database contract only: no patient, provider, or production data.
-- Flow: painel por passo (20261031250000). Leitura pura, SECURITY INVOKER, sob RLS da Diretoria.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Contrato de segurança ─────────────────────────────────────────────────────────────────
select ok((select not p.prosecdef from pg_proc p where p.oid = 'public.eva_flow_step_panel(uuid,integer)'::regprocedure),
  'a RPC do painel é SECURITY INVOKER');
select ok(has_function_privilege('authenticated', 'public.eva_flow_step_panel(uuid,integer)', 'execute')
  and not has_function_privilege('anon', 'public.eva_flow_step_panel(uuid,integer)', 'execute'),
  'só usuário logado executa; anon não');
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.flow_painel_passo'), false,
  'a flag eva.flow_painel_passo nasce desligada');

-- ── Fixture ───────────────────────────────────────────────────────────────────────────────
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
  ('f5100000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'painel-dir@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('f5100000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'painel-fora@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('f5100000-0000-4000-8000-000000000001', 'Painel Diretoria', 'painel-dir@example.test', true),
  ('f5100000-0000-4000-8000-000000000002', 'Painel Fora', 'painel-fora@example.test', true)
on conflict (id) do update set active = true;
insert into public.user_roles (user_id, role) values
  ('f5100000-0000-4000-8000-000000000001', 'c_level'),
  ('f5100000-0000-4000-8000-000000000002', 'admin')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f5100000-0000-4000-8000-000000000001', true, 'f5100000-0000-4000-8000-000000000001', 'pgTAP painel owner')
on conflict (singleton) do update
  set user_id = excluded.user_id, active = true, appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason;
insert into public.crm_empresas(id, name, slug, active) values
  ('f5200000-0000-4000-8000-000000000001', 'Painel sintético', 'painel-sintetico', true);
insert into public.crm_empresa_members (empresa_id, user_id, role, active) values
  ('f5200000-0000-4000-8000-000000000001', 'f5100000-0000-4000-8000-000000000001', 'c_level', true),
  ('f5200000-0000-4000-8000-000000000001', 'f5100000-0000-4000-8000-000000000002', 'admin', true)
on conflict do nothing;
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('f5300000-0000-4000-8000-000000000001', 'f5100000-0000-4000-8000-000000000001',
   'f5200000-0000-4000-8000-000000000001', 'Agente painel', 'receptive', 'active');
insert into public.conversations(id, agent_id, empresa_id, contact_number, status) values
  ('f5400000-0000-4000-8000-000000000001', 'f5300000-0000-4000-8000-000000000001', 'f5200000-0000-4000-8000-000000000001', 'synthetic:painel1', 'active'),
  ('f5400000-0000-4000-8000-000000000002', 'f5300000-0000-4000-8000-000000000001', 'f5200000-0000-4000-8000-000000000001', 'synthetic:painel2', 'active'),
  ('f5400000-0000-4000-8000-000000000003', 'f5300000-0000-4000-8000-000000000001', 'f5200000-0000-4000-8000-000000000001', 'synthetic:painel3', 'active');

insert into public.eva_flows (id, empresa_id, name, kind, status) values
  ('f5500000-0000-4000-8000-000000000001', 'f5200000-0000-4000-8000-000000000001', 'Painel teste', 'CUSTOM', 'RASCUNHO');
insert into public.eva_flow_versions (id, flow_id, empresa_id, version, graph) values
  ('f5600000-0000-4000-8000-000000000001', 'f5500000-0000-4000-8000-000000000001', 'f5200000-0000-4000-8000-000000000001', 1,
   '{"nodes":[{"id":"m1","type":"mensagem"},{"id":"w1","type":"espera"}],"edges":[]}'::jsonb);

-- r1 espera no w1 e respondeu; r2 comprou; r3 pediu SAIR; r4 está no m1 agora; r5 é antiga (fora da janela).
insert into public.eva_flow_runs (id, empresa_id, flow_id, version_id, lead_id, conversation_id, status, current_node_id,
  trigger_event, trigger_ref, resultado, context, started_at, finished_at) values
  ('f5700000-0000-4000-8000-000000000001', 'f5200000-0000-4000-8000-000000000001', 'f5500000-0000-4000-8000-000000000001', 'f5600000-0000-4000-8000-000000000001',
   'f5800000-0000-4000-8000-000000000001', 'f5400000-0000-4000-8000-000000000001', 'ESPERANDO', 'w1', 'teste', 'r1', null, '{}'::jsonb, now() - interval '2 days', null),
  ('f5700000-0000-4000-8000-000000000002', 'f5200000-0000-4000-8000-000000000001', 'f5500000-0000-4000-8000-000000000001', 'f5600000-0000-4000-8000-000000000001',
   'f5800000-0000-4000-8000-000000000002', 'f5400000-0000-4000-8000-000000000002', 'CONCLUIDO', 'f', 'teste', 'r2', 'ganho', '{"saida_automatica":"pagou"}'::jsonb, now() - interval '3 days', now() - interval '1 day'),
  ('f5700000-0000-4000-8000-000000000003', 'f5200000-0000-4000-8000-000000000001', 'f5500000-0000-4000-8000-000000000001', 'f5600000-0000-4000-8000-000000000001',
   'f5800000-0000-4000-8000-000000000003', 'f5400000-0000-4000-8000-000000000003', 'CONCLUIDO', 'f', 'teste', 'r3', 'perdido', '{"saida_automatica":"sair"}'::jsonb, now() - interval '1 day', now()),
  ('f5700000-0000-4000-8000-000000000004', 'f5200000-0000-4000-8000-000000000001', 'f5500000-0000-4000-8000-000000000001', 'f5600000-0000-4000-8000-000000000001',
   'f5800000-0000-4000-8000-000000000004', null, 'ATIVO', 'm1', 'teste', 'r4', null, '{}'::jsonb, now(), null),
  ('f5700000-0000-4000-8000-000000000005', 'f5200000-0000-4000-8000-000000000001', 'f5500000-0000-4000-8000-000000000001', 'f5600000-0000-4000-8000-000000000001',
   'f5800000-0000-4000-8000-000000000005', null, 'CONCLUIDO', 'f', 'teste', 'r5', 'ganho', '{"saida_automatica":"pagou"}'::jsonb, now() - interval '61 days', now() - interval '60 days');
insert into public.eva_flow_run_steps (run_id, empresa_id, flow_id, node_id, node_type, status, idempotency_key, sent, created_at) values
  ('f5700000-0000-4000-8000-000000000001', 'f5200000-0000-4000-8000-000000000001', 'f5500000-0000-4000-8000-000000000001', 'm1', 'mensagem', 'OK', 'painel-step-0001', true, now() - interval '2 days'),
  ('f5700000-0000-4000-8000-000000000002', 'f5200000-0000-4000-8000-000000000001', 'f5500000-0000-4000-8000-000000000001', 'm1', 'mensagem', 'OK', 'painel-step-0002', true, now() - interval '3 days'),
  ('f5700000-0000-4000-8000-000000000003', 'f5200000-0000-4000-8000-000000000001', 'f5500000-0000-4000-8000-000000000001', 'm1', 'mensagem', 'OK', 'painel-step-0003', true, now() - interval '1 day'),
  ('f5700000-0000-4000-8000-000000000005', 'f5200000-0000-4000-8000-000000000001', 'f5500000-0000-4000-8000-000000000001', 'm1', 'mensagem', 'OK', 'painel-step-0005', true, now() - interval '61 days');
-- Respostas do cliente depois do envio (r1 e r3).
insert into public.messages (conversation_id, role, content, created_at) values
  ('f5400000-0000-4000-8000-000000000001', 'user', 'oi tudo bem', now() - interval '1 day'),
  ('f5400000-0000-4000-8000-000000000003', 'user', 'oi tudo bem', now() - interval '12 hours');

create function pg_temp.as_user(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', jsonb_build_object('role', 'authenticated', 'sub', p_user)::text, true);
end; $$;
create function pg_temp.passo(doc jsonb, id text) returns jsonb language sql immutable as $$
  select p from jsonb_array_elements(doc->'passos') p where p->>'nodeId' = id $$;

-- ── Diretoria vê os números ───────────────────────────────────────────────────────────────
select pg_temp.as_user('f5100000-0000-4000-8000-000000000001');
set local role authenticated;
select set_config('t.painel', public.eva_flow_step_panel('f5500000-0000-4000-8000-000000000001', 30)::text, false);
select is(pg_temp.passo(current_setting('t.painel')::jsonb, 'm1')->>'agora', '1', 'm1: 1 lead no passo agora');
select is(pg_temp.passo(current_setting('t.painel')::jsonb, 'm1')->>'enviadas', '3', 'm1: 3 mensagens saíram em 30 dias (a de 61 dias fica fora)');
select is(pg_temp.passo(current_setting('t.painel')::jsonb, 'm1')->>'respondidas', '2', 'm1: 2 respondidas');
select is(pg_temp.passo(current_setting('t.painel')::jsonb, 'm1')->>'sair', '1', 'm1: 1 pediu SAIR');
select is(pg_temp.passo(current_setting('t.painel')::jsonb, 'm1')->>'compraram', '1', 'm1: 1 comprou (a venda antiga fica fora)');
select is(pg_temp.passo(current_setting('t.painel')::jsonb, 'w1')->>'agora', '1', 'w1: 1 lead esperando');
select is(current_setting('t.painel')::jsonb->>'externalEffects', 'false', 'a leitura não tem efeito externo');
select is((public.eva_flow_step_panel('f5500000-0000-4000-8000-000000000001', 9999))->>'janelaDias', '90', 'janela limitada a 90 dias');

-- ── Quem não é da Diretoria não enxerga o fluxo (RLS) ─────────────────────────────────────
reset role;
select pg_temp.as_user('f5100000-0000-4000-8000-000000000002');
set local role authenticated;
select throws_ok($$select public.eva_flow_step_panel('f5500000-0000-4000-8000-000000000001', 30)$$, 'P0002', 'flow_not_found',
  'fora da Diretoria: o fluxo não existe para a pessoa');
reset role;

select * from finish();
rollback;
