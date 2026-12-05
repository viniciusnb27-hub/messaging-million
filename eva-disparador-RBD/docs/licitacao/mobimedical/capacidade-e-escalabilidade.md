# MobiMedical: capacidade e escalabilidade (licitação de Almirante Tamandaré/PR)

Para a comissão de licitação, o dono e a TI. Responde: **a plataforma aguenta 20 vezes a
necessidade do município, com qual configuração e a que custo?** Medido em 23/10/2026 na
homologação (`tvgxoxlpdpwxbndlncdy`, volume 1x e carga HTTP) e num Postgres 17 descartável na VPS
com o volume 20x completo, sempre com dados fictícios. Nada rodou na produção.

## 1. Conclusão

**Hoje, sem as correções deste PR, a MobiMedical aguenta 1x, mas não aguenta 20x em nenhum
plano do Supabase.** Cinco consultas do portal cresciam com o tamanho da base. Com o volume 20x carregado (2,5
milhões de vidas), a tela de saúde custava **5,6 s** de banco por chamada, a compra **4,6 s** e o
financeiro **2,6 s**, perto do limite de 8 s do banco. Nenhuma máquina maior resolve isso.

**Com as correções deste PR (no mesmo volume 20x: tela de saúde 5,8 ms, compra 17 ms, financeiro
6 ms), a plataforma aguenta 20x Almirante Tamandaré (2,5 milhões de vidas)
nesta configuração:**

| Peça                  | Hoje                                                 | Para 20x                                                                                                                        | Custo/mês (estimado)          |
| --------------------- | ---------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- | ----------------------------- |
| Banco (Supabase)      | Micro: 2 vCPU compartilhada, 1 GB                    | **2XL: 8 vCPU dedicadas, 32 GB**                                                                                                | US$ 410 (hoje US$ 10)         |
| Disco do banco        | ~8 GB                                                | 50 GB                                                                                                                           | ~US$ 5                        |
| Portal (BFF Node)     | 1 processo (1 vCPU) na VPS Contabo                   | 3 réplicas atrás do Traefik na instância AWS                                                                                    | incluso abaixo                |
| Servidor do app       | VPS Contabo na França (~200 ms por chamada ao banco) | AWS EC2 sa-east-1, mesma região do banco (desenho do PR #711): t4g.medium no 1x; 4 vCPU/16 GB (t4g.xlarge ou c7g.xlarge) no 20x | ~US$ 50 (1x) · ~US$ 170 (20x) |
| Login (Supabase Auth) | limite padrão por IP                                 | limite de login por IP elevado no painel do Auth                                                                                | R$ 0                          |
| WhatsApp              | 1 chip (UAZAPI)                                      | API oficial (Cloud API) com modelos aprovados                                                                                   | por mensagem (Meta)           |
| Página de planos      | servida pelo app                                     | CloudFront ou Cloudflare na frente (cache da página e dos arquivos)                                                             | US$ 0–20                      |

**Resumo em uma frase:** aguenta **20x** com **banco 2XL + 3 réplicas do portal + app na AWS
sa-east-1 (São Paulo)**, por cerca de **US$ 420/mês de banco** (contra US$ 10 hoje) mais **~US$ 170/mês de AWS**.
Para **1x**, basta o banco **Medium (US$ 60/mês)** e as correções deste PR. Os preços do
Supabase são da tabela pública ([supabase.com/pricing](https://supabase.com/pricing)) e
precisam ser conferidos no painel de cobrança. Subir de plano é decisão do dono.

O que ainda precisa de trabalho fora deste PR está na seção 7, com custo.

## 2. Dimensionamento: o que é 1x e 20x

Premissas conservadoras (puxam o número para cima). Fonte de cada uma ao lado.

| Grandeza                      | Premissa                                                                                                                            | 1x                         | 20x                       |
| ----------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- | -------------------------- | ------------------------- |
| População                     | IBGE, estimativa 2025 (Censo 2022: 119.825) ([IBGE Cidades](https://www.ibge.gov.br/cidades-e-estados/pr/almirante-tamandare.html)) | 125.861                    | 2.517.220                 |
| Vidas cobertas                | 100% da população (teto do contrato municipal)                                                                                      | 125.861                    | 2.517.220                 |
| Titulares (quem tem contrato) | 1,95 vida por titular: mistura 40% individual, 25% duplo, 35% familiar; IBGE 2022: 2,79 moradores por domicílio no Brasil           | 64.544                     | 1.290.882                 |
| Cadastros no dia de pico      | campanha de adesão: 5% das vidas num dia; 15% do dia na hora de pico                                                                | 6.293/dia · 944/h · 0,26/s | 125.860/dia · 5,2/s       |
| Logins por dia                | 10% das vidas entram por dia; 15% na hora de pico                                                                                   | 12.586/dia · 0,52/s        | 251.720/dia · 10,5/s      |
| Operações no portal logado    | 5 chamadas por visita (tela inicial)                                                                                                | 2,6/s                      | 52/s                      |
| Consultas de telemedicina     | 3,1 consultas por habitante/ano (Demografia Médica 2023, dado de 2019), 30% por telemedicina                                        | 9.754/mês                  | 195.080/mês               |
| Cobranças PIX                 | 1 por titular por mês                                                                                                               | 64.544/mês                 | 1.290.882/mês             |
| Webhooks do Asaas             | 3 eventos por cobrança; 30% das cobranças no dia de vencimento, metade numa hora                                                    | 193.632/mês · rajada 8/s   | 3,9 mi/mês · rajada 161/s |
| Mensagens de WhatsApp         | OTP de cadastro e de aparelho novo, aviso de consulta, aviso e recibo de cobrança (seção 7.4)                                       | ~318 mil/mês               | ~6,4 mi/mês               |

Os testes usam essas taxas de pico como alvo (arquivo `tests/load/mobimedical/k6/lib.js`).

## 3. Metodologia

Tudo reproduzível pelo kit `tests/load/mobimedical/` (README lá dentro).

1. **Volume de dados.** Gerador SQL (`sql/20_volume.sql`) grava na homologação os mesmos formatos
   que o checkout real grava (titular, dependentes, contrato, 3 meses de faturas, pagamentos,
   recebíveis, eventos do Asaas, vagas, vínculos, cobertura clínica, contas e sessões do portal).
   Na homologação: **66.544 titulares e 129.800 vidas** (1x completo + uma coorte para o k6), **2,6
   milhões de linhas**, 1,3 GB, 3 meses de faturas. O 20x não coube no disco da homologação: o
   primeiro lote grande encheu o disco com WAL e o Supabase pôs o banco em somente leitura por 16
   minutos (21:37–21:53 UTC). **O 20x completo foi carregado num Postgres 17 descartável na VPS**
   (imagem Supabase 17.6, as 668 migrations do repositório aplicadas, 665 sem erro; as 3 que falham
   são do GestorFlow e não tocam a MobiMedical; seed da homologação; dados em memória, 4 vCPU,
   container apagado no fim): **1.290.882 titulares, ~2,52 milhões de vidas, 1 mês de faturas, 17 GB**.
2. **Tempo de banco por operação** (`sql/30_medir.sql`). Cada RPC do portal roda dentro do Postgres
   com o mesmo papel (`authenticated`), a mesma sessão nativa (`session_id` + prova do aparelho) e
   o mesmo portão que o PostgREST aplica, sorteando pacientes da base inteira (cache frio, como na
   vida real). Mede p50/p95 por chamada.
3. **Carga HTTP no Supabase real** (k6 na VPS, container com `--cpus=2`): login no Auth + as 5 RPCs
   da tela inicial pelo PostgREST, nas taxas de 1x e 20x.
4. **Carga no servidor do portal** (BFF Node): a imagem de produção sobe num container isolado
   (rede docker interna, sem porta publicada, 1 vCPU) apontada para um Supabase simulado
   (`sim/supabase-sim.mjs`) que responde com latência fixa: 200 ms (VPS na França → banco em São
   Paulo, medido) ou 5 ms (mesma região). OTP e Asaas também simulados.
5. **Correções testadas sem aplicar.** Cada correção rodou dentro de uma transação desfeita no
   fim (`ROLLBACK`), comparando o resultado antigo e o novo para os mesmos pacientes. A homologação
   continua sem as correções até o PR ser aprovado.

O Postgres descartável guarda tudo em memória (tmpfs): os números 20x valem como "cache
quente", que é o caso de um banco com RAM para a base (2XL). Limites do método: o servidor do portal (BFF) não foi medido contra o banco real, porque a chave de
serviço da homologação não sai do fluxo oficial de deploy; ele foi medido contra o simulador e o
banco foi medido direto (anon + JWT de paciente fictício). O banco da homologação também é Micro (1 GB), então os números de "cache
frio" são piores que num banco com memória para a base toda. O k6 roda de um só IP, que é
justamente o que expôs o limite de login (seção 4.4).

## 4. Resultados

### 4.1 Tempo de banco por chamada (1x, cache frio, p50)

![Tempo de banco por RPC, antes e depois](grafico-rpc-antes-depois.svg)

| Chamada (quem chama)                                 |      Antes |    Depois | O que era                                                      |
| ---------------------------------------------------- | ---------: | --------: | -------------------------------------------------------------- |
| `eva_clinic_patient_readiness` (tela de saúde)       | **410 ms** | **20 ms** | varria a caixa do Asaas e todos os contratos da empresa (2x)   |
| `eva_patient_plan_financial_context` (financeiro)    |     178 ms |     35 ms | varria todos os contratos da empresa                           |
| `eva_patient_plan_self_context` (planos)             |      64 ms |     23 ms | testava a aprovação de cada oferta dentro do plano da consulta |
| `eva_patient_public_plan_catalog` (página de planos) |      65 ms |      9 ms | idem                                                           |
| `eva_client_payment_snapshot` (pagamentos)           |      20 ms |     12 ms | —                                                              |
| `eva_client_health_snapshot`                         |       7 ms |      9 ms | já usava índice                                                |
| `eva_clinic_patient_self_context`                    |       5 ms |      4 ms | já usava índice                                                |
| Portão do portal (toda requisição)                   |      11 ms |     11 ms | índice; o custo é leitura de disco (cache frio do Micro)       |
| Comando `session` do BFF (2x por chamada)            |      18 ms |     18 ms | idem                                                           |
| Compra: `eva_patient_plan_prepare`                   |     308 ms |     19 ms | mesma varredura da cobertura                                   |
| Compra: claim + context / finish                     |  10 / 3 ms | 10 / 3 ms | —                                                              |
| Webhook: receber o evento                            |     0,5 ms |    0,5 ms | —                                                              |
| Webhook: processar (worker)                          |      75 ms |     19 ms | procurava estorno sem índice                                   |

Equivalência: com as correções, **0 diferenças** em 208 pacientes sorteados (176 pagantes,
dependentes e os 8 pacientes do seed) e nos 7 planos do catálogo.

Com o cache quente (os mesmos 50 pacientes repetidos), o portão cai para 2 ms e as RPCs pequenas
para ~2 ms: a diferença é só memória. Num banco com RAM para a base, a maior parte do custo de
"cache frio" some.

### 4.2 Volume 20x medido (Postgres descartável, 2,5 milhões de vidas, p50)

| Chamada                                                   |      Antes |     Depois |
| --------------------------------------------------------- | ---------: | ---------: |
| Tela de saúde (`readiness`)                               |   5.617 ms |     5,8 ms |
| Compra (`prepare`)                                        |   4.637 ms |      17 ms |
| Financeiro (`financial_context`)                          |   2.625 ms |     6,2 ms |
| Webhook Asaas (processar, por evento)                     |     453 ms |      62 ms |
| Página de planos (catálogo, +1 mi eventos no livro-razão) |      62 ms |      12 ms |
| Planos do paciente (`self_context`)                       |      39 ms |      16 ms |
| Portão do portal / comando `session`                      | 1,6 / 6 ms | 2,1 / 7 ms |

O financeiro ainda custava 198 ms no 20x com as quatro primeiras correções: a junção com a
intenção de checkout não tinha índice em `contract_id`. O quinto índice (seção 5) leva a 6,2 ms.
O webhook não varre tabela no 20x (menos de 2 mil tuplas lidas por 30 eventos); os 62 ms são custo
fixo por evento (gatilhos e lançamentos), não crescem com a base.

### 4.3 Como cada custo cresce com a base (EXPLAIN)

| Consulta                                            | Antes (1x)                                                                | Depois                               | Em 20x, antes (medido)                                 |
| --------------------------------------------------- | ------------------------------------------------------------------------- | ------------------------------------ | ------------------------------------------------------ |
| Estorno do Asaas (`normalized_event->>'paymentId'`) | `Parallel Seq Scan`, 183.272 linhas, 10.781 páginas, 76 ms                | `Index Scan`, 4 páginas, 0,6 ms      | tela de saúde 5,6 s                                    |
| Contrato do paciente (`source_lead_id OR vaga`)     | varre os 64.544 contratos da empresa, ~70 ms por chamada                  | 2 `Index Scan` (lead e vaga), 2,4 ms | financeiro 2,6 s, compra 4,6 s                         |
| Oferta aprovada (`eva_event_ledger.causation_id`)   | com +200 mil eventos no livro-razão: 318 ms por plano (7 planos por tela) | 5 ms por plano (índice novo)         | depende do plano escolhido; 5 → 1 ms com +1 mi eventos |

Com essas três varreduras, a tela de saúde passa do limite de 8 s do `authenticator` antes de
20x e o paciente recebe erro. Depois das correções, as três viram busca por índice: o custo
fica praticamente igual em 1x e em 20x (a árvore do índice ganha um nível).

### 4.4 Supabase real pela internet (k6 na VPS)

| Teste                                        | Taxa         | Resultado                                                                                           |
| -------------------------------------------- | ------------ | --------------------------------------------------------------------------------------------------- |
| Rede VPS → Supabase (`/auth/v1/health`)      | 1/s          | p50 194 ms, p95 529 ms: é a distância França → São Paulo                                            |
| Login (Auth, senha) + 5 RPCs, 1x             | 0,55 login/s | **60 de 179 logins recusados com 429** (limite de login por IP do Auth); RPC p50 221 ms, p95 699 ms |
| Login + 5 RPCs, 20x                          | 10,5 login/s | **1.889 de 2.161 logins recusados (87%)**                                                           |
| Tela de saúde (`readiness`) no 1x            | —            | p50 649 ms, p95 1.268 ms (≈ 450 ms de banco + rede)                                                 |
| Só RPCs do portal (tokens reusados), 1x      | 2,6 RPC/s    | 0% de erro; p50 225 ms, p95 842 ms (p50 ≈ a rede)                                                   |
| Só RPCs do portal, 20x, **sem as correções** | 52 RPC/s     | **Micro colapsa: 74% de falhas, mediana 60 s (timeout do k6), 5.514 requisições descartadas**       |

**Achado crítico: o limite de login por IP do Supabase Auth.** O BFF do portal faz o login de
todos os pacientes a partir do IP da VPS. Para o Auth, é um único cliente: depois de ~120 logins
em poucos minutos, ele devolve 429 para todo mundo. Isso derruba o login **já no 1x** do dia de
campanha. Correção sem código: elevar o limite de "sign-ins" por IP no painel do Auth (o padrão é
um balde por 5 minutos) e, depois, fazer o BFF informar o IP real do paciente ao Auth.

### 4.5 Servidor do portal (BFF Node), contra o Supabase simulado

![Latência do BFF](grafico-bff-latencia.svg)

| Cenário (1 processo Node, 1 vCPU) | Login p95 | RPC do portal p95 | Página de planos p95 | Erros | CPU do BFF |
| --------------------------------- | --------: | ----------------: | -------------------: | ----: | ---------: |
| 1x, banco a 200 ms (como hoje)    |    641 ms |          1.470 ms |                25 ms |    0% |       ~45% |
| 20x, banco a 200 ms               |    860 ms |          1.850 ms |               125 ms |    0% |      ~100% |
| 20x, banco a 5 ms (mesma região)  |    265 ms |            350 ms |               108 ms |    0% |      ~100% |
| Rampa até 40x, banco a 5 ms       |     55 ms |             89 ms |                26 ms |    0% |      ~100% |

Leituras:

- **Cada chamada do portal faz 7 idas ao Supabase em sequência** (sessão, usuário, portão, RPC e
  de novo sessão, usuário e portão). Com o banco a 200 ms, isso sozinho dá ~1,4 s por clique.
  Com app e banco na mesma região (5 ms), cai para ~50 ms. **Mover o app para a AWS sa-east-1 (decisão do dono, PR #711) é a
  melhoria de experiência mais barata.**
- **Um processo Node satura no 20x** (CPU em 100%, p95 sobe). Três réplicas dão folga de 3x; a
  VPS tem 16 vCPU e hoje a produção não tem limite de CPU por container.
- A página de planos é leve (cache de 5 min do catálogo) e pode ir para a CDN.

## 5. O que este PR corrige

Migration `supabase/migrations/20261023200000_eva_mobimedical_capacidade_portal.sql` (só aditiva
e troca de corpo de função, sem mudança de permissão), pgTAP
`supabase/tests/database/eva_mobimedical_capacidade_portal.test.sql`:

1. Índice `private.eva_finance_asaas_inbox_payment_id_idx (empresa_id, account_ref,
normalized_event->>'paymentId')`: a checagem de estorno da cobertura e o worker do Asaas deixam
   de varrer a caixa inteira.
2. Índice `public.eva_event_ledger_causation_idx (causation_id)`: a checagem de oferta e catálogo
   aprovados deixa de varrer o livro-razão.
3. `private.eva_patient_plan_financial_state_base`: mesmo predicado, mas sobre os candidatos
   achados por índice (contratos do lead e das vagas do cliente), em vez de um `OR` que varria
   todos os contratos da empresa.
4. `private.eva_patient_plan_current_offer_id`: plpgsql, testa a aprovação candidato a candidato na
   mesma ordem do `LIMIT 1` original.
5. Índice `private.eva_finance_checkout_intents_contract_idx (contract_id)`: a tela de financeiro
   deixa de varrer as intenções de checkout (achado no volume 20x).

Área sensível (financeiro/portal): pede revisão humana antes do trem.

## 6. Demanda de banco projetada

![Demanda de CPU do banco](grafico-demanda-banco.svg)

Demanda no pico = taxa de cada fluxo × tempo de banco por chamada (seção 4.1), somando o que o
BFF faz por clique (sessão 2x, portão 3x, usuário 2x). Valores em vCPU ocupadas no pico:

| Multiplicador | Antes (cache frio) | Depois (cache frio) | Depois (cache quente) |
| ------------: | -----------------: | ------------------: | --------------------: |
|            1x |               0,57 |                0,30 |                  0,14 |
|            2x |               1,67 |                0,61 |                  0,28 |
|            5x |               8,16 |                1,52 |                  0,70 |
|           10x |               29,6 |                3,03 |                  1,40 |
|           20x |              112,4 |                6,06 |                  2,81 |

Conferência com o volume 20x medido (seção 4.2, cache quente): por clique, 5 portões (2,1 ms),
2 comandos `session` (7 ms) e a RPC (média 5,5 ms) dão ~35 ms; 52 cliques/s + login, cadastro e
compra somam **~2,2 vCPU no pico**, abaixo da projeção de 2,8.

Fora do gráfico, o worker do Asaas: no máximo ~1 vCPU enquanto houver fila (ele processa um evento
por vez). Por clique do portal o banco gasta 108 ms depois da correção com cache frio (94 ms são
sessão, portão e usuário) e 45 ms com cache quente.

Regra de escolha: pico ≤ 60% das vCPUs e RAM para a base quente. Para 20x isso dá o **2XL**
(8 vCPU, 32 GB): ~3,5 vCPU no pico com cache quente, e a base de 3 meses (~25 GB) cabe quase
toda na memória. O XL (4 vCPU, 16 GB, US$ 210) só fica dentro da regra com a rajada do Asaas
limitada pelo worker (seção 7.3) e as melhorias do BFF (7.2).

## 7. O que falta, com custo

### 7.1 Infraestrutura (decisão do dono)

| Item                                                                        | Quando            | Custo/mês                                       |
| --------------------------------------------------------------------------- | ----------------- | ----------------------------------------------- |
| Banco Micro → **Medium** (4 GB)                                             | antes do 1x       | +US$ 50                                         |
| Medium → **2XL** (8 vCPU, 32 GB), por gatilho: CPU > 60% ou cache < 99%     | 5x a 20x          | +US$ 350 (total US$ 410)                        |
| Disco 8 → 50 GB e retenção de eventos do Asaas/livro-razão (12 meses)       | a partir de 5x    | ~US$ 5                                          |
| PITR (backup por ponto no tempo)                                            | antes do contrato | ~US$ 100 (tabela pública)                       |
| App na **AWS EC2 sa-east-1**: t4g.medium (1x, ~US$ 50) → 4 vCPU/16 GB (20x) | antes do contrato | ~US$ 170 no 20x (a conferir na calculadora AWS) |
| Cloudflare na frente do portal (página de planos e arquivos)                | antes da campanha | US$ 0 (Free) a US$ 20 (Pro)                     |
| Réplica de leitura do Supabase                                              | só acima de 20x   | igual ao tamanho do banco                       |

A Contabo não tem região no Brasil; por isso o app vai para a AWS sa-east-1 (desenho em `docs/infra/migracao-aws.md`, PR #711). O t4g.medium do desenho (2 vCPU com crédito de CPU) atende o 1x; no 20x, três réplicas do BFF somam ~3 vCPU contínuas no pico, então a instância sobe para 4 vCPU sem crédito (c7g.xlarge) ou t4g.xlarge em modo ilimitado. Valor estimado pela proporção com o t4g.medium do PR #711 (~US$ 48).

### 7.2 Portal (código, sem custo de infraestrutura)

- **3 réplicas do BFF** com limite de CPU por container (hoje 1 processo, sem limite).
- **Limite de login do Auth**: elevar no painel antes da campanha; depois, o BFF passa o IP real do
  paciente ao Auth para o limite valer por paciente e não pela VPS.
- **Menos idas ao banco por clique**: validar o JWT no próprio BFF (chave pública do Auth) em vez
  de `getUser` duas vezes, e não repetir sessão + portão depois de cada RPC (hoje 7 idas; dá para
  ficar em 3). Corta ~60% do tempo de banco por clique.

### 7.3 Asaas

- O worker processa 25 eventos a cada 5 s (≈ 5/s). Com o índice, cada evento custa 19 ms no 1x e
  62 ms no 20x (custo fixo, sem varredura), ou seja ~16 eventos/s por worker. No dia de vencimento
  do 20x chegam ~1,16 milhão de eventos: 1 worker leva ~20 h para drenar; 4 workers em paralelo
  (~4 vCPU enquanto houver fila), ~5 h. Nada se perde: o webhook só grava na caixa (0,5 ms) e
  responde 200. Recomendação: lote maior e workers em paralelo, e espalhar vencimentos pelo mês
  (hoje a premissa concentra 30% num dia). Medir de novo depois.

### 7.4 WhatsApp

~318 mil mensagens/mês em 1x e ~6,4 milhões em 20x (pico de ~14/s no dia de vencimento). Um chip
não oficial não sustenta isso sem risco de bloqueio. Para o contrato: **API oficial do WhatsApp
(Cloud API)** com modelos aprovados para OTP, aviso de consulta e cobrança, custo por mensagem pela
tabela da Meta para o Brasil (a conferir), e SMS como reserva do OTP.

### 7.5 Já apontado na auditoria do banco (23/10)

Polling de 5 s (26% do banco) e Realtime `postgres_changes` (31%) não afetam o portal do paciente,
mas competem pela mesma CPU. As mudanças A3 e A4 da auditoria liberam cerca de metade desse tempo antes de
subir de plano.

## 8. Como repetir

Ver `tests/load/mobimedical/README.md`. Resumo: carregar o volume com `carga.gerar` em lotes de
até 10 mil titulares (lotes maiores enchem o disco da homologação com WAL), medir com
`carga.medir`, rodar `rodar-bff.sh` e `rodar-supabase.sh` na VPS e limpar com `90_limpar.sql`.
Os dados fictícios desta medição continuam na homologação (ids `c4a0…`, ~1,3 GB) até o dono pedir
a limpeza.
