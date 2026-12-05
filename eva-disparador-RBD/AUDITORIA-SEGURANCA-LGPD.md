# Auditoria de segurança e privacidade (LGPD): Eva e Portal do Paciente

- **Data:** 18/out/2026
- **Objetivo:** saber se a Eva aguenta 60 mil clientes de saúde e contratos com prefeituras.
- **Como foi feito:**
  - Leitura do código inteiro: BFF, 109 Edge Functions, worker e configurações de deploy.
  - Leitura do Supabase de produção, só do catálogo, sem dados de clientes.
  - Testes de fora contra os endereços públicos: portas, TLS e cabeçalhos.
  - `pnpm audit` e `bun audit` nas dependências.
- **O que NÃO foi feito:**
  - Nada foi gravado em produção.
  - Nenhuma configuração foi alterada e nenhum segredo foi trocado.
  - Não entrei no servidor: o acesso SSH de leitura foi bloqueado pelas permissões desta sessão.
  - A leitura do banco de produção também foi bloqueada no meio do trabalho. O que não deu para confirmar está marcado como **"não verificado"**.

---

## 1. Resumo para o Ederson

**Veredito:** não achei nenhum buraco que hoje entregue dados de pacientes a um estranho da internet. O portal do paciente é a parte mais bem construída do sistema.

Antes de escalar para 60 mil clientes e prefeituras, porém, há **6 itens de nível Alto** para resolver:

- 2 eu já corrigi em PR, aguardando revisão.
- 4 dependem de você: configuração e contratos, que eu não posso nem devo mexer.

| #   | Nível                     | Assunto                                                                                                                                                                              | Quem resolve                                       | Situação                 |
| --- | ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------- | ------------------------ |
| A1  | **Alto**                  | Proteção contra senhas vazadas desligada; a senha da equipe pode ter só 6 caracteres; a equipe não tem verificação em duas etapas                                                    | Você (painel Supabase)                             | Instrução na seção 6.1   |
| A2  | **Alto**                  | Os limites de tentativa do portal do paciente provavelmente estão num "balde" único para todo mundo. Um atacante, ou só o volume normal, pode bloquear o login de todos os pacientes | Você + sessão principal (configuração do servidor) | Instrução na seção 6.3   |
| A3  | **Alto**                  | Relatório de agente vazava conversas de outra franquia (`advanced-agent-report`)                                                                                                     | Eu                                                 | **Corrigido no PR #509** |
| A4  | **Alto**                  | O visitante anônimo tem permissão total (inclusive apagar) em 100 tabelas; só o RLS segura                                                                                           | Eu                                                 | **Corrigido no PR #528** |
| A5  | **Alto (não verificado)** | Funções antigas removidas do código podem continuar publicadas. Uma delas (`bridge-sync-user`) cria administradores                                                                  | Você (1 comando)                                   | Instrução na seção 6.4   |
| A6  | **Alto (não verificado)** | Não consegui confirmar backup diário, nem recuperação ponto a ponto (PITR), nem teste de restauração do banco                                                                        | Você (painel Supabase)                             | Instrução na seção 6.2   |

Não achei nenhum item **Crítico** confirmado. O A5 vira Crítico se a função ainda estiver publicada **e** a chave dela tiver vazado.

---

## 2. Achados por nível

Para cada item: o que é, o risco em português claro e a correção.

### ALTO

**A1. Senhas da equipe fracas e sem segunda etapa**

- **O que é:** o alerta oficial do Supabase confirma que a "proteção contra senhas vazadas" está desligada. O login da equipe (`eva-auth-login`) aceita senhas de 6 caracteres. Não existe verificação em duas etapas (MFA) para administrador ou C-Level.
- **Risco:** quem tem acesso de administrador vê dados de todas as franquias. Uma senha fraca ou reaproveitada de outro site é a porta mais fácil de abrir.
- **Correção:** seção 6.1. Senha mínima de 12 caracteres, proteção contra vazadas ligada e MFA para administradores (o MFA vira um PR de código depois).

**A2. Limites de tentativa do paciente num "balde" único**

- **O que é:**
  - Para limitar tentativas por endereço (IP), o BFF precisa saber qual cabeçalho traz o IP real do paciente (`EVA_PATIENT_AUTH_TRUSTED_IP_HEADER`). A variável não aparece no modelo de ambiente de produção nem no deploy, então provavelmente está vazia.
  - Sem ela, todos os pacientes contam como o mesmo IP "desconhecido". Os limites no banco viram limites **globais**: cadastro 10/hora, código por WhatsApp 20/hora, falhas de PIN 300/hora.
- **Risco:** um único robô, ou o volume normal de um dia com milhares de pacientes, trava cadastro e login de **todo mundo**. Se alguém configurar a variável sem ajustar o servidor, o problema inverte: o IP passa a poder ser falsificado e o limite por IP deixa de valer.
- **Correção:** seção 6.3. É configuração do servidor, junto com a sessão principal. **Este item é obrigatório antes de abrir para prefeituras.**

**A3. Relatório de agente de outra franquia (CORRIGIDO no PR #509)**

- **O que é:** a função `advanced-agent-report` aceitava qualquer id de agente e montava o relatório com a chave mestra do banco. O relatório traz até 500 conversas e trechos das mensagens, que também vão para uma IA externa. A função não conferia se o agente era de quem pediu.
- **Risco:** um vendedor de uma franquia que conseguisse o id de um agente de outra (o simulador público expõe esse id) lia as conversas dos clientes dela.
- **Correção:** o agente agora é lido com a sessão de quem chama, e o RLS decide se ele pode vê-lo.

**A4. Anônimo com permissão total em 100 tabelas (CORRIGIDO no PR #528)**

- **O que é:** conferi em produção que o visitante sem login tem permissão de ler e apagar em 100 tabelas do `public`. Hoje o RLS (a "fechadura de dentro") segura tudo: as 206 tabelas do `public` têm RLS ligado e nenhuma regra libera nada ao anônimo.
- **Risco:** basta uma tabela nova esquecer o RLS para ela nascer aberta à internet.
- **Correção:** o PR #528 (que substitui o #471) tira essas permissões e impede que tabelas novas nasçam abertas. O mesmo PR também corrige:
  - lentidão das regras de segurança com volume;
  - o campo `plan`, que o próprio usuário conseguia editar;
  - a versão antiga de "acessar conta" sem checar a empresa;
  - 31 índices que faltavam.

**A5. Funções antigas talvez ainda publicadas (NÃO VERIFICADO)**

- **O que é:** quatro funções foram removidas do código, mas a regra da casa proíbe apagar funções remotas, então podem continuar no ar:
  - `bridge-sync-user`
  - `cpf-password-login`
  - `cofre-workspace`
  - `infrastructure-readiness`
- **Risco:** a `bridge-sync-user` cria usuários, troca a senha de qualquer um e dá papel de administrador para quem tiver uma chave fixa.
- **Correção:** seção 6.4. Confirmar com um comando de leitura. Se estiver no ar, publicar uma "lápide" (resposta 410) pelo repositório e aposentar a chave.

**A6. Backup e restauração não confirmados (NÃO VERIFICADO)**

- **O que é:** não tive acesso à tela de backups. O banco não tem `pg_cron`, então nenhuma rotina interna roda dentro dele.
- **Risco:** para dados de saúde, perder um dia de dados ou não conseguir restaurar é incidente reportável à ANPD. Prefeituras vão pedir comprovação.
- **Correção:** seção 6.2. Confirmar o backup diário, ligar o PITR e fazer **um teste de restauração** documentado.

### MÉDIO

| #   | Assunto                                                                                                                                                                     | Risco em português claro                                                                                                                           | Situação                                                                                                                |
| --- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| M1  | O login da equipe usava o IP que o próprio atacante informa (`X-Forwarded-For`)                                                                                             | Trocando o valor a cada tentativa, as tentativas de senha eram ilimitadas                                                                          | **Corrigido no PR #509**: usa o IP da borda e um limite por conta (30 falhas em 15 min)                                 |
| M2  | Qualquer sessão logada listava todas as instâncias de WhatsApp de todas as franquias, com o número do dono                                                                  | Vazamento de dados entre franquias                                                                                                                 | **Corrigido no PR #509**: só o Super Admin                                                                              |
| M3  | Qualquer sessão logada cria instâncias no provedor (`device-create-instance`), e a empresa é opcional                                                                       | Esgotar a cota de instâncias de todas as franquias                                                                                                 | **Corrigido no PR #518**: operação obrigatória e da própria pessoa, 10 por hora                                         |
| M4  | `/auth/portal-session`: a Eva cria sessão para qualquer e-mail que o Portal Yatta devolver, sem checar perfil ativo, papel ou empresa, e sem limite de tentativas           | Se o Portal central ou a chave `CENTRAL_API_KEY` vazar, qualquer conta da Eva pode ser tomada, incluindo administradores                           | Em aberto: revisão humana (área de login)                                                                               |
| M5  | CSP permite script embutido (`unsafe-inline`), libera qualquer projeto `*.supabase.co` e um gateway Lovable que o código não usa; a sessão da equipe fica no `localStorage` | Uma falha de XSS rouba a sessão da equipe                                                                                                          | Em aberto: o CSP de produção vem da configuração do servidor, não do repositório (seção 6.5)                            |
| M6  | PIN de 4 dígitos + CPF entra de qualquer navegador (até 10 erros por CPF em 24 h)                                                                                           | CPFs vazam muito no Brasil. Testando poucos PINs em muitos CPFs, dá para tomar algumas contas por dia; quem sabe um CPF também bloqueia o paciente | Em aberto: decisão de produto (exigir código do WhatsApp em aparelho novo, ou PIN de 6 dígitos)                         |
| M7  | `/mcp` responde na internet (401) no CRM, embora o Caddyfile do repositório o bloqueie                                                                                      | Mais superfície de ataque; o servidor de produção não usa o trecho de segurança do repositório                                                     | Em aberto: servidor (seção 6.5)                                                                                         |
| M8  | 81 de 205 tabelas do schema `private` sem RLS (RH, folha, chaves de API, comissões)                                                                                         | Hoje inalcançáveis (o navegador não tem acesso ao `private`); falta a "segunda trava"                                                              | Próximo PR de migration, depois do #471                                                                                 |
| M9  | **LGPD:** o banco tem o pedido do titular (`privacy_subject_requests`) e a limpeza por prazo (`run_data_retention`), mas nada no sistema chama esses recursos               | O direito de acesso e exclusão só funciona por e-mail manual, e os prazos de guarda não são aplicados automaticamente                              | Em aberto: seção 4                                                                                                      |
| M10 | Conversas de WhatsApp (que podem ter dado de saúde) vão para uma IA externa (Lovable/Google) no relatório de agente                                                         | Operador e transferência internacional que não constam na Política de Privacidade                                                                  | Em aberto: decisão sua (seção 4)                                                                                        |
| M11 | Algumas funções conferem o login por conta própria e pulam a checagem de "perfil ativo": `admin-create-user`, `device-register` e outras                                    | Um administrador desativado continua criando usuários até o token expirar                                                                          | **Corrigido no PR #518** para `admin-create-user` e `device-create-instance`; as demais ficam para depois do lançamento |
| M12 | `uazapi-webhook` pode registrar no log o token da instância e o telefone conectado (não verificado)                                                                         | Segredo e telefone no log                                                                                                                          | **Corrigido no PR #516**: o log só diz se a instância veio identificada                                                 |
| M13 | SSH (porta 22) aberto para a internet inteira                                                                                                                               | Alvo constante de robôs; seguro só se o login por senha estiver desligado                                                                          | Seção 6.5                                                                                                               |

### BAIXO

- O CORS das funções aceita `localhost` também em produção.
- O token do webhook da UAZAPI vai no endereço (query string), não num cabeçalho.
- `asaas-payment-inbox-worker` compara o segredo com `===` em vez de comparação em tempo constante.
- O login da equipe responde "Acesso suspenso" antes de checar a senha, o que revela se o CPF existe. O tempo de resposta de `/otp/request` também revela se o CPF tem cadastro.
- O HSTS de produção está sem `preload` e com 1 ano; o Caddyfile do repositório prevê 2 anos com `preload`.
- O PIN do primeiro acesso não barra PINs triviais (`1234`).
- O BFF público do paciente usa a chave mestra como reserva, e roda no mesmo container do CRM.
- Dependências: nenhuma vulnerabilidade Alta ou Crítica no que roda em produção. Há 20 moderadas, de baixo alcance (`react-router-dom`, `dompurify` via `jspdf`, `hono` via MCP), e `bun.lock` e `pnpm-lock.yaml` divergem.
- Erros completos vão para o log em 3 pontos do servidor. Não achei CPF nem telefone nesses logs.

---

## 3. O que está bem feito (confirmado)

**Banco de produção (lido no catálogo)**

- As 206 tabelas do `public` têm RLS ligado.
- Nenhuma regra libera dados ao anônimo. O anônimo só executa 4 funções inofensivas: o gancho da API, o portão de sessão do paciente e dois gatilhos.
- O schema `private`, onde ficam os dados de paciente, é inacessível ao navegador.
- Nenhuma função "poderosa" (SECURITY DEFINER) está sem `search_path` fixo.
- Nenhuma view ignora o RLS.

**Dados de paciente**

- No `private`, o CPF fica quase sempre só como resumo criptográfico (hash).
- O código do WhatsApp, o PIN e o IP também são guardados só como resumo.
- Exceções em texto puro, todas protegidas por RLS: `eva_identity_profiles.cpf_digits`/`phone`/`email` (o próprio usuário, ou a equipe da plataforma), `eva_sales_proposals.holder_cpf_digits` (`private`), `eva_finance_customers` (só financeiro/C-Level) e `eva_auth_identities.cpf_digits`.
- O banco (Supabase/AWS) é cifrado em disco.

**Isolamento entre franquias**

- `crm_leads`, `conversations`, `messages` e mais 11 tabelas têm uma "trava" restritiva por empresa.
- As telas e funções conferem a empresa contra o contexto do usuário.

**Portal do paciente**

- Os tokens ficam lacrados no servidor (AES-GCM), presos ao aparelho, e nunca chegam ao navegador.
- O `/proxy` só aceita uma lista fechada de 26 RPCs e 4 funções.
- Proteção contra CSRF: Origin e `Sec-Fetch-Site` exatos, e cookies `__Host-` HttpOnly, Secure e SameSite=Strict.
- As respostas não revelam se a conta existe, e o banco limita as tentativas de código.

**Webhooks**

- Asaas: token comparado em tempo constante.
- UAZAPI/Evolution: token de 32 bytes por aparelho.
- Salvy/Resend: assinatura Svix.
- LSX, CRM e ERP: HMAC com horário.
- Nenhum webhook aceita escrita sem autenticação.

**Outros**

- Não há SSRF: nenhuma função busca um endereço vindo do usuário.
- Nenhuma credencial real no repositório nem no histórico (4.753 commits). As 7 entradas do `.gitleaksignore` são falsos positivos.
- Os containers rodam somente-leitura, sem root e sem privilégios.
- Infra vista de fora:
  - Só as portas 22, 80 e 443 respondem.
  - TLS 1.3 com certificado Let's Encrypt; TLS antigo é recusado; HTTP redireciona para HTTPS.
  - Cabeçalhos presentes: HSTS, `X-Frame-Options DENY`, `nosniff`, `Referrer-Policy`, `Permissions-Policy` e CSP.

---

## 4. LGPD

| Tema                                                            | Situação                                                                                                                                                                               | O que falta                                                                                                                                                                                                                                                                                                                               |
| --------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Registro de consentimento / aceite                              | **Bom.** O aceite da Política fica num registro que não pode ser alterado nem apagado (`private.eva_patient_privacy_acceptances`), com versão, hash do texto, navegador e resumo do IP | Nada no portal. Para leads de WhatsApp, documentar a base legal das campanhas: opt-in, ou legítimo interesse com "SAIR" (o "SAIR" já existe)                                                                                                                                                                                              |
| Direitos do titular (acesso, correção, exclusão, portabilidade) | **Parcial.** A Política lista os direitos e o canal (seção 9). O banco tem a fila de pedidos e a exportação por telefone, mas nenhuma tela ou rotina usa isso                          | 1) Registrar cada pedido por e-mail na fila existente, com prazo de 15 dias (art. 19). 2) Uma tela simples para a equipe jurídica: "pedido recebido → dados exportados/eliminados → resposta". 3) Agendar `run_data_retention` (hoje nada roda)                                                                                           |
| Encarregado (DPO)                                               | **Bom.** Nome e `juridico@mobimedical.com.br` na Política (seção 11)                                                                                                                   | Publicar também no site institucional (art. 41, §1º)                                                                                                                                                                                                                                                                                      |
| Transferência internacional                                     | **Bom no texto.** A seção 6 cita a Contabo (UE) e o art. 33                                                                                                                            | 1) Ter o contrato com a Contabo com cláusulas de proteção de dados (o DPA da Contabo segue o GDPR; a UE ainda não tem adequação reconhecida pela ANPD, então valem as cláusulas-padrão da Res. CD/ANPD 19/2024). 2) **Incluir a Lovable/Google (IA)** como operador e destino internacional, ou parar de mandar conversas para a IA (M10) |
| Prazos de guarda                                                | Na Política: prontuário 20 anos, fiscal e acesso. A rotina de limpeza existe, mas não está agendada                                                                                    | Agendar a rotina e definir o prazo das conversas de WhatsApp e dos leads                                                                                                                                                                                                                                                                  |
| Incidentes                                                      | Sem plano escrito                                                                                                                                                                      | Plano de 1 página: quem decide, prazo de 3 dias úteis para ANPD e titulares (Res. CD/ANPD 15/2024), contatos dos operadores                                                                                                                                                                                                               |
| Prefeituras                                                     | —                                                                                                                                                                                      | Vão pedir: RIPD (relatório de impacto) do portal, contrato de operador (DPA), comprovação de backup/restauração (A6) e de MFA (A1). Recomendo preparar o RIPD antes da primeira licitação                                                                                                                                                 |

---

## 5. PRs desta auditoria (nenhum com merge ou deploy)

| PR   | O que faz                                                                                                                                                                                                                                                                                                                                                               | Release                                                                    | Migrations                                              |
| ---- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------- | ------------------------------------------------------- |
| #528 | Substitui o #471, com o mesmo conteúdo num único commit (o histórico do #471 tinha um falso positivo do gitleaks). Permissões do anônimo, regras RLS mais rápidas, `plan` só pelo servidor, conta legada fechada, índices. **Nesta auditoria:** CI corrigido (pgTAP) e acrescentada a permissão para os 2 auxiliares de RLS que o usuário logado não conseguia executar | `eva_hardening_supabase_20261020` (só migrations)                          | 20261020100000 (`eva_hardening_grants`), 100100, 100200 |
| #509 | A3, M1 e M2: relatório de agente, lista de instâncias, IP do login                                                                                                                                                                                                                                                                                                      | `eva_seguranca_edge_authz_20261020` (só Edge Functions)                    | nenhuma                                                 |
| #516 | M12: log do webhook UAZAPI sem token e telefone                                                                                                                                                                                                                                                                                                                         | `eva_seguranca_logs_uazapi_20261020` (só a Edge Function `uazapi-webhook`) | nenhuma                                                 |
| #518 | M3 e M11: verificações de login comuns em `admin-create-user` e `device-create-instance`; operação obrigatória e limite por hora                                                                                                                                                                                                                                        | `eva_seguranca_checagens_login_20261020` (só Edge Functions)               | nenhuma                                                 |
| #512 | Este relatório                                                                                                                                                                                                                                                                                                                                                          | —                                                                          | nenhuma                                                 |

Ordem de deploy sugerida, só com o seu OK:

1. #509, #518 e #516 (Edge Functions, uma release por vez). Depois de cada uma: login de vendedor e de admin e uma mensagem de teste no chip do piloto.
2. #528: preview → apply → teste de fumaça (login do vendedor, funil, mensagem, portal do paciente).

O #526 (escopo `eva_edge_baseline_20261019`, de outra sessão) também empacota `admin-create-user`, `evolution-list-instances` e `uazapi-list-instances`. Por isso entra depois do #509 e do #518, já sem essas 3 funções. Os PRs de Edge mexem nas mesmas linhas do workflow de deploy. Depois do merge do primeiro, os outros vão pedir atualização com a main; o conflito é só somar as linhas dos dois lados.

---

## 6. Instruções exatas para você (o que eu não posso fazer)

### 6.1 Senhas da equipe (A1)

1. Painel Supabase → projeto `cuzhggjtfamlhdvbzafj` → **Authentication → Sign In / Providers → Email → Password security**.
2. Ligue **"Prevent use of leaked passwords"** e ponha **tamanho mínimo 12**. Pode exigir o plano Pro.
3. Na mesma área (**Authentication → Rate limits**), anote os valores atuais e me mande. Não consegui ler daqui.
4. Em **Phone/SMS OTP**, confira a validade do código: recomendado **5 minutos ou menos**. Em **Sessions**, recomendado limitar a sessão da equipe a 12–24 h.

### 6.2 Backup e restauração (A6)

1. Painel → **Database → Backups**. Confirme que há backups diários dos últimos 7 dias.
2. Ligue o **Point-in-Time Recovery** (add-on; exige o plano Pro + compute pequeno ou maior).
3. Faça um **teste de restauração** num projeto novo ou numa branch. Anote data, tempo levado e quem fez: prefeituras pedem essa prova.

### 6.3 IP real do paciente (A2), junto com a sessão principal

Hoje a resposta do site mostra `Server: Caddy` com os cabeçalhos da Traefik, então o caminho é **internet → Caddy → Traefik → app**. Quem mexer no servidor precisa:

1. No Caddy, no bloco `paciente.yattatecnologia.com` (e no do CRM), dentro do `reverse_proxy`: `header_up X-Real-IP {remote_host}`.
2. Na Traefik, confiar no cabeçalho só quando vier do Caddy: `entryPoints.<nome>.forwardedHeaders.trustedIPs = [<IP interno do Caddy>]`. Sem isso, a Traefik troca o IP pelo do Caddy.
3. No ambiente de produção do app: `EVA_PATIENT_AUTH_TRUSTED_IP_HEADER=x-real-ip`. Faça isso pelo fluxo de deploy com `mutate_runtime_environment`, nunca editando o arquivo à mão.
4. Validação: dois celulares em redes diferentes erram o PIN; um não pode bloquear o outro.

### 6.4 Funções antigas (A5)

1. No seu computador, rode:
   ```
   supabase functions list --project-ref cuzhggjtfamlhdvbzafj
   ```
2. Se aparecer `bridge-sync-user`, `cpf-password-login`, `cofre-workspace` ou `infrastructure-readiness`: **não apague pelo painel**. Me avise ou avise a sessão principal, que publica uma "lápide" (resposta 410) pelo repositório.
3. Se `bridge-sync-user` estiver no ar, aposente também a chave dela (remova o segredo `BRIDGE_*` correspondente).

### 6.5 Servidor (M7, M13)

1. Confirme no servidor: `sudo sshd -T | grep -Ei 'passwordauthentication|permitrootlogin'`. O esperado é `passwordauthentication no` e `permitrootlogin no` ou `prohibit-password`.
2. Se possível, limite a porta 22 no nftables aos IPs da equipe.
3. Faça o Caddy de produção importar o trecho `(security)` do `deploy/Caddyfile`, que bloqueia `/mcp` e põe HSTS com `preload`.
4. CSP de produção (M5): ele vem da configuração do servidor (o texto não bate com nenhum arquivo do repositório). No `connect-src`, tire `https://ai.gateway.lovable.dev` e troque `https://*.supabase.co wss://*.supabase.co` por `https://cuzhggjtfamlhdvbzafj.supabase.co wss://cuzhggjtfamlhdvbzafj.supabase.co`. Teste login, portal do paciente e mensagens ao vivo depois.
5. Retenção de logs: confirme no `/etc/docker/daemon.json` um limite de log (ex.: `"log-opts": {"max-size": "50m", "max-file": "5"}`) e no `journald.conf` `MaxRetentionSec=90day`. Não consegui ler esses arquivos daqui.

### 6.6 Contratos (LGPD)

- DPA assinado com Contabo, Supabase, Asaas, UAZAPI, Salvy, LSX e Lovable/Google.
- Decidir se o relatório de agente continua mandando conversas para a IA (M10).

---

## 7. O que ficou sem verificar

- **Configuração do Auth em produção:** validade do OTP, limites e sessões. A ferramenta não lê essa configuração.
- **Servidor por dentro:** firewall, portas internas do Docker, logs e backups do servidor. A leitura por SSH foi bloqueada pelas permissões desta sessão.
- **Funções publicadas** (A5) e **backups** (A6).
- **Teste real de isolamento com duas empresas** em ambiente de teste. O pgTAP do PR #528 cobre isso com dados sintéticos.
