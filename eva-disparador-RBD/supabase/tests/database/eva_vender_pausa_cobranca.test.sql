-- Eva Vende V1.1-B (20261113100000): "não reconheço" abre revisão de cobrança da venda.
-- Duas empresas sintéticas, tudo revertido no fim (rollback). Nenhum provedor, mensagem ou cobrança.
-- Depende da E3 (20261111250000): private.eva_sale_audits.
begin;

create extension if not exists pgtap with schema extensions;
select plan(14);

insert into public.crm_empresas (id, name, slug, active) values
  ('f1310000-0000-0000-0000-00000000000a', 'Pausa A', 'pausa-a', true),
  ('f1310000-0000-0000-0000-00000000000b', 'Pausa B', 'pausa-b', true)
on conflict (id) do update set active = true;

-- Auditorias da E3 (FKs desligadas só para o insert; a E3 testa as dela).
set local session_replication_role = replica;
insert into private.eva_sale_audits
  (id, empresa_id, lead_id, proposal_id, link_id, origin, actor_id, destination_hash, status, outbox_id, reserved_at)
values
  ('f1310000-0000-0000-0000-0000000005a1', 'f1310000-0000-0000-0000-00000000000a',
   'f1310000-0000-0000-0000-0000000004a1', 'f1310000-0000-0000-0000-0000000006a1', gen_random_uuid(),
   'manual', null, repeat('a', 64), 'reserved', gen_random_uuid(), now()),
  ('f1310000-0000-0000-0000-0000000005b1', 'f1310000-0000-0000-0000-00000000000b',
   'f1310000-0000-0000-0000-0000000004b1', 'f1310000-0000-0000-0000-0000000006b1', gen_random_uuid(),
   'manual', null, repeat('b', 64), 'reserved', gen_random_uuid(), now());
set local session_replication_role = origin;

create function pg_temp.not_recognized(p_empresa uuid, p_audit uuid) returns void language sql as $$
  insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload)
  values (p_empresa, 'sale_audit', p_audit, 'sale_audit.not_recognized', '{"alert":true}'::jsonb) $$;
create function pg_temp.reviews(p_empresa uuid) returns bigint language sql as $$
  select count(*) from public.eva_data_quality_issues
   where empresa_id = p_empresa and issue_code = 'sale_audit_not_recognized_billing_review' $$;
create function pg_temp.review_events(p_empresa uuid) returns bigint language sql as $$
  select count(*) from public.eva_event_ledger
   where empresa_id = p_empresa and event_type = 'sale_audit.billing_review_requested' $$;

-- ── 1. Flag e grants ─────────────────────────────────────────────────────────────────────
select is((select enabled from private.eva_feature_flag_defaults
  where flag_key = 'eva.vender_auditoria_pausa_cobranca'), false, 'a flag nasce desligada');
select ok(not has_function_privilege('authenticated',
  'private.eva_vender_billing_review_on_not_recognized()', 'execute')
  and not has_function_privilege('service_role',
  'private.eva_vender_billing_review_on_not_recognized()', 'execute'),
  'nenhum papel da API executa a função do gatilho');

-- ── 2. Flag OFF não abre revisão ─────────────────────────────────────────────────────────
select pg_temp.not_recognized('f1310000-0000-0000-0000-00000000000a', 'f1310000-0000-0000-0000-0000000005a1');
select is(pg_temp.reviews('f1310000-0000-0000-0000-00000000000a'), 0::bigint, 'flag OFF: nenhuma revisão');
select is(pg_temp.review_events('f1310000-0000-0000-0000-00000000000a'), 0::bigint, 'flag OFF: nenhum evento');

-- ── 3. Flag ON na empresa A abre uma revisão por venda ───────────────────────────────────
insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('f1310000-0000-0000-0000-00000000000a', 'eva.vender_auditoria_pausa_cobranca', true);
select pg_temp.not_recognized('f1310000-0000-0000-0000-00000000000a', 'f1310000-0000-0000-0000-0000000005a1');
select is(pg_temp.reviews('f1310000-0000-0000-0000-00000000000a'), 1::bigint, 'flag ON: uma revisão aberta');
select is((select status || '|' || entity_type || '|' || entity_id::text from public.eva_data_quality_issues
  where empresa_id = 'f1310000-0000-0000-0000-00000000000a'
    and issue_code = 'sale_audit_not_recognized_billing_review'),
  'OPEN|sales.proposal|f1310000-0000-0000-0000-0000000006a1', 'revisão aberta na proposta da venda');
select is((select payload ->> 'billingPaused' from public.eva_event_ledger
  where empresa_id = 'f1310000-0000-0000-0000-00000000000a'
    and event_type = 'sale_audit.billing_review_requested'),
  'false', 'o evento diz que a cobrança não foi pausada automaticamente');
select is(pg_temp.review_events('f1310000-0000-0000-0000-00000000000a'), 1::bigint, 'flag ON: um evento no ledger');

-- Repetição e revisão já resolvida pelo financeiro: continua uma por venda.
select pg_temp.not_recognized('f1310000-0000-0000-0000-00000000000a', 'f1310000-0000-0000-0000-0000000005a1');
select is(pg_temp.reviews('f1310000-0000-0000-0000-00000000000a'), 1::bigint, 'repetido: ainda uma revisão');
update public.eva_data_quality_issues set status = 'RESOLVED', resolved_at = now()
 where empresa_id = 'f1310000-0000-0000-0000-00000000000a'
   and issue_code = 'sale_audit_not_recognized_billing_review';
select pg_temp.not_recognized('f1310000-0000-0000-0000-00000000000a', 'f1310000-0000-0000-0000-0000000005a1');
select is(pg_temp.reviews('f1310000-0000-0000-0000-00000000000a'), 1::bigint,
  'resolvida pelo financeiro: não reabre');
select is(pg_temp.review_events('f1310000-0000-0000-0000-00000000000a'), 1::bigint, 'repetido: ainda um evento');

-- ── 4. Outra empresa não é afetada ───────────────────────────────────────────────────────
select pg_temp.not_recognized('f1310000-0000-0000-0000-00000000000b', 'f1310000-0000-0000-0000-0000000005b1');
select is(pg_temp.reviews('f1310000-0000-0000-0000-00000000000b'), 0::bigint,
  'empresa B (flag OFF) sem revisão, mesmo com A ligada');
-- Evento da empresa A apontando para a venda da B: não abre nada em nenhuma das duas.
select pg_temp.not_recognized('f1310000-0000-0000-0000-00000000000a', 'f1310000-0000-0000-0000-0000000005b1');
select is(pg_temp.reviews('f1310000-0000-0000-0000-00000000000b'), 0::bigint,
  'evento de A com venda de B não abre revisão na B');
select is(pg_temp.review_events('f1310000-0000-0000-0000-00000000000a'), 1::bigint,
  'evento de A com venda de B não abre revisão na A');

select * from finish();
rollback;
