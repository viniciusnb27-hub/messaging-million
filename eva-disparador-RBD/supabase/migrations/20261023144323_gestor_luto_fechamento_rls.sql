-- GestorFlow (schema gestor): fecha as migrations portadas 20261023144300–20261023144322.
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
--
-- Estas tabelas tinham RLS ligada e nenhuma policy no projeto antigo (negação implícita).
-- No banco da EVA toda tabela do gestor tem policy explícita: esta não libera nada para
-- anon/authenticated (permissiva com false; se uma migration seguinte criar policy própria,
-- vale a dela). service_role continua acessando como antes.

begin;

create policy gestor_deny_client_access
on gestor.idempotency_keys
for all
to anon, authenticated
using (false)
with check (false);

create policy gestor_deny_client_access
on gestor.public_entry_attempts
for all
to anon, authenticated
using (false)
with check (false);

create policy gestor_deny_client_access
on gestor.public_payment_portal_attempts
for all
to anon, authenticated
using (false)
with check (false);

create policy gestor_deny_client_access
on gestor.telemedicine_life_jobs
for all
to anon, authenticated
using (false)
with check (false);

create policy gestor_deny_client_access
on gestor.person_gateway_customers
for all
to anon, authenticated
using (false)
with check (false);

create policy gestor_deny_client_access
on gestor.luto_portfolio_import_families
for all
to anon, authenticated
using (false)
with check (false);

commit;
