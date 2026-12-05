# Cruzeiro Life — projeto de produção da Luto Cruzeiro do Sul

- **Data:** 18/10/2026 (frente L35).
- **Para quem:** o dono do produto (Ederson, Yatta Tecnologia) e quem for publicar.
- **O que é:** o roteiro para criar e ligar o banco de **produção** da Luto (tenant
  `luto-cruzeiro`, produto `CRUZEIRO_LIFE`). **Nada aqui foi executado.** Nenhum projeto foi
  criado e nenhum banco remoto foi alterado.
- **Ambiente de testes:** está em `docs/48_CRUZEIRO_LIFE_AMBIENTES.md`. Este documento é a
  continuação dele, para quando os testes estiverem aprovados.
- **Plano geral e frentes:** `docs/47_CRUZEIRO_LIFE_LANCAMENTO.md`.

Caminhos relativos a `products/super-gestor/`.

## Resumo em 8 passos

1. Conferir o checklist da seção 9. Sem ele aprovado, não se cria a produção.
2. Criar o projeto Supabase de produção da Luto em São Paulo (`sa-east-1`), no plano Pro
   (seção 2).
3. Publicar o banco e as funções com `scripts/supabase-deploy.sh --profile luto` (seção 3).
4. Cadastrar os segredos novos da produção (seção 4).
5. Ligar a cópia de segurança diária e a recuperação por ponto no tempo (PITR) (seção 5).
6. Fazer um ensaio de restauração num projeto temporário e conferir com
   `scripts/supabase-restore-check.sh` (seção 6).
7. Publicar na ordem certa e virar o DNS (seção 7).
8. Saber voltar atrás (rollback) antes de começar (seção 8).

## Palavras usadas aqui

- **Projeto Supabase:** o banco, o login e as funções de um ambiente. Cada projeto tem um código
  de 20 letras, o _ref_, que aparece na URL `https://<ref>.supabase.co`.
- **Segredo:** senha ou chave que as funções usam. Fica guardada no Supabase e nunca vai para o
  repositório, para chat ou para e-mail.
- **Vault:** o cofre de segredos dentro do banco do Supabase. A chave do Asaas de cada empresa
  fica nele.
- **PITR:** recuperação por ponto no tempo. Permite voltar o banco para um minuto exato do
  passado.
- **Ensaio de restauração:** restaurar uma cópia num projeto separado e provar que ela está
  inteira, sem mexer na produção.
- **DNS:** a lista que diz para qual servidor vai cada endereço (por exemplo,
  `gestao.lutocruzeirodosul.com.br`).
- **Rollback:** voltar para a versão anterior quando algo dá errado.

## 1. Regras que valem o tempo todo

- O projeto de produção é **só da Luto**. Não use:
  - o projeto chamado "Cruzeiro Life" (`vfdiolmmqsaifqosfmmj`), que é o desenvolvimento da EVA;
  - o projeto do EVA Flow (`roubjeptwytkdxzgvbfh`), que é do Celomar;
  - o projeto de testes da Luto (`flonmjawybokphaljegm`), que continua sendo de testes.
- O `scripts/supabase-deploy.sh` e o `scripts/supabase-restore-check.sh` recusam esses
  projetos quando o uso não combina.
- **Todos os segredos da produção são novos.** Nunca copie um segredo dos testes, do EVA Flow ou
  da EVA.
- **A conta Asaas da produção é a da própria Luto**, no CNPJ dela. A conta de produção da
  MobiMedical nunca é ligada a este projeto nem a um banco de testes.
- **Nenhum valor de negócio é inventado.** Preço, adesão, carência, comissão, divisão, atraso,
  reajuste, inadimplência e cancelamento dependem do cliente. Com `APP_ENV=production`, a
  função `plan-sale` já recusa a venda enquanto o preço estiver marcado como pendente.
- Quem publica guarda o token do Supabase e a senha do banco só no terminal (`export ...`), nunca
  em arquivo.

## 2. Criar o projeto de produção

Quem faz: o dono, ou alguém com acesso de dono à organização da Yatta no Supabase.

### 2.1 No painel do Supabase

1. Entre em `https://supabase.com/dashboard` e clique em **New project**.
2. Preencha:
   - **Organization:** a da Yatta;
   - **Project name:** `Luto Cruzeiro Produção`. Evite o nome "Cruzeiro Life" sozinho, que já é
     o projeto da EVA e confunde;
   - **Database password:** clique em gerar. Guarde no cofre de senhas da Yatta, com acesso de
     pelo menos duas pessoas;
   - **Region:** `South America (São Paulo)`, que é a `sa-east-1`. Os dados das famílias ficam
     no Brasil (LGPD);
   - **Plan:** Pro ou superior. O plano grátis não tem cópia diária nem PITR.
3. Anote o _ref_ do projeto novo (ele aparece na URL do painel). O ref não é segredo.
4. Em **Project Settings > API**, anote a chave pública _anon_ (ou _publishable_). Ela vai para o
   site. A chave _service_role_ **não** sai do painel, exceto na hora de provisionar (seção 7).

### 2.2 Login e e-mails (Authentication)

O `supabase/config.toml` do repositório vale só para o ambiente local. No projeto remoto,
confira no painel:

1. **Authentication > Sign In / Providers:** "Allow new users to sign up" **desligado**. A
   entrada na empresa é só por convite (migration `202610170023`).
2. **Authentication > URL Configuration:**
   - Site URL: `https://gestao.lutocruzeirodosul.com.br` (confirmar o domínio com o cliente,
     pergunta 42 do `docs/47`);
   - Redirect URLs: o mesmo endereço com `/**`. Não deixe `localhost` na produção.
3. **Authentication > SMTP Settings:** ligar o SMTP próprio. Sem ele, o Supabase manda poucos
   e-mails por hora, o que não dá para convidar cerca de 45 pessoas. Veja a seção 4.6.
4. **Authentication > Email Templates:** textos de convite e troca de senha em português.
5. **Authentication > Multi-Factor:** ligar o TOTP, se o cliente quiser verificação em duas
   etapas para administrador e financeiro (pergunta 31 do `docs/47`).

### 2.3 Segurança do projeto

1. **Database > Settings:** "Enforce SSL" ligado.
2. **Database > Network Restrictions:** se possível, liberar a conexão direta ao banco só para os
   IPs de quem publica. A API e as funções continuam abertas, como devem ficar.
3. **Organization > Team:** só as pessoas necessárias, com verificação em duas etapas na conta
   do Supabase.

## 3. Publicar o banco e as funções

Na máquina de quem publica, dentro de `products/super-gestor`, a partir do commit aprovado (com
o CI verde):

```bash
export SUPABASE_ACCESS_TOKEN=...   # token pessoal do Supabase
export SUPABASE_DB_PASSWORD=...    # senha do banco de produção
scripts/supabase-deploy.sh <ref-prod> --profile luto --dry-run   # só mostra
scripts/supabase-deploy.sh <ref-prod> --profile luto             # publica
```

- O script aplica as migrations (`db push`), publica as Edge Functions e, no fim, mostra a lista
  de segredos do perfil Luto com `ok` ou `FALTA`. Ele nunca mostra valores.
- `--profile luto` troca só a lista de segredos e os lembretes. O perfil `celomar` continua sendo
  o padrão e não mudou.
- Se aparecer "Aviso: sem entrada em supabase/config.toml", a função vai publicada com
  `verify_jwt = true`. Avise quem cuida do `config.toml` (este documento não altera esse
  arquivo).

## 4. Segredos da produção

### 4.1 Como cadastrar

1. Crie um arquivo **fora do repositório**, por exemplo `~/luto-<ref-prod>.env`, com uma linha
   `NOME=valor` por segredo.
2. Rode `supabase secrets set --project-ref <ref-prod> --env-file ~/luto-<ref-prod>.env`.
3. Apague o arquivo.
4. Rode de novo `scripts/supabase-deploy.sh <ref-prod> --profile luto --skip-db --skip-functions`
   para ver se ficou algum `FALTA`.
5. Guarde uma cópia de cada valor no cofre de senhas da Yatta, com acesso de duas pessoas. A
   chave de cifra e o pepper, se perdidos, deixam dados ilegíveis (seção 4.7).

`SUPABASE_URL`, `SUPABASE_ANON_KEY` e `SUPABASE_SERVICE_ROLE_KEY` já vêm do Supabase e não são
cadastrados.

### 4.2 Base (todas as funções)

| segredo                          | valor na produção                                                                           | quem usa                                                                                                        |
| -------------------------------- | ------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| `APP_ENV`                        | `production`                                                                                | `plan-sale`, `public-payment-portal`, avisos de parceiros                                                       |
| `DATA_ENCRYPTION_KEY`            | 32 bytes aleatórios (`openssl rand -base64 32`)                                             | quase todas: cifra de dados pessoais                                                                            |
| `PUBLIC_PAYMENT_SECURITY_PEPPER` | 32 bytes aleatórios, **diferente** da chave de cifra                                        | segunda via, cadastro público, importação                                                                       |
| `INTERNAL_API_HMAC_SECRET`       | 32 bytes aleatórios                                                                         | robôs: `integration-worker`, `outbox-worker`, `notification-worker`, `workflow-worker`, `scheduled-jobs-worker` |
| `HEALTH_CHECK_SECRET`            | 32 bytes aleatórios (opcional)                                                              | `health`, para o monitoramento ver o detalhe                                                                    |
| `STAFF_INVITE_REDIRECT_URL`      | `https://gestao.lutocruzeirodosul.com.br/definir-senha` (tela de senha da L34)              | `staff-invite`: sem ele, o convite da equipe fica desligado                                                     |
| `PUBLIC_PAYMENT_DEMO_OTP`        | **não cadastrar** na produção (só testes; só vale com `APP_ENV` local, test ou development) | `public-payment-portal`: devolve o código da segunda via na resposta                                            |

Obrigatórios: `APP_ENV`, `DATA_ENCRYPTION_KEY`, `PUBLIC_PAYMENT_SECURITY_PEPPER`,
`INTERNAL_API_HMAC_SECRET` e `STAFF_INVITE_REDIRECT_URL`. Opcional: `HEALTH_CHECK_SECRET`.

Por que `APP_ENV=production` importa:

- os avisos da Paglog, da MobiMedical e da assinatura recusam o modo de mentira (`fake` vira
  desligado);
- a segunda via deixa de devolver o código de acesso na resposta;
- a venda do plano fica bloqueada enquanto o preço estiver pendente.

### 4.3 Asaas (conta da própria Luto)

O caminho certo na produção é o **Vault**, pela tela **Integrações** do sistema:

1. O administrador da Luto entra na gestão e abre **Integrações**.
2. Escolhe o gateway `ASAAS`, o ambiente `PRODUCTION` e cola a chave de API de **produção** da
   conta Asaas da Luto (começa com `$aact_prod_`; confira só o prefixo).
3. Inventa um token de webhook (16 a 255 caracteres, sem espaço) e salva.
4. O banco guarda a chave como `flow_asaas_api_key:<id da empresa>` e o token como
   `flow_asaas_webhook_token:<id da empresa>`. Nada disso aparece em tela ou registro.
5. No painel do Asaas da Luto, em **Integrações > Webhooks**, crie o webhook:
   - URL: `https://<ref-prod>.supabase.co/functions/v1/asaas-webhook`;
   - token: o mesmo do passo 3;
   - API v3, fila ligada, envio sequencial, eventos `PAYMENT_*`.

Segredos de ambiente do Asaas (só se a chave **não** estiver no Vault):

| segredo               | quando usar                                                                 |
| --------------------- | --------------------------------------------------------------------------- |
| `ASAAS_API_KEY`       | fallback. Na produção, prefira deixar vazio e usar o Vault                  |
| `ASAAS_ENVIRONMENT`   | acompanha o `ASAAS_API_KEY`: `PRODUCTION`                                   |
| `ASAAS_WEBHOOK_TOKEN` | token geral do webhook. Na produção, prefira o token da Luto no Vault (L21) |

### 4.4 Telemedicina: LSX pela EVA

- O super-gestor **não fala com a LSX**. Quem ativa e inativa as vidas na LSX é a EVA, e a EVA
  fatura a Luto como empresa pós-paga por vidas ativas (`docs/08_MOBIMEDICAL.md`).
- Por isso **não existe segredo da LSX** neste projeto. As credenciais da LSX ficam só na EVA.
- O aviso "vida entrou / vida saiu" do super-gestor para a EVA foi feito na frente L26: o
  `integration-worker` envia as vidas ativas para o receptor
  `super-gestor-telemedicine-lives` da EVA, assinadas com um segredo próprio.

| segredo                           | obrigatório? | valor na produção                                                                     | quem usa                                    |
| --------------------------------- | ------------ | ------------------------------------------------------------------------------------- | ------------------------------------------- |
| `EVA_TELEMEDICINE_MODE`           | sim          | `live` para enviar as vidas; `off` (padrão) não envia                                 | `integration-worker`                        |
| `EVA_TELEMEDICINE_LIVES_ENDPOINT` | sim          | `https://<projeto-da-EVA>.supabase.co/functions/v1/super-gestor-telemedicine-lives`   | `integration-worker`                        |
| `YATTA_SG_LIVES_HMAC_SECRET`      | sim          | 32 bytes aleatórios ou mais; o mesmo valor é cadastrado do lado da EVA                | `integration-worker`                        |
| `EVA_SUPABASE_ANON_KEY`           | sim          | chave anon da EVA (a mesma das mensagens, seção 4.5)                                  | `integration-worker`                        |
| `DATA_ENCRYPTION_KEY`             | sim          | a da seção 4.7; sem ela o envio das vidas não liga                                    | `integration-worker`                        |
| `EVA_PATIENT_PORTAL_URL`          | não          | endereço https do portal do paciente na EVA, enviado junto com as vidas               | `integration-worker`                        |
| `MOBIMEDICAL_MODE`                | sim          | `fake` (desliga o aviso da MobiMedical; `live` aqui também ligaria o envio das vidas) | `mobimedical-webhook`, `integration-worker` |
| `MOBIMEDICAL_WEBHOOK_SECRET`      | não          | não cadastrar                                                                         | `mobimedical-webhook`                       |

Em `live` sem endereço, segredo, chave anon ou chave de cifra, nada sai e as vidas esperam na
fila.

### 4.5 WhatsApp, e-mail e código de acesso pela EVA

As mensagens da Luto saem pelo receptor `super-gestor-messages` da EVA (decisão do dono;
código no branch `cruzeiro/eva-ponte`; contrato em `tools/super-gestor-eva-bridge.md`).
A frente L20 ligou os dois lados: WhatsApp e e-mail do `notification-worker` (avisos e régua
de cobrança) e o código de acesso da segunda via, pelo `outbox-worker`.

| segredo                         | valor na produção                                                                 | quem usa                               |
| ------------------------------- | --------------------------------------------------------------------------------- | -------------------------------------- |
| `EVA_MESSAGES_MODE`             | `live` para enviar; `off` segura tudo na fila; `fake` só nos testes               | `notification-worker`, `outbox-worker` |
| `EVA_MESSAGES_ENDPOINT`         | `https://<projeto-da-EVA>.supabase.co/functions/v1/super-gestor-messages`         | `notification-worker`, `outbox-worker` |
| `YATTA_SG_MESSAGES_HMAC_SECRET` | 32 bytes aleatórios ou mais; o mesmo valor é cadastrado do lado da EVA            | `notification-worker`, `outbox-worker` |
| `EVA_SUPABASE_ANON_KEY`         | chave anon da EVA (já usada pela consulta de CNPJ)                                | `notification-worker`, `outbox-worker` |
| `EVA_MODE`                      | só vale quando `EVA_MESSAGES_MODE` está vazio (`fake` → simulado; outro → `live`) | `notification-worker`, `outbox-worker` |
| `EVA_EVENT_ENDPOINT`            | só se algum evento precisar ir para a EVA pelo `outbox-worker`                    | `outbox-worker`                        |

Obrigatórios no perfil `luto`: `EVA_MESSAGES_MODE`, `EVA_MESSAGES_ENDPOINT`,
`YATTA_SG_MESSAGES_HMAC_SECRET` e `EVA_SUPABASE_ANON_KEY`. `EVA_MODE` e `EVA_EVENT_ENDPOINT` são
opcionais e ficam vazios (ou `EVA_MODE=fake`) na Luto. `EVA_WEBHOOK_SECRET` só entra quando as
vendas pela EVA (L33) tiverem contrato.

Sem `EVA_MESSAGES_ENDPOINT`, aceita `EVA_WHATSAPP_ENDPOINT`, desde que termine em
`/functions/v1/super-gestor-messages`.

O que a tela **Notificações** mostra:

| situação                                                    | status na tela                      | tenta de novo?                                     |
| ----------------------------------------------------------- | ----------------------------------- | -------------------------------------------------- |
| a EVA aceitou                                               | Enviado                             | não                                                |
| modo `fake`                                                 | Simulado (não enviado)              | não                                                |
| `off`, ou `live` sem endereço, segredo ou chave             | Na fila (motivo no último erro)     | olha de novo a cada 15 minutos                     |
| a EVA recusou (4xx: sem vínculo, número não liberado, etc.) | Rejeitado                           | não                                                |
| a pessoa pediu para não receber                             | Destinatário pediu para não receber | não                                                |
| a EVA não confirmou se saiu (502)                           | Envio não confirmado                | não (para não mandar duas vezes)                   |
| EVA fora do ar (5xx, 429, rede)                             | Falhou                              | sim, com espera crescente até 1 hora, até 10 vezes |

Para "parar" os envios na produção, use `EVA_MESSAGES_MODE=off`: as mensagens ficam na fila.
Nunca use `fake` na produção: nada sai (a tela mostra "Simulado").

### 4.6 E-mail: SMTP do login e e-mails do sistema

Há dois caminhos de e-mail, e os dois precisam estar prontos:

1. **SMTP do Supabase (login, convite, troca de senha).** Não é segredo das funções: fica em
   **Authentication > SMTP Settings** no painel.
   - Host, porta, usuário e senha do provedor de e-mail escolhido;
   - remetente: um endereço do domínio da Luto (por exemplo `nao-responda@...`);
   - no DNS do domínio, os registros SPF, DKIM e DMARC que o provedor pedir. Quem libera é o
     responsável pelo domínio da Luto (pergunta 42 do `docs/47`).
2. **E-mails do sistema (avisos e código da segunda via).** Saem pelo receptor da EVA
   (seção 4.5). O remetente do e-mail é configurado no vínculo da empresa, do lado da EVA.

O adaptador antigo ficou só para SMS e avisos internos, que não saem pela EVA:

| segredo                         | valor na produção                                   | quem usa              |
| ------------------------------- | --------------------------------------------------- | --------------------- |
| `NOTIFICATION_MODE`             | `live` quando o adaptador estiver pronto            | `notification-worker` |
| `NOTIFICATION_ADAPTER_ENDPOINT` | endereço https do adaptador                         | `notification-worker` |
| `NOTIFICATION_ADAPTER_SECRET`   | 32 bytes aleatórios; o mesmo valor vai no adaptador | `notification-worker` |

### 4.7 Pepper e chave de cifra

- **`DATA_ENCRYPTION_KEY`** cifra os dados pessoais (CPF, telefone, endereço, destino das
  mensagens). Se for trocada sem um plano de recifragem, os dados antigos ficam ilegíveis.
- **`PUBLIC_PAYMENT_SECURITY_PEPPER`** entra nos resumos de CPF/CNPJ e códigos usados na busca
  (por exemplo, a segunda via). Se for trocado, as buscas deixam de achar os registros antigos.
- Os dois têm de ser **diferentes**. Algumas funções antigas usam a chave de cifra quando o
  pepper falta; na produção, o pepper sempre existe.
- Gere cada um com `openssl rand -base64 32`, numa máquina confiável, e guarde no cofre com duas
  pessoas. Não reaproveite os dos testes.
- Troca de qualquer um deles só com plano escrito e aprovado (frente L17).

### 4.8 Outros segredos do perfil Luto

| segredo                                                                            | valor na produção                                                                  |
| ---------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------- |
| `PAGLOG_MODE`                                                                      | `fake` (a Luto usa Asaas; na produção isso desliga o aviso da Paglog)              |
| `SIGNATURE_MODE`                                                                   | `fake` (termo assinado em papel, frente L13; na produção desliga o aviso)          |
| `PUBLIC_ONBOARDING_PRIVACY_NOTICE_VERSION`                                         | versão do aviso de privacidade aprovado pelo advogado, se o cadastro público abrir |
| `PUBLIC_ONBOARDING_CAPTCHA_PROVIDER`                                               | `turnstile` ou `hcaptcha`, se o cadastro público abrir                             |
| `PUBLIC_ONBOARDING_CAPTCHA_SECRET`                                                 | segredo do CAPTCHA escolhido                                                       |
| `PUBLIC_ONBOARDING_TRUSTED_PROXY_HOPS`                                             | quantos proxies nossos ficam antes da função (padrão 0)                            |
| `EVA_CNPJ_LOOKUP_URL`, `EVA_SUPABASE_ANON_KEY`, `YATTA_SG_CNPJ_LOOKUP_HMAC_SECRET` | só se a consulta de CNPJ pela EVA for usada                                        |

Não cadastre `PAGLOG_WEBHOOK_SECRET`, `PAGLOG_ADAPTER_*` nem `SIGNATURE_WEBHOOK_SECRET`: a Luto
não usa esses provedores.

### 4.9 Segredo do agendador

Os robôs são chamados com `Authorization: Bearer <INTERNAL_API_HMAC_SECRET>`. Ao agendar
(frente L24), guarde esse valor no **Vault** do projeto e leia de lá no agendamento. Nunca
escreva o valor no SQL do agendamento.

## 5. Cópia de segurança diária e PITR

### 5.1 O que ligar

1. **Cópia diária:** vem com o plano Pro. O Supabase guarda as últimas 7 cópias. Confira em
   **Database > Backups** que a primeira cópia apareceu no dia seguinte à criação.
2. **PITR:** em **Project Settings > Add-ons > Point in Time Recovery**. Exige um tamanho de
   computador acima do menor. Sugestão: **7 dias** de retenção para começar. Com o PITR ligado, as
   cópias diárias passam a ser substituídas por ele.
3. **Cópia fora do Supabase (semanal):** um `supabase db dump` (ou `pg_dump`) do banco de
   produção, **cifrado**, guardado num lugar da Yatta fora do Supabase, com acesso restrito e
   prazo de guarda definido com o cliente (pergunta 39 do `docs/47`). Isso protege contra perda da
   conta ou do projeto.
4. **Arquivos do bucket `contract-documents`** (termos em papel digitalizados): as cópias do
   banco **não** levam os arquivos do Storage, só os registros. É preciso uma cópia separada
   desses arquivos (por exemplo, semanal, com a mesma regra de cifra e guarda). Sem ela, um
   desastre perde os PDFs dos contratos.

### 5.2 Metas sugeridas (para o dono aprovar)

- **Perda máxima de dados (RPO):** alguns minutos, com PITR.
- **Tempo para voltar (RTO):** até 4 horas, medido no ensaio da seção 6.
- **Ensaio:** antes do lançamento e depois a cada 3 meses.

## 6. Ensaio de restauração

O ensaio prova que a cópia funciona. Ele **não mexe** na produção: restaura num projeto novo e
temporário e só lê os dois lados.

### 6.1 Antes de restaurar: tirar a "foto" da origem

Logo antes (ou no mesmo minuto) do ponto que será restaurado:

```bash
export SOURCE_DB_URL='postgresql://...'   # Project Settings > Database > Connection string
scripts/supabase-restore-check.sh --source-ref <ref-prod> \
  --save-snapshot ~/luto-foto-AAAAMMDD-HHMM.tsv
unset SOURCE_DB_URL
```

A foto tem só a lista de migrations, a quantidade de linhas por tabela e a contagem de funções,
políticas, extensões e buckets. Não tem dado pessoal.

### 6.2 Restaurar num projeto temporário

1. No painel do projeto de produção, em **Database > Backups**, use **Restore to a new project**
   (ou, com PITR, escolha o minuto). Região `sa-east-1`. Nome: `Luto ensaio AAAA-MM-DD`.
2. **Não** cadastre segredos, **não** publique funções e **não** crie agendamentos no projeto
   temporário. Assim nenhum robô manda mensagem ou fala com o Asaas a partir da cópia.
3. Anote o horário de início e de fim: é o tempo real para voltar (RTO).

### 6.3 Conferir

```bash
export RESTORE_DB_URL='postgresql://...'  # string do projeto TEMPORÁRIO
scripts/supabase-restore-check.sh --restore-ref <ref-temp> \
  --source-snapshot ~/luto-foto-AAAAMMDD-HHMM.tsv \
  --report validation/restore-drill-AAAA-MM-DD.txt
unset RESTORE_DB_URL
```

- O script compara as migrations (origem × restaurado × repositório), a quantidade de linhas de
  cada tabela e os objetos do banco. Tudo dentro de transações só de leitura.
- Resultado `CONFERE` (saída 0) ou `NÃO CONFERE` (saída 1). Tabela que falta, tabela vazia ou
  migration faltando sempre contam como falha.
- Sem a foto, dá para comparar com a produção viva (`--source-ref <ref-prod>` e
  `SOURCE_DB_URL`). Como a produção continua recebendo dados, use `--allow-growth` para tratar
  diferença de contagem como aviso.
- O relatório tem só contagens e pode ficar em `validation/` como evidência.

Conferência manual, no projeto temporário (sem segredos e sem funções):

- no **Table Editor**, abrir uma família de teste e um contrato e ver que estão completos;
- em **Storage**, ver que o bucket `contract-documents` existe (os arquivos vêm da cópia
  separada da seção 5.1, item 4);
- em **Authentication > Users**, ver que os usuários estão lá.

### 6.4 Registrar e apagar

1. Registre data, quem fez, ponto restaurado, RTO medido e o resultado do script. O item
   `backup-restore-evidence` do `RELEASE_READINESS_LUTO_PRODUCTION.json` espera essa evidência.
2. **Apague o projeto temporário** no mesmo dia: ele tem uma cópia dos dados pessoais (LGPD). A
   exclusão é decisão de quem fez o ensaio, pelo painel, e não tem volta.
3. Apague também o arquivo da foto se não for mais usado.

## 7. Ordem de publicação e virada de DNS

### 7.1 Ordem

1. **Congelar a versão:** commit aprovado, CI verde, marcado com uma tag (por exemplo
   `luto-prod-AAAA-MM-DD`). É para essa tag que se volta no rollback.
2. **Projeto criado e configurado** (seção 2), com cópia diária e PITR ligados (seção 5).
3. **Banco e funções** (seção 3).
4. **Segredos** (seção 4). Conferir que não há `FALTA` nos obrigatórios.
5. **Empresa (tenant):** `pnpm client:luto:validate`, `pnpm client:luto:plan` e só então
   `client:luto:provision` com `SUPABASE_URL=https://<ref-prod>.supabase.co`, a chave
   _service_role_ exportada só no terminal e o **e-mail real do administrador** (pergunta 43 do
   `docs/47`). O caminho de provisionamento é o validado na L14.
6. **Asaas:** gateway e chave da Luto pela tela Integrações e webhook no painel do Asaas (seção
   4.3). Fazer uma cobrança real de valor baixo com um cartão ou Pix da própria equipe, pagar e ver
   a baixa. Estornar depois.
7. **Agendador** (L24): robôs com o Bearer lido do Vault.
8. **Site:** na VPS, copie `deploy/.env.luto-test.example` para `deploy/.env.luto-prod` (fora do
   git) e preencha:
   - `VITE_SUPABASE_URL` e `VITE_SUPABASE_ANON_KEY` da produção;
   - `VITE_APP_NAME=Cruzeiro Life`;
   - `LUTO_HOST=gestao.lutocruzeirodosul.com.br`, `LUTO_CLIENT_HOST=cliente...` e
     `LUTO_SIGNUP_HOST=cadastro...` (domínio a confirmar);
   - `COMPOSE_PROJECT_NAME=cruzeiro-life-luto-prod` e `LUTO_ROUTER_NAME=cruzeiro-life-luto-prod`,
     **diferentes** dos testes, para não derrubar o ambiente de testes.

   ```bash
   docker compose --env-file deploy/.env.luto-prod -f deploy/docker-compose.luto.yml config --quiet
   docker compose --env-file deploy/.env.luto-prod -f deploy/docker-compose.luto.yml up -d --build
   ```

   Anote o ID da imagem anterior (`docker image ls`) para o rollback.

9. **Teste antes do DNS:** o Traefik já atende pelo nome. Da sua máquina, sem mudar o DNS:
   `curl -sI --resolve gestao.lutocruzeirodosul.com.br:443:<IP-da-VPS> https://gestao.lutocruzeirodosul.com.br/`
   (o certificado ainda pode não existir; o importante é a resposta do servidor).
10. **Virada de DNS** (seção 7.2).
11. **Conferência depois de subir:** a mesma lista da seção 4.7 do `docs/48`, mais
    `GET https://<ref-prod>.supabase.co/functions/v1/health` respondendo 200.
12. **Canário:** primeiro só a equipe da Luto, com uma família de teste. Depois um lote pequeno de
    famílias reais. A carteira atual entra só pela importação aprovada (L25), em lotes.

### 7.2 Virada de DNS

O DNS do domínio da Luto fica na Hostinger dela (pergunta 42 do `docs/47`).

1. **Um dia antes:** baixe o TTL dos registros que serão criados ou mudados para 300 segundos (5
   minutos). Assim uma volta atrás também é rápida.
2. **Crie** três registros do tipo A, apontando para o IP da VPS:
   `gestao`, `cliente` e `cadastro`.
3. **Não mexa** no `@`, no `www`, nos registros MX (e-mail atual da Luto) nem nos TXT já
   existentes. Só **acrescente** os TXT de SPF/DKIM/DMARC do SMTP (seção 4.6), juntando ao SPF
   que já existir em vez de criar um segundo.
4. Confira: `nslookup gestao.lutocruzeirodosul.com.br` deve mostrar o IP da VPS.
5. O certificado HTTPS sai sozinho pelo Traefik depois que o DNS responder.
6. Atualize, se ainda não estiverem com o domínio final: Site URL e Redirect URLs do
   **Authentication** (seção 2.2) e `STAFF_INVITE_REDIRECT_URL` (seção 4.2).

## 8. Rollback (voltar atrás)

Quem decide voltar é o dono. Escreva no grupo o que foi feito e a hora.

| o que deu errado            | como voltar                                                                                                                                                                                                                          |
| --------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Site com erro               | Subir a imagem anterior anotada no passo 7.1.8 (ou o build da tag anterior) com o mesmo `docker compose ... up -d`. Não remova a rede `easypanel`, não reinicie o Traefik e não mexa nos serviços do EVA Flow, do Celomar ou da EVA. |
| Endereço novo com problema  | Apagar ou desfazer os três registros A na Hostinger. Com TTL de 5 minutos, a volta é rápida. O site e o e-mail atuais da Luto não foram tocados.                                                                                     |
| Edge Function com erro      | `git checkout <tag anterior>` e `supabase functions deploy <nome> --project-ref <ref-prod>`.                                                                                                                                         |
| Mensagens saindo erradas    | Pausar o agendamento do `notification-worker` (e do `scheduled-jobs-worker`, que cria a régua). As mensagens ficam na fila. Ou use `EVA_MESSAGES_MODE=off`. Não use `fake` para "parar": nada sai e a tela mostra "Simulado".        |
| Asaas com problema          | No painel do Asaas da Luto, pausar o webhook. O Asaas guarda a fila e reenvia quando o webhook volta (conferir no painel). Não apagar cobranças sem conferir com o financeiro.                                                       |
| Migration com erro          | **Nunca** `db reset`. As migrations são só de acréscimo; a correção é uma migration nova, testada nos testes primeiro.                                                                                                               |
| Dados estragados (desastre) | PITR para o minuto anterior ao problema. Isso volta o projeto inteiro: o que entrou depois se perde. Antes, exporte a lista de pagamentos do Asaas do período para reconciliar depois. Decisão só do dono.                           |

## 9. Checklist antes de criar a produção

Cruzado com `docs/47_CRUZEIRO_LIFE_LANCAMENTO.md` (bloqueios, frentes e perguntas). "Pronto" só
quando houver evidência (teste, documento assinado ou resposta escrita do cliente).

### 9.1 Negócio e jurídico (cliente)

- [ ] Preço, adesão, carência, cobertura e dependentes respondidos e gravados como regra
      aprovada, não pendente (bloqueio 5; L4; perguntas da seção "Plano e preço").
- [ ] Comissão e divisão do pagamento definidas (L30; perguntas de comissão).
- [ ] Multa (até 2%), juros (sugestão de 1% ao mês), reajuste, inadimplência e cancelamento
      aprovados (L28, L29).
- [ ] Termo, regulamento, termo de telemedicina e aviso de privacidade aprovados pelo advogado
      (bloqueio 14; pergunta 37).
- [ ] LGPD: papéis de controladora e operadora, contrato de tratamento de dados e prazos de guarda
      (pergunta 39).
- [ ] Aceite da telemedicina pós-paga pela EVA: preço por vida, mínimo e fidelidade (pergunta 17;
      `docs/08_MOBIMEDICAL.md`).

### 9.2 Sistema (frentes)

- [ ] L14 validada no projeto de testes da Luto, com a L2 provando o isolamento entre empresas.
- [ ] L18 (permissões por papel) e L34 (convite, senha e acessos da equipe) prontas (bloqueios 4
      e 13).
- [ ] L8 e L21: entradas públicas e segunda via fechadas (bloqueio 15).
- [ ] L9 publicada nos testes, com HSTS, CSP e sem `.map` (bloqueio 16).
- [ ] L5, L15, L16, L17 e L19: venda, mensalidade, pagamento ativando o plano, CPF com segredo e
      emissão no Asaas (bloqueios 6, 7 e 8).
- [ ] L13: termo em papel registrado e contrato chegando a `SIGNED` (bloqueio 10).
- [ ] L12 e L20: mensagens saindo de verdade pela EVA, com a assinatura das duas pontas
      alinhada (seção 4.5; bloqueio 9).
- [ ] L26: vidas da telemedicina avisadas à EVA e status real na tela (bloqueio 11).
- [ ] L24: agendador e alertas funcionando nos testes.
- [ ] L25: carteira atual importada nos testes, primeiro em simulação (bloqueio 12).
- [ ] L23: CI verde no commit que vai para a produção.

### 9.3 Contas, chaves e domínio

- [ ] Conta Asaas de **produção** da Luto aberta no CNPJ dela, com a chave à mão só de quem vai
      cadastrar (não a da MobiMedical).
- [ ] Número de WhatsApp da Luto ligado à EVA e clientes com autorização para receber mensagens
      (pergunta 40).
- [ ] Provedor de SMTP escolhido e SPF/DKIM liberados pelo responsável pelo domínio (pergunta 42).
- [ ] Domínio e subdomínios confirmados e acesso ao DNS da Hostinger da Luto (pergunta 42).
- [ ] E-mail real do administrador de produção (pergunta 43).
- [ ] Responsáveis e e-mail oficial de suporte (pergunta 44).
- [ ] Provedor de CAPTCHA escolhido, se o cadastro público abrir no início (pergunta 35; L8).

### 9.4 Operação (esta frente)

- [ ] Projeto criado em `sa-east-1`, plano Pro, cadastro aberto desligado (seção 2).
- [ ] Cópia diária e PITR ligados; cópia semanal fora do Supabase e cópia do bucket
      `contract-documents` combinadas (seção 5).
- [ ] Ensaio de restauração com `CONFERE`, registrado e com o projeto temporário apagado (seção
      6).
- [ ] Segredos novos cadastrados, sem `FALTA` nos obrigatórios do perfil `luto` (seção 4).
- [ ] Plano de rollback lido por quem vai publicar (seção 8).
- [ ] Bloqueios do `RELEASE_READINESS_LUTO_PRODUCTION.json` revistos e o arquivo gerado de novo
      só depois do banco certificado (`docs/24_PRODUCTION_GATE.md`).

## 10. Arquivos desta frente

- `docs/49_CRUZEIRO_LIFE_PRODUCAO.md`: este roteiro.
- `scripts/supabase-deploy.sh`: ganhou `--profile celomar|luto`. O perfil `celomar` continua o
  padrão e com a mesma lista de antes. O perfil `luto` traz as mensagens pela EVA
  (`EVA_MESSAGES_*`, `YATTA_SG_MESSAGES_HMAC_SECRET`), a telemedicina pela EVA
  (`EVA_TELEMEDICINE_*`, `YATTA_SG_LIVES_HMAC_SECRET`), `STAFF_INVITE_REDIRECT_URL`,
  `HEALTH_CHECK_SECRET`, `PUBLIC_PAYMENT_DEMO_OTP` (só testes) e o Asaas pelo Vault. O script
  recusa o projeto de desenvolvimento da EVA e não aceita o perfil trocado nos projetos de testes
  conhecidos.
- `scripts/supabase-restore-check.sh`: confere o ensaio de restauração, só lendo.
