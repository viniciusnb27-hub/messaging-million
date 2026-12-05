-- 20261026480200_eva_seg_recuperacao_senha_paciente (revisão de segurança 25/10, item 20).
-- Sintético, tudo volta no rollback; nenhum provedor nem Edge Function é chamado. Os
-- telefones e CPFs são valores de teste.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.ok(
  has_function_privilege('service_role', 'public.eva_patient_password_recovery_aliases(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_patient_password_recovery_aliases(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_patient_password_recovery_aliases(uuid)', 'EXECUTE'),
  'só a service role lê os apelidos da recuperação'
);

insert into auth.users(id, email, phone, phone_confirmed_at) values
  ('fa420000-0000-4000-8000-000000000001', 'seg-recovery@example.invalid', '5511999942001', now()),
  ('fa420000-0000-4000-8000-000000000002', 'seg-recovery-owner@example.invalid', '5511999942099', now())
on conflict (id) do nothing;
insert into public.crm_empresas(id, name, slug) values
  ('fb420000-0000-4000-8000-000000000001', 'Seg Recovery', 'seg-recovery')
on conflict (id) do nothing;
insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('fc420000-0000-4000-8000-000000000001', 'Seg Recovery', 'fa420000-0000-4000-8000-000000000002', 'fb420000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('fd420000-0000-4000-8000-000000000001', 'fc420000-0000-4000-8000-000000000001', 'Seg Recovery', 'fb420000-0000-4000-8000-000000000001');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('fe420000-0000-4000-8000-000000000001', 'fa420000-0000-4000-8000-000000000002', 'Seg Recovery', 'seg-recovery', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('fe420000-0000-4000-8000-000000000001', 'fb420000-0000-4000-8000-000000000001');
-- Dono de agente: perfil ativo e vínculo ativo na empresa (exigência de produção).
insert into public.profiles(id, name, active) values
  ('fa420000-0000-4000-8000-000000000002', 'Seg Recovery owner', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members(empresa_id, user_id, role) values
  ('fb420000-0000-4000-8000-000000000001', 'fa420000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id, user_id, name, type, status, empresa_id) values
  ('fe520000-0000-4000-8000-000000000001', 'fa420000-0000-4000-8000-000000000002', 'Seg Recovery receptive', 'receptive', 'active', 'fb420000-0000-4000-8000-000000000001');
insert into public.agent_devices(agent_id, device_id, lifecycle) values
  ('fe520000-0000-4000-8000-000000000001', 'fe420000-0000-4000-8000-000000000001', 'active');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('ff420000-0000-4000-8000-000000000001', 'fb420000-0000-4000-8000-000000000001', 'fc420000-0000-4000-8000-000000000001', 'fd420000-0000-4000-8000-000000000001', 'Seg Recovery', '5511999942001');
insert into public.eva_identity_profiles(user_id, email, phone, cpf_digits, status) values
  ('fa420000-0000-4000-8000-000000000001', 'seg-recovery@example.invalid', '5511999942001', '52998224725', 'active')
on conflict (user_id) do nothing;

select set_config('request.jwt.claims', '{"role":"service_role"}', true);

create temp table seg_first as
select public.eva_patient_password_recovery_start('seg-recovery@example.invalid', repeat('a', 64)) result;
create temp table seg_second as
select public.eva_patient_password_recovery_start('5511999942001', repeat('b', 64)) result;
select extensions.ok((select result ? 'challengeId' from seg_first), 'o primeiro pedido cria o desafio');
select extensions.is(
  (select result->>'challengeId' from seg_second),
  (select result->>'challengeId' from seg_first),
  'item 20: um segundo pedido (de outro endereço) recebe o mesmo desafio ativo, não um id falso'
);
select extensions.is(
  (select count(*)::integer from private.eva_patient_password_recovery_challenges
    where user_id = 'fa420000-0000-4000-8000-000000000001'),
  1, 'e não cria outro desafio'
);

select extensions.is(
  public.eva_patient_password_recovery_aliases((select (result->>'challengeId')::uuid from seg_first))->>'outcome',
  'UNAVAILABLE', 'sem código emitido não há apelidos'
);
select extensions.is(
  public.eva_patient_password_recovery_issue((select (result->>'challengeId')::uuid from seg_first), repeat('c', 64))->>'outcome',
  'PENDING_DELIVERY', 'o código é emitido'
);
create temp table seg_aliases as
select public.eva_patient_password_recovery_aliases((select (result->>'challengeId')::uuid from seg_first)) result;
select extensions.is((select result->>'outcome' from seg_aliases), 'AVAILABLE', 'item 20: os apelidos saem antes do verify');
select extensions.ok(
  (select result->'aliases' ? '52998224725' and result->'aliases' ? '5511999942001'
     and result->'aliases' ? 'seg-recovery@example.invalid' from seg_aliases),
  'os apelidos são CPF, telefone e e-mail'
);
select extensions.ok(
  (select status = 'ISSUED' and verification_attempts = 0 and verified_at is null
     from private.eva_patient_password_recovery_challenges
    where id = (select (result->>'challengeId')::uuid from seg_first)),
  'item 20: ler os apelidos não gasta o código nem conta tentativa'
);

select extensions.is(
  public.eva_patient_password_recovery_verify((select (result->>'challengeId')::uuid from seg_first), repeat('c', 64))->>'outcome',
  'PASSWORD_UPDATE_CLAIMED', 'o código certo ainda funciona depois dos apelidos'
);
select extensions.is(
  public.eva_patient_password_recovery_aliases((select (result->>'challengeId')::uuid from seg_first))->>'outcome',
  'UNAVAILABLE', 'desafio já usado não devolve apelidos'
);
select extensions.ok(
  not (public.eva_patient_password_recovery_start('seg-recovery@example.invalid', repeat('d', 64)) ? 'challengeId'),
  'com a troca de senha em andamento, um novo pedido não recebe desafio'
);

select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
select extensions.throws_ok(
  $$ select public.eva_patient_password_recovery_aliases(gen_random_uuid()) $$,
  '42501', null, 'fora da service role a função recusa'
);

select * from extensions.finish();
rollback;
