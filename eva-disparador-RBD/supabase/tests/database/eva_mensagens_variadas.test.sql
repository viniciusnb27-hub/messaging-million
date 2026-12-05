-- Isolated synthetic coverage for the Mensagens variadas schema and RPC boundary.
-- The enclosing transaction is rolled back; no real contact or provider is used.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('f8080000-0000-4000-8000-000000000001', 'mv-editor@example.invalid'),
  ('f8080000-0000-4000-8000-000000000002', 'mv-reader@example.invalid');
insert into public.crm_empresas(id, name, slug) values
  ('f8080000-0000-4000-8000-000000000010', 'Mensagens variadas fixture', 'mensagens-variadas-fixture');
insert into public.pipelines(id, name, owner_id, empresa_id, product_key) values
  ('f8080000-0000-4000-8000-000000000020', 'Pipeline fixture', 'f8080000-0000-4000-8000-000000000001',
   'f8080000-0000-4000-8000-000000000010', 'mobimedical');
insert into public.pipeline_stages(id, pipeline_id, empresa_id, name, position) values
  ('f8080000-0000-4000-8000-000000000021', 'f8080000-0000-4000-8000-000000000020',
   'f8080000-0000-4000-8000-000000000010', 'Novo', 0);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('f8080000-0000-4000-8000-000000000010', 'f8080000-0000-4000-8000-000000000001', 'campaign_approver', true),
  ('f8080000-0000-4000-8000-000000000010', 'f8080000-0000-4000-8000-000000000002', 'seller', true);

create function pg_temp.act_as(p_user uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
end;
$$;

select ok(not private.eva_mv_flag('f8080000-0000-4000-8000-000000000010'), 'feature flag defaults off');
select ok((select relrowsecurity from pg_class where oid = 'public.eva_mv_segmentos'::regclass), 'segments use RLS');
select ok((select relrowsecurity from pg_class where oid = 'public.eva_mv_pecas'::regclass), 'pieces use RLS');
select ok((select relrowsecurity from pg_class where oid = 'public.eva_mv_peca_versoes'::regclass), 'version history uses RLS');
select ok((select relrowsecurity from pg_class where oid = 'public.eva_mv_composicoes'::regclass), 'compositions use RLS');
select ok(not has_table_privilege('authenticated', 'public.eva_mv_pecas', 'INSERT'), 'authenticated cannot bypass editor RPCs');
select ok(not has_table_privilege('authenticated', 'public.eva_mv_pecas', 'UPDATE'), 'authenticated cannot mutate pieces directly');
select ok(not has_function_privilege('anon', 'public.eva_mv_biblioteca_inicializar(uuid,jsonb,jsonb)', 'EXECUTE'), 'anon cannot initialize the library');
select ok(has_function_privilege('authenticated', 'public.eva_mv_biblioteca_inicializar(uuid,jsonb,jsonb)', 'EXECUTE'), 'signed-in editors reach the guarded initializer');
select ok(not has_function_privilege('authenticated', 'public.eva_mv_registrar_composicao(uuid,uuid,uuid,uuid,text,text,jsonb,uuid[],text,text)', 'EXECUTE'), 'browser cannot register sends');
select ok(has_function_privilege('service_role', 'public.eva_mv_registrar_composicao(uuid,uuid,uuid,uuid,text,text,jsonb,uuid[],text,text)', 'EXECUTE'), 'send worker can register compositions');
select ok(not has_function_privilege('authenticated', 'public.eva_mv_registrar_resposta(uuid)', 'EXECUTE'), 'browser cannot register replies');

select pg_temp.act_as('f8080000-0000-4000-8000-000000000002');
select throws_ok(
  $$select public.eva_mv_biblioteca_inicializar(
    'f8080000-0000-4000-8000-000000000010',
    '[{"slug":"mei_beauty","nome":"Beleza","audiencia":"mei"}]'::jsonb,
    '[{"segmento":"mei_beauty","etapa":"abertura","parte":"saudacao","texto":"Oi, aqui é a Eva da MobiMedical. SAIR"}]'::jsonb)$$,
  '42501', 'Só a Diretoria e o gestor de marketing editam a biblioteca.', 'seller cannot seed or edit');

select pg_temp.act_as('f8080000-0000-4000-8000-000000000001');
select throws_ok(
  $$select public.eva_mv_biblioteca_inicializar(
    'f8080000-0000-4000-8000-000000000010',
    '[{"slug":"mei_beauty","nome":"Beleza","audiencia":"mei"}]'::jsonb,
    '[{"segmento":"missing_segment","etapa":"abertura","parte":"saudacao","texto":"Oi, aqui é a Eva da MobiMedical. SAIR"}]'::jsonb)$$,
  '22023', 'Uma peça aponta para um segmento que não está na biblioteca inicial.', 'initializer rejects a piece outside its segment batch');

select is(
  public.eva_mv_biblioteca_inicializar(
    'f8080000-0000-4000-8000-000000000010',
    '[{"slug":"mei_beauty","nome":"Beleza e estética","audiencia":"mei","cnaes":["9602"],"ordem":1,"horarios":[{"inicio":"08:00","fim":"11:00"}]}]'::jsonb,
    '[{"segmento":"mei_beauty","etapa":"abertura","parte":"saudacao","texto":"Oi, aqui é a Eva da MobiMedical. SAIR"}]'::jsonb)->>'pecas',
  '1', 'initializer stores a synthetic piece');
select is((select status from public.eva_mv_pecas where empresa_id = 'f8080000-0000-4000-8000-000000000010'),
  'aguardando_aprovacao', 'initial pieces wait for owner approval');
select is((select count(*)::int from public.eva_mv_peca_versoes where empresa_id = 'f8080000-0000-4000-8000-000000000010'),
  1, 'initial piece creates immutable version history');

insert into public.crm_leads(id, pipeline_id, stage_id, empresa_id, contact_name, contact_number)
values ('f8080000-0000-4000-8000-000000000030', 'f8080000-0000-4000-8000-000000000020',
  'f8080000-0000-4000-8000-000000000021', 'f8080000-0000-4000-8000-000000000010',
  'Lead sintético', '5541999000000');
insert into public.eva_mv_composicoes(
  id, empresa_id, contact_id, segmento_slug, formato, seed, registro, peca_ids, simhash, texto_hash,
  respondeu_em, lead_id)
values ('f8080000-0000-4000-8000-000000000040', 'f8080000-0000-4000-8000-000000000010',
  'f8080000-0000-4000-8000-000000000041', 'mei_beauty', 1, 'synthetic-lead-seed', '{"seed":"synthetic-lead-seed"}',
  array[(select id from public.eva_mv_pecas where empresa_id = 'f8080000-0000-4000-8000-000000000010')],
  'synthetic-simhash', 'synthetic-text-hash', now(), 'f8080000-0000-4000-8000-000000000030');
update public.crm_leads set lifecycle_status = 'converted' where id = 'f8080000-0000-4000-8000-000000000030';
select ok((select vendeu_em is not null from public.eva_mv_composicoes where id = 'f8080000-0000-4000-8000-000000000040'),
  'converting the attributed CRM lead marks its composition as a sale');
update public.eva_mv_composicoes set vendeu_em = '2026-01-01 12:00:00+00' where id = 'f8080000-0000-4000-8000-000000000040';
update public.crm_leads set lifecycle_status = 'active' where id = 'f8080000-0000-4000-8000-000000000030';
update public.crm_leads set lifecycle_status = 'converted' where id = 'f8080000-0000-4000-8000-000000000030';
select is((select vendeu_em from public.eva_mv_composicoes where id = 'f8080000-0000-4000-8000-000000000040'),
  '2026-01-01 12:00:00+00'::timestamptz, 'repeated conversion preserves first sale timestamp');
select throws_ok(
  $$update public.eva_mv_peca_versoes set texto_depois = 'alterado' where empresa_id = 'f8080000-0000-4000-8000-000000000010'$$,
  '42501', 'O histórico de versões não pode ser alterado nem apagado.', 'version history rejects updates');
select throws_ok(
  $$delete from public.eva_mv_peca_versoes where empresa_id = 'f8080000-0000-4000-8000-000000000010'$$,
  '42501', 'O histórico de versões não pode ser alterado nem apagado.', 'version history rejects deletes');
select throws_ok(
  $$select public.eva_mv_biblioteca_inicializar(
    'f8080000-0000-4000-8000-000000000010',
    '[{"slug":"mei_beauty","nome":"Beleza e estética","audiencia":"mei"}]'::jsonb,
    '[{"segmento":"mei_beauty","etapa":"abertura","parte":"saudacao","texto":"Oi, aqui é a Eva da MobiMedical. SAIR"}]'::jsonb)$$,
  '23505', 'A biblioteca já tem segmentos ou peças.', 'initializer cannot duplicate a seeded library');

select ok(private.eva_mv_texto_ok('Oi, clique aqui: https://example.invalid', 'abertura') is not null, 'opening piece rejects links');
select ok(private.eva_mv_texto_ok('Oi, custa R$ 20', 'abertura') is not null, 'opening piece rejects price');
select ok(private.eva_mv_texto_ok('Oi, consulta grátis', 'abertura') is not null, 'opening piece rejects free offer');
select ok(private.eva_mv_texto_ok('Oi, aqui é a Eva da MobiMedical. SAIR', 'abertura') is null, 'opening piece accepts a compliant synthetic fragment');

-- The library tab calls eva_mv_arvore as the signed-in member, not as the owner.
select pg_temp.act_as('f8080000-0000-4000-8000-000000000002');
set local role authenticated;
select lives_ok($$select public.eva_mv_arvore('f8080000-0000-4000-8000-000000000010')$$, 'member reads the library tree');
select is((public.eva_mv_arvore('f8080000-0000-4000-8000-000000000010')->>'ligado')::boolean, false, 'tree reports the flag off');
select lives_ok($$select public.eva_mv_peca_historico(gen_random_uuid())$$, 'member reads a piece history');
select pg_temp.act_as('f8080000-0000-4000-8000-0000000000ff');
select throws_ok($$select public.eva_mv_arvore('f8080000-0000-4000-8000-000000000010')$$,
  '42501', 'Sem acesso à biblioteca desta empresa.', 'outsider cannot read the library tree');
reset role;
select ok(not has_function_privilege('authenticated', 'private.eva_mv_flag(uuid)', 'EXECUTE'), 'raw flag stays worker-only');

-- Formato 8 (saudação, depois quem fala): seed de peças novas em empresa isolada.
insert into public.crm_empresas(id, name, slug) values
  ('f8080000-0000-4000-8000-000000000011', 'Formato 8 fixture', 'formato-8-fixture');
insert into public.eva_mv_segmentos(empresa_id, produto, slug, nome, audiencia) values
  ('f8080000-0000-4000-8000-000000000011', 'mobimedical', 'mei_generico', 'MEI genérico', 'mei'),
  ('f8080000-0000-4000-8000-000000000011', 'mobimedical', 'b2b_generico', 'B2B genérico', 'b2b');
select ok(not has_function_privilege('authenticated', 'private.eva_mv_seed_abertura_eva(uuid,text)', 'EXECUTE'), 'formato 8 seed is not callable by the browser');
select ok(private.eva_mv_seed_abertura_eva('f8080000-0000-4000-8000-000000000011', 'mobimedical') > 0, 'formato 8 seed inserts pieces');
select is(private.eva_mv_seed_abertura_eva('f8080000-0000-4000-8000-000000000011', 'mobimedical'), 0, 'formato 8 seed is idempotent');
select ok((select count(*) from public.eva_mv_pecas
  where empresa_id = 'f8080000-0000-4000-8000-000000000011' and segmento_slug = 'mei_generico'
    and parte = 'saudacao' and etapa = 'abertura') >= 30, 'at least 30 greeting pieces per generic segment');
select ok(private.eva_mv_seed_abertura_eva('f8080000-0000-4000-8000-000000000011', 'freemobi') > 0, 'formato 8 seed also fills freemobi');
select ok((select count(*) from public.eva_mv_pecas
  where empresa_id = 'f8080000-0000-4000-8000-000000000011' and produto = 'freemobi' and parte = 'saudacao') >= 30, 'freemobi gets its own greeting pieces');
select throws_ok($$select private.eva_mv_seed_abertura_eva('f8080000-0000-4000-8000-000000000011', 'outro')$$, '22023', 'produto_invalido', 'unknown product is refused');
select ok(exists (select 1 from pg_constraint where conname = 'blast_campaigns_mv_formatos_check')
  and exists (select 1 from pg_constraint where conname = 'blast_campaigns_mv_marca_check'), 'campaign format and brand are validated');
select is((select count(*)::int from public.eva_mv_pecas
  where empresa_id = 'f8080000-0000-4000-8000-000000000011' and status <> 'aguardando_aprovacao'),
  0, 'formato 8 pieces all wait for owner approval');
select is((select count(*)::int from public.eva_mv_pecas
  where empresa_id = 'f8080000-0000-4000-8000-000000000011' and texto ~ '[0-9]'),
  0, 'no formato 8 piece has a digit');
select is((select count(*)::int from public.eva_mv_pecas
  where empresa_id = 'f8080000-0000-4000-8000-000000000011' and parte = 'gancho' and texto ~ '\?'),
  0, 'light hooks never ask a question');
select ok((select count(distinct texto) from public.eva_mv_pecas
  where empresa_id = 'f8080000-0000-4000-8000-000000000011' and parte = 'gancho') >= 9, 'activity, city and trade-name hooks exist');
select is((select count(*)::int from public.eva_mv_pecas
  where empresa_id = 'f8080000-0000-4000-8000-000000000011' and texto ~* '(link|http|gr[aá]tis|ganhou)'),
  0, 'no formato 8 piece has a link or a promise');

select * from extensions.finish();
rollback;
