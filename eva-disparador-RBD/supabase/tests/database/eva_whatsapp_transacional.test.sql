-- 20261031235500 (Trem 47, F7): faixa transacional 1:1 do WhatsApp.
-- Flag desligada = recusa como hoje; opt-out barra; motivo fora da lista barra; campanha e
-- follow-up genérico não usam a faixa; limites por contato e por chip; registro de cada envio.
-- Horário fixo (p_at) para não depender da hora do CI. Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('f7000000-0000-4000-8000-000000000001', 'f7-dono@example.invalid')
on conflict (id) do nothing;

set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('f7100000-0000-4000-8000-000000000001', 'F7 empresa', 'f7-transacional-empresa', true),
  ('f7100000-0000-4000-8000-000000000002', 'F7 outra', 'f7-transacional-outra', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('f7100000-0000-4000-8000-000000000001', 'f7000000-0000-4000-8000-000000000001', 'operator', true);
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('f7200000-0000-4000-8000-000000000001', 'f7000000-0000-4000-8000-000000000001',
   'f7100000-0000-4000-8000-000000000001', 'F7 receptivo', 'receptive', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('f7300000-0000-4000-8000-000000000001', 'f7000000-0000-4000-8000-000000000001',
   'F7 chip', 'f7chip', 'uazapi', 'connected'),
  ('f7300000-0000-4000-8000-000000000002', 'f7000000-0000-4000-8000-000000000001',
   'F7 chip sem empresa', 'f7chipsolto', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('f7300000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001');
-- Contatos que já escreveram para a empresa: A, B, C, D (D vai pedir SAIR), E (blacklist) e F.
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('f7400000-0000-4000-8000-00000000000a', 'f7200000-0000-4000-8000-000000000001',
   'f7300000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001', '5541977710001', 'active'),
  ('f7400000-0000-4000-8000-00000000000b', 'f7200000-0000-4000-8000-000000000001',
   'f7300000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001', '5541977710002', 'active'),
  ('f7400000-0000-4000-8000-00000000000c', 'f7200000-0000-4000-8000-000000000001',
   'f7300000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001', '5541977710003', 'active'),
  ('f7400000-0000-4000-8000-00000000000d', 'f7200000-0000-4000-8000-000000000001',
   'f7300000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001', '5541977710004', 'active'),
  ('f7400000-0000-4000-8000-00000000000e', 'f7200000-0000-4000-8000-000000000001',
   'f7300000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001', '5541977710005', 'active'),
  ('f7400000-0000-4000-8000-00000000000f', 'f7200000-0000-4000-8000-000000000001',
   'f7300000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001', '5541977710006', 'active');
insert into public.messages(conversation_id, role, content)
select id, 'user', 'Oi' from public.conversations
 where id::text like 'f7400000-0000-4000-8000-00000000000%';
-- Leads sem conversa: G com telefone não verificado, H com telefone verificado.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('f7600000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001',
   'f7610000-0000-4000-8000-000000000001', 'f7620000-0000-4000-8000-000000000001', 'G', '5541977720001'),
  ('f7600000-0000-4000-8000-000000000002', 'f7100000-0000-4000-8000-000000000001',
   'f7610000-0000-4000-8000-000000000001', 'f7620000-0000-4000-8000-000000000001', 'H', '5541977720002');
insert into public.crm_lead_identities(empresa_id, lead_id, kind, canonical_value, verified_at) values
  ('f7100000-0000-4000-8000-000000000001', 'f7600000-0000-4000-8000-000000000001', 'phone', '5541977720001', null),
  ('f7100000-0000-4000-8000-000000000001', 'f7600000-0000-4000-8000-000000000002', 'phone', '5541977720002', now());
insert into public.blacklist(user_id, device_id, phone) values
  ('f7000000-0000-4000-8000-000000000001', 'f7300000-0000-4000-8000-000000000001', '41977710005');
set local session_replication_role = origin;

-- Estado de hoje em produção: WhatsApp em allowlist, empresa liberada, disparo global desligado.
update private.eva_external_effect_controls set mode = 'allowlist', global_allowed = false
 where effect = 'whatsapp';
update private.eva_whatsapp_global_dispatch_policy set enabled = false where singleton;
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason)
values ('whatsapp', 'f7100000-0000-4000-8000-000000000001', 'teste f7')
on conflict do nothing;

-- Horário fixo de São Paulo em dias relativos a hoje (a allowlist de teste vence em 7 dias).
create function pg_temp.at(p_day integer, p_time time) returns timestamptz language sql stable as $$
  select (((now() at time zone 'America/Sao_Paulo')::date + p_day) + p_time)
    at time zone 'America/Sao_Paulo'
$$;

create function pg_temp.tx(p_destination text, p_reason text default 'lembrete_consulta',
  p_origin text default 'sistema', p_outbox uuid default null,
  p_at timestamptz default null,
  p_device uuid default 'f7300000-0000-4000-8000-000000000001')
returns text language sql as $$
  select private.eva_whatsapp_transactional_decide(
    p_device, p_destination, p_reason, p_origin, p_outbox,
    coalesce(p_at, pg_temp.at(1, '12:00')))->>'code'
$$;

-- ── Flag e catálogo ──────────────────────────────────────────────────────────────────────
select is((select enabled from private.eva_feature_flag_defaults
            where flag_key = 'eva.whatsapp_transacional'), false, 'flag nasce desligada');
select is(pg_temp.tx('5541977710001'), 'transactional_disabled',
  'flag desligada: a faixa recusa (envio fica como hoje)');
select is(private.eva_whatsapp_destination_allowed_internal(
  'f7100000-0000-4000-8000-000000000001', null, '5541977710001'), false,
  'flag desligada: o guarda de sempre continua recusando sem campanha');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f7100000-0000-4000-8000-000000000001', 'eva.whatsapp_transacional', true);

-- ── Campanha e follow-up genérico não usam a faixa ───────────────────────────────────────
select is(private.eva_whatsapp_destination_allowed_internal(
  'f7100000-0000-4000-8000-000000000001', null, '5541977710001'), false,
  'flag ligada: o guarda de destino sem campanha (follow-up genérico) não muda');
select is(private.eva_whatsapp_destination_allowed_internal(
  'f7100000-0000-4000-8000-000000000001', gen_random_uuid(), '5541977710001'), false,
  'flag ligada: o guarda de campanha não muda');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname = 'eva_whatsapp_transactional_gate'
              and pg_get_function_arguments(p.oid) ilike '%campaign%'), 0,
  'a faixa não recebe campanha');

-- ── Barreiras ────────────────────────────────────────────────────────────────────────────
select is(pg_temp.tx('5541977710001', 'promocao'), 'reason_not_allowed', 'motivo fora da lista barra');
select is(pg_temp.tx('5541977710001', null), 'reason_not_allowed', 'sem motivo barra');
select is(pg_temp.tx('5541977710001', 'cobranca', 'campanha'), 'origin_not_allowed',
  'origem fora de flow/regua/sistema barra');
select is(pg_temp.tx('5541977710001', p_device => 'f7300000-0000-4000-8000-000000000002'),
  'assignment_missing', 'chip sem empresa barra');
select is(pg_temp.tx('5541966600099'), 'destination_whatsapp_not_validated',
  'contato sem vínculo com a empresa barra');
select is(pg_temp.tx('5541977720001'), 'destination_whatsapp_not_validated',
  'lead com telefone NÃO verificado e sem mensagem recebida barra (Flow só para validado)');
select is(pg_temp.tx('5541977720002'), 'destination_whatsapp_not_validated',
  'lead importado com verified_at e sem mensagem recebida NÃO é WhatsApp validado (revisão Opus)');
select is(pg_temp.tx('5541977710006', 'aviso_vendedor'), 'internal_disabled',
  'aviso ao vendedor exige a flag eva.whatsapp_avisos_internos');
select is(pg_temp.tx('5541977710006', 'sistema'), 'internal_disabled',
  'alerta do sistema exige a flag eva.whatsapp_avisos_internos');
select is(pg_temp.tx('5541977710001'), 'destination_not_in_test_list',
  'modo de teste (padrão): número fora da allowlist de teste barra');

select ok(private.eva_whatsapp_transactional_test_destination_add(
  'f7100000-0000-4000-8000-000000000001', '+55 (41) 97771-0001', interval '7 days', 'teste') is not null,
  'número de teste entra na allowlist de teste');
select throws_ok($$select private.eva_whatsapp_transactional_test_destination_add(
  'f7100000-0000-4000-8000-000000000001', '5541977710001', interval '90 days')$$,
  '22023', null, 'validade da allowlist de teste tem teto de 30 dias');
select is(pg_temp.tx('5541977710001'), 'allowed', 'número de teste com vínculo: liberado');
select is(pg_temp.tx('5541977710001', p_at => pg_temp.at(1, '20:30')), 'outside_window',
  '20h30 em São Paulo: fora do horário');
select is(pg_temp.tx('5541977710001', p_at => pg_temp.at(1, '07:30')), 'outside_window',
  '7h30 em São Paulo: fora do horário');

update private.eva_external_effect_controls set mode = 'disabled' where effect = 'whatsapp';
select is(pg_temp.tx('5541977710001'), 'external_effect_disabled',
  'WhatsApp desligado no portão de efeitos: a faixa recusa');
update private.eva_external_effect_controls set mode = 'allowlist' where effect = 'whatsapp';

-- ── Registro e limite por contato ────────────────────────────────────────────────────────
select is(pg_temp.tx('5541977710001', 'lembrete_consulta', 'sistema',
  'f7500000-0000-4000-8000-000000000001'), 'reserved', '1º envio do dia registrado');
select is(pg_temp.tx('5541977710001', 'lembrete_consulta', 'sistema',
  'f7500000-0000-4000-8000-000000000001'), 'already_reserved', 'mesmo outbox: idempotente');
select is((select count(*)::int from private.eva_whatsapp_transactional_log
            where outbox_id = 'f7500000-0000-4000-8000-000000000001'
              and reason = 'lembrete_consulta' and origin = 'sistema'
              and destination_hash = private.eva_whatsapp_destination_hash('5541977710001')), 1,
  'registro guarda motivo, origem e hash (sem número)');
select is(pg_temp.tx('5541977710001', 'flow_crm', 'flow',
  'f7500000-0000-4000-8000-000000000002'), 'reserved', '2º envio do dia registrado');
select is(pg_temp.tx('5541977710001', 'cobranca', 'regua',
  'f7500000-0000-4000-8000-000000000003'), 'contact_daily_limit', '3º envio do dia: limite por contato');
select is(pg_temp.tx('5541977710001', 'cobranca', 'regua',
  'f7500000-0000-4000-8000-000000000004', pg_temp.at(2, '12:00')), 'reserved',
  'no dia seguinte o contato volta a receber');

-- ── LGPD: SAIR gravado pelo caminho real barra; blacklist barra ──────────────────────────
insert into private.eva_whatsapp_transactional_settings(empresa_id, test_mode, max_per_chip_day)
values ('f7100000-0000-4000-8000-000000000001', false, 4);
select is(pg_temp.tx('5541977710004'), 'allowed', 'fora do modo de teste: contato com vínculo liberado');
select is(pg_temp.tx('5541977710002', 'boas_vindas', 'flow'), 'allowed',
  'contato que escreveu para a empresa recebe boas-vindas (motivo novo)');
select is(pg_temp.tx('5541977710004', 'pix_novo', 'regua'), 'allowed', 'motivo pix_novo aceito');

-- ── Avisos internos (F8/F14) ─────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f7100000-0000-4000-8000-000000000001', 'eva.whatsapp_avisos_internos', true);
select is(pg_temp.tx('5541977710006', 'aviso_vendedor'), 'internal_recipient_not_registered',
  'aviso interno só para destinatário interno cadastrado');
select ok(private.eva_whatsapp_internal_recipient_add(
  'f7100000-0000-4000-8000-000000000001', '5541977710006', null, 'Supervisora') is not null,
  'destinatário interno cadastrado (só hash)');
select is(pg_temp.tx('5541977710006', 'aviso_vendedor'), 'allowed', 'aviso ao vendedor cadastrado sai');
select is(pg_temp.tx('5541977720002', 'sistema'), 'internal_recipient_not_registered',
  'alerta do sistema não vai para lead');
select ok(not has_function_privilege('service_role',
  'private.eva_whatsapp_internal_recipient_add(uuid,text,uuid,text)', 'execute'),
  'cadastro de destinatário interno só pelo dono (sem GRANT)');
select set_config('request.jwt.claim.role', 'service_role', true);
select is(public.eva_whatsapp_destination_validated(
  'f7300000-0000-4000-8000-000000000001', '5541977720001'), false,
  'checagem pública: lead não verificado = não validado');
select is(public.eva_whatsapp_destination_validated(
  'f7300000-0000-4000-8000-000000000001', '5541977710002'), true,
  'checagem pública: quem escreveu para a empresa = validado');
select set_config('request.jwt.claim.role', 'authenticated', true);
select throws_ok($$select public.eva_whatsapp_destination_validated(
  'f7300000-0000-4000-8000-000000000001', '5541977710002')$$, '42501', null,
  'checagem pública recusa papel que não é service_role');
select set_config('request.jwt.claim.role', '', true);
select ok((private.eva_record_inbound_optout_core(
  'f7100000-0000-4000-8000-000000000001', 'f7400000-0000-4000-8000-00000000000d', null,
  '5541977710004', 'Solicitação de não receber comunicações.', 'pgtap',
  repeat('d', 64))->>'recorded')::boolean, 'SAIR do contato D gravado');
select is(pg_temp.tx('5541977710004', 'aviso_pagamento', 'sistema',
  'f7500000-0000-4000-8000-000000000010'), 'destination_opted_out', 'quem pediu SAIR nunca recebe');
select is(pg_temp.tx('5541977710005'), 'destination_opted_out', 'número na blacklist do chip barra');
insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash, product_key)
values ('f7100000-0000-4000-8000-000000000001', 'whatsapp', 'Pediu para sair', 'pgtap',
  private.eva_whatsapp_destination_hash('5541977710003'), 'FREEMOBI');
select is(pg_temp.tx('5541977710003'), 'destination_opted_out',
  'supressão de um produto também barra a faixa (lado seguro)');
select is((select count(*)::int from private.eva_whatsapp_transactional_log
            where outbox_id = 'f7500000-0000-4000-8000-000000000010'), 0,
  'envio recusado não é registrado');

-- ── Limite da faixa por chip ─────────────────────────────────────────────────────────────
select is(pg_temp.tx('5541977710002', 'carrinho', 'regua',
  'f7500000-0000-4000-8000-000000000020', pg_temp.at(2, '12:00')), 'reserved', 'chip: 2º do dia');
select is(pg_temp.tx('5541977710002', 'troca_numero', 'sistema',
  'f7500000-0000-4000-8000-000000000021', pg_temp.at(2, '12:00')), 'reserved', 'chip: 3º do dia');
select is(pg_temp.tx('5541977710001', 'pos_degustacao', 'regua',
  'f7500000-0000-4000-8000-000000000022', pg_temp.at(2, '12:00')), 'reserved', 'chip: 4º do dia');
select is(pg_temp.tx('5541977710006', 'aviso_pagamento', 'sistema',
  'f7500000-0000-4000-8000-000000000023', pg_temp.at(2, '13:00')), 'chip_daily_limit',
  'chip: 5º do dia barra no limite da faixa');

-- ── Troca de número em curso (regra única da F3) ─────────────────────────────────────────
-- Na branch sem a F3 a tabela e a função não existem: cria versões mínimas só nesta transação,
-- com a mesma regra de private.eva_phone_change_destination_pending (20261031232930).
create table if not exists private.eva_phone_change_requests (
  id uuid primary key default gen_random_uuid(), token_hash text, user_id uuid, empresa_id uuid,
  subject_kind text, channel text, old_phone text, new_phone text, new_otp_hash text,
  status text, expires_at timestamptz, completed_at timestamptz);
do $$
begin
  if to_regprocedure('private.eva_phone_change_destination_pending(text)') is null then
    execute $f$
      create function private.eva_phone_change_destination_pending(p_destination text)
      returns boolean language sql stable set search_path = '' as $b$
        select exists(select 1 from private.eva_phone_change_requests r
           where (r.status = 'REQUESTED' and r.expires_at > now()
                   and r.new_phone = private.eva_canonical_whatsapp_destination(p_destination))
              or (r.status = 'COMPLETED' and r.completed_at > now() - interval '10 minutes'
                   and private.eva_canonical_whatsapp_destination(p_destination)
                       in (r.old_phone, r.new_phone)));
      $b$ $f$;
  end if;
end $$;
insert into private.eva_phone_change_requests
  (id, token_hash, user_id, empresa_id, subject_kind, channel, old_phone, new_phone, new_otp_hash,
   status, expires_at)
values
  ('f7800000-0000-4000-8000-000000000001', repeat('a', 64), 'f7000000-0000-4000-8000-000000000001',
   'f7100000-0000-4000-8000-000000000001', 'PATIENT', 'WHATSAPP', '5541977710002', '5541955550001',
   repeat('b', 64), 'REQUESTED', now() + interval '10 minutes');
select is(pg_temp.tx('5541955550001', 'troca_numero', 'sistema', null, pg_temp.at(1, '23:00')), 'allowed',
  'troca de número: código chega ao número novo com pedido aberto, mesmo às 23h');
select is(pg_temp.tx('5541955550001', 'cobranca', 'regua', null, pg_temp.at(1, '12:00')),
  'destination_whatsapp_not_validated', 'pedido de troca não libera outro motivo');
update private.eva_phone_change_requests set status = 'EXPIRED'
 where id = 'f7800000-0000-4000-8000-000000000001';
select is(pg_temp.tx('5541955550001', 'troca_numero', 'sistema', null, pg_temp.at(1, '23:00')),
  'destination_whatsapp_not_validated', 'pedido de troca vencido não libera');
-- Troca concluída há até 10 min: os DOIS números recebem o aviso; depois disso, nenhum.
insert into private.eva_phone_change_requests
  (id, token_hash, user_id, empresa_id, subject_kind, channel, old_phone, new_phone, new_otp_hash,
   status, expires_at, completed_at)
values
  ('f7800000-0000-4000-8000-000000000002', repeat('c', 64), 'f7000000-0000-4000-8000-000000000001',
   'f7100000-0000-4000-8000-000000000001', 'PATIENT', 'WHATSAPP', '5541955550002', '5541955550003',
   repeat('d', 64), 'COMPLETED', now() + interval '5 minutes', now() - interval '5 minutes');
select is(pg_temp.tx('5541955550002', 'troca_numero', 'sistema', null, pg_temp.at(1, '22:05')), 'allowed',
  'troca concluída há 5 min: número antigo recebe o aviso');
select is(pg_temp.tx('5541955550003', 'troca_numero', 'sistema', null, pg_temp.at(1, '22:05')), 'allowed',
  'troca concluída há 5 min: número novo recebe o aviso (NOTICE_NEW)');
update private.eva_phone_change_requests set completed_at = now() - interval '15 minutes'
 where id = 'f7800000-0000-4000-8000-000000000002';
select is(pg_temp.tx('5541955550002', 'troca_numero', 'sistema', null, pg_temp.at(1, '22:05')),
  'destination_whatsapp_not_validated', 'troca concluída há 15 min: não recebe');
update private.eva_phone_change_requests set status = 'REQUESTED', expires_at = now() + interval '10 minutes',
  completed_at = null where id = 'f7800000-0000-4000-8000-000000000001';
insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash)
values ('f7100000-0000-4000-8000-000000000001', 'all', 'Pediu para sair', 'pgtap',
  private.eva_whatsapp_destination_hash('5541955550001'));
select is(pg_temp.tx('5541955550001', 'troca_numero', 'sistema', null, pg_temp.at(1, '23:00')),
  'destination_opted_out', 'troca de número: opt-out continua valendo');

-- ── Links pedidos pelo funil (F4) ────────────────────────────────────────────────────────
insert into public.eva_event_ledger(id, empresa_id, aggregate_type, aggregate_id, event_type, payload) values
  ('f7700000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001', 'crm.lead',
   'f7600000-0000-4000-8000-000000000002', 'crm.lead.link_requested', '{"kind":"portal"}'),
  ('f7700000-0000-4000-8000-000000000002', 'f7100000-0000-4000-8000-000000000002', 'crm.lead',
   'f7600000-0000-4000-8000-000000000002', 'crm.lead.link_requested', '{"kind":"portal"}');
select set_config('request.jwt.claim.role', 'service_role', true);
select is(jsonb_array_length(private.eva_whatsapp_link_requests_claim_at(20, pg_temp.at(1, '21:00'))), 0,
  'link pedido: fora das 8h-20h nada é pego (espera a janela)');
select is((select count(*)::int from private.eva_whatsapp_link_requests), 0,
  'link pedido: fora da janela nada fica travado');
select is(jsonb_array_length(private.eva_whatsapp_link_requests_claim_at(20, pg_temp.at(1, '12:00'))), 1,
  'link pedido: só da empresa com a faixa ligada');
select is(jsonb_array_length(private.eva_whatsapp_link_requests_claim_at(20, pg_temp.at(1, '12:00'))), 0,
  'link pedido: entregue uma vez só');
select ok(public.eva_whatsapp_link_request_mark('f7700000-0000-4000-8000-000000000001', 'adiado',
  'whatsapp_transactional_contact_daily_limit'), 'link pedido: recusa passageira = adiado');
select is(jsonb_array_length(private.eva_whatsapp_link_requests_claim_at(20, pg_temp.at(1, '12:00'))), 1,
  'link pedido adiado volta para a fila depois da espera (não se perde)');
select is((select attempts from private.eva_whatsapp_link_requests
            where event_id = 'f7700000-0000-4000-8000-000000000001'), 2, 'link pedido: tentativa contada');
select ok(public.eva_whatsapp_link_request_mark('f7700000-0000-4000-8000-000000000001', 'enviado', 'ok'),
  'link pedido: marcado como enviado');
select is((select status from private.eva_whatsapp_link_requests
            where event_id = 'f7700000-0000-4000-8000-000000000001'), 'enviado', 'link pedido: registro');
select is(jsonb_array_length(private.eva_whatsapp_link_requests_claim_at(20, pg_temp.at(1, '13:00'))), 0,
  'link pedido enviado não volta');
select ok(not has_function_privilege('service_role',
  'private.eva_whatsapp_link_requests_claim_at(integer,timestamptz)', 'execute'), 'núcleo do link sem GRANT');
select set_config('request.jwt.claim.role', 'authenticated', true);
select throws_ok($$select public.eva_whatsapp_link_requests_claim(20)$$, '42501', null,
  'link pedido: só service_role pega');
select set_config('request.jwt.claim.role', '', true);

-- ── Permissões ───────────────────────────────────────────────────────────────────────────
select ok(not has_function_privilege('anon',
  'public.eva_whatsapp_transactional_gate(uuid,text,text,text,uuid)', 'execute'), 'anon não executa a faixa');
select ok(not has_function_privilege('authenticated',
  'public.eva_whatsapp_transactional_gate(uuid,text,text,text,uuid)', 'execute'), 'authenticated não executa a faixa');
select ok(has_function_privilege('service_role',
  'public.eva_whatsapp_transactional_gate(uuid,text,text,text,uuid)', 'execute'), 'service_role executa a faixa');
select ok(not has_function_privilege('service_role',
  'private.eva_whatsapp_transactional_decide(uuid,text,text,text,uuid,timestamptz)', 'execute'),
  'núcleo private sem GRANT');
select ok(not has_function_privilege('service_role',
  'private.eva_whatsapp_transactional_test_destination_add(uuid,text,interval,text)', 'execute'),
  'allowlist de teste só pelo dono (sem GRANT)');
select set_config('request.jwt.claim.role', 'authenticated', true);
select throws_ok($$select public.eva_whatsapp_transactional_gate(
  'f7300000-0000-4000-8000-000000000001', '5541977710001', 'cobranca', 'regua', null)$$,
  '42501', null, 'a entrada pública recusa papel que não é service_role');
select set_config('request.jwt.claim.role', 'service_role', true);
select ok(public.eva_whatsapp_transactional_gate(
  'f7300000-0000-4000-8000-000000000001', '5541977710001', 'cobranca', 'regua', null) ? 'code',
  'service_role recebe a decisão');
select ok((select relrowsecurity from pg_class where oid = 'private.eva_whatsapp_transactional_log'::regclass),
  'registro com RLS');
select ok((select relrowsecurity from pg_class
            where oid = 'private.eva_whatsapp_transactional_test_destinations'::regclass),
  'allowlist de teste com RLS');
select ok((select relrowsecurity from pg_class
            where oid = 'private.eva_whatsapp_transactional_settings'::regclass),
  'configuração com RLS');

select * from finish();
rollback;
