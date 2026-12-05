# Motor de preços

O motor em `packages/domain/src/pricing.ts` cobre o formulário real:

- adesão fixa;
- adesão por pessoa;
- adesão parcelada por pessoa;
- manutenção fixa;
- manutenção por pessoa;
- manutenção como percentual da adesão;
- adicionais;
- descontos;
- telemedicina por vida.

## Fórmula histórica

O contrato físico apresenta:

```text
valor por dependente
× número de parcelas
× quantidade cobrada
= adesão total

percentual mensal
× adesão total
= manutenção complementar
```

Como os detalhes finais não estão fechados, a fórmula é configuração versionada.

## Produção

Não habilitar produtos até:

- definir pessoas cobradas;
- definir base percentual;
- definir simultaneidade de adesão e manutenção;
- definir reajustes;
- aprovar valores.
