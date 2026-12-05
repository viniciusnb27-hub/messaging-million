-- 20261028310000: disparo em massa seguro para os chips (S5). Fixtures sintéticas.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Superfície: tudo só do servidor, menos a declaração da base legal ────────────────────
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_blast_contact_client_gate(uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_blast_contact_client_gate(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_blast_contact_client_gate(uuid,text)', 'EXECUTE'),
  'só o servidor consulta o status do cliente para o disparo');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_chip_reputation_check(uuid,timestamptz,boolean)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_chip_reputation_check(uuid,timestamptz,boolean)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_chip_reputation_check(uuid,timestamptz,boolean)', 'EXECUTE'),
  'só o servidor avalia a reputação do chip');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_chip_reputation_release_expired(timestamptz)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_chip_reputation_release_expired(timestamptz)', 'EXECUTE'),
  'só o servidor devolve o chip depois da pausa');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_blast_lgpd_record(uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_blast_lgpd_record(uuid,uuid,uuid)', 'EXECUTE'),
  'só o servidor grava o registro LGPD do envio');
select extensions.ok(
  has_function_privilege('authenticated', 'public.eva_campaign_set_lgpd(uuid,text,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_campaign_set_lgpd(uuid,text,text,text)', 'EXECUTE'),
  'a Diretoria (logada) declara a base legal; anônimo não');
select extensions.ok(
  not has_table_privilege('authenticated', 'public.blast_lgpd_register', 'SELECT')
  and not has_table_privilege('anon', 'public.blast_lgpd_register', 'SELECT'),
  'o registro LGPD não é lido pelo navegador');
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.disparo_seguro'),
  false, 'a flag eva.disparo_seguro nasce desligada');

-- ── Decisão pura de reputação ────────────────────────────────────────────────────────────
select extensions.is(
  private.eva_chip_reputation_decide('{"complaints":3}'::jsonb, '{}'::jsonb)->>'reason',
  'denuncias', 'três denúncias pausam o chip');
select extensions.is(
  (private.eva_chip_reputation_decide('{"complaints":3}'::jsonb, '{}'::jsonb)->>'hours')::integer,
  72, 'denúncia pausa por 72 h');
select extensions.is(
  private.eva_chip_reputation_decide('{"sent":100,"sentMature":100,"replies":20,"optouts":6}'::jsonb, '{}'::jsonb)->>'reason',
  'descadastro_alto', '6% de descadastro pausa o chip');
select extensions.is(
  private.eva_chip_reputation_decide('{"sent":50,"sentMature":50,"replies":10,"optouts":1,"attempts":40,"failed":12}'::jsonb, '{}'::jsonb)->>'reason',
  'falha_alta', '30% de falha de envio pausa o chip');
select extensions.is(
  private.eva_chip_reputation_decide('{"sent":100,"sentMature":100,"replies":1}'::jsonb, '{}'::jsonb)->>'reason',
  'resposta_baixa', '1% de resposta pausa o chip');
select extensions.is(
  private.eva_chip_reputation_decide(
    '{"sent":100,"sentMature":100,"replies":3,"baselineSent":400,"baselineReplies":40}'::jsonb, '{}'::jsonb)->>'reason',
  'resposta_caiu', 'resposta que cai para menos de 40% do histórico pausa o chip');
select extensions.is(
  private.eva_chip_reputation_decide(
    '{"sent":100,"sentMature":100,"replies":8,"baselineSent":400,"baselineReplies":40}'::jsonb, '{}'::jsonb)->>'decision',
  'ok', '8% contra 10% de histórico é normal');
select extensions.is(
  private.eva_chip_reputation_decide('{"sent":10,"sentMature":10,"replies":0,"optouts":2}'::jsonb, '{}'::jsonb)->>'decision',
  'insufficient', 'poucos envios: não decide (amostra pequena)');

-- ── Fixture: empresa, chips e registros ──────────────────────────────────────────────────
insert into auth.users(id, email) values
  ('d5000000-0000-4000-8000-0000000000a1', 's5-chips@example.invalid');
insert into public.crm_empresas(id, name, slug, active) values
  ('d5100000-0000-4000-8000-000000000001', 'S5 Disparo seguro', 's5-disparo-seguro', true);
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number, health_score) values
  ('d5300000-0000-4000-8000-00000000000a', 'd5000000-0000-4000-8000-0000000000a1',
   'S5 enforce', 's5disparo-a', 'uazapi', 'connected', '5541900000051', 1),
  ('d5300000-0000-4000-8000-00000000000b', 'd5000000-0000-4000-8000-0000000000a1',
   'S5 sombra', 's5disparo-b', 'uazapi', 'connected', '5541900000052', 1);
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('d5300000-0000-4000-8000-00000000000a', 'd5100000-0000-4000-8000-000000000001'),
  ('d5300000-0000-4000-8000-00000000000b', 'd5100000-0000-4000-8000-000000000001');

-- Três denúncias recebidas em cada chip (o motivo "Reclamação..." é o que o banco procura).
insert into public.crm_contact_optout_audit
  (empresa_id, channel, destination_hash, event_key, reason, source, device_id)
select 'd5100000-0000-4000-8000-000000000001', 'all',
       encode(extensions.digest('s5-' || device_id::text || n::text, 'sha256'), 'hex'),
       encode(extensions.digest('evt-' || device_id::text || n::text, 'sha256'), 'hex'),
       'Reclamação ou denúncia recebida.', 's5-test', device_id
  from (values ('d5300000-0000-4000-8000-00000000000a'::uuid),
               ('d5300000-0000-4000-8000-00000000000b'::uuid)) as d(device_id),
       generate_series(1, 3) as n;

-- ── Modo sombra: flag desligada só registra ──────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_chip_reputation_check('d5300000-0000-4000-8000-00000000000b', now(), true)->>'decision',
  'pause_shadow', 'flag desligada: o banco diz que pausaria, mas não pausa');
reset role;
select extensions.is(
  private.eva_chip_blast_paused('d5300000-0000-4000-8000-00000000000b'),
  false, 'em modo sombra o chip continua no disparo');
select extensions.is(
  (select enforced from private.eva_chip_reputation_events
    where device_id = 'd5300000-0000-4000-8000-00000000000b' order by created_at desc limit 1),
  false, 'a decisão em sombra fica registrada como não aplicada');

-- ── Pausa de verdade: flag ligada na empresa ─────────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('d5100000-0000-4000-8000-000000000001', 'eva.disparo_seguro', true);
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (public.eva_chip_reputation_check('d5300000-0000-4000-8000-00000000000a', now(), true)->>'paused')::boolean,
  true, 'flag ligada: o chip com denúncias é tirado do disparo');
select extensions.is(
  public.eva_chip_reputation_check('d5300000-0000-4000-8000-00000000000a')->>'decision',
  'paused', 'chip pausado devolve o estado de pausa');
select extensions.is(
  public.eva_chip_blast_paused_ids(array[
    'd5300000-0000-4000-8000-00000000000a'::uuid, 'd5300000-0000-4000-8000-00000000000b'::uuid]),
  array['d5300000-0000-4000-8000-00000000000a'::uuid],
  'o processador recebe só o chip pausado');
reset role;
select extensions.is(
  private.eva_chip_pool_allows('d5300000-0000-4000-8000-00000000000a', 'blast'),
  false, 'o chip pausado não recebe disparo');
select extensions.is(
  private.eva_chip_pool_allows('d5300000-0000-4000-8000-00000000000a', 'reply'),
  true, 'o chip pausado continua respondendo');
select extensions.is(
  private.eva_chip_pool_allows('d5300000-0000-4000-8000-00000000000a', 'otp'),
  true, 'o chip pausado continua mandando código de acesso');
select extensions.is(
  (select count(*)::integer from public.eva_event_ledger
    where aggregate_id = 'd5300000-0000-4000-8000-00000000000a' and event_type = 'CHIP_BLAST_PAUSED'),
  1, 'a pausa fica no livro de eventos');

-- Fim da pausa: o chip volta e só conta o que acontecer depois dela.
update private.eva_chip_reputation_state
   set paused_until = now() - interval '1 minute'
 where device_id = 'd5300000-0000-4000-8000-00000000000a';
select extensions.is(
  private.eva_chip_pool_allows('d5300000-0000-4000-8000-00000000000a', 'blast'),
  true, 'passada a pausa o chip volta ao disparo');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (public.eva_chip_reputation_release_expired()->>'released')::integer, 1,
  'a rotina devolve o chip cuja pausa acabou');
select extensions.is(
  (public.eva_chip_reputation_release_expired()->>'released')::integer, 0,
  'e não devolve duas vezes');
reset role;

-- ── Cliente fora do disparo frio ─────────────────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_blast_contact_client_gate('d5100000-0000-4000-8000-000000000001', ''),
  'indisponivel', 'sem telefone fecha para o lado seguro');
select extensions.is(
  public.eva_blast_contact_client_gate('d5100000-0000-4000-8000-000000000001', '5541988880051'),
  null, 'contato que nunca foi cliente pode ser abordado');
reset role;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"d5000000-0000-4000-8000-0000000000a1","role":"authenticated"}', true);
select extensions.throws_ok(
  $$ select public.eva_blast_contact_client_gate('d5100000-0000-4000-8000-000000000001', '5541988880051') $$,
  '42501', null, 'usuário logado não consulta o gate do disparo');
reset role;

-- ── Janela 8h–20h na gravação da campanha (flag ligada) ──────────────────────────────────
insert into public.profiles (id, name, active)
values ('d5000000-0000-4000-8000-0000000000a1', 'Dono S5', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role)
values ('d5100000-0000-4000-8000-000000000001', 'd5000000-0000-4000-8000-0000000000a1', 'admin')
on conflict (empresa_id, user_id) do nothing;
insert into public.agents (id, user_id, name, status)
values ('d5400000-0000-4000-8000-0000000000a1', 'd5000000-0000-4000-8000-0000000000a1', 'Agente S5', 'active');

select set_config('request.jwt.claims', '{"sub":"d5000000-0000-4000-8000-0000000000a1","role":"authenticated"}', true);
select extensions.throws_ok(
  $$ insert into public.blast_campaigns (
       id, agent_id, user_id, name, status, total_contacts, interval_seconds, approval_status,
       send_window_start, send_window_end, send_weekdays, send_timezone, empresa_id)
     values ('d5500000-0000-4000-8000-0000000000b1', 'd5400000-0000-4000-8000-0000000000a1',
       'd5000000-0000-4000-8000-0000000000a1', 'Janela larga', 'pending', 1, 60, 'approved',
       time '00:00', time '23:59', array[1,2,3,4,5]::smallint[], 'America/Sao_Paulo',
       'd5100000-0000-4000-8000-000000000001') $$,
  '22023', 'campaign_window_8_20', 'com a flag ligada a campanha não grava janela fora de 8h-20h');
select extensions.lives_ok(
  $$ insert into public.blast_campaigns (
       id, agent_id, user_id, name, status, total_contacts, interval_seconds, approval_status,
       send_window_start, send_window_end, send_weekdays, send_timezone, empresa_id)
     values ('d5500000-0000-4000-8000-0000000000b2', 'd5400000-0000-4000-8000-0000000000a1',
       'd5000000-0000-4000-8000-0000000000a1', 'Janela boa', 'pending', 1, 60, 'approved',
       time '08:00', time '20:00', array[1,2,3,4,5]::smallint[], 'America/Sao_Paulo',
       'd5100000-0000-4000-8000-000000000001') $$,
  'janela de 8h às 20h é aceita');
select extensions.throws_ok(
  $$ update public.blast_campaigns set send_window_end = time '21:00'
      where id = 'd5500000-0000-4000-8000-0000000000b2' $$,
  '22023', 'campaign_window_8_20', 'alargar a janela depois também é barrado');
select extensions.is(
  (select lgpd_legal_basis from public.blast_campaigns where id = 'd5500000-0000-4000-8000-0000000000b2'),
  'legitimate_interest_b2b', 'campanha nova nasce com legítimo interesse B2B (MEI)');

-- ── Registro LGPD por envio ──────────────────────────────────────────────────────────────
insert into public.blast_contacts (id, campaign_id, phone, status, sent_at, source_system, source_person_type)
values ('d5600000-0000-4000-8000-0000000000c1', 'd5500000-0000-4000-8000-0000000000b2',
        '5541988880051', 'sent', now(), 'eva_leads_receita', 'pj');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_blast_lgpd_record('d5500000-0000-4000-8000-0000000000b2', 'd5600000-0000-4000-8000-0000000000c1',
    'd5300000-0000-4000-8000-00000000000a')->>'recorded',
  'true', 'o envio grava o registro LGPD');
select extensions.is(
  public.eva_blast_lgpd_record('d5500000-0000-4000-8000-0000000000b2', 'd5600000-0000-4000-8000-0000000000c1', null)->>'recorded',
  'true', 'gravar de novo não duplica nem falha');
reset role;
select extensions.is(
  (select count(*)::integer from public.blast_lgpd_register
    where contact_id = 'd5600000-0000-4000-8000-0000000000c1'),
  1, 'um registro por contato');
select extensions.is(
  (select legal_basis || '/' || contact_origin || '/' || person_type
     from public.blast_lgpd_register where contact_id = 'd5600000-0000-4000-8000-0000000000c1'),
  'legitimate_interest_b2b/eva_leads_receita/pj', 'guarda a base, a origem e o tipo de pessoa');
select extensions.matches(
  (select destination_hash from public.blast_lgpd_register
    where contact_id = 'd5600000-0000-4000-8000-0000000000c1'),
  '^[0-9a-f]{64}$', 'guarda só o hash do destino, nunca o telefone');

-- Campanha antiga (base nunca declarada) aparece como "undeclared".
insert into public.blast_contacts (id, campaign_id, phone, status, sent_at)
values ('d5600000-0000-4000-8000-0000000000c2', 'd5500000-0000-4000-8000-0000000000b2',
        '5541988880052', 'sent', now());
update public.blast_campaigns set lgpd_legal_basis = null
 where id = 'd5500000-0000-4000-8000-0000000000b2';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_blast_lgpd_record('d5500000-0000-4000-8000-0000000000b2', 'd5600000-0000-4000-8000-0000000000c2', null)->>'basis',
  'undeclared', 'base não declarada fica registrada como tal');
select extensions.is(
  (public.eva_blast_safety_policy('d5500000-0000-4000-8000-0000000000b2')->>'enforce')::boolean,
  true, 'a política do processador lê a flag da empresa');
select extensions.is(
  public.eva_blast_safety_policy('d5500000-0000-4000-8000-0000000000b2')->'lgpdBasis',
  'null'::jsonb, 'e devolve a base ausente para o processador pausar');
reset role;

-- Só a Diretoria declara: quem não é diretor é barrado.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"d5000000-0000-4000-8000-0000000000a1","role":"authenticated"}', true);
select extensions.throws_ok(
  $$ select public.eva_campaign_set_lgpd('d5500000-0000-4000-8000-0000000000b2',
       'legitimate_interest_b2b', 'Base CNPJ da Receita Federal', 'Declaração de teste') $$,
  '42501', 'campaign_lgpd_director_required', 'quem não é da Diretoria não declara a base legal');
select extensions.throws_ok(
  $$ select public.eva_campaign_set_lgpd('d5500000-0000-4000-8000-0000000000b2',
       'qualquer_coisa', null, 'Declaração de teste') $$,
  '22023', 'campaign_lgpd_invalid_request', 'base legal fora da lista é recusada');
reset role;

-- ── Descadastro vale para todos os chips ────────────────────────────────────────────────
insert into public.blast_contacts (id, campaign_id, phone, status, next_attempt_at)
values ('d5600000-0000-4000-8000-0000000000c3', 'd5500000-0000-4000-8000-0000000000b2',
        '5541988880077', 'pending', now());
select extensions.is(
  private.eva_contact_whatsapp_blocked('d5100000-0000-4000-8000-000000000001', '5541988880077'),
  false, 'antes do pedido o contato pode receber');
select private.eva_record_inbound_optout_core(
  'd5100000-0000-4000-8000-000000000001', null, 'd5300000-0000-4000-8000-00000000000a',
  '5541988880077', 'Solicitação de não receber comunicações.', 's5-test',
  repeat('b', 64));
select extensions.is(
  private.eva_contact_whatsapp_blocked('d5100000-0000-4000-8000-000000000001', '5541988880077'),
  true, 'SAIR recebido no chip A bloqueia o contato para qualquer chip da empresa');
select extensions.is(
  (select status::text from public.blast_contacts where id = 'd5600000-0000-4000-8000-0000000000c3'),
  'cancelled', 'o envio pendente do contato é cancelado na hora');

select * from extensions.finish();
rollback;
