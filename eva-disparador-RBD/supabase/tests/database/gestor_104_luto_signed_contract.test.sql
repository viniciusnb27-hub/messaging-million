-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/104_luto_signed_contract.test.sql
begin;
select plan(51);

-- ---------------------------------------------------------------------------
-- Estrutura, RLS e privilégios
-- ---------------------------------------------------------------------------

select has_table('gestor', 'contract_signature_evidences', 'tabela de evidências existe');
select ok(
  (select c.relrowsecurity from pg_class c where c.oid = 'gestor.contract_signature_evidences'::regclass),
  'RLS ativa nas evidências'
);
select policies_are(
  'gestor', 'contract_signature_evidences', array['contract_signature_evidences_read'],
  'evidências só têm política de leitura'
);
select table_privs_are(
  'gestor', 'contract_signature_evidences', 'authenticated', array['SELECT'],
  'authenticated só lê evidências; escrita só pelo comando'
);
select table_privs_are('gestor', 'contract_signature_evidences', 'anon', array[]::text[], 'anon sem acesso às evidências');
select table_privs_are(
  'gestor', 'contract_signature_evidences', 'service_role', array['INSERT', 'SELECT'],
  'nem o servidor altera ou apaga evidência'
);
select has_trigger('gestor', 'contract_signature_evidences', 'contract_signature_evidences_immutable', 'gatilho de imutabilidade existe');
select has_function('gestor', 'command_register_paper_signature', array['jsonb'], 'comando de registro existe');
select is_definer('gestor', 'command_register_paper_signature', array['jsonb'], 'comando roda como SECURITY DEFINER');
select ok(
  not has_function_privilege('anon', 'gestor.command_register_paper_signature(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.command_register_paper_signature(jsonb)', 'execute')
  and has_function_privilege('service_role', 'gestor.command_register_paper_signature(jsonb)', 'execute'),
  'só o servidor executa o comando (o SHA-256 vem do servidor)'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.org_profile_has_permission(uuid,uuid,text)', 'execute'),
  'checagem de permissão por pessoa não fica exposta à tela'
);
select is(
  (select public from storage.buckets where id = 'gestor-contract-documents'),
  false,
  'bucket contract-documents é privado'
);
select is(
  (select allowed_mime_types from storage.buckets where id = 'gestor-contract-documents'),
  array['application/pdf'],
  'bucket aceita só PDF'
);
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'storage' and tablename = 'objects'
     and policyname like 'contract_documents_%' and cmd in ('UPDATE', 'DELETE', 'ALL')),
  0,
  'bucket não permite sobrescrever nem apagar pela tela'
);
select is(
  (select count(*)::integer from gestor_private.contract_document_path_owner('x/../y/termo.pdf')),
  0,
  'caminho fora do padrão não identifica dono'
);
select is(
  (select count(*)::integer from gestor_private.contract_document_path_owner(
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.exe')),
  0,
  'extensão diferente de PDF não identifica dono'
);

-- ---------------------------------------------------------------------------
-- Dados fictícios (como postgres, sem RLS)
-- ---------------------------------------------------------------------------

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('00000000-0000-4000-8000-0000000000a1', 'Plano Teste A Ltda', 'Plano A', 'pgtap-plano-a'),
  ('00000000-0000-4000-8000-0000000000a2', 'Plano Teste B Ltda', 'Plano B', 'pgtap-plano-b'),
  ('00000000-0000-4000-8000-0000000000a3', 'Revenda Teste C Ltda', 'Revenda C', 'pgtap-revenda-c');

insert into auth.users (id, email) values
  ('00000000-0000-4000-8000-0000000000c1', 'gestor-a@example.test'),
  ('00000000-0000-4000-8000-0000000000c2', 'vendedor-a@example.test'),
  ('00000000-0000-4000-8000-0000000000c3', 'gestor-b@example.test'),
  ('00000000-0000-4000-8000-0000000000c4', 'gestor-c@example.test');
insert into gestor.profiles (id, full_name) values
  ('00000000-0000-4000-8000-0000000000c1', 'Gestora A'),
  ('00000000-0000-4000-8000-0000000000c2', 'Vendedor A'),
  ('00000000-0000-4000-8000-0000000000c3', 'Gestor B'),
  ('00000000-0000-4000-8000-0000000000c4', 'Gestor C')
on conflict (id) do update set full_name = excluded.full_name;

insert into gestor.roles (id, organization_id, code, name) values
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000a1', 'pgtap_manager', 'Gestão'),
  ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-4000-8000-0000000000a1', 'pgtap_seller', 'Vendedor'),
  ('00000000-0000-4000-8000-0000000000d3', '00000000-0000-4000-8000-0000000000a2', 'pgtap_manager', 'Gestão'),
  ('00000000-0000-4000-8000-0000000000d4', '00000000-0000-4000-8000-0000000000a3', 'pgtap_manager', 'Gestão');
-- O vendedor recebe as mesmas permissões do papel SELLER padrão: lê contratos, não administra.
insert into gestor.role_permissions (role_id, permission_id)
select r.role_id, p.id
from (values
  ('00000000-0000-4000-8000-0000000000d1'::uuid, 'contracts.read'),
  ('00000000-0000-4000-8000-0000000000d1'::uuid, 'contracts.write'),
  ('00000000-0000-4000-8000-0000000000d2'::uuid, 'customers.read'),
  ('00000000-0000-4000-8000-0000000000d2'::uuid, 'sales.write'),
  ('00000000-0000-4000-8000-0000000000d2'::uuid, 'contracts.read'),
  ('00000000-0000-4000-8000-0000000000d3'::uuid, 'contracts.read'),
  ('00000000-0000-4000-8000-0000000000d3'::uuid, 'contracts.write'),
  ('00000000-0000-4000-8000-0000000000d4'::uuid, 'contracts.read'),
  ('00000000-0000-4000-8000-0000000000d4'::uuid, 'contracts.write')
) as r(role_id, code)
join gestor.permissions p on p.code = r.code;

insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('00000000-0000-4000-8000-0000000000e1', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000c1'),
  ('00000000-0000-4000-8000-0000000000e2', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000c2'),
  ('00000000-0000-4000-8000-0000000000e3', '00000000-0000-4000-8000-0000000000a2', '00000000-0000-4000-8000-0000000000c3'),
  ('00000000-0000-4000-8000-0000000000e4', '00000000-0000-4000-8000-0000000000a3', '00000000-0000-4000-8000-0000000000c4');
insert into gestor.membership_roles (membership_id, role_id) values
  ('00000000-0000-4000-8000-0000000000e1', '00000000-0000-4000-8000-0000000000d1'),
  ('00000000-0000-4000-8000-0000000000e2', '00000000-0000-4000-8000-0000000000d2'),
  ('00000000-0000-4000-8000-0000000000e3', '00000000-0000-4000-8000-0000000000d3'),
  ('00000000-0000-4000-8000-0000000000e4', '00000000-0000-4000-8000-0000000000d4');

insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('00000000-0000-4000-8000-0000000000f1', '00000000-0000-4000-8000-0000000000a1', 'pgtap-plano-a', 'ACTIVE'),
  ('00000000-0000-4000-8000-0000000000f2', '00000000-0000-4000-8000-0000000000a2', 'pgtap-plano-b', 'ACTIVE'),
  ('00000000-0000-4000-8000-0000000000f3', '00000000-0000-4000-8000-0000000000a3', 'pgtap-revenda-c', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('00000000-0000-4000-8000-0000000000f1', '00000000-0000-4000-8000-0000000000a1', 'funeral_assistance', 'OVERRIDE'),
  ('00000000-0000-4000-8000-0000000000f1', '00000000-0000-4000-8000-0000000000a1', 'telemedicine', 'OVERRIDE'),
  ('00000000-0000-4000-8000-0000000000f2', '00000000-0000-4000-8000-0000000000a2', 'funeral_assistance', 'OVERRIDE'),
  ('00000000-0000-4000-8000-0000000000f3', '00000000-0000-4000-8000-0000000000a3', 'vehicle_sales', 'OVERRIDE');

insert into gestor.households (id, organization_id, display_name) values
  ('00000000-0000-4000-8000-0000000001a1', '00000000-0000-4000-8000-0000000000a1', 'Família Teste A'),
  ('00000000-0000-4000-8000-0000000001a2', '00000000-0000-4000-8000-0000000000a2', 'Família Teste B'),
  ('00000000-0000-4000-8000-0000000001a3', '00000000-0000-4000-8000-0000000000a3', 'Família Teste C');
insert into gestor.offers (id, organization_id, code, name, offer_type, effective_from, status) values
  ('00000000-0000-4000-8000-0000000001b1', '00000000-0000-4000-8000-0000000000a1', 'PGTAP-A', 'Oferta exemplo A', 'FUNERAL_ONLY', current_date, 'ACTIVE'),
  ('00000000-0000-4000-8000-0000000001b2', '00000000-0000-4000-8000-0000000000a2', 'PGTAP-B', 'Oferta exemplo B', 'FUNERAL_ONLY', current_date, 'ACTIVE'),
  ('00000000-0000-4000-8000-0000000001b3', '00000000-0000-4000-8000-0000000000a3', 'PGTAP-C', 'Oferta exemplo C', 'FUNERAL_ONLY', current_date, 'ACTIVE');
insert into gestor.orders (
  id, organization_id, household_id, offer_id, number, status, pricing_snapshot,
  total_first_cycle_cents, recurring_total_cents
) values
  ('00000000-0000-4000-8000-0000000002a1', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000001a1',
   '00000000-0000-4000-8000-0000000001b1', 'PGT-ORD-A1', 'AWAITING_SIGNATURE', '{"exemplo":true}', 0, 0),
  ('00000000-0000-4000-8000-0000000002a2', '00000000-0000-4000-8000-0000000000a2', '00000000-0000-4000-8000-0000000001a2',
   '00000000-0000-4000-8000-0000000001b2', 'PGT-ORD-B1', 'AWAITING_SIGNATURE', '{"exemplo":true}', 0, 0),
  ('00000000-0000-4000-8000-0000000002a3', '00000000-0000-4000-8000-0000000000a3', '00000000-0000-4000-8000-0000000001a3',
   '00000000-0000-4000-8000-0000000001b3', 'PGT-ORD-C1', 'AWAITING_SIGNATURE', '{"exemplo":true}', 0, 0);
insert into gestor.contracts (
  id, organization_id, order_id, household_id, number, contract_type, status,
  template_snapshot, product_snapshot, pricing_snapshot
) values
  ('00000000-0000-4000-8000-0000000003a1', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000002a1',
   '00000000-0000-4000-8000-0000000001a1', 'PGT-CTR-A1', 'FUNERAL', 'AWAITING_SIGNATURE', '{}', '{}', '{}'),
  ('00000000-0000-4000-8000-0000000003a2', '00000000-0000-4000-8000-0000000000a2', '00000000-0000-4000-8000-0000000002a2',
   '00000000-0000-4000-8000-0000000001a2', 'PGT-CTR-B1', 'FUNERAL', 'AWAITING_SIGNATURE', '{}', '{}', '{}'),
  ('00000000-0000-4000-8000-0000000003a3', '00000000-0000-4000-8000-0000000000a3', '00000000-0000-4000-8000-0000000002a3',
   '00000000-0000-4000-8000-0000000001a3', 'PGT-CTR-C1', 'FUNERAL', 'AWAITING_SIGNATURE', '{}', '{}', '{}');

-- No Supabase real authenticated tem acesso de tabela ao storage.objects e a
-- política decide; o banco local de teste não traz esse grant.
grant select, insert on storage.objects to authenticated;

-- PDFs fictícios já enviados ao bucket (o upload real passa pela política de INSERT).
insert into storage.objects (bucket_id, name, metadata) values
  ('gestor-contract-documents', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.pdf',
   '{"size":2048,"mimetype":"application/pdf"}'),
  ('gestor-contract-documents', '00000000-0000-4000-8000-0000000000a2/00000000-0000-4000-8000-0000000003a2/termo.pdf',
   '{"size":4096,"mimetype":"application/pdf"}'),
  ('gestor-contract-documents', '00000000-0000-4000-8000-0000000000a3/00000000-0000-4000-8000-0000000003a3/termo.pdf',
   '{"size":1024,"mimetype":"application/pdf"}');

-- ---------------------------------------------------------------------------
-- Comando como servidor (service_role), com a pessoa informada pela Edge Function
-- ---------------------------------------------------------------------------

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select throws_like(
  $$select gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'contractId', '00000000-0000-4000-8000-0000000003a1',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c2',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.pdf',
      'sha256', repeat('a', 64), 'byteSize', 2048))$$,
  '%permissão negada para registrar%',
  'vendedor (só contracts.read) não registra termo assinado'
);
select throws_like(
  $$select gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'contractId', '00000000-0000-4000-8000-0000000003a1',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c3',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.pdf',
      'sha256', repeat('a', 64), 'byteSize', 2048))$$,
  '%permissão negada para registrar%',
  'gestor de outra empresa não registra contrato da empresa A'
);
select throws_like(
  $$select gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a2',
      'contractId', '00000000-0000-4000-8000-0000000003a1',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c3',
      'objectPath', '00000000-0000-4000-8000-0000000000a2/00000000-0000-4000-8000-0000000003a1/termo.pdf',
      'sha256', repeat('a', 64), 'byteSize', 2048))$$,
  '%contrato não encontrado%',
  'trocar a empresa no pedido não alcança contrato de outra empresa'
);
select throws_like(
  $$select gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a3',
      'contractId', '00000000-0000-4000-8000-0000000003a3',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c4',
      'objectPath', '00000000-0000-4000-8000-0000000000a3/00000000-0000-4000-8000-0000000003a3/termo.pdf',
      'sha256', repeat('a', 64), 'byteSize', 1024))$$,
  '%módulo de planos não habilitado%',
  'empresa só de veículos não usa o registro de termo em papel'
);
select throws_like(
  $$select gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'contractId', '00000000-0000-4000-8000-0000000003a1',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c1',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.pdf',
      'sha256', 'nao-e-hash', 'byteSize', 2048))$$,
  '%SHA-256 inválido%',
  'código de integridade fora do formato é recusado'
);
select throws_like(
  $$select gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'contractId', '00000000-0000-4000-8000-0000000003a1',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c1',
      'objectPath', '00000000-0000-4000-8000-0000000000a2/00000000-0000-4000-8000-0000000003a2/termo.pdf',
      'sha256', repeat('a', 64), 'byteSize', 4096))$$,
  '%caminho do arquivo inválido%',
  'arquivo de outra empresa não serve de evidência'
);
select throws_like(
  $$select gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'contractId', '00000000-0000-4000-8000-0000000003a1',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c1',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/outro.pdf',
      'sha256', repeat('a', 64), 'byteSize', 2048))$$,
  '%arquivo não encontrado no armazenamento%',
  'sem PDF no bucket não há registro'
);
select throws_like(
  $$select gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'contractId', '00000000-0000-4000-8000-0000000003a1',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c1',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.pdf',
      'sha256', repeat('a', 64), 'byteSize', 9999))$$,
  '%tamanho informado diferente%',
  'tamanho diferente do arquivo guardado é recusado'
);
select throws_like(
  $$select gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'contractId', '00000000-0000-4000-8000-0000000003a1',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c1',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.pdf',
      'sha256', repeat('a', 64), 'byteSize', 2048,
      'signedAt', (now() + interval '2 days')::text))$$,
  '%futuro%',
  'data de assinatura no futuro é recusada'
);

select is(
  (select gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'contractId', '00000000-0000-4000-8000-0000000003a1',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c1',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.pdf',
      'sha256', repeat('ab', 32), 'byteSize', 2048, 'fileName', 'termo-assinado.pdf',
      'signedAt', '2026-10-16T14:00:00Z', 'requestId', 'pgtap-req-1'))->>'contractStatus'),
  'SIGNED',
  'registro do termo em papel devolve contrato SIGNED'
);

reset role;

select is(
  (select status from gestor.contracts where id = '00000000-0000-4000-8000-0000000003a1'),
  'SIGNED',
  'contrato fica SIGNED no banco'
);
select is(
  (select signed_at from gestor.contracts where id = '00000000-0000-4000-8000-0000000003a1'),
  '2026-10-16T14:00:00Z'::timestamptz,
  'contrato guarda a data da assinatura em papel'
);
select is(
  (select status from gestor.orders where id = '00000000-0000-4000-8000-0000000002a1'),
  'AWAITING_PAYMENT',
  'pedido passa a aguardar pagamento (caminho da ativação do plano)'
);
select is(
  (select provider || ':' || status from gestor.signature_envelopes
   where contract_id = '00000000-0000-4000-8000-0000000003a1'),
  'PAPER:SIGNED',
  'envelope do tipo papel fica SIGNED'
);
select is(
  (select count(*)::integer from gestor.signature_events e
   join gestor.signature_envelopes env on env.id = e.envelope_id
   where env.contract_id = '00000000-0000-4000-8000-0000000003a1' and e.event_type = 'ENVELOPE_SIGNED'),
  1,
  'evento de assinatura gravado pelo comando da base'
);
select is(
  (select row(signature_method, sha256, byte_size, registered_by, file_name)::text
   from gestor.contract_signature_evidences
   where contract_id = '00000000-0000-4000-8000-0000000003a1'),
  row('PAPEL_DIGITALIZADO', repeat('ab', 32), 2048::bigint,
      '00000000-0000-4000-8000-0000000000c1'::uuid, 'termo-assinado.pdf')::text,
  'evidência guarda forma, SHA-256, tamanho, quem registrou e arquivo'
);
select is(
  (select classification from gestor.uploaded_files
   where bucket = 'gestor-contract-documents'
     and object_path = '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.pdf'),
  'LEGAL_EVIDENCE',
  'arquivo entra no cadastro de arquivos como evidência legal'
);
select is(
  (select count(*)::integer from gestor.audit_logs
   where table_name = 'contracts' and record_id = '00000000-0000-4000-8000-0000000003a1'
     and source = 'SIGNATURE_REGISTER' and operation = 'STATE_TRANSITION'
     and actor_profile_id = '00000000-0000-4000-8000-0000000000c1'
     and request_id = 'pgtap-req-1'),
  1,
  'auditoria registra quem levou o contrato a SIGNED'
);
select is(
  (select count(*)::integer from gestor.integration_outbox
   where aggregate_id = '00000000-0000-4000-8000-0000000003a1' and event_type = 'contract.signed.v1'),
  1,
  'aviso contract.signed.v1 para a EVA entra na fila'
);

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(
  (select (gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'contractId', '00000000-0000-4000-8000-0000000003a1',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c1',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.pdf',
      'sha256', repeat('ab', 32), 'byteSize', 2048))->>'duplicate')::boolean),
  true,
  'repetir o mesmo registro não duplica'
);
select throws_like(
  $$select gestor.command_register_paper_signature(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'contractId', '00000000-0000-4000-8000-0000000003a1',
      'actorProfileId', '00000000-0000-4000-8000-0000000000c1',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.pdf',
      'sha256', repeat('cd', 32), 'byteSize', 2048))$$,
  '%já tem termo assinado%',
  'outro PDF para contrato já assinado é recusado'
);
select throws_ok(
  $$delete from gestor.contract_signature_evidences where contract_id = '00000000-0000-4000-8000-0000000003a1'$$,
  '42501', null,
  'servidor não apaga evidência'
);
select throws_ok(
  $$update gestor.contract_signature_evidences set sha256 = repeat('0', 64)$$,
  '42501', null,
  'servidor não altera evidência'
);
reset role;

select throws_like(
  $$delete from gestor.contract_signature_evidences where contract_id = '00000000-0000-4000-8000-0000000003a1'$$,
  '%immutable%',
  'nem o dono do banco apaga evidência (gatilho)'
);
select throws_like(
  $$update gestor.contract_signature_evidences set notes = 'alterado'$$,
  '%immutable%',
  'nem o dono do banco altera evidência (gatilho)'
);

-- ---------------------------------------------------------------------------
-- Leitura com RLS
-- ---------------------------------------------------------------------------

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000c2","role":"authenticated"}', true);
select is(
  (select count(*)::integer from gestor.contract_signature_evidences),
  1,
  'vendedor da empresa A lê a evidência da própria empresa'
);
select throws_ok(
  $$insert into storage.objects (bucket_id, name, metadata) values ('gestor-contract-documents',
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/vendedor.pdf',
    '{"size":1000,"mimetype":"application/pdf"}')$$,
  '42501', null,
  'vendedor não envia documento de contrato'
);

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000c3","role":"authenticated"}', true);
select is(
  (select count(*)::integer from gestor.contract_signature_evidences),
  0,
  'gestor da empresa B não lê evidência da empresa A'
);
select is(
  (select count(*)::integer from storage.objects where bucket_id = 'gestor-contract-documents'),
  1,
  'gestor da empresa B só enxerga o PDF da própria empresa no bucket'
);
select ok(
  not gestor_private.can_access_contract_document_object(
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/termo.pdf', 'read'),
  'gestor da empresa B não abre o PDF da empresa A'
);
select throws_ok(
  $$insert into storage.objects (bucket_id, name, metadata) values ('gestor-contract-documents',
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/intruso.pdf',
    '{"size":1000,"mimetype":"application/pdf"}')$$,
  '42501', null,
  'gestor da empresa B não envia arquivo na pasta da empresa A'
);
select throws_ok(
  $$insert into gestor.contract_signature_evidences (
      organization_id, contract_id, envelope_id, uploaded_file_id, object_path, file_name,
      byte_size, sha256, signed_at, registered_by)
    select organization_id, id, id, id,
      organization_id::text || '/' || id::text || '/x.pdf', 'x.pdf', 1, repeat('a', 64), now(),
      '00000000-0000-4000-8000-0000000000c3'
    from gestor.contracts where id = '00000000-0000-4000-8000-0000000003a2'$$,
  '42501', null,
  'tela não grava evidência direto na tabela'
);

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
select ok(
  gestor_private.can_access_contract_document_object(
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000003a1/novo.pdf', 'write'),
  'gestora da empresa A pode enviar PDF do próprio contrato'
);

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000c4","role":"authenticated"}', true);
select ok(
  not gestor_private.can_access_contract_document_object(
    '00000000-0000-4000-8000-0000000000a3/00000000-0000-4000-8000-0000000003a3/termo.pdf', 'read'),
  'empresa só de veículos não usa o bucket de contratos de planos'
);
reset role;

select is(
  (select status from gestor.contracts where id = '00000000-0000-4000-8000-0000000003a2'),
  'AWAITING_SIGNATURE',
  'contrato da empresa B segue intocado'
);

select * from finish();
rollback;
