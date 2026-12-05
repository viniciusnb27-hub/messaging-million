# Execução única no Codex

## 1. Abra esta pasta como novo repositório

Não copie para dentro da EVA. Conceda leitura à EVA apenas quando for necessário extrair componentes visuais ou contratos de integração.

## 2. Envie ao Codex

> Leia `CODEX_START_HERE.md` e execute `prompts/00_MASTER_CODEX.md`. Trabalhe pelo `codex/taskboard.yaml`. Não redesenhe o domínio. Corrija, conecte e prove o starter. Use providers fake até receber documentação oficial.

## 3. Primeiro comando

```bash
chmod +x scripts/codex-finalize.sh
./scripts/codex-finalize.sh
```

## 4. Paralelismo

- Terra: Supabase, repositories, integrações e financeiro.
- Luna: interface, jornadas e Playwright.
- QA: RLS, duplicidade, timeout, split e segurança.

## 5. O Codex deve voltar somente com

- build e testes;
- URLs locais;
- screenshots;
- migrations aplicadas;
- relatório RLS;
- fluxo fake completo;
- lista objetiva do que aguarda terceiros.
