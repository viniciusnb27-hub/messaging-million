# Cruzeiro Life — ambiente de testes da Luto Cruzeiro do Sul

Este guia explica, em passos simples, como subir o **ambiente de testes** da
Luto Cruzeiro do Sul (tenant `luto-cruzeiro`, produto `CRUZEIRO_LIFE`) com
**banco de verdade** e **sem dados de demonstração**. Nada aqui foi executado:
é o roteiro para quando o dono liberar.

Caminhos relativos a `products/super-gestor/`.

## 1. Resumo

| item             | testes (agora)                                      | produção (depois)                        |
| ---------------- | --------------------------------------------------- | ---------------------------------------- |
| Projeto Supabase | projeto **próprio da Luto**, de testes              | outro projeto próprio da Luto            |
| Endereço         | `https://luto-teste.yattatecnologia.com`            | `gestao`, `cliente` e `cadastro` da Luto |
| Tenant           | `tenants/luto-cruzeiro.json`                        | o mesmo                                  |
| Gateway          | Asaas **sandbox** com conta própria no CNPJ da Luto | Asaas produção da Luto                   |
| Dados            | fictícios                                           | reais, por importação aprovada           |
| Front            | `deploy/.env.luto-test`                             | `deploy/.env.luto-prod` (mesmo modelo)   |

Não use o projeto Supabase chamado "Cruzeiro Life": ele é o desenvolvimento da
EVA. Não use o projeto do EVA Flow (Celomar). **Nunca** ligue a conta Asaas de
produção da MobiMedical a um banco de testes.

## 2. O que o dono precisa fornecer

1. **Projeto Supabase de testes da Luto**: criado no painel do Supabase. Anotar
   o _project ref_ (o código da URL `https://<ref>.supabase.co`) e a chave
   pública _anon_ (Project Settings > API). A senha do banco e o token de acesso
   ficam só com quem vai publicar; não vão para arquivo nenhum do repositório.
2. **DNS do subdomínio de testes**: um registro apontando
   `luto-teste.yattatecnologia.com` para o IP da VPS (o mesmo servidor do
   EasyPanel/Traefik). O certificado HTTPS sai sozinho depois que o DNS
   responder.
3. **Conta Asaas sandbox da Luto** (`https://sandbox.asaas.com`), no CNPJ da
   Luto: a chave de API de sandbox (começa com `$aact_hmlg_`) e um token
   inventado para o webhook. Confira só o prefixo da chave; não cole a chave em
   chat, e-mail ou arquivo do repositório.
4. **E-mail que recebe o convite de administrador nos testes** (o tenant hoje
   tem um e-mail real; para testes, confirme qual usar antes de provisionar).
5. **Credenciais de TESTES da MobiMedical** (se quiser testar telemedicina de
   verdade). Sem elas, a telemedicina fica em modo `fake`.

## 3. Arquivos usados

- `deploy/.env.luto-test.example`: modelo do arquivo de configuração do site.
- `deploy/docker-compose.luto.yml`: o serviço `web` da Luto, com a rota no Traefik.
- `deploy/web-tenant.Dockerfile`: build genérico em modo real (serve para outros
  clientes também, escolhendo `TENANT_CONFIG_PATH`).
- `apps/web/nginx.real.conf`: servidor do site sem API de demonstração, com
  HSTS, CSP presa ao Supabase da Luto, `X-Content-Type-Options`,
  `Referrer-Policy` e sem servir arquivos `.map`.

Os arquivos do Celomar (`deploy/web-celomar.Dockerfile`,
`deploy/docker-compose.celomar.yml`) e do EVA Flow não mudam.

## 4. Passo a passo

### 4.1 Banco (projeto Supabase da Luto)

Na máquina de quem publica, com o token e a senha exportados no terminal (nunca
gravados em arquivo):

```bash
export SUPABASE_ACCESS_TOKEN=...   # token pessoal do Supabase
export SUPABASE_DB_PASSWORD=...    # senha do banco do projeto da Luto
scripts/supabase-deploy.sh <ref-da-luto> --dry-run   # primeiro só mostra
scripts/supabase-deploy.sh <ref-da-luto>             # depois publica
```

O script aplica as migrations, publica as Edge Functions e, no fim, lista os
segredos que faltam (só pelo nome).

### 4.2 Segredos das Edge Functions

Crie um arquivo **fora do repositório** (ex.: `~/luto-teste.env`), uma linha
`NOME=valor` por segredo, rode o comando abaixo e apague o arquivo:

```bash
supabase secrets set --project-ref <ref-da-luto> --env-file ~/luto-teste.env
rm ~/luto-teste.env
```

| segredo                                                                             | valor nos testes da Luto                                                                                                                                       |
| ----------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `APP_ENV`                                                                           | `staging`                                                                                                                                                      |
| `DATA_ENCRYPTION_KEY`, `PUBLIC_PAYMENT_SECURITY_PEPPER`, `INTERNAL_API_HMAC_SECRET` | 32 bytes aleatórios cada (`openssl rand -base64 32`), novos para a Luto                                                                                        |
| `ASAAS_ENVIRONMENT`                                                                 | `SANDBOX`                                                                                                                                                      |
| `ASAAS_API_KEY`                                                                     | chave **sandbox** da conta da Luto                                                                                                                             |
| `ASAAS_WEBHOOK_TOKEN`                                                               | token inventado; o mesmo vai no painel do Asaas                                                                                                                |
| `EVA_MESSAGES_MODE`                                                                 | `live` quando o receptor `super-gestor-messages` da EVA estiver ligado para a Luto; `fake` (nada sai, a tela mostra "Simulado") ou `off` (fica na fila) até lá |
| `EVA_MESSAGES_ENDPOINT`                                                             | `https://<projeto-da-EVA>.supabase.co/functions/v1/super-gestor-messages`                                                                                      |
| `YATTA_SG_MESSAGES_HMAC_SECRET`                                                     | 32 bytes aleatórios ou mais, novos para os testes; o mesmo valor vai na EVA                                                                                    |
| `EVA_SUPABASE_ANON_KEY`                                                             | chave anon (pública) do projeto da EVA; usada pelas mensagens e pela telemedicina                                                                              |
| `EVA_TELEMEDICINE_MODE`                                                             | `live` quando o receptor `super-gestor-telemedicine-lives` da EVA estiver pronto; senão `off`                                                                  |
| `EVA_TELEMEDICINE_LIVES_ENDPOINT`                                                   | `https://<projeto-da-EVA>.supabase.co/functions/v1/super-gestor-telemedicine-lives`                                                                            |
| `YATTA_SG_LIVES_HMAC_SECRET`                                                        | 32 bytes aleatórios ou mais, novos para os testes; o mesmo valor vai na EVA                                                                                    |
| `EVA_PATIENT_PORTAL_URL`                                                            | opcional: endereço https do portal do paciente na EVA                                                                                                          |
| `STAFF_INVITE_REDIRECT_URL`                                                         | `https://luto-teste.yattatecnologia.com/definir-senha` (convites da equipe)                                                                                    |
| `HEALTH_CHECK_SECRET`                                                               | opcional: 32 bytes aleatórios, para ver o detalhe do `/health`                                                                                                 |
| `PUBLIC_PAYMENT_DEMO_OTP`                                                           | opcional, só em teste: `true` mostra o código da segunda via na resposta, mas só com `APP_ENV` `local`, `test` ou `development` (com `staging` não vale)       |
| `MOBIMEDICAL_MODE`                                                                  | `fake`: a telemedicina vai pela EVA/LSX (com `live` aqui o envio de vidas também liga)                                                                         |
| `NOTIFICATION_MODE`                                                                 | `fake`: o adaptador antigo ficou só para SMS e aviso interno; WhatsApp e e-mail usam `EVA_MESSAGES_MODE`                                                       |
| `SIGNATURE_MODE`                                                                    | `fake`: na fase 1 o contrato é assinado em papel e registrado no sistema (PDF + SHA-256)                                                                       |
| `PAGLOG_MODE`                                                                       | `fake`: o gateway da Luto é o Asaas                                                                                                                            |

Obrigatórios no perfil `luto`: `APP_ENV`, `DATA_ENCRYPTION_KEY`,
`PUBLIC_PAYMENT_SECURITY_PEPPER`, `INTERNAL_API_HMAC_SECRET`, `EVA_MESSAGES_MODE`,
`EVA_MESSAGES_ENDPOINT`, `YATTA_SG_MESSAGES_HMAC_SECRET`, `EVA_SUPABASE_ANON_KEY`,
`EVA_TELEMEDICINE_MODE`, `EVA_TELEMEDICINE_LIVES_ENDPOINT`, `YATTA_SG_LIVES_HMAC_SECRET`,
`STAFF_INVITE_REDIRECT_URL`, `PAGLOG_MODE`, `SIGNATURE_MODE` e `MOBIMEDICAL_MODE`. Os demais são
opcionais. `scripts/supabase-deploy.sh <ref-da-luto> --profile luto --skip-db --skip-functions`
mostra o que falta (só nomes, nunca valores).

`NOTIFICATION_MODE` e `EVA_MODE` não ligam mais o WhatsApp nem o e-mail: quem manda é
`EVA_MESSAGES_MODE`. `EVA_MODE` só vale quando `EVA_MESSAGES_MODE` está vazio; deixe-o vazio ou
`fake` na Luto.

Nos provedores, qualquer valor diferente de `fake` liga o provedor de verdade. Não use os
mesmos segredos do EVA Flow nem da EVA.

### 4.3 Webhook do Asaas (sandbox da Luto)

No painel sandbox do Asaas da Luto, em **Integrações > Webhooks**:

- URL: `https://<ref-da-luto>.supabase.co/functions/v1/asaas-webhook`;
- token de autenticação: o mesmo `ASAAS_WEBHOOK_TOKEN`;
- eventos de cobrança (`PAYMENT_*`).

Regras do webhook (L21):

- se a chave do Asaas da Luto for salva em **Configurações > Integrações**
  (Vault), salve junto o token do webhook e use esse token no painel. Com chave
  própria, o `ASAAS_WEBHOOK_TOKEN` geral deixa de valer e o webhook responde
  503 até o token próprio ser cadastrado;
- antes de gravar o evento, o webhook busca o pagamento na API do Asaas com a
  mesma chave. Sem chave válida, ele responde 503 e o Asaas reenvia depois.

Segunda via em testes: com `APP_ENV=staging` o código de acesso **não** volta
na tela; ele chega pelo WhatsApp/e-mail. Só um ambiente `local`, `test` ou
`development` com `PUBLIC_PAYMENT_DEMO_OTP=true` mostra o código.

### 4.4 Empresa de testes (tenant)

Conferir o tenant e o plano, sem gravar nada:

```bash
pnpm client:luto:validate
pnpm client:luto:plan
```

O provisionamento de verdade (`client:luto:provision`) só depois de confirmar o
e-mail do administrador de testes e os valores de negócio. Preço, adesão,
carência, comissão e regras de atraso **ainda não foram respondidos pelo
cliente**: tudo o que estiver no sistema é exemplo marcado como pendente.

### 4.5 Site (VPS)

Na VPS, dentro de `products/super-gestor`:

```bash
cp deploy/.env.luto-test.example deploy/.env.luto-test
# preencha VITE_SUPABASE_URL, VITE_SUPABASE_ANON_KEY e SUPABASE_PROJECT_REF
docker compose --env-file deploy/.env.luto-test -f deploy/docker-compose.luto.yml config --quiet
docker compose --env-file deploy/.env.luto-test -f deploy/docker-compose.luto.yml up -d --build
```

O build **para com erro** se:

- faltar a URL ou a chave pública do Supabase, ou a URL não for `https`;
- o tenant gerado não for o `luto-cruzeiro`;
- o site gerado trouxer o CNPJ, a razão social ou o e-mail do administrador
  da Luto, ou qualquer arquivo `.map`.

O modo demonstração fica sempre desligado nessa imagem.

### 4.6 Endereços do ambiente de testes

Um único host por enquanto:

| endereço                                          | abre                                  |
| ------------------------------------------------- | ------------------------------------- |
| `https://luto-teste.yattatecnologia.com/`         | gestão (sistema da equipe, com login) |
| `https://luto-teste.yattatecnologia.com/cliente`  | segunda via (`/segunda-via`)          |
| `https://luto-teste.yattatecnologia.com/cadastro` | cadastro público (`/onboarding`)      |

No lançamento, `LUTO_CLIENT_HOST` e `LUTO_SIGNUP_HOST` recebem
`cliente.lutocruzeirodosul.com.br` e `cadastro.lutocruzeirodosul.com.br`, e a
raiz desses endereços já abre a tela certa. O DNS desses subdomínios fica na
Hostinger da Luto e precisa ser criado sem mexer no site e no e-mail atuais.

### 4.7 Conferência depois de subir

- a página abre em HTTPS e pede login;
- o navegador mostra os cabeçalhos `Strict-Transport-Security`,
  `Content-Security-Policy`, `X-Content-Type-Options` e `Referrer-Policy`;
- `https://luto-teste.yattatecnologia.com/assets/<qualquer>.js.map` responde 404;
- `/cliente` leva para a segunda via e `/cadastro` para o cadastro;
- nenhuma tela mostra dado de demonstração.

### 4.8 Voltar atrás

```bash
docker compose --env-file deploy/.env.luto-test -f deploy/docker-compose.luto.yml down
```

Não remova a rede `easypanel`, não reinicie o Traefik e não mexa nos serviços
do EVA Flow, do Celomar ou da EVA.

## 5. O que já estava pronto na base

- O site de cada cliente leva só o tenant do próprio perfil
  (`VITE_TENANT_PROFILE`), e antes de entrar no site o tenant perde CNPJ,
  razão social, administrador inicial e notas internas
  (`apps/web/src/config/tenant-bundle.ts`).
- O `apps/web/nginx.conf` padrão já não depende do `mock-api`; só os composes
  de demonstração usam `nginx.mock-api.conf`.

## 6. Pendências conhecidas

- O tenant da Luto ainda não declara `payments.gateway = ASAAS` nem tira as
  integrações do modo `FAKE`; isso é de outra frente (configuração do tenant).
- O pacote do site ainda leva, nos dados de demonstração do painel da Yatta,
  os nomes técnicos (slugs) dos tenants. Não há CNPJ, razão social nem e-mail.
- Valores de negócio e e-mail do administrador de testes dependem do cliente.
