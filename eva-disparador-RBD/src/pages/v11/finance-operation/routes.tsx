import { FinanceOperationPage } from "./FinanceOperationPage";

export function FinanceOperationContractsPage() {
  return <FinanceOperationPage section="contratos" />;
}

export function FinanceOperationReceivablesPage() {
  return <FinanceOperationPage section="receber" />;
}

export function FinanceOperationPayablesPage() {
  return <FinanceOperationPage section="pagar" />;
}

export function FinanceOperationApprovalsPage() {
  return <FinanceOperationPage section="aprovacoes" />;
}
