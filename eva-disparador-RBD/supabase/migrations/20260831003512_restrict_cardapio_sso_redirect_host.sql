-- Keep handoff tokens bound to the reviewed MobiPedidos consumers.  The Edge
-- layer applies the same allowlist, while this constraint preserves the
-- boundary even for service-role RPC callers.
alter table private.eva_product_broker_handoffs
  add constraint eva_product_broker_handoffs_redirect_origin_check
  check (
    redirect_uri ~ '^https://cardapio\.yattatecnologia\.com(?:/[^?#]*)?(?:\?[^#]*)?$'
    or redirect_uri ~ '^https://staging\.cardapio\.yattatecnologia\.com(?:/[^?#]*)?(?:\?[^#]*)?$'
  );
