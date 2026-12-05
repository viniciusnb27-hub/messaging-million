-- Usuário de escrita da Base de Leads (só o esquema eva_base). NÃO foi aplicado. A TI roda como
-- superusuário no container yatta-cofre-postgres-1, depois de create-base-schema.sql e
-- create-readonly-role.sql. A senha vem do ambiente, nunca da linha de comando nem do git, e fica só
-- no arquivo protegido do nó (LEAD_BASE_DSN):
--   read -rs EVA_COFRE_RW_PASSWORD; export EVA_COFRE_RW_PASSWORD   # 32+ caracteres
--   docker exec -i -e EVA_COFRE_RW_PASSWORD yatta-cofre-postgres-1 \
--     psql -U postgres -d mega_data -v ON_ERROR_STOP=1 < create-base-role.sql
-- Pode rodar de novo: sem a variável, refaz os GRANTs e mantém a senha atual.

\getenv rw_password EVA_COFRE_RW_PASSWORD

select 'create role lead_base_rw'
  where not exists (select 1 from pg_roles where rolname = 'lead_base_rw') \gexec

alter role lead_base_rw login
  nosuperuser nocreatedb nocreaterole noreplication nobypassrls connection limit 8;

\if :{?rw_password}
  set log_statement = 'none';
  alter role lead_base_rw password :'rw_password';
  reset log_statement;
\else
  \echo 'EVA_COFRE_RW_PASSWORD vazia: senha mantida (usuário novo fica sem poder entrar)'
\endif

-- Os jobs de carga pedem mais tempo com `set statement_timeout` na própria sessão.
alter role lead_base_rw set statement_timeout = '8s';
alter role lead_base_rw set idle_in_transaction_session_timeout = '15s';

grant connect on database mega_data to lead_base_rw;
grant usage on schema eva_base to lead_base_rw;
grant select, insert, update on all tables in schema eva_base to lead_base_rw;
alter default privileges in schema eva_base grant select, insert, update on tables to lead_base_rw;
-- Regras, alvos, segmentos e notas são trocados por inteiro pelas funções definir_*;
-- as tabelas de e-mail, pelas funções de create-email-tags.sql.
grant delete on eva_base.afinidade_regra, eva_base.fila_alvo, eva_base.segmento, eva_base.afinidade,
                eva_base.email_contabil, eva_base.email_ocorrencia to lead_base_rw;
grant execute on all functions in schema eva_base to lead_base_rw;
-- Fora do eva_base, só leitura: a supressão (upsert_ficha) e a Receita (cargas por município).
grant usage on schema public to lead_base_rw;
grant select on public.lead_suppression_list, public.receita_estabelecimentos, public.receita_simples,
                public.receita_empresas, public.receita_municipios to lead_base_rw;

-- Conferência (deve dar: true, false, true, false, false):
--   select has_table_privilege('lead_base_rw','eva_base.empresa','insert'),
--          has_table_privilege('lead_base_rw','eva_base.empresa','delete'),
--          has_table_privilege('lead_base_rw','public.receita_simples','select'),
--          has_table_privilege('lead_base_rw','public.receita_simples','insert'),
--          has_table_privilege('lead_base_rw','public.leads','select');
