# Operação e Publicação

## Publicar uma nova versão

1. Acesse `Admin > Conteúdo` com root admin.
2. Selecione a versão publicada e use `Duplicar`.
3. Edite somente o rascunho JSON.
4. Salve para executar a validação Zod no servidor.
5. Confira título, pistas e ações na pré-visualização técnica.
6. Use `Publicar`. A versão anterior será arquivada na mesma transação.

Versões publicadas não podem ser editadas. Preview e edição não concedem XP.

## Variáveis

- `MOBIMEDICAL_GAMING_ENABLED=true`: libera o Gaming em produção.
- `MOBIMEDICAL_GAMING_PILOT_USER_IDS=id1,id2`: libera somente usuários piloto quando a flag global está desligada.

## Verificação

```bash
npm run lint
npm run typecheck
npm test
npm run build
npm run test:e2e -- --project=chromium-desktop
npm run test:e2e -- --project=mobile
```

O deploy aplica migrations antes de iniciar o servidor. Não edite migrations já aplicadas.
