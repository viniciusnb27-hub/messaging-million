# 7. Segurança

[← Índice](README.md) · Anterior: [Integrações](06-integracoes.md) · Próximo: [LGPD](08-lgpd.md)

> **Resumo.** A segurança é feita em camadas: HTTPS obrigatório; o navegador não fala com o banco; o banco decide
> linha a linha quem vê o quê; dados do paciente ficam numa área sem acesso público; códigos, PINs, CPFs e IPs são
> guardados só como resumo criptográfico; tentativas de adivinhação são bloqueadas; segredos nunca ficam no código.
> No fim do capítulo há uma autoavaliação contra o OWASP ASVS 5.0 e a lista honesta do que ainda falta.

## 7.1 Autenticação

| Público                     | Mecanismo                                                                                                | Detalhe                                                                                                          | Evidência                                                                                                                                                          |
| --------------------------- | -------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Paciente                    | CPF + PIN de 4 dígitos, ou CPF + OTP pelo WhatsApp                                                       | PIN com HMAC-SHA256 + _pepper_ fora do banco + bcrypt; OTP de uso único, 10 min, 5 tentativas; respostas neutras | [cap. 4.2](04-fluxos.md#42-login-com-cpf--pin-e-com-otp); `src/lib/patient-auth-server.ts`; `supabase/migrations/20261018010000_eva_patient_account_pin_login.sql` |
| Paciente — posse do celular | OTP no número cadastrado é exigido no cadastro, na troca de PIN e em "esqueci meu PIN"                   | Equivale a um segundo fator de posse nos eventos críticos                                                        | idem                                                                                                                                                               |
| Paciente — alerta           | Aviso no WhatsApp em login de aparelho novo e em troca de PIN                                            | Permite ao titular perceber acesso indevido                                                                      | `supabase/functions/eva-patient-auth-notify`                                                                                                                       |
| Equipe interna              | Supabase Auth (e-mail/senha ou SSO do portal Yatta) + papéis e capacidades por empresa                   | Toda tela exige papel + capacidade + chave de recurso                                                            | `docs/empresa/seguranca-e-lgpd.md` §1                                                                                                                              |
| Fornecedores (webhooks)     | Token em tempo constante (Asaas), HMAC com janela de relógio (LSX), token por aparelho com hash (UAZAPI) | Sem autenticação válida: 401, sem efeito                                                                         | [cap. 6](06-integracoes.md)                                                                                                                                        |
| Workers internos            | Segredo interno em cabeçalho ou service_role                                                             | Não expostos ao paciente                                                                                         | `supabase/functions/*-worker`                                                                                                                                      |

**Proteção contra força bruta e enumeração:** bloqueio por CPF (5 erros/15 min; 10 erros/24 h), por IP (30 falhas/h),
limites de cadastro (10/h por IP, 3/h por CPF e por telefone), limite de taxa na borda; respostas iguais para CPF existente
e inexistente e tempo de resposta que não depende do envio do WhatsApp.

## 7.2 Sessão

| Controle                        | Implementação                                                                                                                     |
| ------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| Token do provedor de identidade | Nunca vai ao navegador; fica cifrado (AES-256-GCM, chave `EVA_PATIENT_AUTH_ENCRYPTION_KEY`) em `private.eva_patient_auth_devices` |
| Cookies                         | Prefixo `__Host-`, `HttpOnly`, `Secure`, `SameSite=Strict` (`src/lib/patient-auth-server.ts:143-145`)                             |
| CSRF                            | Verificação de `Origin` e `Sec-Fetch-Site` em todo POST (`patient-auth-server.ts:231-236`) + SameSite=Strict                      |
| Inatividade                     | Tela bloqueada após 15 min; destravar exige PIN                                                                                   |
| Revogação                       | Logout revoga o registro do aparelho (`revoked_at`); troca de PIN incrementa `pin_version` e invalida credenciais antigas         |
| Aparelho confiável              | 30 dias; depois exige novo login                                                                                                  |

## 7.3 Autorização e isolamento (RLS)

- **RLS em 100% das tabelas de `public`** (verificado no catálogo de produção em 23/10/2026), com policies que usam
  `(select auth.uid())`. Trava adicional por empresa (`crm_tenant_isolation`) nas tabelas quentes.
- Dados do paciente no schema **`private`**: sem GRANT para `anon`/`authenticated`; tabelas da MobiMedical com RLS ligada e
  sem policy (nega tudo). Só funções do servidor acessam.
- O BFF chama o banco com service_role **apenas** por uma lista fechada de RPCs, e cada RPC confere que o recurso pertence
  ao paciente da sessão (`eva_patient_contract_holder` e similares).
- Sessão de paciente não usa a API REST da equipe (`eva_enforce_patient_data_api`).
- Funções `SECURITY DEFINER` com `search_path` fixo e `REVOKE ALL ... FROM public, anon, authenticated` quando internas.
  Política do projeto: RPC nova é `SECURITY INVOKER` por padrão (AGENTS.md).
- No host do paciente, só as rotas do portal existem; rotas internas respondem 404 (`src/lib/patient-host.ts:26-69`).

## 7.4 Criptografia

| Uso                                                 | Algoritmo                                                       | Chave / onde                                                            |
| --------------------------------------------------- | --------------------------------------------------------------- | ----------------------------------------------------------------------- |
| Transporte                                          | TLS 1.2+ com HSTS `max-age=31536000; includeSubDomains`         | Certificado Let's Encrypt no Traefik                                    |
| Sessão do paciente em repouso                       | AES-256-GCM                                                     | `EVA_PATIENT_AUTH_ENCRYPTION_KEY` (ambiente do servidor, fora do banco) |
| PIN                                                 | HMAC-SHA256 com _pepper_ + bcrypt (`pgcrypto crypt`)            | `EVA_PATIENT_AUTH_PEPPER` (fora do banco)                               |
| OTP, tokens, IP, CPF de dependente, identificadores | SHA-256 / HMAC-SHA256                                           | —                                                                       |
| Banco e backups em repouso                          | AES-256 gerenciado pelo provedor (Supabase sobre AWS)           | Provedor                                                                |
| Segredos de fornecedores                            | Supabase Vault (`supabase_vault`) e segredos das Edge Functions | Só funções do servidor                                                  |

## 7.5 Segredos

- Nenhum segredo no repositório. Varredura de segredos no CI; credencial vazada é **removida e rotacionada**, nunca
  ignorada (`.gitleaksignore` proibido para isso — AGENTS.md).
- Locais (só nomes): ambiente de execução do servidor de aplicação (`SUPABASE_SERVICE_ROLE_KEY`, `EVA_PATIENT_AUTH_PEPPER`,
  `EVA_PATIENT_AUTH_ENCRYPTION_KEY`), segredos das Edge Functions (`MEDICAL_API_TOKEN`, `EVA_ASAAS_WEBHOOK_CONNECTIONS`,
  `EVA_CLINIC_COMPLETION_WEBHOOK_SECRET`, `UAZAPI_URL`), Vault (`eva_asaas_api_key`), credenciais de implantação no
  ambiente protegido do GitHub (`production`). Na AWS, os segredos do servidor de aplicação ficam em arquivo de ambiente (permissão 600) em disco EBS cifrado com KMS, fora do Git; evolução para SSM Parameter Store
  (ver [cap. 9](09-infraestrutura-e-operacao.md)).
- Credenciais de chips WhatsApp em `private.device_credentials`; o navegador não lê tokens de `public.devices`
  (pgTAP `eva_auditoria_banco_hardening`).

## 7.6 Cabeçalhos HTTP do portal (produção, 23/10/2026)

| Cabeçalho                   | Valor                                                                                                                                        |
| --------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| `Strict-Transport-Security` | `max-age=31536000; includeSubDomains`                                                                                                        |
| `Content-Security-Policy`   | `default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self'; script-src 'self' 'unsafe-inline'; ...` |
| `X-Frame-Options`           | `DENY`                                                                                                                                       |
| `X-Content-Type-Options`    | `nosniff`                                                                                                                                    |
| `Referrer-Policy`           | `strict-origin-when-cross-origin`                                                                                                            |
| `Permissions-Policy`        | `camera=(), microphone=(), geolocation=(), payment=(), usb=()`                                                                               |

Definidos em três camadas (aplicação `src/server.ts:74-82`, proxy e borda). Ressalva: `script-src 'unsafe-inline'` é
exigido hoje pelos scripts inline do SSR; a remoção depende de _nonce_ por requisição (item P2 abaixo).

## 7.7 Logs e auditoria

| Registro                   | Conteúdo                                                              | Tabela / local                                                                               |
| -------------------------- | --------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| Comandos sensíveis         | quem, o quê, quando, chave de idempotência, efeito externo, aprovação | `public.eva_commands`                                                                        |
| Eventos de domínio         | append-only, com correlação e causa                                   | `public.eva_event_ledger`                                                                    |
| Tentativas de login        | resultado, hash de identificador, IP e navegador                      | `private.eva_patient_auth_pin_attempts`                                                      |
| Aceites de Termos/Política | versão, hash do texto, data, navegador, IP em hash                    | `private.eva_patient_*_acceptances`                                                          |
| Privacidade                | pedidos, bloqueios legais, retenção                                   | `private.privacy_audit_events`                                                               |
| Flags                      | valor anterior/novo, motivo, autor                                    | `private.eva_feature_flag_audit`                                                             |
| Técnicos                   | Edge Functions, Postgres e Auth (Supabase); contêineres da aplicação  | Painel Supabase; logs Docker e do Traefik na EC2 ([cap. 9](09-infraestrutura-e-operacao.md)) |

Logs técnicos não registram CPF, telefone, PIN, OTP nem conteúdo clínico; erros usam códigos (`safe_error`).

## 7.8 Desenvolvimento seguro

- Uma tarefa = uma branch = um PR pequeno; **revisão humana obrigatória** em login, portal do paciente, financeiro/Asaas,
  isolamento por empresa e deploy.
- CI em todo PR: lint, verificação de tipos, testes unitários, `deno check` das Edge Functions, migrations em banco descartável
  e testes pgTAP de RLS e regras ([cap. 10](10-qualidade-e-testes.md)).
- Dependências travadas por lockfile (`bun.lock`, `--frozen-lockfile`); actions de terceiros fixadas por SHA em pontos críticos.
- Supabase Advisors (segurança e desempenho) executados após cada release de banco; auditorias em 16–17/10 e 23/10/2026.

## 7.9 Autoavaliação OWASP ASVS 5.0 (nível alvo L2)

Autoavaliação da contratada, por capítulo do ASVS 5.0.0. **Não é auditoria independente**; o engenheiro avaliador pode
verificar cada linha pela evidência indicada. Legenda: ✅ atende · ◐ parcial · ✖ não atende · — não se aplica.

| ASVS 5.0 | Tema                          | Situação | Evidência / observação                                                                                                                                                                                                        |
| -------- | ----------------------------- | -------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| V1       | Codificação e sanitização     | ✅       | React escapa saída por padrão; SQL só por funções parametrizadas (PostgREST/RPC); sem SQL dinâmico com entrada do usuário no portal                                                                                           |
| V2       | Validação e lógica de negócio | ✅       | Validação no BFF e no banco (`CHECK`, funções); valores recalculados no servidor (ex.: `quote_sha256` no cancelamento); idempotência                                                                                          |
| V3       | Segurança do front-end web    | ◐        | Cookies `__Host-`, CSP, `frame-ancestors 'none'`, HSTS; **ressalva:** `'unsafe-inline'` em `script-src` e `connect-src` amplo                                                                                                 |
| V4       | API e web services            | ✅       | Allowlist de RPC/função no BFF; verificação de Origin; limite de corpo nos webhooks                                                                                                                                           |
| V5       | Manipulação de arquivos       | —        | Portal do paciente não recebe upload                                                                                                                                                                                          |
| V6       | Autenticação                  | ◐        | Limites e bloqueios, respostas neutras, PIN não trivial, OTP de posse; **ressalva:** PIN de 4 dígitos (fator de conhecimento curto, compensado por bloqueio e vínculo ao celular); sem MFA formal para a equipe (a confirmar) |
| V7       | Gestão de sessão              | ✅       | Token nunca no navegador; cookies HttpOnly/Strict; inatividade 15 min; revogação                                                                                                                                              |
| V8       | Autorização                   | ✅       | RLS 100% em `public`; schema `private`; checagem de titularidade nas RPCs; testes pgTAP de isolamento                                                                                                                         |
| V9       | Tokens autocontidos           | ✅       | JWT do Supabase validado no servidor; nunca exposto ao navegador do paciente                                                                                                                                                  |
| V10      | OAuth/OIDC                    | —        | Paciente não usa OAuth; SSO da equipe é do portal Yatta (fora do escopo)                                                                                                                                                      |
| V11      | Criptografia                  | ✅       | AES-256-GCM, HMAC-SHA256, bcrypt; chaves fora do banco                                                                                                                                                                        |
| V12      | Comunicação segura            | ✅       | HTTPS obrigatório, HSTS; chamadas a fornecedores só HTTPS com origem aprovada e sem redirecionamento                                                                                                                          |
| V13      | Configuração                  | ◐        | Segredos fora do código; flags desligadas por padrão; **ressalva:** permissões padrão de EXECUTE ao `authenticated` em funções novas de `public` (mitigado por REVOKE por migration; ver P3)                                  |
| V14      | Proteção de dados             | ✅       | Minimização (hash de CPF/IP/OTP), apagamento de texto do cadastro (`scrubbed_at`), dados clínicos fora da EVA                                                                                                                 |
| V15      | Código e arquitetura seguros  | ✅       | Revisão humana em áreas sensíveis; lockfile; CI obrigatório; separação BFF                                                                                                                                                    |
| V16      | Logs e tratamento de erro     | ◐        | Trilhas de auditoria completas; logs sem PII; **ressalva:** sem alerta automático de segurança (P4)                                                                                                                           |
| V17      | WebRTC                        | —        | Vídeo ocorre na plataforma LSX                                                                                                                                                                                                |

**OWASP Top 10:2025** — cobertura resumida: A01 (controle de acesso) → V8; A02 (configuração) → V13; A03 (cadeia de
suprimentos) → lockfile/CI; A04 (criptografia) → V11; A05 (injeção) → V1; A06 (design) → BFF/`private`; A07 (autenticação)
→ V6; A08 (integridade) → release por SHA imutável; A09 (logs e alertas) → V16; A10 (condições excepcionais) → estados
`UNKNOWN`, `safe_error`.

## 7.10 Pendências de segurança (plano de ação)

| #   | Item                                                                          | Risco                           | Ação proposta                                                                             |
| --- | ----------------------------------------------------------------------------- | ------------------------------- | ----------------------------------------------------------------------------------------- |
| P1  | Teste de intrusão independente nunca realizado                                | Médio                           | Contratar pentest externo do portal antes da assinatura do contrato                       |
| P2  | `script-src 'unsafe-inline'`; `connect-src` com domínios que o portal não usa | Baixo–médio                     | _Nonce_ por requisição no SSR; restringir `connect-src` ao projeto Supabase               |
| P3  | EXECUTE padrão a `authenticated` em funções novas de `public`                 | Baixo (mitigado)                | `ALTER DEFAULT PRIVILEGES ... REVOKE` + teste no CI                                       |
| P4  | Sem alerta automático para 5xx em webhooks ou falha de login em massa         | Médio                           | Alarmes na AWS e monitor externo de `/readyz` ([cap. 9](09-infraestrutura-e-operacao.md)) |
| P5  | Segredo do worker de inbox comparado com `===` (não tempo constante)          | Baixo (uso interno)             | Trocar por comparação em tempo constante                                                  |
| P6  | 81 tabelas de `private` (outros módulos) sem RLS                              | Baixo (sem GRANT)               | Ligar RLS sem policy como segunda barreira                                                |
| P7  | Proteção contra senha vazada desligada no Supabase Auth                       | Baixo para o paciente (usa PIN) | Ligar no painel                                                                           |
| P8  | MFA obrigatório para contas administrativas (GitHub, Supabase, AWS)           | Médio                           | Exigir MFA e segundo administrador                                                        |
