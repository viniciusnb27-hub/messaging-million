-- MobiPedidos na EVA: eventos "billable" vão para a caixa de eventos única.
--
-- O pedido confirmado (e o estorno, no cancelamento) já grava o evento em
-- pedidos_private.outbox_events na mesma transação. Este trigger repassa os
-- dois tipos de medição para private.eva_event_inbox_enqueue (cobrança e BI
-- unificados, PR #633), também na mesma transação.
--
--   * Só MEDIÇÃO: o plano do MobiPedidos é mensal (Free/Completo/IA); nada é
--     cobrado por pedido. order_total_cents é GMV do restaurante, não receita.
--   * Sem dependência rígida: se a função da caixa ainda não existir, não faz
--     nada; se ela falhar, registra WARNING e o pedido segue. O outbox continua
--     sendo a fonte para reconciliar.
--   * Desligado por flag: pedidos_private.runtime_flags key
--     billable_event_inbox_forward nasce false. Com ela desligada nada é
--     repassado (o outbox continua gravando). Ligar só quando o dono pedir:
--     update pedidos_private.runtime_flags set enabled = true, updated_at = now()
--     where key = 'billable_event_inbox_forward';
--   * A instância do registro central (eva_product_tenants) é resolvida pelo
--     processador da caixa (external_kind = 'pedidos_tenant'); aqui vai null.
--
-- Não aplicar em produção sem o dono pedir.
begin;

insert into pedidos_private.runtime_flags (key, enabled)
values ('billable_event_inbox_forward', false)
on conflict (key) do nothing;

create or replace function pedidos_private.mobipedidos_forward_billable_event()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_product_id uuid;
begin
  if new.event_type not in ('mobipedidos.order.billable.v1', 'mobipedidos.order.billable_reversed.v1') then
    return null;
  end if;
  if not coalesce(
    (select f.enabled from pedidos_private.runtime_flags f where f.key = 'billable_event_inbox_forward'),
    false
  ) then
    return null;
  end if;
  if to_regprocedure(
    'private.eva_event_inbox_enqueue(text,text,text,uuid,uuid,uuid,timestamptz,jsonb)'
  ) is null then
    return null;
  end if;

  select p.id into v_product_id from public.eva_products p where p.code = 'MOBIPEDIDOS';

  begin
    execute 'select private.eva_event_inbox_enqueue($1, $2, $3, $4, $5, $6, $7, $8)'
      using 'mobipedidos', new.event_type, new.aggregate_id::text, v_product_id,
        null::uuid, null::uuid, new.created_at, new.payload;
  exception when others then
    raise warning 'pedidos billable forward failed (%): outbox % kept for reconciliation',
      sqlstate, new.id;
  end;
  return null;
end;
$$;

revoke all on function pedidos_private.mobipedidos_forward_billable_event() from public, anon, authenticated;

drop trigger if exists mobipedidos_forward_billable_event on pedidos_private.outbox_events;
create trigger mobipedidos_forward_billable_event
after insert on pedidos_private.outbox_events
for each row
when (new.event_type in ('mobipedidos.order.billable.v1', 'mobipedidos.order.billable_reversed.v1'))
execute function pedidos_private.mobipedidos_forward_billable_event();

commit;
