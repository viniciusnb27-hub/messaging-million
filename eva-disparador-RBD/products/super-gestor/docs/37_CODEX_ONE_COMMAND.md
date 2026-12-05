# Execução do Codex em um comando

## Certificação integral

Com Node 22, internet, Docker e acesso ao clone limpo da EVA:

```bash
EVA_REPO_PATH=../eva-disparador bash scripts/codex-go.sh
```

Ou usando GitHub CLI e token:

```bash
EVA_GITHUB_REPOSITORY=yattatecnologia-stack/eva-disparador \
GH_TOKEN="$GH_TOKEN" \
bash scripts/codex-go.sh
```

## O comando executa

1. preflight de rede, Node, Git, Docker e design EVA;
2. ativação do pnpm 11.8;
3. instalação e lockfile;
4. validação da fábrica de produtos;
5. testes dourados;
6. sincronização exata do design da EVA;
7. lint, typecheck, testes e build;
8. Supabase local e 52 migrations;
9. geração dos tipos reais;
10. pgTAP e RLS;
11. provisionamento Luto e Celomar;
12. smoke tests e demo;
13. Playwright;
14. backup local e preparação da prova de restauração;
15. diagnósticos, SBOM e readiness.

## Comportamento estrito

Por padrão:

```text
CODEX_REQUIRE_RUNTIME=true
CODEX_REQUIRE_EVA_DESIGN=true
```

Sem Docker ou sem o design exato da EVA, o comando falha. Isso evita uma falsa declaração de prontidão.

## Produção

Mesmo após o piloto verde, produção continua bloqueada até APIs, contratos, regras financeiras, migração e restauração serem aprovados.
