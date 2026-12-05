-- API MobiMedical, resto: grants, RLS e colunas das novas RPCs (20261110330000).
begin;

create extension if not exists pgtap with schema extensions;

select plan(12);

select has_table('private', 'eva_api_mm_batches', 'lotes ficam em private');
select ok(
  (select relrowsecurity from pg_class where oid = 'private.eva_api_mm_batches'::regclass)
  and not has_table_privilege('service_role', 'private.eva_api_mm_batches', 'SELECT'),
  'lotes têm RLS e ninguém lê direto'
);
select has_column('private', 'eva_api_mm_lives', 'suspended_at', 'vida guarda a suspensão');

select ok(
  (select bool_and(
      has_function_privilege('service_role', p.oid, 'EXECUTE')
      and not has_function_privilege('authenticated', p.oid, 'EXECUTE')
      and not has_function_privilege('anon', p.oid, 'EXECUTE'))
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.proname in ('eva_api_mm_companies_list', 'eva_api_mm_company_get',
        'eva_api_mm_life_suspend', 'eva_api_mm_life_reactivate', 'eva_api_mm_life_batch_create',
        'eva_api_mm_life_batch_get', 'eva_api_mm_company_usage', 'eva_api_mm_company_invoices')),
  'as 8 RPCs novas são só do service_role'
);
select is(
  (select count(*)::int from pg_proc where pronamespace = 'public'::regnamespace
    and proname in ('eva_api_mm_companies_list', 'eva_api_mm_company_get',
      'eva_api_mm_life_suspend', 'eva_api_mm_life_reactivate', 'eva_api_mm_life_batch_create',
      'eva_api_mm_life_batch_get', 'eva_api_mm_company_usage', 'eva_api_mm_company_invoices')),
  8,
  'as 8 RPCs existem'
);
select ok(
  not has_function_privilege('authenticated', 'private.eva_api_mm_company_json(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated',
    'private.eva_api_mm_life_add_core(private.sg_lives_links, uuid, text, text, text, text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_api_mm_company_json(uuid)', 'EXECUTE'),
  'helpers novos são internos'
);
select ok(
  (select bool_and(p.proconfig @> array['search_path=""'])
    from pg_proc p
    where p.proname in ('eva_api_mm_companies_list', 'eva_api_mm_company_get',
      'eva_api_mm_life_suspend', 'eva_api_mm_life_reactivate', 'eva_api_mm_life_batch_create',
      'eva_api_mm_life_batch_get', 'eva_api_mm_company_usage', 'eva_api_mm_company_invoices',
      'eva_api_mm_company_json', 'eva_api_mm_life_add_core')),
  'funções novas fixam search_path vazio'
);

-- Sem vínculo de empresa, tudo responde "não encontrado" (credencial e empresa aleatórias).
select is(
  public.eva_api_mm_company_get(gen_random_uuid(), gen_random_uuid(), gen_random_uuid()),
  '{"error":"company_not_found"}'::jsonb,
  'empresa sem vínculo: não encontrada'
);
select is(
  public.eva_api_mm_company_usage(gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), '2026-11'),
  '{"error":"company_not_found"}'::jsonb,
  'uso de empresa sem vínculo: não encontrada'
);
select is(
  public.eva_api_mm_life_batch_get(gen_random_uuid(), gen_random_uuid(), gen_random_uuid()),
  '{"error":"batch_not_found"}'::jsonb,
  'lote inexistente: não encontrado'
);
select is(
  public.eva_api_mm_life_suspend(gen_random_uuid(), gen_random_uuid(), gen_random_uuid(),
    'chave-teste-0000001', repeat('a', 64), null),
  '{"error":"life_not_found"}'::jsonb,
  'suspender vida alheia: não encontrada'
);
select is(
  (select count(*)::int from public.eva_api_mm_companies_list(gen_random_uuid(), gen_random_uuid(), 10, null)
    as r, jsonb_array_elements(r -> 'data')),
  0,
  'credencial sem empresa vê lista vazia'
);

select * from finish();
rollback;
