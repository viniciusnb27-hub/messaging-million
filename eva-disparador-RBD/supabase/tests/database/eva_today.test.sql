begin;
create extension if not exists pgtap with schema extensions;
select plan(7);

select has_function('public', 'eva_today', array['timestamp with time zone'], 'eva_today existe');
select is(public.eva_today('2026-10-22 02:59:59+00'::timestamptz), '2026-10-21'::date, '23h59 em Brasília ainda é o dia 21');
select is(public.eva_today('2026-10-22 03:00:00+00'::timestamptz), '2026-10-22'::date, 'meia-noite em Brasília vira o dia 22');
select is(public.eva_today(), (now() at time zone 'America/Sao_Paulo')::date, 'sem argumento usa agora em São Paulo');
set local timezone = 'Asia/Tokyo';
select is(public.eva_today('2026-10-22 02:00:00+00'::timestamptz), '2026-10-21'::date, 'não depende do fuso da sessão');
reset timezone;
select ok(not (select prosecdef from pg_proc where oid = 'public.eva_today(timestamptz)'::regprocedure), 'SECURITY INVOKER');
select ok(not has_function_privilege('anon', 'public.eva_today(timestamptz)', 'EXECUTE'), 'anon não executa');

select * from finish();
rollback;
