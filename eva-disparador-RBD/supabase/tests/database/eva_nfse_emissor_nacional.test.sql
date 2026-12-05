-- 20261113500000_eva_nfse_emissor_nacional: NFS-e direto no Emissor Nacional (provedor por
-- empresa, certificado A1 só no Vault, claim por provedor, chave de acesso no report).
-- Fixtures sintéticas, desfeitas no rollback; nenhum certificado, senha ou nota real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(46);

insert into auth.users(id, email) values
  ('f8000000-0000-4000-8000-0000000000c1', 'nfse-en-dono@example.invalid'),
  ('f8000000-0000-4000-8000-000000000002', 'nfse-en-vendedor@example.invalid');
insert into public.profiles(id, name, active) values
  ('f8000000-0000-4000-8000-0000000000c1', 'Dono', true),
  ('f8000000-0000-4000-8000-000000000002', 'Vendedor', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('f8000000-0000-4000-8000-0000000000c1', 'c_level'::public.app_role),
  ('f8000000-0000-4000-8000-000000000002', 'seller'::public.app_role);
delete from private.eva_c_level_owner;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'f8000000-0000-4000-8000-0000000000c1', 'Synthetic nfse en owner');

-- Empresa 1 fica na BrasilNFe (padrão); empresa 2 vai para o Emissor Nacional.
insert into public.crm_empresas(id, name, slug, active) values
  ('f8100000-0000-4000-8000-000000000001', 'NFS-e EN BrasilNFe', 'nfse-en-brasilnfe', true),
  ('f8100000-0000-4000-8000-000000000002', 'NFS-e EN Nacional', 'nfse-en-nacional', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('f8100000-0000-4000-8000-000000000001', 'f8000000-0000-4000-8000-0000000000c1', 'operator', true),
  ('f8100000-0000-4000-8000-000000000002', 'f8000000-0000-4000-8000-0000000000c1', 'operator', true),
  ('f8100000-0000-4000-8000-000000000001', 'f8000000-0000-4000-8000-000000000002', 'seller', true),
  ('f8100000-0000-4000-8000-000000000002', 'f8000000-0000-4000-8000-000000000002', 'seller', true)
on conflict (empresa_id, user_id) do update set active = true;

insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, document, legacy_source, legacy_id)
select ('f8400000-0000-4000-8000-00000000000' || n)::uuid, ('f8100000-0000-4000-8000-00000000000' || n)::uuid,
       'person', 'Tomador ' || n, '52998224725', 'nfse-en-test', 'c' || n
  from generate_series(1, 2) n;
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, legacy_source, legacy_id)
select ('f8500000-0000-4000-8000-00000000000' || n)::uuid, ('f8100000-0000-4000-8000-00000000000' || n)::uuid,
       ('f8400000-0000-4000-8000-00000000000' || n)::uuid, 'NFSE-EN-' || n, 'active', 3990, 'nfse-en-test', 'k' || n
  from generate_series(1, 2) n;
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id)
select ('f8800000-0000-4000-8000-00000000000' || n)::uuid, ('f8100000-0000-4000-8000-00000000000' || n)::uuid,
       ('f8500000-0000-4000-8000-00000000000' || n)::uuid, 1, current_date, 3990, 'paid', 'nfse-en-test', 'i' || n
  from generate_series(1, 2) n;
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at)
select ('f8900000-0000-4000-8000-00000000000' || n)::uuid, ('f8100000-0000-4000-8000-00000000000' || n)::uuid,
       ('f8800000-0000-4000-8000-00000000000' || n)::uuid, 'asaas', 'nfse-en-pay-' || n, 'confirmed', 3990,
       now() - interval '1 hour'
  from generate_series(1, 2) n;

insert into public.eva_nfse_settings(empresa_id, cnpj_prestador, inscricao_municipal, item_lista_servico, codigo_cnae,
  municipio_prestacao_ibge, aliquota_iss_bps, regime_tributario, emit_from, serie_rps)
select ('f8100000-0000-4000-8000-00000000000' || n)::uuid, '12345678000195', '12345', '040101', '8630504',
       '4106902', 300, 'SIMPLES_NACIONAL', current_date - 2, '1'
  from generate_series(1, 2) n;
update public.eva_nfse_settings set provider = 'EMISSOR_NACIONAL', codigo_tributacao_nacional = '040101',
  codigo_nbs = '123456789'
 where empresa_id = 'f8100000-0000-4000-8000-000000000002';
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
select ('f8100000-0000-4000-8000-00000000000' || n)::uuid, 'eva.nfse_emission', true from generate_series(1, 2) n;
-- O provedor é da nota (fixado no enfileiramento), não da configuração atual.
insert into public.eva_nfse_invoices(id, empresa_id, payment_id, serie_rps, ambiente, amount_cents, competence_date, provider)
select ('f8a00000-0000-4000-8000-00000000000' || n)::uuid, ('f8100000-0000-4000-8000-00000000000' || n)::uuid,
       ('f8900000-0000-4000-8000-00000000000' || n)::uuid, '1', 'HOMOLOGACAO', 3990, current_date,
       case when n = 2 then 'EMISSOR_NACIONAL' else 'BRASILNFE' end
  from generate_series(1, 2) n;

-- Certificado sintético: DER (0x30) de 201 bytes, em base64 com quebras de linha.
create temp table nfse_en_pfx on commit drop as
  select encode(decode('30' || repeat('ab', 200), 'hex'), 'base64') as b64;
grant select on nfse_en_pfx to authenticated, service_role, anon;

-- ── 1. Estrutura e acesso ────────────────────────────────────────────────────────────────
select extensions.is(
  (select provider from public.eva_nfse_settings where empresa_id = 'f8100000-0000-4000-8000-000000000001'),
  'BRASILNFE', 'provedor padrão continua BrasilNFe');
select extensions.ok(
  (select relrowsecurity and relforcerowsecurity from pg_class where oid = 'private.eva_nfse_certificates'::regclass),
  'tabela de certificados com RLS forçada');
select extensions.ok(
  not has_table_privilege('authenticated', 'private.eva_nfse_certificates', 'SELECT')
  and not has_table_privilege('anon', 'private.eva_nfse_certificates', 'SELECT')
  and not has_table_privilege('service_role', 'private.eva_nfse_certificates', 'SELECT'),
  'ninguém lê os ids do Vault direto na tabela');
select extensions.ok(
  not has_function_privilege('anon', 'public.eva_nfse_set_certificate(uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_nfse_certificate_status(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_nfse_certificate_runtime(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_nfse_certificate_report(uuid,text,timestamptz)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_nfse_claim(integer,text)', 'EXECUTE'),
  'anon não executa nenhuma RPC do certificado nem o claim');
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_nfse_certificate_runtime(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_nfse_certificate_report(uuid,text,timestamptz)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_nfse_claim(integer,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_nfse_certificate_runtime(uuid)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_nfse_claim(integer,text)', 'EXECUTE'),
  'runtime, report do certificado e claim só para service_role');
select extensions.ok(
  has_function_privilege('authenticated', 'public.eva_nfse_set_certificate(uuid,text,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_nfse_certificate_status(uuid)', 'EXECUTE'),
  'a tela chama enviar e consultar o certificado');
select extensions.ok(
  (select bool_and(p.prosecdef and p.proconfig = array['search_path=""'])
     from pg_proc p where p.oid in (
       'public.eva_nfse_set_certificate(uuid,text,text)'::regprocedure,
       'public.eva_nfse_certificate_status(uuid)'::regprocedure,
       'public.eva_nfse_certificate_runtime(uuid)'::regprocedure,
       'public.eva_nfse_certificate_report(uuid,text,timestamptz)'::regprocedure,
       'public.eva_nfse_claim(integer,text)'::regprocedure)),
  'RPCs novas DEFINER com search_path vazio');
select extensions.ok(to_regprocedure('public.eva_nfse_claim(integer)') is null,
  'só uma versão do claim (sem sobrecarga ambígua)');

-- ── 2. anon e vendedor sem acesso ────────────────────────────────────────────────────────
set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select extensions.throws_ok(
  $$select public.eva_nfse_certificate_status('f8100000-0000-4000-8000-000000000002')$$,
  '42501', null, 'anon não consulta o certificado');
select extensions.throws_ok(
  $$select public.eva_nfse_set_certificate('f8100000-0000-4000-8000-000000000002', (select b64 from nfse_en_pfx), 'x')$$,
  '42501', null, 'anon não envia certificado');
reset role;

set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"f8000000-0000-4000-8000-000000000002"}', true);
select extensions.throws_ok(
  $$select public.eva_nfse_set_certificate('f8100000-0000-4000-8000-000000000002', (select b64 from nfse_en_pfx), 'senha-teste')$$,
  '42501', null, 'vendedor não envia certificado');
select extensions.throws_ok(
  $$select public.eva_nfse_certificate_status('f8100000-0000-4000-8000-000000000002')$$,
  '42501', null, 'vendedor não vê o estado do certificado');
reset role;

-- ── 3. Diretoria envia o certificado ─────────────────────────────────────────────────────
set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"f8000000-0000-4000-8000-0000000000c1"}', true);
select extensions.throws_ok(
  $$select public.eva_nfse_set_certificate('f8100000-0000-4000-8000-000000000002', 'bm90LWEtcGZ4', 'senha-teste')$$,
  '22023', null, 'arquivo que não é pfx é recusado');
select extensions.throws_ok(
  $$select public.eva_nfse_set_certificate('f8100000-0000-4000-8000-000000000002',
      encode(decode('30' || repeat('ab', 21000), 'hex'), 'base64'), 'senha-teste')$$,
  '22023', null, 'pfx acima de 20 KB é recusado');
select extensions.throws_ok(
  $$select public.eva_nfse_set_certificate('f8100000-0000-4000-8000-000000000002', (select b64 from nfse_en_pfx), '')$$,
  '22023', null, 'senha vazia é recusada');
create temp table nfse_en_set on commit drop as
  select public.eva_nfse_set_certificate('f8100000-0000-4000-8000-000000000002',
    (select b64 from nfse_en_pfx), 'senha-teste') as r;
select extensions.ok((select (r ->> 'ok')::boolean from nfse_en_set), 'Diretoria envia o certificado');
select extensions.is(
  (select array_agg(k order by k) from nfse_en_set, jsonb_object_keys(r) k), array['ok', 'updatedAt'],
  'o retorno não traz pfx, senha nem id do Vault');
create temp table nfse_en_status on commit drop as
  select public.eva_nfse_certificate_status('f8100000-0000-4000-8000-000000000002') as s;
select extensions.ok(
  (select (s ->> 'configured')::boolean and s ->> 'subject' is null and s ->> 'updatedAt' is not null from nfse_en_status),
  'estado: configurado, titular ainda vazio até o worker ler');
select extensions.is(
  (select array_agg(k order by k) from nfse_en_status, jsonb_object_keys(s) k),
  array['configured', 'expiresAt', 'subject', 'updatedAt'], 'o estado não traz conteúdo nem id do Vault');
select extensions.is(
  (public.eva_nfse_certificate_status('f8100000-0000-4000-8000-000000000001') ->> 'configured')::boolean, false,
  'empresa sem certificado aparece como não configurada');
select extensions.throws_ok(
  $$select public.eva_nfse_certificate_runtime('f8100000-0000-4000-8000-000000000002')$$,
  '42501', null, 'authenticated não lê o certificado em claro');
select extensions.throws_ok(
  $$select public.eva_nfse_claim(10, 'EMISSOR_NACIONAL')$$,
  '42501', null, 'authenticated não faz claim');
reset role;

select extensions.is(
  (select count(*)::int from vault.secrets where name like 'eva_nfse/f8100000-0000-4000-8000-000000000002/%'), 2,
  'pfx e senha estão no Vault, um segredo cada');
select extensions.is(
  (select count(*)::int from public.eva_event_ledger
    where event_type = 'finance.nfse.certificate_set' and payload::text not like '%senha-teste%'
      and empresa_id = 'f8100000-0000-4000-8000-000000000002'), 1,
  'o envio vira evento no registro, sem a senha');

-- ── 4. Worker lê o certificado e grava titular e validade ────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_nfse_certificate_runtime('f8100000-0000-4000-8000-000000000002'),
  jsonb_build_object('pfxBase64', (select regexp_replace(b64, '[[:space:]]', '', 'g') from nfse_en_pfx),
                     'password', 'senha-teste'),
  'service_role recebe pfx e senha do Vault');
select extensions.throws_ok(
  $$select public.eva_nfse_certificate_runtime('f8100000-0000-4000-8000-000000000001')$$,
  'P0002', null, 'empresa sem certificado: runtime recusa');
select public.eva_nfse_certificate_report('f8100000-0000-4000-8000-000000000002',
  'CN=NFSE EN FIXTURE:12345678000195', '2027-06-30T23:59:59Z');
select extensions.is(
  public.eva_nfse_certificate_status('f8100000-0000-4000-8000-000000000002') ->> 'subject',
  'CN=NFSE EN FIXTURE:12345678000195', 'titular gravado pelo worker aparece no estado');

-- ── 5. Claim por provedor ────────────────────────────────────────────────────────────────
-- A configuração da empresa 2 volta para BrasilNFe com a nota ainda do Emissor Nacional: o claim
-- segue o provedor da NOTA.
-- (A trava de nota em andamento é desligada só aqui para simular a troca feita antes da nota.)
reset role;
alter table public.eva_nfse_settings disable trigger eva_nfse_settings_lock_in_flight;
update public.eva_nfse_settings set provider = 'BRASILNFE'
 where empresa_id = 'f8100000-0000-4000-8000-000000000002';
alter table public.eva_nfse_settings enable trigger eva_nfse_settings_lock_in_flight;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
create temp table nfse_en_jobs on commit drop as
  select public.eva_nfse_claim(10) as brasil, public.eva_nfse_claim(10, 'EMISSOR_NACIONAL') as nacional;
select extensions.ok(
  (select jsonb_array_length(brasil) = 1 and brasil -> 0 ->> 'empresaId' = 'f8100000-0000-4000-8000-000000000001'
     from nfse_en_jobs),
  'claim sem provedor (chamada atual da Edge) só pega empresa BrasilNFe');
select extensions.ok(
  (select jsonb_array_length(nacional) = 1 and nacional -> 0 ->> 'empresaId' = 'f8100000-0000-4000-8000-000000000002'
     and nacional -> 0 ->> 'provider' = 'EMISSOR_NACIONAL' from nfse_en_jobs),
  'claim do Emissor Nacional só pega empresa do Emissor Nacional');
select extensions.ok(
  (select jsonb_array_length(nacional) = 1 and nacional -> 0 ->> 'provider' = 'EMISSOR_NACIONAL'
     and (select provider from public.eva_nfse_settings
           where empresa_id = 'f8100000-0000-4000-8000-000000000002') = 'BRASILNFE'
     from nfse_en_jobs),
  'claim usa o provedor da nota, não o da configuração atual');
select extensions.is(
  (select nacional -> 0 -> 'emitente' from nfse_en_jobs),
  jsonb_build_object('cnpj', '12345678000195', 'inscricaoMunicipal', '12345', 'municipioIbge', '4106902',
                     'regime', 'SIMPLES_NACIONAL'),
  'o job traz o emitente');
select extensions.ok(
  (select nacional -> 0 -> 'service' ->> 'codigoTributacaoNacional' = '040101'
     and nacional -> 0 -> 'service' ->> 'codigoNbs' = '123456789'
     and nacional -> 0 ? 'accessKey' and nacional -> 0 ? 'dpsId' from nfse_en_jobs),
  'o job traz códigos nacionais, accessKey e dpsId');
select extensions.ok(
  (select i.dps_id = 'DPS4106902212345678000195' || '00001' || lpad(i.rps_number::text, 15, '0')
     and (select nacional -> 0 ->> 'dpsId' from nfse_en_jobs) = i.dps_id
     from public.eva_nfse_invoices i where i.id = 'f8a00000-0000-4000-8000-000000000002'),
  'claim do Emissor Nacional grava o id da DPS na nota antes do envio');
select extensions.throws_ok(
  $$select public.eva_nfse_claim(10, 'OUTRO')$$, '22023', null, 'provedor desconhecido é recusado');

-- ── 6. Report grava chave de acesso e id da DPS ──────────────────────────────────────────
select public.eva_nfse_report('f8a00000-0000-4000-8000-000000000002', 'ISSUED',
  jsonb_build_object('invoiceNumber', '15', 'accessKey', repeat('4', 50),
                     'dpsId', 'DPS410690221234567800019500001000000000000001'));
select public.eva_nfse_report('f8a00000-0000-4000-8000-000000000001', 'AWAITING',
  jsonb_build_object('accessKey', '123-nao-e-chave', 'dpsId', 'DPS com espaço'));
reset role;
select extensions.ok(
  (select status = 'EMITIDA' and chave_acesso = repeat('4', 50)
     and dps_id = 'DPS410690221234567800019500001000000000000001'
     from public.eva_nfse_invoices where id = 'f8a00000-0000-4000-8000-000000000002'),
  'report ISSUED grava chave de acesso e id da DPS');
select extensions.ok(
  (select chave_acesso is null and dps_id is null and phase = 'CONSULTAR'
     from public.eva_nfse_invoices where id = 'f8a00000-0000-4000-8000-000000000001'),
  'valor fora do formato é ignorado e o caminho da BrasilNFe segue igual');

-- ── 7. Tela: lista com chave e configuração por provedor ─────────────────────────────────
set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"f8000000-0000-4000-8000-0000000000c1"}', true);
select extensions.is(
  public.eva_nfse_overview('f8100000-0000-4000-8000-000000000002') -> 'invoices' -> 0 ->> 'accessKey',
  repeat('4', 50), 'a lista mostra a chave de acesso');
select extensions.throws_ok(
  $$select public.eva_nfse_settings_save('f8100000-0000-4000-8000-000000000001',
      '{"cnpjPrestador":"12345678000195","provider":"EMISSOR_NACIONAL","serieRps":"7"}'::jsonb)$$,
  '22023', 'Não é possível trocar o provedor, o CNPJ ou o município da NFS-e enquanto houver nota pendente, em consulta ou em cancelamento. Aguarde terminar e tente de novo.',
  'troca de provedor é recusada com nota pendente');
select extensions.throws_ok(
  $$select public.eva_nfse_settings_save('f8100000-0000-4000-8000-000000000001',
      '{"cnpjPrestador":"98765432000198","serieRps":"1"}'::jsonb)$$,
  '22023', null, 'troca de CNPJ é recusada com nota em consulta (evita nota duplicada)');
select extensions.throws_ok(
  $$update public.eva_nfse_settings set municipio_prestacao_ibge = '3550308'
     where empresa_id = 'f8100000-0000-4000-8000-000000000001'$$,
  '22023', null, 'UPDATE direto na tabela também não troca o município com nota em consulta');
select extensions.throws_ok(
  $$update public.eva_nfse_settings set provider = 'EMISSOR_NACIONAL'
     where empresa_id = 'f8100000-0000-4000-8000-000000000001'$$,
  '22023', null, 'UPDATE direto na tabela também não troca o provedor com nota em consulta');
-- A mesma chave em outra nota não derruba o report: grava chave_duplicada e conclui a nota.
reset role;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.eva_nfse_report('f8a00000-0000-4000-8000-000000000001', 'ISSUED',
  jsonb_build_object('invoiceNumber', '16', 'accessKey', repeat('4', 50)));
reset role;
select extensions.ok(
  (select status = 'EMITIDA' and chave_acesso is null and reason_code = 'chave_duplicada'
     from public.eva_nfse_invoices where id = 'f8a00000-0000-4000-8000-000000000001'),
  'chave repetida em outra nota: report não falha e marca chave_duplicada');
set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"f8000000-0000-4000-8000-0000000000c1"}', true);
select extensions.throws_ok(
  $$select public.eva_nfse_settings_save('f8100000-0000-4000-8000-000000000001',
      '{"cnpjPrestador":"12345678000195","provider":"EMISSOR_NACIONAL","serieRps":"A"}'::jsonb)$$,
  '22023', null, 'Emissor Nacional exige série só com números');
select extensions.ok(
  (select r ->> 'provider' = 'EMISSOR_NACIONAL' and r ->> 'codigo_nbs' = '987654321'
     from (select public.eva_nfse_settings_save('f8100000-0000-4000-8000-000000000001',
       '{"cnpjPrestador":"12345678000195","provider":"EMISSOR_NACIONAL","serieRps":"7","codigoNbs":"987654321"}'::jsonb) r) q),
  'a Diretoria escolhe o Emissor Nacional e salva o NBS');
select extensions.is(
  public.eva_nfse_settings_save('f8100000-0000-4000-8000-000000000001',
    '{"cnpjPrestador":"12345678000195","serieRps":"7"}'::jsonb) ->> 'provider',
  'EMISSOR_NACIONAL', 'tela antiga (sem provider) não troca o provedor salvo');
reset role;

-- ── 8. Apagar o certificado apaga os segredos do Vault ───────────────────────────────────
delete from private.eva_nfse_certificates where empresa_id = 'f8100000-0000-4000-8000-000000000002';
select extensions.is(
  (select count(*)::int from vault.secrets where name like 'eva_nfse/f8100000-0000-4000-8000-000000000002/%'), 0,
  'apagar o certificado (ou a empresa) não deixa pfx nem senha órfãos no Vault');

select * from extensions.finish();
rollback;
