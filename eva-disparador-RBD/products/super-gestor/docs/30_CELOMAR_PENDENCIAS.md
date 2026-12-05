# Celomar — pendências para entrar no ar

> **Desatualizado desde 23/10/2026.** O projeto Supabase de testes "EVA Flow"
> (`roubjeptwytkdxzgvbfh`) foi apagado na unificação dos bancos. O Celomar
> agora fica no schema `gestor` do projeto "Yatta Tecnologia"
> (`cuzhggjtfamlhdvbzafj`), registrado como piloto e desligado, com Edge
> Functions de prefixo `gestor-` (commits `bc1839c`, `6903bbd` e `f269bd8`).
> As URLs, segredos e build args abaixo que citam `roubjeptwytkdxzgvbfh`
> não valem mais. Seguem válidos: DNS na Hostinger apontado para a VPS
> (75.119.151.19), Dockerfiles do Easypanel e as pendências do Celomar.

Atualizado em 18/10/2026. O código está na main (PR #478 e este PR). O
ambiente de testes é o projeto Supabase "EVA Flow" (`roubjeptwytkdxzgvbfh`).

## Já feito

- Banco de testes com todas as migrations e pgTAP passando; 22 Edge Functions
  e `public-showcase` publicadas.
- Tenant `celomar-patrimonio` provisionado, gateway Asaas em `SANDBOX`.
- Domínios do tenant no banco: `celomarautomoveis.com` (site) e
  `gestao.celomarautomoveis.com` (plataforma e segunda via).
- Convite OWNER para `yattatecnologia@gmail.com`, válido até 25/10/2026.
- Site público (`apps/site`) e build da plataforma prontos para a Hostinger:
  `site-celomarautomoveis.zip` e `gestao-celomarautomoveis.zip`.

## Pendências da Yatta

1. **Mesclar este PR** e **publicar no Easypanel** os serviços
   `celomar-site` e `celomar-gestao` (seção "Publicação no Easypanel"). O DNS
   já aponta para o servidor do evaflow. A conta Hostinger não tem plano de
   hospedagem; os zips em `entregas` só servem se um plano for contratado.
2. **Supabase de testes, Authentication**:
   - desligar "Allow new users to sign up" e manter "Confirm email";
   - Site URL `https://gestao.celomarautomoveis.com/definir-senha` e redirect
     `https://gestao.celomarautomoveis.com/**`;
   - em Users, "Invite user" para `yattatecnologia@gmail.com` (o vínculo de
     administrador já está gravado e é aplicado na confirmação).
3. **Segredos das Edge Functions** (lista completa em `docs/29`): criar conta
   **sandbox** no Asaas, cadastrar `ASAAS_API_KEY`, `ASAAS_ENVIRONMENT=SANDBOX`,
   `ASAAS_WEBHOOK_TOKEN`, `DATA_ENCRYPTION_KEY`,
   `PUBLIC_PAYMENT_SECURITY_PEPPER`, `INTERNAL_API_HMAC_SECRET`,
   `EVA_WEBHOOK_SECRET`, `APP_ENV=staging` e os `*_MODE=fake`. Não usar a
   conta Asaas de produção da EVA/MobiMedical.
4. **Webhook no Asaas sandbox**:
   `https://roubjeptwytkdxzgvbfh.supabase.co/functions/v1/asaas-webhook`
   com o mesmo token de `ASAAS_WEBHOOK_TOKEN`.
5. **Agendar os workers** (tabela em `docs/29`) quando for testar régua,
   locação semanal e reservas.

## Pendências do Celomar

1. Razão social, CNPJ, e-mail e telefone de cobrança, endereço e WhatsApp
   (preencher também `apps/site/config.js`).
2. Aprovação das taxas sugeridas: 1,99% a.m. no parcelamento, multa de 2% e
   mora de 1% a.m.
3. Revisão jurídica das minutas de compra e venda parcelada e de locação para
   motorista de aplicativo (inclusive a cláusula de vencimento antecipado).
4. Planilhas reais nos modelos de `templates/imports/celomar`.
5. Chave Asaas de produção do Celomar.

## Para produção

- Criar o projeto Supabase de produção, aplicar as migrations e publicar as
  funções (`scripts/supabase-deploy.sh`).
- Refazer o build da plataforma e trocar a URL da vitrine em
  `apps/site/config.js` para o projeto novo.
- Desligar o código de demonstração do portal (`APP_ENV=production`).
- Tratar os avisos de desempenho do Supabase (índices de chaves estrangeiras).

## Publicação no Easypanel (servidor do evaflow, 75.119.151.19)

DNS já aponta para o servidor (18/10/2026): `@` e `gestao` como registro A
para `75.119.151.19`; `www` como CNAME do domínio principal.

No mesmo projeto do Easypanel onde roda o evaflow, crie dois serviços do tipo
**App**, ambos com fonte GitHub `yattatecnologia/eva-disparador`, branch
`main` e caminho de build `/products/super-gestor`:

| Serviço          | Dockerfile                       | Domínios (porta 80, HTTPS ligado)                     |
| ---------------- | -------------------------------- | ----------------------------------------------------- |
| `celomar-site`   | `deploy/site-celomar.Dockerfile` | `celomarautomoveis.com` e `www.celomarautomoveis.com` |
| `celomar-gestao` | `deploy/web-celomar.Dockerfile`  | `gestao.celomarautomoveis.com`                        |

Build args do `celomar-gestao` (só valores públicos):

| Nome                      | Valor                                                                  |
| ------------------------- | ---------------------------------------------------------------------- |
| `VITE_SUPABASE_URL`       | `https://roubjeptwytkdxzgvbfh.supabase.co`                             |
| `VITE_SUPABASE_ANON_KEY`  | chave anon do projeto (Supabase > Project Settings > API)              |
| `VITE_TENANT_RUNTIME_URL` | `https://roubjeptwytkdxzgvbfh.supabase.co/functions/v1/tenant-runtime` |
| `VITE_APP_NAME`           | `Celomar Automóveis`                                                   |

Depois do deploy, confira `https://celomarautomoveis.com`,
`https://gestao.celomarautomoveis.com/login` e
`https://gestao.celomarautomoveis.com/segunda-via`.
