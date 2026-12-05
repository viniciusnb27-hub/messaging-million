-- GestorFlow (schema gestor): fecha o núcleo portado (20261023144001–20261023144026).
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
--
-- No projeto antigo três tabelas do núcleo só ganhavam RLS e policy em
-- 202610170005_base_hardening (portada como 20261023144203), e uma tabela tinha RLS sem policy.
-- No banco da EVA nenhuma tabela do gestor fica sem RLS nem sem policy entre um PR e outro:
--   * RLS ligada já aqui, com a mesma policy de leitura por membro ativo que o base_hardening
--     cria (ele faz drop if exists e recria; escrita continua só depois dele);
--   * policy explícita que não libera nada para anon/authenticated onde o original não tinha
--     policy (permissiva com false: se uma migration seguinte criar policy própria, vale a dela).

begin;

alter table gestor.household_members enable row level security;
create policy household_members_member_read
on gestor.household_members for select to authenticated
using (exists (
  select 1 from gestor.households h
  where h.id = household_id and gestor_private.is_active_member(h.organization_id)
));

alter table gestor.product_version_benefits enable row level security;
create policy product_version_benefits_member_read
on gestor.product_version_benefits for select to authenticated
using (exists (
  select 1 from gestor.product_versions pv
  where pv.id = product_version_id and gestor_private.is_active_member(pv.organization_id)
));

alter table gestor.commission_payout_items enable row level security;
create policy commission_payout_items_member_read
on gestor.commission_payout_items for select to authenticated
using (exists (
  select 1 from gestor.commission_payout_batches b
  where b.id = batch_id and gestor_private.is_active_member(b.organization_id)
));

create policy gestor_deny_client_access
on gestor.tenant_provisioning_snapshots
for all
to anon, authenticated
using (false)
with check (false);

-- Rotinas internas que recebem organization_id e não conferem vínculo: só service_role
-- (e as funções DEFINER do próprio gestor que as chamam). O EXECUTE para PUBLIC é padrão
-- do Postgres e alcançaria qualquer authenticated da EVA via gestor_private.
revoke all on function gestor_private.next_number(uuid, text) from public, anon, authenticated;
revoke all on function gestor_private.generate_due_invoices(uuid, date) from public, anon, authenticated;
revoke all on function gestor_private.mark_overdue_invoices(uuid, date) from public, anon, authenticated;
revoke all on function gestor_private.emit_delinquency_events(uuid, date) from public, anon, authenticated;
grant execute on function gestor_private.next_number(uuid, text) to service_role;
grant execute on function gestor_private.generate_due_invoices(uuid, date) to service_role;
grant execute on function gestor_private.mark_overdue_invoices(uuid, date) to service_role;
grant execute on function gestor_private.emit_delinquency_events(uuid, date) to service_role;

commit;
