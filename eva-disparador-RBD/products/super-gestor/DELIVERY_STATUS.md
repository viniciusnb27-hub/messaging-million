# Status de entrega — Yatta Super Gestor 3.0

> **OBSOLETO (03/11/2026).** Histórico de 20/09. Estado atual: `docs/produtos/gestorflow/`.

Data de corte: 20/09/2026. A seção "Cruzeiro Life (Luto Cruzeiro do Sul)", no fim, foi
atualizada em 18/10/2026 sobre a base `1ebbd91f`; o resto do arquivo é o histórico de 20/09.

## Implementado

### Plataforma

- núcleo SaaS multiempresa;
- dois produtos comerciais;
- tenants Luto Cruzeiro e Celomar;
- isolamento por organização;
- control plane da Yatta;
- lifecycle e medição SaaS;
- feature flags, branding e módulos por tenant;
- fábrica de tenants e verticais.

### Cliente e relacionamento

- Customer 360 universal;
- PF, PJ, famílias e relacionamentos;
- busca global;
- campos personalizados;
- formulários configuráveis;
- timelines, tarefas e documentos;
- detecção e estrutura de mesclagem auditada.

### Financeiro

- acordos financeiros universais;
- cobrança única, parcelada, recorrente, híbrida e por uso;
- cronogramas e obrigações;
- recebimentos e alocações;
- juros, multa, correção, desconto e ajustes;
- liquidação antecipada;
- renegociação;
- Paglog fake e contrato do adapter real;
- conciliação;
- segunda via universal.

### Automação

- workflows declarativos;
- worker de workflows;
- notificações e templates;
- worker de notificações;
- inbox/outbox;
- retentativas e DLQ;
- diagnósticos;
- kill switches;
- readiness.

### Verticais

- funeral e telemedicina;
- venda de veículos;
- locação de imóveis;
- locação de veículos para motoristas de aplicativo;
- ativos, manutenção, despesas e vistorias;
- contratos e assinatura eletrônica por adapter.

## Correções finais incorporadas

- portal de segunda via agora atende recebíveis universais e legados;
- outbox Paglog reconhece eventos v1 e v2;
- baixa Paglog processa obrigações universais antes dos fluxos legados;
- contatos do tipo telefone são normalizados para canal SMS;
- readiness valida semanticamente fábrica, golden tests, diagnóstico, SBOM, backup/restore e relatório integral;
- comando Codex exige, por padrão, Docker e design exato da EVA;
- preflight registra rede, ferramentas, Docker e disponibilidade do repositório EVA.

## Validação realizada neste ambiente

- JSON: aprovado;
- Bash: aprovado;
- verificação de possíveis segredos: aprovada;
- TypeScript/TSX sintático: 174 arquivos aprovados;
- SQL estático: 52 migrations aprovadas;
- estrutura obrigatória: aprovada;
- catálogo da fábrica: aprovado;
- 5 workflows: aprovados;
- 5 formulários: aprovados;
- 5 cenários dourados: aprovados;
- tenants: aprovados;
- portal público: verificações estruturais aprovadas;
- readiness estático de piloto: pronto com avisos;
- readiness de produção: bloqueado por desenho.
- inventário de release: 512 arquivos, 30 módulos únicos e 14 Edge Functions.

## Não validado neste ambiente

A resolução de `registry.npmjs.org` falhou com `EAI_AGAIN`. O ambiente também não disponibilizou Docker/Supabase operacional nem acesso ao clone privado da EVA. Portanto, permanecem sem comprovação local:

- `pnpm-lock.yaml` definitivo;
- lint e typecheck semântico;
- Vitest;
- build Vite;
- Playwright;
- migrations aplicadas em Postgres;
- tipos Supabase reais;
- pgTAP e RLS executados;
- restauração temporária de backup;
- sincronização exata do design EVA.

Essas etapas estão reunidas em:

```bash
EVA_REPO_PATH=../eva-disparador bash scripts/codex-go.sh
```

## Dependências externas para produção

- documentação oficial Paglog fornecida pelo Jean;
- sandbox Paglog;
- API e sandbox MobiMedical;
- assinatura eletrônica escolhida;
- provider de OTP/notificações;
- contratos jurídicos aprovados;
- regras comerciais aprovadas;
- dados reais conciliados;
- domínios e administradores finais;
- backup restaurado e canário.

## Cruzeiro Life (Luto Cruzeiro do Sul)

### Atualização de 18/10/2026

Base: commit `1ebbd91f` (cabeça do PR #478 do EVA Flow). O plano completo, com bloqueios,
decisões e frentes, está em `docs/47_CRUZEIRO_LIFE_LANCAMENTO.md`.

**Situação:** a Cruzeiro Life continua só como **demonstração com dados fictícios**. Ainda não
dá para vender um plano, gerar mensalidade, receber, ativar a telemedicina ou registrar contrato
assinado de verdade.

**O que mudou desde 20/09:**

- o banco sobe do zero: a linhagem das migrations 005/025 foi corrigida pelo Flow (o cronograma
  universal virou `billing_agreement_schedules`; a `billing_schedules` funerária ficou igual). As
  77 migrations subiram sem erro num Postgres local em WASM em 17/10; falta repetir num Supabase de
  verdade;
- falhas de segurança fechadas pelo Flow: visitante não marca mais cobrança como paga, as tabelas
  filhas (como `household_members`) têm proteção por empresa e a entrada numa empresa só acontece
  por convite gravado pelo servidor (`202610170023_auth_membership_hardening.sql`, teste de banco
  com 42 de 42 asserções);
- telas isoladas por cliente (frente L22, feita pelo Flow): conteúdo de veículos só para quem tem
  `vehicle_sales`/`vehicle_rentals`; conteúdo da Cruzeiro preservado; padrão neutro;
- o Asaas está disponível por empresa (cliente real, baixa automática e segunda via);
- o nginx do site não exige mais o servidor de demonstração (mock-api).

**Decisões do dono (17/10/2026):** banco Supabase próprio da Luto (testes agora, produção
depois; nada criado nesta fase); gateway Asaas com conta própria no CNPJ da Luto, Paglog só se o
cliente exigir; telemedicina faturada pela EVA à Luto como empresa pós-paga por vidas ativas, via
LSX, sem divisão automática no começo; contrato da fase 1 pelo registro do termo assinado em papel
(PDF + SHA-256) levando o contrato a `SIGNED`; mensagens por um receptor de WhatsApp/e-mail na
EVA; endereço de testes `luto-teste.yattatecnologia.com`; nunca ligar a conta Asaas de produção da
MobiMedical a banco de testes.

**Continua faltando (principais):**

- a mensalidade do plano não passa pelo motor universal nem pelo Asaas (`command_create_billing`
  grava `PAGLOG` fixo);
- permissões por papel nas tabelas (hoje qualquer membro da empresa grava quase tudo);
- venda do plano, cadastro de vendedores, registro do contrato assinado, telas de senha e convite;
- valores do negócio (preço, adesão, carência, comissão, divisão, atraso): ainda sem resposta do
  cliente;
- banco de testes da Luto, publicação em `luto-teste.yattatecnologia.com` e CI verde do PR #478.

**Validado nesta atualização:** `node scripts/static-validation.mjs` (o falso alarme de segredo
foi corrigido) e `node scripts/check-cruzeiro-life-readiness.mjs` (agora confere a 0025
corrigida). Os arquivos `RELEASE_READINESS_LUTO_*.json` continuam de 20/09 e só serão gerados de
novo depois do banco certificado.
