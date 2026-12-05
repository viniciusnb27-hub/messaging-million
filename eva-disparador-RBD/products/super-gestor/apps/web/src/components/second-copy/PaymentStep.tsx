import { ArrowLeft, CheckCircle2, Clock, ExternalLink, FileDown } from "lucide-react";
import { AmountBreakdown } from "./AmountBreakdown";
import { CopyButton } from "./CopyButton";
import { formatCents, formatDateBR, formatDateTimeBR, parseDateTime } from "./format";
import { InfoNotice } from "./Notice";
import { StepHeading } from "./StepHeading";
import type { IssuedBoleto, IssuedPayment, IssuedPix } from "./types";

export function PixSection({
  pix,
  totalLabel,
  now = new Date(),
}: {
  pix: IssuedPix;
  totalLabel: string;
  now?: Date;
}) {
  const expiresAt = parseDateTime(pix.expiresAt);
  const expired = expiresAt ? expiresAt.getTime() <= now.getTime() : false;
  return (
    <section className="sc-pay-section" aria-labelledby="sc-pix-title">
      <h2 id="sc-pix-title" className="sc-section-title">
        Pague com Pix
      </h2>
      {expired ? (
        <p className="sc-validity is-expired" role="alert">
          <Clock size={16} aria-hidden />
          Este Pix venceu. Volte às parcelas e gere um novo.
        </p>
      ) : (
        <>
          <p className="sc-muted">
            No app do seu banco, escolha Pix copia e cola e cole o código abaixo.
          </p>
          <div className="sc-code-box">
            <span className="sc-code-label">Código Pix copia e cola</span>
            <code>{pix.payload}</code>
          </div>
          <CopyButton
            value={pix.payload}
            label="Copiar código Pix"
            copiedLabel="Código Pix copiado!"
            copiedMessage="Código Pix copiado. Agora cole no app do seu banco."
            className="sc-button sc-button-primary sc-button-block"
          />
          {expiresAt && (
            <p className="sc-validity">
              <Clock size={16} aria-hidden />
              Este Pix vale até {formatDateTimeBR(pix.expiresAt)}.
            </p>
          )}
          {pix.imageSrc && (
            <figure className="sc-qr">
              <img
                src={pix.imageSrc}
                alt={`QR code Pix para pagar ${totalLabel}`}
                width={220}
                height={220}
              />
              <figcaption>
                Vai pagar por outro aparelho? Abra o app do banco, escolha Pix e aponte a câmera
                para o QR code.
              </figcaption>
            </figure>
          )}
        </>
      )}
    </section>
  );
}

export function BoletoSection({ boleto }: { boleto: IssuedBoleto }) {
  return (
    <section className="sc-pay-section" aria-labelledby="sc-boleto-title">
      <h2 id="sc-boleto-title" className="sc-section-title">
        Pague com boleto
      </h2>
      {boleto.identificationField && (
        <>
          <div className="sc-code-box">
            <span className="sc-code-label">Linha digitável</span>
            <code>{boleto.identificationField}</code>
          </div>
          <CopyButton
            value={boleto.identificationField.replace(/\D/g, "")}
            label="Copiar linha digitável"
            copiedLabel="Linha digitável copiada!"
            copiedMessage="Linha digitável copiada. Cole no app do seu banco, em pagar boleto."
            className="sc-button sc-button-primary sc-button-block"
          />
        </>
      )}
      {boleto.bankSlipUrl && (
        <a
          className="sc-button sc-button-secondary sc-button-block"
          href={boleto.bankSlipUrl}
          target="_blank"
          rel="noopener noreferrer"
        >
          <FileDown size={18} aria-hidden />
          <span>Abrir boleto em PDF</span>
          <span className="sc-visually-hidden"> (abre em outra aba)</span>
        </a>
      )}
      <p className="sc-muted sc-small">O boleto pode levar até 3 dias úteis para ser compensado.</p>
    </section>
  );
}

export function PaymentStep({
  payment,
  onBack,
  focusOnMount,
}: {
  payment: IssuedPayment;
  onBack: () => void;
  focusOnMount?: boolean;
}) {
  const total = formatCents(payment.amounts.totalCents);
  const isPix = payment.method === "PIX";
  return (
    <div className="sc-step">
      <div className="sc-success-icon" aria-hidden>
        <CheckCircle2 size={40} />
      </div>
      <StepHeading
        eyebrow="Segunda via pronta"
        title={isPix ? "Pix disponível" : "Boleto disponível"}
        focusOnMount={focusOnMount}
      />
      <div className="sc-total">
        <span>Total a pagar</span>
        <strong>{total}</strong>
        {payment.dueDate && (
          <small>Parcela com vencimento em {formatDateBR(payment.dueDate)}</small>
        )}
      </div>

      {payment.pix && <PixSection pix={payment.pix} totalLabel={total} />}
      {payment.boleto && <BoletoSection boleto={payment.boleto} />}

      {payment.invoiceUrl && (
        <a className="sc-link" href={payment.invoiceUrl} target="_blank" rel="noopener noreferrer">
          <ExternalLink size={16} aria-hidden /> Ver a cobrança completa
          <span className="sc-visually-hidden"> (abre em outra aba)</span>
        </a>
      )}

      <AmountBreakdown amounts={payment.amounts} />

      <InfoNotice title="Já pagou?">
        A confirmação do pagamento pode levar alguns minutos. Não precisa pagar de novo nem mandar
        comprovante.
      </InfoNotice>

      <button type="button" className="sc-button sc-button-ghost sc-button-block" onClick={onBack}>
        <ArrowLeft size={18} aria-hidden />
        <span>Voltar às parcelas</span>
      </button>
    </div>
  );
}
