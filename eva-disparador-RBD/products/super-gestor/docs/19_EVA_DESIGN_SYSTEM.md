# Design system EVA

A interface do produto usa `@yatta/ui`, cuja fonte oficial é a EVA.

## Sincronização

```bash
EVA_REPO_PATH=../eva-disparador pnpm design:sync
```

O script copia somente primitives visuais, utilitários e tokens. Não copia regras
de negócio, autenticação, dados, migrations ou segredos.

O manifesto `design-system/eva-manifest.json` registra hashes e modo da origem.
