-- MobiPedidos na EVA: a loja pública e o rastreio passam pela edge
-- pedidos-order-core (service role), porque o pre-request da API da EVA
-- recusa chamadas anônimas. A edge chama só estas três RPCs do schema pedidos.
-- Não muda nenhuma RPC nem tabela; só concede EXECUTE à service role.
-- Não aplicar em produção sem o dono pedir.
begin;

grant execute on function pedidos.mobipedidos_public_storefront(text) to service_role;
grant execute on function pedidos.mobipedidos_track_order(text) to service_role;
-- Já concedido pelo port; repetido aqui para a edge não depender da ordem.
grant execute on function pedidos.mobipedidos_create_order(text, text, jsonb) to service_role;

commit;
