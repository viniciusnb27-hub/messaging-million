-- eva_product_switches_20261120 (rebase do #599): liga/desliga por produto e por cliente (C-Level).
--
-- Sobre o registro central (20261023130500_eva_product_registry):
-- * produto: private.eva_product_switches. Só o dono (C-Level único) liga ou desliga,
--   porque vale para todas as operadoras. Desligado = nenhuma instância do produto abre
--   pelo registro. Não muda status/sales/billing de eva_products nem os fluxos atuais.
-- * cliente: private.eva_product_tenants.enabled. Quem tem product.<code>.manage na
--   operadora liga ou desliga. Instância encerrada não liga.
-- Cada mudança exige motivo e entra em private.eva_product_tenant_events.
--
-- SECURITY DEFINER (justificativa): o authenticated não tem USAGE no schema private, onde
-- ficam o registro e o histórico; cada RPC confere dono/capacidade antes de ler ou gravar,
-- search_path vazio, nomes qualificados, GRANT só authenticated.
-- Não toca segredos, Edge Functions nem provedores.

begin;

create or replace function public.eva_product_switch_set(
  p_product_code text,
  p_enabled boolean,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_product public.eva_products;
  v_before jsonb;
  v_after jsonb;
begin
  if not private.eva_is_active_single_owner(auth.uid()) then
    raise exception 'eva_product_switch_owner_required' using errcode = '42501';
  end if;
  if p_enabled is null then
    raise exception 'eva_product_switch_value_required' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_product_registry_reason_required' using errcode = '22023';
  end if;
  v_product := private.eva_product_canonical(p_product_code);

  select jsonb_build_object('enabled', s.enabled, 'reason', s.reason, 'changedAt', s.changed_at)
    into v_before
  from private.eva_product_switches s where s.product_id = v_product.id
  for update;

  insert into private.eva_product_switches(product_id, enabled, reason, changed_by, changed_at)
  values (v_product.id, p_enabled, btrim(p_reason), auth.uid(), now())
  on conflict (product_id) do update set
    enabled = excluded.enabled,
    reason = excluded.reason,
    changed_by = excluded.changed_by,
    changed_at = excluded.changed_at;

  v_after := jsonb_build_object('productCode', v_product.code, 'enabled', p_enabled,
    'reason', btrim(p_reason), 'changedAt', now());
  perform private.eva_product_tenant_audit(null, v_product.id,
    case when p_enabled then 'product.switched_on' else 'product.switched_off' end,
    p_reason, coalesce(v_before, jsonb_build_object('enabled', false)), v_after);
  return v_after;
end;
$$;

create or replace function public.eva_product_tenant_set_enabled(
  p_tenant_id uuid,
  p_enabled boolean,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant private.eva_product_tenants;
  v_before jsonb;
begin
  select * into v_tenant from private.eva_product_tenants where id = p_tenant_id for update;
  if v_tenant.id is null or not private.eva_product_tenant_can(v_tenant.id, 'manage', auth.uid()) then
    raise exception 'eva_product_registry_access_denied' using errcode = '42501';
  end if;
  if p_enabled is null then
    raise exception 'eva_product_switch_value_required' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_product_registry_reason_required' using errcode = '22023';
  end if;
  if p_enabled and v_tenant.status = 'closed' then
    raise exception 'eva_product_tenant_closed' using errcode = '55000';
  end if;

  v_before := private.eva_product_tenant_json(v_tenant.id, true);
  update private.eva_product_tenants set enabled = p_enabled where id = v_tenant.id;
  perform private.eva_product_tenant_audit(v_tenant.id, v_tenant.product_id,
    case when p_enabled then 'tenant.switched_on' else 'tenant.switched_off' end,
    p_reason, v_before, private.eva_product_tenant_json(v_tenant.id, true));
  return private.eva_product_tenant_json(v_tenant.id, true);
end;
$$;

create or replace function public.eva_product_switch_history(p_product_code text, p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_product public.eva_products;
begin
  if not private.eva_is_active_single_owner(auth.uid()) then
    raise exception 'eva_product_switch_owner_required' using errcode = '42501';
  end if;
  v_product := private.eva_product_canonical(p_product_code);
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', e.id, 'type', e.event_type, 'reason', e.reason,
      'actorUserId', e.actor_user_id, 'occurredAt', e.occurred_at, 'after', e.after_state)
      order by e.occurred_at desc, e.id)
    from (
      select * from private.eva_product_tenant_events
      where product_id = v_product.id and tenant_id is null
      order by occurred_at desc, id
      limit least(greatest(coalesce(p_limit, 50), 1), 200)
    ) e), '[]'::jsonb);
end;
$$;

revoke all on function public.eva_product_switch_set(text, boolean, text) from public, anon;
revoke all on function public.eva_product_tenant_set_enabled(uuid, boolean, text) from public, anon;
revoke all on function public.eva_product_switch_history(text, integer) from public, anon;
grant execute on function public.eva_product_switch_set(text, boolean, text) to authenticated;
grant execute on function public.eva_product_tenant_set_enabled(uuid, boolean, text) to authenticated;
grant execute on function public.eva_product_switch_history(text, integer) to authenticated;

commit;
