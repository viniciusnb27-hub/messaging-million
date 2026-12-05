-- Conciliação e baixa SaaS do GestorFlow chegam ao banco pelo schema public.
--
-- Problema: asaas-payment-inbox-worker e asaas-webhook chamavam service.schema("gestor").rpc(...),
-- mas o schema gestor não está em pgrst.db_schemas (public, graphql_public, pedidos). Toda rodada
-- do worker dava PGRST106 (cerca de 1.400 por dia), mesmo com eva.gestor_saas_conciliacao
-- desligada, e a baixa de pagamento SaaS pelo webhook falharia do mesmo jeito.
--
-- Solução: dois wrappers finos em public, só para service_role, que repassam para as funções do
-- gestor sem mudar regra nenhuma. A flag continua sendo checada dentro de
-- gestor.saas_invoices_to_reconcile. O schema gestor segue fora da API.

-- SECURITY DEFINER (justificativa): o schema gestor não é exposto nem tem USAGE para os papéis da API;
-- o wrapper repassa a gestor.saas_invoices_to_reconcile e só service_role executa.
create or replace function public.eva_gestor_saas_invoices_to_reconcile(
  max_rows integer default 20,
  grace_minutes integer default 30,
  recheck_minutes integer default 60
)
returns jsonb
language sql
volatile
security definer
set search_path = ''
as $$
  select gestor.saas_invoices_to_reconcile(max_rows, grace_minutes, recheck_minutes);
$$;

revoke all on function public.eva_gestor_saas_invoices_to_reconcile(integer, integer, integer)
  from public, anon, authenticated;
grant execute on function public.eva_gestor_saas_invoices_to_reconcile(integer, integer, integer)
  to service_role;

-- SECURITY DEFINER (justificativa): mesma fronteira; repassa a gestor.saas_apply_payment_event, que
-- confere conta e evento, e só service_role executa.
create or replace function public.eva_gestor_saas_apply_payment_event(
  target_account_ref text,
  target_event jsonb
)
returns jsonb
language sql
volatile
security definer
set search_path = ''
as $$
  select gestor.saas_apply_payment_event(target_account_ref, target_event);
$$;

revoke all on function public.eva_gestor_saas_apply_payment_event(text, jsonb)
  from public, anon, authenticated;
grant execute on function public.eva_gestor_saas_apply_payment_event(text, jsonb)
  to service_role;

notify pgrst, 'reload schema';
