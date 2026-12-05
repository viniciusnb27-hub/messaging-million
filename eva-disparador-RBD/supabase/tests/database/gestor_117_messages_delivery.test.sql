-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/117_messages_delivery.test.sql
-- L20: status da entrega das mensagens pela EVA (202610200110).
--
-- Prova que:
--   * SIMULATED, REJECTED e DELIVERY_UNKNOWN são aceitos em notification_messages
--     e em notification_attempts, e os status antigos continuam valendo;
--   * status inventado continua recusado;
--   * claim_notification_messages não pega de volta mensagem simulada, recusada,
--     incerta ou enviada; pega QUEUED e FAILED (a régua do Celomar segue igual).
--
-- Dados fictícios. Roda como postgres.
begin;
set local timezone to 'UTC';
select plan(16);

insert into gestor.organizations (id, legal_name, trade_name, slug)
values ('11700000-0000-4000-8000-000000000001', 'Mensagens Teste Ltda', 'Mensagens Teste', 'pgtap-117-mensagens');

insert into gestor.notification_messages (
  id, organization_id, idempotency_key, channel, destination_masked, body_text, status, scheduled_at
) values
  ('11700000-0000-4000-8000-0000000000a1', '11700000-0000-4000-8000-000000000001', 'pgtap-117:queued', 'WHATSAPP', '***0000', 'Oi', 'QUEUED', timezone('utc', now()) - interval '1 minute'),
  ('11700000-0000-4000-8000-0000000000a2', '11700000-0000-4000-8000-000000000001', 'pgtap-117:failed', 'EMAIL', 'f***@example.test', 'Oi', 'FAILED', timezone('utc', now()) - interval '1 minute');

select lives_ok(
  $$insert into gestor.notification_messages (id, organization_id, idempotency_key, channel, destination_masked, body_text, status, scheduled_at)
    values ('11700000-0000-4000-8000-0000000000b1', '11700000-0000-4000-8000-000000000001', 'pgtap-117:simulated', 'WHATSAPP', '***0000', 'Oi', 'SIMULATED', timezone('utc', now()) - interval '1 minute')$$,
  'mensagem aceita o status SIMULATED'
);
select lives_ok(
  $$insert into gestor.notification_messages (id, organization_id, idempotency_key, channel, destination_masked, body_text, status, scheduled_at)
    values ('11700000-0000-4000-8000-0000000000b2', '11700000-0000-4000-8000-000000000001', 'pgtap-117:rejected', 'WHATSAPP', '***0000', 'Oi', 'REJECTED', timezone('utc', now()) - interval '1 minute')$$,
  'mensagem aceita o status REJECTED'
);
select lives_ok(
  $$insert into gestor.notification_messages (id, organization_id, idempotency_key, channel, destination_masked, body_text, status, scheduled_at)
    values ('11700000-0000-4000-8000-0000000000b3', '11700000-0000-4000-8000-000000000001', 'pgtap-117:unknown', 'WHATSAPP', '***0000', 'Oi', 'DELIVERY_UNKNOWN', timezone('utc', now()) - interval '1 minute')$$,
  'mensagem aceita o status DELIVERY_UNKNOWN'
);
select lives_ok(
  $$insert into gestor.notification_messages (id, organization_id, idempotency_key, channel, destination_masked, body_text, status, scheduled_at)
    values ('11700000-0000-4000-8000-0000000000b4', '11700000-0000-4000-8000-000000000001', 'pgtap-117:sent', 'EMAIL', 'f***@example.test', 'Oi', 'SENT', timezone('utc', now()) - interval '1 minute')$$,
  'mensagem aceita o status SENT'
);
select lives_ok(
  $$insert into gestor.notification_messages (id, organization_id, idempotency_key, channel, destination_masked, body_text, status, scheduled_at)
    values ('11700000-0000-4000-8000-0000000000b5', '11700000-0000-4000-8000-000000000001', 'pgtap-117:delivered', 'EMAIL', 'f***@example.test', 'Oi', 'DELIVERED', timezone('utc', now()) - interval '1 minute')$$,
  'status antigo DELIVERED continua valendo'
);
select throws_ok(
  $$insert into gestor.notification_messages (organization_id, idempotency_key, channel, destination_masked, body_text, status)
    values ('11700000-0000-4000-8000-000000000001', 'pgtap-117:invalid', 'WHATSAPP', '***0000', 'Oi', 'ENTREGUE_DE_MENTIRA')$$,
  '23514',
  null,
  'status inventado é recusado na mensagem'
);

select lives_ok(
  $$insert into gestor.notification_attempts (organization_id, notification_message_id, attempt_number, provider, status)
    values ('11700000-0000-4000-8000-000000000001', '11700000-0000-4000-8000-0000000000b1', 1, 'EVA_FAKE', 'SIMULATED')$$,
  'tentativa aceita SIMULATED'
);
select lives_ok(
  $$insert into gestor.notification_attempts (organization_id, notification_message_id, attempt_number, provider, status, error_code)
    values ('11700000-0000-4000-8000-000000000001', '11700000-0000-4000-8000-0000000000b2', 1, 'EVA', 'REJECTED', 'partner_not_linked')$$,
  'tentativa aceita REJECTED'
);
select lives_ok(
  $$insert into gestor.notification_attempts (organization_id, notification_message_id, attempt_number, provider, status)
    values ('11700000-0000-4000-8000-000000000001', '11700000-0000-4000-8000-0000000000b3', 1, 'EVA', 'DELIVERY_UNKNOWN')$$,
  'tentativa aceita DELIVERY_UNKNOWN'
);
select lives_ok(
  $$insert into gestor.notification_attempts (organization_id, notification_message_id, attempt_number, provider, status)
    values ('11700000-0000-4000-8000-000000000001', '11700000-0000-4000-8000-0000000000b3', 2, 'EVA', 'SUPPRESSED')$$,
  'tentativa aceita SUPPRESSED'
);
select lives_ok(
  $$insert into gestor.notification_attempts (organization_id, notification_message_id, attempt_number, provider, status)
    values ('11700000-0000-4000-8000-000000000001', '11700000-0000-4000-8000-0000000000b4', 1, 'EVA', 'RETRY')$$,
  'status antigo RETRY continua valendo na tentativa'
);
select throws_ok(
  $$insert into gestor.notification_attempts (organization_id, notification_message_id, attempt_number, provider, status)
    values ('11700000-0000-4000-8000-000000000001', '11700000-0000-4000-8000-0000000000b4', 2, 'EVA', 'ENTREGUE_DE_MENTIRA')$$,
  '23514',
  null,
  'status inventado é recusado na tentativa'
);

-- A reserva do worker: só QUEUED e FAILED (as outras empresas do banco não entram na conta).
create temporary table pgtap_117_claimed as
select id, status from gestor.claim_notification_messages('pgtap-117-worker', 100)
where organization_id = '11700000-0000-4000-8000-000000000001';

select is(
  (select count(*)::integer from pgtap_117_claimed),
  2,
  'a reserva pega só as duas mensagens na fila (QUEUED e FAILED)'
);
select ok(
  exists (select 1 from pgtap_117_claimed where id = '11700000-0000-4000-8000-0000000000a1')
  and exists (select 1 from pgtap_117_claimed where id = '11700000-0000-4000-8000-0000000000a2'),
  'QUEUED e FAILED continuam sendo reservadas'
);
select is(
  (select count(*)::integer from gestor.notification_messages
   where id in ('11700000-0000-4000-8000-0000000000b1', '11700000-0000-4000-8000-0000000000b2',
                '11700000-0000-4000-8000-0000000000b3', '11700000-0000-4000-8000-0000000000b4')
     and status in ('SIMULATED', 'REJECTED', 'DELIVERY_UNKNOWN', 'SENT')),
  4,
  'simulada, recusada, incerta e enviada ficam como estavam'
);
select is(
  (select status from gestor.notification_messages where id = '11700000-0000-4000-8000-0000000000a1'),
  'PROCESSING',
  'a mensagem reservada vai para PROCESSING'
);

select * from finish();
rollback;
