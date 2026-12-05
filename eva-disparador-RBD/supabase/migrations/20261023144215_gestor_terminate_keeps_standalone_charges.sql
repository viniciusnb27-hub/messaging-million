-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170024_terminate_keeps_standalone_charges.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

-- Encerrar um contrato não cancela mais as cobranças avulsas ligadas a ele.
--
-- Antes, command_terminate_asset_agreement (202609200022) cancelava todos os
-- planos e parcelas em aberto do contrato. Depois da 202610170011, um contrato
-- pode ter planos STANDALONE_CHARGE (multa de trânsito, avaria, taxa de
-- transferência), e esses débitos continuam devidos depois do encerramento.
--
-- Esta versão cancela só os planos do próprio contrato (venda, locação) e
-- mantém os planos STANDALONE_CHARGE e suas parcelas como estão. O restante do
-- comportamento é idêntico ao da 202609200022.

begin;

create or replace function gestor.command_terminate_asset_agreement(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_agreement gestor.asset_agreements%rowtype;
  v_required_permission text;
begin
  select * into v_agreement
  from gestor.asset_agreements
  where id = (input->>'agreementId')::uuid
    and organization_id = target_org_id
  for update;

  if v_agreement.id is null then raise exception 'agreement not found'; end if;
  if nullif(input->>'reason', '') is null then raise exception 'termination reason required'; end if;

  v_required_permission := case
    when v_agreement.agreement_type = 'VEHICLE_SALE'
      then 'vehicle_sales.write'
    else 'leases.write'
  end;

  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, v_required_permission) then
    raise exception 'Agreement write permission required';
  end if;

  if v_agreement.status in ('TERMINATED', 'CANCELLED', 'COMPLETED') then
    return jsonb_build_object(
      'agreementId', v_agreement.id,
      'status', v_agreement.status,
      'duplicate', true
    );
  end if;

  update gestor.asset_agreements
  set status = 'TERMINATED',
      terminated_at = timezone('utc', now()),
      termination_reason = input->>'reason',
      updated_at = timezone('utc', now())
  where id = v_agreement.id;

  update gestor.receivable_plans
  set status = 'CANCELLED',
      updated_at = timezone('utc', now())
  where agreement_id = v_agreement.id
    and schedule_type <> 'STANDALONE_CHARGE'
    and status in ('DRAFT', 'ACTIVE', 'SUSPENDED');

  update gestor.receivable_installments
  set status = 'CANCELLED',
      updated_at = timezone('utc', now())
  where receivable_plan_id in (
      select id
      from gestor.receivable_plans
      where agreement_id = v_agreement.id
        and schedule_type <> 'STANDALONE_CHARGE'
    )
    and status in ('PLANNED', 'OPEN', 'OVERDUE');

  update gestor.business_assets
  set status = case
        when input->>'assetStatusAfterTermination' in (
          'AVAILABLE',
          'MAINTENANCE',
          'INACTIVE'
        ) then input->>'assetStatusAfterTermination'
        else 'AVAILABLE'
      end,
      updated_at = timezone('utc', now())
  where id = v_agreement.asset_id
    and organization_id = target_org_id;

  update gestor.contracts
  set status = 'CANCELLED',
      cancelled_at = timezone('utc', now()),
      cancellation_reason = input->>'reason',
      updated_at = timezone('utc', now())
  where id = v_agreement.contract_id
    and status not in ('CANCELLED', 'SUPERSEDED');

  return jsonb_build_object(
    'agreementId', v_agreement.id,
    'status', 'TERMINATED',
    'duplicate', false,
    'standaloneChargesKept', (
      select count(*)
      from gestor.receivable_plans
      where agreement_id = v_agreement.id
        and schedule_type = 'STANDALONE_CHARGE'
        and status in ('DRAFT', 'ACTIVE', 'SUSPENDED')
    )
  );
end;
$$;

revoke execute on function gestor.command_terminate_asset_agreement(jsonb) from public, anon;

commit;

reset search_path;
