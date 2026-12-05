# Recuperacao controlada de um unico inbound apos 429

## Alvo autorizado

- Job: `4507d0cd-fa4c-4090-b5f0-1bed0e0fd00c`
- Motivo preservado: falha transitória de capacidade OpenAI (`429`), sem recibo de envio ao provedor.
- Escopo: uma tentativa do job identificado. Esta recuperacao nao autoriza o reprocessamento de outras mensagens adiadas.

## Precondicoes obrigatorias

1. Confirmar que a conta/modelo do agente voltou a aceitar uma geracao real sem `429`.
2. Manter `EVA_AGENT_REPLIES_ENABLED=false` no scheduler/consumidor global. O scheduler sempre envia apenas `{ "limit": 1 }`; ele nao aceita `job_id` e, se reativado, pode selecionar qualquer job elegivel da fila geral.
3. Confirmar no banco que o job alvo continua `failed` ou `pending`, com menos de cinco tentativas, e que nao existe recibo de envio WhatsApp para a mensagem.
4. Confirmar novamente, no momento da tentativa, agente ativo, conversa ativa/despausada, atribuicao de device vigente, flag de efeito externo e scope reativo valido para a mesma conversa.
5. Confirmar que o job esta vencido (`next_attempt_at <= now()`). A claim unitária intencionalmente nao antecipa retry; se ainda nao estiver vencido, aguardar em vez de editar o registro para forcá-lo.

## Execucao permitida

Fazer **uma unica** chamada interna autenticada a `process-message-worker` com o corpo abaixo e o cabecalho de respostas de agente explicitamente habilitado apenas nessa chamada:

```json
{ "job_id": "4507d0cd-fa4c-4090-b5f0-1bed0e0fd00c" }
```

O handler encaminha esse corpo para `claim_agent_message_job`, que trava e atualiza exclusivamente aquele UUID; nao ha fallback para `claim_agent_message_jobs` quando `job_id` esta presente.

## Decisao por recibo

- `claimed: 1, succeeded: 1`: registrar o recibo e manter o scheduler global desligado; a fila de mensagens adiadas permanece preservada.
- `claimed: 0`: nao reenviar nem habilitar o scheduler. Investigar qual precondicao falhou (prazo, status, scope, conversa, dispositivo ou gate de efeito externo).
- `claimed: 1, failed: 1`: manter o scheduler desligado, registrar o novo erro e aguardar nova verificacao de capacidade antes de qualquer nova tentativa.
- Qualquer evidencia de envio ambigua: parar a recuperacao e reconciliar o recibo do provedor antes de nova tentativa.

## Fora do escopo

Este procedimento nao descarta, altera ou reenfileira em massa as mensagens adiadas. A decisao sobre essas mensagens precisa de uma politica separada de expiracao/revisao e autorizacao explicita.
