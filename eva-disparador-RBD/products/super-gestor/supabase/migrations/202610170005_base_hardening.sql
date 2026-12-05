begin;

-- Frente 21: endurecimento das migrations base apontado pelos advisors do
-- Supabase depois da primeira aplicação em Postgres real. As migrations
-- 202609190001..202609200024 já estão aplicadas e não são editadas; tudo o que
-- elas deixaram pendente é corrigido aqui.

-- ---------------------------------------------------------------------------
-- 1. pgcrypto fica no schema extensions no Supabase
-- ---------------------------------------------------------------------------
-- Estas funções chamam digest() sem qualificar o schema e fixam
-- search_path = public, app, então falhavam com "function digest(text,
-- unknown) does not exist". As migrations posteriores à 0024 já usam
-- extensions.digest(). Quem redefinir estas funções deve manter extensions
-- no search_path ou qualificar as chamadas.
alter function app.provision_yatta_tenant(jsonb)
  set search_path = public, app, extensions;
alter function app.get_idempotent_response(text, text, jsonb)
  set search_path = public, app, extensions;
alter function app.save_idempotent_response(uuid, text, text, jsonb, jsonb)
  set search_path = public, app, extensions;

-- ---------------------------------------------------------------------------
-- 2. search_path fixo nas funções que ainda não tinham
-- ---------------------------------------------------------------------------
alter function app.prevent_mutation() set search_path = pg_catalog;
alter function app.next_receivable_due_date(date, text, integer) set search_path = pg_catalog;

-- ---------------------------------------------------------------------------
-- 3. RLS nas tabelas filhas que ficaram sem proteção
-- ---------------------------------------------------------------------------
-- As políticas seguem as da tabela pai (households, product_versions e
-- commission_payout_batches): leitura, inclusão e alteração para membros
-- ativos da organização dona da linha pai.

alter table public.household_members enable row level security;

create policy household_members_member_read
on public.household_members for select to authenticated
using (exists (
  select 1 from public.households h
  where h.id = household_id and app.is_active_member(h.organization_id)
));
create policy household_members_member_insert
on public.household_members for insert to authenticated
with check (exists (
  select 1 from public.households h
  where h.id = household_id and app.is_active_member(h.organization_id)
));
create policy household_members_member_update
on public.household_members for update to authenticated
using (exists (
  select 1 from public.households h
  where h.id = household_id and app.is_active_member(h.organization_id)
))
with check (exists (
  select 1 from public.households h
  where h.id = household_id and app.is_active_member(h.organization_id)
));

alter table public.product_version_benefits enable row level security;

create policy product_version_benefits_member_read
on public.product_version_benefits for select to authenticated
using (exists (
  select 1 from public.product_versions pv
  where pv.id = product_version_id and app.is_active_member(pv.organization_id)
));
create policy product_version_benefits_member_insert
on public.product_version_benefits for insert to authenticated
with check (exists (
  select 1 from public.product_versions pv
  where pv.id = product_version_id and app.is_active_member(pv.organization_id)
));
create policy product_version_benefits_member_update
on public.product_version_benefits for update to authenticated
using (exists (
  select 1 from public.product_versions pv
  where pv.id = product_version_id and app.is_active_member(pv.organization_id)
))
with check (exists (
  select 1 from public.product_versions pv
  where pv.id = product_version_id and app.is_active_member(pv.organization_id)
));

alter table public.commission_payout_items enable row level security;

create policy commission_payout_items_member_read
on public.commission_payout_items for select to authenticated
using (exists (
  select 1 from public.commission_payout_batches b
  where b.id = batch_id and app.is_active_member(b.organization_id)
));
create policy commission_payout_items_member_insert
on public.commission_payout_items for insert to authenticated
with check (exists (
  select 1 from public.commission_payout_batches b
  where b.id = batch_id and app.is_active_member(b.organization_id)
));
create policy commission_payout_items_member_update
on public.commission_payout_items for update to authenticated
using (exists (
  select 1 from public.commission_payout_batches b
  where b.id = batch_id and app.is_active_member(b.organization_id)
))
with check (exists (
  select 1 from public.commission_payout_batches b
  where b.id = batch_id and app.is_active_member(b.organization_id)
));

-- Itens de fatura da Yatta: mesma visibilidade da fatura (0033).
create policy tenant_invoice_items_platform_read
on public.platform_tenant_invoice_items for select to authenticated
using (exists (
  select 1
  from public.platform_tenant_invoices i
  join public.platform_tenants t on t.id = i.tenant_id
  where i.id = tenant_invoice_id
    and (app.is_platform_member(null) or app.is_active_member(t.organization_id))
));

-- Snapshots de provisioning: só app.provision_yatta_tenant (SECURITY DEFINER)
-- e o service_role escrevem e leem. RLS ligado sem policy é intencional.
revoke all on public.tenant_provisioning_snapshots from anon, authenticated;
comment on table public.tenant_provisioning_snapshots is
  'Somente service_role e app.provision_yatta_tenant. RLS sem policy de propósito: nenhum acesso por anon/authenticated.';

-- ---------------------------------------------------------------------------
-- 4. EXECUTE dos comandos SECURITY DEFINER
-- ---------------------------------------------------------------------------
-- O Supabase concede EXECUTE a anon e authenticated por default privileges;
-- revogar só de PUBLIC não basta. command_create_order e
-- command_create_billing pulam a checagem de permissão quando auth.uid() é
-- nulo, então anon conseguia criar pedidos e cobranças.
revoke all on function public.command_create_order(jsonb) from public, anon;
revoke all on function public.command_create_billing(jsonb) from public, anon;
grant execute on function public.command_create_order(jsonb) to authenticated, service_role;
grant execute on function public.command_create_billing(jsonb) to authenticated, service_role;

-- Baixas de pagamento chegam só por webhook/worker (service_role).
revoke all on function public.command_record_payment_confirmation(jsonb) from public, anon, authenticated;
revoke all on function public.command_record_asset_payment(jsonb) from public, anon, authenticated;
grant execute on function public.command_record_payment_confirmation(jsonb) to service_role;
grant execute on function public.command_record_asset_payment(jsonb) to service_role;

-- SECURITY INVOKER, mas anon não tem por que chamar.
revoke all on function public.create_manual_customer_family(jsonb) from public, anon;
grant execute on function public.create_manual_customer_family(jsonb) to authenticated, service_role;

-- Funções de worker em app ainda tinham EXECUTE para PUBLIC.
revoke all on function app.claim_inbox_events(text, integer) from public, anon, authenticated;
revoke all on function app.claim_outbox_events(text, integer) from public, anon, authenticated;
revoke all on function app.claim_scheduled_jobs(text, integer) from public, anon, authenticated;
revoke all on function app.enqueue_outbox(uuid, text, text, text, uuid, uuid, jsonb) from public, anon, authenticated;
revoke all on function app.run_safe_job_handler(uuid) from public, anon, authenticated;
grant execute on function app.claim_inbox_events(text, integer) to service_role;
grant execute on function app.claim_outbox_events(text, integer) to service_role;
grant execute on function app.claim_scheduled_jobs(text, integer) to service_role;
grant execute on function app.enqueue_outbox(uuid, text, text, text, uuid, uuid, jsonb) to service_role;
grant execute on function app.run_safe_job_handler(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 5. auth.uid() avaliado uma vez por consulta, não por linha
-- ---------------------------------------------------------------------------
alter policy profiles_self_read on public.profiles
  using (id = (select auth.uid()));
alter policy profiles_self_update on public.profiles
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));
alter policy platform_members_self_read on public.platform_members
  using (
    profile_id = (select auth.uid())
    or app.is_platform_member(array['PLATFORM_OWNER'])
  );

-- ---------------------------------------------------------------------------
-- 6. Índice duplicado: platform_tenants_slug_key (constraint unique da 0001)
--    já cobre slug; o índice criado na 0013 é redundante.
-- ---------------------------------------------------------------------------
drop index if exists public.platform_tenants_slug_unique;

-- ---------------------------------------------------------------------------
-- 7. Regex com barra dupla em string padrão (standard_conforming_strings on):
--    '\\D' casava a sequência literal "\D" e não removia não dígitos.
-- ---------------------------------------------------------------------------
create or replace function app.search_customer_360(
  target_organization_id uuid,
  search_term text,
  result_limit integer default 50
)
returns setof public.app_customer_360_directory
language sql
stable
security invoker
set search_path = public, app
as $$
  select *
  from public.app_customer_360_directory d
  where d.organization_id = target_organization_id
    and (
      d.display_name ilike '%' || search_term || '%'
      or d.identifier_last4 = regexp_replace(search_term, '\D', '', 'g')
      or d.primary_contact_masked ilike '%' || search_term || '%'
    )
  order by d.display_name
  limit greatest(1, least(result_limit, 100));
$$;

-- ---------------------------------------------------------------------------
-- 8. Wrappers public para RPCs chamadas pelas Edge Functions
-- ---------------------------------------------------------------------------
-- A API do Supabase expõe só o schema public (supabase/config.toml). Os
-- workers chamam supabase.rpc("<nome>") e estas funções só existiam em app.
-- Mesma assinatura (nomes de parâmetros e defaults, que o PostgREST usa),
-- SECURITY DEFINER, search_path fixo e EXECUTE só para service_role: todos
-- os chamadores usam o cliente de serviço.
-- claim_scheduled_jobs, run_safe_job_handler, claim_notification_messages,
-- claim_workflow_action_runs, complete_workflow_action e retry_workflow_action
-- ganham wrapper na 202610170014_collection_cadence; não são criados aqui.

create or replace function public.claim_inbox_events(
  worker_name text,
  batch_size integer default 20
)
returns setof public.integration_inbox
language sql
volatile
security definer
set search_path = pg_catalog, public, app
as $$
  select * from app.claim_inbox_events($1, $2);
$$;

create or replace function public.claim_outbox_events(
  worker_name text,
  batch_size integer default 20
)
returns setof public.integration_outbox
language sql
volatile
security definer
set search_path = pg_catalog, public, app
as $$
  select * from app.claim_outbox_events($1, $2);
$$;

create or replace function public.enqueue_outbox(
  target_organization_id uuid,
  destination_name text,
  target_event_type text,
  target_aggregate_type text,
  target_aggregate_id uuid,
  target_correlation_id uuid,
  target_payload jsonb
)
returns uuid
language sql
volatile
security definer
set search_path = pg_catalog, public, app
as $$
  select app.enqueue_outbox($1, $2, $3, $4, $5, $6, $7);
$$;

create or replace function public.generate_billing_obligations(
  target_schedule_id uuid,
  generate_through date
)
returns jsonb
language sql
volatile
security definer
set search_path = pg_catalog, public, app
as $$
  select app.generate_billing_obligations($1, $2);
$$;

create or replace function public.rebuild_payment_portal_subjects(
  target_organization_id uuid
)
returns jsonb
language sql
volatile
security definer
set search_path = pg_catalog, public, app
as $$
  select app.rebuild_payment_portal_subjects($1);
$$;

revoke all on function public.claim_inbox_events(text, integer) from public, anon, authenticated;
revoke all on function public.claim_outbox_events(text, integer) from public, anon, authenticated;
revoke all on function public.enqueue_outbox(uuid, text, text, text, uuid, uuid, jsonb) from public, anon, authenticated;
revoke all on function public.generate_billing_obligations(uuid, date) from public, anon, authenticated;
revoke all on function public.rebuild_payment_portal_subjects(uuid) from public, anon, authenticated;

grant execute on function public.claim_inbox_events(text, integer) to service_role;
grant execute on function public.claim_outbox_events(text, integer) to service_role;
grant execute on function public.enqueue_outbox(uuid, text, text, text, uuid, uuid, jsonb) to service_role;
grant execute on function public.generate_billing_obligations(uuid, date) to service_role;
grant execute on function public.rebuild_payment_portal_subjects(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 9. Verificação: nenhuma função de public/app chama pgcrypto sem qualificar
--    o schema e sem extensions no search_path.
-- ---------------------------------------------------------------------------
do $$
declare
  v_offenders text;
begin
  select string_agg(n.nspname || '.' || p.proname, ', ' order by 1)
  into v_offenders
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'app')
    and p.prosrc ~ '(^|[^.a-z_])(digest|hmac|crypt|gen_salt|gen_random_bytes|pgp_sym_encrypt|pgp_sym_decrypt|pgp_pub_encrypt|pgp_pub_decrypt)\s*\('
    and coalesce(array_to_string(p.proconfig, ','), '') !~ 'search_path=.*extensions';
  if v_offenders is not null then
    raise exception 'pgcrypto chamado sem schema extensions em: %', v_offenders;
  end if;
end;
$$;

commit;
