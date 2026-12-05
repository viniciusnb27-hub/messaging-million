# Codex — montar Yatta Gestor de Negócios

O repositório já contém o produto, o control plane, o template vertical, o primeiro tenant, o design package, migrations, providers fake, jobs, documentos, importador, testes e scripts.

Não recrie.

## Primeira execução

```bash
./scripts/quickstart.sh
```

## Ordem de reparo se algo falhar

1. instalação e lockfile;
2. formatação;
3. lint;
4. typecheck;
5. unit tests;
6. build;
7. Supabase local;
8. migrations;
9. types;
10. pgTAP;
11. tenant plan;
12. tenant apply;
13. smoke;
14. Playwright.

## Resultado local obrigatório

- `/` dashboard;
- `/onboarding`;
- `/portal`;
- `/yatta`;
- API fake;
- Supabase Studio;
- tenant Luto Cruzeiro provisionado;
- fluxo fake completo.

## Regras

- não hardcode outro cliente;
- não remover modo fake;
- não publicar config demo;
- não inventar provider;
- não criar fork;
- preservar @yatta/ui;
- atualizar o estado do projeto e evidências.
