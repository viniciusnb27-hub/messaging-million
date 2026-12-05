# Bateria de funcionalidade e usabilidade — 23/10/2026

Teste de pré-contratação da Eva, feito como uma empresa faria antes de assinar. Oito frentes rodaram em paralelo. Código: `main` em `f09a9c0c`.

## 1. Resumo para o dono

- **O endereço `eva.yattatecnologia.com` não é a Eva** (PUB-01). Ele aponta para um site antigo no Lovable que fica girando para sempre. A Eva de verdade está em `crm.yattatecnologia.com`. Se o teste de hoje foi pelo `eva.*`, "nada funciona" vem daí.
- **O SPIN não respondeu por dois motivos.** O primeiro é o agente parado. O segundo é a autorização de resposta a campanha, vencida desde 09/09 (CRM-01). Os dois já foram contidos em produção.
- **O PIX falhou por causa de cliente duplicado no Asaas.** O mesmo erro tem mais quatro portas, inclusive a cobrança de venda feita pelo CRM (PAC-02, FIN-02). Há ainda uma trava separada: depois de uma falha, o paciente não consegue mais pagar (FIN-01).
- **Vendedor sem comissão e sem "retirar lead da fila"** (VEN-02). É um erro de código em três telas. A correção está no ramo `claude/bateria-bloqueantes-20261023`.
- **O que passou:**
  - isolamento entre vendedores, revendas e franquias;
  - banco fechado para acesso anônimo;
  - nenhum segredo no site;
  - preços públicos corretos;
  - textos em pt-BR sem erros;
  - moeda e celular no financeiro.

Por decisão do dono, o foco agora é só a Telemedicina MobiMedical: vender, receber e o cliente usar. Os achados de MobiPedidos, GestorFlow, Cruzeiro e Academy ficam registrados e estacionados (seção 5).

## 2. Como foi testado

| Frente                                      | Onde                                                                    | Como                                                                 |
| ------------------------------------------- | ----------------------------------------------------------------------- | -------------------------------------------------------------------- |
| Páginas públicas (SEO, desempenho, WCAG AA) | produção: `crm.*`, `paciente.*`, `eva.*`, só GET                        | Playwright, axe-core 4.10, celular 375×812 e desktop 1366×768        |
| Segurança básica (OWASP Top 10)             | produção passiva; homologação `tvgxoxlpdpwxbndlncdy` ativa              | curl, PostgREST com chave publicável, leitura de policies e GRANTs   |
| CRM/WhatsApp                                | provedor simulado; leitura de agregados e logs de produção              | vitest da área (316 testes) e simulação de webhooks uazapi/evolution |
| Portal do paciente                          | build local do `main` apontando para a homologação; produção só pública | Playwright, vitest da área (848 testes), leitura de RPCs             |
| EVA Flow, gestão (C-Level e supervisor)     | build local, homologação                                                | Playwright por papel                                                 |
| EVA Flow, vendas e canal                    | build local, homologação                                                | Playwright por papel e isolamento por URL e REST                     |
| Financeiro                                  | build local, homologação; leitura de produção                           | Playwright, vitest da área (355 testes)                              |
| Produtos                                    | código e homologação                                                    | interrompido pela mudança de foco                                    |

Limites do teste:

- Os endereços `crm-homolog` e `paciente-homolog` não existem: não há DNS nem container. Por isso o build do `main` rodou localmente (`localhost:8080`), apontando para o Supabase da homologação.
- O login exigiu contorno de CORS (VEN-01/GES-10).
- O login do paciente não foi testado de ponta a ponta. O OTP pelo WhatsApp é desligado na homologação e não há caminho de teste.
- Nenhuma chamada foi feita ao Asaas ou ao WhatsApp reais.
- A homologação está em `20261023110800`, atrás do `main`. Telas que dependem das migrations mais novas dão erro só lá (GES-09, VEN-06, FIN-13).
- Os relatórios detalhados por frente e as 539 evidências (prints e logs) estão na pasta de notas das sessões, `bateria-20261023/`, e não são versionados.

Gravidade:

- **BLOQUEIA VENDA**: cliente não consegue conhecer, comprar, pagar, entrar ou usar; dado vai para a pessoa errada; vendedor não consegue vender.
- **IMPORTANTE**: atrapalha a operação ou a confiança, mas existe saída.
- **MELHORIA**: polimento.

## 3. Bloqueiam venda (Telemedicina)

| id     | onde            | título                                                      | situação                                           |
| ------ | --------------- | ----------------------------------------------------------- | -------------------------------------------------- |
| PUB-01 | DNS             | `eva.yattatecnologia.com` serve o site antigo do Lovable    | decisão do dono (DNS)                              |
| CRM-01 | produção, dados | Resposta a campanha fica pendente para sempre               | contido em produção; código com o hotfix-inbound   |
| CRM-02 | código          | Frases comuns viram opt-out da empresa toda                 | frente 4 (WhatsApp)                                |
| CRM-03 | código          | Telefone fixo vira celular de outra pessoa                  | frente 4                                           |
| CRM-05 | banco           | Webhook duplicado cancela a resposta ao lead                | frente 4                                           |
| CRM-07 | código          | Limite 429 do provedor encerra o job sem enviar             | frente 4                                           |
| PAC-02 | código          | Cliente duplicado no Asaas trava o PIX do portal            | #718 cobre a escolha; outras portas com a frente 3 |
| FIN-01 | código e banco  | Depois de uma falha, o paciente não consegue mais pagar     | frente 3                                           |
| FIN-02 | código          | Cobrança de venda pelo CRM falha com CPF duplicado no Asaas | frente 3                                           |
| VEN-02 | código          | Comissão "Indisponível" e "retirar lead da fila" quebrado   | **corrigido neste ramo**                           |

### PUB-01 — `eva.yattatecnologia.com` não é a Eva

1. Abrir `https://eva.yattatecnologia.com` numa aba anônima e esperar 15 s.
2. **Esperado:** login da Eva. **Obtido:** spinner infinito; o console diz `Missing Supabase environment variable(s): SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY`.

Evidência:

- o DNS aponta para `185.158.133.1` (Lovable/Cloudflare), enquanto `crm.yattatecnologia.com` aponta para `75.119.151.19`, a VPS, com `/readyz` ok;
- o site tem o selo "Edit with Lovable" e `lang="en"`;
- print: `publicas-eva-yattatecnologia-com-desktop.png`.

Correção, a cargo do dono: apontar `eva` para a VPS ou redirecionar para `crm`. Se `eva.*` virar endereço da Eva, ele também precisa entrar:

- no Traefik (`deploy/traefik-eva-production.yml`);
- nas origens de `eva-auth-login`, que hoje são fixas no código (ver VEN-01).

Os achados de segurança SEC-01 a SEC-03 (sem CSP nem X-Frame-Options, `/package.json` exposto, metadados do Lovable) são desse mesmo site e somem com a correção.

### CRM-01 — resposta a campanha nunca é processada

1. Em produção, um lead responde a uma campanha do SPIN.
2. **Esperado:** resposta da IA. **Obtido:** o job `campaign_reply` em `agent_message_jobs` fica `pending` para sempre.

Causa:

- `private.eva_whatsapp_agent_reply_scopes` tinha um único escopo `campaign_reply` (bounded), e ele venceu em 2026-09-09 03:30Z;
- `claim_agent_message_jobs` exige escopo válido;
- não há alerta nem envio para "Sem atendente".

Situação: contido em produção pela sessão principal. Para a próxima campanha, o escopo nasce pelo botão "Autorizar respostas" em `/integracoes`. A rede de segurança no código (sem escopo, vai para o SPIN ou "Sem atendente" e gera alerta) ficou com o hotfix-inbound.

### CRM-02, 03, 05 e 07 — WhatsApp

Todos confirmados em simulação com provedor falso. Os passos, os payloads e os diffs propostos estão no relatório `crm-whatsapp.md`.

- **CRM-02:** "Me tira uma dúvida", "Dispenso o cartão" e "Não tenho interesse no plano familiar" geram supressão da empresa toda e fecham a conversa (`supabase/functions/_shared/optout.ts:64-69`).
- **CRM-03:** `551133334444` vira `5511933334444` e a resposta vai para um terceiro (`supabase/functions/_shared/phone.ts:5`; a mesma regra existe em SQL). Há 5 conversas suspeitas em produção.
- **CRM-05:** com `max_pending_jobs=1` (ativo em produção), um webhook duplicado cancela o job da própria mensagem (`enqueue_agent_message_job`, migration `20260911155057:120-142`).
- **CRM-07:** um 429 do provedor deixa o outbox `failed`; o retry trata isso como terminal e o job termina "succeeded" sem envio (`supabase/functions/_shared/messageDelivery.ts:551,652`).

### PAC-02 e FIN-02 — cliente duplicado no Asaas

1. Ter dois clientes no Asaas com o mesmo CPF/CNPJ, ou um deles apagado.
2. Portal: escolher o plano e pagar com PIX. **Obtido:** `ambiguous_customer` e "Tente novamente" em loop (`supabase/functions/_shared/finance-patient-subscription.ts:350`).
3. CRM: o vendedor gera a cobrança da venda. **Obtido:** `ambiguous_lookup` (`supabase/functions/_shared/finance-sale-checkout.ts:208-213`).

Os duplicados nascem de "consulta e depois cria", sem trava, em quatro lugares:

- `finance-sale-checkout.ts:208-232`;
- `asaas-nominal-pix/index.ts:294-312`, que pega o primeiro cliente mesmo apagado;
- `_shared/gestor/asaas-client.ts:329-356`;
- `finance-patient-subscription.ts:344-368`, quando dois checkouts correm ao mesmo tempo.

Proposta: reusar `selectAsaasPatientCustomer` (filtrar `deleted` e desempatar por `externalReference`) em todos os pontos, e no portal mostrar uma mensagem própria com saída para o WhatsApp da equipe.

### FIN-01 — falha no PIX trava o paciente para sempre

1. Uma assinatura falha (é o caso do teste do dono, `first_due_date = 2026-10-23`).
2. A partir de 24/10, nova tentativa: a Eva manda `nextDueDate` no passado.
3. Qualquer recusa 400 do Asaas num POST é tratada como "efeito externo possível" (`finance-patient-subscription.ts:160-171`). O pedido fica só em reconciliação, sem saída para o paciente.

Proposta:

- 400 ou 422 num POST significa que nada foi criado (`externalEffectPossible = false`); a mesma regra vale em `finance-sale-checkout.ts:109-115`;
- uma migration compensatória no `claim` de assinatura FAILED sem `provider_subscription_id` renova `first_due_date` para `greatest(due, hoje em Brasília)`.

### VEN-02 — `supabase.rpc` sem receptor

1. Entrar como vendedor e abrir Minhas vendas, ou abrir um lead da fila e clicar "Retirar da fila".
2. **Esperado:** o card de comissão e o lead atribuído. **Obtido:** comissão "Indisponível"; o MEI lê "gestor não definiu sua meta"; "retirar da fila" e "conferir conversas" falham antes de qualquer request.

Causa: `const rpc = supabase.rpc as …` perde o `this`, e `SupabaseClient.rpc` lê `this.rest`. Lugares:

- `src/lib/eva/seller-commission-client.ts:49`;
- `src/components/crm/LeadSheet.tsx:90`;
- `src/components/crm/lead-tabs/ConversationTab.tsx:199`.

A RPC responde bem no banco.

Correção neste ramo: `supabase.rpc.bind(supabase)`, como o resto do código já faz. A guarda `tests/unit/supabase-rpc-receiver-guard.test.ts` falha se alguém copiar `supabase.rpc` sem receptor de novo.

## 4. Importantes e melhorias (Telemedicina)

### Portal do paciente

| id                   | gravidade  | achado                                                                                                                                                                                                                                             |
| -------------------- | ---------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| PAC-03               | IMPORTANTE | O 1º PIX vence no mesmo dia; no dia seguinte, quem nunca pagou lê "Pagamento em atraso".                                                                                                                                                           |
| PAC-04               | IMPORTANTE | O texto do arrependimento de 7 dias diz "acesso até o fim do mês pago", mas o banco encerra na hora e não fala de reembolso.                                                                                                                       |
| PAC-05               | IMPORTANTE | Preços fixos no portal logado: se o catálogo mudar, o plano some.                                                                                                                                                                                  |
| PAC-06               | IMPORTANTE | Cadastro PJ sem caminho manual se a consulta de CNPJ cair.                                                                                                                                                                                         |
| PAC-07               | IMPORTANTE | O cadastro pede CPF e celular antes de mostrar link para a Política de Privacidade (LGPD).                                                                                                                                                         |
| PAC-08               | IMPORTANTE | Se o OTP não chegar, o paciente fica sem saída para o suporte.                                                                                                                                                                                     |
| PUB-03               | IMPORTANTE | A prévia do link do portal (WhatsApp/Google) mostra o título e a descrição do CRM (`src/routes/__root.tsx:66-97`).                                                                                                                                 |
| PUB-04               | IMPORTANTE | A página de planos cita a multa de 30% e não o arrependimento de 7 dias.                                                                                                                                                                           |
| PUB-05               | IMPORTANTE | Botões primários com contraste 3,29:1 (o mínimo AA é 4,5:1).                                                                                                                                                                                       |
| PUB-06               | IMPORTANTE | Rota inexistente no portal devolve o JSON cru `{"error":"not_found"}` (`src/server.ts:667-668`).                                                                                                                                                   |
| PUB-02               | IMPORTANTE | JS e CSS sem compressão (955 KB no portal); falta `encode zstd gzip` no proxy (`scripts/deploy-production-vps.sh:111-118`).                                                                                                                        |
| PAC-09…14, PUB-07…16 | MELHORIA   | Foco e `aria-invalid`; alvos de toque pequenos; `h1` em Privacidade e Termos; sitemap inválido; canonical e `og:url`; `no-store` em fontes; CLS 0,18; títulos genéricos; `mailto` do DPO; `robots.txt` liberando o login interno; soft 404 no CRM. |

### WhatsApp e CRM

| id        | gravidade  | achado                                                                                                     |
| --------- | ---------- | ---------------------------------------------------------------------------------------------------------- |
| CRM-13    | IMPORTANTE | "Não quero mais contato" e "Remove meu número" não viram opt-out (LGPD).                                   |
| CRM-14    | IMPORTANTE | O follow-up fecha a conversa com "parabéns"/"para minha família"; um 423 derruba o cron.                   |
| CRM-04    | IMPORTANTE | `@lid` e `status@broadcast` caem em "Sem atendente".                                                       |
| CRM-06    | IMPORTANTE | "SAIR" para chip sem agente não grava opt-out.                                                             |
| CRM-08    | IMPORTANTE | Na Evolution, imagem sem legenda, vídeo, documento e botões chegam vazios para a IA.                       |
| CRM-09    | IMPORTANTE | Uma recusa de política (423) desliga por 60 s todas as conversas do chip.                                  |
| CRM-10    | IMPORTANTE | Jobs pendentes desde 12/09 sem aviso; `processing` retomado sem teto.                                      |
| CRM-11    | IMPORTANTE | `chatid` numérico gera 500 e o provedor reenvia em loop; JSON inválido gera 500.                           |
| CRM-12    | IMPORTANTE | 5xx, timeout ou 200 sem id encerram o job sem resposta e sem aviso.                                        |
| CRM-15…18 | MELHORIA   | 203 conflitos de roteamento antigos; critério SQL × TS; homologação sem SPIN; timeout de teste no Windows. |

### EVA Flow, gestão

| id        | gravidade                 | achado                                                                                                                                                                                                                                     |
| --------- | ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| GES-01    | IMPORTANTE                | Empresa → Usuários aparece para C-Level sem admin: mostra "0 usuários", salvar dá 403 e o toast vem em inglês. Não há outro caminho para criar vendedor. A trava de admin está certa, porque a função lista usuários de todas as empresas. |
| GES-02    | IMPORTANTE                | C-Level e supervisor não conseguem reatribuir lead (só `/franquia` tem o campo).                                                                                                                                                           |
| GES-03    | IMPORTANTE                | Clientes busca só entre os 250 leads mais recentes.                                                                                                                                                                                        |
| GES-04    | IMPORTANTE                | Supervisão mostra "Atingimento 0,0% de R$ 0,00": a meta vem fixa em zero e não há tela de meta.                                                                                                                                            |
| GES-05    | IMPORTANTE                | A Diretoria não vê vendas da empresa nem do dia ("Vendas" leva a "Minhas vendas").                                                                                                                                                         |
| GES-06    | IMPORTANTE, área sensível | O supervisor lê pela API telefone e e-mail de todos os leads da empresa (`crm_lead_identities_member_select`). Pede revisão humana.                                                                                                        |
| GES-07    | IMPORTANTE, área sensível | O supervisor abre por URL telas da empresa inteira (`/crm`, `/campaigns`, `/reports`, `/financeiro`…).                                                                                                                                     |
| GES-11    | IMPORTANTE                | "Oportunidades abertas" deixa de fora os leads qualificados (7 em vez de 10).                                                                                                                                                              |
| GES-12…17 | MELHORIA                  | Status em inglês; rótulos trocados; "Credenciais invalidas" sem acento; valor cortado a 1366 px; BI lento; 404 confuso.                                                                                                                    |

### EVA Flow, vendas e canal

| id        | gravidade  | achado                                                                                                                      |
| --------- | ---------- | --------------------------------------------------------------------------------------------------------------------------- |
| VEN-04    | IMPORTANTE | Lead "qualified" (por exemplo, na etapa "Proposta enviada") some do Meu Dia.                                                |
| VEN-05    | IMPORTANTE | A tela diz "você está no controle", mas enviar mensagem dá 403 (conferir a versão de `user_can_access_device` em produção). |
| VEN-07    | IMPORTANTE | Clientes do vendedor mostra carteira 0 e o erro técnico cru do PostgREST.                                                   |
| VEN-08    | IMPORTANTE | Leitura de `crm_leads` e das tabelas financeiras estoura o tempo do banco com 130 mil leads.                                |
| VEN-09    | IMPORTANTE | A revenda não vê os próprios leads no CRM (só em `/franquia/leads`).                                                        |
| VEN-10    | IMPORTANTE | Financeiro da franquia cai em `/dashboard/operacional`, com números somados da matriz.                                      |
| VEN-11    | IMPORTANTE | O gestor de franquia lê equipes e membros de outras unidades.                                                               |
| VEN-12…15 | MELHORIA   | Ficha vazia sem "sem acesso"; erro genérico em `/financeiro`; "Agente não identificado"; abas cortadas no celular.          |

### Financeiro

| id        | gravidade  | achado                                                                                                                                                      |
| --------- | ---------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| FIN-03    | IMPORTANTE | A tela Contratos quebra com `RangeError: Invalid time value` (`FinanceOperationPage.tsx:172-177`), também em produção. Mesmo achado que GES-08.             |
| FIN-04    | IMPORTANTE | Aprovações quebra quando há pedido (mesma causa, `:700`).                                                                                                   |
| FIN-05    | IMPORTANTE | A baixa manual grava a hora com +3h.                                                                                                                        |
| FIN-06    | IMPORTANTE | O campo "Valor em centavos" não mostra prévia em R$.                                                                                                        |
| FIN-07    | IMPORTANTE | "Contas a receber" soma o já recebido; o atraso é fixo em 0 (`20260808160347:251`).                                                                         |
| FIN-08    | IMPORTANTE | Fluxo de caixa soma tudo o que já entrou como "entrada prevista".                                                                                           |
| FIN-09    | IMPORTANTE | Comissões/Pessoas cai para quem não tem plano de comissão.                                                                                                  |
| FIN-10    | IMPORTANTE | Listas cortadas em 50 itens, sem nome do cliente, total nem paginação.                                                                                      |
| FIN-11    | IMPORTANTE | `asaas-webhook` respondeu 503 das 18:08 às 20:53 UTC e 401 às 21:57 e 22:53, sem alerta; desde 23:01 responde 200. Conferir os webhooks no painel do Asaas. |
| FIN-12    | IMPORTANTE | Nenhuma rotina marca parcelas vencidas como atrasadas.                                                                                                      |
| FIN-14…18 | MELHORIA   | Baixa em dinheiro no Asaas ignorada; datas em UTC; faltam régua, inadimplência e exportação; lentidão da franquia; checkout sem sandbox.                    |

### Segurança

Nenhum bloqueante. O que passou:

- anon negado em todas as tabelas;
- nenhuma RPC de dados chamável por anon;
- `user_roles` sem escrita pelo usuário comum;
- isolamento por empresa e entre vendedores confirmado também por login;
- nenhum segredo no bundle;
- sem source maps expostos;
- sem reflexão de CORS;
- TLS e HSTS;
- zero advisor ERROR.

| id        | gravidade           | achado                                                                                                             |
| --------- | ------------------- | ------------------------------------------------------------------------------------------------------------------ |
| SEC-01…03 | IMPORTANTE/MELHORIA | Headers ausentes, `/package.json` e metadados do Lovable: todos no `eva.*` (ver PUB-01).                           |
| SEC-04    | MELHORIA            | Rate limit do login não confirmado (5 tentativas sem 429); proteção de senha vazada (HIBP) desligada.              |
| SEC-05    | MELHORIA            | Funções SECURITY DEFINER executáveis por `authenticated` (WARN); `search_path` mutável numa função da homologação. |

### Homologação (não afeta produção)

| id                   | achado                                                                                                                                                             |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| VEN-01/GES-10        | `eva-auth-login` tem as origens fixas no código (`supabase/functions/eva-auth-login/index.ts:4-11`), sem `crm-homolog`. Proposta: somar `EVA_ALLOWED_ORIGINS`.     |
| VEN-03               | `private.eva_sales_proposal_price_tiers` está vazia na homologação, então a proposta não salva. Em produção há 9 faixas (conferido).                               |
| GES-09/VEN-06/FIN-13 | A homologação está em `20261023110800`, atrás do `main` (Inbox 400, BI "não calculado", `crm_manual_sales`).                                                       |
| PAC-01               | O portal local precisa da service key, do pepper e da chave de cifra da homologação; o OTP não tem caminho de teste (sugestão: números de teste no Supabase Auth). |
| CRM-17               | A homologação não tem SPIN, campanha nem escopo.                                                                                                                   |

## 5. Estacionados (fora do foco Telemedicina)

| id     | produto     | achado                                                                                                                                 |
| ------ | ----------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| PRD-01 | MobiPedidos | Não se contrata nem se usa: sem DNS em `pedidos.*`, checkout #706 fora do `main`, venda e cobrança desligadas, e o lojista cai no CRM. |
| PRD-02 | MobiPedidos | O plano IA de R$ 199 promete IA no WhatsApp, mas `whatsapp_ai_orders=false` e o módulo não existe.                                     |
| PRD-03 | GestorFlow  | Celomar e Luto sem front publicado; as 27 edges respondem 503.                                                                         |
| PRD-04 | Cruzeiro    | Preço e regras com `PENDENTE_CLIENTE`.                                                                                                 |

## 6. Lista priorizada

1. **PUB-01**: DNS de `eva.*` (dono).
2. **FIN-01**: destravar o PIX que falhou; a saída imediata para o teste do dono é corrigir a data antes da nova tentativa (frente 3).
3. **PAC-02 + FIN-02**: cliente duplicado no Asaas em todas as portas (frente 3).
4. **CRM-02, CRM-03, CRM-05, CRM-07**: WhatsApp (frente 4).
5. **CRM-01**: rede de segurança sem escopo (hotfix-inbound) e "Autorizar respostas" antes de cada campanha (dono).
6. **VEN-02**: neste ramo.
7. **FIN-11**: conferir os webhooks no painel do Asaas e criar alerta de 503/401.
8. **FIN-03/GES-08, FIN-04**: telas Contratos e Aprovações quebradas.
9. **PAC-04, PUB-04, PAC-07, CRM-13**: textos legais, arrependimento, privacidade e opt-out (LGPD).
10. **GES-06, GES-07, VEN-10, VEN-11**: escopo de leitura do supervisor e da franquia (revisão humana).
11. **GES-01, GES-02, GES-05, VEN-04, VEN-09**: o gestor monta a equipe, redistribui e vê vendas.
12. **PAC-03, PAC-08, FIN-07, FIN-08, FIN-12**: vencimento, OTP e números do financeiro.
13. **PUB-02, PUB-03, PUB-05, PUB-06**: compressão, prévia de link, contraste e 404.
14. Melhorias.
