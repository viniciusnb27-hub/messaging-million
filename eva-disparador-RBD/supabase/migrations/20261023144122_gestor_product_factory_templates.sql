-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200038_product_factory_templates.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Permissions required by the configurable product factory.
insert into gestor.permissions (code, description) values
  ('settings.write', 'Administrar configurações do tenant'),
  ('workflows.manage', 'Administrar workflows configuráveis'),
  ('notifications.manage', 'Administrar templates e filas de notificação'),
  ('documents.manage', 'Administrar modelos de documentos'),
  ('imports.manage', 'Administrar perfis e execuções de importação'),
  ('support.manage', 'Administrar diagnóstico e suporte do tenant'),
  ('billing.manage', 'Administrar acordos e cronogramas financeiros')
on conflict (code) do update set description = excluded.description;

insert into gestor.role_permissions (role_id, permission_id)
select r.id, p.id
from gestor.roles r
cross join gestor.permissions p
where r.code in ('OWNER','ADMIN','PLATFORM_OWNER','PLATFORM_ADMIN')
  and p.code in (
    'settings.write','workflows.manage','notifications.manage','documents.manage',
    'imports.manage','support.manage','billing.manage'
  )
on conflict do nothing;

-- Reusable field definitions. organization_id null means Yatta global template.
insert into gestor.custom_field_definitions (
  id, organization_id, vertical_template_code, entity_type, code, label,
  description, field_type, required, searchable, sensitive, validation, status
) values
  ('d1000000-0000-4000-8000-000000000001', null, 'CORE_V1', 'CUSTOMER_ACCOUNT', 'EXTERNAL_REFERENCE', 'Referência externa', 'Código do cliente no sistema legado.', 'TEXT', false, true, false, '{"maxLength":100}', 'ACTIVE'),
  ('d1000000-0000-4000-8000-000000000002', null, 'CORE_V1', 'CUSTOMER_ACCOUNT', 'PREFERRED_CONTACT_CHANNEL', 'Canal preferencial', 'Canal autorizado para mensagens operacionais.', 'SINGLE_SELECT', false, true, false, '{}', 'ACTIVE'),
  ('d1000000-0000-4000-8000-000000000003', null, 'CORE_V1', 'CUSTOMER_ACCOUNT', 'SERVICE_NOTES', 'Observações de atendimento', 'Informações operacionais não clínicas.', 'LONG_TEXT', false, false, false, '{"maxLength":3000}', 'ACTIVE'),
  ('d1000000-0000-4000-8000-000000000011', null, 'FUNERAL_TELEMEDICINE_V1', 'CONTRACT_PARTY', 'FAMILY_RELATIONSHIP_DETAIL', 'Detalhe do parentesco', 'Detalhe complementar quando o parentesco padrão não for suficiente.', 'TEXT', false, true, false, '{"maxLength":100}', 'ACTIVE'),
  ('d1000000-0000-4000-8000-000000000012', null, 'FUNERAL_TELEMEDICINE_V1', 'CONTRACT', 'PREFERRED_FUNERAL_LOCATION', 'Local preferencial de atendimento', 'Preferência operacional, sem criar garantia fora do contrato.', 'TEXT', false, false, false, '{"maxLength":300}', 'ACTIVE'),
  ('d1000000-0000-4000-8000-000000000013', null, 'FUNERAL_TELEMEDICINE_V1', 'SUBSCRIPTION_MEMBER', 'TELEMEDICINE_ACCESS_EMAIL', 'E-mail de acesso à telemedicina', 'E-mail utilizado apenas para provisioning e primeiro acesso.', 'EMAIL', false, true, true, '{}', 'ACTIVE'),
  ('d1000000-0000-4000-8000-000000000021', null, 'ASSET_RECEIVABLES_V1', 'VEHICLE', 'VEHICLE_ORIGIN', 'Origem do veículo', 'Origem comercial ou documental do ativo.', 'TEXT', false, true, false, '{"maxLength":150}', 'ACTIVE'),
  ('d1000000-0000-4000-8000-000000000022', null, 'ASSET_RECEIVABLES_V1', 'VEHICLE_RENTAL', 'DRIVER_PLATFORM', 'Plataforma do motorista', 'Aplicativo principal utilizado pelo motorista.', 'SINGLE_SELECT', false, true, false, '{}', 'ACTIVE'),
  ('d1000000-0000-4000-8000-000000000023', null, 'ASSET_RECEIVABLES_V1', 'PROPERTY', 'PROPERTY_MANAGEMENT_NOTES', 'Observações de gestão', 'Informações operacionais sobre o imóvel.', 'LONG_TEXT', false, false, false, '{"maxLength":3000}', 'ACTIVE'),
  ('d1000000-0000-4000-8000-000000000024', null, 'ASSET_RECEIVABLES_V1', 'PROPERTY_LEASE', 'RENT_ADJUSTMENT_INDEX', 'Índice de reajuste', 'Índice contratual aplicável ao aluguel.', 'SINGLE_SELECT', false, true, false, '{}', 'ACTIVE')
on conflict do nothing;

insert into gestor.custom_field_options (id, field_definition_id, value, label, sort_order) values
  ('d1100000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000002','WHATSAPP','WhatsApp',1),
  ('d1100000-0000-4000-8000-000000000002','d1000000-0000-4000-8000-000000000002','EMAIL','E-mail',2),
  ('d1100000-0000-4000-8000-000000000003','d1000000-0000-4000-8000-000000000002','SMS','SMS',3),
  ('d1100000-0000-4000-8000-000000000011','d1000000-0000-4000-8000-000000000022','UBER','Uber',1),
  ('d1100000-0000-4000-8000-000000000012','d1000000-0000-4000-8000-000000000022','99','99',2),
  ('d1100000-0000-4000-8000-000000000013','d1000000-0000-4000-8000-000000000022','OTHER','Outra',3),
  ('d1100000-0000-4000-8000-000000000021','d1000000-0000-4000-8000-000000000024','IPCA','IPCA',1),
  ('d1100000-0000-4000-8000-000000000022','d1000000-0000-4000-8000-000000000024','IGPM','IGP-M',2),
  ('d1100000-0000-4000-8000-000000000023','d1000000-0000-4000-8000-000000000024','FIXED','Percentual fixo',3),
  ('d1100000-0000-4000-8000-000000000024','d1000000-0000-4000-8000-000000000024','OTHER','Outro',4)
on conflict do nothing;

-- Form templates.
insert into gestor.form_definitions (
  id, organization_id, vertical_template_code, code, name, entity_type, purpose, status
) values
  ('d2000000-0000-4000-8000-000000000001',null,'CORE_V1','CUSTOMER_MASTER','Cadastro complementar do cliente','CUSTOMER_ACCOUNT','BACKOFFICE','ACTIVE'),
  ('d2000000-0000-4000-8000-000000000011',null,'FUNERAL_TELEMEDICINE_V1','FUNERAL_ONBOARDING_COMPLEMENT','Complemento do plano funerário','CONTRACT','PUBLIC','ACTIVE'),
  ('d2000000-0000-4000-8000-000000000021',null,'ASSET_RECEIVABLES_V1','VEHICLE_MASTER_COMPLEMENT','Complemento do veículo','VEHICLE','BACKOFFICE','ACTIVE'),
  ('d2000000-0000-4000-8000-000000000022',null,'ASSET_RECEIVABLES_V1','PROPERTY_MASTER_COMPLEMENT','Complemento do imóvel','PROPERTY','BACKOFFICE','ACTIVE'),
  ('d2000000-0000-4000-8000-000000000023',null,'ASSET_RECEIVABLES_V1','DRIVER_RENTAL_COMPLEMENT','Complemento da locação para motorista','VEHICLE_RENTAL','BACKOFFICE','ACTIVE')
on conflict do nothing;

insert into gestor.form_versions (
  id, form_definition_id, version, status, schema_snapshot, checksum, effective_from, approved_at
) values
  ('d2100000-0000-4000-8000-000000000001','d2000000-0000-4000-8000-000000000001',1,'ACTIVE','{"version":1,"template":"CORE_V1"}','core-customer-v1',timezone('utc',now()),timezone('utc',now())),
  ('d2100000-0000-4000-8000-000000000011','d2000000-0000-4000-8000-000000000011',1,'ACTIVE','{"version":1,"template":"FUNERAL_TELEMEDICINE_V1"}','funeral-onboarding-v1',timezone('utc',now()),timezone('utc',now())),
  ('d2100000-0000-4000-8000-000000000021','d2000000-0000-4000-8000-000000000021',1,'ACTIVE','{"version":1,"template":"ASSET_RECEIVABLES_V1"}','vehicle-master-v1',timezone('utc',now()),timezone('utc',now())),
  ('d2100000-0000-4000-8000-000000000022','d2000000-0000-4000-8000-000000000022',1,'ACTIVE','{"version":1,"template":"ASSET_RECEIVABLES_V1"}','property-master-v1',timezone('utc',now()),timezone('utc',now())),
  ('d2100000-0000-4000-8000-000000000023','d2000000-0000-4000-8000-000000000023',1,'ACTIVE','{"version":1,"template":"ASSET_RECEIVABLES_V1"}','driver-rental-v1',timezone('utc',now()),timezone('utc',now()))
on conflict do nothing;

insert into gestor.form_sections (id, form_version_id, code, title, sort_order) values
  ('d2200000-0000-4000-8000-000000000001','d2100000-0000-4000-8000-000000000001','CONTACT','Preferências e referência',1),
  ('d2200000-0000-4000-8000-000000000011','d2100000-0000-4000-8000-000000000011','FUNERAL','Informações complementares',1),
  ('d2200000-0000-4000-8000-000000000021','d2100000-0000-4000-8000-000000000021','VEHICLE','Origem do veículo',1),
  ('d2200000-0000-4000-8000-000000000022','d2100000-0000-4000-8000-000000000022','PROPERTY','Gestão do imóvel',1),
  ('d2200000-0000-4000-8000-000000000023','d2100000-0000-4000-8000-000000000023','DRIVER','Operação do motorista',1)
on conflict do nothing;

insert into gestor.form_fields (
  id, form_section_id, field_definition_id, required_override, width, sort_order
) values
  ('d2300000-0000-4000-8000-000000000001','d2200000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000001',false,6,1),
  ('d2300000-0000-4000-8000-000000000002','d2200000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000002',false,6,2),
  ('d2300000-0000-4000-8000-000000000003','d2200000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000003',false,12,3),
  ('d2300000-0000-4000-8000-000000000011','d2200000-0000-4000-8000-000000000011','d1000000-0000-4000-8000-000000000012',false,12,1),
  ('d2300000-0000-4000-8000-000000000012','d2200000-0000-4000-8000-000000000011','d1000000-0000-4000-8000-000000000013',false,6,2),
  ('d2300000-0000-4000-8000-000000000021','d2200000-0000-4000-8000-000000000021','d1000000-0000-4000-8000-000000000021',false,12,1),
  ('d2300000-0000-4000-8000-000000000022','d2200000-0000-4000-8000-000000000022','d1000000-0000-4000-8000-000000000023',false,12,1),
  ('d2300000-0000-4000-8000-000000000023','d2200000-0000-4000-8000-000000000023','d1000000-0000-4000-8000-000000000022',true,6,1)
on conflict do nothing;

-- Global workflow templates used by the product factory.
insert into gestor.workflow_definitions (
  id, organization_id, vertical_template_code, code, name, entity_type, status
) values
  ('e1000000-0000-4000-8000-000000000001',null,'FUNERAL_TELEMEDICINE_V1','FUNERAL_ACTIVATION','Ativação de plano funerário','SUBSCRIPTION','ACTIVE'),
  ('e1000000-0000-4000-8000-000000000002',null,'ASSET_RECEIVABLES_V1','VEHICLE_SALE_ACTIVATION','Venda parcelada de veículo','ASSET_AGREEMENT','ACTIVE'),
  ('e1000000-0000-4000-8000-000000000003',null,'ASSET_RECEIVABLES_V1','PROPERTY_LEASE_ACTIVATION','Locação de imóvel','ASSET_AGREEMENT','ACTIVE'),
  ('e1000000-0000-4000-8000-000000000004',null,'ASSET_RECEIVABLES_V1','VEHICLE_RENTAL_ACTIVATION','Locação de veículo','ASSET_AGREEMENT','ACTIVE'),
  ('e1000000-0000-4000-8000-000000000005',null,'CORE_V1','DELINQUENCY_COLLECTION','Cobrança e recuperação','BILLING_AGREEMENT','ACTIVE')
on conflict do nothing;

insert into gestor.workflow_versions (
  id, workflow_definition_id, version, initial_state_code, status,
  definition_snapshot, checksum, approved_at
) values
  ('e1100000-0000-4000-8000-000000000001','e1000000-0000-4000-8000-000000000001',1,'DRAFT','ACTIVE','{"requires":["customer_complete","contract_signed","first_payment_confirmed"]}','funeral-activation-v1',timezone('utc',now())),
  ('e1100000-0000-4000-8000-000000000002','e1000000-0000-4000-8000-000000000002',1,'DRAFT','ACTIVE','{"requires":["customer_complete","vehicle_reserved","contract_signed","down_payment_confirmed"]}','vehicle-sale-v1',timezone('utc',now())),
  ('e1100000-0000-4000-8000-000000000003','e1000000-0000-4000-8000-000000000003',1,'DRAFT','ACTIVE','{"requires":["customer_complete","property_available","contract_signed","guarantee_confirmed"]}','property-lease-v1',timezone('utc',now())),
  ('e1100000-0000-4000-8000-000000000004','e1000000-0000-4000-8000-000000000004',1,'DRAFT','ACTIVE','{"requires":["driver_approved","vehicle_available","contract_signed","deposit_confirmed"]}','vehicle-rental-v1',timezone('utc',now())),
  ('e1100000-0000-4000-8000-000000000005','e1000000-0000-4000-8000-000000000005',1,'CURRENT','ACTIVE','{"policy":"tenant_configured"}','delinquency-v1',timezone('utc',now()))
on conflict do nothing;

insert into gestor.workflow_states (id, workflow_version_id, code, name, terminal, sort_order) values
  ('e1200000-0000-4000-8000-000000000001','e1100000-0000-4000-8000-000000000001','DRAFT','Rascunho',false,1),
  ('e1200000-0000-4000-8000-000000000002','e1100000-0000-4000-8000-000000000001','AWAITING_SIGNATURE','Aguardando assinatura',false,2),
  ('e1200000-0000-4000-8000-000000000003','e1100000-0000-4000-8000-000000000001','AWAITING_PAYMENT','Aguardando pagamento',false,3),
  ('e1200000-0000-4000-8000-000000000004','e1100000-0000-4000-8000-000000000001','WAITING_CARENCY','Em carência',false,4),
  ('e1200000-0000-4000-8000-000000000005','e1100000-0000-4000-8000-000000000001','ACTIVE','Ativo',true,5),
  ('e1200000-0000-4000-8000-000000000011','e1100000-0000-4000-8000-000000000002','DRAFT','Rascunho',false,1),
  ('e1200000-0000-4000-8000-000000000012','e1100000-0000-4000-8000-000000000002','RESERVED','Veículo reservado',false,2),
  ('e1200000-0000-4000-8000-000000000013','e1100000-0000-4000-8000-000000000002','AWAITING_SIGNATURE','Aguardando assinatura',false,3),
  ('e1200000-0000-4000-8000-000000000014','e1100000-0000-4000-8000-000000000002','AWAITING_DOWN_PAYMENT','Aguardando entrada',false,4),
  ('e1200000-0000-4000-8000-000000000015','e1100000-0000-4000-8000-000000000002','ACTIVE','Venda ativa',true,5),
  ('e1200000-0000-4000-8000-000000000021','e1100000-0000-4000-8000-000000000003','DRAFT','Rascunho',false,1),
  ('e1200000-0000-4000-8000-000000000022','e1100000-0000-4000-8000-000000000003','AWAITING_SIGNATURE','Aguardando assinatura',false,2),
  ('e1200000-0000-4000-8000-000000000023','e1100000-0000-4000-8000-000000000003','ACTIVE','Locação ativa',true,3),
  ('e1200000-0000-4000-8000-000000000031','e1100000-0000-4000-8000-000000000004','DRAFT','Rascunho',false,1),
  ('e1200000-0000-4000-8000-000000000032','e1100000-0000-4000-8000-000000000004','AWAITING_SIGNATURE','Aguardando assinatura',false,2),
  ('e1200000-0000-4000-8000-000000000033','e1100000-0000-4000-8000-000000000004','ACTIVE','Locação ativa',true,3),
  ('e1200000-0000-4000-8000-000000000041','e1100000-0000-4000-8000-000000000005','CURRENT','Em dia',false,1),
  ('e1200000-0000-4000-8000-000000000042','e1100000-0000-4000-8000-000000000005','DUE_SOON','Vencimento próximo',false,2),
  ('e1200000-0000-4000-8000-000000000043','e1100000-0000-4000-8000-000000000005','OVERDUE','Em atraso',false,3),
  ('e1200000-0000-4000-8000-000000000044','e1100000-0000-4000-8000-000000000005','COLLECTION','Em cobrança',false,4),
  ('e1200000-0000-4000-8000-000000000045','e1100000-0000-4000-8000-000000000005','SUSPENDED','Suspenso',false,5),
  ('e1200000-0000-4000-8000-000000000046','e1100000-0000-4000-8000-000000000005','RESOLVED','Regularizado',true,6)
on conflict do nothing;

insert into gestor.workflow_transitions (
  id, workflow_version_id, code, name, from_state_code, to_state_code,
  allowed_role_codes, requirements, sort_order
) values
  ('e1300000-0000-4000-8000-000000000001','e1100000-0000-4000-8000-000000000001','REQUEST_SIGNATURE','Solicitar assinatura','DRAFT','AWAITING_SIGNATURE',array['OWNER','ADMIN','SELLER'], '[{"code":"customer_complete"}]',1),
  ('e1300000-0000-4000-8000-000000000002','e1100000-0000-4000-8000-000000000001','CONFIRM_SIGNATURE','Confirmar assinatura','AWAITING_SIGNATURE','AWAITING_PAYMENT',array['SYSTEM'], '[{"code":"contract_signed"}]',2),
  ('e1300000-0000-4000-8000-000000000003','e1100000-0000-4000-8000-000000000001','CONFIRM_PAYMENT','Confirmar pagamento','AWAITING_PAYMENT','WAITING_CARENCY',array['SYSTEM'], '[{"code":"first_payment_confirmed"}]',3),
  ('e1300000-0000-4000-8000-000000000004','e1100000-0000-4000-8000-000000000001','END_CARENCY','Encerrar carência','WAITING_CARENCY','ACTIVE',array['SYSTEM'], '[{"code":"waiting_period_finished"}]',4),
  ('e1300000-0000-4000-8000-000000000011','e1100000-0000-4000-8000-000000000002','RESERVE','Reservar veículo','DRAFT','RESERVED',array['OWNER','ADMIN','SELLER'], '[{"code":"vehicle_available"}]',1),
  ('e1300000-0000-4000-8000-000000000012','e1100000-0000-4000-8000-000000000002','REQUEST_SIGNATURE','Solicitar assinatura','RESERVED','AWAITING_SIGNATURE',array['OWNER','ADMIN','SELLER'], '[{"code":"customer_complete"}]',2),
  ('e1300000-0000-4000-8000-000000000013','e1100000-0000-4000-8000-000000000002','CONFIRM_SIGNATURE','Confirmar assinatura','AWAITING_SIGNATURE','AWAITING_DOWN_PAYMENT',array['SYSTEM'], '[{"code":"contract_signed"}]',3),
  ('e1300000-0000-4000-8000-000000000014','e1100000-0000-4000-8000-000000000002','CONFIRM_DOWN_PAYMENT','Ativar venda','AWAITING_DOWN_PAYMENT','ACTIVE',array['SYSTEM'], '[{"code":"down_payment_confirmed"}]',4),
  ('e1300000-0000-4000-8000-000000000021','e1100000-0000-4000-8000-000000000003','REQUEST_SIGNATURE','Solicitar assinatura','DRAFT','AWAITING_SIGNATURE',array['OWNER','ADMIN'], '[{"code":"property_available"}]',1),
  ('e1300000-0000-4000-8000-000000000022','e1100000-0000-4000-8000-000000000003','ACTIVATE','Ativar locação','AWAITING_SIGNATURE','ACTIVE',array['SYSTEM'], '[{"code":"contract_signed"},{"code":"guarantee_confirmed"}]',2),
  ('e1300000-0000-4000-8000-000000000031','e1100000-0000-4000-8000-000000000004','REQUEST_SIGNATURE','Solicitar assinatura','DRAFT','AWAITING_SIGNATURE',array['OWNER','ADMIN'], '[{"code":"driver_approved"},{"code":"vehicle_available"}]',1),
  ('e1300000-0000-4000-8000-000000000032','e1100000-0000-4000-8000-000000000004','ACTIVATE','Ativar locação','AWAITING_SIGNATURE','ACTIVE',array['SYSTEM'], '[{"code":"contract_signed"},{"code":"deposit_confirmed"}]',2),
  ('e1300000-0000-4000-8000-000000000041','e1100000-0000-4000-8000-000000000005','DUE_SOON','Iniciar lembretes','CURRENT','DUE_SOON',array['SYSTEM'], '[]',1),
  ('e1300000-0000-4000-8000-000000000042','e1100000-0000-4000-8000-000000000005','MARK_OVERDUE','Marcar atraso','DUE_SOON','OVERDUE',array['SYSTEM'], '[]',2),
  ('e1300000-0000-4000-8000-000000000043','e1100000-0000-4000-8000-000000000005','START_COLLECTION','Iniciar cobrança','OVERDUE','COLLECTION',array['SYSTEM','FINANCE'], '[]',3),
  ('e1300000-0000-4000-8000-000000000044','e1100000-0000-4000-8000-000000000005','SUSPEND','Suspender benefício/acordo','COLLECTION','SUSPENDED',array['SYSTEM','FINANCE'], '[]',4),
  ('e1300000-0000-4000-8000-000000000045','e1100000-0000-4000-8000-000000000005','RESOLVE_OVERDUE','Regularizar','OVERDUE','RESOLVED',array['SYSTEM','FINANCE'], '[{"code":"balance_settled"}]',5),
  ('e1300000-0000-4000-8000-000000000046','e1100000-0000-4000-8000-000000000005','RESOLVE_COLLECTION','Regularizar','COLLECTION','RESOLVED',array['SYSTEM','FINANCE'], '[{"code":"balance_settled"}]',6),
  ('e1300000-0000-4000-8000-000000000047','e1100000-0000-4000-8000-000000000005','RESOLVE_SUSPENSION','Reativar','SUSPENDED','RESOLVED',array['SYSTEM','FINANCE'], '[{"code":"balance_settled"}]',7)
on conflict do nothing;

insert into gestor.workflow_transition_actions (
  id, workflow_transition_id, code, action_type, configuration, sort_order
) values
  ('e1400000-0000-4000-8000-000000000001','e1300000-0000-4000-8000-000000000001','SIGNATURE_REQUEST','CALL_INTEGRATION','{"provider":"SIGNATURE","operation":"CREATE_ENVELOPE"}',1),
  ('e1400000-0000-4000-8000-000000000002','e1300000-0000-4000-8000-000000000003','CREATE_RECEIVABLES','CREATE_RECEIVABLES','{"mode":"FROM_BILLING_AGREEMENT"}',1),
  ('e1400000-0000-4000-8000-000000000003','e1300000-0000-4000-8000-000000000004','ACTIVATE_PLAN','ACTIVATE_AGREEMENT','{"product":"FUNERAL"}',1),
  ('e1400000-0000-4000-8000-000000000004','e1300000-0000-4000-8000-000000000004','PROVISION_TELEMEDICINE','PROVISION_BENEFIT','{"provider":"MOBIMEDICAL","whenContracted":true}',2),
  ('e1400000-0000-4000-8000-000000000011','e1300000-0000-4000-8000-000000000014','ACTIVATE_SALE','ACTIVATE_AGREEMENT','{"agreementType":"VEHICLE_SALE"}',1),
  ('e1400000-0000-4000-8000-000000000012','e1300000-0000-4000-8000-000000000014','CREATE_INSTALLMENTS','CREATE_RECEIVABLES','{"mode":"FIXED_INSTALLMENTS"}',2),
  ('e1400000-0000-4000-8000-000000000013','e1300000-0000-4000-8000-000000000014','EMIT_ACTIVATED','EMIT_EVENT','{"eventType":"asset.vehicle_sale.activated.v1"}',3),
  ('e1400000-0000-4000-8000-000000000021','e1300000-0000-4000-8000-000000000022','ACTIVATE_PROPERTY_LEASE','ACTIVATE_AGREEMENT','{"agreementType":"PROPERTY_LEASE"}',1),
  ('e1400000-0000-4000-8000-000000000022','e1300000-0000-4000-8000-000000000022','CREATE_RENT_SCHEDULE','CREATE_RECEIVABLES','{"mode":"RECURRING"}',2),
  ('e1400000-0000-4000-8000-000000000031','e1300000-0000-4000-8000-000000000032','ACTIVATE_VEHICLE_RENTAL','ACTIVATE_AGREEMENT','{"agreementType":"VEHICLE_RENTAL"}',1),
  ('e1400000-0000-4000-8000-000000000032','e1300000-0000-4000-8000-000000000032','CREATE_RENT_SCHEDULE','CREATE_RECEIVABLES','{"mode":"RECURRING"}',2),
  ('e1400000-0000-4000-8000-000000000041','e1300000-0000-4000-8000-000000000041','REMINDER','QUEUE_NOTIFICATION','{"templateCode":"PAYMENT_DUE_SOON"}',1),
  ('e1400000-0000-4000-8000-000000000042','e1300000-0000-4000-8000-000000000042','OVERDUE_NOTICE','QUEUE_NOTIFICATION','{"templateCode":"PAYMENT_OVERDUE"}',1),
  ('e1400000-0000-4000-8000-000000000043','e1300000-0000-4000-8000-000000000043','COLLECTION_TASK','CREATE_TASK','{"taskType":"COLLECTION"}',1),
  ('e1400000-0000-4000-8000-000000000044','e1300000-0000-4000-8000-000000000044','SUSPEND_AGREEMENT','SUSPEND_AGREEMENT','{}',1),
  ('e1400000-0000-4000-8000-000000000045','e1300000-0000-4000-8000-000000000047','ACTIVATE_AGREEMENT','ACTIVATE_AGREEMENT','{}',1)
on conflict do nothing;

commit;

reset search_path;
