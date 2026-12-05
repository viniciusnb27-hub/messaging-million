-- MobiPedidos no banco da EVA (banco único, um schema por produto).
--
--   pedidos          tabelas e RPCs do produto, RLS ligada; exposto pela API
--                    só depois que o dono incluir "pedidos" nos schemas da API.
--   pedidos_private  o que era "internal" no MobiPedidos (filas, auditoria,
--                    idempotência, helpers SECURITY DEFINER). Sem USAGE para
--                    anon/authenticated, igual ao private da EVA.
--
-- Login único: auth.uid() é a identidade do Supabase Auth da EVA; as
-- memberships do restaurante guardam o id do perfil EVA, resolvido por
-- pedidos_private.current_user_id() (mesma regra de
-- private.eva_resolve_profile_user_id). Não altera nada em public.
begin;

create schema if not exists pedidos;
create schema if not exists pedidos_private;
revoke all on schema pedidos from public;
revoke all on schema pedidos_private from public, anon, authenticated;
grant usage on schema pedidos to anon, authenticated, service_role;

create or replace function pedidos_private.current_user_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(private.eva_resolve_profile_user_id(auth.uid()), auth.uid())
$$;
revoke all on function pedidos_private.current_user_id() from public;
grant execute on function pedidos_private.current_user_id() to anon, authenticated, service_role;

comment on schema pedidos is 'MobiPedidos (cardápio, pedidos e operação). Copiado do pedidosfreemobi.';
comment on schema pedidos_private is 'MobiPedidos: interno (antigo schema internal). Sem acesso do navegador.';

commit;
