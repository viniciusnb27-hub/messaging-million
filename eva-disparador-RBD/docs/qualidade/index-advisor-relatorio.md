# index_advisor — relatório de índices (08/11/2026)

## Estado em produção (só leitura, `list_extensions`)

- `index_advisor` 0.2.0: disponível, **não instalada**. `hypopg` 1.4.1 (dependência): disponível, não instalada.
- `pg_stat_statements` 1.11: instalada em `extensions`.
- A migration `20261112000000_eva_index_advisor_extension.sql` instala as duas no schema `extensions` e deixa EXECUTE só para `service_role`; a consulta do `index_advisor` roda como service_role (ou postgres). Nada foi aplicado em produção.

## Top 10 consultas lentas

Não gerado: a leitura de `pg_stat_statements` em produção não foi autorizada nesta sessão. Rodar depois, só leitura:

```sql
select left(regexp_replace(query, '\s+', ' ', 'g'), 400) as consulta,
       calls, round(mean_exec_time::numeric, 1) as media_ms,
       round(total_exec_time::numeric, 0) as total_ms
from extensions.pg_stat_statements
where calls >= 5
  and query !~* '(pg_catalog|pg_stat|information_schema|set_config|supabase_|realtime\.|storage\.|auth\.|cron\.)'
order by mean_exec_time desc
limit 10;
```

## Sugestão de índice por consulta (depois do deploy)

Para cada consulta `SELECT` do top 10 (sem parâmetros `$1`; troque por valores reais):

```sql
select * from extensions.index_advisor('select ... where ...');
```

Retorna `startup_cost_before/after`, `total_cost_before/after` e `index_statements`. Só considere se o custo cair de forma relevante.

## Não duplicar

- `chore/banco-indices-b1-b3` já está na main (ancestral); nenhuma migration pendente nela.
- PR #1009 (índices): migration não localizada por busca na main. Antes de criar qualquer índice sugerido, conferir `pg_indexes` e as migrations com `create index`.
- Base anterior: `docs/empresa/auditoria-banco-20261023.md` e `ESCALA-60MIL-RELATORIO.md`.

## Regras

- Índice sugerido vira migration aditiva (`create index concurrently if not exists`), por trem, com aprovação do dono. Este relatório não cria índice.
