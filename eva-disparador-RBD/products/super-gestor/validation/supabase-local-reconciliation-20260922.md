# Reconciliação local de migrations — 2026-09-22

## Conclusão

Não existe um reparo **forward-only** que permita um bootstrap limpo com a
história atual. A migration `202609200025_universal_billing_core.sql` falha
antes de qualquer migration posterior poder ser aplicada, porque recria o
trigger `billing_schedules_touch_updated_at`, já criado por
`202609200005_operations_jobs.sql`.

`supabase migration repair` não é uma solução: ele altera somente o registro de
histórico e não cria os objetos que ficaram ausentes quando a transaction da
migration 025 foi revertida. Marcar a 025 como aplicada deixaria o schema
incompleto para as migrations posteriores.

## Pré-requisitos para a decisão de reparo

- Confirmar, por `supabase migration list` em cada ambiente autorizado, se a
  migration 025 já foi registrada e se o trigger existente foi criado por ela
  ou pela migration 005.
- Confirmar que não há dados reais no ambiente que será usado para a prova de
  bootstrap.
- Escolher um proprietário da história de migrations e registrar a decisão.

Se a história 025 já for imutável em ambientes compartilhados, a saída segura
é preparar uma nova baseline controlada para ambientes novos, com checksum e
prova de schema, sem marcar artificialmente a história antiga como aplicada.
Se ela ainda não tiver sido distribuída, o proprietário da história pode
corrigir a definição duplicada antes do primeiro bootstrap e registrar a
revisão. Esta frente não fez nenhuma dessas alterações.

## Preflight sem banco ativo

`pnpm db:recovery:preflight` lê somente os SQLs versionados e falha se encontrar
nomes de triggers repetidos. Ele não acessa Docker, banco local, Supabase remoto
ou providers. No estado atual, deve apontar precisamente as migrations 005 e 025.

## Checklist de backup, restauração e rollback local

1. Antes de qualquer reparo, manter a pilha local parada e confirmar que não há
   volumes ou containers do projeto em execução.
2. Após uma inicialização saudável, executar o backup local já governado por
   `pnpm backup:drill`; ele cria dump, checksum e evidência sem usar ambiente
   remoto.
3. Restaurar somente em uma instância temporária local, comparar migrations,
   contagens e smoke tests, e só então marcar a restauração como aprovada.
4. Para interromper uma futura pilha local saudável, usar `pnpm exec supabase
stop`. Não usar `--all`, que poderia parar outros projetos locais.
5. Não usar `--no-backup`, `db reset`, `migration repair` ou remoção de volume
   como resposta ao bloqueio sem uma decisão explícita: esses passos exigem um
   banco funcional e podem descartar o estado local.

## Retomada da certificação

Depois da decisão de reconciliação e de um `supabase start --yes` verde, os
gates pendentes são: reset/seeds local, geração de tipos, pgTAP incluindo
`004_manual_customer_contract.test.sql`, prova positiva e negativa de RLS,
provisionamento dos dois tenants e drill de restauração temporária.
