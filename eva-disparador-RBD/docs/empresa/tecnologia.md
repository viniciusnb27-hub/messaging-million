# Tecnologia

[← Índice](README.md) · Anterior: [Financeiro](financeiro.md) · Próximo: [Segurança e LGPD](seguranca-e-lgpd.md)

Para quem assume a TI. A primeira metade é para qualquer pessoa; o apêndice é para quem vai mexer no código.

## 1. Arquitetura em uma imagem

```mermaid
flowchart TB
  subgraph Usuários
    U1[Equipe: CRM crm.yattatecnologia.com]
    U2[Clientes: Portal paciente.yattatecnologia.com]
    U3[WhatsApp dos clientes]
  end
  subgraph VPS["VPS Contabo (União Europeia) — Docker"]
    T[Traefik + Caddy: proxy e HTTPS]
    W[eva-web: React 19 + Vite + TanStack Start, servidor Node com as APIs BFF]
    S[eva-scheduler: rotinas (campanhas, follow-up, lembretes, retenção)]
    Q[eva-queue: worker de fila]
  end
  subgraph SB["Supabase (AWS São Paulo, sa-east-1) — projeto cuzhggjtfamlhdvbzafj"]
    DB[(Postgres: dados, RLS, funções)]
    AU[Auth: login da equipe e do paciente]
    EF[Edge Functions: webhooks, workers, integrações]
    VT[Vault: chaves de fornecedores]
    ST[Storage: mídia dos agentes]
  end
  subgraph Ext[Fornecedores]
    LSX[LSX: clínica, prontuário, PA]
    AS[Asaas: cobrança]
    UZ[UAZAPI / Evolution: conexão WhatsApp]
    SV[Salvy: números virtuais]
    LLM[OpenAI / Gemini / DeepSeek: IA]
    BR[BrasilAPI: CEP, CNPJ]
  end
  U1 --> T --> W
  U2 --> T
  W --> DB
  W --> AU
  W --> EF
  S --> EF
  Q --> DB
  U3 --> UZ --> EF
  EF --> DB
  EF --> LLM
  EF --> LSX
  EF --> AS
  AS -- webhook --> EF
  SV -- SMS/webhook --> EF
  EF --> BR
  EF --> VT
```

Em palavras:

- **O site (CRM e portal) roda num servidor Docker na Contabo**, atrás do Traefik e do Caddy. É um só aplicativo (React + TanStack Start) que serve as duas interfaces; o portal do paciente tem suas APIs próprias (o "BFF", em `src/lib/patient-auth-server.ts` e `src/routes/api`).
- **Os dados, o login e a maior parte da lógica ficam no Supabase**, em São Paulo: banco Postgres com proteção por linha (RLS), Auth, e ~100 Edge Functions (webhooks do WhatsApp e do Asaas, o processador de mensagens da IA, as rotinas de cobrança e clínica).
- **O WhatsApp** entra pela UAZAPI (um "aparelho conectado" ao WhatsApp de um celular real), que chama a Edge Function `uazapi-webhook`; a resposta da IA é montada em `process-message`.
- **A IA** usa OpenAI (gpt-4o-mini no agente de vendas), Gemini 2.5 Flash (quando o agente está configurado como "claude", o código chama Gemini) e DeepSeek. Os preços que ela fala vêm do banco financeiro, não do prompt.

## 2. Ambientes

| Ambiente                | Onde                                                                 | Para quê                                                                    | Observação                                                                                                 |
| ----------------------- | -------------------------------------------------------------------- | --------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| **Produção**            | VPS Contabo + Supabase `cuzhggjtfamlhdvbzafj`                        | clientes e equipe                                                           | Só muda por release com SHA validado.                                                                      |
| **Staging**             | mesma VPS (`/opt/evadisparador/staging`) + projeto Supabase separado | ensaio de release                                                           | Deve manter `OUTBOUND_MESSAGES_ENABLED=false`. Estado atual do projeto de staging: a confirmar com o dono. |
| **CI (GitHub Actions)** | `ci.yml` e workflows do repositório                                  | testes, lint, typecheck, migrations em banco descartável, pgTAP, Deno check | Roda em todo PR. CI verde é pré-requisito, não autorização de deploy.                                      |
| **Local**               | máquina do desenvolvedor                                             | desenvolvimento                                                             | `bun install`, `bun run dev`; testes `bun run test`; E2E só por `bun run test:e2e` (Linux).                |

## 3. Como sai uma versão (release)

1. **Uma tarefa = uma branch = um PR pequeno.** O PR roda o CI. Áreas sensíveis (login, portal do paciente, financeiro/Asaas, isolamento por empresa, deploy) pedem revisão humana.
2. **Merge em `main`.** O SHA de 40 caracteres do `main` identifica a release.
3. **Workflow "Deploy EVA production release"** (`deploy-production.yml`), disparado à mão por quem tem permissão no GitHub, com:
   - `release_sha`: o SHA completo;
   - `edge_manifest`: o **escopo** da release (lista fechada, ex.: `eva_franquia_vendas_20261018`, `patient_contract_terms_20261019`). Cada escopo diz quais migrations e quais Edge Functions podem sair;
   - `preview_migrations=true` numa **Execução A** (dry-run; nada é aplicado);
   - depois a **Execução B** com `apply_migrations`, `deploy_edge_functions` e/ou `deploy_application` conforme o release. Tudo o mais `false`.
4. O servidor cria uma pasta imutável `/opt/evadisparador/releases/<sha>`, constrói a imagem Docker com o SHA como etiqueta, sobe o container novo, espera o `/readyz`, troca o Caddy e recria o scheduler com a **mesma** imagem. O container anterior fica parado para emergência.
5. **Conferência:** `https://crm.yattatecnologia.com/readyz` deve responder com o cabeçalho `X-EVA-Release` igual ao SHA. Teste de fumaça: login de vendedor, funil, mensagem, portal do paciente.
6. **Produção é só forward-fix.** Deu errado: corrige com commit novo e publica um SHA novo. Nada de voltar para SHA antigo (o workflow `rollback-production.yml` existe, mas a regra é não usar).
7. **Migrations** são só aditivas ou compensatórias. Produção tem migrations e funções que não estão no repositório, então **nunca** rode `supabase db push` direto: só pelo workflow, com o escopo certo.
8. **Edge Functions** só pelo repositório + workflow, nunca upload manual. Nunca apague função remota "inesperada": várias são webhooks chamados de fora.
9. **Efeitos externos** (WhatsApp, e-mail, ERP, Salvy, cobrança, fila) nascem **desligados por flag** e só ligam com pedido do dono.

## 4. Onde ficam os segredos (nomes, nunca valores)

| Lugar                                                           | O que guarda                                                                                                                                                                                                       | Quem acessa                                                 |
| --------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------- |
| **GitHub → Settings → Environments → production**               | `VPS_HOST`, `VPS_PORT`, `VPS_DEPLOY_KEY`, `VPS_KNOWN_HOSTS`, `SUPABASE_ACCESS_TOKEN`                                                                                                                               | Admin da organização GitHub                                 |
| **VPS** `/opt/evadisparador/production/runtime.env` (chmod 600) | `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `EVA_PATIENT_AUTH_PEPPER`, `EVA_PATIENT_AUTH_ENCRYPTION_KEY`, `EVA_PATIENT_AUTH_TRUSTED_IP_HEADER`, token do webhook Asaas, `MCP_ENABLED` | Conta de deploy `ederson.junior` via SSH com chave          |
| **VPS** `/opt/evadisparador/production/scheduler.env`           | `OUTBOUND_MESSAGES_ENABLED`, `WHATSAPP_CAMPAIGNS_ENABLED`, `AGENT_REPLIES_ENABLED`, `EMAIL_OUTBOUND_ENABLED`, `EVA_DATA_RETENTION_ENABLED`, intervalos                                                             | idem                                                        |
| **Supabase → Edge Functions → Secrets**                         | chaves dos provedores de IA, UAZAPI, Salvy (`SALVY_API_TOKEN`, `SALVY_WEBHOOK_SECRET`), LSX, flags das funções                                                                                                     | Dono do projeto Supabase                                    |
| **Supabase → Vault**                                            | `eva_asaas_api_key` e credenciais de dispositivos (cofre)                                                                                                                                                          | Só funções do banco                                         |
| **Painéis dos fornecedores**                                    | senhas dos painéis (Asaas, Salvy, UAZAPI, Contabo, LSX, GitHub)                                                                                                                                                    | Gerenciador de senhas do dono (a confirmar com o dono qual) |

Regras: credencial vazada se **remove e rotaciona**, nunca se esconde com `.gitleaksignore`. O arquivo local `.ENV.LOCAL` do dono nunca vai para o repositório nem para a VPS.

## 5. Backups e recuperação

| O quê                                | Como                                                                                             | Observação                                                                                                                                                   |
| ------------------------------------ | ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Banco de dados (Supabase)            | Backups automáticos do Supabase, conforme o plano do projeto (diário no plano Pro; PITR é extra) | **A confirmar com o dono** o plano contratado e se o PITR está ligado. Recomendado: exportar um dump mensal para um lugar fora do Supabase.                  |
| Código e migrations                  | GitHub (`main` e tags de release)                                                                | Tudo o que entrou por PR está lá.                                                                                                                            |
| VPS                                  | Nenhum backup de disco automático conhecido                                                      | O servidor é reconstruível: Docker + `scripts/bootstrap-vps.sh` + arquivos `.env`. **Guarde cópia cifrada dos `.env`** fora da VPS (a confirmar com o dono). |
| Supabase Storage (mídia dos agentes) | sem backup próprio                                                                               | Conteúdo pouco crítico.                                                                                                                                      |
| LSX (prontuário)                     | responsabilidade da LSX                                                                          | Prontuário tem guarda legal de 20 anos; ver contrato.                                                                                                        |

Recuperação do site do zero: provisionar VPS → `bootstrap-vps.sh` → clonar o repositório em `/opt/evadisparador/release-source` → recriar os `.env` → rodar o workflow de deploy com o último SHA → apontar o DNS. Supabase não precisa ser recriado.

## 6. Monitoramento

- `/readyz` (público): estado do app e conexão com o Supabase; mostra o SHA no ar. Workflow `verify-production-public.yml` confere isso por GitHub.
- **Sistema EVA → Visão do sistema** (`/sistema`): agentes, chips, dispositivos.
- **Sistema EVA → Logs** (`/logs`): eventos técnicos gravados pela Eva.
- **Supabase → Logs**: Edge Functions (erros 5xx), Postgres, Auth. **Supabase → Advisors**: avisos de segurança e desempenho (rodar após cada release de banco).
- **Docker na VPS**: `docker ps`, `docker logs eva-web-<sha>`, `docker logs eva-scheduler-<sha>`.
- Não há alerta automático (e-mail/Slack) quando algo cai. **Recomendação:** um monitor externo gratuito batendo em `/readyz` a cada 5 minutos, avisando a TI.

## 7. Quem tem acesso a quê (outubro/2026)

| Recurso                           | Quem                                                     | Como                                                                                                                                                      |
| --------------------------------- | -------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| GitHub `yattatecnologia`          | Ederson (owner)                                          | Conta pessoal `ederson-junior`. Recomendado: segundo owner.                                                                                               |
| Supabase (organização e projeto)  | Ederson                                                  | Conta pessoal. Recomendado: segundo owner e MFA.                                                                                                          |
| VPS Contabo (painel e SSH)        | Ederson                                                  | Chave SSH; conta de deploy `ederson.junior`.                                                                                                              |
| Asaas, Salvy, UAZAPI, LSX         | Ederson                                                  | Painéis.                                                                                                                                                  |
| CRM Eva como diretoria (EVA Flow) | Ederson (dono); Daniel e Michael têm `c_level` e `admin` | Algumas ações exigem **duas pessoas diferentes da diretoria** (ex.: compra de número Salvy pela Eva); isso é possível desde que Daniel ou Michael aprove. |

> Para a empresa rodar sem o dono, é preciso **antes do sabático**: um segundo owner no GitHub, no Supabase e na Contabo; uma segunda pessoa da diretoria (EVA Flow) na MobiMedical; senhas dos painéis num gerenciador compartilhado; e a pessoa de TI com a chave SSH própria.

## Apêndice técnico

### Repositório

- Repositório oficial e único: `github.com/YattaTecnologiaTI/eva-disparador`. Nenhum outro repositório publica no Supabase da Eva nem constrói a imagem de produção.
- Stack: React 19, Vite, TanStack Start (casca, SSR e APIs em `src/routes`), react-router (telas, `src/App.tsx`), Supabase, bun/pnpm, Docker. Telas atuais em `src/pages/v11`; menu em `src/components/eva/nav.ts` e `src/lib/eva/c-level-spaces.ts`; rotas em `src/lib/eva/v11/planned-routes.tsx` e `modules.ts`.
- Banco: `supabase/migrations`. Funções: `supabase/functions` (~100, inventário em `supabase/functions/inventory.extensions.json`). Worker: `workers/eva-queue`.
- Deploy: `.github/workflows/deploy-production.yml` + `scripts/deploy-production-vps.sh` + `scripts/verify-production-vps.sh`. Topologia e invariantes: `docs/eva-production-source-of-truth.md`, `docs/production-release-runbook.md`, `docs/operations/vps-runbook.md`.
- Instruções para agentes de IA que mexem no código: `AGENTS.md` (regras de produção não negociáveis).

### Checagens antes de abrir PR

```bash
bun run format:check
```

```bash
bun run typecheck
```

```bash
bun run test
```

### Banco: regras

- RPC nova: `SECURITY INVOKER` por padrão; `DEFINER` só com justificativa e `GRANT` restrito; `search_path` fixo.
- Tabela nova: RLS ligada com policy. Migrations futuras devem incluir `revoke all on function ... from public, anon` (decisão do PR #471).
- Dados do paciente ficam no schema `private`, inacessível pelo navegador; a API da equipe é bloqueada para sessão de paciente (`eva_enforce_patient_data_api`).
- Prod e repositório têm migrations divergentes; o workflow reconcilia por escopo (`prepare-pr156-ephemeral-migration-reconciliation.mjs`).

### Edge Functions mais importantes

| Função                                                                                         | Papel                                                     |
| ---------------------------------------------------------------------------------------------- | --------------------------------------------------------- |
| `uazapi-webhook`, `evolution-webhook`                                                          | recebem mensagens do WhatsApp                             |
| `process-message`, `process-message-worker`                                                    | montam a resposta da IA, detectam opt-out e transferência |
| `send-message`, `send-media`, `blast-processor`, `followup-cron`, `appointment-reminders-cron` | envios (governados por flags e escopos)                   |
| `asaas-webhook`, `asaas-payment-inbox-worker`, `eva-finance-*`                                 | cobrança e conciliação                                    |
| `eva-patient-*`                                                                                | cadastro, login (OTP/PIN), checkout e contratos do portal |
| `eva-clinic-*`                                                                                 | ativação, PA e prontidão na LSX                           |
| `device-*`                                                                                     | instâncias e conexão de chips                             |
| `salvy-*`                                                                                      | números virtuais, webhook de SMS, inventário              |
| `eden-*`                                                                                       | base de conhecimento Éden (uso baixo)                     |
| `data-retention-worker`                                                                        | candidatos à retenção (12 meses), desligado por flag      |
