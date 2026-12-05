# Yatta Super Gestor 3.0

> **Docs de prontidão OBSOLETOS (03/11/2026).** `RELEASE_READINESS*.json` e `DELIVERY_STATUS.md`
> (corte de 20/09) e `docs/30_CELOMAR_PENDENCIAS.md` (cita o projeto `roubjeptwytkdxzgvbfh`, apagado)
> não refletem o estado real. Fonte atual do GestorFlow: `docs/produtos/gestorflow/`
> (`DECISOES-DO-DONO.md`, `RUNBOOK-GO-LIVE.md`, `BACKUP-RESTORE.md`).

> **CONGELADO (29/10/2026, decisão do dono).** A EVA é uma plataforma só. Este produto não
> recebe código novo nem deploy; nada aqui foi apagado. O que valer a pena (gateway por empresa,
> Paglog, renegociação, 2ª via) é trazido para a EVA (`supabase/functions/_shared/payments/`,
> Integrações → Gateways). Celomar e Cruzeiro (Luto) são empresas da EVA. O CI deste produto é
> tratado à parte; não reative sem pedido do dono. As 27 Edge Functions `gestor-*` publicadas
> estão APOSENTADAS (`lifecycle: retired_frozen_20261029` em
> `supabase/functions/inventory.extensions.json`): nada apagado, nem no repo nem no remoto.

Plataforma SaaS multiempresa, multivertical e configurável da **Yatta Tecnologia**. Um único núcleo atende diferentes modelos de negócio sem criar forks por cliente.

## Produtos comerciais iniciais

### Yatta Gestor de Planos e Benefícios

Primeiro tenant: **Luto Cruzeiro**.

- planos mensais;
- famílias, titulares e dependentes;
- plano funerário;
- telemedicina MobiMedical;
- contratos e assinatura;
- carência e elegibilidade;
- cobrança recorrente;
- split e comissão;
- Customer 360;
- captação e relacionamento pela EVA.

### Yatta Gestor de Patrimônio e Recebíveis

Primeiro tenant: **Celomar**.

- venda de veículos à vista e parcelada;
- carteira estimada de 150 vendas parceladas;
- aproximadamente 40 imóveis locados;
- aproximadamente 30 veículos alugados para motoristas de aplicativo;
- contratos, ativos, vistorias, despesas e manutenções;
- recebíveis, liquidação, renegociação e inadimplência;
- segunda via atualizada por CPF/CNPJ + OTP;
- Pix e boleto pela Paglog.

## Núcleo compartilhado

- multi-tenancy e RLS;
- Customer 360 para PF, PJ e famílias;
- motor universal de recebíveis;
- contratos e documentos versionados;
- campos e formulários configuráveis;
- workflows declarativos;
- notificações multicanal;
- importador universal;
- portal público de pagamentos;
- control plane e suporte Yatta;
- medição e lifecycle SaaS;
- inbox, outbox, retry e dead-letter queue;
- observabilidade, diagnóstico e readiness.

## Motor financeiro universal

Todos os segmentos usam o mesmo fluxo:

```text
acordo
→ componentes financeiros
→ cronograma
→ obrigação a receber
→ fatura
→ Pix/boleto
→ pagamento
→ alocação
→ saldo, juros, multa, correção ou desconto
```

Modelos suportados:

```text
ONE_TIME
FIXED_INSTALLMENTS
RECURRING
HYBRID
USAGE_BASED
```

Não existem motores separados para funeral, veículos e imóveis.

## Executar no Codex

Pré-requisitos:

- Node.js 22;
- acesso ao registro npm;
- Docker iniciado;
- acesso ao repositório privado da EVA;
- Git e Corepack.

Com a EVA já clonada:

```bash
EVA_REPO_PATH=../.. bash scripts/codex-go.sh
```

Sem clone local:

```bash
EVA_GITHUB_REPOSITORY=YattaTecnologiaTI/eva-disparador \
GH_TOKEN="$GH_TOKEN" \
bash scripts/codex-go.sh
```

O comando é estrito: instala, gera lockfile, sincroniza o design exato da EVA, roda qualidade, sobe Supabase, aplica migrations, gera tipos, testa RLS, provisiona os dois tenants e executa E2E.

Depois:

```bash
pnpm dev
```

- backoffice: `http://localhost:5173`;
- segunda via: `http://localhost:5173/segunda-via`;
- Supabase Studio: `http://localhost:54323`;
- Inbucket: `http://localhost:54324`.

## Design system da EVA

A fachada compartilhada é:

```text
@yatta/ui
```

O sincronizador copia componentes, estilos, utilitários e assets da EVA, registra o commit e calcula hashes:

```bash
pnpm design:sync
pnpm design:check
```

A certificação integral exige:

```text
exact_snapshot=true
sourceCommit preenchido
sourceDirty=false
```

O fallback incluído no ZIP serve somente para inspeção e desenvolvimento; não certifica o design para piloto/produção.

## Segunda via universal

```text
CPF/CNPJ
→ resposta neutra
→ OTP no contato cadastrado
→ token temporário
→ recebíveis do próprio cliente
→ memória de cálculo
→ Pix ou boleto
→ auditoria
```

A mesma jornada atende mensalidades, telemedicina, parcelas de veículos, aluguel de imóveis e aluguel de veículos.

## Estado do pacote

Validação estática já executada:

- 512 arquivos no pacote de release (sem logs temporários);
- 174 arquivos TypeScript/TSX com sintaxe aprovada;
- 52 migrations com verificação estática aprovada;
- 5 workflows globais;
- 5 formulários configuráveis;
- 30 módulos únicos de plataforma e verticais;
- 14 Edge Functions;
- 5 cenários dourados aprovados;
- dois tenants validados;
- readiness estático de piloto aprovado com avisos;
- produção bloqueada corretamente.

Validação integral ainda precisa ser executada no Codex porque este ambiente não conseguiu acessar o registro npm, Docker/Supabase nem o clone privado da EVA. Não há alegação de build, Postgres, pgTAP ou Playwright verdes sem essa execução.

## Bloqueios deliberados de produção

- API oficial e sandbox Paglog;
- API MobiMedical;
- provedor de assinatura;
- provider de OTP/notificações;
- preços, split, comissão, juros, multa e inadimplência aprovados;
- documentos jurídicos finais;
- migração e reconciliação dos dados reais;
- restauração de backup comprovada;
- canário de produção.

## Leitura obrigatória

1. `CODEX_START_HERE.md`;
2. `AGENTS.md`;
3. `prompts/10_SUPER_GESTOR_FINALIZE.md`;
4. `codex/taskboard.yaml`;
5. `docs/38_FINAL_CODEX_HANDOFF.md`.
