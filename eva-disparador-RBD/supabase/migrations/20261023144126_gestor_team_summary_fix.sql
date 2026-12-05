-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200042_team_summary_fix.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

-- Corrige a leitura da equipe comercial sem alterar regras financeiras.
-- A view continua com security_invoker para preservar RLS por organização.
create or replace view gestor.v_team_summary
with (security_invoker = true)
as
select
  seller.id,
  seller.organization_id,
  person.full_name,
  employee.employee_number,
  seller.referral_code,
  seller.external_eva_seller_id,
  seller.status,
  team.name as team_name,
  count(distinct orders.id) filter (
    where orders.created_at >= date_trunc('month', timezone('utc', now()))
  ) as sales_this_month
from gestor.sellers seller
join gestor.employees employee on employee.id = seller.employee_id
join gestor.people person on person.id = employee.person_id
left join gestor.seller_teams team on team.id = seller.team_id
left join gestor.orders orders on orders.seller_id = seller.id
group by
  seller.id,
  seller.organization_id,
  person.full_name,
  employee.employee_number,
  seller.referral_code,
  seller.external_eva_seller_id,
  seller.status,
  team.name;

grant select on gestor.v_team_summary to authenticated, service_role;

reset search_path;
