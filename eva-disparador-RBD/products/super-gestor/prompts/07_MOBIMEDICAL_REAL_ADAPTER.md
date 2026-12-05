# IMPLEMENTAR ADAPTER REAL MOBIMEDICAL/LSX

## Pré-requisitos

- API oficial;
- sandbox;
- autenticação;
- campos obrigatórios;
- status;
- suspensão/reativação/cancelamento;
- primeiro acesso;
- webhook.

## Limite absoluto

Não consultar nem persistir prontuário, diagnóstico, prescrição, atestado, consulta ou gravação.

## Aceite

- provisioning idempotente;
- falha abre pendência manual;
- pagamento não é repetido;
- suspensão/cancelamento refletem por beneficiário;
- outbox EVA recebe somente status comercial.
