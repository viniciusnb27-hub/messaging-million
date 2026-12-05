-- Usuário somente leitura do Cofre (nó privado e consultas). NÃO foi aplicado. A TI roda como
-- superusuário no container yatta-cofre-postgres-1, depois de create-base-schema.sql. A senha vem do
-- ambiente, nunca da linha de comando nem do git, e fica só no arquivo protegido do nó
-- (LEAD_DATA_SOURCE_DSN):
--   read -rs EVA_COFRE_RO_PASSWORD; export EVA_COFRE_RO_PASSWORD   # 32+ caracteres
--   docker exec -i -e EVA_COFRE_RO_PASSWORD yatta-cofre-postgres-1 \
--     psql -U postgres -d mega_data -v ON_ERROR_STOP=1 < create-readonly-role.sql
-- Pode rodar de novo: sem a variável, refaz os GRANTs e mantém a senha atual.

\getenv ro_password EVA_COFRE_RO_PASSWORD

select 'create role lead_data_api_ro'
  where not exists (select 1 from pg_roles where rolname = 'lead_data_api_ro') \gexec

alter role lead_data_api_ro login
  nosuperuser nocreatedb nocreaterole noreplication nobypassrls connection limit 8;

\if :{?ro_password}
  set log_statement = 'none';
  alter role lead_data_api_ro password :'ro_password';
  reset log_statement;
\else
  \echo 'EVA_COFRE_RO_PASSWORD vazia: senha mantida (usuário novo fica sem poder entrar)'
\endif

alter role lead_data_api_ro set default_transaction_read_only = on;
alter role lead_data_api_ro set statement_timeout = '5s';
alter role lead_data_api_ro set idle_in_transaction_session_timeout = '10s';

grant connect on database mega_data to lead_data_api_ro;
grant usage on schema public, eva_base to lead_data_api_ro;
-- Receita: `contacts` e a revisão da ficha (receita_socios entra na contagem de sócios).
grant select on public.receita_estabelecimentos, public.receita_simples, public.receita_empresas,
                public.receita_municipios, public.receita_socios to lead_data_api_ro;
-- Base do iFood e supressão: o job de WhatsApp lê para popular as fichas. Nada de usuários, financeiro etc.
grant select on public.leads, public.lead_suppression_list to lead_data_api_ro;
-- eva_base inteiro, inclusive o que as frentes criarem depois (se aplicado pelo mesmo superusuário).
grant select on all tables in schema eva_base to lead_data_api_ro;
alter default privileges in schema eva_base grant select on tables to lead_data_api_ro;

-- Conferência (deve dar: true, false, true, false):
--   select has_table_privilege('lead_data_api_ro','public.receita_simples','select'),
--          has_table_privilege('lead_data_api_ro','public.receita_simples','insert'),
--          has_table_privilege('lead_data_api_ro','eva_base.empresa','select'),
--          has_table_privilege('lead_data_api_ro','eva_base.empresa','insert');
--
-- Opcional, melhora a velocidade em UF pequena (índice parcial, ~1 a 2 GB, criar fora do horário):
--   create index concurrently receita_estab_ativa_uf_cnpj_idx
--     on public.receita_estabelecimentos (uf, cnpj_digits) where situacao_cadastral = '02';
-- Sem ele o adaptador funciona (faixas de CNPJ), só com mais faixas por chamada.
