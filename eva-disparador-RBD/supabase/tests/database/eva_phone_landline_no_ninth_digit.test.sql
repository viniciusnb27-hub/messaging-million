-- 20261024260300_eva_phone_landline_no_ninth_digit: fixo não vira celular de terceiro.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Helper
select extensions.is(private.eva_br_mobile_ninth_digit('551133334444'), '551133334444',
  'fixo (3) mantém 12 dígitos');
select extensions.is(private.eva_br_mobile_ninth_digit('554132105555'), '554132105555',
  'fixo (2) mantém 12 dígitos');
select extensions.is(private.eva_br_mobile_ninth_digit('554788887777'), '5547988887777',
  'celular antigo (8) ganha o 9');
select extensions.is(private.eva_br_mobile_ninth_digit('551166665555'), '5511966665555',
  'celular antigo (6) ganha o 9');
select extensions.is(private.eva_br_mobile_ninth_digit('5547988887777'), '5547988887777',
  'celular de 13 dígitos não muda');
select extensions.ok(
  not has_function_privilege('anon', 'private.eva_br_mobile_ninth_digit(text)', 'execute')
  and not has_function_privilege('authenticated', 'private.eva_br_mobile_ninth_digit(text)', 'execute'),
  'helper fechado para anon e authenticated');

-- Destino canônico de WhatsApp (hash de supressão/guarda de envio)
select extensions.is(private.eva_canonical_whatsapp_destination('551133334444'), '551133334444',
  'destino: fixo de 12 dígitos fica como está');
select extensions.is(private.eva_canonical_whatsapp_destination('1133334444'), '551133334444',
  'destino: fixo nacional de 10 dígitos ganha só o 55');
select extensions.is(private.eva_canonical_whatsapp_destination('554788887777'), '5547988887777',
  'destino: celular antigo ganha o 9');
select extensions.is(private.eva_canonical_whatsapp_destination('+55 47 98888-7777'), '5547988887777',
  'destino: celular de 13 dígitos');
select extensions.throws_ok($$select private.eva_canonical_whatsapp_destination('12345')$$,
  '22023', 'invalid_whatsapp_destination', 'destino: número curto continua inválido');

-- Normalizador estrito (campanha e escopo da IA): só celular
select extensions.is(private.eva_canonical_blast_contact_phone_strict('4788887777'), '5547988887777',
  'estrito: celular nacional de 10 dígitos ganha 55 e 9');
select extensions.throws_ok($$select private.eva_canonical_blast_contact_phone_strict('1133334444')$$,
  '22023', 'invalid_whatsapp_destination', 'estrito: fixo de 10 dígitos é recusado, não vira celular');

-- GestorFlow (mensagens) se a ponte existir neste banco
select case when to_regprocedure('private.sg_message_canonical_destination(text,text)') is null
  then extensions.pass('ponte de mensagens do GestorFlow ausente neste banco')
  else extensions.is(private.sg_message_canonical_destination('WHATSAPP', '551133334444'),
    '551133334444', 'GestorFlow: fixo fica com 12 dígitos') end;

-- Nenhuma função ainda insere o 9 sem olhar a faixa de celular
select extensions.is(
  (select coalesce(string_agg(p.oid::regprocedure::text, ', '), '')
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('public', 'private')
      and p.prokind = 'f'
      and p.oid <> 'private.eva_br_mobile_ninth_digit(text)'::regprocedure
      and p.oid <> 'private.eva_canonical_blast_contact_phone_strict(text)'::regprocedure
      -- Número do chip Salvy (sempre celular), espelhado em salvyPhonesMatch no TS.
      and p.proname <> 'eva_salvy_canonical_phone'
      and pg_get_functiondef(p.oid) ~* '(left|substr|substring)\([^|]*(,\s*4|,\s*1,\s*4|for\s+4)\)\s*\|\|\s*''9''\s*\|\|'),
  '',
  'nenhuma função insere o 9 em número de 12 dígitos sem o helper');

select * from extensions.finish();
rollback;
