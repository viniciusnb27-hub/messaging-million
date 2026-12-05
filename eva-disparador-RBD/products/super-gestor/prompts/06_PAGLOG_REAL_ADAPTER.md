# IMPLEMENTAR ADAPTER REAL PAGLOG

## Pré-requisitos obrigatórios

Anexar ao repositório:

- documentação oficial;
- OpenAPI/Swagger/Postman;
- sandbox;
- credenciais;
- exemplos de webhook;
- matriz de status;
- regra de assinatura;
- idempotência;
- split;
- estorno;
- liquidação.

Sem esses itens, pare e informe o bloqueio. Não faça inferências.

## Execução

1. Mapear operações oficiais para `PaymentProvider`.
2. Criar fixtures sanitizadas.
3. Implementar client HTTP.
4. Implementar autenticação.
5. Implementar idempotência.
6. Implementar criação/consulta/cancelamento.
7. Implementar Pix e boleto.
8. Implementar recebedores/KYC.
9. Implementar split.
10. Implementar devolução.
11. Implementar liquidação.
12. Implementar webhook.
13. Criar normalizador de status.
14. Criar testes contratuais sandbox.
15. Criar reconciliador.
16. Criar health check.
17. Documentar timeout ambíguo.
18. Manter fake provider.

## Aceite

- mesmo comando repetido não duplica;
- split fecha;
- webhook duplicado não duplica;
- timeout é reconciliado;
- estorno reverte split conforme API;
- dados sensíveis não aparecem em log.
