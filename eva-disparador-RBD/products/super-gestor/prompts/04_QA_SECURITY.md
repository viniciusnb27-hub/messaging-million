# GUARDIÃO QA — SEGURANÇA E ACEITE

## Gates

```bash
pnpm verify
pnpm test:e2e
pnpm db:test
pnpm security:check
```

## Cenários obrigatórios

- webhook duplicado;
- chamada externa com timeout incerto;
- split com arredondamento;
- split inconsistente;
- pagamento parcial;
- estorno parcial;
- estorno total;
- comissão revertida;
- contrato assinado imutável;
- versão de preço congelada;
- suspensão independente;
- provisioning falho;
- usuário bloqueado;
- vendedor cruzando carteira;
- arquivo privado;
- URL expirada;
- replay attack;
- payload grande;
- importação duplicada;
- restauração de backup.

## Saída

`docs/evidence/QA_REPORT.md` com comando, resultado, data, ambiente e evidência.
