import { useCallback, useEffect, useRef, useState } from "react";
import { MOCK_DESTINATION, MOCK_OTP, buildMockIssueResponse } from "./mock";
import { normalizeIssueResponse } from "./normalize";
import { PortalError, callPortal, type PortalInvoke } from "./portal-client";
import type {
  IssuedPayment,
  PaymentGateway,
  PaymentMethod,
  PublicReceivable,
  RawIssueResponse,
} from "./types";

export type SecondCopyStep = "IDENTIFIER" | "OTP" | "LIST" | "PROCESSING" | "ISSUED" | "EXPIRED";

export interface SecondCopyFlowOptions {
  mode: "mock" | "live";
  invoke: PortalInvoke;
  tenantSlug: string;
  gateway: PaymentGateway;
  tokenMinutes: number;
  mockReceivables: () => PublicReceivable[];
}

interface Processing {
  requestId: string;
  amountCents: bigint;
  method: PaymentMethod;
  receivable?: PublicReceivable;
}

const POLL_INTERVAL_MS = 2500;
const POLL_MAX_ATTEMPTS = 30;
// setTimeout dispara na hora com valores acima de 2^31-1 ms (~24 dias).
const MAX_TIMER_MS = 2_147_483_647;

function messageOf(error: unknown, fallback: string): string {
  return error instanceof Error && error.message ? error.message : fallback;
}

/** Máquina de estados da segunda via: identificação, código, parcelas, emissão. */
export function useSecondCopyFlow(options: SecondCopyFlowOptions) {
  const { mode, invoke, tenantSlug, gateway, tokenMinutes, mockReceivables } = options;
  const [step, setStepState] = useState<SecondCopyStep>("IDENTIFIER");
  const [navigated, setNavigated] = useState(false);
  const [identifier, setIdentifier] = useState("");
  const [digits, setDigits] = useState("");
  const [challengeId, setChallengeId] = useState("");
  const [destination, setDestination] = useState("");
  const [token, setToken] = useState("");
  const [sessionExpiresAt, setSessionExpiresAt] = useState<number | null>(null);
  const [receivables, setReceivables] = useState<PublicReceivable[]>([]);
  const [selectedId, setSelectedId] = useState<string | undefined>();
  const [issuing, setIssuing] = useState<PaymentMethod | null>(null);
  const [payment, setPayment] = useState<IssuedPayment | null>(null);
  const [processing, setProcessing] = useState<Processing | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [info, setInfo] = useState<string | null>(null);
  const sessionExpired = useRef(false);

  const setStep = useCallback((next: SecondCopyStep) => {
    setNavigated(true);
    setStepState(next);
  }, []);

  const clearSession = useCallback(() => {
    setToken("");
    setSessionExpiresAt(null);
    setReceivables([]);
    setSelectedId(undefined);
    setProcessing(null);
    setIssuing(null);
  }, []);

  const expireSession = useCallback(() => {
    sessionExpired.current = true;
    clearSession();
    setPayment(null);
    setLoading(false);
    setError(null);
    setInfo(null);
    setStep("EXPIRED");
  }, [clearSession, setStep]);

  const handleError = useCallback(
    (caught: unknown, fallback: string) => {
      if (caught instanceof PortalError && caught.kind === "SESSION_EXPIRED") {
        expireSession();
        return;
      }
      setError(messageOf(caught, fallback));
    },
    [expireSession],
  );

  // Relógio da sessão. Quem ainda está escolhendo a parcela volta ao início;
  // quem já está com o Pix ou boleto na tela continua vendo o código.
  useEffect(() => {
    if (!sessionExpiresAt) return;
    const timer = window.setTimeout(
      () => {
        sessionExpired.current = true;
        if (step === "LIST" || step === "PROCESSING") expireSession();
      },
      Math.min(MAX_TIMER_MS, Math.max(0, sessionExpiresAt - Date.now())),
    );
    return () => window.clearTimeout(timer);
  }, [expireSession, sessionExpiresAt, step]);

  const requestCode = useCallback(
    async (documentDigits: string, resend = false) => {
      setError(null);
      setInfo(null);
      setLoading(true);
      try {
        if (mode === "mock") {
          setDigits(documentDigits);
          setChallengeId("mock-challenge");
          setDestination(MOCK_DESTINATION);
          if (resend) setInfo("Mandamos um novo código.");
          else setStep("OTP");
          return;
        }
        const result = await callPortal<{
          accepted?: boolean;
          challengeId?: string;
          destinationMasked?: string;
        }>(invoke, { action: "request", tenantSlug, identifier: documentDigits });
        setDigits(documentDigits);
        if (!result.challengeId) {
          setInfo(
            "Se este CPF ou CNPJ estiver cadastrado, você vai receber um código em instantes. Confira o WhatsApp ou o e-mail.",
          );
          return;
        }
        setChallengeId(result.challengeId);
        setDestination(result.destinationMasked ?? "o contato cadastrado");
        if (resend) setInfo("Mandamos um novo código.");
        else setStep("OTP");
      } catch (caught) {
        handleError(caught, "Não foi possível mandar o código. Tente de novo.");
      } finally {
        setLoading(false);
      }
    },
    [handleError, invoke, mode, setStep, tenantSlug],
  );

  const verifyCode = useCallback(
    async (code: string) => {
      setError(null);
      setInfo(null);
      setLoading(true);
      try {
        let result: { token: string; expiresAt?: string; receivables?: PublicReceivable[] };
        if (mode === "mock") {
          if (code !== MOCK_OTP) throw new Error("Código incorreto. Na demonstração, use 123456.");
          result = {
            token: "mock-session",
            expiresAt: new Date(Date.now() + tokenMinutes * 60_000).toISOString(),
            receivables: mockReceivables(),
          };
        } else {
          result = await callPortal(invoke, { action: "verify", challengeId, otp: code });
        }
        const expires = result.expiresAt ? Date.parse(result.expiresAt) : Number.NaN;
        sessionExpired.current = false;
        setToken(result.token);
        setSessionExpiresAt(Number.isNaN(expires) ? Date.now() + tokenMinutes * 60_000 : expires);
        setReceivables(result.receivables ?? []);
        setSelectedId(undefined);
        setStep("LIST");
      } catch (caught) {
        handleError(caught, "Código incorreto. Confira e tente de novo.");
      } finally {
        setLoading(false);
      }
    },
    [challengeId, handleError, invoke, mockReceivables, mode, setStep, tokenMinutes],
  );

  const applyOutcome = useCallback(
    (raw: RawIssueResponse, method: PaymentMethod, receivable?: PublicReceivable): boolean => {
      const outcome = normalizeIssueResponse(raw, { method, receivable });
      if (outcome.kind === "issued") {
        setPayment(outcome.payment);
        setProcessing(null);
        setStep("ISSUED");
        return true;
      }
      if (outcome.kind === "processing") {
        setProcessing((current) =>
          current?.requestId === outcome.requestId
            ? { ...current, amountCents: outcome.amountCents }
            : {
                requestId: outcome.requestId,
                amountCents: outcome.amountCents,
                method,
                receivable,
              },
        );
        setStep("PROCESSING");
        return false;
      }
      setProcessing(null);
      setError(outcome.message);
      setStep("LIST");
      return true;
    },
    [setStep],
  );

  const issue = useCallback(
    async (method: PaymentMethod) => {
      const receivable = receivables.find((item) => item.installmentId === selectedId);
      if (!receivable) return;
      setError(null);
      setInfo(null);
      setIssuing(method);
      try {
        const raw: RawIssueResponse =
          mode === "mock"
            ? buildMockIssueResponse({ receivable, method, gateway })
            : await callPortal<RawIssueResponse>(invoke, {
                action: "issue",
                token,
                installmentId: receivable.installmentId,
                method,
              });
        applyOutcome(raw, method, receivable);
      } catch (caught) {
        handleError(caught, "Não foi possível gerar a cobrança. Tente de novo.");
      } finally {
        setIssuing(null);
      }
    },
    [applyOutcome, gateway, handleError, invoke, mode, receivables, selectedId, token],
  );

  const processingRequestId = processing?.requestId;
  const processingMethod = processing?.method;
  const processingReceivable = processing?.receivable;

  const refreshProcessing = useCallback(
    async (silent: boolean): Promise<boolean> => {
      if (!processingRequestId || !processingMethod || !token || mode === "mock") return true;
      if (!silent) setLoading(true);
      try {
        const raw = await callPortal<RawIssueResponse>(invoke, {
          action: "status",
          token,
          requestId: processingRequestId,
        });
        return applyOutcome(
          { requestId: processingRequestId, ...raw },
          processingMethod,
          processingReceivable,
        );
      } catch (caught) {
        if (caught instanceof PortalError && caught.kind === "SESSION_EXPIRED") {
          expireSession();
          return true;
        }
        if (!silent) handleError(caught, "Não foi possível consultar a cobrança.");
        return false;
      } finally {
        if (!silent) setLoading(false);
      }
    },
    [
      applyOutcome,
      expireSession,
      handleError,
      invoke,
      mode,
      processingMethod,
      processingReceivable,
      processingRequestId,
      token,
    ],
  );

  // Consulta automática enquanto a cobrança é gerada (até ~75 segundos).
  useEffect(() => {
    if (step !== "PROCESSING" || !processingRequestId || mode === "mock") return;
    let active = true;
    let attempts = 0;
    const timer = window.setInterval(() => {
      attempts += 1;
      if (!active || attempts > POLL_MAX_ATTEMPTS) {
        window.clearInterval(timer);
        return;
      }
      void refreshProcessing(true).then((finished) => {
        if (finished) window.clearInterval(timer);
      });
    }, POLL_INTERVAL_MS);
    return () => {
      active = false;
      window.clearInterval(timer);
    };
  }, [mode, processingRequestId, refreshProcessing, step]);

  const backToList = useCallback(() => {
    setError(null);
    setInfo(null);
    setPayment(null);
    setProcessing(null);
    if (sessionExpired.current) {
      expireSession();
      return;
    }
    setStep("LIST");
  }, [expireSession, setStep]);

  const backToIdentifier = useCallback(() => {
    setError(null);
    setInfo(null);
    setStep("IDENTIFIER");
  }, [setStep]);

  const restart = useCallback(() => {
    sessionExpired.current = false;
    clearSession();
    setError(null);
    setInfo(null);
    setChallengeId("");
    setPayment(null);
    setStep("IDENTIFIER");
  }, [clearSession, setStep]);

  return {
    step,
    navigated,
    identifier,
    setIdentifier,
    destination,
    receivables,
    selectedId,
    selectReceivable: (item: PublicReceivable) => {
      setError(null);
      setSelectedId(item.installmentId);
    },
    issuing,
    payment,
    processing,
    loading,
    error,
    info,
    requestCode: (documentDigits: string) => void requestCode(documentDigits),
    resendCode: () => void requestCode(digits, true),
    verifyCode: (code: string) => void verifyCode(code),
    issue: (method: PaymentMethod) => void issue(method),
    refreshProcessing: () => void refreshProcessing(false),
    backToList,
    backToIdentifier,
    restart,
  };
}
