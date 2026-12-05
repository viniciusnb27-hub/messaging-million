-- eva_academy_produto_20261023: Academy como produto da EVA (codigo ACADEMY).
--
-- Decisao do dono (23/10): "o Academy e um produto dentro da EVA". Primeiro uso: treinar
-- os vendedores da propria EVA. Depois, vender o Academy a outras empresas, por tenant.
--
-- * public.eva_products ACADEMY: status active, launch_mode internal (telas v11 dentro da
--   EVA, login pelo auth da EVA), launch_path /academy. Venda, cobranca e comissao
--   DESLIGADAS: status active sem sales_enabled nao abre venda, oferta, checkout nem
--   comissao. Ligar a venda para outras empresas e decisao do dono.
-- * metadata: onde mora o produto (schema academy), como ele e separado por tenant
--   (empresa cliente = crm_empresas; conteudo proprio em academy.training_modules.empresa_id,
--   nulo = catalogo da Yatta) e a trava de liberacao de leads, que segue desligada.
-- * As capacidades product.academy.manage|open|support saem do registro central
--   (private.eva_product_capability). Nenhuma instancia em private.eva_product_tenants e
--   criada aqui: a da Yatta e as de clientes futuros entram pelo registro, a pedido do dono.
--
-- Nao muda GRANT, RLS, segredo, Edge Function, a trava de leads nem dado de cliente.

begin;

insert into public.eva_products(code, name, status, launch_mode, launch_path, sales_enabled,
  billing_enabled, commission_enabled, academy_enabled, metadata)
values ('ACADEMY', 'Academy', 'active', 'internal', '/academy', false, false, false, false,
  jsonb_build_object(
    'portfolio', true,
    'schema', 'academy',
    'firstUse', 'treinamento dos vendedores da EVA',
    'tenancy', jsonb_build_object(
      'tenant', 'crm_empresas',
      'registry', 'private.eva_product_tenants',
      'content', 'academy.training_modules.empresa_id (nulo = catalogo da Yatta)',
      'tracks', 'academy.training_modules.product_code (public.eva_products.code)'
    ),
    'externalEffects', jsonb_build_object('leadReleaseGate', false),
    'doc', 'docs/empresa/academy-integracao.md'
  ))
on conflict (code) do nothing;

commit;
