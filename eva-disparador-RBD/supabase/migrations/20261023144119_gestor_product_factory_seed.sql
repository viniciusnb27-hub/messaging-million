-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200035_product_factory_seed.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

insert into gestor.platform_modules (code, name, category, description, dependencies)
values
  ('customer_360', 'Customer 360', 'CORE', 'Visão única de pessoa, família ou empresa.', array['customers']),
  ('custom_fields', 'Campos personalizados', 'PLATFORM', 'Campos e formulários configuráveis.', array['settings']),
  ('workflow_engine', 'Workflows', 'PLATFORM', 'Fluxos declarativos e auditáveis.', array['settings']),
  ('notifications', 'Central de notificações', 'INTEGRATION', 'WhatsApp, e-mail, SMS e notificações internas.', array['customers']),
  ('document_builder', 'Construtor de documentos', 'PLATFORM', 'Templates versionados, preview e aprovação.', array['contracts']),
  ('universal_importer', 'Importador universal', 'PLATFORM', 'Mapeamento visual, dry run e rollback.', array['imports']),
  ('support_console', 'Console de suporte Yatta', 'PLATFORM', 'Diagnóstico e ações auditadas por tenant.', array['integrations']),
  ('saas_metering', 'Medição SaaS', 'PLATFORM', 'Medição, licenciamento e faturamento da Yatta.', array['dashboard']),
  ('universal_billing', 'Motor universal de recebíveis', 'CORE', 'Cobranças únicas, parceladas, recorrentes, híbridas e por uso.', array['billing'])
on conflict (code) do update set name=excluded.name, description=excluded.description, dependencies=excluded.dependencies;

insert into gestor.platform_metric_catalog (metric_key, name, unit, aggregation, billable, description)
values
  ('active_users', 'Usuários ativos', 'user', 'MAX', true, 'Maior quantidade de usuários ativos no período.'),
  ('active_customers', 'Clientes ativos', 'customer', 'MAX', true, 'Clientes ativos por tenant.'),
  ('active_lives', 'Vidas ativas', 'life', 'MAX', true, 'Beneficiários ativos em planos.'),
  ('managed_assets', 'Ativos administrados', 'asset', 'MAX', true, 'Veículos e imóveis administrados.'),
  ('receivables_generated', 'Recebíveis gerados', 'receivable', 'SUM', true, 'Obrigações financeiras geradas.'),
  ('documents_signed', 'Documentos assinados', 'document', 'SUM', true, 'Documentos concluídos no período.'),
  ('storage_bytes', 'Armazenamento', 'byte', 'MAX', true, 'Armazenamento utilizado.'),
  ('eva_messages', 'Mensagens EVA', 'message', 'SUM', true, 'Mensagens comerciais processadas.'),
  ('integration_calls', 'Chamadas de integração', 'call', 'SUM', false, 'Chamadas externas para observabilidade.')
on conflict (metric_key) do update set name=excluded.name, unit=excluded.unit, aggregation=excluded.aggregation, billable=excluded.billable;

insert into gestor.notification_templates (
  id, organization_id, vertical_template_code, code, name, event_type, channel,
  subject_template, body_text_template, status
) values
  ('a1000000-0000-4000-8000-000000000001', null, null, 'OTP_PAYMENT_PORTAL', 'OTP do portal de pagamentos', 'payment.portal.otp.requested.v1', 'SMS', null, 'Seu código Yatta é {{otp.code}}. Validade: {{otp.minutes}} minutos.', 'ACTIVE'),
  ('a1000000-0000-4000-8000-000000000002', null, null, 'PAYMENT_DUE_SOON', 'Vencimento próximo', 'billing.receivable.due_soon.v1', 'WHATSAPP', null, 'Olá {{customer.name}}, sua cobrança {{receivable.number}} vence em {{receivable.dueDate}}. Valor: {{receivable.amount}}.', 'ACTIVE'),
  ('a1000000-0000-4000-8000-000000000003', null, null, 'PAYMENT_OVERDUE', 'Cobrança vencida', 'billing.receivable.overdue.v1', 'WHATSAPP', null, 'Olá {{customer.name}}, identificamos uma cobrança vencida. Acesse {{payment.url}} para emitir a segunda via atualizada.', 'ACTIVE'),
  ('a1000000-0000-4000-8000-000000000004', null, null, 'PAYMENT_CONFIRMED', 'Pagamento confirmado', 'billing.payment.confirmed.v1', 'WHATSAPP', null, 'Pagamento de {{payment.amount}} confirmado. Obrigado!', 'ACTIVE'),
  ('a1000000-0000-4000-8000-000000000005', null, 'FUNERAL_TELEMEDICINE_V1', 'PLAN_ACTIVATED', 'Plano ativado', 'subscription.activated.v1', 'WHATSAPP', null, 'Seu benefício {{product.name}} está ativo. Consulte o portal: {{portal.url}}.', 'ACTIVE'),
  ('a1000000-0000-4000-8000-000000000006', null, 'ASSET_RECEIVABLES_V1', 'VEHICLE_MAINTENANCE_DUE', 'Manutenção do veículo', 'asset.maintenance.due.v1', 'WHATSAPP', null, 'A manutenção do veículo {{asset.name}} está prevista para {{maintenance.date}}.', 'ACTIVE')
on conflict (id) do nothing;

insert into gestor.alert_rules (id, organization_id, code, name, scope, condition_definition, severity, channels, enabled)
values
  ('a2000000-0000-4000-8000-000000000001', null, 'INBOX_STUCK', 'Inbox sem processamento', 'PLATFORM', '{"metric":"inboxOldestMinutes","operator":">","value":15}'::jsonb, 'HIGH', array['IN_APP','EMAIL'], true),
  ('a2000000-0000-4000-8000-000000000002', null, 'OUTBOX_STUCK', 'Outbox sem entrega', 'PLATFORM', '{"metric":"outboxOldestMinutes","operator":">","value":15}'::jsonb, 'HIGH', array['IN_APP','EMAIL'], true),
  ('a2000000-0000-4000-8000-000000000003', null, 'DEAD_LETTER_GROWTH', 'Dead-letter crescente', 'PLATFORM', '{"metric":"deadLettersOpen","operator":">","value":0}'::jsonb, 'HIGH', array['IN_APP','EMAIL'], true),
  ('a2000000-0000-4000-8000-000000000004', null, 'RECONCILIATION_MISMATCH', 'Divergência financeira', 'TENANT', '{"metric":"reconciliationIssues","operator":">","value":0}'::jsonb, 'CRITICAL', array['IN_APP','EMAIL'], true),
  ('a2000000-0000-4000-8000-000000000005', null, 'BACKUP_FAILED', 'Falha de backup', 'PLATFORM', '{"metric":"backupAgeHours","operator":">","value":26}'::jsonb, 'CRITICAL', array['IN_APP','EMAIL'], true)
on conflict (id) do nothing;

insert into gestor.operational_runbooks (id, code, name, incident_type, version, content_markdown, status)
values
  ('a3000000-0000-4000-8000-000000000001', 'GATEWAY_DOWN', 'Gateway de cobrança indisponível', 'INTEGRATION_OUTAGE', 1, '# Gateway de cobrança indisponível\n1. Ative o kill switch de cobranças.\n2. Preserve comandos pendentes.\n3. Verifique health e status.\n4. Reprocesse apenas comandos idempotentes.\n5. Reconcilie antes de liberar.', 'ACTIVE'),
  ('a3000000-0000-4000-8000-000000000002', 'PAYMENT_NOT_RECONCILED', 'Pagamento sem baixa', 'PAYMENT_MISMATCH', 1, '# Pagamento sem baixa\n1. Consulte a cobrança externa.\n2. Não crie uma nova cobrança.\n3. Reprocesse o webhook.\n4. Execute reconciliação.\n5. Registre a ação de suporte.', 'ACTIVE'),
  ('a3000000-0000-4000-8000-000000000003', 'MOBIMEDICAL_PROVISIONING', 'Falha de provisioning', 'PROVISIONING_FAILURE', 1, '# Provisioning falho\n1. Confirme pagamento.\n2. Não cobre novamente.\n3. Valide dados mínimos.\n4. Reprocesse com idempotência.\n5. Abra revisão manual se persistir.', 'ACTIVE'),
  ('a3000000-0000-4000-8000-000000000004', 'RESTORE_DRILL_FAILED', 'Restauração falhou', 'BACKUP_FAILURE', 1, '# Restauração falhou\n1. Bloqueie produção nova.\n2. Preserve artefatos.\n3. Revise checksum e versão.\n4. Repita em ambiente isolado.\n5. Exija nova aprovação BACKUP_RESTORE.', 'ACTIVE')
on conflict (id) do nothing;

commit;

reset search_path;
