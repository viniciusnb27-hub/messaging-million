# Contrato do Trem V1 "Eva Vende"

Plano completo: `C:\Users\user\.claude\plans\quero-que-faca-uma-playful-sedgewick.md`. Este arquivo vale para todas as frentes. Tipos, rotas, flags e nomes de RPC: `src/lib/eva/vender/contract.ts`. Dados de exemplo: `src/components/eva/vender/mock.ts`.

## Regras comuns

1. Cada frente trabalha no próprio worktree e na própria branch, cortada de `feat/vender-v1`. Não abre PR. Ao terminar: commits pequenos, checagens locais passando, `git push origin <branch>` uma vez, e um relatório de até 5 linhas.
2. Só mexa nos arquivos que a sua frente possui (tabela abaixo). Precisa de outro arquivo? Peça à coordenação. Nunca edite `contract.ts`, `mock.ts` nem este documento.
3. Siga `docs/PADRAO-EVA.md`: tela só em `src/pages/v11`, cores só por token, textos em português do Brasil, sem `any`, RPC SECURITY INVOKER, tabela nova com RLS e policy, flag nasce OFF com a linha `-- dono: Ederson`.
4. Toda tela tem Skeleton, EmptyState (com o próximo passo) e ErrorState. Funciona em 375 px e 1440 px, sem rolagem lateral, alvo de toque de 44 px, `Label` ou `aria-label` em todo campo.
5. Tudo do modo vendedor fica atrás da flag `eva.vender_v1` (campo: `eva.vender_campo`). Flag OFF: o vendedor continua nas telas de hoje.
6. Preço, plano e regra de negócio são do servidor. A tela mostra a cotação, nunca calcula.
7. Checagens locais, só da área: `bun install --frozen-lockfile` (uma vez), `bun run typecheck`, `bun run lint -- <arquivos>`, `bunx prettier --check <arquivos>`, `bun run padrao`, `bunx vitest run <arquivos de teste da área>`. Nunca a suíte inteira nem e2e (o CI do trem roda). Não rode `tests/unit/pr156-ephemeral-migration-reconciliation.test.mjs`.
8. Nenhum deploy, migration em produção, segredo ou flag ligada. Nada de `supabase db push`.
9. Texto de commit em português, terminando com a linha `Co-Authored-By` que o ambiente indicar.

## Donos de arquivo

| Frente                   | Dono de                                                                                                                                                                                                                                                                                                                                                                                                                              |
| ------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| A Shell + tokens         | `src/styles.css` (bloco `--eva-v-*`), `src/components/eva/vender/SellerShell.tsx`, `BottomSheet.tsx`, `src/lib/eva/v11/modules.ts`, `src/lib/eva/v11/planned-routes.tsx`, `src/lib/eva/role-surface-registry.ts`, `src/components/eva/nav.ts`, `src/App.tsx` (só redirects `/crm/meu-dia` e `/crm/vendas` quando a flag está ligada), `src/pages/v11/DesignSystemV11Page.tsx` (aba Modo vendedor)                                    |
| B Hoje                   | `src/pages/v11/VenderHojeV11Page.tsx`, `src/components/eva/vender/TodayQueue.tsx`, `LeadCard.tsx`, `NextActionSheet.tsx`, `OpenLeadsBar.tsx`, `CommandPalette.tsx`, `src/lib/eva/vender/open-leads.ts`, `next-action.ts`, `today-queues.ts` (a fila de pós-venda do Hoje é da B, usa `LeadCard`)                                                                                                                                     |
| C Cockpit                | `src/pages/v11/VenderLeadV11Page.tsx`, `src/components/eva/vender/LeadCockpit.tsx`, `AiBriefHeader.tsx`, `QuickReplyPopover.tsx`, `ReturnToAiForm.tsx`, `src/components/inbox/*` (núcleo extraído de `src/pages/InboxPage.tsx`, que também é da C)                                                                                                                                                                                   |
| D Proposta multi-produto | `src/lib/eva/vender/product-adapter.ts`, `adapters/*`, `masks.ts`, `public-data.ts`, `src/components/eva/vender/ProductPicker.tsx`, `PlanPicker.tsx`, `CustomerForm.tsx`, `ProposalPanel.tsx`, `ProposalTimeline.tsx`, `PaymentLive.tsx`; textos sem "MobiMedical" fixo em `src/lib/eva/seller-handoff-client.ts`, `src/components/crm/lead-tabs/SemConversaAviso.tsx`, `src/lib/eva/vendedor-nova-venda.ts`; consulta de CNPJ e CEP |
| E1 Banco vender          | migrations `20261111000000` a `20261111099999` (`supabase/migrations/2026111100xxxx_eva_vender_v1.sql`), pgTAP em `supabase/tests/` ou onde o repo guarda os testes SQL                                                                                                                                                                                                                                                              |
| E2 Banco campo           | migrations `20261111100000` a `20261111199999`; edge `supabase/functions/transfer-on-pause` e `supabase/functions/_shared/crmTransfer.ts` só para o código do vendedor no inbound                                                                                                                                                                                                                                                    |
| F Carteira e pós-venda   | `src/pages/v11/VenderClientesV11Page.tsx`, `VenderVendasV11Page.tsx`, `src/components/eva/vender/ClienteTab.tsx`, `PostsaleQueue.tsx`, `HealthDot.tsx`; ajustes em `src/pages/v11/CustomersCockpitV11Page.tsx`                                                                                                                                                                                                                       |
| G Nova venda             | `src/components/eva/vender/NovaVendaSheet.tsx`, `src/lib/eva/vender/nova-venda-steps.ts` (usa `src/lib/eva/vendedor-nova-venda.ts` sem editá-lo; precisa de mudança lá? peça à D)                                                                                                                                                                                                                                                    |
| I Campo                  | `src/pages/v11/VenderCampoV11Page.tsx`, `src/components/eva/vender/campo/*`, `src/lib/eva/vender/campo-client.ts`, campo "Modalidade" em `src/components/eva/RevendaAddSellerDialog.tsx` e `src/lib/eva/franquia-client.ts`                                                                                                                                                                                                          |
| H QA                     | `tests/e2e/vender-*.spec.ts`, `tests/unit/vender-*.test.ts*`, correções de texto contraditório (Meu Dia, Minhas vendas, `SaleTab.tsx`) no fim                                                                                                                                                                                                                                                                                        |

## Faixas de migration

Faixa final do V1 (coordenação, 08/11): E1 `20261111000000..099999`, E2 `20261111100000..199999`, I e reserva `20261111200000..299999`. O V1 entra depois dos trens 3 e 4 (que chegam a `20261110689999`), por isso fica acima deles. Nomes: `20261111000000_eva_vender_v1.sql` e `20261111100000_eva_vender_campo.sql`. A coordenação reconfere a `main` antes do push.

## O que existe e vale reaproveitar

- Funil por produto já está na `main`: `pipelines.product_key` (migration `20261110270000_eva_tres_funis_venda_cruzada.sql`, pipeline "Cardápio Digital" com `MOBIPEDIDOS`). Não crie `crm_leads.product_code`. O produto do lead é o `product_key` do pipeline do lead.
- Adaptador MobiMedical embrulha, sem alterar: `src/lib/eva/seller-proposal-client.ts`, `seller-proposal-link.ts`, `seller-handoff-client.ts`, `seller-sale.ts`.
- Adaptador genérico (MobiPedidos, FreeMobi): `eva_product_sale_check`, `eva_product_proposal_save/send/cancel`, `eva_product_proposals_list` e `eva_product_plans_list` (nova, E1). Se uma RPC nova ainda não existir no banco, o adaptador cai para "só MobiMedical" sem quebrar a tela.
- Hooks e primitives: `useEvaV11ReadModel`, `useEvaV11Runtime`, `hasEvaV11Flag`, `src/components/eva/primitives.tsx`, `src/components/eva/ds/*`.
- Pós-venda: `eva_client_status`, `eva_customer_360`, `useEvaNextBestActions`, `eva_billing_dunning_*` (somente leitura para o vendedor).

## Campo (PAP): decisões fixas

- `work_mode` em `private.eva_sales_seller_profiles` (`internal|home_office|field`, default `internal`); `seller_groups.kind` ganha `external`.
- QR "Fale com a Eva": `https://wa.me/<chip>?text=...[v:CODIGO]`. O inbound lê o código (`FIELD_SELLER_CODE_PATTERN`), atribui o lead ao vendedor com `routing_source = field_sale` e mantém a IA em silêncio. Nenhuma regra do WhatsApp transacional é afrouxada.
- Decisão do dono (08/11, final): "como já fazemos hoje, o cliente vai só confirmar a compra que acabou de fazer, como se fosse uma equipe de auditoria de vendas; a mensagem chega assim que o vendedor sobe a venda". Confirmação = mesmo fluxo de hoje: o envio da proposta pelo WhatsApp (`eva_sales_proposal_send`, link profissional `/proposta/:token` com aceite por CPF + código, entregue pelo worker da `eva-whatsapp-avisos` via `eva_sales_proposal_deliveries_claim`/`_delivery_mark`) pela UzAPI. Não há template da Meta. Fluxo: o vendedor sobe a venda no portal (Nova venda + proposta) → o front chama `eva_vendedor_primeiro_contato_enfileirar` (E3) → a Eva manda na hora a mensagem curta de confirmação (`firstContactPreview`: diz o nome do vendedor que atendeu, o plano contratado e pede que o cliente confirme; texto definido pelo dono) com o link → o cliente confirma e paga no próprio celular. Sem aceite e sem PIX na tela do vendedor.
- Exceção na faixa transacional (E3), atrás da flag `eva.vender_primeiro_contato` (OFF, dono: Ederson): dispensa SÓ a barreira 5 ("o número já escreveu"), só para o motivo `confirmacao_venda_vendedor`, só para venda subida pelo próprio vendedor no portal (`eva_vendedor_venda_criar`), uma vez por venda, e nunca para quem pediu para sair. Continuam valendo as demais barreiras do fluxo de hoje (flag da faixa, efeito externo, opt-out e blacklist, modo de teste, horário e limites que a faixa já aplica). Sem limites extras por vendedor ou por empresa.
- Plano B (sempre disponível): QR/link "Fale com a Eva" para o cliente escrever primeiro; o casamento do lead pelo telefone (fallback: código do vendedor) fica no banco, sem alterar Edge. A tela mostra o QR quando a confirmação volta `disabled`, `opted_out` ou `no_open_proposal`.
- Geolocalização opcional e só durante a missão, com aviso.
- Comissão do vendedor externo: igual ao MEI (uma mensalidade em 3 parcelas, só venda paga). Bônus por missão fora do V1.
- Eva agendar visita sozinha: fora do V1 (decisão do dono).

## Relatório final de cada frente (até 5 linhas)

Branch e último commit; o que ficou pronto; o que não ficou e por quê; comandos de checagem rodados e resultado; arquivos fora da sua lista que precisou tocar (devem ser zero).

## Costuras entre frentes (já existem como esqueleto)

Os componentes `NovaVendaSheet` (G), `ProductPicker`, `PlanPicker`, `CustomerForm`, `ProposalPanel` (D) e `ClienteTab` (F) já existem em `src/components/eva/vender/` como esqueleto que devolve `null`, com as props definidas em `contract.ts`. Importe-os normalmente. A frente dona mantém a assinatura das props; se precisar mudar, peça à coordenação. As páginas `src/pages/v11/Vender*V11Page.tsx` também são esqueletos e têm uma única dona cada (B Hoje, C Lead, F Vendas e Clientes, I Campo).

## Regras dos trens (coordenação geral)

Contrato completo em `C:\Users\user\projetos\contrato-trens-20261108.md`. Resumo para o V1: worktree próprio sempre; tudo atrás de flag desligada, sem `pg_cron`, secret ou runtime env; registro de trem no pacote PR156 (domínio, spec `docs/eden/specs/eva-trem-*-release-*.json`, `check-trem-unico-release-scope.mjs`), que a coordenação do V1 faz na integração; antes do push, `node scripts/eden/eva-pr156-final-static-preflight.mjs`, `bun run padrao` com `PR_BASE_SHA` em `origin/main`, prettier, tsc e testes da área; pgTAP novo com `plan(N)` igual ao número de asserções; um push só por entrega, sem PR e sem merge (o V1 sai num PR único do trem 3); áreas sensíveis (RLS, conversa, dinheiro) esperam revisão escrita do dono; relatório em até 5 linhas; Sonnet por padrão.

## Frente J: agente de confirmação e onboarding (pedido do dono, 08/11)

Palavras do dono: "quero que crie um agente para isso, confirmar a venda e fazer o onboarding dele na Eva". Usa a estrutura de agentes que a Eva já tem (Sistema EVA > Agentes/Fluxos), sem framework novo. Flag `eva.vender_agente_onboarding` (OFF, dono: Ederson). Migration `20261111300000_eva_vender_agente_onboarding.sql` (faixa J `20261111300000..399999`). Fluxo: (1) o vendedor sobe a venda; a E3 manda a confirmação pela UzAPI (nome do vendedor, plano contratado, pedido de confirmação), uma vez por venda; (2) a resposta do cliente vai para o agente J; com a confirmação, segue o aceite, o contrato e a cobrança de sempre (`eva_sales_proposal_send` e o que vem depois); (3) depois, o agente faz o onboarding: boas-vindas, primeiro acesso, explicação curta do produto contratado, coleta dos dados que faltam e próximos passos; (4) se o cliente negar, ou não responder no prazo, o agente registra e avisa o vendedor e o supervisor no cockpit. "Não respondeu" é calculado na leitura (sem `pg_cron`). Opt-out e modo de teste valem. Sem Edge nova: se a Eva roda agentes por uma Edge existente, o agente J é configuração no banco. Roteiro e tom em `docs/vender/AGENTE-CONFIRMACAO-ONBOARDING.md`.

### Ampliação da J: Auditoria de venda + Onboarding (dono, 08/11)

Palavras do dono: "não temos texto para auditoria, analise a Eva e escreva um, e crie no flow ou auditoria de venda, que deve iniciar sempre que a venda não vier pelo próprio WhatsApp, como por exemplo API".

- Gatilho (substituído em 09/11, ver V1.1 "Auditoria só do PAP"): só venda do PAP, nunca o funil. Antes valia para toda origem diferente de `whatsapp_eva`.
- Origem padronizada (`SALE_ORIGINS` em `contract.ts`): derivada no banco por `private.eva_sale_origin(...)` (frente E3), a partir dos dados que já existem (`routing_source`, existência de conversa anterior, tabela de onde a venda veio). Os pontos de criação de venda e as Edges não são alterados no V1.
- Motivo da faixa transacional: `auditoria_venda` (substitui `confirmacao_venda_vendedor`). A exceção da E3 (dispensa só a barreira 5, uma vez por venda) cobre todas essas origens.
- Fluxo "Auditoria de venda" (frente J), criado na estrutura de Fluxos/Agentes da Eva, inativo, atrás de `eva.vender_agente_onboarding` (OFF). Parâmetros por empresa no `config` da flag: `no_reply_hours` (padrão 24) e `notify_supervisor` (padrão true).
- Primeira mensagem: nome do vendedor ou do canal, produto e plano, valor e forma de pagamento, pedindo SIM para confirmar ou "não reconheço". Depois: confirmação, o aceite, o contrato e a cobrança de sempre, e o onboarding.
- "Não reconheço": alerta de possível fraude ou erro no cockpit para vendedor e supervisor, e a cobrança daquela venda fica pausada por um mecanismo de pausa que já exista (sem reescrever função financeira; se não houver como pausar sem mexer no financeiro, a J registra o alerta e deixa a pausa para revisão humana).

## Pendências de segurança (revisão Opus do PR-1, decisão da coordenação, 08/11)

- Aceita no PR-1 (mitigação): cota diária da confirmação (50 por vendedor e 300 por empresa, por empresa no `config` de `eva.vender_primeiro_contato`), uma confirmação por telefone a cada 7 dias (`phone_window_days`), a auditoria refaz opt-out, blacklist e "já escreveu", e o casamento do inbound pelo telefone só vale para lead de campo recente (TTL de 72 h) ou com venda auditada; o código do vendedor só vale com `work_mode='field'` e missão ativa; coordenadas do check-in com retenção de 90 dias e histórico só para admin.
- **V1.1, com revisão do dono (área sensível):** prova de origem da venda. A `eva_vendedor_venda_criar` é SECURITY INVOKER e grava como `authenticated`, igual a uma gravação direta do navegador; por isso, hoje, quem grava direto em `crm_leads` só escapa da checagem de duplicado. Fechar: converter a `eva_vendedor_venda_criar` para SECURITY DEFINER com as checagens no corpo, um trigger que recusa `routing_source='field_sale'` (e a marca de origem do vendedor) vindo de `authenticated` ou `anon`, e uma tabela privada de prova gravada só por essa RPC, na qual a `eva_vender_lead_created_by_seller` passa a confiar.
- **Pendência do dono:** pausa automática da cobrança quando o cliente responde "não reconheço" (área financeira); hoje só alerta e pede revisão da cobrança já criada.

## Revisão de segurança do PR-2 (coordenação, 08/11)

- **Momento da auditoria (decisão do dono pendente):** parâmetro por empresa `audit_trigger` no `config` de `eva.vender_agente_onboarding`. `on_sent` (padrão) dispara a auditoria quando a proposta vira SENT; `on_sale_created` dispara quando a venda é fechada (proposta ACCEPTED ou CONFIRMED, ou inserção em `crm_manual_sales`). A flag continua OFF; o dono escolhe o modo.
- A auditoria sempre usa a proposta exata que disparou; proposta de MobiPedidos ou FreeMobi não enfileira no V1 (evento `sale_audit.skipped_unsupported_product`).
- O gatilho em `public.messages` sai rápido: papel do remetente, flag da empresa e auditoria aberta antes de classificar o texto.
- Dados no navegador: rascunhos em `sessionStorage`, sem telefone nem documento completos; tudo do modo vendedor é apagado no logout e na troca de usuário (`clearVenderLocalData`); os pins de atendimentos abertos ficam presos ao usuário.

## V1.1 (trem `eva_trem_vender_v11_20261113`, 08/11)

- **Prova de origem** (`20261113000000`): `eva_vendedor_venda_criar` (5 e 7 argumentos) virou SECURITY DEFINER com as checagens da policy no corpo (vendedor com acesso ao funil, ou admin; supervisor fora) e grava `private.eva_seller_sale_provenance`. Gatilho `eva_crm_lead_field_sale_guard` recusa `routing_source='field_sale'` vindo de `authenticated` ou `anon`. `private.eva_vender_lead_created_by_seller` confia na prova; lead anterior ao corte (`private.eva_seller_sale_provenance_cutoff`) segue reconhecido. Área sensível: revisão do dono antes do merge.
- **"Não reconheço"** (`20261113100000`, flag `eva.vender_auditoria_pausa_cobranca`, OFF): não existe pausa de cobrança por venda sem mexer no financeiro (suspender o contrato corta a LSX; opt-out corta todo contato; cancelar no gateway é efeito externo). Com a flag ON, o evento `sale_audit.not_recognized` abre uma revisão de cobrança em `public.eva_data_quality_issues` (uma por venda, com contratos e parcelas abertas do lead) e grava `sale_audit.billing_review_requested` com `billingPaused:false`. A pausa de fato continua decisão do financeiro.
- **Auditoria de MobiPedidos e FreeMobi** (`20261113200000`, flag `eva.vender_auditoria_produtos`, OFF): FreeMobi pela `eva_product_proposals`; MobiPedidos pelo link de venda em `private.eva_product_sales` (gatilho `eva_vender_sale_audit_product_sales`). Reaproveita `private.eva_sale_audits`, cota, janela de telefone e o agente J. Plano com mensalidade zero não gera auditoria.
- **Mensagem sem link** (flag `eva.vender_auditoria_sem_link`, OFF): a Edge `eva-whatsapp-avisos` aceita texto sem `{{link}}` só quando a entrega traz `reason = auditoria_venda`, campo que o banco só manda com a flag ON. Auditoria de produto exige as duas flags. Textos em `firstContactPreviewNoLink` e `auditMessageWithLink`.
- **Recomendação para ligar** (decisão do dono, nada ligado): primeiro `eva.vender_v1` para um vendedor de teste; depois `eva.vender_primeiro_contato` e `eva.vender_agente_onboarding` com `audit_trigger = on_sent` (a auditoria sai junto com a proposta, que já leva o link de aceite) e `no_reply_hours = 24`, com a faixa transacional ainda em `test_mode`; por último `eva.vender_auditoria_sem_link`, `eva.vender_auditoria_produtos` e `eva.vender_auditoria_pausa_cobranca`.
- **Auditoria só do PAP** (`20261113600000`, decisão do dono 09/11: "o agente de auditoria só serve para vendas realizadas pelo PAP, não pelo funil"): regra única `private.eva_sale_audit_applies(empresa, lead, origem, vendedor)`, usada pela enqueue e pelo gatilho. Audita quando a origem está em `audit_origins` (config de `eva.vender_primeiro_contato`, padrão `["field_sale"]`) ou quando a origem é `seller_portal`/`manual` e o vendedor (quem pediu, senão o dono do lead, senão o da prova de origem) tem perfil ativo com `work_mode = 'field'` (`audit_field_sellers`, padrão true). Fora da regra: a enqueue devolve `origin_not_audited` e o gatilho grava `sale_audit.skipped_origin` (`origin`, `sellerWorkMode`), sem enfileirar.

| Canal                                                  | Origem                  | Audita |
| ------------------------------------------------------ | ----------------------- | ------ |
| QR "Fale com a Eva" / inbound com código do vendedor   | `field_sale`            | sim    |
| Campo "Venda na porta" ou Nova venda, vendedor `field` | `seller_portal`         | sim    |
| Portal por vendedor interno ou home office             | `seller_portal`         | não    |
| Funil / IA (conversa com a Eva)                        | `whatsapp_eva`          | nunca  |
| Importação e API de parceiros                          | `import`, `partner_api` | nunca  |
