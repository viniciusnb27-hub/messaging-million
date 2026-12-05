# GestorFlow — backup e restore (drill)

Objetivo: provar que os dados do GestorFlow (schema `gestor`, registro `private.eva_product_*`,
`public.crm_empresas`) voltam de um backup. Faça antes do go-live de cada cliente e depois a cada
trimestre. O drill nunca restaura em cima da produção.

Banco: projeto Supabase da EVA (`cuzhggjtfamlhdvbzafj`). O GestorFlow vive no mesmo banco.

## Pré-requisitos

- Backup diário ativo no Supabase (se houver PITR, anote a janela). Confira no painel:
  Database → Backups.
- Um projeto Supabase de teste vazio (ou uma branch de banco) para receber o restore.
- `pg_dump` e `pg_restore` na versão do Postgres do projeto.

## Passos

1. **Escolher o ponto.** Anote o backup (data e hora) que será restaurado.
   - Evidência: [ ] data/hora: **\_\_** ; tipo (diário / PITR): **\_\_**
2. **Contar linhas na origem** (só leitura, na produção):

   ```sql
   select 'organizations' as t, count(*) from gestor.organizations
   union all select 'scheduled_jobs', count(*) from gestor.scheduled_jobs
   union all select 'eva_product_tenants', count(*) from private.eva_product_tenants
   union all select 'crm_empresas', count(*) from public.crm_empresas;
   ```

   - Evidência: [ ] resultado colado: **\_\_**

3. **Restaurar no destino de teste.** Pelo painel (Restore to a new project) ou, em dump manual,
   `pg_dump --schema=gestor --schema=private -Fc` da produção e `pg_restore` no destino.
   Nunca use a produção como destino.
   - Evidência: [ ] ref do destino: **\_\_** ; início e fim: **\_\_**
4. **Contar linhas no destino** com a mesma consulta do passo 2.
   - Evidência: [ ] resultado colado: **\_\_** ; bate com a origem? [ ] sim [ ] não
5. **Conferir o cliente.** No destino, o Celomar existe e segue como estava:

   ```sql
   select slug, enabled from private.eva_product_tenants where slug = 'celomar';
   select slug from gestor.organizations where slug = 'celomar-patrimonio';
   ```

   - Evidência: [ ] resultado: **\_\_**

6. **Conferir segredos.** Backup de banco não leva os secrets das Edge Functions. Confirme que a
   lista de secrets está guardada fora do banco (cofre do dono).
   - Evidência: [ ] cofre confirmado por: **\_\_**
7. **Medir o tempo.** Do passo 3 ao 4. É o RTO real. A idade do backup é o RPO.
   - Evidência: [ ] RTO: **\_\_** ; RPO: **\_\_**
8. **Apagar o destino de teste** (tem dados de cliente).
   - Evidência: [ ] apagado em: **\_\_**

## Resultado do drill

| Data | Quem fez | Backup usado | RTO | RPO | Bateu com a origem? |
| ---- | -------- | ------------ | --- | --- | ------------------- |
|      |          |              |     |     |                     |

Se não bater, abra pendência no `docs/ESTADO-ATUAL.md` e não ligue o cliente.
