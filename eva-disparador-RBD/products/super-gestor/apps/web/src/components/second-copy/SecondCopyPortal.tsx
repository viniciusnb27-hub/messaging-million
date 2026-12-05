import { LockKeyhole, LogOut, ShieldCheck } from "lucide-react";
import { brandStyle, publicContact, type BrandInput } from "./brand";
import { IdentifierStep } from "./IdentifierStep";
import { ErrorNotice, InfoNotice } from "./Notice";
import { OtpStep } from "./OtpStep";
import { PaymentStep } from "./PaymentStep";
import { ReceivablesStep } from "./ReceivablesStep";
import { ProcessingPanel, SessionExpiredPanel } from "./StatusPanels";
import { MOCK_OTP } from "./mock";
import type { PaymentMethod } from "./types";
import { useSecondCopyFlow, type SecondCopyFlowOptions } from "./use-second-copy-flow";
import "./second-copy.css";

export interface SecondCopyBranding extends BrandInput {
  shortName: string;
  productName?: string;
  logoUrl?: string;
  supportEmail?: string;
  supportPhone?: string;
}

export function SecondCopyPortal({
  branding,
  allowedMethods,
  flow: flowOptions,
}: {
  branding: SecondCopyBranding;
  allowedMethods: readonly PaymentMethod[];
  flow: SecondCopyFlowOptions;
}) {
  const flow = useSecondCopyFlow(flowOptions);
  const focus = flow.navigated;
  const isDemo = flowOptions.mode === "mock";
  const phone = publicContact(branding.supportPhone);
  const email = publicContact(branding.supportEmail);
  const inSession = flow.step === "LIST" || flow.step === "PROCESSING" || flow.step === "ISSUED";

  return (
    <div className="sc-page" style={brandStyle(branding)}>
      <a className="sc-skip-link" href="#sc-main">
        Pular para o conteúdo
      </a>
      <header className="sc-header">
        <div className="sc-header-inner">
          {branding.logoUrl ? (
            <img className="sc-logo" src={branding.logoUrl} alt={branding.shortName} />
          ) : (
            <span className="sc-logo-mark" aria-hidden>
              {branding.shortName.slice(0, 1).toUpperCase()}
            </span>
          )}
          <div className="sc-header-text">
            <strong>{branding.shortName}</strong>
            <span>Segunda via de pagamento</span>
          </div>
          {inSession && (
            <button type="button" className="sc-header-action" onClick={flow.restart}>
              <LogOut size={16} aria-hidden />
              <span>Sair</span>
            </button>
          )}
        </div>
      </header>

      <main id="sc-main" className="sc-main" tabIndex={-1}>
        {isDemo && (
          <p className="sc-demo-banner" role="note">
            Ambiente de demonstração. Os dados e o QR code são fictícios e não servem para pagar.
          </p>
        )}
        <div className="sc-card">
          {flow.error && <ErrorNotice>{flow.error}</ErrorNotice>}
          {flow.info && <InfoNotice>{flow.info}</InfoNotice>}

          {flow.step === "IDENTIFIER" && (
            <IdentifierStep
              value={flow.identifier}
              onChange={flow.setIdentifier}
              onSubmit={flow.requestCode}
              loading={flow.loading}
              focusOnMount={focus}
            />
          )}
          {flow.step === "OTP" && (
            <OtpStep
              destination={flow.destination || "o contato cadastrado"}
              onSubmit={flow.verifyCode}
              onBack={flow.backToIdentifier}
              onResend={flow.resendCode}
              loading={flow.loading}
              focusOnMount={focus}
              {...(isDemo ? { demoCode: MOCK_OTP } : {})}
            />
          )}
          {flow.step === "LIST" && (
            <ReceivablesStep
              receivables={flow.receivables}
              selectedId={flow.selectedId}
              onSelect={flow.selectReceivable}
              onIssue={flow.issue}
              allowedMethods={allowedMethods}
              loading={flow.issuing}
              focusOnMount={focus}
            />
          )}
          {flow.step === "PROCESSING" && flow.processing && (
            <ProcessingPanel
              amountCents={flow.processing.amountCents}
              requestId={flow.processing.requestId}
              refreshing={flow.loading}
              onRefresh={flow.refreshProcessing}
              onBack={flow.backToList}
              focusOnMount={focus}
            />
          )}
          {flow.step === "ISSUED" && flow.payment && (
            <PaymentStep payment={flow.payment} onBack={flow.backToList} focusOnMount={focus} />
          )}
          {flow.step === "EXPIRED" && (
            <SessionExpiredPanel onRestart={flow.restart} focusOnMount={focus} />
          )}
        </div>

        <aside className="sc-trust" aria-label="Segurança">
          <p>
            <ShieldCheck size={18} aria-hidden />
            <span>
              Seus dados só aparecem depois do código de confirmação. O acesso expira sozinho em
              poucos minutos.
            </span>
          </p>
          <p>
            <LockKeyhole size={18} aria-hidden />
            <span>Antes de confirmar, confira no app do banco o nome do recebedor e o valor.</span>
          </p>
          {(phone || email) && (
            <p className="sc-support">
              Dúvidas? Fale com {branding.shortName}
              {phone && (
                <>
                  {" "}
                  pelo <a href={`tel:${phone.replace(/[^\d+]/g, "")}`}>{phone}</a>
                </>
              )}
              {email && (
                <>
                  {phone ? " ou " : " "}
                  pelo e-mail <a href={`mailto:${email}`}>{email}</a>
                </>
              )}
              .
            </p>
          )}
        </aside>
      </main>
    </div>
  );
}
