# Estado atual — EVA / MobiMedical (atualizado 18/11/2026)

Quem mudar o estado (deploy, PR mesclado, flag ligada, pendência resolvida) atualiza este arquivo logo depois, em PR próprio e fora de release. Regras de trabalho: `AGENTS.md`.

Legenda das fontes: **[conferido]** = visto em 04/11 no GitHub (`gh run list` do `deploy-production.yml`, `ci.yml`) ou em `https://crm.yattatecnologia.com/readyz`; **[handoff]** = `docs/HANDOFF-AGORA.md` de 04/11, não reconferido; **[antigo]** = estado anterior, não reconferido hoje. Afirmação sem etiqueta não existe aqui. As seções "Agora (05/11)", 1 e 2 foram atualizadas em 05/11 com o que foi visto nos deploys e no `/readyz` daquele dia.

## 18/11/2026: abertura em 2 bolhas publicada (#1186, #1187, #1188, #1189)

- **[conferido] Publicado** com o trem `eva_trem_abertura_2_bolhas_20261118`, release `a7175b322`:
  - CI da main verde (run 44238678685).
  - Aplicação verde (run 44239613531, `TREM_UNICO_POST_DEPLOY_VERIFIED functions=1`).
  - `/readyz` responde `X-Eva-Release: a7175b32284845c771f92a94f21ff20b9efa5e4b`.
  - As 4 migrations estão no histórico: `20261121100000`, `20261121110000`, `20261121120000` e `20261121130000`.
  - Edge `blast-processor` publicada.
- **Entrou:**
  - #1186: a importação do cofre grava `metadata` para personalização (`razao_social` sem o prefixo do CNPJ, `nome_fantasia`, `tem_ifood`, `porte`, `primeiro_nome` do sócio pessoa física para não-MEI).
  - #1187: formato 8 "saudação, depois quem fala", em 2 bolhas com "digitando" entre elas. A marca vem de `blast_campaigns.mv_marca` (mobimedical/freemobi), e a campanha escolhe o formato em `mv_formatos`.
  - #1187: o formato 8 sem resposta não recebe follow-up (`eva_followup_candidates`).
  - #1187: seed de saudações, identificações, SAIR e ganchos iFood para as duas marcas, com status `aguardando_aprovacao`.
  - #1187: o prompt pós-resposta oferece a 1ª consulta sem custo.
- **Ficou de fora:** `followup-engine` não foi republicada (está em `edgeFunctionsDeferred`). A exclusão do formato 8 é feita pela migration `20261121120000`.
- **Lições:**
  - `pr156_full` com `apply_migrations=true` falha em `NO_GO_PR156_RECONCILE_DRY_RUN_COMMAND_FAILED` por causa de 6 migrations antigas fora de ordem (`20260829000300`, `20260829000400`, `20260831173000`, `20260831180000`, `20261001000000`, `20261001025712`). Use trem com escopo de domínio.
  - Trem com migration não pode estar na lista forward-fix sem migration, que exige `apply_migrations=false`. Esse foi o erro do #1188, corrigido no #1189.
- **Pendências do dono:**
  - Ler o QR dos chips de venda 02, 03, 04, 005, 07 e 08 (todos desconectados em 18/11).
  - Aprovar as peças novas do formato 8.
  - Criar e aprovar a campanha-teste MEI com `mv_formatos='{8}'` (sessão "Análise de chips reconectados").
  - Balão de testes do grupo de WhatsApp (501 contatos): enviar o texto da regra do grupo e definir os chips por produto.
- **[conferido] Campanhas:** nenhuma em `running` depois do deploy. Os disparos seguem pausados a pedido do dono.

## 17/11/2026: Academy módulo publicado e ligado (#1181, #1182)

- **[conferido] #1181 publicado** (`eva_trem_academy_modulo_20261117`, merge `17c12fd57`): CI da main verde (run 44016482207), ensaio verde (run 44017444409, 1 pendente exata, sem mutação) e aplicação verde (run 44017626615, `TREM_UNICO_POST_DEPLOY_VERIFIED functions=1`). Migration `20261121000000_academy_eva_ensure_profile` no histórico; Edge `academy-sso-handoff` publicada.
- **[conferido] #1182 publicado** (release `1deb9354d`, run 44021269233, Edge + app sem migration): o router Traefik do `eva-academy` ganhou prioridade 2000. Rotas antigas de arquivo do Easypanel (`/etc/easypanel/traefik/config/yatta-academy.yaml` e `yatta-products.yaml`, prioridade 900/1200, root) ainda casam `academy.yattatecnologia.com` e mandavam o tráfego para o Academy velho `yatta-academy-eva-sso-candidate` (01/08). `/readyz` responde `X-Eva-Release: 1deb9354d`; `academy.yattatecnologia.com` serve o build novo e `/auth/sso` redireciona para o domínio público.
- **Ligado a pedido do dono (17/11):** `/opt/evadisparador/academy/runtime.env` criado na VPS (banco pelo pooler `aws-1-sa-east-1` com a role `academy_app`, senha nova; `EVA_SSO_SIGNING_SECRET` igual ao da Edge, conferido por hash); `ACADEMY_SSO_ENABLED` já estava `true` na Edge; flag `eva.academy_modulo` cadastrada em `eva_feature_flag_defaults` (faltava no trem) e ligada para a MobiMedical, com auditoria.
- **Pendências do dono:** testar o login no Academy pelo menu da EVA; pôr `OPENAI_API_KEY` no `runtime.env` do Academy depois de trocar a chave (sem ela, as funções de IA do Academy ficam desligadas) e recriar o container; com sudo, apagar as rotas antigas do Academy nos dois arquivos do Easypanel e parar o `yatta-academy-eva-sso-candidate`.

## 16/11/2026: Trem Vendas MVP e Trem Limpeza publicados (#1173, #1177)

- **[conferido] #1173 publicado** (`eva_trem_vendas_mvp_20261116`, merge `caeac5863`): CI da main verde (run 43882074360), ensaio verde (run 43883592935, 6 pendentes exatas, sem mutação) e aplicação verde (run 43883910012, `TREM_UNICO_POST_DEPLOY_VERIFIED functions=6`). As 6 migrations estão no histórico (`20261120400000`, `500000`, `600000`, `700000`, `800000`, `900000`).
- **Entrou, tudo atrás de flag desligada:** F1 venda PIX pela IA no chat (`eva.venda_pix_chat`) e confirmação pós-pagamento; F2 ticks de atendimento (job do agente esgotado, volta à IA após N horas, aviso de canal caído, teto de custo de IA só alerta); F3 "Sem atendente" para a vendedora de franquia; G1 retentativa do sync LSX; G2 alerta de escopo de resposta; G4 welcome do pagante sem chat.
- **[conferido] #1177 publicado** (`eva_trem_limpeza_20261116`, merge `405c5dba9` + correção do workflow #1179, release `d20a94fdd`): CI da main verde (run 43889044080) e aplicação verde (run 43891145936, `functions=3`), sem migration (formato forward-fix). `/readyz` e `/releasez` respondem `X-Eva-Release: d20a94fdd`. Entrou: código sem dono removido (L1), paginação do BlastDetailPage, cancelamento do probe e link da LsxTab (L2), lápide 410 em `eden-sync`, `eden-embedding-worker` e `eden-runtime`.
- **Lição:** trem sem migration precisa estar na lista de forward-fix sem migration do `deploy-production.yml` (junto de `eva_trem_escala_ops_20261114`); senão a reconciliação recusa com `NO_GO_PR156_RECONCILE_DOMAIN_SCOPE_INVALID`.
- **Pendências do dono:** reconectar os 5 chips de venda (desconectados desde 11/11); ligar as 9 flags do Trem Vendas na ordem (avisos primeiro, `eva.venda_pix_chat` por último) com as envs do scheduler (`EVA_REPLY_SCOPE_EXPIRY_ENABLED`, `EVA_AGENT_JOB_EXHAUSTED_ENABLED`, `EVA_CHANNEL_HEALTH_NOTIFY_ENABLED`, `EVA_AI_COST_CAP_ENABLED`, `EVA_CONVERSATION_AUTO_RETURN_ENABLED`) e recriação do scheduler; trocar a chave da OpenAI; o RPC de escopo de resposta limita 1.000 contatos (lote de 5.000 precisa de correção).

## 16/11/2026: Trem de segunda publicado (#1172)

- **[conferido] #1172 publicado** (`eva_trem_segunda_20261116`, merge `c03175e27`): CI da main verde (run 43799031270; o job `patient-native-auth-protocol` falhou por `port_conflict` do runner e passou no rerun), ensaio verde (run 43800188189, `TREM_SCOPE_MATCHES`) e aplicação verde (run 43800379600, 5 min). `/readyz` e `app.mobimedical.com.br/releasez` respondem `X-Eva-Release: c03175e27`. As 8 migrations estão no histórico (`20261120000000`, `20261120000100`, `20261120000200`, `20261120000300`, `20261120100000`, `20261120100100`, `20261120100200`, `20261120300000`).
- **Entrou:** `leva/clevel` (liga/desliga por produto, modo suporte auditado, login único com empresa ativa no servidor, tela Clientes e instâncias), `leva/pente` (retenção do repasse no chargeback, lembrete de vídeo com release do claim, janela 8-20 no kernel da fila, tentativa anterior do blast legado, desafio travado da recuperação) e `leva/seguranca` (anon fora de 53 funções `private*`, JWT no `dev-portal-authorize`, lápide 410 em 13 Edges, pedido do titular no agendador). Nas 24 h antes do deploy, nenhuma das 13 Edges da lápide recebeu chamada nos logs.
- **Correções da revisão no trem:** o modo suporte respeita o produto desligado e a instância suspensa; o lembrete de vídeo só devolve o claim quando o provedor não foi chamado (evita envio duplo); a empresa ativa só marca sincronizada com resposta ok; a casca de Produtos espera o runtime antes de conferir o item.
- **[conferido] Flags desligadas:** `eva.produtos_instancias`, `eva.login_unico_contexto`, `eva.bank_payout_chargeback_hold`, `eva.whatsapp_cadastro_chat`. O worker `EVA_PATIENT_ERASURE_WORKER_ENABLED` começa desligado.
- **Em aberto (listado no #1172):** sessão de suporte substituída sem evento no histórico; pedido `operate` sem prazo; `p_detail` sem teto; histórico da empresa ativa cai em cascata ao excluir a empresa; `previous_delivery_confirmed` vira "sem confirmação" no blast legado; adiamentos da janela 8-20 contam `read_ct` no eva-queue; `alter default privileges` nos schemas privados; pgTAP da revogação cobre 28 de 53 funções.
- **[conferido] Limpeza de 16/11:** disco da VPS de 70% para 62% (151G livres): cache de build (1,3G) e 19 volumes órfãos do CI antigo e do pgTAP (`eva-ci_dind-data-*`, `eva-ci_dind-sock-*`, `eva-ci_state-*`, `eva-ci_work-*`, `eva-pgtap-fast-docker*`). Nenhum container de CI roda na VPS hoje; para voltar a ter runner self-hosted, é preciso registrar de novo (os volumes `eva-ci_state-*` com a identidade foram removidos). Ficaram, porque pedem `sudo` com senha: arquivos brutos da Receita na raiz (`/Estabelecimentos*`, `/Empresas*`, `/Simples`, `/Cnaes`, `/Municipios`, cerca de 24G, já carregados no banco e sem leitor nos scripts) e `/opt/backups/eva-cockpit-implementation` (21G).
- **[conferido] Carga noturna do Cofre destravada (16/11):** a carga das 04:00 parou com `parado: valor inválido na fila: SE 01001000`. Eram 11 linhas de SE em `eva_base.carga_receita_fila` com um CEP de 8 dígitos e sem nome no lugar do código do município (lixo da importação). As 11 linhas ficaram `ativo = false`, com nota em `descricao`, sem apagar nada. Restam 75 municípios válidos de SE, e depois só TO, RR, AC e AP. A carga volta sozinha no cron das 04:00; não rodei carga extra na VPS de produção.
- **[conferido] VPS em 50% (194G livres) depois que o dono apagou com sudo** os arquivos brutos da Receita na raiz e `/opt/backups/eva-cockpit-implementation`.
- PRs fechados em 16/11: #599, #600, #603 e #616 (cobertos pelo #1172) e os drafts antigos #353, #371, #372, #374, #384 e #396.
- **Próximo trem:** Trem Vendas MVP, publicado em 16/11 (seção acima).

## 14/11/2026: trem Públicos publicado e disparo do MEI Curitiba

- **[conferido] #1168 publicado** (`eva_trem_publicos_20261110`, merge `23bb0db55`): CI da main verde (run 43657905111), ensaio verde (run 43658588204) e aplicação verde (run 43658836066). `/readyz` e `/releasez` respondem `X-Eva-Release: 23bb0db55`. As 10 migrations estão no histórico (`20261117400000`, `20261117400100`, `20261117500000`, `20261118000000`, `20261118000100`, `20261118100000`, `20261118100100`, `20261118100200`, `20261118200000`, `20261118300000`) e as 20 Edges do escopo estão `ACTIVE` com versão nova. Entraram juntos o #1162 (RLS v2), o #1167 (Luna como modelo único) e o #1170 (Trem Chips).
- **Valendo sem flag:** Luna como modelo único dos agentes; RLS v2 da carteira do vendedor e da cortesia de colaborador; `{{cidade}}` e `campaign_id` na conversa, com teto de 1.000 por lote; tela de Agentes em 3 grupos; Flow mostrando a mensagem e o agente.
- **Flags:** `eva.agentes_publicos` e `eva.chips_venda_compartilhados` seguem desligadas. **[conferido] Ajustadas na MobiMedical com auditoria (`dono_via_claude`):** `eva.disparo_seguro` com `maxOptoutPct=3` e `maxFailPct=10`; `eva.daily_dispatch_ramp` com `perChip.coldStepsEnabled=true`.
- **[conferido] Dados em produção (10/11):** agentes Vendas MEI `f193ce7a`, Vendas B2B `53206f7a` e Vendas Restaurantes `4fa09542`, todos no Luna; os 5 chips de venda ativos só no Vendas MEI, com 50 envios por dia cada; especialistas de Obras, Beleza e Entregador pausados.
- **[conferido] Trem Escala + Ops publicado** (#1171, `eva_trem_escala_ops_20261114`, merge `4b604f7a2`): CI da main verde (run 43661919171) e aplicação verde (run 43662593479), sem migration e sem prévia (formato forward-fix). `/readyz` e `/releasez` respondem `X-Eva-Release: 4b604f7a2`. Entrou o timeout de 15 s no `process-message` e, no deploy da VPS, compressão zstd/gzip, rotação de logs e limites folgados dos containers (web 12g/8 CPUs, scheduler 2g/2 CPUs; #537 fechado por este trem).
- **Trem de segunda (precisa de revisão humana):** `leva/clevel` (4 migrations, login único e modo suporte: #616, #600, #599, #603), `leva/pente` (3 migrations, retenção de repasse e `blast-processor`) e `leva/seguranca` (revoga anon de 53 funções `private*`, JWT no `dev-portal-authorize`, lápide 410 em 13 Edges). Todas partem de `c8d505a52`; pente e seguranca podem colidir em `scripts/eva-scheduler.mjs`. O #618 espera o dono. O #715 foi fechado (coberto pela migration `20261110170400`).
- **Pendências do dono:**
  - autorizar, em Integrações → UAZAPI → "Atendimento pelo WhatsApp", o escopo de resposta da campanha "PR · Curitiba · MEI · Lote 01" (`efb0ace5`, 5.000 contatos) com **Autorizar em todos os chips**, e dar o Play em `/campaigns` → "Por cidade" na segunda às 08:00;
  - trocar a chave da OpenAI em texto aberto no agente Vendas Restaurantes e nos clones;
  - 2FA do GitHub (~15/11); proteção contra senhas vazadas no Auth; decidir cardápio e crm-homolog, fora do ar.
- **Tempo medido:** CI ~7,5 min (no GitHub); deploy de 1,5 a 6 min.

## 10/11/2026: Runners de CI persistentes (fim do job órfão)

- [conferido] Causa do job que morria em 10 min sem passos (run 42844635529, `quality_core_db` e `patient-native-auth-protocol`): o `entrypoint.sh` matava o listener 2 s depois de cada job, mas o listener já tinha voltado a escutar, e o GitHub entregou o próximo job nessa janela (log do slot 1: job aceito às 15:30:04Z, "Exiting runner" logo depois). O registro nunca foi o problema (identidade persistente, sem `--once`/`--ephemeral`).
- [conferido] Correção na VPS (pasta `~/eva-ci-runner/`, fora do repo): os 4 slots (`eva-ci-supervisor-1-1` a `4-1`) rodam a imagem `eva-ci-runner:2.338.1-233a2964508c`, montada de `runner-v2/`. O listener é persistente e nunca é morto entre jobs; a limpeza (docker do dind e conteúdo do workspace; `_actions`, `_tool` e `_temp` ficam) passou para os hooks `job-started`/`job-completed`. `supervisor.sh` não mudou. Backup completo em `~/eva-ci-runner.bak-20261110` e `compose.yml.bak-20261110`.
- Rollback de um slot: no `compose.yml`, voltar `./runner-v2:/ctx/runner:ro` para `./runner:/ctx/runner:ro` no `supervisor-N` e rodar `docker compose -p eva-ci up -d --no-deps supervisor-N` com o slot ocioso (e sem run de CI em andamento).
- Reiniciar o `eva-ci-job` à mão (`docker stop` dentro do dind) não deve mais ser preciso; se um slot ficar em "Listening for Jobs" sem receber nada, anote o horário: esse sintoma não foi provado como o mesmo bug.
- O slot 5 existe no `compose.yml` mas não roda; `ci-runner.sh on` o subiria. Não usar sem decisão do dono (carga extra na VPS de produção).
- [conferido] Validação: CI completo (`workflow_dispatch` com `runner=self-hosted`, run 42890047774) passou em 1ª tentativa, com jobs de outro PR competindo pelos mesmos slots. Vários slots pegaram o job seguinte 2 s após o anterior (ex.: slot 1 às 19:55:34 e 19:55:36) e ele rodou normal, sem "Exiting runner" nem job órfão. Disco do host caiu de 86% para 74% (limpeza dos hooks). Um deploy do runner com final de linha CRLF nos scripts quebrou a 1ª tentativa (run 42889409859); corrigido antes da validação. Se alterar `runner-v2/`, salve com LF.

## Agora (10/11/2026): #1155 e trem do pente fino em produção

- [conferido] A produção está na release `32a88786a0995426ff4905af7cfa251f691294b9` (`/readyz`, `X-Eva-Release`). Os deploys foram feitos com o ensaio antes de cada aplicação:
  - `eva_trem_aquecimento_ajustes_20261109` (#1155, release `39440d5f8`): 1 migration (`20261116210000`) e 5 Edges.
  - `eva_trem_pente_fino_20261109` (#1163, release `32a88786a`): 2 migrations (`20261117100000` chargeback e fuso, `20261117300000` revogação de sessões) e 23 Edges. O trem reúne os lotes #1156 (mensagens), #1157 (Edge), #1158 (telas), #1159 (financeiro) e #1161 (auth).
- Nenhuma flag foi ligada. `eva.aquecimento_observado` já pode ser ligada, junto com `AUTOMIND_WARMUP_OBSERVED_SWEEP_ENABLED=true` no scheduler, quando o dono quiser.
- Em revisão: o #1162 (RLS v2, trem `eva_trem_pente_fino_rls_v2_20261109`), com as migrations `20261117400000` (carteira) e `20261117400100` (cortesia) e o baseline `32a88786a`. Precisa de revisão humana, porque mexe em RLS e na cortesia de colaborador. A revisão Opus aprovou depois dos ajustes, e o pgTAP completo passou.
- Infra do CI: corrigido em 10/11 (seção "Runners de CI persistentes" acima). Antes, os runners reiniciavam depois de cada job e um job entregue na reconexão ficava órfão; se ainda aparecer um job sem passos por 10 minutos, use `gh run rerun <id> --failed` e avise.
- VPS: em 10/11 saíram os containers e a imagem da release `e6cb9a4e2`, o cache de build, as imagens sem uso do `val-validation-dind` e 9 volumes órfãos (aglaunch, yatta-flow, o academy antigo e volumes vazios). O disco foi a 85%. O maior consumo é `yatta-cofre_postgres_data`, com 84 GB de dados reais.
- O worker `eva-queue` continua fora de produção, e as correções dele no pente fino ficam sem efeito até ele subir.

## Agora (09/11/2026): Saúde dos canais ligada, scheduler recriado

- [conferido] Flag `eva.observability_channel_health` = true no padrão global (linha criada em `private.eva_feature_flag_defaults`), pedida pelo dono. O aviso `eva.observability_channel_health_notify` = false: ninguém recebe WhatsApp/e-mail. Para desligar, basta `enabled=false` na mesma linha.
- [conferido] VPS: `EVA_CHANNEL_HEALTH_ENABLED=true` adicionado a `production/scheduler.env` (backup `scheduler.env.bak-channel-health-*`). O scheduler foi recriado com a mesma imagem `eva-web:a5b7634d3e2a…` e as mesmas flags do `deploy-production-vps.sh`. O job `eva-channel-health` rodou ok, e `OUTBOUND_MESSAGES_ENABLED=true` não mudou.
- **Atenção:** o container ativo agora se chama `eva-scheduler-a5b7634d3e2a-ch`, porque o rename foi barrado pelo DNS do swarm. `production/releases/active-scheduler` foi atualizado para esse nome (backup `active-scheduler.bak-channel-health`), para que o próximo deploy o pare. Antes de deployar, confira se há só 1 scheduler rodando.
- Primeira leitura: 14 canais, 6 caídos e 7 em atenção. Os pontos abertos são o Webhook Asaas com a caixa de entrada parada (5 pendentes, em investigação), a fila de avisos internos parada (40 pendentes desde 07/11) e 4 aparelhos de WhatsApp desconectados, 3 deles antigos.
- Em andamento, ainda não publicado: o trem `eva_trem_ajustes_20261109` (#1142), com a mensagem do disparo, o overview do Open Delivery e as telas de Integrações. São 2 migrations não aplicadas, e a RLS de `agent_config` precisa de revisão humana.

## Em andamento (09/11/2026): campanhas por estado e lotes (trem eva_trem_campanhas_lotes_20261109, não publicado)

- Campanhas > aba "Por cidade": abas PR/SC/RS, cidade, segmentos MEI/Restaurante/B2B, lotes de até 5.000, play e pausa só do dono C-Level. B2B nasce bloqueado ("não disparar ainda") até o dono liberar.
- Sequência do lote seguinte e "ofertado" marcado no envio: atrás da flag `eva.campanhas_lotes_sequencia` (OFF). Migration 20261115900000. Falta: revisão da coordenação, merge, deploy e o dono ligar a flag.
- Regras do dono (flag): lote N+1 gerado ao fim do anterior (busca no Cofre pela tela da Diretoria aberta); Restaurante 60% / MEI 40% (B2B fora); só chip do DDD da cidade (cidades e DDDs em `blast_lote_cidade_ddd`; cidade sem DDD cadastrado não envia); janelas em `blast_lote_segment_rules`.
- O planejador do eva-queue chama `eva_campanhas_lotes_advance`; a marcação "ofertado" no Cofre sai por `syncOfferedOnSend` (chamada pela rota `campaign-audience`, ação `offered_sync`); falta um chamador agendado no servidor.

## Agora (09/11/2026): alarme "Webhook Asaas caído" explicado

- O worker do Asaas está saudável (200 em todas as chamadas). Nenhuma cobrança da EVA ficou sem baixa.
- O monitor contava eventos HELD (revisão) como fila parada. A correção está na migration `20261115920000_eva_channel_health_asaas_so_pendentes`, que conta só `PENDING_PROCESSING`. Vai no trem `eva_trem_od_overview_20261109` (#1147). Não foi aplicada.
- Ligada em prod em 09/11, a pedido do dono: a flag `eva.asaas_evento_sem_correlacao` (override da empresa `8669ed16…`). Assim, evento sem cobrança na EVA vai para HELD `asaas_event_uncorrelated` com alerta.
- Pendência do dono: identificar no painel do Asaas o PIX avulso de R$ 45,00 (`pay_7n1sxbmp7gkk5fb6`, 30/10). Ele não tem `externalReference` e não tem cobrança na EVA.

## Agora (08/11/2026, manhã): trens da noite publicados, até o trem 6

Publicados em sequência entre 07/11 à noite e 08/11 de manhã, cada um com CI verde, ensaio limpo, flags desligadas e sem mexer em secret, runtime env ou scheduler. Em todos: `/readyz` 200 com `X-Eva-Release` igual ao SHA, migrations no histórico, smoke das Edges sem 5xx novo e 0 campanhas ativas.

- Lote 2 (`eva_trem_lote2_20261108`, #1102): logo no rastreio do MobiPedidos, gestor API e contas a pagar. 12 migrations, 6 Edges. Release `15c123bb8`.
- Trem 3 (`eva_trem_3_20261108`, #1107): auditoria e WhatsApp do MobiPedidos T1 e T2 (inclui #1096 e #1103). 8 migrations, 12 Edges. Release `f1357ce1d`.
- Trem 5 (`eva_trem_5_20261108`, #1108): Sentry, Google Business e alerta de canal caído. 5 migrations, 144 Edges (o Sentry altera `_shared/failure-log.ts`). Release `2ad0034cf`.
- Trem 4 (`eva_trem_4_20261108`, #1109): canais e pedidos Open Delivery, logística extra e correção de segurança do WhatsApp do MobiPedidos. 9 migrations, 19 Edges. Release `fc8d7444c`. `pedidos-od-ordering` responde 503 com a flag desligada.
- Vendedor V1 PR-1 (`eva_trem_vender_v1_20261111`, #1110): 3 migrations, sem Edge. Release `0a545b3da`.
- Vendedor V1 PR-2 (`eva_trem_vender_v1_telas_20261111`, #1112): telas do modo vendedor, Campo (com o PAP) e agente de auditoria de venda, atrás de `eva.vender_v1` desligada. 1 migration (`20261111300000`), sem Edge. Release `31fb65fd6`.
- Trem 6 (`eva_trem_canal_od_sinais_20261112`, #1113 + forward-fix #1114): canal caído lê os sinais do Open Delivery (`20261112100000`, mesma flag desligada), extensões `hypopg` e `index_advisor` só para `service_role` (`20261112000000`), promptfoo sob demanda e `renovate.json` sem automerge. Release `b74cfd209`.

Lição de deploy: trem novo sem Edge precisa entrar no `case` de trens sem Edge do passo "Require exact single release train scope" em `deploy-production.yml`, e o `case` não pode ficar com duas linhas de padrão depois de resolver conflito (o ensaio do trem 6 falhou por isso; #1114).

### Pendências do dono (08/11/2026)

- Ligar Base de Leads, checagem de WhatsApp, supressão de opt-out e a fila.
- Liberar espaço no disco da VPS (89%); a trava de 85% segura a carga noturna do Cofre, faltam 13 UFs.
- Quatro ressalvas de segurança do WhatsApp do MobiPedidos num PR antes de ligar a flag.
- V1.1 do vendedor: rever a `venda_criar` (SECURITY DEFINER).

## Agora (08/11/2026): três funis, campanhas de teste fora e torre de controle

- Em produção desde 08/11 madrugada (UTC): release `51565291d`, escopo `eva_trem_torre_20261107`, run 42438904958. Leva a torre (#1089, migration `20261110300000_eva_torre_controle`) e a correção da carga noturna do Cofre (#1093, sem migration). Conferido: `/readyz` e `/releasez` 200 com `X-Eva-Release` igual ao SHA, migration no histórico.
- Antes, release `3b00034a9`, escopo `eva_trem_funis_20261107`, run 42436396586, com #1087, #1091 (Academy e contraste do login) e o forward-fix #1095. Migrations `20261110260000_eva_campanhas_is_test` e `20261110270000_eva_tres_funis_venda_cruzada` aplicadas, sem Edge.
  - A primeira aplicação (run 42431435015, SHA `29eb09567`) falhou no `db push`: a guarda das campanhas barrou o backfill com `campaign capability denied (42501)`, porque a CLI entra sem JWT e fora da sessão `postgres`. A transação foi desfeita; o #1095 roda o backfill com `request.jwt.claims` de `service_role` só na transação.
- O que mudou: `blast_campaigns.is_test` (168 campanhas antigas marcadas, 0 reais) tira campanhas de teste das telas, do Cockpit e do relatório operacional. Três funis na mesma base: MobiMedical, FreeMobi e Cardápio Digital (pipeline `MOBIPEDIDOS` criado). Venda cruzada na importação do público: ser cliente só bloqueia o mesmo produto; disparo de outro produto bloqueia por 90 dias. Público por cidade e por tipo (MEI ou empresa); o Cardápio só aceita quem tem iFood.
- Cofre (`mega_data.eva_base`), aplicado em 08/11 com backup `~/backups/eva_base_pre_funis_20261108T004201Z.dump` na VPS: `create-base-schema.sql` e `create-funis-produto.sql`. Curitiba (PR/7535) montada: 275.441 fichas (122.210 empresa, 153.231 MEI) de 314 mil empresas com celular, todas na faixa 3 até a checagem de WhatsApp. Alvo dos três funis: Curitiba.
- Carga noturna: script da VPS (`~/eva-cofre-jobs/eva-base-carga-noite.sh`) atualizado com o #1093 (backup `.bak-20261108`). Disco do host em 89%: a trava de 85% do job impede carga nova até liberar espaço. Faltam 13 UFs.
- Continua desligado: Base de Leads (`LEAD_DATA_*`), checagem de WhatsApp, supressão de opt-out, atendente de vendas em FreeMobi e Cardápio e a fila de disparos. Nenhuma campanha nova foi criada.
- Em PR (trem 5, branch `claude/obs-canal-caido-5d8281`, não publicado): alerta de canal caído em toda a EVA (migration `20261110790000_eva_channel_health`, job `eva-channel-health` com `EVA_CHANNEL_HEALTH_ENABLED`, tela Saúde dos canais no C-Level). Tudo desligado: flags `eva.observability_channel_health` e `eva.observability_channel_health_notify`. Aviso externo ao dono ainda não envia nada.
- Fica para o lote2, depois da revisão humana do dono: #1094 (Asaas SaaS e blast), #1090, #1086, #1092, #1097, #1096 e PAP.

## Publicado em 07/11/2026: trem da visão C-level (Trens 1 a 4)

- Publicado em 07/11/2026: release `620a7f595` (#1085 e #1088), escopo `eva_trem_visao_clevel_20261107`. Só aplicação, sem migration e sem Edge.
- Menu da Diretoria com 7 espaços. Central de Ajustes da EVA na engrenagem do topo (`AjustesHubV11Page`).
- Inbox com abas Ao vivo, Histórico e Transferências.
- Fusões de rotas: `/financeiro/gestao` vai para `/financeiro`; `/logs` e `/transfers` vão para `/inbox`; `/agents` vai para `/fluxos?aba=agentes`; `/gestao/revendas` vai para `/gestao/equipe?aba=revendas`; o BI virou bloco no DRE.
- Design system com tokens e toast único (sonner). Tema claro/escuro segue o sistema. Mobile com barra inferior.
- Tela com login conferida pelo dono em 07/11 (print do Sistema EVA logado).

## Publicado em 08/11/2026: trem da torre (Trem 5)

- Detalhe do produto (a publicação está na seção Agora acima). RPC validada em produção como dono: 10 elos + `generated_at`, `test_mode=false`, `fechamentos_mes=1`, flags de disparo com 1 empresa ligada.
- Migration `20261110300000_eva_torre_controle`, renumerada de `20261110270000` por colisão com o trem dos funis (#1087).
- RPC `public.eva_torre_controle_status()`, só para o dono C-level.
- Seção Torre de controle em `/sistema/saude`, com 10 elos do negócio.

## Operação em 07/11/2026

- WhatsApp transacional fora do modo teste (MobiMedical).
- Primeiro fechamento financeiro de outubro congelado: versão 1, `eva_finance_month_close_freeze`.
- Flags `eva.disparo_seguro` e `eva.queue_kernel` ligadas para a MobiMedical.
- Pool do roteador de chips com 5 chips: chip03, chip04, chip005, chip07 e chip08. Chip02 ficou fora por failrate crítico.
- Fila de avisos antiga limpa: 123 apagados.
- Campanhas e disparos: nenhuma iniciada.

### Pendências do dono (07/11/2026)

- Secrets da Edge para avisos: `EVA_WHATSAPP_AVISOS_WORKER_ENABLED`.
- Meta inbound: 5 secrets e webhook no app da Meta.
- Asaas: `EVA_ASAAS_ENVIRONMENT`, `EVA_ASAAS_WEBHOOK_CONNECTIONS` e cadastro no painel Asaas.
- NFS-e na segunda-feira.
- Segundo diretor de estorno, depois.

## Agora (07/11/2026): rótulo EVA e botão Clínica em produção

- Em produção desde 07/11 17:33 UTC: release `7e420b16e` (#1082), escopo `eva_trem_rotulo_clinica_20261107`, run 42396602047. Só aplicação, sem migration e sem Edge.
- Conferido: `/readyz` 200 com `X-Eva-Release` igual ao SHA, deploy `success`. Tela com login conferida pelo dono em 07/11 (print do Sistema EVA logado, visão nova no ar).
- O que mudou: o topo, a saudação e o título da Empresa mostram EVA para a empresa operadora `8669ed16`; os dados cadastrais mantêm o nome real. A Clínica saiu de Produtos e virou botão na lateral, depois do MobiPedidos.
- Flags ligadas em 07/11, com auditoria (`actor_role=claude_mcp_sql`), sem envio a cliente: `eva.clinic_backoffice`, `eva.bussola_gestao`, `eva.funil_campanha`, `eva.conversation_insights`, `eva.agentes_editor_natural`, `eva.flow_editar_natural`, `eva.asaas_relatorio_divergencias`, `eva.alerta_chip_sem_agente`, `eva.supervisor_checagens` e `eva.supervisor_resumo_ia`, só na empresa `8669ed16`; `eva.chip_owner_alerts` e `eva.resumo_diario_dono` no padrão global, porque o ciclo não lê override.
- `eva.supervisor_autocorrecao` segue OFF. O Supervisor depende de `EVA_SUPERVISOR_WORKER_ENABLED` e o resumo de `EVA_SUPERVISOR_RESUMO_WORKER_ENABLED` no agendador; valores na VPS não conferidos.
- `eva.alertas_aquisicao` segue OFF de propósito: além de alertar, devolve à Eva conversa parada há 15 minutos, e o ciclo só lê o padrão global.
- Chips em 07/11: `Atendimento MobiMedical — Chip02` conectado com muitas falhas de envio; `MOBIMEDICAL`, `Chip03`, `Atendimento MobiMedical` e `EVA Salvy DEV` desconectados.
- Runners de CI ficam na VPS de produção (`EVA_CI_RUNNER=self-hosted`, 4 runners). Job novo com `supabase start` soma carga lá: não criar sem decisão do dono. Disco do host em 89% em 07/11.

## Publicado em 07/11/2026: trem MobiPedidos

- Em produção desde 07/11 01:10 UTC: release `785496a50` (#1072), escopo `eva_trem_mobipedidos_20261106`, run 42321809427. 26 migrations de `20261110100000` a `20261110250000` aplicadas e 17 Edges publicadas.
- Conferido: `/readyz` 200 com `X-Eva-Release` igual ao SHA, `TREM_UNICO_POST_DEPLOY_VERIFIED functions=17`, as 26 migrations no histórico de produção.
- O que entrou: Pix do consumidor, Open Delivery (Freemobi), núcleo de canais com adaptador iFood parado, base, venda e assinatura, backoffice e operação.
- Flag `eva.mobipedidos_consumer_pix` OFF e sem override. As Edges novas também dependem de `EVA_MOBIPEDIDOS_PIX_ENABLED`, `EVA_PEDIDOS_LOGISTICS_ENABLED` e `EVA_PEDIDOS_CHANNELS_ENABLED`: valores em produção não conferidos.
- Site do MobiPedidos publicado em 07/11: `https://pedidos.yattatecnologia.com` no SHA `85998ce38` do pedidosfreemobi; atualizado em 08/11 para `7d4dc84ac` (visual da vitrine e do acompanhamento de volta, PR #42 do pedidosfreemobi), com `/readyz` 200 e header de release conferido. A publicação rodou `scripts/deploy-mobipedidos-web-vps.sh` por SSH, a pedido do dono, porque falta o secret `MOBIPEDIDOS_SOURCE_READ_TOKEN` do workflow.
- Rota do Traefik e `build.env` instalados na VPS. Schema `pedidos` exposto na API (07/11, `pgrst.db_schemas` no papel `authenticator`; `pedidos_private` segue fora). Anônimo continua barrado na REST pelo hook do portal (de propósito): a vitrine lê pela edge `pedidos-order-core`, ligada em 07/11 a pedido do dono (secrets `EVA_PEDIDOS_ORDER_CORE_ENABLED=true` e `PEDIDOS_APP_ORIGINS=https://pedidos.yattatecnologia.com`; CORS conferido). Loja piloto interna criada em 07/11: `loja-teste-yatta` (restaurant `6e11e541-761d-407a-a7c8-6b546ea50227`), plano Free com limite de 50 pedidos e as 4 capabilities, dono Ederson Junior, `test_mode` ligado, pagamento só na entrega (dinheiro e cartão), cardápio de teste publicado, horário das 10h às 23h e sem zona de entrega. A vitrine abre em `https://pedidos.yattatecnologia.com/store/loja-teste-yatta`. Pix segue desligado (`EVA_MOBIPEDIDOS_PIX_ENABLED`). Para desligar: `EVA_PEDIDOS_ORDER_CORE_ENABLED=false`. Usuário logado precisa de perfil ativo em `public.profiles`.
- Não testado: telas com login, Pix real e pedido real.

## Publicado em 07/11/2026: trem vender

- Publicado em 07/11 00:46 UTC: release `470b2b2c8` (#1077), escopo `eva_trem_vender_20261106`, run 42319162092. 10 migrations de `20261109100000` a `20261109130000` aplicadas e 157 Edges publicadas.
- Conferido: `/readyz` 200 com `X-Eva-Release` igual ao SHA, `TREM_UNICO_POST_DEPLOY_VERIFIED functions=157`, as 10 migrations no histórico de produção.
- O que entrou: Bússola em `/sistema/bussola`, cobrança, DRE e custo LSX, venda e documentos.
- Age sem flag nova: `20261109110006` só lança multa automática com aviso comprovado. `eva.cobranca_multa_sem_aviso` volta ao comportamento antigo.
- Age por flag já ligada: `20261109110005` restringe quem aprova estorno. A migration e o PR dizem que `eva.finance_estorno` está desligada, mas ela está **ligada** para a empresa `8669ed16-61bf-41e1-a95a-35d27ea2972e` desde 29/10. Então a regra já vale: aprova a Diretoria ou o supervisor da equipe do vendedor do contrato. Contrato sem vendedor fica só com a Diretoria, e quem pediu não aprova. Com um único diretor, o pedido dele em contrato sem vendedor fica sem aprovador.
- Flags novas OFF e sem override: `eva.bussola_gestao`, `eva.asaas_evento_sem_correlacao`, `eva.cobranca_abertos_checkout`, `eva.checkout_cobranca_vencida`, `eva.cobertura_carencia_vencimento`, `eva.cobranca_ancora_pagamento`, `eva.cobranca_multa_sem_aviso`, `eva.finance_lsx_minimum`, `eva.finance_provider_fee_reversal`, `eva.chat_aceite_fidelidade`, `eva.alerta_chip_sem_agente`, `eva.telefone_completo_venda`, `eva.funil_campanha`.
- Não testado: telas com login, cobrança real e estorno real.

## Publicado em 07/11/2026: gateways Stark Bank e C6, desligados

- Publicado em 07/11 00:16 UTC: release `295bc1c1f` (#1075), escopo `eva_trem_gateways_20261106`, run 42316688888. Migration `20261107140000` aplicada e 7 Edges publicadas.
- Conferido: `/readyz` 200 com `X-Eva-Release` igual ao SHA, `TREM_UNICO_POST_DEPLOY_VERIFIED functions=7`, migration no histórico de produção.
- Desligado: provedores `stark` e `c6` com `enabled=false`; flags `eva.stark_gateway` e `eva.c6_gateway` OFF e sem override. Nenhuma API real testada.
- Stark: saldo, extrato, cobrança Pix avulsa e webhook assinado. Boleto bloqueado sem endereço do pagador. O worker só reconcilia: o pagamento automático depende de RPC que entregue a chave Pix.
- C6: código de cobrança, saldo e extrato prontos pela especificação oficial, mas a cobrança segue bloqueada até decidir o transporte mTLS e os dados do pagador. Pagamento depende de aprovação humana no web banking, então não serve para comissão automática.
- Falta do dono: cadastro em developers.c6bank.com.br, conta e projeto sandbox da Stark, regra de qual chave Pix paga.

## Publicado em 06/11/2026: voz por empresa, não por chip

- Publicado em 06/11 23:35 UTC: release `2e8a91d4d` (#1078, #1080), escopo `eva_trem_voz_20261106`, run 42312448624. Migration `20261107135000` aplicada, sem Edge (`TREM_UNICO_POST_DEPLOY_VERIFIED functions=0`).
- O que mudou: todo chip UAZAPI ligado à empresa no CRM entende e responde áudio, sem lista de chips. Continua exigindo flag ligada, modo `mirror_inbound`, voz escolhida, conversa ativa sem pausa humana e fora de campanha, agente receptivo ativo e o efeito `whatsapp_agent_reply` permitido.
- Flags: `eva.voice_reply` e `eva.voice_transcription` são OFF no padrão e estão ligadas só para a empresa `8669ed16-61bf-41e1-a95a-35d27ea2972e`, desde antes deste trem. O `device_ids` do override não limita mais: nessa empresa, a voz vale para todos os chips que passam nas exigências acima.
- Não testado: áudio real em chip.

## Publicado em 06/11/2026: trem bancário

- Publicado em 06/11 17:11 UTC: release `ab92f9766` (#1067, #1070, #1076), escopo `eva_trem_bancario_20261106`, run 42258337894. 12 migrations de `20261107120000` a `20261107130420` aplicadas e 5 Edges publicadas.
- Conferido: `/readyz` e `releasez` 200 com `X-Eva-Release` igual ao SHA, `TREM_UNICO_POST_DEPLOY_VERIFIED functions=5`, `/planos` e `/login` 200.
- Flags OFF e sem override: `eva.bank_payouts`, `eva.gateway_charge_sync`, `eva.gateway_event_processing`, `eva.paglog_gateway`. Provedor `paglog` com `enabled=false`.
- Paglog como 2º gateway e 2º banco, com comissão por transferência, desconto na franquia, abatimento e saque pela chave Pix. Cancelamento entra na hora no saldo do vendedor, como negativo, com a venda à vista.
- Falta do dono: credenciais sandbox da Paglog pela tela de Gateways, respostas do Jean sobre webhook, idempotência e estorno, contador sobre comissão de CLT.
- Não testado: telas com login, qualquer pagamento real e a API real da Paglog.
- Depois do deploy, o #1073 entrou na `main` em `28f5ce4aa` e foi publicado junto com o trem de voz. Trem novo usa esse SHA ou um posterior como `trainBaseline`: o gate recusa baseline anterior, porque 86 nomes de migration saíram da `main`.

## Publicado em 06/11/2026: trem do dinheiro

- Publicado em 06/11 13:55 UTC: release `64a8d9d48` (#1069), escopo `eva_trem_dinheiro_20261105`, run 42227496618. Migrations `20261107100000` e `20261107110000` aplicadas. As 157 Edges do escopo publicadas, incluindo as mudanças do #1061 e `automind-warmup`/`device-register`.
- Conferido: `/readyz` e `releasez` 200 com `X-Eva-Release` igual ao SHA, `TREM_UNICO_POST_DEPLOY_VERIFIED functions=157`, `/planos` e `/login` 200.
- Ligado sem flag: estorno só integral (`eva_finance_refund_request` recusa valor parcial; `eva_finance_refund_dispatch_claim` não envia pedido parcial antigo).
- Atrás de flag, OFF e sem override: `eva.asaas_baixa_dinheiro`, `eva.asaas_chargeback_avulsa`, `eva.asaas_conciliacao_separa_saas`, `eva.asaas_relatorio_divergencias`, `eva.gestor_saas_conciliacao`. A baixa em dinheiro depende também de `EVA_ASAAS_RECONCILIATION_CASH=true`.
- Não testado: telas com login, `/clinica`, fluxo de pausa, cartão de dinheiro no Financeiro. Sem evento na caixa do Asaas nas últimas 24 h, então o worker novo ainda não processou evento real.
- O #1069 foi mesclado sem revisão humana registrada, com OK do dono no chat.
- Lacuna aberta: não existe desfecho cortesia na baixa em dinheiro; só `PAID` é aceito. A definição é do dono.

## Publicado em 06/11/2026: pausar a EVA dá dono ao lead

- Regra do dono: quem pausa a EVA vira dono do lead aberto e sem dono (migration `20261106170000`, #1057). Lead que já tem vendedor, revenda ou franquia não muda de dono; repasse segue em `eva_lead_owner_transfer`.
- Quem assume entra em `pipeline_sellers` do funil do lead (a FK exige) e a atribuição passa a `VENDEDOR:<id>`, regra `VENDEDOR_PLANO`.
- A regra não é retroativa: conversas pausadas antes do release seguem sem dono.
- Migration `20261106170000` aplicada em 06/11 no release `3ae832dcc`, escopo `eva_trem_clinica_20261104`, run 42167952738. Esse run terminou `failure` só no passo de verificação externa, por um `TREM_EDGE_NOT_VERIFIED` falso: o spec lista Edges e o run foi sem Edge. A conferência manual passou.

## Publicado em 06/11/2026: versões de migrations alinhadas com produção, #1073

- 66 de 90 arquivos de `supabase/migrations` foram renomeados no repo para a versão que produção já tem (mesma mudança, versão diferente). Nada foi escrito em produção. Mapa `versão_prod → versão_repo → hash`: `docs/operations/migrations-mapa-versoes-prod-repo-20261105.json`.
- 24 ficaram de fora e esperam revisão: 11 com SQL diferente e 13 que mudariam a ordem de replay ou o escopo do pacote PR156. Lista e motivos: `docs/operations/migrations-pares-retidos-20261105.md`.
- Arquivadas a pedido do dono as 20 migrations da fila de distribuição de vendedores (`20260814053000` a `20260815040000`, nunca aplicadas em produção); o `20261031235930_eva_franquia_distribuicao.sql` (rodízio de franquia) fica. Código, testes e CI da fila saem na frente de limpeza.
- Replay do zero e pgTAP passaram no CI do #1073. O ensaio do trem de voz (run 42312198980), o primeiro depois do #1073, terminou `success`.
- A trava `bun run padrao` ganhou uma exceção de ordem só para os pares renomeados do mapa, com o mesmo hash. Migration nova segue maior que a maior do `main`.

## Publicado em 06/11/2026: Clínica na EVA, trem `eva_trem_clinica_20261104`

- Backoffice MobiMedical em `/clinica`, só leitura, operado pela Diretoria. Contrato: `docs/clinica-gestao/CONTRATO.md`.
- Flag `eva.clinic_backoffice` OFF, sem override. Migration `20261106171000` aplicada no release `3ae832dcc`.
- Próximo trem: resolver pendências pela tela, com auditoria em `eva_event_ledger`.

## Agora (05/11/2026): trem Meta + abas em produção

- Em produção desde 05/11: release `6225b69e2` (#1062), escopo `eva_trem_meta_abas_20261105`, sem migration. `/readyz` 200 e `X-Eva-Release` conferem. Edge `eva-meta-ads` publicada.
- O que mudou: a leitura da Meta na tela de Aquisição não falha mais em `consume_public_simulator_rate_limit` (o limitador usa o cliente de serviço), e o Comercial ganhou as abas Inbox e Transferências.
- Ainda falta para a Meta ler dados: não há token em `private.eva_ads_integration_credentials`, e `META_ADS_ACCESS_TOKEN` não foi conferido. `EVA_META_ADS_SYNC_ENABLED` segue `false`: ligar só com OK do dono, depois da primeira leitura funcionar.
- Não testado com login: o clique em "Atualizar agora" e as abas no navegador.

## 1. Em produção hoje

`/readyz` responde `200` com `X-Eva-Release: 7e420b16eca4fcb468995bc4a863ef144a41e68b` (rótulo e Clínica) **[conferido 07/11]**.

| Release  | Quando                                   | SHA         | Escopo (`edge_manifest`)           | O que entrou                                                                                                                                                                                            |
| -------- | ---------------------------------------- | ----------- | ---------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1        | 03/11 (deploy `success` 04/11 03:13 UTC) | `6f27afdb3` | `eva_trem_mobile_20261103`         | BFF mobile `/api/patient-mobile/*` (#1040), exclusão de conta, termos e `.well-known`. Login do app funciona em produção **[conferido: deploy; resto handoff]**                                         |
| 2        | 04/11 (deploy `success` 20:45 UTC)       | `200ce41b3` | `eva_trem_eva_20261104`            | #1048 (exclusão automática de conta), #1037 (GestorFlow multi-cliente), #1038, #1043, #1050 (UX do portal). 9 migrations até `20261106154000`, 17 Edge Functions **[conferido: deploy; resto handoff]** |
| 3        | 05/11 ~01:20 UTC (run 41948195014)       | `f7b3054dc` | `eva_trem_saude_mental_2_20261104` | #1044 (pacote pré-pago de sessões de Psicologia, migration `20261106160000`), #1053 (`transfer-on-pause`) e #1060 (escopo) **[conferido: deploy; `/readyz` e `releasez` com o mesmo SHA]**              |
| Meta     | 05/11 (deploy 41969877333)               | `6225b69e2` | `eva_trem_meta_abas_20261105`      | #1062: Edge `eva-meta-ads` com o limitador pelo cliente de serviço, abas Inbox e Transferências no Comercial. Sem migration **[conferido: deploy, `/readyz`, container `healthy`]**                     |
| Clínica  | 06/11 (deploy 42167952738)               | `3ae832dcc` | `eva_trem_clinica_20261104`        | Clínica em `/clinica`, pausa dá dono ao lead. Migrations `20261106170000` e `20261106171000`, sem Edge **[conferido: `/readyz`, `releasez`, histórico de migrations]**                                  |
| Dinheiro | 06/11 13:55 UTC (deploy 42227496618)     | `64a8d9d48` | `eva_trem_dinheiro_20261105`       | #1069 e #1061. Migrations `20261107100000` e `20261107110000`, 157 Edges **[conferido: deploy, `/readyz`, `releasez`, histórico de migrations, lista de Edges]**                                        |
| Bancário | 06/11 17:11 UTC (deploy 42258337894)     | `ab92f9766` | `eva_trem_bancario_20261106`       | #1067, #1070 e #1076. 12 migrations, 5 Edges **[conferido: deploy, `/readyz`, `releasez`, histórico de migrations]**                                                                                    |
| Voz      | 06/11 23:35 UTC (deploy 42312448624)     | `2e8a91d4d` | `eva_trem_voz_20261106`            | #1078, #1080 e #1073. Migration `20261107135000`, sem Edge **[conferido: deploy, histórico de migrations]**                                                                                             |
| Gateways | 07/11 00:16 UTC (deploy 42316688888)     | `295bc1c1f` | `eva_trem_gateways_20261106`       | #1075. Migration `20261107140000`, 7 Edges, Stark e C6 desligados **[conferido: deploy, `/readyz`, histórico de migrations, provedores e flags]**                                                       |
| Vender   | 07/11 00:46 UTC (deploy 42319162092)     | `470b2b2c8` | `eva_trem_vender_20261106`         | #1077. 10 migrations `20261109…`, 157 Edges **[conferido: deploy, `/readyz`, histórico de migrations, flags]**                                                                                          |
| Pedidos  | 07/11 01:10 UTC (deploy 42321809427)     | `785496a50` | `eva_trem_mobipedidos_20261106`    | #1072. 26 migrations `20261110…`, 17 Edges **[conferido: deploy, `/readyz`, histórico de migrations, flag do Pix]**                                                                                     |
| Rótulo   | 07/11 17:33 UTC (deploy 42396602047)     | `7e420b16e` | `eva_trem_rotulo_clinica_20261107` | #1082. Só aplicação: topo mostra EVA e Clínica vira botão na lateral **[conferido: deploy `success`, `/readyz` com o SHA]**                                                                             |

- Antes do Release 1 a produção estava em `b2f872f23` (deploy de 01/11) **[conferido: deploy `success` 01/11 03:09 UTC]**.
- `EVA_PATIENT_MOBILE_AUTH_ENABLED=true` em produção **[handoff]**. Hoje `GET /api/patient-mobile/session` sem os headers do app respondeu `{"error":"not_found"}`, e o handoff esperava `invalid_client`; ainda não sei se é o método/caminho do teste ou regressão. **A conferir** antes de afirmar que o login do app está no ar.
- O app tem repo próprio: `YattaTecnologiaTI/mobimedical-app` (EAS na conta `yattatecnologia`). Teste interno `teste001` no Play **[handoff]**. Correção de permissões Android (fotos/vídeos) em andamento nesse repo, branch `fix/android-media-permissions`, sem build novo ainda **[handoff]**.

## 2. Release 3 — publicado em 05/11

- Escopo: #1044 (Saúde mental, pacote pré-pago de sessões, migration `20261106160000`, `edge_manifest=eva_trem_saude_mental_2_20261104`), #1054 (rebaseline do escopo), #1053 (`transfer-on-pause`, forward-fix da transferência ao pausar) e #1060 (escopo com `transfer-on-pause`). Em produção desde 05/11 ~01:20 UTC, SHA `f7b3054dc`, run 41948195014 **[conferido]**. Flag `eva.clinic_session_package` segue OFF.
- As execuções anteriores do `deploy-production.yml` falharam antes de qualquer efeito: forma dos inputs, falta de CI por push na `main` e Edge fora do escopo. O #1055 fez o filtro de caminho do CI incluir `docs/eden/specs`.
- Lições de operação:
  - mesclar na `main` durante um release aborta o workflow (o gate exige a `main` parada no SHA);
  - o gate "Require terminal successful main certification" exige CI por push na `main` para o SHA do release;
  - o gate de escopo só aceita ensaio (`preview_migrations=true`, resto `false`) ou aplicação (`preview_migrations=false` e os três `true`), nunca misturados; trem sem migration usa `preview_migrations=false`, `apply_migrations=false` e os dois deploys `true`.
- Conferência final de qualquer release: `/readyz` com o SHA novo.
- Enquanto um release roda, ninguém mescla na `main` (o workflow aborta se a `main` andar) **[handoff]**.

## 3. Flags

Exceção conferida em 06/11: `eva.asaas_eventos_informativos`, `eva.asaas_assinatura_orfa`, `eva.asaas_cartao_confirmado`, `eva.franquia_comissao_regras` e `eva.gateway_por_empresa` estão **ligadas** para a empresa `8669ed16-61bf-41e1-a95a-35d27ea2972e` desde 29/10 (Trem 47, motivo na auditoria: dono autorizou em 29/10). Também **ligadas** (medido em produção em 06/11): `eva.billing_dunning` e `eva.cobranca_regras_dono`. Com a régua ligada, o aviso de cobrança **não chega ao cliente**: a faixa transacional do WhatsApp está em `test_mode` (padrão `true` em `private.eva_whatsapp_transactional_settings`) e recusa todo destino fora da lista de teste (`destination_not_in_test_list`), então a régua falha na hora de enviar. Tirar o `test_mode` é decisão do dono. Essa lista não é completa: em 07/11 havia **120 flags ligadas** por override, todas nessa empresa, e a fonte é `private.eva_feature_flag_overrides`. Entre as de dinheiro: `eva.finance_estorno`, `eva.finance_month_close`, `eva.finance_month_close_auto`, `eva.finance_overdue_marking`, `eva.finance_daily_reconciliation`, `eva.cobranca_cancelamento_automatico`, `eva.diretoria_cancel_asaas`, `eva.pagamento_cartao` e `eva.whatsapp_transacional`. Seguem **OFF** as flags listadas nos trens do dinheiro, bancário, gateways e vender. Ligar uma por vez, só com OK do dono, pelo workflow `configure-production-runtime.yml` ou pelo `edge_manifest` próprio, nunca à mão na VPS **[handoff]**. Roteiro em `C:\Users\user\projetos\mobimedical-contrato\REVISAO-FLAGS.md` (fora do repo). Ordem recomendada: #1048 → #1037 → #1043 → #1044.

Antes de ligar cada uma (`REVISAO-FLAGS.md`): #1044 teve corrigidos o crédito preso, o estorno antes do pago e a especialidade; no #1043 o worker pula o cancelamento quando a permissão está OFF; no #1037 o cliente `eva_` é reaproveitado e SKIPPED é terminal **[handoff]**.

| Flag / variável                                                    | Estado                      | Fonte           |
| ------------------------------------------------------------------ | --------------------------- | --------------- |
| `EVA_PATIENT_MOBILE_AUTH_ENABLED` (env)                            | ligada                      | handoff         |
| `eva.patient_erasure_auto` (#1048)                                 | OFF                         | handoff         |
| GestorFlow (#1037), #1043 (checkout/cancelamento)                  | OFF                         | handoff         |
| `eva.clinic_session_package` (#1044)                               | OFF; publicada no release 3 | handoff, antigo |
| `EVA_META_ADS_SYNC_ENABLED` (leitura diária da Meta)               | `false`                     | 05/11           |
| `eva.patient_push_send`                                            | OFF                         | antigo (03/11)  |
| `eva.venda_autonoma_mei`, `eva.meta_ads` (MobiMedical)             | ligadas em 30/10            | antigo          |
| Disparos proativos (`eva_whatsapp_global_dispatch_policy.enabled`) | `false` (pausados)          | antigo (30/10)  |
| `eva.ads_conversions_google`                                       | OFF                         | antigo          |
| `eva.proposta_empresa_preco_faixa`                                 | OFF                         | antigo          |

Fotografia completa das flags do banco: pedir ao dono ou consultar a tabela de flags; esta lista **não** é inventário.

## 4. Pendências do dono

Do handoff de 04/11 **[handoff]**:

- Play Console: "Detalhes do login", "Público-alvo" (18+), envio da "Segurança dos dados"; classificação IARC.
- Upload manual do `.aab` novo no Teste interno, quando a frente do app entregar.
- Conta Apple Developer pela Freemobi (D-U-N-S 578838056); iOS depois.
- OK para ligar cada flag (ordem na seção 3); #1044 mexe com dinheiro e exige revisão humana antes.
- Teste real no celular Android (cadastro/KYC, OTP, PIN, vídeo, PIX, exclusão de conta).
- Financiamento Bradesco do carro (titular Daniel, pago pela MobiMedical, usado no aporte): gravado em produção em 07/11/2026 em Financeiro → Dívidas, dívida `9b203f27-b1fe-4b43-85d1-8c93e9093634`. 36 × R$ 2.200,00, dia 10; parcelas 1–5 pagas, 31 abertas (R$ 68.200,00) de 10/11/2026 a 10/05/2029. Os juros das 5 pagas não foram lançados no razão. O aporte de R$ 40.000,00 ainda não está registrado como capital.
- Fatura mínima da LSX (branch `claude/lsx-fatura-minima`, aguardando trem; financeiro, pede revisão humana): depois do deploy, a Diretoria cadastra em Integrações → LSX → Custo o mínimo de R$ 3.450,00 (500 vidas × R$ 6,90, decidido em 07/11/2026). A fatura do mês vence no dia 25 do mês seguinte e cobra o maior entre o mínimo e o valor real.

Herdadas, ainda abertas pelo que o estado anterior dizia **[antigo, não reconferido]**:

- GestorFlow: `docs/produtos/gestorflow/DECISOES-DO-DONO.md` (razão social/CNPJ, taxas, Asaas de produção, preço do SaaS, contrato).
- Papéis `admin` e `c_level`; datas de dependente adulto; crédito quando a clínica cancela pela LSX.
- Reativar os disparos quando quiser; olhar o modo sombra do teto de contato antes de ligar `eva.teto_contato_canais`.
- Texto "o que está incluso" do plano; repreçar o catálogo de Empresa.
- Revisar o PR #1009 (índices do banco).
- Conferir a fatura do Actions de US$ 5,42 (bloqueio de 03/11 resolvido).

## 5. Não confirmado / divergências abertas

- Portal do paciente: domínio de produção é `app.mobimedical.com.br` (`src/lib/patient-host.ts`, `deploy-production.yml`); o domínio `paciente.yattatecnologia.com` é só alias de transição e homologação **[revisão de docs 04/11, C04]**.
- Trem Pix/roteamento de recebimento (`claude/trem-pix-648437`, #1005): estado atual **a confirmar**; antigo dizia "aguardando revisão humana, nada em produção".
- Máquina do Supabase (Micro × Medium): não consultada.
- Contradições entre `AGENTS.md`, `docs/PADRAO-EVA.md` e este arquivo: lista e decisões em `docs/backlog-e-melhorias/revisao-docs-20261104.md`.

## 6. Referências rápidas

- Supabase prod `cuzhggjtfamlhdvbzafj`; homolog `tvgxoxlpdpwxbndlncdy`. Nunca: ler/imprimir segredos, `supabase db push` em prod, criar conta/PIN de paciente, forjar recibos de vínculo clínico.
- Deploy: `.github/workflows/deploy-production.yml` (só `workflow_dispatch`, forward-fix); escopos em `docs/eden/specs/eva-trem-*-release-*.json`, validados por `scripts/eden/check-trem-unico-release-scope.mjs`. O estado `CANDIDATE_PENDING_MAIN_CERTIFICATION` desses JSON não indica se o trem foi publicado: a fonte é o `/readyz`.
- Passo a passo de release: `docs/manual/19-release-por-trens.md`. Runbook de operação: `docs/operations/`.
- PR só de `docs/` não roda CI (`ci.yml` tem filtro de caminho).
