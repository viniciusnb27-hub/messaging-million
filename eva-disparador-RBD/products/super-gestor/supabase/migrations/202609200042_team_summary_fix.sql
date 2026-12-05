-- Corrige a leitura da equipe comercial sem alterar regras financeiras.
-- A view continua com security_invoker para preservar RLS por organização.
create or replace view public.v_team_summary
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
from public.sellers seller
join public.employees employee on employee.id = seller.employee_id
join public.people person on person.id = employee.person_id
left join public.seller_teams team on team.id = seller.team_id
left join public.orders orders on orders.seller_id = seller.id
group by
  seller.id,
  seller.organization_id,
  person.full_name,
  employee.employee_number,
  seller.referral_code,
  seller.external_eva_seller_id,
  seller.status,
  team.name;

grant select on public.v_team_summary to authenticated, service_role;
