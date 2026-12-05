begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Cruzeiro Life é produto ativo da EVA, com tudo que sai para fora desligado.
select is((select status from public.eva_products where code = 'CRUZEIRO_LIFE'), 'active',
  'Cruzeiro Life ativo');
select is((select launch_mode from public.eva_products where code = 'CRUZEIRO_LIFE'), 'external',
  'Cruzeiro Life roda fora da EVA (GestorFlow)');
select ok(
  (select not sales_enabled and not billing_enabled and not commission_enabled
   from public.eva_products where code = 'CRUZEIRO_LIFE'),
  'venda, cobrança e comissão desligadas'
);
select is(
  (select metadata -> 'externalEffects' from public.eva_products where code = 'CRUZEIRO_LIFE'),
  '{"messages": false, "billing": false, "telemedicine": false}'::jsonb,
  'mensagens, cobrança e telemedicina desligadas'
);
select is((select metadata ->> 'portfolio' from public.eva_products where code = 'CRUZEIRO_LIFE'),
  'true', 'aparece no Portfólio');

-- Ligada ao tenant da Luto no schema gestor.
select is(
  (select metadata #>> '{gestor,tenantSlug}' from public.eva_products where code = 'CRUZEIRO_LIFE'),
  'luto-cruzeiro',
  'aponta para o tenant luto-cruzeiro'
);
select is(
  (select metadata #>> '{gestor,schema}' from public.eva_products where code = 'CRUZEIRO_LIFE'),
  'gestor',
  'motor no schema gestor'
);

-- Um só cadastro.
select is((select count(*)::int from public.eva_products where code = 'CRUZEIRO_LIFE'), 1,
  'uma linha só');

select * from finish();
rollback;
