# Plano de testes

## Unitários

- dinheiro;
- preço;
- percentual;
- arredondamento;
- split;
- comissão;
- reversão;
- máquinas de estado;
- validação de eventos.

## Integração

- migrations;
- RLS;
- auth;
- inbox/outbox;
- idempotência;
- storage;
- Edge Functions;
- reconciliação.

## Contratuais

Para cada provider real:

- request válido;
- request duplicado;
- timeout;
- 4xx;
- 5xx;
- assinatura inválida;
- status desconhecido;
- paginação;
- estorno;
- reversão.

## E2E

- lead EVA até ativação;
- funeral apenas;
- telemedicina apenas;
- combo;
- assinatura recusada;
- cobrança vencida;
- pagamento duplicado;
- provisioning falho;
- cancelamento parcial;
- reembolso e comissão revertida;
- usuário tentando acessar carteira alheia.

## Produção

- smoke test;
- canário;
- reconciliador;
- rollback;
- backup/restore.
