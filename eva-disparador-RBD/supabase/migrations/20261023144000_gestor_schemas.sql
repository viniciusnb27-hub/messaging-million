-- GestorFlow (Super Gestor / EVA Flow) no banco da EVA.
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
--
-- gestor          tabelas, views e comandos que a tela do GestorFlow usa (exposto no PostgREST
--                 só quando o dono acrescentar "gestor" em Exposed schemas).
-- gestor_private  regras internas, jobs, Vault e helpers de RLS. Nunca exposto na API.
--
-- Os privilégios padrão de gestor espelham os que o Supabase aplica em public, porque o código
-- portado foi escrito e testado com eles; cada tabela tem RLS ligada e as migrations seguintes
-- revogam o que não deve ser acessível. Nada aqui altera public, private ou auth da EVA.

begin;

create schema if not exists gestor;
create schema if not exists gestor_private;

revoke all on schema gestor from public;
revoke all on schema gestor_private from public;

grant usage on schema gestor to anon, authenticated, service_role;
grant usage on schema gestor_private to authenticated, service_role;

-- Clientes recebem só DML (a RLS decide as linhas); TRUNCATE, REFERENCES e TRIGGER ficam
-- só com service_role, porque TRUNCATE ignora a RLS.
alter default privileges for role postgres in schema gestor
  grant select, insert, update, delete on tables to anon, authenticated;
alter default privileges for role postgres in schema gestor
  grant all on tables to service_role;
alter default privileges for role postgres in schema gestor
  grant all on sequences to anon, authenticated, service_role;
alter default privileges for role postgres in schema gestor
  grant execute on functions to anon, authenticated, service_role;

comment on schema gestor is
  'GestorFlow: dados e comandos por empresa cliente (organization_id), isolados por RLS.';
comment on schema gestor_private is
  'GestorFlow: funções internas. Não exposto no PostgREST.';

commit;
