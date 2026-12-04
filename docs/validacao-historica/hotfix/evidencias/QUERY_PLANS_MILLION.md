# Consultas com backlog real de um milhão

Foram persistidos **1.000.000 registros em `messages` e 1.000.000 em `message_outbox`** em PostgreSQL 14.22 local, com dados sintéticos e os índices da migração V1. Nenhum número real, envio externo ou banco do usuário foi utilizado. A carga SQL inicial levou 24,18 segundos; esse valor não mede a ingestão pela API.

A consulta anterior de seleção da outbox fazia varredura das duas tabelas, hash join e ordenação em disco antes de aplicar o limite. O ajuste separa os agendamentos de pendentes e leases expirados, usa `statement_timestamp()` nos filtros de intervalo e consulta a elegibilidade da mensagem por chave primária correlacionada, antes do `LIMIT`.

| Cenário | Limite | Consulta anterior, duas execuções | Consulta ajustada, duas execuções |
| --- | ---: | ---: | ---: |
| 1.000.000 pendentes | 100 | 1206.085–1337.664 ms | 0.387–0.646 ms |
| 1.000.000 pendentes | 500 | 1195.951–1219.266 ms | 1.480–3.426 ms |
| 560.383 pendentes + 439.617 entregues | 100 | 704.315–729.250 ms | 0.250–0.264 ms |
| 560.383 pendentes + 439.617 entregues | 500 | 714.623–718.281 ms | 1.665–2.079 ms |
| 1.000 outboxes inelegíveis no início | 100 | 1187.759–1201.927 ms | 3.227–4.170 ms |
| 1.000 outboxes inelegíveis no início | 500 | 1332.143–1355.697 ms | 5.190–11.968 ms |

No cenário misto, apenas separar o `OR` e manter um JOIN comum ainda permitiu um plano com hash join e sort global: **667,871–695,179 ms para 500 candidatos**. Por isso, a versão final usa a consulta correlacionada. O plano ajustado usa `message_outbox_pending_idx` e `messages_pkey` e não ordena o backlog inteiro.

O cenário com 1.000 outboxes inelegíveis no início retornou o lote completo de 100 ou 500 mensagens elegíveis. A filtragem acontece antes do limite; não foi introduzida seleção limitada antes de validar a mensagem. Leases expirados continuam com prioridade e o limite total é compartilhado entre os dois caminhos.

A verificação de expiração, com um milhão de pendentes e nenhum vencido, mudou de **101,627–104,829 ms**, com varredura de um milhão de registros, para **0,010–0,025 ms**, usando `messages_expiration_idx`. O relógio vivo foi preservado na criação dos leases e na reserva global de pacing.

`stats()` permanece uma contagem exata proporcional ao volume consultado. Nas execuções medidas, levou aproximadamente **66–83 ms**. Evitar consultas de estatísticas por mensagem; este ajuste não introduz contadores compartilhados ou cache com dados desatualizados.

Nenhuma alteração de schema foi necessária: os índices V1 já atendem às novas consultas. Não há migração V2, reconstrução de índices, limpeza de dados ou alteração de limites de envio neste ajuste.

As medições são de `EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)`, com duas execuções por consulta e transações revertidas. **Não medem a vazão do sistema completo**, os updates individuais dos leases, a fila, o pacing ou a entrega pelo WhatsApp; tampouco constituem um teste de 24 horas. Tempos no Windows do usuário podem ser diferentes. Os planos completos, SQL, buffers e limites estão em [query-plans-million.json](query-plans-million.json).
