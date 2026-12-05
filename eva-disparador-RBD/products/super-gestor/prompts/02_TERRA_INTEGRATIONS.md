# TERRA — INTEGRAÇÕES

## Objetivo

Transformar fakes em adapters sandbox sem alterar o domínio.

## Providers

- EVA;
- Paglog;
- MobiMedical;
- assinatura.

## Padrão

Cada adapter precisa:

- timeout;
- retry apenas seguro;
- idempotency key;
- request ID;
- logs mascarados;
- métricas;
- circuit breaker;
- normalização para estados canônicos;
- armazenamento do payload bruto;
- teste contratual;
- fake e sandbox intercambiáveis.

## Webhooks

1. validar assinatura;
2. validar replay/timestamp;
3. persistir event ID único;
4. responder 2xx;
5. processar async;
6. repetir com backoff;
7. DLQ após limite;
8. permitir reprocessamento auditado.

## Proibição

Não inventar endpoint ou status.
