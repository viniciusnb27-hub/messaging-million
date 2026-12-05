# Contrato, fidelidade, multa, pós-pago e Termos de Uso (release patient_contract_terms_20261019)

Situação: candidato. Nada foi aplicado em produção. Deploy só com OK do dono, depois da revisão do texto dos Termos.

## O que muda

- **Termos de Uso versionados** (`portal-paciente-termos-v1`), no mesmo mecanismo da Política de Privacidade. O portal bloqueia o paciente logado até ele aceitar a versão atual e pede de novo sempre que a versão mudar. O banco recusa criar contrato pelo portal sem esse aceite. Página pública: `/termos`. Texto aprovado pelo dono em 16/10: `termos/TERMOS-USO-RASCUNHO.md`.
- **Contrato mensal registra:** data de início, fim da fidelidade (início + 12 meses), valor mensal, número de vidas e a versão dos Termos aceita. Só o servidor grava esses campos.
- **A fidelidade começa na ativação:** no primeiro pagamento confirmado (pré-pago) ou no primeiro aceite de faturamento (pós-pago).
- **Multa por cancelamento antecipado:** 30% × valor mensal × meses não utilizados. O ciclo em curso conta como utilizado. A pessoa física que desiste em até 7 dias não paga multa. O portal mostra o valor antes de confirmar. A confirmação só vale se o valor mostrado for o mesmo que o banco recalcula (hash da cotação). A multa vira uma parcela pendente (PIX na aba Financeiro) com vencimento em 5 dias úteis.
- **Acesso após cancelar:** vai até o fim do ciclo já pago (data de corte do vencimento atual), inclusive para dependentes; no pós-pago, até o fim do mês em curso. Até lá o plano continua PAGANTE e ativo na LSX.
- **Pós-pago (empresa):** um único aceite de faturamento no app autoriza a cobrança mensal, ativa o contrato e emite a 1ª fatura, proporcional, com vencimento no 5º dia útil do mês seguinte. Depois, uma fatura por mês de uso, no 5º dia útil do mês seguinte (`eva_finance_postpaid_invoices_issue`, rodada diariamente pelo worker). Sem o aceite, nenhuma fatura pode ser cobrada. O aceite registra quem aceitou, quando, a versão dos Termos e a 1ª fatura.

## Migrations

1. `20261019140000_eva_patient_terms_of_use_acceptance.sql`: tabelas de versões e de aceites (só acréscimo), mais as RPCs `eva_patient_terms_status` e `eva_patient_terms_accept`.
2. `20261019140100_eva_finance_contract_fidelity_postpaid.sql`:
   - colunas novas em `eva_finance_contracts`;
   - registros de cancelamento e de aceite de faturamento (só acréscimo);
   - travas: o pós-pago não pode ser cobrado sem aceite;
   - RPCs do paciente: `eva_patient_plan_contract_terms`, `eva_patient_plan_cancellation_quote`, `eva_patient_plan_cancel` e `eva_patient_postpaid_billing_accept`.

3. `20261019140200_eva_sales_proposal_contract_conversion.sql`: proposta aceita no portal vira contrato (seção abaixo).

Sem Edge Function. Sem backfill: contratos antigos continuam sem fidelidade.

## Deploy (só com OK do dono)

- Execução A (depois do `eva_vendedor_proposta_20261019`): `edge_manifest=patient_contract_terms_20261019`, `preview_migrations=true`, todo o resto `false`.
- Execução B: mesmo SHA e manifesto, `apply_migrations=true`, `deploy_application=true`, o resto `false`.

## Riscos e pontos em aberto

- Assim que o app novo sair, **todo paciente logado fica bloqueado até aceitar os Termos**. Se o texto mudar depois do deploy, é preciso uma nova versão: migration nova, id e hash novos no app.
- **Integração Asaas (PR próprio):** cancelar a assinatura no Asaas, emitir o PIX da multa e das faturas pós-pagas e chamar a emissão mensal. Até ela entrar, o cancelamento fica com "cancelamento no provedor pendente" e o botão de cancelar fica escondido.
- O pós-pago ainda não libera as vidas na LSX. Este release cobre o aceite, a ativação, as faturas e a trava de cobrança.

## Proposta do vendedor → contrato (no mesmo release)

A migration 3, `20261019140200_eva_sales_proposal_contract_conversion.sql`, exige que o `eva_vendedor_proposta_20261019` já esteja aplicado.

- A proposta precisa estar no lead do CRM que já está vinculado ao portal do cliente (`source_lead_id` = lead da proposta, para a franquia receber a venda). Se não estiver, o sistema recusa com `sales_proposal_lead_mismatch` e a equipe precisa conciliar o cadastro.
- O cliente aceita a proposta no Financeiro (`eva_patient_sales_proposal_accept`), com os Termos atuais aceitos. A proposta precisa estar enviada, dentro da validade e no CPF dele.
- **Pessoa física e Empresa de 1 a 4 vidas a R$ 39,90:** a conversão usa o fluxo de contratação que já existe no portal. O cliente paga no portal, e o pagamento ativa o plano.
- **Empresa pós-paga:** a conversão cria o contrato pós-pago em rascunho. O aceite de faturamento no app ativa o contrato e emite as faturas.
- **Empresa pré-paga com 5 vidas ou mais:** é recusada por enquanto. Ainda não existe pagamento para os preços por faixa.
- Quando o contrato ativa, a proposta passa para CONFIRMADA.
