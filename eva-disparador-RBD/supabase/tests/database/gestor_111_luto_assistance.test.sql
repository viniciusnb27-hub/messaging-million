-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/111_luto_assistance.test.sql
-- L27: assistência funeral (acionamento quando ocorre um óbito).
--
-- Prova que:
--   * só beneficiário de plano funeral da própria empresa tem atendimento aberto;
--   * o direito é conferido por benefício (assinatura, carência e pagamento) e o
--     motivo da negativa sai em português;
--   * só quem tem assistance.exception autoriza exceção, com justificativa, e
--     fica registrado quem autorizou;
--   * etapas, prestadores, documentos e encerramento passam pelos comandos;
--   * vendedor não vê dados de óbito; empresa sem o módulo (veículos) não usa nada;
--   * a causa da morte nunca é gravada e a auditoria não leva local nem telefone.
--
-- Dados fictícios. Roda como postgres; papel e JWT simulados com "set local role"
-- e request.jwt.claims.
begin;
set local timezone to 'UTC';
select plan(89);

-- ---------------------------------------------------------------------------
-- Auxiliares (temporários)
-- ---------------------------------------------------------------------------
create or replace function pg_temp.visible(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute format('select count(*)::integer from (%s) s', q) into v;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;

create or replace function pg_temp.affected(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute q;
  get diagnostics v = row_count;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;
grant execute on function pg_temp.visible(text), pg_temp.affected(text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------
select has_table('gestor', 'assistance_request_benefits', 'tabela de benefícios do atendimento existe');
select has_table('gestor', 'assistance_request_steps', 'tabela de etapas do atendimento existe');
select has_table('gestor', 'assistance_request_documents', 'tabela de documentos do atendimento existe');
select has_table('gestor', 'assistance_step_templates', 'tabela de modelo de etapas existe');
select has_table('gestor', 'assistance_providers', 'tabela de prestadores existe');
select has_table('gestor', 'assistance_settings', 'tabela de configuração existe');
select is(
  (select count(*)::integer from pg_class c
   where c.oid in (
     'gestor.assistance_requests'::regclass, 'gestor.assistance_request_benefits'::regclass,
     'gestor.assistance_request_steps'::regclass, 'gestor.assistance_request_documents'::regclass,
     'gestor.assistance_step_templates'::regclass, 'gestor.assistance_providers'::regclass,
     'gestor.assistance_settings'::regclass)
     and c.relrowsecurity),
  7,
  'RLS ativa nas 7 tabelas da assistência'
);
select policies_are(
  'gestor', 'assistance_requests', array['assistance_requests_assistance_read'],
  'atendimento só tem a política de leitura por permissão de assistência'
);
select table_privs_are('gestor', 'assistance_requests', 'authenticated', array['SELECT'],
  'tela só lê o atendimento; escrita só pelos comandos');
select table_privs_are('gestor', 'assistance_request_benefits', 'authenticated', array['SELECT'],
  'tela só lê a conferência do direito');
select table_privs_are('gestor', 'assistance_requests', 'anon', array[]::text[], 'visitante sem acesso ao atendimento');
select table_privs_are('gestor', 'assistance_request_documents', 'service_role', array['INSERT', 'SELECT'],
  'nem o servidor altera ou apaga documento do atendimento');
select is(
  (select count(*)::integer from information_schema.columns
   where table_schema = 'gestor'
     and table_name like 'assistance%'
     and (column_name ilike '%caus%' or column_name ilike '%mortis%' or column_name ilike 'cid%')),
  0,
  'nenhuma coluna para causa da morte'
);
select ok(
  gestor_private.assistance_mentions_cause_of_death('Causa da morte: exemplo')
  and gestor_private.assistance_mentions_cause_of_death('causa mortis exemplo')
  and gestor_private.assistance_mentions_cause_of_death('CID 10 X00')
  and not gestor_private.assistance_mentions_cause_of_death('Hospital Teste, quarto 12')
  and not gestor_private.assistance_mentions_cause_of_death('Cidade Teste'),
  'detector de causa da morte pega os termos e deixa local e cidade passarem'
);
select is((select public from storage.buckets where id = 'gestor-assistance-documents'), false,
  'bucket assistance-documents é privado');
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'storage' and tablename = 'objects'
     and policyname like 'assistance_documents_%' and cmd in ('UPDATE', 'DELETE', 'ALL')),
  0,
  'bucket da assistência não permite sobrescrever nem apagar'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_open_assistance_request(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.query_assistance_request(jsonb)', 'execute')
  and has_function_privilege('authenticated', 'gestor.command_open_assistance_request(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.assistance_evaluate(uuid)', 'execute'),
  'visitante não executa os comandos; a conferência interna não fica exposta'
);
select is_definer('gestor', 'command_open_assistance_request', array['jsonb'], 'abertura roda como SECURITY DEFINER');

-- ---------------------------------------------------------------------------
-- Empresas, papéis e equipe (como postgres)
-- ---------------------------------------------------------------------------
-- A: plano funeral (11100000-...-0a). C: só veículos (11100000-...-0c).
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('11100000-0000-4000-8000-00000000000a', 'Plano Teste 111 Ltda', 'Plano 111', 'pgtap-111-plano', 'America/Sao_Paulo'),
  ('11100000-0000-4000-8000-00000000000c', 'Revenda Teste 111 Ltda', 'Revenda 111', 'pgtap-111-revenda', 'America/Sao_Paulo');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('11100000-0000-4000-8000-0000000000fa', '11100000-0000-4000-8000-00000000000a', 'pgtap-111-plano', 'ACTIVE'),
  ('11100000-0000-4000-8000-0000000000fc', '11100000-0000-4000-8000-00000000000c', 'pgtap-111-revenda', 'ACTIVE');

do $$
begin
  perform gestor_private.apply_default_tenant_roles('11100000-0000-4000-8000-00000000000a');
  perform gestor_private.apply_default_tenant_roles('11100000-0000-4000-8000-00000000000c');
  perform gestor_private.apply_funeral_telemedicine_template('11100000-0000-4000-8000-00000000000a');
end $$;

-- O módulo liga os padrões da assistência (etapas provisórias e configuração).
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('11100000-0000-4000-8000-0000000000fa', '11100000-0000-4000-8000-00000000000a', 'funeral_assistance', 'OVERRIDE'),
  ('11100000-0000-4000-8000-0000000000fc', '11100000-0000-4000-8000-00000000000c', 'vehicle_sales', 'OVERRIDE');

select is(
  (select count(*)::integer from gestor.assistance_step_templates
   where organization_id = '11100000-0000-4000-8000-00000000000a' and pending_client),
  5,
  'empresa com o módulo ganha 5 etapas provisórias marcadas como pendentes do cliente'
);
select is(
  (select count(*)::integer from gestor.assistance_step_templates
   where organization_id = '11100000-0000-4000-8000-00000000000c')
  + (select count(*)::integer from gestor.assistance_settings
   where organization_id = '11100000-0000-4000-8000-00000000000c'),
  0,
  'empresa de veículos não ganha etapas nem configuração de assistência'
);
select ok(
  (select pending_client and overdue_tolerance_days is null from gestor.assistance_settings
   where organization_id = '11100000-0000-4000-8000-00000000000a'),
  'tolerância de atraso começa sem valor e pendente do cliente'
);

insert into auth.users (id, email) values
  ('11100000-0000-4000-8000-000000000101', 'dono.111@example.test'),
  ('11100000-0000-4000-8000-000000000102', 'atendente.111@example.test'),
  ('11100000-0000-4000-8000-000000000103', 'vendedor.111@example.test'),
  ('11100000-0000-4000-8000-000000000201', 'dono.revenda.111@example.test');
insert into gestor.profiles (id, full_name) values
  ('11100000-0000-4000-8000-000000000101', 'Dono Teste'),
  ('11100000-0000-4000-8000-000000000102', 'Atendente Teste'),
  ('11100000-0000-4000-8000-000000000103', 'Vendedor Teste'),
  ('11100000-0000-4000-8000-000000000201', 'Dono Revenda Teste')
on conflict (id) do update set full_name = excluded.full_name;

insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('11100000-0000-4000-8000-0000000001e1', '11100000-0000-4000-8000-00000000000a', '11100000-0000-4000-8000-000000000101'),
  ('11100000-0000-4000-8000-0000000001e2', '11100000-0000-4000-8000-00000000000a', '11100000-0000-4000-8000-000000000102'),
  ('11100000-0000-4000-8000-0000000001e3', '11100000-0000-4000-8000-00000000000a', '11100000-0000-4000-8000-000000000103'),
  ('11100000-0000-4000-8000-0000000002e1', '11100000-0000-4000-8000-00000000000c', '11100000-0000-4000-8000-000000000201')
on conflict do nothing;
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('11100000-0000-4000-8000-0000000001e1'::uuid, '11100000-0000-4000-8000-00000000000a'::uuid, 'OWNER'),
  ('11100000-0000-4000-8000-0000000001e2'::uuid, '11100000-0000-4000-8000-00000000000a'::uuid, 'SERVICE'),
  ('11100000-0000-4000-8000-0000000001e3'::uuid, '11100000-0000-4000-8000-00000000000a'::uuid, 'SELLER'),
  ('11100000-0000-4000-8000-0000000002e1'::uuid, '11100000-0000-4000-8000-00000000000c'::uuid, 'OWNER')
) as v(membership_id, org_id, role_code)
join gestor.organization_memberships m on m.id = v.membership_id
join gestor.roles r on r.organization_id = v.org_id and r.code = v.role_code
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Planos fictícios (como postgres)
-- ---------------------------------------------------------------------------
-- Cria família, pessoa, pedido, contrato, assinatura FUNERAL, beneficiário e
-- coberturas. A carência de cada benefício é hoje + dias informados.
create or replace function pg_temp.make_plan(
  tag text, person_name text, sub_status text, assistance_days integer, transfer_days integer
) returns uuid language plpgsql as $$
declare
  v_org uuid := '11100000-0000-4000-8000-00000000000a';
  v_person uuid := gen_random_uuid();
  v_household uuid := gen_random_uuid();
  v_order uuid := gen_random_uuid();
  v_item uuid := gen_random_uuid();
  v_contract uuid := gen_random_uuid();
  v_sub uuid := gen_random_uuid();
  v_product uuid;
  v_version uuid;
  v_rule uuid;
begin
  select p.id, pv.id, pr.id into v_product, v_version, v_rule
  from gestor.products p
  join gestor.product_versions pv on pv.product_id = p.id and pv.version = 1
  join gestor.pricing_rules pr on pr.product_version_id = pv.id and pr.version = 1
  where p.organization_id = v_org and p.code = 'FUNERAL';

  insert into gestor.people (id, organization_id, full_name, cpf_hash, cpf_last4)
  values (v_person, v_org, person_name, 'pgtap-111-' || tag, right('000' || tag, 4));
  insert into gestor.households (id, organization_id, display_name, primary_person_id)
  values (v_household, v_org, 'Família ' || person_name, v_person);
  insert into gestor.household_members (household_id, person_id, relationship, is_primary)
  values (v_household, v_person, 'TITULAR', true);
  insert into gestor.orders (id, organization_id, household_id, offer_id, number, status, pricing_snapshot,
    total_first_cycle_cents, recurring_total_cents)
  select v_order, v_org, v_household, o.id, 'PGT111-PED-' || tag, 'ACTIVE', '{"exemplo":true}', 0, 0
  from gestor.offers o where o.organization_id = v_org and o.code = 'COMBO';
  insert into gestor.order_items (id, organization_id, order_id, product_id, product_version_id,
    pricing_rule_id, product_code, status, pricing_snapshot, first_cycle_cents, recurring_cents)
  values (v_item, v_org, v_order, v_product, v_version, v_rule, 'FUNERAL', 'ACTIVE', '{"exemplo":true}', 0, 0);
  insert into gestor.contracts (id, organization_id, order_id, household_id, number, contract_type, status,
    template_snapshot, product_snapshot, pricing_snapshot)
  values (v_contract, v_org, v_order, v_household, 'PGT111-CON-' || tag, 'FUNERAL', 'ACTIVE', '{}', '{}', '{}');
  insert into gestor.subscriptions (id, organization_id, order_item_id, contract_id, household_id,
    product_id, product_version_id, product_code, status, snapshot)
  values (v_sub, v_org, v_item, v_contract, v_household, v_product, v_version, 'FUNERAL', sub_status, '{"exemplo":true}');
  insert into gestor.subscription_members (organization_id, subscription_id, person_id, role, relationship, status,
    waiting_period_ends_at)
  values (v_org, v_sub, v_person, 'PRIMARY_HOLDER', 'TITULAR', 'ACTIVE', current_date - 100);
  insert into gestor.funeral_coverages (organization_id, subscription_id, benefit_id, included, waiting_period_ends_at)
  select v_org, v_sub, b.id, true,
    current_date + case when b.code = 'TRANSFER' then transfer_days else assistance_days end
  from gestor.benefits b
  where b.organization_id = v_org and b.code in ('FUNERAL_ASSISTANCE', 'TRANSFER');
  return v_person;
end $$;

create temporary table pgtap_111_people (tag text primary key, person_id uuid) on commit drop;
insert into pgtap_111_people values
  ('1', pg_temp.make_plan('1', 'Falecido Teste Um', 'ACTIVE', -10, 30)),
  ('2', pg_temp.make_plan('2', 'Falecido Teste Dois', 'ACTIVE', -10, -10)),
  ('4', pg_temp.make_plan('4', 'Falecido Teste Quatro', 'CANCELLED', -10, -10)),
  ('5', pg_temp.make_plan('5', 'Falecido Teste Cinco', 'ACTIVE', -10, -10));
insert into gestor.people (id, organization_id, full_name)
values ('11100000-0000-4000-8000-0000000003a3', '11100000-0000-4000-8000-00000000000a', 'Pessoa Sem Plano Teste');
insert into pgtap_111_people values ('3', '11100000-0000-4000-8000-0000000003a3');

-- Família 2: fatura vencida há 20 dias. Família 5: vencida há 10 dias.
insert into gestor.invoices (organization_id, household_id, number, status, issue_date, due_date, subtotal_cents, total_cents)
select s.organization_id, s.household_id, 'PGT111-FAT-' || p.tag, 'OPEN',
  current_date - 40, current_date - case when p.tag = '2' then 20 else 10 end, 1000, 1000
from pgtap_111_people p
join gestor.subscription_members m on m.person_id = p.person_id
join gestor.subscriptions s on s.id = m.subscription_id
where p.tag in ('2', '5');

grant select on pgtap_111_people to authenticated;
-- No Supabase real authenticated tem acesso de tabela ao storage.objects e a
-- política decide; o banco local de teste não traz esse grant.
grant select, insert on storage.objects to authenticated;

-- ---------------------------------------------------------------------------
-- Atendente (SERVICE: assistance.read e assistance.write, sem exceção)
-- ---------------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims to '{"sub":"11100000-0000-4000-8000-000000000102","role":"authenticated"}';

select ok(
  (select (c->>'canRead')::boolean and (c->>'canWrite')::boolean
     and not (c->>'canAuthorizeException')::boolean and (c->>'moduleEnabled')::boolean
     and jsonb_array_length(c->'steps') = 5
   from (select gestor.assistance_context('{"tenantSlug":"pgtap-111-plano"}') c) x),
  'atendente opera a assistência, mas não autoriza exceção'
);
select is(
  jsonb_array_length(gestor.query_assistance_beneficiaries(
    '{"tenantSlug":"pgtap-111-plano","search":"Falecido Teste"}')),
  4,
  'busca acha os 4 beneficiários de plano funeral (a pessoa sem plano fica de fora)'
);

select throws_like(
  format($$select gestor.command_open_assistance_request(jsonb_build_object(
    'tenantSlug', 'pgtap-111-plano', 'personId', %L, 'callerName', 'Parente Teste',
    'eventDate', now() - interval '1 hour', 'eventLocation', 'Hospital Teste',
    'benefitCodes', jsonb_build_array('FUNERAL_ASSISTANCE')))$$,
    (select person_id from pgtap_111_people where tag = '3')),
  '%não é beneficiária de um plano funeral%',
  'pessoa sem plano funeral da empresa não tem atendimento'
);
select throws_like(
  format($$select gestor.command_open_assistance_request(jsonb_build_object(
    'tenantSlug', 'pgtap-111-plano', 'personId', %L, 'callerName', 'Parente Teste',
    'eventDate', now() - interval '1 hour', 'eventLocation', 'Hospital Teste',
    'causaMorte', 'exemplo', 'benefitCodes', jsonb_build_array('FUNERAL_ASSISTANCE')))$$,
    (select person_id from pgtap_111_people where tag = '1')),
  '%causa da morte não é registrada%',
  'campo de causa da morte é recusado'
);
select throws_like(
  format($$select gestor.command_open_assistance_request(jsonb_build_object(
    'tenantSlug', 'pgtap-111-plano', 'personId', %L, 'callerName', 'Parente Teste',
    'eventDate', now() - interval '1 hour', 'eventLocation', 'Hospital Teste',
    'notes', 'Família informou a causa da morte: exemplo',
    'benefitCodes', jsonb_build_array('FUNERAL_ASSISTANCE')))$$,
    (select person_id from pgtap_111_people where tag = '1')),
  '%Não registre a causa da morte%',
  'observação com a causa da morte é recusada'
);
select throws_like(
  format($$select gestor.command_open_assistance_request(jsonb_build_object(
    'tenantSlug', 'pgtap-111-plano', 'personId', %L, 'callerName', 'Parente Teste',
    'eventDate', now() + interval '2 days', 'eventLocation', 'Hospital Teste',
    'benefitCodes', jsonb_build_array('FUNERAL_ASSISTANCE')))$$,
    (select person_id from pgtap_111_people where tag = '1')),
  '%não pode estar no futuro%',
  'data do óbito no futuro é recusada'
);

-- Falecido 1: assistência com carência cumprida, translado ainda em carência.
create temporary table pgtap_111_requests (tag text primary key, result jsonb) on commit drop;
grant select, insert on pgtap_111_requests to authenticated;
insert into pgtap_111_requests
select '1', gestor.command_open_assistance_request(jsonb_build_object(
  'tenantSlug', 'pgtap-111-plano',
  'personId', (select person_id from pgtap_111_people where tag = '1'),
  'callerName', 'Parente Teste Um', 'callerPhone', '(51) 99999-0000', 'callerRelationship', 'Filha',
  'eventDate', now() - interval '1 hour', 'eventLocation', 'Hospital Teste', 'eventCity', 'Cidade Teste',
  'locationType', 'HOSPITAL', 'idempotencyKey', 'pgtap' || '-111-abrir-1',
  'benefitCodes', jsonb_build_array('FUNERAL_ASSISTANCE', 'TRANSFER')));

select is((select result->>'status' from pgtap_111_requests where tag = '1'), 'DENIED',
  'atendimento com um benefício em carência fica com direito negado');
select ok(
  (select result->>'number' like 'ATE-%' from pgtap_111_requests where tag = '1'),
  'atendimento recebe número próprio'
);
select is(
  (select string_agg(benefit_code || ':' || eligibility_status, ',' order by benefit_code)
   from gestor.assistance_request_benefits
   where request_id = (select (result->>'id')::uuid from pgtap_111_requests where tag = '1')),
  'FUNERAL_ASSISTANCE:ELIGIBLE,TRANSFER:DENIED',
  'direito conferido por benefício: assistência liberada, translado negado'
);
select ok(
  (select denial_reason like 'Carência de Translado não cumprida na data do óbito: termina em %'
     and 'WAITING_PERIOD' = any(denial_codes)
   from gestor.assistance_request_benefits
   where request_id = (select (result->>'id')::uuid from pgtap_111_requests where tag = '1')
     and benefit_code = 'TRANSFER'),
  'motivo da negativa em português, com a data do fim da carência'
);
select is(
  (select jsonb_array_length(q->'steps') from (select gestor.query_assistance_request(jsonb_build_object(
     'requestId', (select result->>'id' from pgtap_111_requests where tag = '1'))) q) x),
  5,
  'atendimento copia as 5 etapas do modelo'
);
select is(
  (select (gestor.command_open_assistance_request(jsonb_build_object(
    'tenantSlug', 'pgtap-111-plano',
    'personId', (select person_id from pgtap_111_people where tag = '1'),
    'callerName', 'Parente Teste Um', 'eventDate', now() - interval '1 hour',
    'eventLocation', 'Hospital Teste', 'idempotencyKey', 'pgtap' || '-111-abrir-1',
    'benefitCodes', jsonb_build_array('FUNERAL_ASSISTANCE'))))->>'duplicate'),
  'true',
  'repetir a mesma abertura devolve o mesmo atendimento'
);
select throws_like(
  format($$select gestor.command_open_assistance_request(jsonb_build_object(
    'tenantSlug', 'pgtap-111-plano', 'personId', %L, 'callerName', 'Outro Parente',
    'eventDate', now() - interval '1 hour', 'eventLocation', 'Hospital Teste',
    'benefitCodes', jsonb_build_array('FUNERAL_ASSISTANCE')))$$,
    (select person_id from pgtap_111_people where tag = '1')),
  '%Já existe um atendimento para esta pessoa%',
  'não abre um segundo atendimento para o mesmo falecido'
);

-- Falecido 2: fatura vencida há 20 dias. Falecido 4: plano cancelado.
insert into pgtap_111_requests
select '2', gestor.command_open_assistance_request(jsonb_build_object(
  'tenantSlug', 'pgtap-111-plano',
  'personId', (select person_id from pgtap_111_people where tag = '2'),
  'callerName', 'Parente Teste Dois', 'eventDate', now() - interval '2 hours',
  'eventLocation', 'Residência Teste', 'benefitCodes', jsonb_build_array('FUNERAL_ASSISTANCE')));
insert into pgtap_111_requests
select '4', gestor.command_open_assistance_request(jsonb_build_object(
  'tenantSlug', 'pgtap-111-plano',
  'personId', (select person_id from pgtap_111_people where tag = '4'),
  'callerName', 'Parente Teste Quatro', 'eventDate', now() - interval '2 hours',
  'eventLocation', 'Residência Teste', 'benefitCodes', jsonb_build_array('FUNERAL_ASSISTANCE')));

select ok(
  (select status = 'DENIED' and denial_reason like '%1 fatura(s) em atraso; a mais antiga venceu em%'
   from gestor.assistance_requests
   where id = (select (result->>'id')::uuid from pgtap_111_requests where tag = '2')),
  'fatura vencida antes do óbito nega o direito, com o motivo em português'
);
select ok(
  (select status = 'DENIED' and denial_reason like '%O plano está cancelado.%'
   from gestor.assistance_requests
   where id = (select (result->>'id')::uuid from pgtap_111_requests where tag = '4')),
  'plano cancelado nega o direito'
);

select throws_like(
  format($$select gestor.command_authorize_assistance_exception(jsonb_build_object(
    'requestId', %L, 'justification', 'Autorizado pela diretoria em reunião.'))$$,
    (select result->>'id' from pgtap_111_requests where tag = '1')),
  '%não tem permissão para autorizar exceção%',
  'atendente sem a permissão de exceção não autoriza'
);
select throws_like(
  format($$select gestor.command_update_assistance_step(jsonb_build_object(
    'requestId', %L, 'stepId', (select id from gestor.assistance_request_steps
      where request_id = %L and template_code = 'RECEBER_CHAMADO'), 'status', 'DONE'))$$,
    (select result->>'id' from pgtap_111_requests where tag = '1'),
    (select result->>'id' from pgtap_111_requests where tag = '1')),
  '%só andam depois do direito confirmado%',
  'etapas não andam com o direito negado'
);
select throws_ok(
  $$insert into gestor.assistance_requests (organization_id, subscription_id, covered_person_id, number)
    select organization_id, subscription_id, covered_person_id, 'PGT111-DIRETO'
    from gestor.assistance_requests limit 1$$,
  '42501', null, 'atendente não grava atendimento direto na tabela'
);
select is(
  pg_temp.affected($$update gestor.assistance_request_benefits set eligibility_status = 'ELIGIBLE'$$),
  0,
  'atendente não muda a conferência do direito direto na tabela'
);

-- ---------------------------------------------------------------------------
-- Vendedor (SELLER): sem dados de óbito
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"11100000-0000-4000-8000-000000000103","role":"authenticated"}';
select is(
  pg_temp.visible('select 1 from gestor.assistance_requests')
  + pg_temp.visible('select 1 from gestor.assistance_request_benefits')
  + pg_temp.visible('select 1 from gestor.assistance_request_steps')
  + pg_temp.visible('select 1 from gestor.assistance_request_documents')
  + pg_temp.visible('select 1 from gestor.assistance_settings'),
  0,
  'vendedor não lê atendimentos, conferência, etapas, documentos nem configuração'
);
select ok(
  (select not (c->>'canRead')::boolean and not (c->>'canWrite')::boolean
     and jsonb_array_length(c->'steps') = 0 and c->'settings' = 'null'::jsonb
   from (select gestor.assistance_context('{"tenantSlug":"pgtap-111-plano"}') c) x),
  'contexto do vendedor não traz permissão nem dados da assistência'
);
select throws_ok(
  $$select gestor.query_assistance_requests('{"tenantSlug":"pgtap-111-plano"}')$$,
  '42501', null, 'vendedor não lista atendimentos'
);
select throws_ok(
  format($$select gestor.query_assistance_request(jsonb_build_object('requestId', %L))$$,
    (select result->>'id' from pgtap_111_requests where tag = '1')),
  '42501', null, 'vendedor não abre o detalhe do atendimento'
);
select throws_ok(
  format($$select gestor.command_open_assistance_request(jsonb_build_object(
    'tenantSlug', 'pgtap-111-plano', 'personId', %L, 'callerName', 'Parente Teste',
    'eventDate', now() - interval '1 hour', 'eventLocation', 'Hospital Teste',
    'benefitCodes', jsonb_build_array('FUNERAL_ASSISTANCE')))$$,
    (select person_id from pgtap_111_people where tag = '5')),
  '42501', null, 'vendedor não abre atendimento'
);
select throws_ok(
  $$select gestor.query_assistance_beneficiaries('{"tenantSlug":"pgtap-111-plano","search":"Falecido"}')$$,
  '42501', null, 'vendedor não usa a busca de falecido'
);
select is(
  (select count(*)::integer from storage.objects where bucket_id = 'gestor-assistance-documents'),
  0,
  'vendedor não vê arquivos da assistência'
);

-- ---------------------------------------------------------------------------
-- Dono (OWNER): exceção, configuração
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"11100000-0000-4000-8000-000000000101","role":"authenticated"}';
select throws_like(
  format($$select gestor.command_authorize_assistance_exception(jsonb_build_object(
    'requestId', %L, 'justification', 'curta'))$$,
    (select result->>'id' from pgtap_111_requests where tag = '1')),
  '%justificativa da exceção%',
  'exceção exige justificativa'
);
select is(
  (select gestor.command_authorize_assistance_exception(jsonb_build_object(
    'requestId', (select result->>'id' from pgtap_111_requests where tag = '1'),
    'justification', 'Família comprovou pagamento em dia; liberado pela diretoria.'))->>'status'),
  'AUTHORIZED',
  'dono autoriza a exceção e o atendimento fica autorizado'
);
select ok(
  (select eligibility_status = 'EXCEPTION_AUTHORIZED'
     and exception_authorized_by = '11100000-0000-4000-8000-000000000101'
     and exception_codes = array['WAITING_PERIOD']
     and exception_justification like 'Família comprovou%'
   from gestor.assistance_request_benefits
   where request_id = (select (result->>'id')::uuid from pgtap_111_requests where tag = '1')
     and benefit_code = 'TRANSFER'),
  'exceção registra quem autorizou, quando, por quê e para quais motivos'
);
select is(
  (select eligibility_status from gestor.assistance_requests
   where id = (select (result->>'id')::uuid from pgtap_111_requests where tag = '1')),
  'EXCEPTION_AUTHORIZED',
  'atendimento marca o direito como liberado por exceção'
);
select throws_like(
  format($$select gestor.command_authorize_assistance_exception(jsonb_build_object(
    'requestId', %L, 'justification', 'Tentativa repetida de exceção.'))$$,
    (select result->>'id' from pgtap_111_requests where tag = '1')),
  '%Só cabe exceção em atendimento com direito negado%',
  'atendimento já autorizado não recebe outra exceção'
);
select is(
  (gestor.command_update_assistance_settings(
    '{"tenantSlug":"pgtap-111-plano","overdueToleranceDays":15}'))->>'pendingClient',
  'true',
  'dono muda a tolerância de atraso; sem confirmação do cliente continua pendente'
);
select lives_ok(
  $$select gestor.command_configure_assistance_steps(jsonb_build_object(
    'tenantSlug', 'pgtap-111-plano',
    'steps', jsonb_build_array(
      jsonb_build_object('code', 'RECEBER_CHAMADO', 'name', 'Receber o chamado'),
      jsonb_build_object('code', 'CONFERIR_DOCUMENTOS', 'name', 'Conferir documentos'),
      jsonb_build_object('code', 'ACIONAR_PRESTADOR', 'name', 'Acionar prestador'),
      jsonb_build_object('code', 'REALIZAR_SERVICO', 'name', 'Realizar o serviço'),
      jsonb_build_object('code', 'CONFIRMAR_COM_FAMILIA', 'name', 'Confirmar com a família', 'required', false),
      jsonb_build_object('code', 'LIBERAR_CORPO', 'name', 'Liberar o corpo', 'required', false))))$$,
  'dono configura as etapas do modelo'
);
select is(
  (select count(*)::integer from gestor.assistance_step_templates
   where organization_id = '11100000-0000-4000-8000-00000000000a' and status = 'ACTIVE' and pending_client),
  6,
  'etapa nova entra no modelo, ainda marcada como pendente do cliente'
);

-- Atendente: tolerância de 15 dias libera a fatura vencida há 10 dias.
set local request.jwt.claims to '{"sub":"11100000-0000-4000-8000-000000000102","role":"authenticated"}';
select throws_ok(
  $$select gestor.command_configure_assistance_steps(jsonb_build_object(
    'tenantSlug', 'pgtap-111-plano',
    'steps', jsonb_build_array(jsonb_build_object('code', 'RECEBER_CHAMADO', 'name', 'Receber'))))$$,
  '42501', null, 'atendente não configura as etapas'
);
insert into pgtap_111_requests
select '5', gestor.command_open_assistance_request(jsonb_build_object(
  'tenantSlug', 'pgtap-111-plano',
  'personId', (select person_id from pgtap_111_people where tag = '5'),
  'callerName', 'Parente Teste Cinco', 'eventDate', now() - interval '3 hours',
  'eventLocation', 'Residência Teste', 'benefitCodes', jsonb_build_array('FUNERAL_ASSISTANCE', 'TRANSFER')));
select is((select result->>'status' from pgtap_111_requests where tag = '5'), 'AUTHORIZED',
  'fatura vencida dentro da tolerância configurada não nega o direito');
select is(
  (select jsonb_array_length(q->'steps') from (select gestor.query_assistance_request(jsonb_build_object(
     'requestId', (select result->>'id' from pgtap_111_requests where tag = '5'))) q) x),
  6,
  'atendimento novo usa o modelo de etapas configurado'
);

-- Reconferir o falecido 1 mantém a exceção (os motivos são os mesmos).
select is(
  (gestor.command_check_assistance_eligibility(jsonb_build_object(
    'requestId', (select result->>'id' from pgtap_111_requests where tag = '1'))))->>'status',
  'AUTHORIZED',
  'reconferir mantém a exceção quando os motivos não mudaram'
);

-- ---------------------------------------------------------------------------
-- Etapas, prestador, documento e encerramento (atendente)
-- ---------------------------------------------------------------------------
create temporary table pgtap_111_provider (id uuid) on commit drop;
grant select, insert on pgtap_111_provider to authenticated;
insert into pgtap_111_provider
select ((gestor.command_register_assistance_provider(
  '{"tenantSlug":"pgtap-111-plano","name":"Funerária Exemplo","providerType":"FUNERARIA","phone":"5133330000"}'))->>'id')::uuid;
select is(
  (gestor.command_register_assistance_provider(
    '{"tenantSlug":"pgtap-111-plano","name":"funerária exemplo","providerType":"FUNERARIA"}'))->>'duplicate',
  'true',
  'prestador com o mesmo nome não é duplicado'
);

select is(
  (gestor.command_update_assistance_step(jsonb_build_object(
    'requestId', (select result->>'id' from pgtap_111_requests where tag = '1'),
    'stepId', (select id from gestor.assistance_request_steps
      where request_id = (select (result->>'id')::uuid from pgtap_111_requests where tag = '1')
        and template_code = 'ACIONAR_PRESTADOR'),
    'status', 'DONE', 'providerId', (select id from pgtap_111_provider),
    'notes', 'Funerária acionada por telefone')))->>'requestStatus',
  'IN_PROGRESS',
  'primeira etapa registrada com prestador põe o atendimento em andamento'
);
select is(
  (select pv.name from gestor.assistance_request_steps st
   join gestor.assistance_providers pv on pv.id = st.provider_id
   where st.request_id = (select (result->>'id')::uuid from pgtap_111_requests where tag = '1')
     and st.template_code = 'ACIONAR_PRESTADOR'),
  'Funerária Exemplo',
  'etapa guarda o prestador acionado'
);
select throws_like(
  format($$select gestor.command_update_assistance_step(jsonb_build_object(
    'requestId', %1$L, 'stepId', (select id from gestor.assistance_request_steps
      where request_id = %1$L and template_code = 'CONFERIR_DOCUMENTOS'), 'status', 'SKIPPED'))$$,
    (select result->>'id' from pgtap_111_requests where tag = '1')),
  '%por que a etapa obrigatória foi pulada%',
  'pular etapa obrigatória exige explicação'
);
select throws_like(
  format($$select gestor.command_update_assistance_step(jsonb_build_object(
    'requestId', %1$L, 'stepId', (select id from gestor.assistance_request_steps
      where request_id = %1$L and template_code = 'REALIZAR_SERVICO'),
    'status', 'DONE', 'notes', 'CID informado pela família'))$$,
    (select result->>'id' from pgtap_111_requests where tag = '1')),
  '%Não registre a causa da morte%',
  'observação de etapa com CID é recusada'
);
select throws_like(
  format($$select gestor.command_close_assistance_request(jsonb_build_object(
    'requestId', %L, 'outcome', 'COMPLETED'))$$,
    (select result->>'id' from pgtap_111_requests where tag = '1')),
  '%Faltam 3 etapa(s) obrigatória(s)%',
  'não conclui com etapa obrigatória pendente'
);

-- Documento: envio pela política do bucket e registro pelo comando.
select lives_ok(
  format($$insert into storage.objects (bucket_id, name, metadata) values
    ('gestor-assistance-documents', %L, '{"size":2048,"mimetype":"application/pdf"}')$$,
    '11100000-0000-4000-8000-00000000000a/' || (select result->>'id' from pgtap_111_requests where tag = '1') || '/certidao.pdf'),
  'atendente envia arquivo na pasta do atendimento'
);
select throws_ok(
  format($$insert into storage.objects (bucket_id, name, metadata) values
    ('gestor-assistance-documents', %L, '{"size":2048,"mimetype":"application/pdf"}')$$,
    '11100000-0000-4000-8000-00000000000c/' || (select result->>'id' from pgtap_111_requests where tag = '1') || '/certidao.pdf'),
  '42501', null, 'arquivo na pasta de outra empresa é recusado'
);
select is(
  (gestor.command_attach_assistance_document(jsonb_build_object(
    'requestId', (select result->>'id' from pgtap_111_requests where tag = '1'),
    'documentType', 'CERTIDAO_OBITO',
    'objectPath', '11100000-0000-4000-8000-00000000000a/' || (select result->>'id' from pgtap_111_requests where tag = '1') || '/certidao.pdf')))->>'documentType',
  'CERTIDAO_OBITO',
  'certidão de óbito registrada no atendimento'
);
select throws_like(
  format($$select gestor.command_attach_assistance_document(jsonb_build_object(
    'requestId', %L, 'documentType', 'OUTRO', 'objectPath', %L))$$,
    (select result->>'id' from pgtap_111_requests where tag = '1'),
    '11100000-0000-4000-8000-00000000000a/' || (select result->>'id' from pgtap_111_requests where tag = '2') || '/certidao.pdf'),
  '%Caminho do arquivo inválido para este atendimento%',
  'documento de outro atendimento não é anexado'
);
select is(
  (select jsonb_array_length(q->'documents') from (select gestor.query_assistance_request(jsonb_build_object(
     'requestId', (select result->>'id' from pgtap_111_requests where tag = '1'))) q) x),
  1,
  'detalhe do atendimento lista o documento'
);

-- Vendedor não abre o arquivo enviado.
set local request.jwt.claims to '{"sub":"11100000-0000-4000-8000-000000000103","role":"authenticated"}';
select is(
  (select count(*)::integer from storage.objects where bucket_id = 'gestor-assistance-documents'),
  0,
  'vendedor não vê a certidão enviada ao bucket da assistência'
);
set local request.jwt.claims to '{"sub":"11100000-0000-4000-8000-000000000102","role":"authenticated"}';
select is(
  (select count(*)::integer from storage.objects where bucket_id = 'gestor-assistance-documents'),
  1,
  'atendente vê a certidão do atendimento'
);

-- Fecha as etapas obrigatórias e conclui.
select lives_ok(
  format($$select gestor.command_update_assistance_step(jsonb_build_object(
      'requestId', %1$L, 'stepId', st.id, 'status', 'DONE'))
    from gestor.assistance_request_steps st
    where st.request_id = %1$L and st.required and st.status <> 'DONE'$$,
    (select result->>'id' from pgtap_111_requests where tag = '1')),
  'atendente conclui as etapas obrigatórias'
);
select is(
  (gestor.command_close_assistance_request(jsonb_build_object(
    'requestId', (select result->>'id' from pgtap_111_requests where tag = '1'),
    'outcome', 'COMPLETED')))->>'status',
  'COMPLETED',
  'atendimento concluído'
);
select throws_like(
  format($$select gestor.command_update_assistance_step(jsonb_build_object(
    'requestId', %1$L, 'stepId', (select id from gestor.assistance_request_steps
      where request_id = %1$L and template_code = 'CONFIRMAR_COM_FAMILIA'), 'status', 'DONE'))$$,
    (select result->>'id' from pgtap_111_requests where tag = '1')),
  '%já foi encerrado%',
  'atendimento encerrado não muda mais'
);
select throws_like(
  format($$select gestor.command_close_assistance_request(jsonb_build_object(
    'requestId', %L, 'outcome', 'CANCELLED'))$$,
    (select result->>'id' from pgtap_111_requests where tag = '2')),
  '%motivo do cancelamento%',
  'cancelar exige motivo'
);
select is(
  (gestor.command_close_assistance_request(jsonb_build_object(
    'requestId', (select result->>'id' from pgtap_111_requests where tag = '2'),
    'outcome', 'CANCELLED', 'reason', 'Família optou por outro serviço.')))->>'status',
  'CANCELLED',
  'atendimento negado pode ser cancelado com motivo'
);
select is(
  jsonb_array_length(gestor.query_assistance_requests('{"tenantSlug":"pgtap-111-plano"}')),
  4,
  'lista mostra os 4 atendimentos da empresa, inclusive o cancelado'
);

-- ---------------------------------------------------------------------------
-- Empresa sem o módulo (veículos)
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"11100000-0000-4000-8000-000000000201","role":"authenticated"}';
select is(
  (gestor.assistance_context('{"tenantSlug":"pgtap-111-revenda"}'))->>'moduleEnabled',
  'false',
  'empresa de veículos não tem o módulo de assistência'
);
select throws_like(
  $$select gestor.command_register_assistance_provider(
    '{"tenantSlug":"pgtap-111-revenda","name":"Prestador Revenda"}')$$,
  '%não está habilitada para esta empresa%',
  'empresa de veículos não usa os comandos da assistência'
);
select throws_ok(
  $$select gestor.assistance_context('{"tenantSlug":"pgtap-111-plano"}')$$,
  'P0002', null, 'dono da revenda não acessa a empresa do plano'
);
select is(
  pg_temp.visible('select 1 from gestor.assistance_requests')
  + pg_temp.visible('select 1 from gestor.assistance_request_benefits'),
  0,
  'dono da revenda não vê atendimentos do plano'
);

-- Visitante.
set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select is(
  pg_temp.visible('select 1 from gestor.assistance_requests')
  + pg_temp.visible('select 1 from gestor.assistance_request_documents'),
  0,
  'visitante não lê nada da assistência'
);

-- ---------------------------------------------------------------------------
-- Conferência como postgres: auditoria, causa da morte e nada apagado
-- ---------------------------------------------------------------------------
reset role;
set local request.jwt.claims to '';

select ok(
  (select count(*) from gestor.audit_logs
   where source = 'FUNERAL_ASSISTANCE'
     and record_id = (select result->>'id' from pgtap_111_requests where tag = '1')
     and metadata->>'action' in ('OPENED', 'ELIGIBILITY_CHECKED', 'EXCEPTION_AUTHORIZED', 'CLOSED')) >= 4,
  'auditoria registra abertura, conferência, exceção e encerramento'
);
select is(
  (select count(*)::integer from gestor.audit_logs
   where (coalesce(new_data::text, '') || coalesce(old_data::text, '') || coalesce(metadata::text, ''))
     ~* '(Hospital Teste|Residência Teste|5199999|Parente Teste|Cidade Teste)'),
  0,
  'auditoria não leva local, cidade, telefone nem nome de quem chamou'
);
select is(
  (select count(*)::integer from gestor.audit_logs
   where table_name = 'assistance_requests' and source = 'DATABASE'),
  0,
  'gatilho genérico que copiava a linha inteira não grava mais o atendimento'
);
select throws_ok(
  format($$update gestor.assistance_requests set notes = 'causa mortis exemplo' where id = %L$$,
    (select result->>'id' from pgtap_111_requests where tag = '5')),
  '23514', null, 'nem pelo banco a causa da morte entra nas observações'
);
select throws_like(
  format($$delete from gestor.assistance_requests where id = %L$$,
    (select result->>'id' from pgtap_111_requests where tag = '2')),
  '%',
  'atendimento não é apagado'
);
select is(
  (select caller_phone from gestor.assistance_requests
   where id = (select (result->>'id')::uuid from pgtap_111_requests where tag = '1')),
  '51999990000',
  'telefone de quem chamou guardado só com dígitos'
);

select * from finish();
rollback;
