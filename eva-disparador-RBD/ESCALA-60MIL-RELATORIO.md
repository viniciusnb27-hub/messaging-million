# Escala 60 mil: a Eva aguenta 60 mil clientes?

Relatório para o dono (Ederson). Data: 18/10/2026.

## Resumo em 1 minuto

- **Hoje, não.** Com o volume de 60 mil clientes (60 mil titulares, 120 mil dependentes, 500 mil mensagens e cerca de 1 milhão de linhas no financeiro), três coisas quebram antes do resto:
  1. **Permissões do banco (RLS) calculadas linha a linha.** Um vendedor abrindo o Inbox leva 13 segundos e o banco cancela a consulta (é o "canceling statement due to statement timeout" visto nos logs de 17/10).
  2. **Consultas sem índice.** A fila de respostas do WhatsApp, o portal do paciente e o financeiro varrem tabelas inteiras.
  3. **Os robôs (agendador, fila do WhatsApp, LSX, Asaas) andam devagar e um de cada vez.** Exemplos: 10 mensagens de campanha por minuto, 25 vidas na LSX por minuto e 10 códigos de primeiro acesso por minuto.
- **Já corrigido em PRs (nenhum foi para produção):** índices, RLS, agendador em paralelo, compressão/logs/limites no servidor, lista de bloqueio do WhatsApp completa e Inbox com limite. Nos testes, as consultas mais pesadas ficaram de **20 a 300 vezes mais rápidas**.
- **O que comprar:** subir o banco do Supabase de **Micro (1 GB) para Medium (4 GB, cerca de US$ 60/mês)** antes do lançamento e ligar o **PITR (backup por ponto no tempo, cerca de US$ 100/mês)**. Mais detalhes na seção 5.
- **Capacidade estimada depois dos PRs + Medium:** 60 mil clientes cadastrados e algumas centenas de usuários da equipe ao mesmo tempo, folgados no banco. O limite passa a ser a **vazão dos robôs** (WhatsApp, LSX, OTP), que tem correções descritas na seção 4.

## 1. Como medi

- **Produção:** só leitura. Usei estatísticas do banco (`pg_stat_statements`, `pg_stat_user_tables`), os avisos do Supabase (advisors) e os logs de 17/10. Nada foi escrito nem testado com carga em produção.
- **Banco local:** um Postgres 17 no meu computador, com a **mesma estrutura das 43 tabelas mais usadas** copiada de produção e a configuração do plano atual (Micro: 256 MB de cache, 3,5 MB de memória por consulta). Coloquei nele dados falsos no volume de 60 mil clientes:

| Tabela                                                                                         | Linhas      |
| ---------------------------------------------------------------------------------------------- | ----------- |
| crm_leads (titulares + dependentes + leads)                                                    | 280.000     |
| conversations                                                                                  | 100.000     |
| messages                                                                                       | 500.000     |
| agent_message_jobs (fila de respostas)                                                         | 250.000     |
| blast_contacts (campanhas)                                                                     | 300.000     |
| Financeiro (clientes, contratos, parcelas, pagamentos, recebíveis, lançamentos, eventos Asaas) | ~1,4 milhão |
| Vínculos do portal, dependentes, direitos, vagas de plano, vidas pós-pagas                     | ~700.000    |

Esse banco local ficou com **1,5 GB**. Para comparar: o banco de produção tem 150 MB hoje e o plano Micro tem 1 GB de memória.

- **Funções copiadas de produção:** a fila do WhatsApp (`claim_agent_message_jobs`), a rota do OTP e as funções de permissão (RLS). Medi o antes e o depois com `EXPLAIN ANALYZE` e cronômetro (mediana de várias execuções).
- **Revisão de código:** fluxos em lote, servidor (BFF) e operação.

## 2. O que encontrei em produção hoje

| Item                              | Valor                                                                                                                  | O que significa                                                       |
| --------------------------------- | ---------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| Plano                             | Supabase **Pro**, banco **Micro** (1 GB RAM, 60 conexões, pooler 200)                                                  | O menor banco pago                                                    |
| Tamanho do banco                  | 150 MB                                                                                                                 | Vai passar de 1,5 GB com 60 mil clientes                              |
| Conexões do Auth                  | fixas em 10                                                                                                            | O advisor avisa que não crescem quando o banco cresce                 |
| Consulta mais cara (tempo total)  | Realtime (`postgres_changes`), 400 mil chamadas, até 7,7 s                                                             | O tempo real aplica a RLS a cada mudança e para cada pessoa conectada |
| 2ª mais cara                      | `claim_agent_message_jobs`, 1,08 milhão de chamadas, até 7,2 s                                                         | Fila de respostas do WhatsApp; varria a tabela inteira                |
| Timeout                           | 2 cancelamentos por timeout em 17/10                                                                                   | Com 60 mil clientes viram rotina                                      |
| Advisors                          | 621 FKs sem índice; 34 tabelas com `auth.uid()` por linha; 65 políticas permissivas duplicadas                         | Tudo barato hoje, caro com volume                                     |
| Tabelas "pequenas" muito varridas | `agent_message_jobs` (56 milhões de linhas lidas para 2,4 mil linhas), `eva_voice_transcription_jobs`, `conversations` | Com tabela pequena isso não aparece; com volume vira gargalo          |

## 3. Números: antes e depois (banco local, volume 60 mil)

### 3.1 Índices: PR #527

| Consulta                                                   | Antes              | Depois     |
| ---------------------------------------------------------- | ------------------ | ---------- |
| Fila de respostas do WhatsApp, com 300 mensagens esperando | 410 ms (p95 2,1 s) | **21 ms**  |
| Fila de respostas, fila vazia (caso mais comum)            | 135 ms             | **1,6 ms** |
| Rota do OTP de cadastro                                    | 83 ms              | **13 ms**  |
| Portal: achar o paciente pelo login                        | 4 ms               | 0,3 ms     |
| Portal: contratos e parcelas do paciente (tela Financeiro) | 65 ms              | **1,7 ms** |
| Portal: vagas do plano por titular                         | 25 ms              | 0,7 ms     |
| Financeiro: soma dos recebíveis da empresa                 | 427 ms             | **26 ms**  |
| Financeiro: recebíveis de um contrato                      | 186 ms             | **0,5 ms** |
| Financeiro: pagamentos de uma parcela                      | 279 ms             | **0,8 ms** |
| CRM: página de leads mais recentes                         | 355 ms             | **2,6 ms** |
| CRM/recuperação de senha: achar por telefone               | 300 ms             | **0,5 ms** |
| Inbox: 200 conversas mais recentes                         | 30 ms              | 6 ms       |
| Envio: checar se a mensagem já saiu (`LIKE 'agent:…'`)     | 42 ms              | 0,6 ms     |

Os índices não resolvem duas consultas, que vão para a lista de próximos passos:

- O relatório que conta as mensagens da empresa em 30 dias: 150 a 1.000 ms. Precisa de `empresa_id` em `messages` ou de uma tabela de totais.
- O follow-up que lê todas as conversas ativas: 35 ms.

### 3.2 Permissões (RLS): PR #531

Medido como usuário logado, com as políticas e funções copiadas de produção:

| Quem       | Consulta                    | Antes              | Depois     |
| ---------- | --------------------------- | ------------------ | ---------- |
| Admin      | 200 conversas mais recentes | 528 ms             | **6,7 ms** |
| Admin      | mensagens de 200 conversas  | **9,2 s**          | **40 ms**  |
| Supervisor | mensagens de 200 conversas  | —                  | 19 ms      |
| Vendedor   | 200 conversas               | **13 s** (timeout) | 1,4 s      |

**Quem vê o quê não muda.** Conferi o antes e o depois com 7 perfis (admin, vendedor, supervisor, inativo, sem vínculo, sem sessão etc.): o resultado é idêntico. A nova função que calcula "empresas que eu posso ver" deu 0 divergências em 300 usuários. O vendedor ainda leva 1,4 s porque a regra "conversa de lead meu" é checada linha a linha. Isso está nos próximos passos.

## 4. Gargalos e correções

### Corrigidos em PR (prontos para revisão, nenhum foi para produção)

| PR                                                                 | O que resolve                                                                                                                                          | Área sensível?                |
| ------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------- |
| [#527](https://github.com/yattatecnologia/eva-disparador/pull/527) | Índices: fila do WhatsApp, OTP, portal, financeiro, CRM, outbox e FKs. Migration `20261020010000`, escopo `eva_escala_indices_20261019` (só migration) | Não                           |
| [#531](https://github.com/yattatecnologia/eva-disparador/pull/531) | RLS avaliada uma vez por consulta, mesmo acesso. Migration `20261020010100`, escopo `eva_escala_rls_20261019` (só migration)                           | **Sim (RLS): revisão humana** |
| [#535](https://github.com/yattatecnologia/eva-disparador/pull/535) | Agendador roda os robôs em paralelo; o Asaas lento não trava WhatsApp, áudio e OTP                                                                     | Runtime                       |
| [#537](https://github.com/yattatecnologia/eva-disparador/pull/537) | Compressão no proxy (o portal ia sem compressão no celular), rotação de logs, limites de memória/CPU dos containers                                    | **Sim (deploy)**              |
| [#540](https://github.com/yattatecnologia/eva-disparador/pull/540) | A lista de bloqueio do WhatsApp era lida só até 1.000 números; o resto podia receber mensagem                                                          | Conformidade                  |
| [#542](https://github.com/yattatecnologia/eva-disparador/pull/542) | Inbox: 500 conversas mais recentes, selos coerentes com a lista, recarga agrupada                                                                      | Não                           |
| [#550](https://github.com/yattatecnologia/eva-disparador/pull/550) | O agente do WhatsApp usava as 50 **primeiras** mensagens como contexto; agora usa as 50 mais recentes                                                  | Não                           |
| [#551](https://github.com/yattatecnologia/eva-disparador/pull/551) | Pacote inicial do site: telas v11 e markdown sob demanda. **2.066 KB → 919 KB** (gzip 592 → 276 KB)                                                    | Não                           |
| [#552](https://github.com/yattatecnologia/eva-disparador/pull/552) | Timeout nas chamadas externas que podiam travar sem fim (portal-session 10 s, LSX 20 s, MCP 30 s, PIX Asaas 15 s)                                      | Não                           |
| [#553](https://github.com/yattatecnologia/eva-disparador/pull/553) | Logs e Transferências contam as mensagens no banco (1 requisição em vez de até 11; antes, depois de 1.000 linhas, as contagens apareciam como 0)       | Não                           |
| [#554](https://github.com/yattatecnologia/eva-disparador/pull/554) | Portal: "Carregando…" em vez de tela branca enquanto o app baixa                                                                                       | Não                           |

Já estava corrigido no main por outra sessão: o webhook do Asaas respondia erro à reentrega de evento já processado ([#501](https://github.com/yattatecnologia/eva-disparador/pull/501)).

### Ainda não corrigidos (em ordem de prioridade)

1. **OTP do paciente e IP.** Sem a variável `EVA_PATIENT_AUTH_TRUSTED_IP_HEADER=x-real-ip`, todos os pacientes aparecem com o mesmo IP ("unknown") e **dividem a cota de 20 códigos por hora**. No lançamento, o primeiro acesso para. É **configuração do dono** no `runtime.env` de produção.
2. **LSX (ativar e inativar vidas).** São 25 vidas por minuto, uma de cada vez, com 8 a 9 chamadas à LSX por vida. Não há tratamento de limite de taxa (429) nem espera entre tentativas.
   - Uma prefeitura de 5.000 vidas leva **cerca de 3,3 horas**; 10 prefeituras, **cerca de 33 horas**.
   - Pior: a cobertura pós-paga vence no fim do mês, então **todas as vidas pós-pagas precisam ser regravadas no dia 1º**.
   - A busca do lote percorre todos os vínculos a cada minuto (com 60 mil, cerca de 60 s de banco por rodada sem trabalho nenhum).
   - Correção: guardar a lista de tags, rodar 4 a 5 em paralelo com limite de taxa, usar fila "o que mudou" em vez de varrer tudo, e validade pós-paga = fim do mês + carência.
3. **Cadastro das vidas da prefeitura.** O cadastro aceita um CPF por chamada e devolve a lista inteira a cada vez. Para 5.000 vidas são 5.000 chamadas, com trabalho que cresce ao quadrado. Correção: importação em lote (um RPC com a lista de CPFs).
4. **Campanhas do WhatsApp.** São **10 mensagens por minuto no total** (1 por campanha por minuto, até 10 campanhas), cerca de 14 mil por dia. 500 mil mensagens levariam ~35 dias. Também há o teto de 200 por chip por dia, o ritmo é por campanha e não por chip, e a checagem de duplicado só olha 2.000 enviados. Correção: ritmo por chip, vários envios por rodada e colocar a fila `eva-queue` (já pronta, não está no ar) como despachante único.
5. **Asaas.** A caixa de eventos processa 25 eventos por minuto, uma rodada por minuto. Num vencimento de 60 mil boletos (cerca de 180 mil eventos), a fila leva **cerca de 5 dias** para esvaziar. Além disso, eventos que chegam antes da hora ficam presos para sempre. Correção: rodar em laço até esvaziar (limite 100), marcar na chegada os tipos que não são pagamento e reprocessar os presos.
6. **Primeiro acesso por WhatsApp.** São 10 códigos por minuto, saindo de um único chip. 5.000 pessoas no mesmo dia esperam até ~8 horas. Correção: lote maior, acordar o robô na hora e espalhar por vários chips.
7. **Respostas automáticas:** o agendador pede 1 resposta por vez a cada 5 s, ou seja, 12 por minuto no caminho de reprocessamento. Depois do #535, dá para aumentar com segurança.
8. **RLS do vendedor** (1,4 s): trocar `can_access_crm_conversation` linha a linha por "conversas dos meus leads" calculado uma vez. Também mudar o filtro do Realtime do CRM, que no modo "todos os funis" não tem filtro.
9. **Servidor (BFF):**
   - É um único processo Node e usa 1 dos 16 núcleos. Correção: 2 réplicas atrás do Caddy com checagem `/healthz`.
   - O Docker não reinicia container "unhealthy". Correção: o mesmo esquema de réplicas.
   - Timeouts: LSX, portal-session, MCP e PIX corrigidos no #552; ainda faltam UAZAPI (`device-create-instance`, `uazapi-list-instances`, `check-webhook`) e `process-message`.
   - O `createClient` do Supabase por requisição custa 135 µs (medido); não vale mexer.
   - O rate limit do Traefik conta os arquivos estáticos e pode bloquear pacientes atrás do mesmo IP da operadora (CGNAT).
   - O Traefik pode repetir POST.
10. **Portal do paciente:**
    - A tela fica branca até o JavaScript carregar (`ClientOnly fallback={null}`).
    - O pacote inicial caiu de 2,07 MB para 0,92 MB no #551. Ainda dá para separar a casca da equipe (`LegacyApp`, guards do CRM/Financeiro) do portal.
    - Tela de "carregando" no lugar da tela branca: #554.

## 5. O que o dono precisa comprar ou configurar

| Item                 | Recomendação                                                                                                                                              | Custo aproximado           | Quando                     |
| -------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------- | -------------------------- |
| Banco Supabase       | Subir de **Micro → Medium** (4 GB RAM, 120 conexões diretas, 600 no pooler)                                                                               | ~US$ 60/mês (hoje ~US$ 10) | **Antes do lançamento**    |
| Banco Supabase       | **Large** (8 GB, 160/800) quando passar de ~30 mil clientes ativos ou com as campanhas no volume cheio                                                    | ~US$ 110/mês               | Depois, conforme o uso     |
| Backup               | Ligar o **PITR de 7 dias** (exige banco Small ou maior). Os backups diários do Pro guardam 7 dias, mas não voltam para um minuto exato                    | ~US$ 100/mês               | **Antes do lançamento**    |
| Teste de restauração | Restaurar um backup num projeto ou branch de teste e conferir                                                                                             | Tempo da equipe            | Antes do lançamento        |
| Auth                 | Trocar as conexões do Auth de "10 fixas" para percentual (aviso do advisor)                                                                               | Grátis (painel)            | Junto com a troca do banco |
| Configuração         | `EVA_PATIENT_AUTH_TRUSTED_IP_HEADER=x-real-ip`                                                                                                            | Grátis                     | **Antes do lançamento**    |
| Monitoramento        | Uptime externo (UptimeRobot, BetterStack ou Healthchecks) em `/readyz` do CRM e do portal, com alerta no WhatsApp/e-mail; Sentry (ou GlitchTip) no portal | Grátis a ~US$ 30/mês       | Antes do lançamento        |
| VPS                  | A atual (16 vCPU, 62 GB) sobra. Não comprar outra agora; usar 2 réplicas do web nela                                                                      | —                          | —                          |
| Edge functions       | O Pro inclui 2 milhões de chamadas por mês. O agendador sozinho faz cerca de 1 a 2 milhões (vários robôs a cada 5 s); o excedente custa ~US$ 2 por milhão | Baixo                      | Acompanhar no painel       |

Preços e limites conferidos na documentação do Supabase em 18/10/2026:

- [Compute and Disk](https://supabase.com/docs/guides/platform/compute-and-disk)
- [PITR](https://supabase.com/docs/guides/platform/manage-your-usage/point-in-time-recovery)
- [Backups](https://supabase.com/docs/guides/platform/backups)

## 6. Capacidade estimada

Depois dos PRs, com o banco Medium e a VPS atual:

| Parte                                 | Aguenta                                                                                 | Limite seguinte                                                                     |
| ------------------------------------- | --------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| Banco: cadastro e consultas do portal | 60 mil titulares + 120 mil dependentes com folga (consultas principais abaixo de 30 ms) | Memória: ~1,5 a 3 GB de dados no 1º ano; o Medium cobre, o Large dá margem          |
| Equipe no CRM/Inbox ao mesmo tempo    | algumas centenas (admin/supervisor em ms; vendedor ~1 s até o item 8)                   | RLS do vendedor e Realtime                                                          |
| Conexões                              | 600 no pooler (Medium)                                                                  | Realtime: cota de conexões simultâneas do Pro (conferir no painel; da ordem de 500) |
| Envio de campanhas WhatsApp           | **10/min** (sem o item 4)                                                               | Código do disparador; depois, os chips (200/dia por chip)                           |
| Ativação na LSX                       | **25 vidas/min** (sem o item 2)                                                         | Código + limite da LSX                                                              |
| Pagamentos Asaas                      | **25 eventos/min** (sem o item 5)                                                       | Código da caixa de eventos                                                          |
| Primeiro acesso (OTP)                 | **10/min**, 1 chip (sem o item 6)                                                       | Código + 1 chip                                                                     |
| Servidor web                          | ver seção 7 (teste local)                                                               | 1 processo; com 2 réplicas, o dobro                                                 |

Para os contratos municipais, os itens 2, 3 e 6 da seção 4 são obrigatórios antes de ativar uma prefeitura de milhares de vidas.

## 7. Servidor (BFF) e portal: teste local

Build de produção (`vite build`) rodando localmente com `node .output/server/index.mjs`. O teste de carga usou autocannon por 15 s em cada rota, sem Supabase (as rotas que dependem do banco respondem erro rápido).

| Rota                          | Conexões | Requisições/s | p50    | p99    | Observação                           |
| ----------------------------- | -------- | ------------- | ------ | ------ | ------------------------------------ |
| `/healthz`                    | 100      | 3.409         | 26 ms  | 93 ms  | —                                    |
| `/` (casca SSR)               | 100      | 726           | 133 ms | 229 ms | —                                    |
| `/assets/index-….js` (2,1 MB) | 50       | 94            | 568 ms | 938 ms | 189 MB/s servidos **sem compressão** |
| `/api/patient-auth/session`   | 100      | 3.482         | 28 ms  | 52 ms  | Sem banco: mede só o Node            |

- **Memória:** pico de 339 MB e 231 MB depois do teste, sem sinal de vazamento. **CPU:** 55 s de CPU em ~60 s de carga, ou seja, **1 núcleo saturado**. É um único processo Node e a VPS tem 16 núcleos; daí a recomendação de 2 ou mais réplicas.
- **Pacote do portal:** o JS principal (`index-*.js`) tem **2,07 MB**, que viram **592 KB com gzip** (477 KB com brotli/zstd). O CSS tem 163 KB (25 KB com gzip). No total são 4,3 MB em 96 arquivos (1,3 MB com gzip).
  - O servidor local confirmou: o arquivo sai **sem `Content-Encoding`** mesmo quando o navegador aceita gzip. O cache (`max-age=31536000, immutable`) está correto.
  - Num celular em 3G (~1 Mbps), o primeiro acesso cai de **~18 s para ~5 s** com a compressão do PR #537.
- **Depois do #551:** o `index-*.js` caiu para **919 KB (276 KB com gzip)**. As 75 telas v11 e o `react-markdown` passaram para pedaços carregados sob demanda (226 arquivos no total).

## 8. Dia do lançamento: o que olhar

1. **Uptime:** `/readyz` do CRM e `/releasez` do portal respondendo, com alerta em 1 minuto.
2. **Banco (painel do Supabase):** CPU < 70%, memória, conexões do pooler e "statement timeout" nos logs (deve ser zero).
3. **Filas, a cada 15 min no 1º dia** (consultas de leitura):
   - `agent_message_jobs` com `status='pending'` há mais de 5 min;
   - `private.eva_finance_asaas_event_inbox` com `status='PENDING_PROCESSING'`;
   - desafios de OTP em `PENDING_DELIVERY`;
   - reconciliações LSX em `UNKNOWN`.
4. **Agendador:** `docker ps` saudável e log sem `agendador_job_falhou` repetido.
5. **Chips:** saúde e uso diário (teto de 200 por chip).
6. **Disco da VPS** e tamanho dos logs do Docker (o #537 limita).
7. **Asaas:** painel de webhooks sem fila pausada.

**Error budget sugerido:** portal e login com 99,5% de disponibilidade por mês (~3,6 h). Fila de respostas do WhatsApp com 95% das respostas em menos de 2 min. OTP entregue em menos de 2 min para 95% dos pedidos.

## 9. Avisos

- **Nada foi publicado em produção por esta sessão.** As duas migrations seguem o fluxo de escopo do repo: CI verde no main, preview remoto e autorização do dono por SHA.
- **Estado final (19/10):** #527 (índices), #531 (RLS) e #535 (agendador) entraram no main pela integração #567, com arquivos idênticos aos dos PRs; os três PRs só precisam ser fechados. #540, #542, #550, #551, #552, #553 e #554 foram mesclados. O **#537** (compressão no proxy, rotação de logs e limites dos containers) continua aberto, verde e sem conflito, esperando a decisão do dono (terça).
- As medições locais rodaram num notebook Windows. Os tempos absolutos variam, mas a comparação antes/depois usa a mesma máquina e os mesmos dados.
- Três funções auxiliares de RLS foram simplificadas (stub) no banco local: `user_can_access_device`, `eva_patient_principal_classified` e `eva_patient_auth_eligible`. Os números do vendedor são aproximados; os de admin e supervisor usam as funções reais de produção.
