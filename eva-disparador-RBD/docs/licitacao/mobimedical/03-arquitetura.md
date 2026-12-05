# 3. Arquitetura

[← Índice](README.md) · Anterior: [Requisitos normativos](02-requisitos-normativos.md) · Próximo: [Fluxos](04-fluxos.md)

> **Resumo.** O paciente usa um site feito para celular. Esse site conversa só com o servidor
> da MobiMedical, nunca direto com o banco. O servidor guarda tudo num banco Postgres gerenciado, em São Paulo,
> com regras que impedem um usuário de ver dados de outro. Pagamentos vão para o Asaas, a consulta acontece na
> plataforma clínica da LSX e o código de acesso chega pelo WhatsApp. Toda a infraestrutura fica na AWS,
> região São Paulo (`sa-east-1`).

Os diagramas seguem o modelo **C4** (Contexto → Contêineres → Componentes), desenhados em Mermaid.

## 3.1 Nível 1 — Contexto

```mermaid
flowchart TB
  P([Paciente / titular<br/>e dependentes])
  R([Responsável de empresa<br/>contratante])
  E([Equipe MobiMedical<br/>operação, financeiro, diretoria])
  M([Médico<br/>da plataforma clínica])
  S[["Sistema MobiMedical<br/>(portal do paciente + EVA)"]]
  ASA[(Asaas<br/>PIX e assinatura)]
  LSX[(LSX<br/>plataforma clínica, prontuário, vídeo)]
  WA[(WhatsApp via UAZAPI<br/>OTP e atendimento)]
  P -- "cadastro, login, planos, PIX, consulta" --> S
  R -- "contrato e vidas da empresa" --> S
  E -- "gestão, conciliação, suporte" --> S
  S -- "cria cliente, assinatura, cobrança PIX" --> ASA
  ASA -- "webhook de pagamento" --> S
  S -- "ativa, suspende, inativa vida; abre sessão de PA" --> LSX
  LSX -- "webhook de consulta concluída" --> S
  S -- "envia OTP e avisos" --> WA
  WA -- "mensagens recebidas" --> S
  P -. "vídeo com o médico (link de uso único)" .-> LSX
  M --> LSX
```

| Ator / sistema    | Relação                                | Dado trocado                                                        |
| ----------------- | -------------------------------------- | ------------------------------------------------------------------- |
| Paciente          | Usa o portal por navegador (HTTPS)     | Nome, CPF, celular, PIN, escolhas de plano                          |
| Asaas             | API REST de saída + webhook de entrada | CPF/nome do pagador, valor, vencimento, status do pagamento         |
| LSX               | API REST de saída + webhook de entrada | CPF, nome, telefone, plano, status da vida; código e link da sessão |
| WhatsApp (UAZAPI) | API REST de saída + webhook de entrada | Telefone e texto da mensagem (OTP, aviso)                           |

## 3.2 Nível 2 — Contêineres

```mermaid
flowchart TB
  subgraph Cliente["Dispositivo do paciente"]
    B["Navegador<br/>React 19 (SPA + SSR)"]
  end
  subgraph AWS["AWS sa-east-1 (São Paulo)"]
    subgraph APP["Camada de aplicação (contêineres Docker)"]
      EDGE["Borda HTTPS<br/>TLS, HSTS, CSP, limite de taxa"]
      WEB["eva-web<br/>Node 22 + TanStack Start<br/>SSR + BFF do paciente"]
      SCH["eva-scheduler<br/>rotinas periódicas"]
    end
    subgraph SB["Supabase (gerenciado, AWS sa-east-1)"]
      AUTH["Supabase Auth<br/>identidade do paciente"]
      DB[("Postgres 17<br/>RLS; schema private")]
      EF["Edge Functions (Deno)<br/>checkout, webhooks, workers, LSX"]
      VAULT["Vault<br/>segredos de provedor"]
    end
  end
  ASA[(Asaas)]
  LSX[(LSX)]
  UZ[(UAZAPI / WhatsApp)]
  B -- "HTTPS, cookies __Host- HttpOnly" --> EDGE --> WEB
  WEB -- "RPC com service_role (allowlist)" --> DB
  WEB -- "sessão nativa" --> AUTH
  WEB -- "invoca funções permitidas" --> EF
  SCH -- "dispara workers (segredo interno)" --> EF
  EF --> DB
  EF --> VAULT
  EF -- "REST v3" --> ASA
  ASA -- "webhook asaas-access-token" --> EF
  EF -- "REST Bearer" --> LSX
  LSX -- "webhook HMAC" --> EF
  EF -- "sendText" --> UZ
  UZ -- "webhook token por aparelho" --> EF
```

| Contêiner      | Tecnologia                   | Responsabilidade                                                               | Onde no código                                                                                                   |
| -------------- | ---------------------------- | ------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------- |
| Navegador      | React 19, Vite, react-router | Telas do portal; não guarda token de sessão                                    | `src/App.tsx:374-412`, `src/components/patient/`, `src/pages/ClientHealthPortalPage.tsx`                         |
| Borda HTTPS    | Proxy reverso com TLS        | Certificado, HSTS, CSP, limite de taxa, IP real                                | `deploy/traefik-eva-security.yml`, `deploy/Caddyfile` (desenho AWS no [cap. 9](09-infraestrutura-e-operacao.md)) |
| eva-web        | Node 22, TanStack Start      | SSR; **BFF do paciente** em `/api/patient-auth/*`; separação por host          | `src/server.ts:666-693`, `src/lib/patient-auth-server.ts`, `src/lib/patient-host.ts`                             |
| eva-scheduler  | Node                         | Chama workers: inbox do Asaas a cada 60 s, OTP, retenção                       | `scripts/eva-scheduler.mjs`                                                                                      |
| Supabase Auth  | GoTrue                       | Usuário do paciente (telefone); senha nativa derivada do PIN, nunca armazenada | `src/lib/patient-auth-server.ts:457`                                                                             |
| Postgres 17    | Supabase, `sa-east-1`        | Dados, regras de negócio em funções, RLS                                       | `supabase/migrations/`                                                                                           |
| Edge Functions | Deno                         | Integrações e webhooks                                                         | `supabase/functions/`                                                                                            |
| Vault          | supabase_vault               | Chave da API do Asaas                                                          | função `eva_finance_asaas_runtime_secret`                                                                        |

## 3.3 Nível 3 — Componentes do BFF do paciente (eva-web)

```mermaid
flowchart LR
  REQ["Requisição HTTPS<br/>Host = portal do paciente"] --> HG["Guarda de host<br/>patient-host.ts<br/>allowlist de caminhos"]
  HG --> OG["Origin + sec-fetch-site<br/>em todo POST"]
  OG --> RT{Rota}
  RT -- "/registration/*" --> REG["Cadastro<br/>start / complete"]
  RT -- "/otp/*" --> OTP["OTP WhatsApp<br/>resposta neutra 202"]
  RT -- "/pin/login, /unlock" --> PIN["Login CPF + PIN"]
  RT -- "/proxy" --> PX["Proxy de RPC/função<br/>allowlist fechada"]
  RT -- "/plan/cancel" --> CAN["Cancelamento<br/>com cotação assinada"]
  REG & OTP & PIN --> CR["Cripto<br/>HMAC+pepper, AES-256-GCM<br/>patient-auth-crypto.ts"]
  CR --> SES["Sessão selada<br/>cookies __Host- HttpOnly<br/>Secure SameSite=Strict"]
  PX --> SES
  SES --> DBX[("RPC no Postgres<br/>service_role")]
  PX --> EFX["Edge Functions<br/>eva-patient-plan-checkout,<br/>eva-clinic-emergency-session"]
```

| Componente            | Função                                                                                           | Evidência                                                                         |
| --------------------- | ------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------- |
| Guarda de host        | No host do paciente só existem as rotas do portal; rotas internas (CRM, `/readyz`) respondem 404 | `src/lib/patient-host.ts:26-69`; `src/App.tsx:162`                                |
| Verificação de origem | Rejeita POST de outra origem (CSRF)                                                              | `src/lib/patient-auth-server.ts:231-236`                                          |
| Proxy com allowlist   | Só RPCs e funções listadas podem ser chamadas pelo paciente                                      | `src/lib/patient-auth-server.ts:29-67`                                            |
| Sessão selada         | Token do Supabase cifrado (AES-256-GCM) no banco; o navegador recebe só cookies opacos           | `src/lib/patient-auth-crypto.ts:36-62`; tabela `private.eva_patient_auth_devices` |
| Barreira de API       | Sessão de paciente não usa a API REST da equipe                                                  | função `eva_enforce_patient_data_api`                                             |

## 3.4 Componentes das Edge Functions da MobiMedical

| Função                                              | Papel                                                      | Autenticação de entrada                                    |
| --------------------------------------------------- | ---------------------------------------------------------- | ---------------------------------------------------------- |
| `eva-patient-self-registration-start` / `-complete` | Cadastro com OTP                                           | Chamada só pelo BFF (cabeçalho interno + service_role)     |
| `eva-patient-first-access-otp-worker`               | Entrega do OTP pelo WhatsApp (outbox)                      | Segredo interno / service_role                             |
| `eva-patient-auth-notify`                           | Aviso de aparelho novo e troca de PIN                      | Segredo interno / service_role                             |
| `eva-patient-plan-checkout`                         | Cria cliente e assinatura no Asaas, devolve PIX            | JWT do paciente + prova de sessão nativa                   |
| `asaas-webhook`                                     | Recebe eventos do Asaas                                    | Token `asaas-access-token` (comparação em tempo constante) |
| `asaas-payment-inbox-worker`                        | Processa a fila de eventos, baixa parcelas, sincroniza LSX | Segredo interno                                            |
| `eva-clinic-emergency-session`                      | Abre sessão de pronto atendimento na LSX                   | JWT do paciente                                            |
| `eva-clinic-provider-completion-webhook`            | Recebe "consulta concluída" da LSX                         | HMAC sobre `timestamp.corpo`                               |
| `uazapi-webhook`                                    | Mensagens recebidas no WhatsApp                            | Token por aparelho (só o hash é guardado)                  |

Configuração de `verify_jwt` por função: `supabase/config.toml`. Cliente LSX: `supabase/functions/_shared/mobmedical.ts`.
Cliente Asaas: `supabase/functions/_shared/finance-patient-subscription.ts`, `_shared/asaas-environment.ts`.

## 3.5 Decisões de arquitetura

| #   | Decisão                                                                  | Motivo                                                       | Consequência                                                        |
| --- | ------------------------------------------------------------------------ | ------------------------------------------------------------ | ------------------------------------------------------------------- |
| D1  | **BFF**: o navegador do paciente nunca fala direto com o banco           | Reduz superfície de ataque; tokens nunca chegam ao navegador | Toda chamada nova precisa entrar na allowlist                       |
| D2  | Dados do paciente no schema `private`, sem acesso pela API pública       | Segunda barreira além da RLS                                 | Só funções do servidor leem                                         |
| D3  | Regras de negócio no banco (funções SQL) com testes pgTAP                | Uma fonte de verdade transacional; testável                  | Migrations só aditivas                                              |
| D4  | Integração por **comando idempotente + caixa de entrada** (inbox/outbox) | Webhooks repetidos ou fora de ordem não duplicam efeito      | Estados intermediários (`UNKNOWN`) com reconciliação                |
| D5  | Efeitos externos **desligados por flag** até autorização                 | Nenhum PIX, mensagem ou ativação acidental                   | Ativação exige passo explícito do dono                              |
| D6  | Release imutável por SHA e **forward-fix**                               | Rastreabilidade total do que está no ar                      | Correção = nova versão                                              |
| D7  | Prontuário fica na plataforma clínica (LSX)                              | Separação de responsabilidade (ato médico, NGS2)             | A EVA guarda só vínculo, estado do plano e hashes                   |
| D8  | Dados e processamento no Brasil (AWS `sa-east-1`)                        | LGPD; Portaria SGD 5.950 item 5.4.5                          | Provedores externos (WhatsApp/Meta) ainda podem tratar fora do país |
