# MobiMedical

A plataforma armazena apenas:

- identificador do beneficiário;
- pessoa e contrato vinculados;
- status;
- datas de provisioning, suspensão e cancelamento;
- link temporário de primeiro acesso;
- erro operacional;
- último sync.

Não armazena:

- queixa;
- diagnóstico;
- prontuário;
- receita;
- atestado;
- gravação;
- conversa;
- histórico clínico.

## Estados

`PENDING → PROVISIONING → ACTIVE`

Alternativas:

- `SUSPENDED`;
- `CANCELLED`;
- `ERROR`;
- `REQUIRES_MANUAL_REVIEW`.

Pagamento confirmado e provisioning são etapas distintas.

## Atualização de 2026-10-18: API pela EVA e cobrança pós-paga

O texto acima continua valendo. O que mudou foi o caminho até a MobiMedical.

### A MobiMedical já tem API, usada pela EVA

- A MobiMedical roda na plataforma **LSX**. A EVA já fala com a API da LSX de
  verdade, em produção: cria e atualiza paciente, consulta pacientes e **ativa
  ou inativa** o paciente pela chamada `toggle-patient-status`.
- O código fica na raiz do repositório da EVA (fora de `products/super-gestor`):
  `supabase/functions/_shared/mobmedical.ts`. A regra de suspensão por falta
  de pagamento está em `docs/operations/eva-asaas-lsx-suspension-20261016.md`
  (também na raiz da EVA).
- Por isso o super-gestor **não precisa** de um cliente próprio da LSX nem de
  um sandbox da MobiMedical para começar. A frase antiga de
  `docs/44_CRUZEIRO_LIFE_MOCK_TO_OPERATIONAL.md` ("não há client, sandbox ou
  provisioning real") vale só para o super-gestor sozinho.

### Caminho aprovado pelo dono (17/10/2026)

1. A **EVA fatura a Luto** todo mês como **empresa pós-paga**, pelo número de
   **vidas ativas**. A EVA já tem o contrato pós-pago de empresa na main (aceite
   de faturamento, fatura mensal; migration
   `20261019140100_eva_finance_contract_fidelity_postpaid.sql` da raiz da EVA).
2. As vidas são ativadas e inativadas na LSX **pela EVA**. O super-gestor só
   avisa a EVA (chamada servidor a servidor assinada) quando uma vida do plano
   entra ou sai.
3. **Sem divisão automática do pagamento** no começo. A família paga a
   mensalidade à Luto (Asaas da própria Luto) e a Luto paga a fatura da EVA.
4. A conta Asaas de produção da MobiMedical **nunca** é ligada a banco de
   testes.

### O que ainda falta

- **Preço por vida, mínimo de vidas e prazo de fidelidade:** não foram
  respondidos pelo cliente (pergunta 17 de `docs/47_CRUZEIRO_LIFE_LANCAMENTO.md`).
  Nenhum valor real está gravado no repositório.
- **Vidas de empresa parceira na EVA:** dependem do PR #472 da EVA (segundo o
  relatório de 17/10, ainda aberto; confirmar o ramo antes de usar). Hoje as
  vidas entram uma por vez e cada pessoa precisa entrar no portal da EVA com o
  próprio CPF para dar consentimento. Dependente sem CPF (uma criança, por
  exemplo) não entra por esse caminho. Falta definir quem dá o consentimento
  pelos menores.
- **Lado do super-gestor:** gravar as vidas do plano (beneficiários), mandar o
  aviso à EVA e mostrar o status real na tela de Telemedicina (frentes L5, L7
  e L26). Hoje o provider continua `fake` e a vida fica "em ativação" depois do
  pagamento.
- **A LSX não manda aviso automático** de mudança de status: o super-gestor
  terá de consultar a situação pela EVA de tempos em tempos.
