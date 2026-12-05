-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/108_luto_cpf.test.sql
-- L17: CPF da família com resumo com segredo (pepper) e cópia cifrada
-- (migration 202610190020_luto_cpf_pepper).
--
-- Prova que:
--   * o cadastro manual recusa CPF sem resumo protegido ou sem cópia cifrada,
--     inclusive o sha256 do CPF puro que a versão antiga gravava;
--   * o cadastro grava o resumo com segredo e a cópia cifrada (titular e
--     dependente);
--   * a segunda via encontra a família com o mesmo cálculo da
--     public-payment-portal: sha256("<pepper>:identifier:<cpf>");
--   * só o servidor (service_role) lê a cópia cifrada, e cada leitura fica
--     em audit_logs sem o CPF;
--   * o recálculo dos registros antigos troca o resumo, guarda a cópia
--     cifrada, deixa a linha antiga da segunda via INACTIVE (nada é apagado)
--     e não mexe em outra empresa.
--
-- Dados fictícios. O pepper aqui é de teste; a cópia cifrada é um texto no
-- formato v1.<iv>.<dados> (a cifragem de verdade é testada nas Edge Functions,
-- em _shared/person-cpf_test.ts). Roda como postgres; o papel e o JWT são
-- simulados com "set local role" e request.jwt.claims.
begin;
set local timezone to 'UTC';
select plan(52);

-- ---------------------------------------------------------------------------
-- Estrutura e permissões
-- ---------------------------------------------------------------------------
select has_function('gestor', 'create_manual_customer_family', array['jsonb'], 'cadastro manual existe');
select has_function('gestor', 'reveal_person_cpf_ciphertext', array['uuid', 'uuid', 'text', 'text'], 'leitura do CPF cifrado existe');
select has_function('gestor', 'people_cpf_rehash_candidates', array['uuid', 'text'], 'lista para recálculo existe');
select has_function('gestor', 'people_cpf_rehash_apply', array['uuid', 'uuid', 'text', 'text', 'text', 'text'], 'recálculo existe');
select is_definer('gestor', 'reveal_person_cpf_ciphertext', array['uuid', 'uuid', 'text', 'text'], 'leitura do CPF roda como SECURITY DEFINER');
select ok(
  (select bool_and('search_path=""' = any(p.proconfig)) from pg_proc p
   where p.oid in ('gestor.reveal_person_cpf_ciphertext(uuid,uuid,text,text)'::regprocedure,
                   'gestor.people_cpf_rehash_candidates(uuid,text)'::regprocedure,
                   'gestor.people_cpf_rehash_apply(uuid,uuid,text,text,text,text)'::regprocedure)),
  'funções do CPF fixam search_path vazio'
);
select ok(
  not has_function_privilege('anon', 'gestor.reveal_person_cpf_ciphertext(uuid,uuid,text,text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.reveal_person_cpf_ciphertext(uuid,uuid,text,text)', 'execute')
  and has_function_privilege('service_role', 'gestor.reveal_person_cpf_ciphertext(uuid,uuid,text,text)', 'execute'),
  'só o servidor (service_role) lê o CPF cifrado'
);
select ok(
  not has_function_privilege('anon', 'gestor.people_cpf_rehash_candidates(uuid,text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.people_cpf_rehash_candidates(uuid,text)', 'execute')
  and not has_function_privilege('anon', 'gestor.people_cpf_rehash_apply(uuid,uuid,text,text,text,text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.people_cpf_rehash_apply(uuid,uuid,text,text,text,text)', 'execute')
  and has_function_privilege('service_role', 'gestor.people_cpf_rehash_candidates(uuid,text)', 'execute')
  and has_function_privilege('service_role', 'gestor.people_cpf_rehash_apply(uuid,uuid,text,text,text,text)', 'execute'),
  'só o servidor recalcula os resumos'
);
select ok(
  not has_function_privilege('anon', 'gestor.create_manual_customer_family(jsonb)', 'execute')
  and has_function_privilege('authenticated', 'gestor.create_manual_customer_family(jsonb)', 'execute')
  and has_function_privilege('service_role', 'gestor.create_manual_customer_family(jsonb)', 'execute'),
  'cadastro manual mantém as permissões da 202610170005'
);

-- ---------------------------------------------------------------------------
-- Auxiliares (temporários)
-- ---------------------------------------------------------------------------
-- Mesmo cálculo da public-payment-portal e da _shared/person-cpf.ts.
create function pg_temp.peppered(cpf text) returns text language sql as $$
  select encode(extensions.digest('pepper-teste-108:identifier:' || cpf, 'sha256'), 'hex') $$;
create function pg_temp.legacy(cpf text) returns text language sql as $$
  select encode(extensions.digest(cpf, 'sha256'), 'hex') $$;
-- Busca da segunda via (public-payment-portal, action "request").
create function pg_temp.portal_finds(org uuid, cpf text) returns uuid language sql as $$
  select s.customer_account_id from gestor.payment_portal_subjects s
  where s.organization_id = org and s.identifier_type = 'CPF'
    and s.identifier_hash = pg_temp.peppered(cpf) and s.status = 'ACTIVE' $$;
grant execute on all functions in schema pg_temp to authenticated, service_role;

create function pg_temp.family(cpf text, cpf_hash text, cpf_ciphertext text, dependents jsonb default '[]')
returns jsonb language sql as $$
  select jsonb_build_object(
    'organizationId', '10800000-0000-4000-8000-00000000000a',
    'sellerId', '10800000-0000-4000-8000-000000000561',
    'customerOrigin', 'NEW_ACQUISITION',
    'titular', jsonb_strip_nulls(jsonb_build_object(
      'fullName', 'Maria Ficticia Teste',
      'cpf', cpf,
      'cpfHash', cpf_hash,
      'cpfCiphertext', cpf_ciphertext,
      'contacts', jsonb_build_array(jsonb_build_object(
        'kind', 'WHATSAPP', 'valueCiphertext', 'v1.Y29udGF0bw==.ZmljdGljaW8=',
        'valueHash', 'hash-contato-108', 'valueMasked', '***0000', 'isPrimary', true))
    )),
    'dependents', dependents
  ) $$;

-- ---------------------------------------------------------------------------
-- Empresas fictícias: Luto (a) e Celomar (c)
-- ---------------------------------------------------------------------------
insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('10800000-0000-4000-8000-00000000000a', 'Luto Teste 108 Ltda', 'Luto Teste 108', 'pgtap-108-luto'),
  ('10800000-0000-4000-8000-00000000000c', 'Celomar Teste 108 Ltda', 'Celomar Teste 108', 'pgtap-108-celomar');
select gestor_private.apply_default_tenant_roles('10800000-0000-4000-8000-00000000000a');
select gestor_private.apply_default_tenant_roles('10800000-0000-4000-8000-00000000000c');

insert into auth.users (id, email) values
  ('10800000-0000-4000-8000-000000000101', 'admin.luto@pgtap108.test');
insert into gestor.profiles (id, full_name) values
  ('10800000-0000-4000-8000-000000000101', 'Admin Luto 108')
on conflict (id) do update set full_name = excluded.full_name;
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('10800000-0000-4000-8000-0000000001e1', '10800000-0000-4000-8000-00000000000a', '10800000-0000-4000-8000-000000000101')
on conflict (organization_id, profile_id) do nothing;
insert into gestor.membership_roles (membership_id, role_id)
select '10800000-0000-4000-8000-0000000001e1', r.id from gestor.roles r
where r.organization_id = '10800000-0000-4000-8000-00000000000a' and r.code = 'OWNER';

insert into gestor.people (id, organization_id, full_name) values
  ('10800000-0000-4000-8000-0000000005b5', '10800000-0000-4000-8000-00000000000a', 'Vendedora Teste 108');
insert into gestor.employees (id, organization_id, membership_id, person_id) values
  ('10800000-0000-4000-8000-0000000005d1', '10800000-0000-4000-8000-00000000000a',
   '10800000-0000-4000-8000-0000000001e1', '10800000-0000-4000-8000-0000000005b5');
insert into gestor.sellers (id, organization_id, employee_id, referral_code, status) values
  ('10800000-0000-4000-8000-000000000561', '10800000-0000-4000-8000-00000000000a',
   '10800000-0000-4000-8000-0000000005d1', 'PGTAP-108', 'ACTIVE');

-- ---------------------------------------------------------------------------
-- Cadastro manual (como o administrador da Luto)
-- ---------------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims to '{"sub":"10800000-0000-4000-8000-000000000101","role":"authenticated"}';

select throws_ok(
  format('select gestor.create_manual_customer_family(%L::jsonb)', pg_temp.family('52998224725', null, null)),
  '22023', null, 'CPF sem resumo protegido é recusado (chamada direta, sem a manual-customer)'
);
select throws_ok(
  format('select gestor.create_manual_customer_family(%L::jsonb)',
    pg_temp.family('52998224725', pg_temp.legacy('52998224725'), 'v1.aXY=.ZGFkb3M=')),
  '22023', null, 'resumo sem segredo (sha256 do CPF puro, como a versão antiga) é recusado'
);
select throws_ok(
  format('select gestor.create_manual_customer_family(%L::jsonb)',
    pg_temp.family('52998224725', pg_temp.peppered('52998224725'), null)),
  '22023', null, 'CPF sem cópia cifrada é recusado'
);
select throws_ok(
  format('select gestor.create_manual_customer_family(%L::jsonb)',
    pg_temp.family('52998224725', pg_temp.peppered('52998224725'), 'v1.aXY=.ZGFkb3M=',
      '[{"fullName":"Joao Dependente Teste","cpf":"11144477735","relationship":"FILHO"}]'::jsonb)),
  '22023', null, 'dependente com CPF sem resumo protegido é recusado'
);
select is(
  (select count(*)::integer from gestor.people where organization_id = '10800000-0000-4000-8000-00000000000a' and cpf_last4 is not null),
  0,
  'nada foi gravado pelas tentativas recusadas'
);

select lives_ok(
  format('select gestor.create_manual_customer_family(%L::jsonb)',
    pg_temp.family('52998224725', pg_temp.peppered('52998224725'), 'v1.dGl0dWxhcg==.Y3BmLWNpZnJhZG8=',
      jsonb_build_array(
        jsonb_build_object('fullName', 'Joao Dependente Teste', 'cpf', '11144477735', 'relationship', 'FILHO',
          'cpfHash', pg_temp.peppered('11144477735'), 'cpfCiphertext', 'v1.ZGVw.Y3BmLWNpZnJhZG8='),
        jsonb_build_object('fullName', 'Ana Dependente Teste', 'relationship', 'CONJUGE')))),
  'cadastro com resumo protegido e cópia cifrada funciona'
);
reset role;
set local request.jwt.claims to '';

select is(
  (select cpf_hash from gestor.people where organization_id = '10800000-0000-4000-8000-00000000000a' and full_name = 'Maria Ficticia Teste'),
  pg_temp.peppered('52998224725'),
  'titular gravado com o resumo com segredo'
);
select isnt(
  (select cpf_hash from gestor.people where organization_id = '10800000-0000-4000-8000-00000000000a' and full_name = 'Maria Ficticia Teste'),
  pg_temp.legacy('52998224725'),
  'titular não tem mais o resumo sem segredo'
);
select is(
  (select encrypted_private_data from gestor.people where organization_id = '10800000-0000-4000-8000-00000000000a' and full_name = 'Maria Ficticia Teste'),
  'v1.dGl0dWxhcg==.Y3BmLWNpZnJhZG8=',
  'titular gravado com a cópia cifrada'
);
select is(
  (select cpf_last4 from gestor.people where organization_id = '10800000-0000-4000-8000-00000000000a' and full_name = 'Maria Ficticia Teste'),
  '4725',
  'titular guarda só os 4 últimos dígitos em claro'
);
select ok(
  (select cpf_hash = pg_temp.peppered('11144477735') and encrypted_private_data = 'v1.ZGVw.Y3BmLWNpZnJhZG8='
   from gestor.people where organization_id = '10800000-0000-4000-8000-00000000000a' and full_name = 'Joao Dependente Teste'),
  'dependente com CPF gravado com resumo com segredo e cópia cifrada'
);
select ok(
  (select cpf_hash is null and encrypted_private_data is null
   from gestor.people where organization_id = '10800000-0000-4000-8000-00000000000a' and full_name = 'Ana Dependente Teste'),
  'dependente sem CPF continua sem resumo'
);
select is(
  (select count(*)::integer from gestor.people p
   where p.organization_id = '10800000-0000-4000-8000-00000000000a'
     and p.cpf_last4 is not null
     and (p.encrypted_private_data ~ '52998224725|11144477735' or p.cpf_hash ~ '52998224725|11144477735')),
  0,
  'o CPF em claro não aparece em people'
);

-- Mesmo CPF de novo: a duplicidade agora é detectada pelo resumo com segredo.
set local role authenticated;
set local request.jwt.claims to '{"sub":"10800000-0000-4000-8000-000000000101","role":"authenticated"}';
select throws_ok(
  format('select gestor.create_manual_customer_family(%L::jsonb)',
    pg_temp.family('52998224725', pg_temp.peppered('52998224725'), 'v1.b3V0cm8=.Y3BmLWNpZnJhZG8=')),
  '23505', null, 'CPF repetido na mesma empresa é recusado'
);
reset role;
set local request.jwt.claims to '';

-- ---------------------------------------------------------------------------
-- Segunda via encontra a família
-- ---------------------------------------------------------------------------
select lives_ok(
  $$select gestor.rebuild_payment_portal_subjects('10800000-0000-4000-8000-00000000000a')$$,
  'segunda via remonta a lista de documentos'
);
select is(
  pg_temp.portal_finds('10800000-0000-4000-8000-00000000000a', '52998224725'),
  (select ca.id from gestor.customer_accounts ca
   join gestor.households h on h.id = ca.household_id
   join gestor.people p on p.id = h.primary_person_id
   where p.full_name = 'Maria Ficticia Teste'),
  'segunda via encontra a família pelo CPF do titular (mesmo cálculo da public-payment-portal)'
);
select is(
  pg_temp.portal_finds('10800000-0000-4000-8000-00000000000c', '52998224725'),
  null::uuid,
  'segunda via de outra empresa não encontra a família da Luto'
);

-- ---------------------------------------------------------------------------
-- Leitura da cópia cifrada só pelo servidor, com auditoria
-- ---------------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims to '{"sub":"10800000-0000-4000-8000-000000000101","role":"authenticated"}';
select throws_ok(
  format($$select gestor.reveal_person_cpf_ciphertext('10800000-0000-4000-8000-00000000000a', %L, 'ASAAS_CUSTOMER')$$,
    (select id from gestor.people where full_name = 'Maria Ficticia Teste')),
  '42501', null, 'usuário logado (nem o dono) não lê o CPF cifrado'
);
reset role;
-- O anon não tem SELECT em gestor.people (20261024250000): o id sai antes da troca de papel.
select set_config('eva_test.person_108', (select id::text from gestor.people where full_name = 'Maria Ficticia Teste'), true);
set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select throws_ok(
  format($$select gestor.reveal_person_cpf_ciphertext('10800000-0000-4000-8000-00000000000a', %L, 'ASAAS_CUSTOMER')$$,
    current_setting('eva_test.person_108')),
  '42501', null, 'visitante não lê o CPF cifrado'
);
reset role;

set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select is(
  gestor.reveal_person_cpf_ciphertext('10800000-0000-4000-8000-00000000000a',
    (select id from gestor.people where full_name = 'Maria Ficticia Teste'), 'ASAAS_CUSTOMER', 'req-108-asaas'),
  'v1.dGl0dWxhcg==.Y3BmLWNpZnJhZG8=',
  'servidor lê a cópia cifrada para criar o cliente no Asaas'
);
select is(
  gestor.reveal_person_cpf_ciphertext('10800000-0000-4000-8000-00000000000a',
    (select id from gestor.people where full_name = 'Joao Dependente Teste'), 'LSX_LIFE_ACTIVATION', 'req-108-lsx'),
  'v1.ZGVw.Y3BmLWNpZnJhZG8=',
  'servidor lê a cópia cifrada para ativar a vida na LSX'
);
select throws_ok(
  format($$select gestor.reveal_person_cpf_ciphertext('10800000-0000-4000-8000-00000000000a', %L, 'MARKETING')$$,
    (select id from gestor.people where full_name = 'Maria Ficticia Teste')),
  '22023', null, 'finalidade fora da lista é recusada'
);
select throws_ok(
  format($$select gestor.reveal_person_cpf_ciphertext('10800000-0000-4000-8000-00000000000c', %L, 'ASAAS_CUSTOMER')$$,
    (select id from gestor.people where full_name = 'Maria Ficticia Teste')),
  'P0002', null, 'pessoa da Luto não é lida pelo id de outra empresa'
);
reset role;
set local request.jwt.claims to '';

select is(
  (select count(*)::integer from gestor.audit_logs
   where organization_id = '10800000-0000-4000-8000-00000000000a'
     and source = 'reveal_person_cpf_ciphertext' and operation = 'EXPORT' and table_name = 'people'),
  2,
  'cada leitura do CPF ficou em audit_logs'
);
select is(
  (select metadata->>'purpose' from gestor.audit_logs where request_id = 'req-108-lsx'),
  'LSX_LIFE_ACTIVATION',
  'auditoria guarda a finalidade e o request id'
);
select is(
  (select count(*)::integer from gestor.audit_logs
   where organization_id = '10800000-0000-4000-8000-00000000000a'
     and (coalesce(metadata::text, '') || coalesce(new_data::text, '') || coalesce(old_data::text, ''))
       ~ '52998224725|11144477735'),
  0,
  'nenhuma linha de auditoria guarda o CPF em claro'
);
select is(
  (select count(*)::integer from gestor.audit_logs
   where organization_id = '10800000-0000-4000-8000-00000000000a'
     and source = 'reveal_person_cpf_ciphertext'
     and (coalesce(metadata::text, '') || coalesce(new_data::text, '')) ~ 'v1\.'),
  0,
  'auditoria da leitura não guarda a cópia cifrada'
);

-- ---------------------------------------------------------------------------
-- Recálculo dos registros antigos
-- ---------------------------------------------------------------------------
-- Família antiga da Luto (gravada pela versão anterior: sha256 do CPF puro e
-- sem cópia cifrada), já com linha na segunda via. Uma pessoa antiga com o
-- mesmo CPF da Maria (vai dar conflito) e uma pessoa do Celomar.
insert into gestor.people (id, organization_id, full_name, cpf_hash, cpf_last4, source) values
  ('10800000-0000-4000-8000-000000000a01', '10800000-0000-4000-8000-00000000000a', 'Titular Antigo Teste', pg_temp.legacy('39053344705'), '4705', 'MANUAL'),
  ('10800000-0000-4000-8000-000000000a02', '10800000-0000-4000-8000-00000000000a', 'Duplicada Antiga Teste', pg_temp.legacy('52998224725'), '4725', 'MANUAL'),
  ('10800000-0000-4000-8000-000000000c01', '10800000-0000-4000-8000-00000000000c', 'Cliente Celomar Teste', 'hash-celomar-108', '0001', 'IMPORT');
insert into gestor.person_contacts (organization_id, person_id, kind, value_ciphertext, value_hash, value_masked, is_primary) values
  ('10800000-0000-4000-8000-00000000000a', '10800000-0000-4000-8000-000000000a01', 'EMAIL', 'v1.ZQ==.ZW1haWw=', 'hash-email-108', 'ti***@exemplo.test', true);
insert into gestor.households (id, organization_id, display_name, primary_person_id) values
  ('10800000-0000-4000-8000-000000000a11', '10800000-0000-4000-8000-00000000000a', 'Família Antiga Teste', '10800000-0000-4000-8000-000000000a01');
insert into gestor.household_members (household_id, person_id, relationship, is_primary) values
  ('10800000-0000-4000-8000-000000000a11', '10800000-0000-4000-8000-000000000a01', 'TITULAR', true);
insert into gestor.customer_accounts (id, organization_id, account_kind, household_id, display_name) values
  ('10800000-0000-4000-8000-000000000a21', '10800000-0000-4000-8000-00000000000a', 'HOUSEHOLD', '10800000-0000-4000-8000-000000000a11', 'Família Antiga Teste');
select gestor.rebuild_payment_portal_subjects('10800000-0000-4000-8000-00000000000a');

select is(
  pg_temp.portal_finds('10800000-0000-4000-8000-00000000000a', '39053344705'),
  null::uuid,
  'antes do recálculo a segunda via não encontra a família antiga (o problema)'
);

set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select is(
  (select count(*)::integer from gestor.people_cpf_rehash_candidates('10800000-0000-4000-8000-00000000000a', 'req-108-lista')),
  4,
  'lista para recálculo traz as pessoas com CPF da empresa (2 novas e 2 antigas)'
);
select is(
  (select count(*)::integer from gestor.people_cpf_rehash_candidates('10800000-0000-4000-8000-00000000000a', 'req-108-lista')
   where person_id = '10800000-0000-4000-8000-000000000c01'),
  0,
  'lista da Luto não traz pessoa do Celomar'
);
select throws_ok(
  $$select gestor.people_cpf_rehash_apply('10800000-0000-4000-8000-00000000000a', '10800000-0000-4000-8000-000000000a01',
    'x', 'resumo-invalido')$$,
  '22023', null, 'resumo novo fora do formato é recusado'
);
select is(
  gestor.people_cpf_rehash_apply('10800000-0000-4000-8000-00000000000c', '10800000-0000-4000-8000-000000000a01',
    pg_temp.legacy('39053344705'), pg_temp.peppered('39053344705'), 'v1.YW50aWdv.Y3BmLWNpZnJhZG8=', 'req-108-x')->>'status',
  'STALE',
  'recálculo pelo id de outra empresa não mexe na pessoa'
);
select is(
  gestor.people_cpf_rehash_apply('10800000-0000-4000-8000-00000000000a', '10800000-0000-4000-8000-000000000a01',
    pg_temp.legacy('39053344705'), pg_temp.peppered('39053344705'), 'v1.YW50aWdv.Y3BmLWNpZnJhZG8=', 'req-108-rehash')->>'status',
  'UPDATED',
  'recálculo troca o resumo e guarda a cópia cifrada'
);
select is(
  gestor.people_cpf_rehash_apply('10800000-0000-4000-8000-00000000000a', '10800000-0000-4000-8000-000000000a01',
    pg_temp.peppered('39053344705'), pg_temp.peppered('39053344705'), 'v1.b3V0cmE=.Y3BmLWNpZnJhZG8=', 'req-108-de-novo')->>'status',
  'UNCHANGED',
  'rodar de novo não muda nada (nem troca a cópia cifrada já gravada)'
);
select is(
  gestor.people_cpf_rehash_apply('10800000-0000-4000-8000-00000000000a', '10800000-0000-4000-8000-000000000a01',
    pg_temp.legacy('39053344705'), pg_temp.peppered('39053344705'), null, 'req-108-velho')->>'status',
  'STALE',
  'resumo esperado desatualizado não sobrescreve'
);
select is(
  gestor.people_cpf_rehash_apply('10800000-0000-4000-8000-00000000000a', '10800000-0000-4000-8000-000000000a02',
    pg_temp.legacy('52998224725'), pg_temp.peppered('52998224725'), 'v1.ZHVw.Y3BmLWNpZnJhZG8=', 'req-108-dup')->>'status',
  'CONFLICT',
  'CPF que já existe com o resumo novo fica para revisão (sem erro)'
);
select lives_ok(
  $$select gestor.rebuild_payment_portal_subjects('10800000-0000-4000-8000-00000000000a')$$,
  'segunda via remonta depois do recálculo'
);
reset role;
set local request.jwt.claims to '';

select ok(
  (select cpf_hash = pg_temp.peppered('39053344705') and encrypted_private_data = 'v1.YW50aWdv.Y3BmLWNpZnJhZG8='
   from gestor.people where id = '10800000-0000-4000-8000-000000000a01'),
  'pessoa antiga ficou com resumo com segredo e cópia cifrada'
);
select is(
  pg_temp.portal_finds('10800000-0000-4000-8000-00000000000a', '39053344705'),
  '10800000-0000-4000-8000-000000000a21'::uuid,
  'depois do recálculo a segunda via encontra a família antiga'
);
select is(
  (select status from gestor.payment_portal_subjects
   where organization_id = '10800000-0000-4000-8000-00000000000a' and identifier_hash = pg_temp.legacy('39053344705')),
  'INACTIVE',
  'a linha antiga da segunda via não é apagada: fica INACTIVE'
);
select ok(
  (select cpf_hash = pg_temp.legacy('52998224725') and encrypted_private_data is null
   from gestor.people where id = '10800000-0000-4000-8000-000000000a02'),
  'pessoa em conflito ficou como estava'
);
select ok(
  (select cpf_hash = 'hash-celomar-108' from gestor.people where id = '10800000-0000-4000-8000-000000000c01'),
  'pessoa do Celomar não foi tocada'
);
select is(
  (select count(*)::integer from gestor.audit_logs
   where organization_id = '10800000-0000-4000-8000-00000000000a'
     and source = 'people_cpf_rehash_apply' and operation = 'UPDATE' and record_id = '10800000-0000-4000-8000-000000000a01'),
  1,
  'recálculo ficou em audit_logs'
);

select * from finish();
rollback;
