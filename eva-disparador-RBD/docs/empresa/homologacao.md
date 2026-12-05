# Homologação única da Eva

[← Índice](README.md) · Relacionado: [Bancos de dados](bancos-de-dados.md) · [Tecnologia](tecnologia.md)

Para o dono e para quem opera. Responde: **onde fica a homologação, como montar, como publicar nela, como entrar e o que desligar depois**. Escrito em 22/10/2026. Nada aqui foi aplicado em banco nenhum: cada passo que toca um projeto Supabase, a VPS, o DNS ou um segredo espera o "sim" do dono.

## 1. Resumo em uma página

- **Dois bancos e só.** Produção (`cuzhggjtfamlhdvbzafj`) e homologação. A homologação usa o projeto Supabase **`tvgxoxlpdpwxbndlncdy`** (hoje "mobipedidos-production", vazio, sem uso), renomeado para **"EVA Homologação"**. Não custa nada a mais: o projeto já é pago.
- **Só dados fictícios.** Nenhuma cópia da produção. Os dados vêm de um seed versionado no repositório (`scripts/homolog/`), com CPF/CNPJ válidos mas inventados, nomes "(teste)", e-mails `@eva-homolog.test` e telefones `55 41 9 0000-xxxx`.
- **O seed nunca roda na produção.** Trava dupla pelo project ref: o script recusa a URL da produção e só aceita a da homologação; e o banco precisa ter um marcador `eva-homolog:tvgxoxlpdpwxbndlncdy` no Vault, que só a homologação recebe.
- **Tudo externo desligado ou em teste.** WhatsApp sem chip (aparelho fictício, sem credencial), e-mail só para destinatários de teste, Asaas em sandbox, LSX desligada (endereço `.invalid`), IA com chave de teste e limite baixo. As flags nascem desligadas, como na produção.
- **Endereços propostos:** `crm-homolog.yattatecnologia.com` (Eva) e `paciente-homolog.yattatecnologia.com` (portal do paciente), na mesma VPS, num container separado.
- **Esquema completo do repositório.** A homologação recebe **todas** as migrations do repositório (é um banco vazio, então não tem o problema de divergência da produção). Depois do rebaseline da Fase 0 (`fase0-base-segura.md` §3.7, PR #611), ela é recriada a partir da base nova e fica igual à produção.
- **O seed já foi provado** aplicando as 406 migrations do `main` num Postgres local e rodando o seed duas vezes seguidas (é idempotente), e também com as 131 migrations dos PRs abertos de registro central, cobrança, kit de produto, MobiPedidos e GestorFlow por cima. O CI passa a rodar o seed em todo PR (seção 4.4).

## 2. O que o dono precisa fazer (cliques, na ordem)

| #   | Onde                                      | O quê                                                                                                                                                                                                                                                                                   | Quem |
| --- | ----------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---- |
| 1   | Supabase → projeto `tvgxoxlpdpwxbndlncdy` | Confirmar que está vazio (_Table editor_ sem tabelas, _Authentication_ sem usuários). Renomear para **EVA Homologação** (_Settings → General_).                                                                                                                                         | Dono |
| 2   | Supabase → EVA Homologação                | _Settings → Database_: gerar uma senha nova do banco e guardar no gerenciador de senhas. _Authentication → Sign In / Providers_: **desligar novos cadastros** (_Allow new users to sign up_ = off). _API → Exposed schemas_: incluir `gestor` e `pedidos` quando os PRs deles entrarem. | Dono |
| 3   | Supabase → EVA Homologação → Vault        | Guardar a chave de API do **Asaas sandbox** no **Vault (cofre) do Supabase da homologação**, com o nome `eva_homolog_asaas_sandbox_api_key` (_Integrations → Vault → Add new secret_). Não vai em segredo de Edge Function nem no repositório. Nunca usar a chave da produção.          | Dono |
| 4   | DNS (yattatecnologia.com)                 | Dois registros A para o IP da VPS: `crm-homolog` e `paciente-homolog`.                                                                                                                                                                                                                  | Dono |
| 5   | GitHub → _Settings → Environments_        | Usar o ambiente **`staging`** que já existe (hoje sem nenhum segredo) e renomear a descrição para homologação, ou criar um ambiente `homolog`. Cadastrar nele os segredos da seção 5.2. Recomendo exigir aprovação do dono nesse ambiente.                                              | Dono |
| 6   | Aqui no chat                              | Dizer "sim" para: (a) aplicar as migrations e as Edge Functions na homologação; (b) gravar o marcador e rodar o seed; (c) criar o workflow `deploy-homolog.yml` (seção 5); (d) publicar o container de homologação na VPS. Cada um é um "sim" separado.                                 | Dono |

Nenhum agente consegue fazer os itens 1 a 5: são cliques no painel do Supabase, do Asaas, do DNS e do GitHub.

## 3. Montar a homologação (roteiro técnico, depois do "sim")

Pré-requisitos: Supabase CLI **2.111.0** (a mesma do CI), `psql` 15 ou mais novo e o repositório no `main`. Tudo abaixo roda **fora** da produção. Use sempre `--project-ref tvgxoxlpdpwxbndlncdy` explícito; nunca `supabase link` sem ref.

### 3.1 Schema: todas as migrations do repositório

O banco está vazio, então o histórico de migrations da homologação começa igual ao do repositório. É exatamente o que o CI faz em todo PR (`supabase db reset --local --no-seed` aplica as 406 migrations do zero).

```bash
supabase link --project-ref tvgxoxlpdpwxbndlncdy
```

```bash
supabase db push --linked --include-all --dry-run
```

Conferir que a lista tem todas as migrations do repositório e que o projeto citado é o de homologação. Então:

```bash
supabase db push --linked --include-all
```

Diferença conhecida em relação à produção: a produção tem 148 versões aplicadas por fora do repositório (Fase 0, §3.1). Até o rebaseline, a homologação tem o schema **do repositório**, que é o que os testes do CI provam. Depois do rebaseline, recriar a homologação a partir da base nova (seção 6).

Extensões: as migrations criam `pgmq` e `vector`; o Supabase já traz `pgcrypto`, `uuid-ossp` e o Vault. Não ligar `pg_cron` nem `pg_net` (a produção também não usa).
Atenção (conferido em 22/10): o histórico de migrations do projeto tem **uma** linha sem arquivo no repositório, `20261006191143 remote_schema`, de quando ele era o "mobipedidos-production". Antes do `db push`, confira no painel que o banco não tem tabelas e tire só essa linha do registro (não muda nenhum objeto):

```bash
supabase migration repair --linked --status reverted 20261006191143
```

Outro cuidado (visto na montagem de 22/10): o CLI novo entra com um papel temporário que não tem `extensions` no search_path, e a migration `20260831173000` falha com `function digest(text, unknown) does not exist`. Antes do push, deixe o padrão do banco igual ao do Supabase:

```bash
supabase db query --linked "alter database postgres set search_path to \"$user\", public, extensions;"
```

### 3.2 Edge Functions

Todas as funções do repositório, pelo CLI, com o ref explícito:

```bash
supabase functions deploy --project-ref tvgxoxlpdpwxbndlncdy
```

Segredos das funções na homologação (`supabase secrets set --project-ref tvgxoxlpdpwxbndlncdy ...`), todos com valores de teste:

| Segredo                                                                                            | Valor na homologação                                                                                       |
| -------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| `OUTBOUND_MESSAGES_ENABLED`, `AGENT_REPLIES_ENABLED`                                               | `false`                                                                                                    |
| `UAZAPI_URL`, `UAZAPI_ADMIN_TOKEN`, `EVOLUTION_URL`, `EVOLUTION_API_KEY`                           | não definir (sem chip). Se o dono quiser testar WhatsApp, só um número de teste, nunca o chip da produção. |
| `SALVY_*`, `AQUECEDOR_CANARY_ENABLED`, `AUTOMIND_WARMUP_ENABLED`, `CHIP_PIPELINE_PROVIDER_ENABLED` | não definir / `false`                                                                                      |
| `RESEND_API_KEY`                                                                                   | chave de teste do Resend; `EVA_EMAIL_TEST_RECIPIENTS` só com e-mails da equipe                             |
| `EVA_ASAAS_ENVIRONMENT`                                                                            | `sandbox`                                                                                                  |
| `EVA_ASAAS_WEBHOOK_CONNECTIONS`                                                                    | só a conexão de sandbox (nunca a da produção)                                                              |
| `ASAAS_CHECKOUT_ENABLED`, `EVA_ASAAS_INBOX_WORKER_ENABLED`                                         | `false` até o achado 7.1 ser corrigido                                                                     |
| `EVA_CLINIC_FINANCIAL_SYNC_ENABLED`, `EVA_CLINIC_NATIVE_ENROLLMENT_ENABLED`                        | `false` (LSX desligada; ver 3.4)                                                                           |
| `EVA_PATIENT_*_OTP_DELIVERY_ENABLED`                                                               | `false` (sem WhatsApp)                                                                                     |
| `OPENAI_API_KEY`, `LOVABLE_API_KEY`                                                                | chave de teste com limite de gasto baixo, ou não definir                                                   |
| `EVA_PUBLIC_APP_URL`, `EVA_ALLOWED_ORIGINS`                                                        | `https://crm-homolog.yattatecnologia.com`                                                                  |
| `EVA_CLINIC_PATIENT_ORIGIN`, `EVA_CLINIC_EMERGENCY_RETURN_URL`                                     | `https://paciente-homolog.yattatecnologia.com` (+ `/cliente/saude`)                                        |
| `EVA_CARDAPIO_DIGITAL_ENABLED`, `EVA_PEDIDOS_ORDER_CORE_ENABLED`                                   | `false`                                                                                                    |

Supabase Auth da homologação (_Authentication → URL Configuration_): _Site URL_ `https://crm-homolog.yattatecnologia.com` e _Redirect URLs_ com os dois endereços de homologação. Sem SMTP próprio: o Supabase manda poucos e-mails de teste, o que basta.

### 3.3 Dados fictícios (seed)

Uma vez, gravar o marcador de ambiente (só funciona com a URL da homologação):

```bash
EVA_HOMOLOG_DB_URL="COLE_AQUI_A_CONEXAO_DO_SESSION_POOLER_DA_HOMOLOGACAO" EVA_HOMOLOG_CONFIRMO_MARCAR=sim bash scripts/homolog/seed-homolog.sh --marcar
```

Depois, carregar (ou recarregar) os dados. A senha de teste dos usuários vem do gerenciador de senhas, por variável de ambiente:

```bash
EVA_HOMOLOG_DB_URL="COLE_AQUI_A_CONEXAO_DO_SESSION_POOLER_DA_HOMOLOGACAO" EVA_HOMOLOG_SEED_PASSWORD="SENHA_DE_TESTE" bash scripts/homolog/seed-homolog.sh
```

O seed roda numa transação só: se qualquer parte falhar, nada é gravado. Pode rodar quantas vezes quiser; ele não duplica nada.

### 3.4 Efeitos externos: o que fica desligado e como

| Integração       | Na homologação                                                                                                                                                                                                                                                                                                                                                               |
| ---------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| WhatsApp         | Aparelho fictício `eva-homolog-fake-1`: desconectado, circuito aberto por 100 anos e **sem credencial** (toda tentativa de envio falha). Agente "inactive". Conversas pausadas. Leads com WhatsApp e e-mail "opted_out". As travas de efeito externo (`private.eva_external_effect_controls`) continuam como as migrations deixam: desligadas, sem nenhuma empresa liberada. |
| E-mail           | Resend de teste, só para `EVA_EMAIL_TEST_RECIPIENTS`.                                                                                                                                                                                                                                                                                                                        |
| Asaas            | Conta sandbox. Hoje o código ainda chama a URL da produção (achados 7.1 e 7.5); enquanto isso, checkout e worker ficam desligados por segredo, e os pagamentos do seed são "recibos" fictícios gravados direto.                                                                                                                                                              |
| LSX (clínica)    | `eva_clinic_product_config` com endereço `https://lsx-fake.invalid`, `enabled=false`, `effect_mode=OFF`.                                                                                                                                                                                                                                                                     |
| ERP, Salvy       | Desligados pelas travas das migrations; nenhum segredo definido.                                                                                                                                                                                                                                                                                                             |
| Fila (eva-queue) | Worker da VPS **não** aponta para a homologação. O modo fake já existe (`deploy/env/queue-worker.staging.fake.env.example`, `OUTBOUND_MESSAGES_ENABLED=false`).                                                                                                                                                                                                              |
| IA               | Chave de teste com limite baixo, ou sem chave (o agente já nasce inativo).                                                                                                                                                                                                                                                                                                   |

## 4. O seed (`scripts/homolog/`)

### 4.1 Como é organizado

| Parte                      | O que cria                                                                                                                                                                                                                                                                                                                                                                          | Depende de                            |
| -------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------- |
| `00_trava_e_ajudantes.sql` | A trava no banco (marcador do Vault + ref) e funções temporárias (`pg_temp`) para ids fixos, CPF/CNPJ válidos e usuários de login.                                                                                                                                                                                                                                                  | `main`                                |
| `10_empresas_e_equipe.sql` | Empresa MobiMedical da homologação; 10 usuários (Diretoria do EVA Flow, supervisor, vendedor CLT, vendedor MEI, franqueado, revenda, vendedor da revenda, gestor Celomar, operadora Luto, lojista); equipe da matriz; franquia e revenda como unidades de negócio; telas do v11 ligadas só nessa empresa.                                                                           | `main`                                |
| `20_crm_e_whatsapp.sql`    | Funil MobiMedical com 5 etapas, 27 leads (24 diretos e 3 da revenda, na fila da revenda), aparelho e agente fictícios, 12 conversas com 48 mensagens de histórico.                                                                                                                                                                                                                  | `main`                                |
| `30_mobimedical.sql`       | Os 7 planos aprovados pela Diretoria (EVA Flow) (Individual, Duplo, Familiar, Empresa 1 a 4 vidas); 8 pacientes; compras pelo portal com as RPCs reais (Familiar pago com 2 dependentes, Duplo com PIX em aberto, Individual pago, Empresa 2 vidas paga com colaborador); clientes PF, MEI e empresa no financeiro com faturas pagas, atrasadas e em aberto; um contrato cancelado. | `main`                                |
| `40_registro_central.sql`  | Empresas clientes (Celomar, Luto, 3 restaurantes); instâncias no registro central ligadas em "pilot"; conta Asaas de sandbox em rascunho.                                                                                                                                                                                                                                           | #595, #599, #625 (pula se não houver) |
| `50_mobipedidos.sql`       | Restaurantes nos planos Free/Completo/IA, cardápios e pedidos.                                                                                                                                                                                                                                                                                                                      | #626, #641 (pula se não houver)       |
| `60_gestorflow.sql`        | Celomar (veículos, contratos de financiamento, recebíveis) e Luto (famílias, mensalidades, carência).                                                                                                                                                                                                                                                                               | #636, #643, #644 (pula se não houver) |

Limites conhecidos das partes 50 e 60: os pedidos do MobiPedidos são gravados direto (sem passar pelo checkout, que geraria eventos de cobrança na caixa de saída); no GestorFlow, o resumo e a cópia cifrada de CPF/placa são fictícios, porque o "pepper" e a chave ficam só nas Edge Functions. Por isso a segunda via por CPF e a ativação de telemedicina da Luto não funcionam com esses registros; as telas internas funcionam.

As partes 40 a 60 são opcionais: com o `main` de hoje elas só avisam `PULADO` e saem. Quando o PR correspondente entrar, elas passam a rodar sozinhas, e o CI do próprio PR mostra se o seed continua certo.

Logins de teste (todos com a mesma senha de teste, que fica no gerenciador de senhas):

| Papel                              | E-mail                                      |
| ---------------------------------- | ------------------------------------------- |
| Diretoria do EVA Flow (dono único) | `clevel@eva-homolog.test`                   |
| Supervisor                         | `supervisor@eva-homolog.test`               |
| Vendedor CLT                       | `vendedor.clt@eva-homolog.test`             |
| Vendedor MEI                       | `vendedor.mei@eva-homolog.test`             |
| Franqueado                         | `franquia@eva-homolog.test`                 |
| Revenda                            | `revenda@eva-homolog.test`                  |
| Vendedor da revenda                | `vendedor.revenda@eva-homolog.test`         |
| Gestor Celomar                     | `gestor.celomar@eva-homolog.test`           |
| Operadora Luto                     | `operador.luto@eva-homolog.test`            |
| Lojista MobiPedidos                | `lojista@eva-homolog.test`                  |
| Pacientes                          | `paciente1@` a `paciente8@eva-homolog.test` |

O portal do paciente entra por CPF + código no WhatsApp. Como o WhatsApp fica desligado, o login do paciente ainda não funciona na homologação (achado 7.3); os dados dos pacientes aparecem nas telas do CRM e do financeiro.

### 4.2 Regras de dado fictício

- CPF `900.xxx.xxx-dd` e CNPJ `90.xxx.xxx/0001-dd`, com dígito verificador válido, gerados pelo próprio seed.
- Telefones `55 41 9 0000-xxxx`; e-mails no domínio reservado `.test`.
- Nenhum nome, documento ou telefone copiado da produção.
- A única coisa igual à produção é o **id** da empresa MobiMedical (`8669ed16-…`), porque RPCs e Edge Functions usam esse id fixo. Os dados dentro dela são fictícios.

### 4.3 Como a trava funciona

1. `seed-homolog.sh` recusa qualquer URL que contenha `cuzhggjtfamlhdvbzafj` e, fora do modo `--local`, exige que a URL contenha `tvgxoxlpdpwxbndlncdy`. O modo `--local` só aceita `127.0.0.1` ou `localhost`.
2. A primeira coisa que roda no banco (`00_trava_e_ajudantes.sql`) confere que o Vault tem `eva_environment_marker` com a descrição `eva-homolog:<ref>`. A produção nunca recebe esse marcador. Sem ele, a transação aborta antes de gravar qualquer linha.
3. Trocar a URL por engano não basta para gravar na produção: as duas camadas precisariam falhar juntas.

### 4.4 Seed no CI

O `ci.yml` ganhou um passo depois do pgTAP: grava o marcador no banco local do CI e roda o seed **duas vezes** (prova que é idempotente). Um PR que mude uma tabela usada pelo seed precisa atualizar o seed no mesmo PR. Isso evita a homologação quebrar em silêncio.

### 4.5 Como testar sem Docker

Para quem não tem Docker (como no computador do dono), dá para aplicar as migrations e o seed num Postgres que roda dentro do Node (PGlite), com stubs mínimos do Supabase. Foi assim que o seed foi provado antes do CI. As instruções e os arquivos estão nas notas da sessão de homologação; não fazem parte do repositório.

## 5. Publicar na homologação (proposta de workflow)

Já existe o job `deploy-staging` no `ci.yml`, mas ele **nunca funcionou**: o ambiente `staging` do GitHub não tem nenhum segredo, o executor de migrations dele (`run-pr156-reconciled-migration-release.sh`) foi feito para o histórico da produção e espera ≥ 209 migrations já aplicadas, e ele usa a pasta `/opt/eva/app`, enquanto a VPS usa `/opt/evadisparador/app`. Recomendo **não** reaproveitar esse job e criar um workflow próprio, separado do de produção.

**Criar workflow novo exige o "sim" do dono** (AGENTS.md). Por isso ele vai aqui como proposta; com o "sim", vira PR.

### 5.1 Desenho

`.github/workflows/deploy-homolog.yml`, só `workflow_dispatch`, ambiente `staging` (ou `homolog`) com aprovação do dono:

1. **Trava:** o ref vem fixo no arquivo (`tvgxoxlpdpwxbndlncdy`). Se o segredo do ref for diferente ou for `cuzhggjtfamlhdvbzafj`, o job para antes de qualquer comando.
2. **Banco:** `supabase db push --linked --include-all` na homologação (banco limpo, sem o executor de reconciliação da produção).
3. **Edge Functions:** `supabase functions deploy --project-ref <homolog>` de todas as funções do SHA.
4. **Seed (opcional, entrada `recarregar_seed`):** `scripts/homolog/seed-homolog.sh`.
5. **Web:** bundle git do SHA enviado por SSH (mesma chave, usuário e `HostKeyAlias=eva-production` da produção) para `/opt/evadisparador/homolog/source`, `git worktree` em `/opt/evadisparador/homolog/releases/<sha>`, `docker build` com `VITE_SUPABASE_URL`/`VITE_SUPABASE_PUBLISHABLE_KEY` da homologação, imagem `eva-web-homolog:<sha>`, container `eva-homolog-<sha12>` na rede do Traefik.
   - **Label diferente da produção:** `com.yatta.eva.role=homolog-web`. Os scripts de produção procuram `com.yatta.eva.role=web`; o container de homologação não pode ter esse label.
   - `runtime.env` próprio em `/opt/evadisparador/homolog/runtime.env` (modelo: `deploy/env/runtime.homolog.env.example`, com `OUTBOUND_MESSAGES_ENABLED=false` e `MCP_ENABLED=false`).
   - Rota Traefik num arquivo próprio (`traefik-eva-homolog.yml`) para `crm-homolog` e `paciente-homolog`, sem tocar no arquivo da produção.
6. **Verificação:** `https://crm-homolog.yattatecnologia.com/readyz` responde com o SHA publicado.

Nada desse workflow roda sozinho: nem em push, nem em agenda. O scheduler e o worker da fila **não** sobem na homologação até o dono pedir.

### 5.2 Segredos do ambiente de homologação no GitHub

| Segredo                                                                                               | Para quê                                                                |
| ----------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------- |
| `SUPABASE_HOMOLOG_PROJECT_REF`                                                                        | `tvgxoxlpdpwxbndlncdy` (conferido contra o valor fixo do workflow)      |
| `SUPABASE_HOMOLOG_DB_PASSWORD`                                                                        | senha do banco de homologação (item 2 da seção 2)                       |
| `SUPABASE_HOMOLOG_DB_URL`                                                                             | conexão do _Session pooler_ da homologação, para o seed                 |
| `EVA_HOMOLOG_SEED_PASSWORD`                                                                           | senha de teste dos usuários do seed                                     |
| `EVA_HOMOLOG_VITE_SUPABASE_URL` e `EVA_HOMOLOG_VITE_SUPABASE_PUBLISHABLE_KEY`                         | URL e chave pública da homologação (vão para o navegador)               |
| `VPS_HOST`, `VPS_PORT`, `VPS_DEPLOY_KEY`, `VPS_DEPLOY_KEY_PASSPHRASE` (se existir), `VPS_KNOWN_HOSTS` | os mesmos da produção (mesma máquina); o usuário SSH é fixo no workflow |

### 5.3 Ligar `publicar_web=true` (o que o dono faz)

1. **GitHub → Settings → Environments → staging:** copiar do ambiente `production` os segredos `VPS_HOST`, `VPS_PORT`, `VPS_DEPLOY_KEY`, `VPS_DEPLOY_KEY_PASSPHRASE` (se existir) e `VPS_KNOWN_HOSTS`, com os mesmos valores.
2. **VPS (`ssh eva-vps`):** criar o runtime da homologação a partir do modelo e preencher as chaves do projeto `tvgxoxlpdpwxbndlncdy` (Supabase → Project Settings → API):
   ```bash
   install -d -m 700 /opt/evadisparador/homolog
   install -m 600 /dev/null /opt/evadisparador/homolog/runtime.env
   # colar o conteúdo de deploy/env/runtime.homolog.env.example e trocar os replace-with-…
   ```
3. **DNS:** registros A `crm-homolog` e `paciente-homolog` → IP da VPS (seção 2, item 4). Sem eles o Let's Encrypt não emite o certificado e a verificação final falha.
4. **Rota Traefik:** nada a fazer à mão. O `scripts/deploy-homolog-vps.sh` gera `eva-homolog.yml` a partir de `deploy/traefik-eva-homolog.yml` e instala em `/etc/easypanel/traefik/config` com `sudo -n` (o mesmo sudo sem senha que a rota da produção já usa). Antes do build, o script confere rede Docker, diretório do Traefik, sudo e o `runtime.env`, e para com a mensagem do que falta.
5. Rodar `deploy-homolog` com o SHA e `publicar_web=true`. Fim: `https://crm-homolog.yattatecnologia.com/readyz` com `X-Eva-Release` igual ao SHA.

**Atenção:** o `SUPABASE_ACCESS_TOKEN` do Supabase vale para a conta toda, inclusive a produção. Por isso a trava do passo 1 é obrigatória, e o workflow nunca deve aceitar o ref como entrada livre.

## 6. Rotina

- **Recarregar dados:** rodar o seed de novo (seção 3.3). Ele completa o que falta e não duplica.
- **Zerar de verdade (semanal ou quando precisar):** `supabase db reset --linked` **no projeto de homologação** apaga tudo e reaplica as migrations; depois gravar o marcador e rodar o seed. Prefira o `deploy-homolog` com `aplicar_migrations`, `recriar_banco` e `recarregar_seed` ligados: ele faz os três passos com o ref fixo. É obrigatório quando o repositório ganha versões mais antigas que a última aplicada (o modo incremental recusa). À mão, conferir o ref antes de apertar Enter: esse comando na produção apagaria tudo.
- **Depois do rebaseline (Fase 0 §3.7):** zerar a homologação e aplicar a base nova. A partir daí homologação e produção têm o mesmo schema.
- **Cada PR com migration:** depois do merge, publicar na homologação primeiro. Só então pensar em produção.

## 7. Achados que travam parte da homologação

Encontrados ao montar o seed. Nenhum afeta a produção de hoje; afetam o que dá para testar na homologação. Cada um vira um PR pequeno com revisão humana (são áreas sensíveis).

### 7.1 Asaas: URL da produção fixa no código

`asaas-nominal-pix`, `asaas-balance-read`, `asaas-connection-check`, `_shared/finance-sale-checkout.ts`, `_shared/finance-contract-provider.ts` e `_shared/finance-patient-subscription.ts` chamam `https://api.asaas.com/v3` direto. Com a chave de sandbox, as chamadas vão para a produção do Asaas e falham (seguro, mas inútil para testar). Além disso, o banco só aceita link de pagamento `https://asaas.com/...` ou `https://www.asaas.com/...` (`eva_patient_plan_checkout_command`), e o link do sandbox é `sandbox.asaas.com`. **Correção proposta:** escolher a URL pela variável `EVA_ASAAS_ENVIRONMENT` (que já existe para o webhook) e aceitar o host do sandbox no banco só quando o ambiente for sandbox. Área financeira: revisão humana.

### 7.2 Portal do paciente: endereço fixo

**Resolvido:** o host vem de `EVA_PATIENT_HOST` (lido no container); o `runtime.env` da homologação usa `paciente-homolog.yattatecnologia.com`. Histórico: `src/lib/patient-host.ts`, `src/lib/patient-auth-server.ts`, `src/lib/patient-clinic-return.ts` e textos do vendedor usam `paciente.yattatecnologia.com` fixo, inclusive na checagem de host do login. Em `paciente-homolog.` o portal não abre. **Correção proposta:** ler o host de uma variável de ambiente do servidor, com `paciente.yattatecnologia.com` como padrão. Área de login: revisão humana.

### 7.3 Login do paciente sem WhatsApp

O primeiro acesso do paciente é por código no WhatsApp. Sem chip na homologação, não há como entrar. **Opções:** um número de teste dedicado da equipe, ou um "código de teste" aceito só quando o banco tem o marcador de homologação. A segunda é mais simples, mas mexe no login: precisa de revisão humana e de teste negativo provando que não funciona sem o marcador.

### 7.4 `eva_finance_contract_items` não aceita insert no schema do repositório

O gatilho `private.eva_finance_validate_contract_scope` (migration `20260801010000`) cita `new.beneficiary_user_id` numa condição que o Postgres planeja para qualquer tabela; em `eva_finance_contract_items` essa coluna não existe e todo insert falha com `record "new" has no field "beneficiary_user_id"`. Nenhum teste do CI insere nessa tabela. Pode ser que a produção tenha uma versão corrigida entre as 148 migrations que não estão no repositório; a reconciliação da Fase 0 vai dizer. Por isso o seed não cria itens de contrato. **Correção proposta:** separar a checagem por tabela (`if tg_table_name = ... then` aninhado) numa migration compensatória, com teste pgTAP.

### 7.5 Chave do Asaas: a função que lê o cofre só existe na produção

As Edge Functions do Asaas pegam a chave pela RPC `eva_finance_asaas_runtime_secret`, que lê o Vault. Essa função **não está em nenhuma migration do repositório**: é uma das versões aplicadas só na produção (Fase 0, §3.1). Na homologação, montada a partir do repositório, ela não existe, e o checkout do Asaas falha mesmo com a chave no cofre. O caminho novo do registro de cobrança (#625, já no `main`) tem `eva_billing_account_runtime_secret`, que lê `vault.decrypted_secrets` pelo nome guardado em `private.eva_billing_accounts.api_key_vault_name`; o seed já cria a conta sandbox apontando para `eva_homolog_asaas_sandbox_api_key`. **Correção proposta:** trazer `eva_finance_asaas_runtime_secret` para o repositório (vem junto com o rebaseline) ou trocar as Edge Functions para a RPC do registro de cobrança.

### 7.6 Ambiente `staging` do GitHub vazio

Ver seção 5: o job `deploy-staging` do `ci.yml` não tem segredos, usa o executor da produção e a pasta errada. Proposta: substituí-lo pelo `deploy-homolog.yml` e remover o job antigo no mesmo PR.

## 8. Bancos a desativar depois

Regra para todos: **pausar → esperar 30 dias → apagar com backup cifrado guardado fora da VPS**. Só o dono aperta os botões. Antes de pausar, exportar (`supabase db dump` do schema e dos dados) e guardar cifrado, como em `fase0-base-segura.md` §1.5 (PR #611).

| Banco                                                     | Ref / onde                                                                                                                                                                                         | Quando pausar                                                                                                                       | Quando apagar                           | Observação                                                                                         |
| --------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------- | -------------------------------------------------------------------------------------------------- |
| FreeMobi                                                  | `dxjdkzkxogwycvsicigm`                                                                                                                                                                             | **Já** (29 tabelas vazias, sem login)                                                                                               | 30 dias depois da pausa                 | O schema de restaurantes foi substituído pelo MobiPedidos no banco da Eva (#641).                  |
| EVA Flow                                                  | `roubjeptwytkdxzgvbfh`                                                                                                                                                                             | Quando a parte 60 do seed (GestorFlow) rodar na homologação, ou seja, depois do merge de #636/#643 e da publicação na homologação   | 30 dias depois da pausa                 | Era o teste do Super Gestor/Celomar. O `.env.celomar-test` do Super Gestor deixa de valer.         |
| Cruzeiro Life Testes                                      | `flonmjawybokphaljegm`                                                                                                                                                                             | Junto com o EVA Flow                                                                                                                | 30 dias depois da pausa                 | Não foi lido (acesso bloqueado em 18/10). Exportar antes de pausar.                                |
| Cruzeiro Life                                             | `vfdiolmmqsaifqosfmmj`                                                                                                                                                                             | Depois que a Luto homologar na homologação única (parte 60 com #644) e o dono confirmar com o cliente                               | 30 dias depois da pausa                 | Tem 2 logins e poucos registros. Pode ter dado de teste com nome real: backup cifrado obrigatório. |
| `mobipedidos-production`                                  | `tvgxoxlpdpwxbndlncdy`                                                                                                                                                                             | **Não desativar**: vira a EVA Homologação                                                                                           | —                                       | —                                                                                                  |
| Pilhas Supabase locais da VPS                             | `supabase_*_yatta-flow-platform`, `supabase_*_mobipedidos-launch-20261004` (+ Postgres solto), `supabase_*_freemobi-platform`, `supabase_*_eva-revendas-local-20261004`, `gestor-clinica-postgres` | **Já**, depois de fechar as portas (Fase 0 §1.3) e conferir zero conexões em 7 dias ([bancos-de-dados.md §4.3](bancos-de-dados.md)) | 30 dias depois do `docker stop`         | `docker stop` sem `rm`; arquivar volumes em `/opt/backups/`; copiar para fora da VPS.              |
| Volumes órfãos `supabase_db_cuzhggjtfamlhdvbzafj` e afins | VPS                                                                                                                                                                                                | Arquivar cifrado já                                                                                                                 | Com o dono, depois do arquivo conferido | Podem ter cópia de dados da produção.                                                              |

Economia esperada: cerca de US$ 40 a 50 por mês nos projetos Supabase (três projetos de teste a menos), mais memória e disco livres na VPS.
