import { Clock, Hourglass, RefreshCw } from "lucide-react";
import { formatCents } from "./format";
import { Spinner } from "./Notice";
import { StepHeading } from "./StepHeading";

export function ProcessingPanel({
  amountCents,
  requestId,
  refreshing,
  onRefresh,
  onBack,
  focusOnMount,
}: {
  amountCents: bigint;
  requestId: string;
  refreshing: boolean;
  onRefresh: () => void;
  onBack: () => void;
  focusOnMount?: boolean;
}) {
  return (
    <div className="sc-step" aria-busy={refreshing}>
      <div className="sc-success-icon is-waiting" aria-hidden>
        <Hourglass size={40} />
      </div>
      <StepHeading
        eyebrow="Quase lá"
        title="Gerando sua cobrança"
        description="Estamos preparando o Pix ou boleto com o valor atualizado. Isso costuma levar poucos segundos e esta tela atualiza sozinha."
        focusOnMount={focusOnMount}
      />
      <div className="sc-total">
        <span>Valor atualizado</span>
        <strong>{formatCents(amountCents)}</strong>
        <small>Protocolo {requestId}</small>
      </div>
      <button
        type="button"
        className="sc-button sc-button-primary sc-button-block"
        disabled={refreshing}
        onClick={onRefresh}
      >
        {refreshing ? <Spinner /> : <RefreshCw size={18} aria-hidden />}
        <span>{refreshing ? "Consultando..." : "Atualizar agora"}</span>
      </button>
      <button type="button" className="sc-button sc-button-ghost sc-button-block" onClick={onBack}>
        Voltar às parcelas
      </button>
      <p className="sc-muted sc-small">Pedir de novo não cria outra cobrança.</p>
    </div>
  );
}

export function SessionExpiredPanel({
  onRestart,
  focusOnMount,
}: {
  onRestart: () => void;
  focusOnMount?: boolean;
}) {
  return (
    <div className="sc-step">
      <div className="sc-success-icon is-waiting" aria-hidden>
        <Clock size={40} />
      </div>
      <StepHeading
        eyebrow="Sessão encerrada"
        title="Sua sessão expirou"
        description="Por segurança, o acesso às parcelas dura poucos minutos. Confirme seu CPF ou CNPJ de novo para continuar."
        focusOnMount={focusOnMount}
      />
      <button
        type="button"
        className="sc-button sc-button-primary sc-button-block"
        onClick={onRestart}
      >
        Começar de novo
      </button>
    </div>
  );
}
