-- MobiPedidos, Gestão: a Diretoria aprova conexão de canal e enxerga a venda com falha pela tela.
--
-- 1. public.eva_mobipedidos_backoffice_channel_approve: wrapper de pedidos.mobipedidos_channel_approve_connection,
--    que segue só de service_role. Sobe a conexão de pending_approval para sandbox e nada além disso: ir para
--    active continua manual, na homologação. A auditoria (channel.approve em pedidos_private.audit_log, com o
--    usuário logado) é a da função interna. A tela manda o merchant que mostrou: o lojista pode trocar o merchant
--    com a conexão ainda pendente, e a evidência de posse vale para aquele merchant, não para o novo.
-- 2. public.eva_mobipedidos_backoffice_store_channel_connections: conexões da loja para a tela. Sem configuration
--    nem last_error, que é texto cru do canal.
-- 3. public.eva_mobipedidos_backoffice_failed_sales: vendas FAILED para a ação de reprocessar. E-mail só mascarado.
--
-- Webhook, polling e ingestão não mudam: conexão pending_approval segue fora até a aprovação. Nenhuma flag nova.
-- SECURITY DEFINER (justificativa): pedidos.mobipedidos_channel_approve_connection e as tabelas privadas não têm
-- GRANT para authenticated. As três funções abaixo passam primeiro por mobipedidos_backoffice_require
-- (admin ou c_level) e têm search_path vazio.
-- Rollback (forward-fix): drop function public.eva_mobipedidos_backoffice_channel_approve(uuid, text, text),
-- public.eva_mobipedidos_backoffice_store_channel_connections(uuid) e
-- public.eva_mobipedidos_backoffice_failed_sales(integer). Conexão já aprovada fica em sandbox.
-- Não aplicar em produção sem o dono.

begin;

-- A evidência vai até 200 caracteres porque a função interna guarda só isso: cortar calado perderia a prova.
create function public.eva_mobipedidos_backoffice_channel_approve(
  p_connection_id uuid,
  p_evidence text,
  p_external_merchant_id text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_evidence text := btrim(coalesce(p_evidence, ''));
  v_merchant text;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  if char_length(v_evidence) not between 5 and 200 then
    raise exception 'MP-CHANNEL-400-EVIDENCE' using errcode = 'P0001';
  end if;

  select c.external_merchant_id into v_merchant
  from pedidos.channel_connections c
  where c.id = p_connection_id and c.status = 'pending_approval'
  for update;
  if not found then
    raise exception 'MP-CHANNEL-404-CONNECTION' using errcode = 'P0001';
  end if;
  if v_merchant is distinct from p_external_merchant_id then
    raise exception 'MP-CHANNEL-409-MERCHANT_CHANGED' using errcode = 'P0001';
  end if;

  return pedidos.mobipedidos_channel_approve_connection(p_connection_id, v_evidence);
end;
$$;

revoke all on function public.eva_mobipedidos_backoffice_channel_approve(uuid, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_backoffice_channel_approve(uuid, text, text) to authenticated;

create function public.eva_mobipedidos_backoffice_store_channel_connections(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_items jsonb;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  if not exists (select 1 from pedidos.restaurants r where r.id = p_restaurant_id) then
    raise exception 'MP-BACKOFFICE-404' using errcode = 'P0002';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', c.id, 'channel_code', c.channel_code, 'status', c.status,
    'external_merchant_id', c.external_merchant_id, 'updated_at', c.updated_at)
    order by c.channel_code), '[]'::jsonb)
  into v_items
  from pedidos.channel_connections c
  where c.restaurant_id = p_restaurant_id;

  return jsonb_build_object('generated_at', now(), 'items', v_items);
end;
$$;

revoke all on function public.eva_mobipedidos_backoffice_store_channel_connections(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_backoffice_store_channel_connections(uuid) to authenticated;

-- can_reprocess repete a trava do cancelamento de eva_mobipedidos_sale_reprocess. A trava do plano (FREE depois
-- de desfazer o cancelamento) só existe dentro dela: nesse caso a recusa vem na hora de confirmar.
create function public.eva_mobipedidos_backoffice_failed_sales(p_limit integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 100), 1), 200);
  v_items jsonb;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  select coalesce(jsonb_agg(jsonb_build_object(
    'sale_id', f.id, 'store_name', f.store_name, 'plan_code', f.plan_code,
    'email_hint', f.email_hint, 'error_code', f.provision_error_code,
    'attempts', f.provision_attempts, 'failed_at', f.updated_at, 'can_reprocess', f.can_reprocess)
    order by f.updated_at, f.id), '[]'::jsonb)
  into v_items
  from (
    select v.id, v.store_name, v.plan_code, v.provision_error_code, v.provision_attempts, v.updated_at,
      left(v.customer_email, 1) || '***@' || split_part(v.customer_email, '@', 2) as email_hint,
      (s.status <> 'CANCELLED' and s.cancel_status = 'REQUESTED' and s.cancel_attempts = 0
        and s.cancel_retry_after is null) as can_reprocess
    from private.eva_product_sales v
    join private.eva_product_subscriptions s on s.id = v.subscription_id
    where v.status = 'FAILED' and s.product_code = 'MOBIPEDIDOS'
    order by v.updated_at, v.id
    limit v_limit
  ) f;

  return jsonb_build_object('generated_at', now(), 'items', v_items);
end;
$$;

revoke all on function public.eva_mobipedidos_backoffice_failed_sales(integer)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_backoffice_failed_sales(integer) to authenticated;

notify pgrst, 'reload schema';
commit;
