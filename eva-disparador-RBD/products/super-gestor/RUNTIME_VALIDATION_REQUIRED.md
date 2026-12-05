# Certificação de runtime ainda obrigatória

O pacote passou por validação estrutural e estática. A certificação integral só pode ser emitida após execução em ambiente com internet, Docker e acesso à EVA.

## Comando

```bash
EVA_REPO_PATH=../eva-disparador bash scripts/codex-go.sh
```

## Evidências obrigatórias

- `pnpm-lock.yaml`;
- `validation/codex-preflight.json` sem bloqueadores;
- design EVA exato, limpo e com commit;
- lint, typecheck, testes e build verdes;
- Supabase resetado do zero;
- 52 migrations aplicadas;
- `database.types.ts` gerado;
- pgTAP/RLS verdes;
- E2E Luto e Celomar verdes;
- teste de isolamento entre tenants;
- segunda via CPF/CNPJ + OTP verde;
- `validation/backup-restore-drill.json` com `restoreStatus=PASSED`;
- `FULL_VALIDATION_REPORT.json` com `passed=true`.

## Limitações deste ambiente de geração

- falha DNS `EAI_AGAIN` ao acessar `registry.npmjs.org`;
- Docker/Supabase não disponível;
- repositório privado da EVA não acessível pelo conector atual.

Por isso, não se declara build ou banco verde sem a execução do Codex.
