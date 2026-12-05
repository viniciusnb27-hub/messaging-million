-- GestorFlow (schema gestor): fecha as migrations portadas 20261023144100–20261023144134.
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
--
-- Estas tabelas tinham RLS ligada e nenhuma policy no projeto antigo (negação implícita).
-- No banco da EVA toda tabela do gestor tem policy explícita: esta não libera nada para
-- anon/authenticated (permissiva com false; se uma migration seguinte criar policy própria,
-- vale a dela). service_role continua acessando como antes.

begin;

create policy gestor_deny_client_access
on gestor.platform_tenant_invoice_items
for all
to anon, authenticated
using (false)
with check (false);

create policy gestor_deny_client_access
on gestor.company_lookup_attempts
for all
to anon, authenticated
using (false)
with check (false);

commit;
