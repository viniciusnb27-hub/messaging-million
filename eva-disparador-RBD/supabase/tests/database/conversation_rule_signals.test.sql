begin;
create extension if not exists pgtap with schema extensions;
select plan(14);

select ok(to_regclass('public.conversation_rule_signals') is not null, 'a tabela de sinais existe');
select ok(
  (select relrowsecurity from pg_class where oid = 'public.conversation_rule_signals'::regclass)
  and (select relrowsecurity from pg_class where oid = 'public.conversation_rule_signal_scans'::regclass)
  and exists (select 1 from pg_policies where schemaname='public' and tablename='conversation_rule_signals'
    and policyname='conversation_rule_signals_member_select' and 'authenticated'=any(roles) and cmd='SELECT')
  and exists (select 1 from pg_policies where schemaname='public' and tablename='conversation_rule_signals'
    and policyname='eva_patient_auth_lock' and permissive='RESTRICTIVE' and 'authenticated'=any(roles))
  and exists (select 1 from pg_policies where schemaname='public' and tablename='conversation_rule_signal_scans'
    and policyname='eva_patient_auth_lock' and permissive='RESTRICTIVE' and 'authenticated'=any(roles))
  and exists (select 1 from pg_policies where schemaname='public' and tablename='conversation_rule_signal_scans'
    and policyname='conversation_rule_signal_scans_service_guard' and 'service_role'=any(roles) and cmd='ALL'),
  'RLS, isolamento por membro e bloqueio restritivo do contexto paciente estão ativos'
);
select ok(
  exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'conversation_rule_signal_scans'
      and policyname = 'conversation_rule_signal_scans_service_guard'
      and 'service_role' = any(roles)
      and cmd = 'ALL'
  ),
  'a policy do controle de lote restringe o contexto autorizado a service_role'
);
select ok(
  not has_table_privilege('anon', 'public.conversation_rule_signal_scans', 'SELECT')
  and not has_table_privilege('authenticated', 'public.conversation_rule_signal_scans', 'SELECT')
  and not has_table_privilege('service_role', 'public.conversation_rule_signal_scans', 'INSERT'),
  'o controle de lote não fica exposto por grants diretos'
);
select ok(
  not exists (
    select 1 from pg_attribute
    where attrelid = 'public.conversation_rule_signals'::regclass and attnum > 0 and not attisdropped
      and attname in ('content','raw_text','phone','email','payload')
  ),
  'a tabela guarda chaves e contagens, sem conteúdo ou identificadores pessoais'
);
select ok(
  has_table_privilege('authenticated', 'public.conversation_rule_signals', 'SELECT')
  and not has_table_privilege('anon', 'public.conversation_rule_signals', 'SELECT')
  and not has_table_privilege('authenticated', 'public.conversation_rule_signals', 'INSERT')
  and not has_table_privilege('service_role', 'public.conversation_rule_signals', 'INSERT'),
  'leitura autenticada limitada e nenhuma leitura anônima/escrita direta'
);
select ok(
  has_function_privilege('service_role', 'public.eva_conversation_rule_signals_enabled(uuid)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_conversation_rule_signals_candidates(uuid,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_conversation_rule_signals_record(uuid,uuid,uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_conversation_rule_signals_enabled(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_conversation_rule_signals_enabled(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_conversation_rule_signals_candidates(uuid,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_conversation_rule_signals_candidates(uuid,integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_conversation_rule_signals_record(uuid,uuid,uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_conversation_rule_signals_record(uuid,uuid,uuid,jsonb)', 'EXECUTE'),
  'as três RPCs ficam disponíveis somente para service_role'
);
select ok(
  (select p.proargnames[3] = 'p_outcome_id'
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.oid = 'public.eva_conversation_rule_signals_record(uuid,uuid,uuid,jsonb)'::regprocedure),
  'a RPC declara p_outcome_id na terceira posição da assinatura'
);
select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.aprendizado_conversas'),
  false,
  'aprendizado de conversas começa desligado'
);
set local role service_role;
select set_config('request.jwt.claim.role', 'service_role', true);
select is(public.eva_conversation_rule_signals_enabled('e12a0000-0000-4000-8000-000000000001'), false, 'flag ausente ou desligada é fail closed');
select is(
  (select count(*)::integer from public.eva_conversation_rule_signals_candidates('e12a0000-0000-4000-8000-000000000001', 20)),
  0,
  'flag desligada não seleciona conversas para varredura'
);
select is(
  public.eva_conversation_rule_signals_record(
    'e12a0000-0000-4000-8000-000000000001',
    'e12a0000-0000-4000-8000-000000000002',
    'e12a0000-0000-4000-8000-000000000003',
    '[{"signal_key":"reply_error","severity":"high","signal_count":1}]'::jsonb
  ),
  0,
  'flag desligada impede gravação mesmo com sinais válidos'
);
reset role;
select is((select count(*)::integer from public.conversation_rule_signals), 0, 'nenhum sinal é gravado enquanto a flag estiver desligada');
select is((select count(*)::integer from public.conversation_rule_signal_scans), 0, 'nenhum lote é marcado enquanto a flag estiver desligada');
select * from finish();
rollback;
