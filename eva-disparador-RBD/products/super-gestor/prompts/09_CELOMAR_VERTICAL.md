# CODEX — HOMOLOGAR VERTICAL CELOMAR

O código e o schema já existem. Não crie um segundo aplicativo e não duplique o core.

## Primeiro

```bash
pnpm client:celomar:validate
pnpm client:celomar:plan
pnpm quickstart:celomar
pnpm verify
pnpm db:reset
pnpm db:test
pnpm test:e2e
```

## Validar

1. tenant Celomar carregado;
2. somente módulos da vertical aparecem;
3. cadastro CPF e CNPJ;
4. veículos e imóveis;
5. venda à vista e parcelada;
6. locação de imóvel;
7. locação de veículo;
8. cronograma fecha exatamente o principal;
9. parcelas vencidas calculam atualização;
10. segunda via exige OTP;
11. CPF/CNPJ sozinho não expõe dados;
12. Pix/boleto fake funciona;
13. Paglog produção permanece bloqueada;
14. contratos usam templates específicos;
15. tenant Celomar não acessa Luto Cruzeiro e vice-versa.

## Não fazer

- não inventar cláusulas;
- não inventar multa/juros;
- não inventar endpoints Paglog;
- não criar fork;
- não colocar dados de Celomar no tenant da funerária.
