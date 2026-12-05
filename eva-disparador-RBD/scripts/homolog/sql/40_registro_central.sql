-- Seed da homologação EVA, parte 40: registro central de clientes e
-- instâncias por produto (PRs #595, #599, #625).
--
-- Parte opcional: se o registro ainda não está no main, ela só avisa e sai.
-- Empresas clientes fictícias (as mesmas que as partes 50 e 60 usam):
--   hid(1, 1) Celomar (homologação)         -> GESTORFLOW
--   hid(1, 2) Luto Cruzeiro do Sul (homol.) -> GESTORFLOW (Cruzeiro Life)
--   hid(1, 3..5) restaurantes fictícios     -> MOBIPEDIDOS
-- A operadora é a empresa MobiMedical da homologação (onde o C-Level entra).
-- Instâncias nascem "pilot" e ligadas só aqui, para dar para ver as telas.

do $registro$
declare
  v_matriz uuid := pg_temp.empresa_mm();
  v_clevel uuid := pg_temp.hid(2, 1);
  v_gestorflow uuid;
  v_pedidos uuid;
  v_cli record;
begin
  -- Empresas clientes existem com ou sem o registro: as partes 50 e 60
  -- também usam essas empresas.
  insert into public.crm_empresas (id, name, slug, active) values
    (pg_temp.hid(1, 1), 'Celomar (homologação)', 'homolog-celomar', true),
    (pg_temp.hid(1, 2), 'Luto Cruzeiro do Sul (homologação)', 'homolog-luto-cruzeiro', true),
    (pg_temp.hid(1, 3), 'Pizzaria Bella Teste (fictícia)', 'homolog-pizzaria-bella', true),
    (pg_temp.hid(1, 4), 'Hamburgueria Exemplo (fictícia)', 'homolog-hamburgueria-exemplo', true),
    (pg_temp.hid(1, 5), 'Sushi Demo (fictício)', 'homolog-sushi-demo', true)
  on conflict (id) do nothing;

  insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
    (pg_temp.hid(1, 1), pg_temp.hid(2, 8), 'admin', '{}', true),
    (pg_temp.hid(1, 2), pg_temp.hid(2, 9), 'admin', '{}', true),
    (pg_temp.hid(1, 3), pg_temp.hid(2, 10), 'admin', '{}', true)
  on conflict (empresa_id, user_id) do update set active = true;

  if to_regclass('private.eva_product_tenants') is null then
    raise notice 'PULADO 40_registro_central: registro central (#595) ainda não está neste banco';
    return;
  end if;

  select id into v_gestorflow from public.eva_products where code = 'GESTORFLOW';
  select id into v_pedidos from public.eva_products where code = 'MOBIPEDIDOS';
  if v_gestorflow is null or v_pedidos is null then
    raise notice 'PULADO 40_registro_central: produtos GESTORFLOW/MOBIPEDIDOS ausentes';
    return;
  end if;

  for v_cli in
    select * from (values
      (1, v_gestorflow, 'celomar', 'Celomar (homologação)'),
      (2, v_gestorflow, 'luto-cruzeiro', 'Luto Cruzeiro do Sul (homologação)'),
      (3, v_pedidos, 'pizzaria-bella', 'Pizzaria Bella Teste'),
      (4, v_pedidos, 'hamburgueria-exemplo', 'Hamburgueria Exemplo'),
      (5, v_pedidos, 'sushi-demo', 'Sushi Demo')
    ) as c(n, product_id, slug, nome)
  loop
    insert into private.eva_product_tenants (
      id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
      branding, metadata, created_by
    ) values (
      pg_temp.hid(60, v_cli.n), v_cli.product_id, v_matriz, pg_temp.hid(1, v_cli.n), v_cli.slug, v_cli.nome,
      'pilot', true, '{}'::jsonb, '{"homologSeed":true}'::jsonb, v_clevel
    ) on conflict (id) do nothing;
  end loop;

  -- Liga/desliga por produto (#599): ligado na homologação.
  if to_regclass('private.eva_product_switches') is not null then
    insert into private.eva_product_switches (product_id, enabled, reason, changed_by, changed_at)
    select p, true, 'Seed da homologação', v_clevel, now()
    from unnest(array[v_gestorflow, v_pedidos]) p
    on conflict (product_id) do nothing;
  end if;

  -- Conta de cobrança da plataforma em sandbox (#625). A chave não existe
  -- aqui: o nome aponta para um segredo do Vault que o dono cria com a chave
  -- de sandbox do Asaas.
  if to_regclass('private.eva_billing_accounts') is not null then
    insert into private.eva_billing_accounts (
      id, empresa_id, owner_kind, legal_document, legal_name, gateway, environment, account_ref,
      api_key_vault_name, status, created_by
    ) values (
      pg_temp.hid(61, 1), v_matriz, 'platform', pg_temp.cnpj(1), 'Yatta Tecnologia Homologação Ltda (fictícia)',
      'asaas', 'sandbox', 'homolog-asaas-sandbox', 'eva_homolog_asaas_sandbox_api_key', 'draft', v_clevel
    ) on conflict (id) do nothing;
  end if;
end
$registro$;
