# Paglog

## Estado

- interface pronta;
- fake provider pronto;
- ledger pronto;
- split pronto;
- webhooks/inbox prontos;
- conciliação modelada;
- adapter real bloqueado.

## Regra

Não inferir endpoint, header, algoritmo de assinatura, status ou payload.

## Checklist do Jean

1. OpenAPI/Swagger/Postman.
2. Sandbox.
3. Credenciais e autenticação.
4. Idempotência.
5. Criação e deduplicação de pagadores.
6. KYC de recebedores.
7. Pix.
8. Boleto.
9. Multa, juros e descontos.
10. Split por valor e percentual.
11. Taxas.
12. Webhooks.
13. Estorno parcial e total.
14. Reversão de split.
15. Chargeback.
16. Liquidação.
17. Extrato e conciliação.
18. Rate limit e timeouts.
19. Ambiguidade após timeout.
20. Processo de homologação.

## Timeout

Quando uma chamada pode ter sido concluída externamente, o sistema registra resultado incerto e consulta a Paglog antes de repetir.
