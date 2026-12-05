---
id: EDEN-EVA-FINANCE-CONTROL-MODEL-FINAL-20260818
status: CANONICAL_SCOPE_AMENDMENT
parent_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
owner: Eden / Finance / Terra
priority: P0_FINANCIAL_INTEGRITY
single_ledger_required: true
external_money_effects: SEPARATE_GO
---

# EVA — MODELO FINAL DE CONTROLE FINANCEIRO

## 1. Princípio

A EVA controla o negócio financeiro sem criar segundo ERP, ledger, wallet ou DRE paralela.

```text
FINANCE V11 = AUTORIDADE ÚNICA
BANK/ASAAS/PIX = PROVIDERS DE EFEITO E CONFIRMAÇÃO
UI = COMMANDS + READ MODELS
TREASURY/WALLET = PROJEÇÕES E SUBLEDGERS DO JOURNAL ÚNICO
CONTABILIDADE EXTERNA = CONSUMIDORA DE EVIDÊNCIA/EXPORTAÇÃO
```

## 2. O que preservar

- `eva_finance_contracts`;
- `eva_finance_payments`;
- `eva_finance_receivables`;
- `eva_finance_payables`;
- `eva_finance_sales_allocations`;
- `eva_finance_commission_rules`;
- `eva_finance_franchise_programs`;
- contratos/receber/pagar/aprovações internas;
- DRE, caixa, dívida, orçamento, centros/unidades;
- maker-checker;
- reversal/compensation sem apagar histórico;
- Treasury/subaccounts/wallet prebuilds.

## 3. Dimensões canônicas

```text
empresa_id
legal_entity_id
business_unit_id
franchise_id
product_id
customer_id / supplier_id / person_id / shareholder_id
contract_id / order_id / opportunity_id
project_id / campaign_id
account_id / account_code
cost_center_id / profit_center_id
competence_date
cash_date
currency
source_system
correlation_id
```

Nenhuma dimensão é inferida apenas por nome, URL ou campo livre.

## 4. Master data financeiro

Criar/normalizar sem duplicar autoridades:

- contrapartes multipapel: cliente, fornecedor, colaborador, seller, sócio, parceiro, franquia, entidade relacionada;
- contas Treasury/bancárias/lógicas;
- dados bancários versionados e aprovados;
- cartões/adiantamentos/caixas internos;
- plano de contas e mappings contábeis versionados;
- centros de custo/resultado;
- unidades, produtos, projetos e campanhas;
- entidades jurídicas com vigência;
- categorias fiscais/documentais;
- asset classes e políticas de capitalização/depreciação;
- allocation drivers para custos compartilhados;
- termos de pagamento/cobrança;
- owner, source, effective dates, status e audit.

## 5. Order-to-Cash

```text
oportunidade ganha
→ proposta aceita/versionada
→ contrato
→ billing schedule
→ invoice/receivable
→ payment intent
→ confirmação/receipt
→ reconciliação
→ receita/resultado conforme base aprovada
→ cobrança/refund/reversal/cancellation
```

- seller/product/source/UTM preservados;
- recebido não equivale automaticamente a receita reconhecida;
- pagamento confirmado cancela cobrança futura;
- chargeback/refund/reversal são compensatórios;
- cobrança versionada e shadow-first;
- disputa pausa automação;
- canal exige consent/base/policy/GO;
- modificação de contrato atualiza billing/revenue schedule de forma versionada.

## 6. Procure-to-Pay

```text
expense/purchase request
→ classificação e dimensão
→ fornecedor/documento
→ aprovação
→ commitment/reservation
→ payable
→ due/aging
→ payment request
→ payment receipt
→ reconciliation
```

Controles:

- thresholds por valor/tipo/centro;
- maker-checker;
- conflito de interesse e autoaprovação negados;
- duplicidade de NF/documento/valor/fornecedor;
- fornecedor bloqueado/inativo negado;
- onboarding de fornecedor com identidade fiscal, beneficiário, risco e owner;
- alteração de dados bancários exige dupla validação e cooling period conforme policy;
- anexos com hash e autorização server-side;
- commitment aparece no caixa antes do pagamento;
- pagamento real provider-gated.

## 7. Documentos, fiscal e contabilidade

- NF, boleto, comprovante, contrato, recibo e documento fiscal;
- hash, owner, contraparte, competência, valor, status e retenção;
- calendário de obrigações fiscais/societárias;
- retenções/impostos vinculados à fonte;
- pacote mensal para contabilidade;
- exportação versionada com mappings/checksum;
- retorno da contabilidade como journal proposal/reconciliation, não overwrite;
- documento ausente cria pendência e pode bloquear fechamento.

## 8. Reembolsos, cartões, adiantamentos e despesas

Criar ciclo:

```text
expense/advance/card transaction
→ submit evidence
→ classify/dimension
→ approve
→ reimburse/settle
→ reconcile
```

Controles:

- política por categoria/valor/papel;
- comprovante obrigatório conforme threshold;
- duplicidade e gasto fora de política sinalizados;
- adiantamento precisa prestação de contas e saldo residual;
- cartão/beneficiário/centro/projeto vinculados;
- reembolso não é folha nem comissão;
- dinheiro real permanece gated.

Rotas candidatas:

```text
/financeiro/despesas
/financeiro/cartoes-adiantamentos
```

## 9. CAPEX, ativos, prepaids e depreciação

Controlar sem criar contabilidade paralela:

- purchase/capitalization proposal;
- asset class, owner, location/unit/product;
- useful life/method/source;
- acquisition/in-service/disposal dates;
- depreciation/amortization schedule como proposal/read model reconciliável;
- impairment/disposal/transfer;
- prepaid expense e competência mensal;
- vínculo com documento/payable/project;
- export/tie-out para contabilidade.

Rota candidata: `/financeiro/ativos`.

Política fiscal/contábil final deve vir de fonte aprovada; ausência mantém proposta `PENDING_REVIEW`, sem posting automático.

## 10. Fechamento mensal

Rota `/financeiro/fechamento`.

```text
OPEN → PRE_CLOSE → RECONCILING → REVIEW → APPROVED → LOCKED
→ REOPENED_BY_APPROVAL
```

Checklist:

1. bank/treasury;
2. recebíveis/pagamentos;
3. payables/despesas/documentos;
4. reembolsos/cartões/adiantamentos;
5. folha/PJ/comissões/remunerações;
6. impostos/obrigações;
7. accruals/deferrals/prepaids;
8. ativos/depreciação/amortização;
9. dívida/juros/taxas;
10. allocations/shared costs;
11. intercompany;
12. orçamento x realizado;
13. DRE/resultado;
14. caixa livre/comprometido;
15. reservas/waterfall;
16. aprovação/lock.

Período bloqueado só recebe ajuste compensatório ou reabertura aprovada/auditada.

## 11. Treasury, liquidez e waterfall

Buckets:

```text
PENDING_RELEASE
AVAILABLE
RESERVED
NET_POSITION
```

Separar saldo contábil, banco conciliado, caixa livre, comprometido, reserva mínima, dívida/obrigações, runway, lucro contábil, distribuível e caixa distribuível.

```text
legal/tax
→ CLT
→ PJ/serviços
→ fornecedores críticos
→ dívida
→ reservas aprovadas
→ obrigações societárias/intercompany
→ profit pool
```

Distribuição somente após fechamento, conciliação, obrigações e aprovação.

## 12. Rateio de custos e shared services

Custos Yatta compartilhados entre produtos/unidades precisam de regra versionada:

- driver: receita, vidas, headcount, usage, horas ou base aprovada;
- origem/destino;
- competência;
- effective dates;
- owner/approver;
- preview/impact;
- allocation journal proposal;
- reversal/recalculation auditável.

Não permitir rateio manual sem regra/source. Visões gerenciais mostram antes/depois do rateio.

Rota candidata: `/financeiro/rateios`.

## 13. Intercompany e consolidação

- dois lados vinculados;
- due-to/due-from fecham;
- divergência impede consolidação/distribuição;
- entidade/participação/vigência por snapshot;
- franquia externa não é DRE própria da Yatta;
- consolidação elimina intercompany sem apagar journals originais;
- shared service/intercompany charge precisa contrato/regra e tie-out.

## 14. Regras societárias/econômicas

- Yatta: Ederson 75%, Daniel 25%;
- profit pool Yatta: 50% reserva/50% sócios, depois 75/25, somente distribuível;
- MobiPedidos: Yatta 2/3, Michael 1/3;
- dívida MobiPedidos→Yatta R$10.000, originada R$5.000 Ederson + R$5.000 Daniel;
- Michael: 10% lucro líquido MobiMedical como remuneração de função, não equity/comissão;
- financiamento R$40.000 com termos pendentes.

```text
PENDING_BUSINESS_DEFINITION
→ zero posting/effect
→ candidate config
→ C-Level/legal/accounting review
→ approved version/effective date
→ runtime eligibility
```

Não inventar base, competência, imposto ou vigência.

## 15. Budget, forecast e cenários

`/financeiro/planejamento`:

- orçamento por drivers;
- versões/cenários base/downside/upside;
- headcount, vidas, clientes, preço, churn, volume, providers e capacidade;
- rolling forecast;
- preço/volume/mix;
- owner/assumption/source;
- aprovação/lock;
- nenhuma premissa escondida no frontend.

## 16. Unit economics e North Star financeira

- vidas pagantes/cadastradas/ativas;
- MRR/ARR quando aplicável;
- new/expansion/contraction/churn;
- gross/net retention;
- CAC/payback/LTV versionados;
- gross/contribution/EBITDA gerencial;
- custo por vida ativa/consulta/atendimento;
- margem por produto/unidade/canal/parceiro/segmento;
- aging/inadimplência/DSO/DPO;
- runway/cash coverage;
- working capital;
- before/after allocation.

Sem fonte/tie-out = `N/D`.

## 17. Fraude, anomalia e integridade

Regras/alerts:

- documento duplicado/quase duplicado;
- fornecedor novo + conta bancária alterada + pagamento urgente;
- valor/fracionamento perto do threshold;
- autoaprovação/conflito;
- beneficiário divergente;
- pagamento fora de contrato/documento;
- volume/frequência anormais;
- alteração de master data seguida de efeito;
- reconciliação pendente/UNKNOWN aging.

Alertar/investigar; não acusar fraude automaticamente. Efeito sensível pode ser reservado/bloqueado conforme policy.

## 18. Telas finais

Manter/elevar:

- `/financeiro/gestao`;
- operation contracts/receivables/payables/approvals;
- cash, budget, debt, DRE, centers, units, people.

Criar/materializar:

- `/financeiro/treasury`;
- `/financeiro/cobranca`;
- `/financeiro/fornecedores`;
- `/financeiro/documentos`;
- `/financeiro/despesas`;
- `/financeiro/cartoes-adiantamentos`;
- `/financeiro/ativos`;
- `/financeiro/rateios`;
- `/financeiro/fechamento`;
- `/financeiro/intercompany`;
- `/financeiro/planejamento`;
- `/financeiro/contabilidade`.

## 19. Segurança financeira

- zero escrita financeira genérica pelo browser;
- commands capability-scoped;
- dupla aprovação por threshold/policy;
- idempotency/unique keys;
- append-only;
- saldo derivado;
- zero double-spend;
- UNKNOWN reserva/reconcilia;
- sem blind retry;
- dados bancários redigidos;
- documentos/signed URL curta;
- separation of duties/access review;
- mudança bancária sensível maker-checker/cooling period;
- hard delete proibido.

## 20. Testes

- duplicate invoice/document denied;
- vendor bank change requires second validation;
- expense without required evidence denied;
- advance must reconcile;
- self-approval denied;
- cross-tenant/unit denied;
- period lock enforced;
- reversal compensates;
- bank reconciliation ties;
- asset/prepaid schedules tie to approved source;
- allocation rule required and balanced;
- intercompany two sides tie;
- paid stops collection/dispute pauses;
- UNKNOWN not blindly retried;
- distribution blocked before close/tax/reserve/debt;
- no profit from bank balance;
- no revenue from payment alone;
- zero double-spend;
- real provider denied without GO.

## 21. Definition of Done

```text
single ledger
+ O2C/P2P
+ expenses/cards/advances
+ documents/fiscal
+ CAPEX/assets/prepaids
+ allocations
+ collections
+ treasury/reconciliation
+ close/lock
+ intercompany
+ scenarios/unit economics
+ anomaly controls
+ maker-checker/audit
+ negative/concurrency tests
```

Bancos/providers podem permanecer gated; controles internos, telas, commands, read models e evidências não.
