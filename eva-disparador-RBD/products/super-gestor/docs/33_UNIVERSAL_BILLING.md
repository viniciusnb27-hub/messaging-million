# Motor universal de recebíveis

Um único motor atende plano mensal, adesão parcelada, venda de veículo, aluguel, uso excedente e cobrança avulsa.

```text
Acordo financeiro
→ componentes
→ cronograma
→ obrigações
→ cobrança
→ pagamento
→ alocação
→ saldo/ajustes
```

## Tipos

- `ONE_TIME`;
- `FIXED_INSTALLMENTS`;
- `RECURRING`;
- `HYBRID`;
- `USAGE_BASED`.

## Garantias

- centavos inteiros;
- geração idempotente;
- pagamentos alocados por waterfall;
- ajustes append-only;
- liquidação antecipada com memória de cálculo;
- renegociação versionada;
- segunda via compartilhada por CPF/CNPJ + OTP.

Código: `packages/domain/src/billing-engine.ts`; banco: migrations 25, 39 e 41.
