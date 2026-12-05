-- Pente fino (20261120100200): a recuperação de senha do paciente não devolve desafio travado.
begin;
create extension if not exists pgtap with schema extensions;
select plan(5);

select ok(strpos(pg_get_functiondef('public.eva_patient_password_recovery_start(text,text)'::regprocedure),
  'x.verification_attempts<5') > 0, 'só reaproveita desafio com tentativas sobrando');
select ok(strpos(pg_get_functiondef('public.eva_patient_password_recovery_start(text,text)'::regprocedure),
  'x.verification_attempts>=5') > 0, 'desafio ativo travado é revogado');
select ok(strpos(pg_get_functiondef('public.eva_patient_password_recovery_start(text,text)'::regprocedure),
  'x.created_at>now()-interval ''1 hour'')>=3') > 0, 'limite de 3 por telefone por hora continua');
select ok(not has_function_privilege('anon', 'public.eva_patient_password_recovery_start(text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_patient_password_recovery_start(text,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_patient_password_recovery_start(text,text)', 'EXECUTE'),
  'só a service role inicia a recuperação');

set local role authenticated;
select throws_ok($$select public.eva_patient_password_recovery_start('11999999999', repeat('a', 64))$$, '42501', null,
  'papel comum é recusado');
reset role;

select * from finish();
rollback;
