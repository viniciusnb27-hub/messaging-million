-- eva_cruzeiro_life_produto_20261023: Cruzeiro Life (plano de luto da Luto Cruzeiro do Sul)
-- visível e utilizável como produto da EVA.
--
-- O dono pediu (23/10) a Cruzeiro Life dentro da EVA, no C-Level/EVA Flow, para ir melhorando.
-- A página (/produtos/cruzeiro-life) e o menu já existem; aqui o cadastro do produto passa de
-- "planned" para "active" e ganha o vínculo com o tenant da Luto no schema gestor.
--
-- * public.eva_products CRUZEIRO_LIFE: status active, launch_mode external (a operação roda no
--   GestorFlow, schema gestor). Venda, cobrança e comissão continuam DESLIGADAS: status active
--   sem sales_enabled não abre venda, oferta, checkout nem comissão (todas essas regras exigem
--   status = 'active' AND sales_enabled). A linha nasce se ainda não existir.
-- * metadata.gestor diz qual tenant do GestorFlow é a Cruzeiro Life (slug luto-cruzeiro,
--   modelo FUNERAL_TELEMEDICINE_V1). É só um ponteiro de leitura para a página; não cria
--   empresa, organização, instância no registro central nem membro. A instância em
--   private.eva_product_tenants e o vínculo com gestor.organizations vêm de
--   20261023153000_gestor_clientes_celomar_luto (PR #691); no fim desta só há uma conferência.
-- * metadata.externalEffects: mensagens (WhatsApp/e-mail), cobrança (Asaas da Luto) e
--   telemedicina (vidas na LSX) desligadas. Reforça o que já está travado no gestor
--   (gestor.system_switches false, GESTOR_EDGE_FUNCTIONS_ENABLED, SG_MESSAGES_OUTBOUND_ENABLED,
--   SG_LIVES_ENABLED); nada aqui liga provedor.
--
-- Não apaga linha, não muda GRANT, RLS, segredo, Edge Function nem dado de cliente.

begin;

insert into public.eva_products(code, name, status, launch_mode, sales_enabled, billing_enabled,
  commission_enabled, academy_enabled, metadata)
values ('CRUZEIRO_LIFE', 'Cruzeiro Life', 'planned', 'external', false, false, false, false,
  '{"revendaAvailability":"coming_soon","portfolio":true}'::jsonb)
on conflict (code) do nothing;

update public.eva_products
set status = 'active',
    launch_mode = 'external',
    sales_enabled = false,
    billing_enabled = false,
    commission_enabled = false,
    metadata = metadata || jsonb_build_object(
      'portfolio', true,
      'gestor', jsonb_build_object(
        'engine', 'GESTORFLOW',
        'schema', 'gestor',
        'tenantSlug', 'luto-cruzeiro',
        'verticalTemplate', 'FUNERAL_TELEMEDICINE_V1',
        'client', 'Luto Cruzeiro do Sul'
      ),
      'externalEffects', jsonb_build_object(
        'messages', false,
        'billing', false,
        'telemedicine', false
      ),
      'pendencias', 'docs/empresa/cruzeiro-life-pendencias.md'
    ),
    updated_at = now()
where code = 'CRUZEIRO_LIFE'
  and status in ('planned', 'active');

-- A instância (cliente Luto × CRUZEIRO_LIFE × organização do gestor) nasce em
-- 20261023153000_gestor_clientes_celomar_luto. Aqui só confere e avisa; nunca insere.
do $$
begin
  if to_regclass('private.eva_product_tenants') is null
     or not exists (
       select 1
       from private.eva_product_tenants t
       join public.eva_products p on p.id = t.product_id
       where p.code = 'CRUZEIRO_LIFE'
         and t.slug = 'luto-cruzeiro'
         and t.external_kind = 'gestor_organization'
     ) then
    raise notice 'Cruzeiro Life sem instância luto-cruzeiro no registro central; ela vem de 20261023153000.';
  end if;
end;
$$;

commit;
