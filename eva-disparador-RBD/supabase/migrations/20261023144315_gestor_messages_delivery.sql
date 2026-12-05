-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610200110_messages_delivery.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

-- L20: entrega real das mensagens pela EVA (super-gestor-messages).
--
-- Status novos de notification_messages e notification_attempts:
--   SIMULATED         modo de teste (EVA_MESSAGES_MODE=fake): nada saiu. Antes o
--                     worker gravava DELIVERED e a tela mostrava "Entregue".
--   REJECTED          a EVA recusou de vez (4xx). Não tenta de novo.
--   DELIVERY_UNKNOWN  a EVA não confirmou se saiu (502). Não repete sozinho.
-- SENT passa a ser o sucesso do envio pela EVA. SUPPRESSED (opt-out) já existia
-- em notification_messages e agora também vale em notification_attempts.
--
-- claim_notification_messages só pega QUEUED e FAILED, então nenhum desses
-- status volta para a fila. As listas abaixo repetem as anteriores inteiras.
begin;

alter table gestor.notification_messages
  drop constraint if exists notification_messages_status_check;
alter table gestor.notification_messages
  add constraint notification_messages_status_check check (status in (
    'QUEUED','PROCESSING','SENT','DELIVERED','FAILED','CANCELLED','SUPPRESSED',
    'SIMULATED','REJECTED','DELIVERY_UNKNOWN'
  ));

alter table gestor.notification_attempts
  drop constraint if exists notification_attempts_status_check;
alter table gestor.notification_attempts
  add constraint notification_attempts_status_check check (status in (
    'SENT','DELIVERED','RETRY','FAILED',
    'SIMULATED','REJECTED','DELIVERY_UNKNOWN','SUPPRESSED'
  ));

commit;

reset search_path;
