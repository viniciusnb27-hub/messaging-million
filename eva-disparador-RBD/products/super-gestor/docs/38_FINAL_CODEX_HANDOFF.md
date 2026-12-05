# Entrega final ao Codex

## Estado

O pacote contém o núcleo compartilhado, as duas verticais, dois tenants, 52 migrations, 14 Edge Functions, Customer 360, motor universal de recebíveis, segunda via universal, fábrica de produtos, workflows, notificações, documentos, importação, suporte e medição SaaS.

## Comando obrigatório

```bash
EVA_REPO_PATH=../eva-disparador bash scripts/codex-go.sh
```

O comando é estrito por padrão:

- exige internet para instalar dependências;
- exige Docker para certificar o Supabase;
- exige fonte exata da EVA para certificar o design;
- falha se os gates não passarem.

Para uma inspeção parcial, sem certificação de runtime, somente de forma deliberada:

```bash
CODEX_REQUIRE_RUNTIME=false \
CODEX_REQUIRE_EVA_DESIGN=false \
bash scripts/codex-go.sh
```

Esse modo parcial não permite declarar o piloto certificado.

## Depois do comando

```bash
pnpm dev
```

- backoffice: `http://localhost:5173`;
- segunda via: `http://localhost:5173/segunda-via`;
- Supabase Studio: `http://localhost:54323`;
- e-mails locais: `http://localhost:54324`.

## Linha de corte

O Codex não precisa redesenhar o produto. Ele precisa certificar runtime, corrigir erros concretos e depois substituir providers fake por adapters oficiais em sandbox.
