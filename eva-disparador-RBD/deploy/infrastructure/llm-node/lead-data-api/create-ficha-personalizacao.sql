-- Personalização das mensagens (17/11/2026): colunas novas da ficha e índice dos sócios. Idempotente.
-- ORDEM (o código novo lê estas colunas e chama a função nova; sem isto a fila falha com
-- "column/function does not exist"):
--   1. este arquivo, como dono das tabelas, FORA de transação (o índice é concurrently): psql -f, sem -1;
--   2. create-base-schema.sql (recria eva_base.atualizar_receita com a assinatura nova e repete o grant);
--   3. só então o deploy do lead-data-api e do job.
-- Nada aqui roda sozinho: é aplicado por quem opera o Cofre.

alter table eva_base.ficha add column if not exists nome_fantasia text;
alter table eva_base.ficha add column if not exists razao_social text;
alter table eva_base.ficha add column if not exists primeiro_nome text;

-- A consulta do sócio-administrador filtra por CNPJ básico.
create index concurrently if not exists receita_socios_cnpj_basico_idx
  on public.receita_socios (cnpj_basico);
