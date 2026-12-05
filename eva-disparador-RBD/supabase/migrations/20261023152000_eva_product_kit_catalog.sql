-- Kit de produto: catálogo genérico de planos por produto.
--
-- Renumerado de 20261021400000 (PR #626) para 20261023152000: prod já está além
-- da faixa antiga. Conteúdo igual ao do #626 e idempotente (if not exists /
-- on conflict do nothing); os planos são aprovados em 20261023152100.
--
-- Qualquer produto da EVA (eva_products) passa a ter planos num catálogo
-- único. O MobiPedidos é o primeiro a usar; a MobiMedical continua no
-- catálogo próprio (eva_finance_offers + planos do portal) e não muda aqui.
--
-- Regra central: preço, adesão, fidelidade e multa começam NULOS, o que
-- significa "não definido pelo dono". Um plano só pode ser aprovado com
-- todos definidos (CHECK no banco), e um produto só é vendável quando está
-- ativo, com venda ligada e com ao menos um plano aprovado. Zero é um valor
-- definido (ex.: adesão grátis); nulo nunca é tratado como zero.
--
-- Migration aditiva: cria uma tabela e uma função de leitura, e garante o
-- cadastro MOBIPEDIDOS (já criado por 20261017000000 onde aplicada). Não
-- altera nenhum produto existente. Rollback: drop function
-- public.eva_product_catalog(text); drop table public.eva_product_plans.

begin;

-- MOBIPEDIDOS no registro de produtos, em preparação e com tudo desligado.
-- on conflict do nothing: nunca muda um cadastro que já exista.
insert into public.eva_products(
  code, name, status, launch_mode,
  sales_enabled, billing_enabled, commission_enabled, academy_enabled, metadata
) values (
  'MOBIPEDIDOS', 'MobiPedidos', 'planned', 'handoff',
  false, false, false, false,
  jsonb_build_object('aliases', jsonb_build_array('CARDAPIO_DIGITAL'), 'productKit', true)
)
on conflict (code) do nothing;

-- Onde o cadastro já existia (20261017000000), só acrescenta as marcas do
-- kit, sem tocar em status, flags ou demais metadados.
update public.eva_products
set metadata = metadata
  || jsonb_build_object('productKit', true)
  || case when metadata ? 'aliases' then '{}'::jsonb
          else jsonb_build_object('aliases', jsonb_build_array('CARDAPIO_DIGITAL')) end
where code = 'MOBIPEDIDOS'
  and (not (metadata ? 'productKit') or not (metadata ? 'aliases'));

create table if not exists public.eva_product_plans (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.eva_products(id) on delete restrict,
  code text not null check (code ~ '^[A-Z0-9][A-Z0-9_]{1,63}$'),
  name text not null check (length(btrim(name)) between 2 and 120),
  description text check (description is null or length(description) <= 2000),
  status text not null default 'draft' check (status in ('draft', 'approved', 'retired')),
  billing_interval text check (billing_interval is null or billing_interval in ('monthly', 'annual')),
  -- Valores em centavos. NULL = ainda não definido pelo dono.
  price_cents bigint check (price_cents is null or price_cents >= 0),
  setup_fee_cents bigint check (setup_fee_cents is null or setup_fee_cents >= 0),
  fidelity_months integer check (fidelity_months is null or fidelity_months between 0 and 60),
  early_termination_fee_cents bigint
    check (early_termination_fee_cents is null or early_termination_fee_cents >= 0),
  sort_order integer not null default 100,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (product_id, code),
  -- Aprovar exige todas as condições comerciais definidas.
  constraint eva_product_plans_approved_terms_defined check (
    status <> 'approved'
    or (
      billing_interval is not null
      -- Zero is a defined price (Free plan); NULL is not.
      and price_cents is not null
      and setup_fee_cents is not null
      and fidelity_months is not null
      and (fidelity_months = 0 or early_termination_fee_cents is not null)
    )
  )
);

create index if not exists eva_product_plans_product_idx
  on public.eva_product_plans(product_id, sort_order, code);

drop trigger if exists eva_product_plans_touch on public.eva_product_plans;
create trigger eva_product_plans_touch
before update on public.eva_product_plans
for each row execute function public.update_updated_at_column();

alter table public.eva_product_plans enable row level security;

-- Catálogo comercial: quem está logado na EVA lê; ninguém escreve pelo
-- navegador. Planos são cadastrados por migration revisada até existir um
-- comando governado para isso.
revoke all on table public.eva_product_plans from public, anon, authenticated;
grant select on table public.eva_product_plans to authenticated;
grant select, insert, update, delete on table public.eva_product_plans to service_role;

drop policy if exists eva_product_plans_authenticated_read on public.eva_product_plans;
create policy eva_product_plans_authenticated_read on public.eva_product_plans
for select to authenticated
using (true);

-- Same independent patient lock every public RLS table has
-- (20261004045830_eva_patient_native_auth_bff): an enrolled patient session
-- does not read the commercial catalog.
drop policy if exists eva_patient_auth_lock on public.eva_product_plans;
create policy eva_patient_auth_lock on public.eva_product_plans
as restrictive for all to authenticated
using ((select public.eva_patient_auth_session_gate()))
with check ((select public.eva_patient_auth_session_gate()));

-- Leitura do kit: produto + planos + o que bloqueia a venda.
-- SECURITY INVOKER: respeita o RLS das tabelas lidas.
create or replace function public.eva_product_catalog(p_code text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with products as (
    select p.*
    from public.eva_products p
    where p.status <> 'retired'
      and (
        p_code is null
        or p.code = upper(btrim(p_code))
        or coalesce(p.metadata -> 'aliases', '[]'::jsonb) ? upper(btrim(p_code))
      )
      -- Um código que é apelido de outro produto aparece só pelo canônico.
      and not exists (
        select 1 from public.eva_products k
        where k.id <> p.id and coalesce(k.metadata -> 'aliases', '[]'::jsonb) ? p.code
      )
  ),
  plans as (
    select
      pl.product_id,
      jsonb_agg(
        jsonb_build_object(
          'id', pl.id,
          'code', pl.code,
          'name', pl.name,
          'description', pl.description,
          'status', pl.status,
          'billingInterval', pl.billing_interval,
          'priceCents', pl.price_cents,
          'setupFeeCents', pl.setup_fee_cents,
          'fidelityMonths', pl.fidelity_months,
          'earlyTerminationFeeCents', pl.early_termination_fee_cents,
          'limits', coalesce(pl.metadata -> 'limits', '{}'::jsonb),
          'features', coalesce(pl.metadata -> 'features', '[]'::jsonb),
          'featureFlags', coalesce(pl.metadata -> 'featureFlags', '{}'::jsonb),
          'undefinedTerms', array_remove(array[
            case when pl.billing_interval is null then 'billing_interval' end,
            case when pl.price_cents is null then 'price' end,
            case when pl.setup_fee_cents is null then 'setup_fee' end,
            case when pl.fidelity_months is null then 'fidelity' end,
            case when pl.fidelity_months is distinct from 0
                  and pl.early_termination_fee_cents is null then 'early_termination_fee' end
          ], null)
        )
        order by pl.sort_order, pl.code
      ) filter (where pl.status <> 'retired') as items,
      count(*) filter (where pl.status = 'approved') as approved_count
    from public.eva_product_plans pl
    where pl.product_id in (select id from products)
    group by pl.product_id
  )
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', p.id,
      'code', p.code,
      'name', p.name,
      'status', p.status,
      'launchMode', p.launch_mode,
      'salesEnabled', p.sales_enabled,
      'billingEnabled', p.billing_enabled,
      'commissionEnabled', p.commission_enabled,
      'academyEnabled', p.academy_enabled,
      'aliases', coalesce(p.metadata -> 'aliases', '[]'::jsonb),
      'productKit', coalesce((p.metadata ->> 'productKit')::boolean, false),
      'plans', coalesce(pl.items, '[]'::jsonb),
      'saleBlockers', to_jsonb(array_remove(array[
        case when p.status <> 'active' then 'product_not_active' end,
        case when not p.sales_enabled then 'sales_disabled' end,
        case when coalesce(pl.approved_count, 0) = 0 then 'no_approved_plan' end
      ], null))
    )
    order by p.code
  ), '[]'::jsonb)
  from products p
  left join plans pl on pl.product_id = p.id;
$$;

revoke all on function public.eva_product_catalog(text) from public, anon;
grant execute on function public.eva_product_catalog(text) to authenticated, service_role;

comment on table public.eva_product_plans is
  'Kit de produto: planos comerciais por produto. NULL = condição ainda não definida pelo dono; plano aprovado exige todas definidas.';
comment on function public.eva_product_catalog(text) is
  'Kit de produto: produto(s), planos e motivos que bloqueiam a venda. SECURITY INVOKER.';

-- Planos do MobiPedidos definidos pelo dono (22/10/2026). Ficam em rascunho:
-- a adesão ainda não foi decidida (NULL), então o banco não deixa aprovar, e o
-- produto continua em preparação com a venda desligada. Sem fidelidade nem
-- multa (cobrança mensal, cancela quando quiser). Limites e recursos ficam em
-- metadata e são ajustáveis por migration revisada.
--   limits.orders_per_month: null = sem limite.
--   featureFlags.whatsapp_ai_orders: IA que atende pedidos pelo WhatsApp;
--   desligada até o módulo existir.
insert into public.eva_product_plans(
  product_id, code, name, description, status, billing_interval,
  price_cents, setup_fee_cents, fidelity_months, early_termination_fee_cents,
  sort_order, metadata
)
select p.id, seed.code, seed.name, seed.description, 'draft', 'monthly',
  seed.price_cents, null, 0, null, seed.sort_order, seed.metadata
from public.eva_products p
cross join (values
  ('FREE', 'Free',
   'Todos os recursos do Completo, com limite de pedidos por mês.',
   0::bigint, 10,
   jsonb_build_object(
     'limits', jsonb_build_object('orders_per_month', 50),
     'features', jsonb_build_array('menu', 'storefront', 'checkout', 'orders_queue', 'kds', 'cashier_pdv', 'dispatch', 'team'),
     'featureFlags', jsonb_build_object('whatsapp_ai_orders', false))),
  ('COMPLETO', 'Completo',
   'Cardápio, loja online, pedidos, cozinha, caixa/PDV, entregas e equipe, sem limite de pedidos.',
   9990::bigint, 20,
   jsonb_build_object(
     'limits', jsonb_build_object('orders_per_month', null),
     'features', jsonb_build_array('menu', 'storefront', 'checkout', 'orders_queue', 'kds', 'cashier_pdv', 'dispatch', 'team'),
     'featureFlags', jsonb_build_object('whatsapp_ai_orders', false))),
  ('IA', 'IA',
   'Tudo do Completo e uma IA que responde e atende pedidos pelo WhatsApp (em breve).',
   19900::bigint, 30,
   jsonb_build_object(
     'limits', jsonb_build_object('orders_per_month', null),
     'features', jsonb_build_array('menu', 'storefront', 'checkout', 'orders_queue', 'kds', 'cashier_pdv', 'dispatch', 'team', 'whatsapp_ai_orders'),
     'featureFlags', jsonb_build_object('whatsapp_ai_orders', false)))
) as seed(code, name, description, price_cents, sort_order, metadata)
where p.code = 'MOBIPEDIDOS'
on conflict (product_id, code) do nothing;

commit;
