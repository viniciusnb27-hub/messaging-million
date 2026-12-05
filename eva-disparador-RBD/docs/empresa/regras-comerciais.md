# Regras comerciais

[← Índice](README.md) · Anterior: [Produtos e preços](produtos-e-precos.md) · Próximo: [Comissões e franquia](comissoes-e-franquia.md)

Estas são as regras que o dono definiu e que estão nos **Termos de Uso do portal do paciente** (versão 1, vigente desde 16/10/2026, página pública `paciente.yattatecnologia.com/termos`). O texto dos Termos é a autoridade; o sistema aplica o que está abaixo.

## 1. Todo lead vai primeiro para a Eva

- A IA atende todo lead (campanha, formulário, indicação). Ela explica, qualifica e fecha sozinha o que conseguir.
- Ela **transfere para uma pessoa** só em três casos: empresa com **5 vidas ou mais**, cliente que **pede uma pessoa**, ou **impasse**.
- A transferência é em **rodízio em dois níveis**: primeiro entre as franquias liberadas para vender, depois entre os vendedores ativos da franquia escolhida (quem está "disponível" vem antes). Hoje só existe a franquia da Juliana.
- Depois de transferir, a IA **para de responder** aquela conversa; o vendedor responde pelo Inbox.
- Lead que o vendedor da franquia cadastra à mão também entra na fila da franquia.

## 2. Link de pagamento: só a cobrança padrão

- Vendedor monta a proposta (plano ou número de vidas, CPF do titular ou CNPJ + CPF do responsável) e a "envia", o que significa **liberá-la no portal**. Ele também pode mandar a **cobrança padrão** pelo WhatsApp (botão "Mandar link de pagamento" no CRM); valor e plano vêm do sistema (decisão do dono, 04/11/2026). Que portal e app mostrem a baixa na hora ainda não foi confirmado no código.
- O cliente entra no portal com o CPF, aceita os Termos e a Política de Privacidade, revisa a proposta na aba **Financeiro**, aceita e paga por PIX **sozinho**, no portal ou pelo link de cobrança.
- Proibido: link ou PIX montado à mão fora da cobrança padrão, PIX copia e cola, QR Code, boleto por WhatsApp, dizer "já está ativo" antes do pagamento, desconto fora da tabela, vender NR-1, prometer serviço que não está nos Termos.
- A proposta **vale 7 dias**; depois aparece como vencida e precisa ser enviada de novo. Cada lead tem uma proposta aberta por vez; depois de aceita, não muda mais.

## 3. Fidelidade de 12 meses

- Todo plano mensal tem **fidelidade de 12 meses**, contada da **ativação**: primeiro pagamento confirmado (pré-pago) ou primeiro aceite de faturamento (pós-pago).
- Ao fim dos 12 meses o contrato continua **mês a mês, sem nova fidelidade**.
- O portal mostra início e fim da fidelidade, valor mensal e número de vidas na aba Financeiro.
- Mensalidade não paga até o vencimento: o atendimento fica **suspenso** até o pagamento, e a fidelidade **continua contando**.
  Sem carência: o acesso (pronto atendimento, consultas e a vida na LSX) termina às 23:59 (horário de São Paulo) do último dia pago, que é a véspera do próximo vencimento. Quem paga a renovação antes disso não perde nenhum dia, mesmo pagando adiantado. O portal mostra "Coberto até" com esse último dia.
- Só há fidelidade (e multa) em contrato feito sob Termos aceitos. Contratos anteriores aos Termos não têm fidelidade.

## 4. Multa de 30% sobre os meses não usados

Cancelamento antes do fim da fidelidade:

```
multa = 30% × valor mensal × meses não utilizados
```

- **Meses utilizados** = ciclos mensais já iniciados até o cancelamento, **incluindo o ciclo em curso**.
- **Meses não utilizados** = o que falta para completar 12.
- Exemplo dos Termos: plano de R$ 39,90 cancelado no 5º mês → 7 meses não usados → 30% × 39,90 × 7 = **R$ 83,79**.
- O portal mostra o valor exato antes de confirmar; a confirmação só vale se o valor mostrado for o mesmo que o banco recalcula. A multa vira uma cobrança PIX na aba Financeiro, **vencendo em 5 dias úteis**.
- Multa não paga (decisão do dono, 22/10/2026): até **3 rodadas de cobrança automática**. A cada vencimento perdido, o mesmo PIX ganha novo vencimento em 5 dias úteis (o aviso ao cliente não chega hoje: o Asaas está com as notificações desligadas e o WhatsApp transacional da Eva está em `test_mode`). Depois da 3ª, a multa vai para o **financeiro cobrar à mão**, com aviso na Visão financeira da EVA. As remarcações automáticas começam desligadas (chave `eva.contract_fine_collection_retries`); desligadas, a multa vencida vai direto para o financeiro.
- **Sem multa** quando: a fidelidade acabou; o cancelamento é por falha nossa; ou é desistência de pessoa física em até 7 dias.
- **Multa não gera comissão nem participação** (release `eva_contract_fine_no_commission_20261019`).

## 5. Direito de arrependimento: 7 dias

Pessoa física pode desistir **em até 7 dias da ativação**, sem multa (art. 49 do Código de Defesa do Consumidor). Na desistência:

- o acesso e o pronto atendimento pago **terminam na hora** (não vão até o fim do mês);
- o sistema abre para a diretoria a pendência **"reembolso de desistência"** com os pagamentos a devolver. A devolução é feita **manualmente** pelo financeiro, no Asaas. Prazo de devolução: a confirmar com o dono.

O dono decidiu não oferecer a desistência (o cliente faz a consulta grátis antes de contratar). Mas o art. 49 vale para venda pela internet/WhatsApp e **não pode ser afastado por contrato**. Por isso a regra fica numa chave (`eva.patient_plan_withdrawal_period`), **ligada**, e só pode ser desligada depois do parecer do advogado e de uma nova versão dos Termos de Uso (a versão atual promete os 7 dias). Desligada, cancelar nos 7 primeiros dias vira cancelamento comum, com multa. Parecer técnico para o advogado: [Parecer: arrependimento de 7 dias](parecer-arrependimento-7-dias.md).

## 6. Cancelar pelo portal mantém o acesso até o fim do ciclo pago

- O paciente cancela **sozinho no portal** (aba Financeiro): vê a multa exata, confirma, e o plano é cancelado na hora (as cobranças seguintes param), mas o acesso continua até o fim do ciclo já pago. O botão aparece por padrão; para escondê-lo, o deploy usa `VITE_PATIENT_PLAN_CANCEL_ENABLED=false`.
- Cancelar encerra as cobranças seguintes: o portal **não mostra mais o PIX do plano** cancelado (só o da multa, se houver), e a assinatura é apagada no Asaas pelo worker, com novas tentativas; se falhar 10 vezes, vira pendência da diretoria.
- Cancelando **pelo portal**, o acesso (inclusive dos dependentes) **segue até o fim do ciclo já pago**; é o que o código faz (`private.eva_finance_contract_cancel_apply`, canal `PATIENT_PORTAL`, sem corte imediato) e o que os Termos de Uso do paciente dizem. O acesso só termina **na hora** quando a Diretoria cancela com corte imediato (decisão do dono, 26/10) ou na desistência de 7 dias (`WITHDRAWAL_PERIOD`). Quando exatamente o cliente passa a CANCELADO e a LSX inativa o paciente no cancelamento pelo portal está sem confirmação no código: decisão do dono.
- No pós-pago de empresa, as vidas seguem **até o fim do mês em curso**, que é faturado normalmente, e então viram CANCELADO.
- Não há devolução do ciclo já pago (exceto na desistência de 7 dias, acima).
- Pagamento que chega depois do cancelamento não libera acesso e vira pendência de reembolso da diretoria.

## 7. Pós-pago (empresa com 5 vidas ou mais)

- A empresa usa o plano durante o mês e paga depois, por PIX, na fatura.
- Um representante da empresa dá **uma única vez** o **aceite de faturamento** no portal. Sem esse aceite, **nenhuma fatura pode ser cobrada e o plano não ativa** (trava no banco).
- O aceite ativa o contrato, inicia a fidelidade e emite a **1ª fatura, proporcional aos dias**, com vencimento no **5º dia útil do mês seguinte**. Depois, uma fatura por mês de uso, sempre no 5º dia útil do mês seguinte (rotina `eva_finance_postpaid_invoices_issue`, rodada diariamente pelo worker).
- Fatura vencida ou não emitida → vidas ficam **INADIMPLENTE** por **10 dias** de carência (com acesso). No 11º dia ficam **SUSPENSO** e o acesso na LSX é cortado. Ver [Status do cliente](status-do-cliente.md).
- O responsável cadastra as vidas (CPFs) no portal. O responsável só é vida se cadastrar o próprio CPF.

## 8. B2B vai para a franquia

- Empresa com 5+ vidas é sempre fechada por pessoa. A Eva passa o lead para a franquia liberada (rodízio) e o lead fica **marcado como da franquia**; a venda carimba a origem no contrato (gatilho `eva_revenda_capture_contract_origin`).
- Se a unidade **não** estiver "Liberada para vender", a venda de lead da fila dela é **recusada**.
- Desconto fora da tabela: só com aprovação de supervisor (regra do Éden; hoje não há desconto na tabela).

## 9. Opt-out e contato

- Quem pedir para parar de receber mensagens (SAIR, PARAR, PARE, CANCELAR, "não quero mais receber"…) é marcado como opt-out e **não recebe mais campanha**. Vendedor encerra educadamente e não insiste.
- A base de leads usada no piloto tem **declaração de consentimento do dono (14/08/2026)** para contato comercial; leads novos ou importados dependem da fonte ([Segurança e LGPD](seguranca-e-lgpd.md)).

## 10. Cola rápida

| Regra                | Valor                                                                                                   |
| -------------------- | ------------------------------------------------------------------------------------------------------- |
| Fidelidade           | 12 meses a partir da ativação; depois mês a mês                                                         |
| Multa                | 30% × mensalidade × meses não usados (ciclo atual conta como usado)                                     |
| Arrependimento       | 7 dias, pessoa física, sem multa (chave ligada; ver advogado)                                           |
| Cancelou             | portal: acesso até o fim do ciclo pago; Diretoria pode cortar na hora (pós-pago de empresa: fim do mês) |
| Proposta             | vale 7 dias; uma aberta por lead                                                                        |
| Pós-pago             | 5+ vidas; aceite de faturamento único; fatura no 5º dia útil                                            |
| Link de pagamento    | só a cobrança padrão, mandada pelo vendedor; o cliente também paga no portal                            |
| NR-1                 | não vender                                                                                              |
| Mais de 3 na família | consultor                                                                                               |
| Reajuste             | a cada 12 meses, aviso de 30 dias                                                                       |

## Apêndice técnico

- Termos de Uso: `src/lib/patient-terms-of-use-content.ts` (versão `portal-paciente-termos-v3`). Qualquer mudança no texto muda o hash e exige **nova versão + migration**; o portal bloqueia o paciente logado até ele aceitar a versão atual.
- Fidelidade, multa e pós-pago: migration `20261019140100_eva_finance_contract_fidelity_postpaid.sql`; colunas `billing_mode`, `lives_count`, `monthly_amount_cents`, `fidelity_starts_on`, `fidelity_ends_on`, `terms_version_id` em `eva_finance_contracts` (só o servidor grava).
- Cotação de cancelamento: RPC `eva_patient_plan_cancellation_quote` (motivos `NO_FIDELITY`, `FIDELITY_COMPLETED`, `WITHDRAWAL_PERIOD`, `LAST_CYCLE`, `EARLY_CANCELLATION`); multa = arredondamento de 0,30 × mensal × meses restantes. `WITHDRAWAL_PERIOD` só existe com a flag `eva.patient_plan_withdrawal_period` ligada (migration `20261023110400`; desligar por empresa com `eva_admin_set_feature_flag`, que exige motivo e fica auditado).
- Proposta do vendedor → contrato: `eva_patient_sales_proposal_accept` (migration `20261019140200`).
- Opt-out: `supabase/functions/_shared/optout.ts`.
