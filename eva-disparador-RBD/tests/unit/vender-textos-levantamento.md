# Levantamento de textos contraditórios (Trem V1, frente H)

Só levantamento: nenhuma tela foi editada. A coordenação aplica no fim.

## Regra

O vendedor **monta e envia a PROPOSTA**. O **cliente aceita e paga no portal do paciente** (aba Financeiro). O vendedor nunca emite cobrança nem manda link de pagamento (decisão do dono, 2026-10-16, registrada no comentário de `SaleTab.tsx`).

## Texto único sugerido

Curto (rótulo, botão, dica): `Envie a proposta. O cliente aceita e paga pelo portal.`

Longo (parágrafo de apoio): `Abra o lead em "Abrir venda", monte a proposta e envie. O cliente aceita e paga pelo portal, na aba Financeiro. Você acompanha o status pela linha do tempo da proposta.`

Em telas do modo novo (`/vender/*`), a frase de próximo passo vem pronta de `ProposalView.nextStepText` (exemplo em `mock.ts`: "Proposta enviada. O cliente aceita e paga pelo portal. Nada a fazer agora."). Não repetir "link de pagamento" ao vendedor.

## Ocorrências dirigidas ao vendedor (as pedidas)

| Arquivo:linha                                                                | Texto de hoje                                                                                                                                                   | Sugestão                                                                                                                         |
| ---------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `src/pages/v11/SellerHomeV11Page.tsx:183-185` (Meu Dia)                      | "Para vender, use "Abrir venda" e monte a proposta: mande o link de pagamento pelo card do lead (ou o cliente paga pelo portal, na aba Financeiro)."            | "Para vender, use "Abrir venda", monte a proposta e envie. O cliente aceita e paga pelo portal, na aba Financeiro."              |
| `src/pages/v11/SellerSalesV11Page.tsx:225` (Minhas vendas, estado vazio)     | "Abra um lead em … e use "Abrir venda" para montar a proposta. Mande o link de pagamento pelo card do lead (ou o cliente paga pelo portal, na aba Financeiro)." | "Abra um lead em … e use "Abrir venda" para montar e enviar a proposta. O cliente aceita e paga pelo portal, na aba Financeiro." |
| `src/components/eva/SellerNewTransfersCard.tsx:76-78` (Novas transferências) | "Responda pela conversa e monte a proposta em "Abrir venda": mande o link de pagamento pelo card do lead (ou o cliente paga pelo portal)."                      | "Responda pela conversa e monte a proposta em "Abrir venda". O cliente aceita e paga pelo portal."                               |
| `src/components/crm/lead-tabs/SaleTab.tsx:14-20`                             | Só comentário de código: "The seller never issues a charge or sends a payment link." Já coerente. Nenhum texto de tela contraditório neste arquivo.             | Nada a editar. Manter o comentário como fonte da regra.                                                                          |

## Telas do CRM (e vizinhas) com a mesma contradição

| Arquivo:linha                                                            | Texto de hoje                                                                                                                                                  | Sugestão                                                                                                                                                                                    |
| ------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `src/components/crm/lead-tabs/SellerProposalSection.tsx:422`             | "Envie a proposta ou mande o link de pagamento; o cliente também pode pagar pelo portal."                                                                      | "Envie a proposta. O cliente aceita e paga pelo portal."                                                                                                                                    |
| `src/components/crm/CrmBoard.tsx:306` (botão no card; comentário em :57) | "Mandar link de pagamento"                                                                                                                                     | Decisão do dono: o funil por papel (`eva.crm_funil_por_papel`) ainda oferece esse atalho. Se a regra vale, trocar por "Enviar proposta" (abre a proposta do lead) ou ocultar para vendedor. |
| `src/components/crm/LeadFunnelPanel.tsx:40-42` (`LINK_COPY.pagamento`)   | Botão "Mandar link de pagamento"; título "Pedir o envio do link de pagamento?"; descrição "…envia o link pelo WhatsApp…"                                       | Mesma decisão do item acima. Se mantiver o atalho para papéis que não são vendedor, deixar o texto só para eles; para vendedor, "Enviar proposta" / "Pedir o envio da proposta?".           |
| `src/pages/v11/FranquiaRevendaV11Page.tsx:69`                            | "O vendedor monta a proposta e pode mandar o link de pagamento pelo card do lead; o cliente aceita e paga no portal."                                          | "O vendedor monta e envia a proposta; o cliente aceita e paga no portal."                                                                                                                   |
| `src/pages/v11/FranquiaRevendaV11Page.tsx:484`                           | "Manda o link de pagamento pelo card, ou o cliente paga no portal."                                                                                            | "Envia a proposta pelo card; o cliente aceita e paga no portal."                                                                                                                            |
| `src/pages/v11/FranquiaRevendaV11Page.tsx:534-537`                       | "…na etapa Aguardando pagamento, manda o link de pagamento pelo botão "Mandar link de pagamento" do card. O envio só sai para número com WhatsApp validado; …" | "…na etapa Aguardando pagamento, acompanha o status da proposta no card. O cliente aceita e paga no portal do paciente, na aba Financeiro."                                                 |

## Não mexer (não são dirigidas ao vendedor)

- `src/components/crm/lead-tabs/NativeSalePreparationSection.tsx:219,258,267,736`: "Link de pagamento PIX" / "Gerar link de pagamento PIX". É o checkout direto, que o comentário de `SaleTab.tsx` reserva a administradores.
- `src/lib/patient-terms-of-use-content.ts`, `src/lib/compilePrompt.ts`, `src/lib/orchestrator/classifier.ts`, `src/lib/eva/fluxos/*`, `src/lib/eva/agentes-unificados.ts`, `src/components/wizard/WizardStep6.tsx`: textos de produto para o cliente, de agente de IA ou de configuração de fluxo. A frase "link de pagamento" ali fala do cliente ou do agente, não do vendedor. Revisar à parte se o dono quiser a IA também sem "link de pagamento".

## Observação para a coordenação

O CrmBoard e o LeadFunnelPanel são o ponto de maior risco: o botão "Mandar link de pagamento" é ação, não só texto. Mudar o rótulo sem mudar o comportamento criaria outra contradição. Decidir antes de aplicar.
