# Auditoria de prontidão: Financeiro EVA V11

**Data:** 09/08/2026  
**Branch de integração:** `feat/eva-finance-v11-unified`  
**Princípio:** evolução progressiva da V11. Nenhuma restauração de versão, reescrita de histórico ou liberação de efeito externo.

## Base já reutilizável

- Contratos, parcelas, pagamentos, recebíveis, contas a pagar, comissões, carteira, payouts e auditoria já existem na V11.
- O Command Center, DRE, previsão de caixa, orçamento, centros, unidades, franquia e BI já possuem read models.
- A V11 possui capacidades e flags de runtime; RLS e RPCs continuam sendo a autoridade para acesso.
- O gateway Asaas permanece em homologação e com chamadas externas bloqueadas. Ele não deve gerar cobrança, transferência ou pagamento nesta release.

## Correções aplicadas neste recorte

- `/erp` é somente um redirecionamento compatível para `/financeiro/operacao/contratos`.
- A navegação agora expõe **Financeiro**, sem o termo ERP.
- A tela financeira legada não contém botão, formulário ou comando de Pix/saque; apenas exibe saldo e repasses internos bloqueados.
- `src/lib/eva/v11/api.ts` contém contratos TypeScript para recebimento interno, revisão de aprovação, despesa e reversão. As migrations devem manter os nomes e parâmetros documentados ali.
- O guard de CI segue bloqueando referência ao provider descontinuado no código ativo, mas ignora somente o pacote de recuperação e seus testes históricos.

## Lacunas que ainda exigem implementação

| Dono | Entrega bloqueante                                                                                                   | Condição de integração                               |
| ---- | -------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------- |
| A    | Aprovação central, recebimento parcial, idempotência, reversão, escritor único de comissão, regras de franquia e RLS | pgTAP verde e contratos RPC compatíveis com `api.ts` |
| B    | Operação: contratos, receber, pagar e aprovações com dados reais                                                     | Usa apenas read models e comandos tipados            |
| C    | Financeiro, Gestão, Pessoas, Controle, RH de remuneração e vínculo comercial do lead                                 | Remove telas V11 genéricas no fluxo financeiro       |
| D    | Tipos, redirects, CI, testes E2E e evidência                                                                         | Integra somente commits testados dos demais donos    |

## Fluxo obrigatório para teste

`lead com vendedor/franquia -> contrato com snapshot da regra -> parcela -> recebimento confirmado -> aprovação interna -> recebível/caixa/DRE/comissão -> reversão auditável`

- PJ: regra configurável no RH, com vigência e snapshot no lead; a regra inicial divide a comissão elegível em três competências.
- CLT: plano RH vigente no snapshot.
- Franquia: 30% da receita líquida de cada recebimento de cliente ativo, acumulada e fechada por competência mensal.
- Um C-Level aprova, mas não aprova o próprio benefício, despesa ou regra.

## Gates de publicação

Não publicar enquanto algum item abaixo falhar:

- migrations, pgTAP, RLS e comandos idempotentes verdes;
- typecheck, lint, testes, build, E2E, Docker, secret scan e audit verdes;
- desktop e celular aprovados nas cinco áreas;
- smoke com perfis autorizados;
- `finance_posting` e `sales_commission` testados somente para efeitos internos;
- WhatsApp, e-mail, Salvy, Asaas externo, qualquer integração externa e `eva.queue_kernel` continuam OFF/fail-closed;
- zero campanhas em execução, zero fila externa executável e zero provider call.

## Evidência de release

Registrar na PR: SHA da branch e da main, migrations aplicadas, resultados de pgTAP/CI/E2E, capturas desktop/mobile, smoke por perfil, estado do VPS e estado de todos os gates. Falha em um gate exige correção para frente no módulo responsável; não há rollback de versão.
