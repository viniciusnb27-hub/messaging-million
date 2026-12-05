# Solicitação técnica — API Paglog

Para conectar o Yatta Gestor de Negócios à Paglog, precisamos da especificação
oficial. Não serão inferidos endpoints.

## Entregáveis

1. OpenAPI/Swagger ou coleção Postman.
2. Base URL de sandbox e produção.
3. Credenciais de sandbox.
4. Autenticação e rotação de chaves.
5. Cabeçalhos e algoritmo de assinatura.
6. Idempotência e prazo de retenção da chave.
7. Criação, consulta e deduplicação de pagador.
8. Cadastro/KYC de recebedor.
9. Emissão de Pix.
10. Emissão de boleto.
11. Multa, juros, desconto e segunda via.
12. Split por valor e por percentual.
13. Taxas e responsável por tarifas.
14. Estados completos de cobrança.
15. Webhooks, replay e retentativas.
16. Cancelamento.
17. Estorno total e parcial.
18. Reversão de split.
19. Chargeback.
20. Liquidação.
21. Extrato e conciliação.
22. Rate limits, paginação e timeouts.
23. Procedimento quando o resultado de uma chamada é incerto.
24. Processo de homologação e aprovação para produção.

## Critérios de aceite

- idempotência comprovada;
- webhook duplicado sem efeito duplicado;
- split fecha exatamente a cobrança;
- estorno/reversão conciliados;
- consulta após timeout ambíguo;
- nenhum dado sensível em logs.
