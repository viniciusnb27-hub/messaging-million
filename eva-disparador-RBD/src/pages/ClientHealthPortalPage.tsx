import { useEffect, useMemo, useRef, useState } from "react";
import { Link, useLocation, useNavigate } from "react-router-dom";
import { useQueryClient } from "@tanstack/react-query";
import {
  ArrowRight,
  Brain,
  Building2,
  CalendarDays,
  Check,
  ChevronRight,
  CreditCard,
  HeartPulse,
  KeyRound,
  LifeBuoy,
  Lock,
  Moon,
  Phone,
  RefreshCcw,
  ShieldCheck,
  Sun,
  UserRound,
  Users,
  Video,
} from "lucide-react";
import {
  PatientPaymentsPanel,
  PatientProfilePanel,
} from "@/components/patient/PatientAccountPanels";
import { parseClinicReturn, patientPortalRecoveryUrl } from "@/lib/patient-clinic-return";
import {
  PATIENT_EMERGENCY_AUTOSTART_WINDOW_MS,
  PATIENT_PAID_PA_CONSENT_TEXT,
  wantsPatientEmergencyAutostart,
} from "@/lib/patient-emergency-autostart";
import "@/components/patient/patient-tokens.css";
import "./patient-portal.css";
import "@/components/patient/patient-finance.css";
import { Button } from "@/components/ui/button";
import {
  useClientAppointmentRequest,
  useClinicEmergencySession,
  useClinicPatientTrial,
  useClinicPatientPaidPreparation,
  useClinicPatientTrialEligibility,
  useClientHealthPortal,
  isClinicCoverageDenied,
  useClientPaymentPortal,
  useClinicCatalog,
  usePrefetchClinicTimes,
  isPatientPortalAccountOnlyState,
  isSafeEmergencySessionUrl,
  clinicOnboardingMessage,
  invalidateClientScope,
} from "@/lib/eva/clinic-client";
import {
  formatSpecialtyPrice,
  isMentalHealthSpecialty,
  isPsychologySpecialty,
  specialtyLabel,
  type CatalogSpecialty,
} from "@/lib/eva/clinic-catalog";
import { usePatientCompatibleAuth as useAuth } from "@/hooks/usePatientAuth";
import { isPatientBffEnabled } from "@/lib/patient-auth-client";
import PatientPlansPanel from "@/components/patient/PatientPlansPanel";
import { FREE_VISIT_USED_MESSAGE, isFreeVisitRefusal } from "@/lib/eva/clinic-free-visit";
import PatientPaidConsultation from "@/components/patient/PatientPaidConsultation";
import PatientSessionPackage from "@/components/patient/PatientSessionPackage";
import { usePatientSessionPackageContext } from "@/lib/patient-session-package-client";
import PatientConsultationHistory from "@/components/patient/PatientConsultationHistory";
import PatientEmergencyCancel from "@/components/patient/PatientEmergencyCancel";
import PatientQueueModal, { type PatientQueuePhase } from "@/components/patient/PatientQueueModal";
import {
  PatientCompanyLivesSection,
  PatientContractsSection,
  PatientSupportLink,
  PatientInvoicesSection,
  PatientProposalsSection,
  usePatientSalesProposals,
} from "@/components/patient/PatientFinanceSections";
import { usePatientPlanContext } from "@/lib/patient-plan-client";

// Familiar + pessoa adicional: LSX plan 206 may not accept the extra person yet
// (20261023142100). The person is paid for; activation waits on the clinic.
const EXTRA_LIFE_PENDING_MESSAGE =
  "Sua vaga de pessoa adicional no plano Familiar está garantida, mas a clínica parceira ainda não liberou o atendimento para ela. A equipe MobiMedical já está cuidando disso; se precisar, chame no WhatsApp.";

// What the patient sees between the tap and the consultation opening.
const PA_PHASE_TEXT = {
  preparing: "Preparando seu acesso…",
  connecting: "Conectando ao médico…",
  opening: "Abrindo a consulta…",
} as const;

// The paid pronto atendimento consent, once accepted by the server, is
// remembered on this browser for this patient so the next visit is one tap.
// The text and version are the same the server records
// (patient-clinic-paid-pa-v1); the patient can review it at any time.
// Shared with the "Iniciar consulta grátis agora" button at the end of the sign-up.
const PAID_CONSENT_TEXT = PATIENT_PAID_PA_CONSENT_TEXT;
const TRIAL_CONSENT_TEXT =
  "Autorizo compartilhar minha identidade clínica para preparar esta consulta gratuita.";

function paidConsentKey(userId: string) {
  return `mobimedical-pa-consent:patient-clinic-paid-pa-v1:${userId}`;
}

function readRememberedPaidConsent(userId: string | undefined) {
  if (!userId) return false;
  try {
    return window.localStorage.getItem(paidConsentKey(userId)) === "accepted";
  } catch {
    return false;
  }
}

function rememberPaidConsent(userId: string | undefined, accepted: boolean) {
  if (!userId) return;
  try {
    if (accepted) window.localStorage.setItem(paidConsentKey(userId), "accepted");
    else window.localStorage.removeItem(paidConsentKey(userId));
  } catch {
    /* The consent is asked again next time. */
  }
}

function stringValue(value: unknown) {
  return typeof value === "string" ? value : "";
}

function tone(status: unknown) {
  const value = stringValue(status).toUpperCase();
  if (["ACTIVE", "CONFIRMED", "COMPLETED"].includes(value)) return "success" as const;
  if (["REJECTED", "CANCELED", "CANCELLED", "EXPIRED", "SUSPENDED"].includes(value))
    return "danger" as const;
  if (["UNKNOWN", "COMMIT_PENDING", "AWAITING_PROVIDER_RECHECK"].includes(value))
    return "warning" as const;
  return "info" as const;
}

// Appointment request statuses (eva_clinic_appointment_requests) in plain Portuguese.
const REQUEST_STATUS: Record<string, string> = {
  AWAITING_PROVIDER_RECHECK: "Aguardando verificação",
  AVAILABILITY_CONFIRMED: "Horário disponível",
  COMMIT_PENDING: "Confirmando o horário",
  CONFIRMED: "Confirmada",
  REJECTED: "Não confirmada",
  CANCELLED: "Cancelada",
  UNKNOWN: "Em conferência",
};

function requestDate(value: unknown) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(stringValue(value));
  return match ? `${match[3]}/${match[2]}/${match[1]}` : stringValue(value);
}

type ClientHealthPortalPageProps = {
  /** Native patient host only: locks the session on this device. */
  onLock?: () => void;
  /** Native patient host only: route of the company request page. */
  companyPath?: string;
  /** Native patient host only: offers "Trocar PIN" (WhatsApp code first, on /login). */
  changePin?: boolean;
};

export default function ClientHealthPortalPage({
  onLock,
  companyPath,
  changePin = false,
}: ClientHealthPortalPageProps = {}) {
  const navigate = useNavigate();
  const { signOut, user } = useAuth();
  const location = useLocation();
  const [section, setSection] = useState<
    "home" | "appointments" | "mental-health" | "dependents" | "payments" | "profile"
  >("home");
  const [dark, setDark] = useState(false);
  const [sessionFeedback, setSessionFeedback] = useState<string | null>(null);
  const returnNotice = parseClinicReturn(location.search);
  const recoveryUrl =
    typeof window === "undefined"
      ? null
      : patientPortalRecoveryUrl(window.location.hostname, location.search);
  const contentRef = useRef<HTMLElement>(null);
  useEffect(() => {
    const previousTitle = document.title;
    document.title = "MobiMedical | Minha Saúde";
    return () => {
      document.title = previousTitle;
    };
  }, []);
  const requestGeneration = useRef(0);
  useEffect(
    () => () => {
      requestGeneration.current += 1;
    },
    [],
  );
  useEffect(() => {
    // Legacy LSX sessions may still return to the staff host. Never copy auth
    // credentials across origins; the patient host establishes its own session.
    if (recoveryUrl) window.location.replace(recoveryUrl);
  }, [recoveryUrl]);
  useEffect(() => {
    try {
      setDark(window.localStorage.getItem("mobimedical-patient-theme") === "dark");
    } catch {
      /* Preference storage may be unavailable. */
    }
  }, []);
  const changeTheme = (next: boolean) => {
    setDark(next);
    try {
      window.localStorage.setItem("mobimedical-patient-theme", next ? "dark" : "light");
    } catch {
      /* The current view still changes. */
    }
  };
  const selectSection = (next: typeof section) => {
    // Cada área agenda só as próprias especialidades: a escolha da outra não vale aqui.
    if (
      selectedSpecialty &&
      (next === "appointments" || next === "mental-health") &&
      isMentalHealthSpecialty(selectedSpecialty.name) !== (next === "mental-health")
    ) {
      setSpecialty("");
      setDate("");
      setTime("");
      setDoctor("");
      setChangingDoctorFor("");
    }
    setSection(next);
    window.requestAnimationFrame(() => {
      contentRef.current?.focus({ preventScroll: true });
      window.scrollTo({ top: 0, behavior: "instant" });
    });
  };
  const heroRef = useRef<HTMLElement>(null);
  // The central "Atendimento agora" action: back to Início, with the pronto
  // atendimento card in view and focused. It never starts a session itself.
  const goToEmergency = () => {
    setSection("home");
    window.requestAnimationFrame(() => {
      const hero = heroRef.current;
      if (hero) {
        hero.scrollIntoView?.({ block: "start", behavior: "instant" });
        hero.focus({ preventScroll: true });
      } else {
        contentRef.current?.focus({ preventScroll: true });
        window.scrollTo({ top: 0, behavior: "instant" });
      }
    });
  };
  const fullName = user?.user_metadata?.full_name;
  const firstName = typeof fullName === "string" ? (fullName.trim().split(/\s+/)[0] ?? "") : "";
  const queryClient = useQueryClient();
  const [beneficiary, setBeneficiary] = useState<string | null>(null);
  const portal = useClientHealthPortal(beneficiary);
  // Payments are read when Financeiro opens, not on every visit to the home.
  const payments = useClientPaymentPortal(
    section === "payments" && portal.data?.snapshot?.canViewPayments === true,
  );
  const requestAppointment = useClientAppointmentRequest();
  const emergencySession = useClinicEmergencySession();
  const trialPreparation = useClinicPatientTrial();
  const paidPreparation = useClinicPatientPaidPreparation();
  const patientPlan = usePatientPlanContext(isPatientBffEnabled());
  const [paidConsent, setPaidConsent] = useState(false);
  const [paidConsentRemembered, setPaidConsentRemembered] = useState(false);
  const trialOperationPending = useRef(false);
  const [trialConsent, setTrialConsent] = useState(false);
  const [openingUrl, setOpeningUrl] = useState<string | null>(null);
  // "Encerrar consulta" in flight: the old link must not be reopened meanwhile.
  const [emergencyCancelPending, setEmergencyCancelPending] = useState(false);
  // A tap on the PA button while the portal is still settling after "Encerrar consulta"
  // (readiness being read again) is kept and runs once, by itself, when it settles:
  // one tap starts the new visit, and it never starts twice.
  const [queuedStart, setQueuedStart] = useState(false);
  const [trialScope, setTrialScope] = useState<{
    empresaId: string;
    productId: string;
    beneficiaryClientId: string;
    trialProvisioningId: string;
    reconcileTrial?: boolean;
  } | null>(null);
  /** Consents go back to what this patient already accepted on this browser. */
  const resetConsents = () => {
    const remembered = readRememberedPaidConsent(user?.id);
    setTrialConsent(false);
    setPaidConsent(remembered);
    setPaidConsentRemembered(remembered);
  };
  useEffect(() => {
    requestGeneration.current += 1;
    trialOperationPending.current = false;
    setTrialScope(null);
    resetConsents();
    // resetConsents reads only the user id.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user?.id]);
  useEffect(() => {
    // Coming back with the browser's back button restores this page from
    // memory with "Abrindo a consulta…" still on screen.
    const restored = (event: PageTransitionEvent) => {
      if (event.persisted) setOpeningUrl(null);
    };
    window.addEventListener("pageshow", restored);
    return () => window.removeEventListener("pageshow", restored);
  }, []);
  const openConsultation = (url: string) => {
    setOpeningUrl(url);
    window.location.assign(url);
  };
  const [specialty, setSpecialty] = useState("");
  const [date, setDate] = useState("");
  const [time, setTime] = useState("");
  const [doctor, setDoctor] = useState("");
  const [changingDoctorFor, setChangingDoctorFor] = useState("");
  const [accountError, setAccountError] = useState<string | null>(null);
  const [returningToHolder, setReturningToHolder] = useState(false);
  const previousBeneficiary = useRef<string | null>(null);
  const refetchPortal = portal.refetch;

  useEffect(() => {
    const shouldRevalidateHolder = beneficiary === null && previousBeneficiary.current !== null;
    previousBeneficiary.current = beneficiary;
    if (shouldRevalidateHolder) {
      void refetchPortal().then((result) => {
        if (!result.error) setReturningToHolder(false);
      });
    }
  }, [beneficiary, refetchPortal]);

  // A background refresh of the same person (returning to the tab) keeps the
  // pronto atendimento button usable; the server checks every request anyway.
  // Loading another person, returning to the holder or retrying an error
  // still blocks it.
  const portalBusy =
    portal.isLoading || returningToHolder || (portal.isFetching && Boolean(portal.error));
  const snapshot = returningToHolder || portal.error ? undefined : portal.data?.snapshot;
  const snapshotReady = Boolean(snapshot?.snapshotClass === "EVA_CLIENT_HEALTH");
  const readiness = returningToHolder || portal.error ? undefined : portal.data?.readiness;
  const accountOnlyPending =
    !returningToHolder && !portal.error && isPatientPortalAccountOnlyState(portal.data);
  const identityReady = readiness?.identityPresent === true && readiness.providerVerified === true;
  const nativePaidCoverage =
    beneficiary === null &&
    patientPlan.data?.financial?.canConsultPaid === true &&
    patientPlan.data?.financial?.status === "PAGANTE" &&
    typeof patientPlan.data.financial.coverageUntil === "string" &&
    Date.parse(patientPlan.data.financial.coverageUntil) > Date.now();
  const paidCoverage = readiness?.paidBenefitRecorded === true || nativePaidCoverage;
  // "Encerrar consulta" just ended this person's visit: "Continuar" disappears at
  // once instead of waiting for the readiness to be read again.
  const [sessionClosedFor, setSessionClosedFor] = useState<string | null>(null);
  const readinessSessionActive = readiness?.sessionStatus === "ACTIVE";
  useEffect(() => {
    if (!readinessSessionActive) setSessionClosedFor(null);
  }, [readinessSessionActive]);
  const activeSession =
    readinessSessionActive &&
    (sessionClosedFor === null || sessionClosedFor !== snapshot?.beneficiaryClientId);
  const trialEligibility = useClinicPatientTrialEligibility(
    // Wait for the plan: a paying patient never needs the free-visit check.
    beneficiary === null &&
      !paidCoverage &&
      !activeSession &&
      !portal.error &&
      !(isPatientBffEnabled() && patientPlan.isLoading),
  );
  // The server refused the free visit (already used, or no right to it): the
  // offer goes away at once and the plans take its place, never a generic error.
  const trialRefused =
    beneficiary === null && isFreeVisitRefusal(trialPreparation.error) && !paidCoverage;
  const nativeAccountTrialAvailable =
    !trialRefused &&
    !paidCoverage &&
    !activeSession &&
    beneficiary === null &&
    trialEligibility.data?.eligible === true &&
    trialEligibility.data?.trialAvailable === true;
  const trialExplicitlyUnavailable =
    !paidCoverage &&
    patientPlan.data?.identityRequired === false &&
    (trialEligibility.data?.eligible === false || trialEligibility.data?.trialAvailable === false);
  const trialAvailable =
    !trialRefused &&
    !paidCoverage &&
    (readiness?.trialAvailable === true || nativeAccountTrialAvailable);
  // Holder whose degustação already ended (or whose free visit the server just
  // refused) and who has no plan: show the plans instead of the free visit.
  const freeVisitUsed =
    beneficiary === null &&
    !paidCoverage &&
    !activeSession &&
    (trialRefused ||
      (!trialAvailable && patientPlan.data?.financial?.trial?.status === "ENCERRADA"));
  const canUseEmergency = paidCoverage || trialAvailable || activeSession;
  // LSX sent the patient back with CANCELED while EVA still holds the old link.
  const canceledReturnWithActiveSession = returnNotice?.kind === "canceled" && activeSession;
  const scope = snapshot
    ? {
        empresaId: snapshot.empresaId,
        productId: snapshot.productId,
        beneficiaryClientId: snapshot.beneficiaryClientId,
      }
    : undefined;
  // The agenda reaches the clinic provider: ask it only on Consultas and Saúde mental.
  const mentalHealthArea = section === "mental-health";
  const bookingArea = section === "appointments" || mentalHealthArea;
  const catalogScope = identityReady && bookingArea ? scope : undefined;
  // The specialty list (no patient data, cached on the server) starts loading
  // when the patient points at or touches "Consultas", before the tap lands.
  const [specialtiesWanted, setSpecialtiesWanted] = useState(false);
  const warmSpecialties = {
    onPointerEnter: () => setSpecialtiesWanted(true),
    onFocus: () => setSpecialtiesWanted(true),
    onTouchStart: () => setSpecialtiesWanted(true),
  };
  // Fonte única: lista ao vivo da LSX, com o preço da regra única.
  const specialties = useClinicCatalog<CatalogSpecialty>(
    identityReady && (bookingArea || specialtiesWanted) ? scope : undefined,
    "specialties",
  );
  // Only the first load blocks the field; a background refresh keeps the list usable.
  const specialtiesLoading = !specialties.data && specialties.isFetching;
  const selectedSpecialty = specialties.data?.find((item) => String(item.id) === specialty);
  const areaSpecialties = specialties.data?.filter(
    (item) => isMentalHealthSpecialty(item.name) === mentalHealthArea,
  );
  const days = useClinicCatalog<string>(
    catalogScope,
    "business_days",
    { specialty },
    Boolean(specialty),
  );
  // Horários dos primeiros dias já carregam em paralelo enquanto o paciente escolhe a data.
  usePrefetchClinicTimes(catalogScope, specialty, days.data);
  const times = useClinicCatalog<string>(
    catalogScope,
    "available_times",
    { specialty, date },
    Boolean(specialty && date),
  );
  const doctors = useClinicCatalog<{ id: string | number; name: string; is_real: boolean }>(
    catalogScope,
    "doctors",
    { specialty, date, time },
    Boolean(specialty && date && time),
  );
  const catalogError = specialties.error || days.error || times.error || doctors.error;
  // Carrinho de sessões: com a flag ligada e compra liberada, ele toma o lugar do pedido avulso da
  // Saúde mental. Flag desligada, sem plano ou erro na leitura: o pedido segue como hoje.
  const sessionContext = usePatientSessionPackageContext(
    undefined,
    mentalHealthArea && isPatientBffEnabled(),
  );
  const [bookingWithCredit, setBookingWithCredit] = useState(false);
  const sessionData = sessionContext.data?.enabled ? sessionContext.data : null;
  const hideRequestForm =
    mentalHealthArea &&
    isPatientBffEnabled() &&
    !bookingWithCredit &&
    (sessionContext.isLoading ||
      Boolean(
        sessionData?.payable ||
        sessionData?.packages.some((item) => item.status === "AWAITING_PAYMENT"),
      ));
  // "Marcar próxima sessão": já abre o pedido na especialidade em que o crédito vale.
  const bookNextSession = (specialtyName?: string | null) => {
    setBookingWithCredit(true);
    const target = areaSpecialties?.find((item) =>
      specialtyName ? item.name === specialtyName : isPsychologySpecialty(item.name),
    );
    if (target) {
      setSpecialty(String(target.id));
      setDate("");
      setTime("");
      setDoctor("");
      setChangingDoctorFor("");
    }
    window.requestAnimationFrame(() => document.getElementById("patient-specialty")?.focus());
  };
  // Terapia segue com o mesmo psicólogo: a última sessão confirmada dessa especialidade (a lista
  // vem do mais novo) define quem já vem marcado, até o paciente pedir para trocar. Pedido recusado
  // não conta, e sessão sem médico escolhido não marca ninguém.
  const psychologySelected = Boolean(
    selectedSpecialty && isPsychologySpecialty(selectedSpecialty.name),
  );
  const usualDoctorFor = (specialtyId: string) =>
    stringValue(
      snapshot?.appointmentRequests?.find(
        (request) =>
          stringValue(request.requested_specialty) === specialtyId &&
          (stringValue(request.status) === "CONFIRMED" ||
            Boolean(stringValue(request.appointment_id))),
      )?.requested_doctor,
    );
  const usualDoctor = psychologySelected ? usualDoctorFor(specialty) : "";
  const keepingUsualDoctor = Boolean(usualDoctor) && changingDoctorFor !== specialty;
  const usualDoctorInSlot = keepingUsualDoctor
    ? doctors.data?.find((item) => String(item.id) === usualDoctor && item.is_real === true)
    : undefined;
  const chosenDoctor = usualDoctorInSlot ? usualDoctor : doctor;
  // Sem vaga do habitual, o pedido só segue com a troca explícita do paciente.
  const usualDoctorBusy = keepingUsualDoctor && !usualDoctorInSlot && !doctor;
  // O pedido guarda o id da especialidade: sem catálogo não dá para separar por área. Enquanto
  // carrega, espera; se falhou, mostra tudo em vez de esconder consultas do paciente.
  const areaRequests = specialties.data?.length
    ? snapshot?.appointmentRequests?.filter(
        (request) =>
          isMentalHealthSpecialty(
            specialtyLabel(specialties.data, stringValue(request.requested_specialty)),
          ) === mentalHealthArea,
      )
    : specialtiesLoading
      ? undefined
      : snapshot?.appointmentRequests;
  const isMobiMedicalContext = portal.data?.product?.code === "MOBIMEDICAL";
  const emergencyAwaitingReconciliation =
    emergencySession.data?.status === "UNKNOWN" || emergencySession.data?.status === "IN_PROGRESS";
  const selectionAvailable = Boolean(
    !catalogError &&
    !usualDoctorBusy &&
    specialties.data?.some((item) => String(item.id) === specialty) &&
    days.data?.includes(date) &&
    times.data?.includes(time) &&
    (!chosenDoctor ||
      doctors.data?.some(
        (item) => String(item.id) === chosenDoctor && typeof item.is_real === "boolean",
      )),
  );
  const snapshotOptions = useMemo(() => {
    if (snapshot?.accessRole !== "HOLDER") return null;
    const ids = new Set<string>();
    if (snapshot?.responsibleClientId) ids.add(snapshot.responsibleClientId);
    for (const relationship of snapshot?.relationships ?? []) {
      const id = relationship.beneficiary_client_id;
      if (typeof id === "string") ids.add(id);
    }
    return { holder: snapshot.responsibleClientId ?? null, ids: [...ids] };
  }, [snapshot]);
  // The family list stays on screen while another person's access loads (or
  // has no linked snapshot), so the selector does not vanish between taps.
  const [family, setFamily] = useState<{ holder: string | null; ids: string[] }>({
    holder: null,
    ids: [],
  });
  useEffect(() => {
    if (!snapshotOptions) return;
    setFamily((previous) =>
      previous.holder === snapshotOptions.holder &&
      previous.ids.join() === snapshotOptions.ids.join()
        ? previous
        : snapshotOptions,
    );
  }, [snapshotOptions]);
  useEffect(() => {
    setFamily({ holder: null, ids: [] });
  }, [user?.id]);
  // People the server refused for lack of plan coverage leave the "who is
  // seen" choice and are explained in the family list instead.
  const [uncoveredIds, setUncoveredIds] = useState<string[]>([]);
  const [uncoveredNotice, setUncoveredNotice] = useState(false);
  useEffect(() => {
    setUncoveredIds([]);
    setUncoveredNotice(false);
  }, [user?.id]);
  const allBeneficiaryOptions = snapshotOptions?.ids ?? (beneficiary !== null ? family.ids : []);
  const beneficiaryOptions = allBeneficiaryOptions.filter((id) => !uncoveredIds.includes(id));
  const holderClientId = snapshotOptions?.holder ?? family.holder;
  const beneficiaryLabel = (id: string) => {
    if (id === holderClientId) return "Titular";
    const others = allBeneficiaryOptions.filter((candidate) => candidate !== holderClientId);
    return `Dependente ${others.indexOf(id) + 1}`;
  };
  const selectedBeneficiaryId = beneficiary ?? holderClientId;

  const submit = () => {
    const target = snapshot?.beneficiaryClientId;
    if (!target || !identityReady || !selectionAvailable || requestAppointment.isPending) return;
    requestAppointment.mutate(
      {
        beneficiaryClientId: target,
        specialty: specialty.trim(),
        date,
        time,
        doctor: chosenDoctor || null,
      },
      {
        onSuccess: () => {
          setSpecialty("");
          setDate("");
          setTime("");
          setDoctor("");
          setChangingDoctorFor("");
          setBookingWithCredit(false);
          portal.refetch();
        },
      },
    );
  };

  // Right after "Encerrar consulta" the readiness on screen is the old one (session still
  // ACTIVE) until it is read again; starting from it did nothing on the first tap.
  const settlingAfterCancel =
    emergencyCancelPending ||
    (sessionClosedFor !== null && readinessSessionActive) ||
    (sessionClosedFor !== null && portal.isFetching);
  const startEmergencySession = () => {
    if (
      trialOperationPending.current ||
      emergencySession.isPending ||
      emergencyAwaitingReconciliation
    )
      return;
    if (settlingAfterCancel || portalBusy) {
      if (settlingAfterCancel) setQueuedStart(true);
      return;
    }
    setQueuedStart(false);
    setSessionFeedback(null);
    if (nativePaidCoverage && !activeSession) {
      if (paidPreparation.isPending) return;
      // Consent by action: the line under the button quotes the consent and
      // says that starting gives it. The tap records it through the same RPC
      // (p_consent_accepted: true) the checkbox used to unlock.
      setPaidConsent(true);
      trialOperationPending.current = true;
      const generation = requestGeneration.current;
      paidPreparation.mutate(undefined, {
        onSuccess: (prepared) => {
          if (generation !== requestGeneration.current) return;
          // The server recorded this consent; the next visit is one tap.
          rememberPaidConsent(user?.id, true);
          setPaidConsentRemembered(true);
          if (prepared.status === "IN_PROGRESS") {
            setSessionFeedback(
              "Seu acesso está sendo preparado. Aguarde a confirmação antes de tentar novamente.",
            );
            trialOperationPending.current = false;
            return;
          }
          emergencySession.mutate(
            {
              empresaId: prepared.empresaId,
              productId: prepared.productId,
              beneficiaryClientId: prepared.clientId,
              financialProvisioningId: prepared.syncId,
              ...(prepared.status === "UNKNOWN" ? { reconcileFinancial: true } : {}),
            },
            {
              onSuccess: (result) => {
                if (
                  generation === requestGeneration.current &&
                  result.status === "ACTIVE" &&
                  isSafeEmergencySessionUrl(result.sessionUrl)
                )
                  openConsultation(result.sessionUrl);
              },
              onSettled: () => {
                trialOperationPending.current = false;
              },
            },
          );
        },
        onError: (error) => {
          trialOperationPending.current = false;
          setSessionFeedback(
            error instanceof Error && error.message === "patient_extra_life_activation_pending"
              ? EXTRA_LIFE_PENDING_MESSAGE
              : "Não foi possível preparar seu acesso pago. Atualize o portal e tente novamente.",
          );
        },
        onSettled: (_result, error) => {
          if (error || generation !== requestGeneration.current)
            trialOperationPending.current = false;
        },
      });
      return;
    }
    if ((nativeAccountTrialAvailable || (trialAvailable && !paidCoverage)) && !trialScope) {
      if (trialPreparation.isPending) return;
      // Same consent by action as the paid path (p_consent_accepted: true).
      setTrialConsent(true);
      trialOperationPending.current = true;
      const generation = requestGeneration.current;
      trialPreparation.mutate(undefined, {
        onSuccess: (prepared) => {
          if (generation !== requestGeneration.current) return;
          if (prepared.status === "IN_PROGRESS") {
            // Without this the button stays silently dead until a reload.
            trialOperationPending.current = false;
            setSessionFeedback(
              "Seu teste grátis está sendo preparado. Aguarde um instante e toque de novo no botão.",
            );
            return;
          }
          const preparedScope = {
            empresaId: prepared.empresaId,
            productId: prepared.productId,
            beneficiaryClientId: prepared.clientId,
            trialProvisioningId: prepared.trialId,
            ...(prepared.status === "UNKNOWN" ? { reconcileTrial: true } : {}),
          };
          setTrialScope(preparedScope);
          emergencySession.mutate(
            {
              ...preparedScope,
              ...(prepared.status === "UNKNOWN" ? { reconcileTrial: true } : {}),
            },
            {
              onSuccess: (result) => {
                if (generation !== requestGeneration.current) return;
                if (result.status === "ACTIVE" && isSafeEmergencySessionUrl(result.sessionUrl))
                  openConsultation(result.sessionUrl);
              },
              onError: () => {
                // A failed first try must not leave the trial scope behind: the
                // next tap goes through the (idempotent) trial preparation again
                // instead of a path this account cannot use, which did nothing.
                if (generation === requestGeneration.current) setTrialScope(null);
              },
              onSettled: () => {
                trialOperationPending.current = false;
              },
            },
          );
        },
        onError: () => {
          trialOperationPending.current = false;
        },
        onSettled: (_result, error) => {
          if (error || generation !== requestGeneration.current)
            trialOperationPending.current = false;
        },
      });
      return;
    }
    const requestedScope = trialScope ?? scope;
    if (
      !requestedScope ||
      !isMobiMedicalContext ||
      !identityReady ||
      portalBusy ||
      readiness?.canRequest !== true ||
      emergencySession.isPending ||
      emergencyAwaitingReconciliation
    )
      return;
    const generation = requestGeneration.current;
    emergencySession.mutate(
      {
        ...requestedScope,
        ...(trialScope ? { trialProvisioningId: trialScope.trialProvisioningId } : {}),
      },
      {
        onSuccess: (result) => {
          if (generation !== requestGeneration.current) return;
          if (result.status !== "ACTIVE" || !isSafeEmergencySessionUrl(result.sessionUrl)) {
            if (result.status !== "UNKNOWN" && result.status !== "IN_PROGRESS")
              setSessionFeedback(
                "Não recebemos um link seguro para o atendimento. Atualize o portal ou fale com a equipe MobiMedical.",
              );
            return;
          }
          openConsultation(result.sessionUrl);
        },
      },
    );
  };

  // The queued tap runs once the portal settled; if it does not settle in 15 s, it is
  // dropped with a message (the button works again) instead of starting late by surprise.
  useEffect(() => {
    if (!queuedStart) return;
    if (!settlingAfterCancel && !portalBusy) {
      setQueuedStart(false);
      startEmergencySession();
      return;
    }
    const timer = setTimeout(() => {
      setQueuedStart(false);
      setSessionFeedback("Não foi possível iniciar agora. Toque de novo no botão.");
    }, 15_000);
    return () => clearTimeout(timer);
    // startEmergencySession reads the current render; only these states decide the run.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [queuedStart, settlingAfterCancel, portalBusy]);

  const changeAccount = async () => {
    requestGeneration.current += 1;
    setTrialScope(null);
    resetConsents();
    setAccountError(null);
    try {
      await signOut();
    } catch {
      setAccountError("Não foi possível encerrar este acesso com segurança. Tente novamente.");
      return;
    }
    navigate("/login?next=%2Fcliente%2Fsaude", { replace: true });
  };

  const returnToHolder = () => {
    requestGeneration.current += 1;
    setTrialScope(null);
    resetConsents();
    setReturningToHolder(true);
    setBeneficiary(null);
    setSpecialty("");
    setDate("");
    setTime("");
    setDoctor("");
    setChangingDoctorFor("");
    requestAppointment.reset();
    emergencySession.reset();
    setSessionFeedback(null);
  };

  useEffect(() => {
    if (beneficiary === null || !portal.error || !isClinicCoverageDenied(portal.error)) return;
    setUncoveredIds((previous) =>
      previous.includes(beneficiary) ? previous : [...previous, beneficiary],
    );
    setUncoveredNotice(true);
    returnToHolder();
    // returnToHolder only resets local state; it is intentionally not a dependency.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [beneficiary, portal.error]);

  const refreshPortal = () => {
    setUncoveredIds([]);
    setUncoveredNotice(false);
    setSessionFeedback(null);
    // "Atualizar" must also release a pending/unknown result, or the PA button
    // stays disabled until the page is reloaded.
    if (!emergencySession.isPending) {
      emergencySession.reset();
      if (!trialOperationPending.current) setTrialScope(null);
    }
    setOpeningUrl(null);
    void invalidateClientScope(queryClient).then(() =>
      portal.refetch().then((result) => {
        if (!result.error) setReturningToHolder(false);
      }),
    );
  };
  // A dependent is covered by a holder's plan. Payments and the list of
  // dependents belong to the holder, so neither tab is offered; the database
  // also refuses the holder's finance reads for a dependent.
  const isDependent =
    snapshot?.accessRole === "DEPENDENT" ||
    patientPlan.data?.dependent === true ||
    patientPlan.data?.financial?.role === "dependent";
  const roleKnown = !portal.isLoading && (!isPatientBffEnabled() || !patientPlan.isLoading);
  // Two paths: a holder without dependents gets the minimal portal (no
  // selector, no Dependentes tab); with dependents, a "who is seen" choice on
  // the home and the management in its own tab. Adding a dependent's CPF
  // lives in Financeiro (Meu plano) either way.
  const hasDependents = allBeneficiaryOptions.some((id) => id !== holderClientId);
  const hasCoveredDependents = beneficiaryOptions.some((id) => id !== holderClientId);
  // A selected dependent without a linked snapshot keeps the family choice,
  // so "Titular" is always one tap away.
  const holderView =
    snapshot?.accessRole === "HOLDER" || (beneficiary !== null && family.ids.length > 0);
  const canManageFamily = holderView && !isDependent && hasDependents;
  const showFinance =
    roleKnown && !isDependent && (snapshot?.canViewPayments === true || isPatientBffEnabled());
  const clinicBenefitOnly =
    paidCoverage && (patientPlan.data?.financial?.status ?? "PENDENTE") === "PENDENTE";
  // A seller's open proposal replaces self-service plan choice in Financeiro.
  // Read together with the plan, not after the clinic access, so the home does
  // not wait for it; a dependent never asks for it.
  const salesProposals = usePatientSalesProposals(
    isPatientBffEnabled() && !patientPlan.isLoading && !isDependent,
  );
  const hasOpenProposal = (salesProposals.data ?? []).some(
    (proposal) => proposal.status === "SENT",
  );
  const currentSection =
    (section === "dependents" && !canManageFamily) || (section === "payments" && !showFinance)
      ? "home"
      : section;
  const emergencyDisabled =
    emergencySession.isPending ||
    emergencyAwaitingReconciliation ||
    emergencyCancelPending ||
    portalBusy ||
    (!scope && !nativeAccountTrialAvailable && !trialScope && !nativePaidCoverage) ||
    !isMobiMedicalContext ||
    (!identityReady && !nativeAccountTrialAvailable && !nativePaidCoverage) ||
    (readiness?.canRequest !== true && !nativeAccountTrialAvailable && !nativePaidCoverage);
  const selectBeneficiary = (id: string) => {
    requestGeneration.current += 1;
    setTrialScope(null);
    resetConsents();
    if (id === holderClientId) {
      // Back to the holder hides the cached holder data until it is re-read.
      if (beneficiary !== null) returnToHolder();
      selectSection("home");
      return;
    }
    setUncoveredNotice(false);
    setBeneficiary(id);
    setSpecialty("");
    setDate("");
    setTime("");
    setDoctor("");
    setChangingDoctorFor("");
    requestAppointment.reset();
    emergencySession.reset();
    setSessionFeedback(null);
    selectSection("home");
  };

  // PA feedback must show in the first-access card too: a trial that fails or
  // stays UNKNOWN there used to leave the patient with no text at all.
  const accessMessages = (
    <div className="patient-access-message" aria-live="polite">
      {portal.isLoading || returningToHolder ? (
        <p>Conferindo seu acesso e benefícios…</p>
      ) : readiness && readiness.status !== "READY_TO_REQUEST" ? (
        <p>{clinicOnboardingMessage(readiness.status)}</p>
      ) : null}
      {(emergencySession.error as { reason?: unknown } | null)?.reason === "NO_COVERAGE" ? (
        <div role="alert">
          {isDependent ? (
            <p>
              Você não tem pronto atendimento disponível agora: o plano do titular não está ativo.
              Fale com o titular do plano.
            </p>
          ) : (
            <>
              <p>{FREE_VISIT_USED_MESSAGE}</p>
              <button
                type="button"
                className="patient-button"
                onClick={() => selectSection("payments")}
              >
                Ver planos
              </button>
            </>
          )}
        </div>
      ) : (emergencySession.error as { reason?: unknown } | null)?.reason ===
        "EXTRA_LIFE_REFUSED" ? (
        <div role="alert">
          <p>{EXTRA_LIFE_PENDING_MESSAGE}</p>
          <PatientSupportLink />
        </div>
      ) : emergencySession.error ? (
        <div role="alert">
          <p>
            O pronto atendimento não está disponível agora. Atualize o portal e tente novamente. Se
            continuar, chame a equipe MobiMedical no WhatsApp.
          </p>
          <PatientSupportLink />
        </div>
      ) : null}
      {sessionFeedback ? <p role="alert">{sessionFeedback}</p> : null}
      {emergencySession.data?.status === "IN_PROGRESS" ? (
        <p role="status">
          Sua solicitação está sendo preparada. Aguarde antes de tentar novamente.
        </p>
      ) : null}
      {emergencySession.data?.status === "UNKNOWN" ? (
        <div role="status">
          <p>
            Não conseguimos confirmar se o seu atendimento foi aberto. Aguarde alguns minutos e
            toque em Atualizar. Se continuar assim, chame a equipe MobiMedical no WhatsApp.
          </p>
          <PatientSupportLink />
        </div>
      ) : null}
      {/* A refused free visit is explained next to the plans, not as an error. */}
      {!trialRefused && trialPreparation.error ? (
        <p role="alert">
          Não foi possível preparar sua consulta gratuita. Atualize o portal e tente novamente.
        </p>
      ) : null}
      {trialPreparation.data?.status === "IN_PROGRESS" ? (
        <p role="status">Seu cadastro clínico está sendo preparado. Aguarde e atualize o portal.</p>
      ) : null}
    </div>
  );

  // One action for the pronto atendimento, in the home card and in the
  // first-access card: consent (only when still needed), one button, and a
  // clear status from the tap until the consultation opens.
  // Popup "Conectando você com o médico" (flag eva.portal_popup_fila_video, desligada):
  // reads only state the page already has; no query of its own.
  const [queuePopupDismissed, setQueuePopupDismissed] = useState(false);
  useEffect(() => {
    if (emergencySession.isPending) setQueuePopupDismissed(false);
  }, [emergencySession.isPending]);
  const queuePopupEnabled = readiness?.featureFlags?.portalPopupFilaVideo === true;
  const queueSessionError = emergencySession.error as { reason?: unknown } | null;
  const queuePopupPhase: PatientQueuePhase | null = !queuePopupEnabled
    ? null
    : openingUrl
      ? "ready"
      : emergencySession.isPending
        ? "waiting"
        : queuePopupDismissed
          ? null
          : emergencySession.error
            ? "error"
            : emergencyAwaitingReconciliation
              ? "stalled"
              : null;
  const paPhase = openingUrl
    ? "opening"
    : emergencySession.isPending
      ? "connecting"
      : paidPreparation.isPending || trialPreparation.isPending || queuedStart
        ? "preparing"
        : null;
  const preparedPath =
    nativePaidCoverage && !activeSession ? "paid" : trialAvailable && !trialScope ? "trial" : null;
  const paButtonLabel = paPhase
    ? PA_PHASE_TEXT[paPhase]
    : canceledReturnWithActiveSession
      ? "Solicitar novo atendimento"
      : activeSession
        ? "Continuar pronto atendimento"
        : paidCoverage
          ? "Iniciar pronto atendimento"
          : "Fazer primeira consulta gratuita";

  // "Iniciar consulta grátis agora" at the end of the sign-up arrives here with router state:
  // start the PA once, through startEmergencySession (all its checks), only on the paid path
  // whose consent that button quoted (a live first free consultation is PAGANTE). The state is
  // cleared on arrival, so a reload or "Voltar" never starts it again; after 30 s, or on any
  // other path, nothing starts and the button stays as always.
  const autostart = useRef<{ wanted: boolean; until: number; done: boolean } | null>(null);
  if (autostart.current === null)
    autostart.current = {
      wanted: wantsPatientEmergencyAutostart(location.state),
      until: Date.now() + PATIENT_EMERGENCY_AUTOSTART_WINDOW_MS,
      done: false,
    };
  useEffect(() => {
    if (!autostart.current?.wanted) return;
    navigate(`${location.pathname}${location.search}`, { replace: true, state: null });
    // Once, on arrival: the request already lives in the ref.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  useEffect(() => {
    const plan = autostart.current;
    if (!plan?.wanted || plan.done) return;
    if (Date.now() > plan.until) {
      plan.done = true;
      return;
    }
    // A visit is already open: the patient continues it (or ends it with
    // "Encerrar consulta"); ending it must never start a brand-new one by itself.
    if (activeSession) {
      plan.done = true;
      return;
    }
    if (
      beneficiary !== null ||
      portalBusy ||
      patientPlan.isLoading ||
      !nativePaidCoverage ||
      activeSession ||
      emergencyAwaitingReconciliation ||
      paPhase !== null ||
      trialOperationPending.current
    )
      return;
    plan.done = true;
    startEmergencySession();
  });
  const renderPaAction = (variant: "hero" | "first-access") => {
    // Starting the PA is the consent (see startEmergencySession): when the
    // server has not recorded it yet, the line under the button quotes the
    // same consent text and is tied to the button by aria-describedby.
    const consentForTrial = preparedPath === "trial";
    const consentNeeded = consentForTrial || (preparedPath === "paid" && !paidConsentRemembered);
    const consentGiven = consentForTrial ? trialConsent : paidConsent;
    const consentNoteId = `pa-consent-note-${variant}`;
    const disabled =
      paPhase !== null ||
      emergencyAwaitingReconciliation ||
      (variant === "hero" && emergencyDisabled);
    return (
      <div className="patient-pa-action">
        <button
          type="button"
          data-testid="patient-emergency-start"
          className={
            variant === "hero"
              ? "patient-pa-button"
              : "patient-account-only-button patient-account-only-primary"
          }
          onClick={startEmergencySession}
          disabled={disabled}
          aria-busy={paPhase !== null}
          aria-describedby={consentNeeded ? consentNoteId : undefined}
        >
          <Video aria-hidden="true" />
          <span>{paButtonLabel}</span>
          {variant === "hero" && !paPhase ? <ArrowRight aria-hidden="true" /> : null}
        </button>
        {consentNeeded ? (
          <p id={consentNoteId} className="patient-pa-consent-note">
            {consentGiven ? "Você autorizou: " : "Ao iniciar, você autoriza: "}“
            {consentForTrial ? TRIAL_CONSENT_TEXT : PAID_CONSENT_TEXT}”
            {isPatientBffEnabled() ? (
              <>
                {" "}
                <a href="/privacidade" target="_blank" rel="noopener noreferrer">
                  Saiba mais
                </a>
              </>
            ) : null}
          </p>
        ) : null}
        {paPhase ? (
          <p className="patient-pa-status" role="status">
            {PA_PHASE_TEXT[paPhase]}
            {openingUrl ? (
              <>
                {" "}
                <a href={openingUrl} className="patient-text-link">
                  Se não abrir, toque aqui
                </a>
              </>
            ) : null}
          </p>
        ) : preparedPath === "paid" && paidConsentRemembered ? (
          <p className="patient-pa-note">
            Uso dos seus dados para o atendimento já autorizado.{" "}
            <button
              type="button"
              className="patient-text-link"
              onClick={() => {
                rememberPaidConsent(user?.id, false);
                setPaidConsentRemembered(false);
                setPaidConsent(false);
              }}
            >
              Rever autorização
            </button>
          </p>
        ) : (
          <p className="patient-pa-note">Ao entrar, permita o uso da câmera e do microfone.</p>
        )}
      </div>
    );
  };
  const navigationItems = [
    { id: "home", label: "Início", icon: HeartPulse },
    { id: "appointments", label: "Consultas", icon: CalendarDays },
    { id: "mental-health", label: "Saúde mental", icon: Brain },
    ...(canManageFamily ? [{ id: "dependents", label: "Dependentes", icon: Users }] : []),
    ...(showFinance ? [{ id: "payments", label: "Financeiro", icon: CreditCard }] : []),
    { id: "profile", label: "Perfil", icon: UserRound },
  ] as const;
  const navigationButton = ({ id, label, icon: Icon }: (typeof navigationItems)[number]) => (
    <button
      key={id}
      type="button"
      aria-current={currentSection === id ? "page" : undefined}
      onClick={() => selectSection(id as typeof section)}
      {...(id === "appointments" || id === "mental-health" ? warmSpecialties : {})}
      className={`patient-nav-item patient-nav-${id}`}
      aria-label={label}
    >
      <span className="patient-nav-icon" aria-hidden="true">
        <Icon />
      </span>
      <span className="patient-nav-label">{label}</span>
    </button>
  );
  return (
    <div className={`patient-portal ${dark ? "patient-dark" : "patient-light"}`}>
      <a className="patient-skip" href="#patient-content">
        Ir para o conteúdo
      </a>
      <header className="patient-header">
        <div className="patient-header-inner">
          <button
            type="button"
            className="patient-brand"
            onClick={() => selectSection("home")}
            aria-label="MobiMedical — início"
          >
            <img
              className="patient-brand-logo"
              src={
                dark ? "/brand/mobimedical/logo-full-dark.png" : "/brand/mobimedical/logo-full.png"
              }
              alt="MobiMedical — Saúde Digital, Cuidado Real"
              width={1904}
              height={372}
            />
          </button>
          <div className="patient-header-actions">
            {companyPath ? (
              <Link className="patient-header-link" to={companyPath}>
                <Building2 aria-hidden="true" />
                <span>Cadastrar empresa</span>
              </Link>
            ) : null}
            {changePin ? (
              <Link
                className="patient-header-link"
                to="/login"
                state={{ changePin: true }}
                aria-label="Trocar PIN"
              >
                <KeyRound aria-hidden="true" />
                <span>Trocar PIN</span>
              </Link>
            ) : null}
            <button
              type="button"
              className="patient-icon-button"
              onClick={() => changeTheme(!dark)}
              aria-label={dark ? "Ativar tema claro" : "Ativar tema escuro"}
              title={dark ? "Tema claro" : "Tema escuro"}
            >
              {dark ? <Sun aria-hidden="true" /> : <Moon aria-hidden="true" />}
            </button>
            {onLock ? (
              <button
                type="button"
                className="patient-icon-button"
                onClick={onLock}
                aria-label="Bloquear acesso"
                title="Bloquear acesso"
              >
                <Lock aria-hidden="true" />
              </button>
            ) : null}
            <button
              type="button"
              className="patient-avatar"
              aria-label="Meu perfil"
              onClick={() => selectSection("profile")}
            >
              {firstName ? (
                <span aria-hidden="true">{firstName.charAt(0).toUpperCase()}</span>
              ) : (
                <UserRound aria-hidden="true" />
              )}
            </button>
          </div>
        </div>
      </header>

      <div className="patient-body">
        <aside className="patient-sidebar" aria-label="Menu do portal">
          <nav className="patient-navigation" aria-label="Navegação do paciente">
            {navigationItems.slice(0, 3).map(navigationButton)}
            <button
              type="button"
              className="patient-nav-now"
              onClick={goToEmergency}
              aria-label="Atendimento agora"
            >
              <span className="patient-nav-now-icon" aria-hidden="true">
                <Video />
              </span>
              <span className="patient-nav-now-label" aria-hidden="true">
                Atendimento
              </span>
              <span className="patient-nav-now-card" aria-hidden="true">
                <span className="patient-nav-now-kicker">
                  <Video /> Atendimento agora
                </span>
                <strong>Precisa de um médico?</strong>
                <span>Pronto atendimento por vídeo.</span>
                <span className="patient-nav-now-cta">
                  Ir ao atendimento <ArrowRight />
                </span>
              </span>
            </button>
            {navigationItems.slice(3).map(navigationButton)}
          </nav>
          <p className="patient-sidebar-note">
            <Phone aria-hidden="true" />
            <span>
              <strong>Emergência?</strong> Ligue 192.
            </span>
          </p>
        </aside>

        <div className="patient-main">
          <main id="patient-content" ref={contentRef} tabIndex={-1} className="patient-content">
            <div className="patient-page-heading">
              <div>
                {currentSection === "home" && firstName ? (
                  <p className="patient-greeting">Olá, {firstName}</p>
                ) : null}
                <h1>
                  {currentSection === "home"
                    ? "Minha saúde"
                    : currentSection === "appointments"
                      ? "Minhas consultas"
                      : currentSection === "mental-health"
                        ? "Saúde mental"
                        : currentSection === "dependents"
                          ? "Meus dependentes"
                          : currentSection === "payments"
                            ? "Meu financeiro"
                            : "Meu perfil"}
                </h1>
              </div>
              <button
                type="button"
                className="patient-refresh"
                onClick={refreshPortal}
                disabled={portal.isFetching}
              >
                <RefreshCcw
                  className={portal.isFetching ? "patient-spin" : ""}
                  aria-hidden="true"
                />
                <span>{portal.isFetching ? "Atualizando…" : "Atualizar"}</span>
              </button>
            </div>

            {recoveryUrl ? (
              <aside className="patient-notice" aria-label="Voltar ao portal do paciente">
                <ShieldCheck aria-hidden="true" />
                <div>
                  <strong>Este retorno abriu no endereço administrativo.</strong>
                  <p>
                    Continue no portal MobiMedical. Por segurança, pode ser necessário entrar
                    novamente.
                  </p>
                  <a href={recoveryUrl} className="patient-text-link">
                    Ir para o portal do paciente <ArrowRight aria-hidden="true" />
                  </a>
                </div>
              </aside>
            ) : null}
            {returnNotice ? (
              <aside className="patient-notice" role="status">
                <LifeBuoy aria-hidden="true" />
                <div>
                  <strong>{returnNotice.title}</strong>
                  <p>{returnNotice.message}</p>
                  {/* The server confirms the cancellation with LSX before it
                      closes the old link and opens a new visit. */}
                  {canceledReturnWithActiveSession && !emergencyDisabled ? (
                    <button
                      type="button"
                      className="patient-button"
                      onClick={startEmergencySession}
                      disabled={emergencySession.isPending}
                    >
                      {emergencySession.isPending
                        ? "Preparando sessão…"
                        : "Solicitar novo atendimento"}
                    </button>
                  ) : null}
                </div>
              </aside>
            ) : null}
            {portal.error ? (
              <aside className="patient-notice patient-notice-error" role="alert">
                <LifeBuoy aria-hidden="true" />
                <div>
                  <strong>Não foi possível conferir seu acesso clínico.</strong>
                  <p>
                    Nenhum benefício será presumido. Tente de novo ou fale com a equipe MobiMedical.
                  </p>
                  <button type="button" className="patient-text-link" onClick={refreshPortal}>
                    Tentar novamente <ArrowRight aria-hidden="true" />
                  </button>
                </div>
              </aside>
            ) : null}

            {currentSection !== "home" && !accountOnlyPending ? (
              <button
                type="button"
                className="patient-pa-shortcut"
                onClick={() => selectSection("home")}
              >
                <span>
                  <Video aria-hidden="true" /> Precisa de atendimento agora?
                </span>
                <strong>
                  Ir ao pronto atendimento <ArrowRight aria-hidden="true" />
                </strong>
              </button>
            ) : null}
            {currentSection === "home" && showFinance && hasOpenProposal ? (
              <section
                className="patient-notice patient-plan-cta"
                aria-labelledby="patient-proposal-cta"
              >
                <div>
                  <strong id="patient-proposal-cta">Você recebeu uma proposta</strong>
                  <p>Confira o plano que o consultor preparou, aceite e pague no Financeiro.</p>
                </div>
                <button
                  type="button"
                  className="patient-button"
                  onClick={() => selectSection("payments")}
                >
                  Ver proposta
                </button>
              </section>
            ) : null}
            {currentSection === "home" && isDependent ? (
              <aside className="patient-notice patient-dependent-banner" role="note">
                <Users aria-hidden="true" />
                <div>
                  <strong>Plano de dependente</strong>
                  <p>Você usa o plano do titular. Pagamentos ficam com ele.</p>
                </div>
              </aside>
            ) : null}
            {currentSection === "home" && accountOnlyPending ? (
              <section className="patient-account-only" aria-labelledby="account-only-title">
                <span className="patient-account-only-icon" aria-hidden="true">
                  <ShieldCheck />
                </span>
                <div className="patient-account-only-content">
                  <h2 id="account-only-title">Seu acesso está pronto</h2>
                  <p>
                    {nativePaidCoverage && patientPlan.data?.financial?.trial?.status === "ATIVA"
                      ? "Sua primeira consulta grátis está liberada. Toque no botão para falar com um médico por vídeo."
                      : nativePaidCoverage
                        ? "Seu plano está ativo. Toque no botão para falar com um médico por vídeo."
                        : freeVisitUsed
                          ? FREE_VISIT_USED_MESSAGE
                          : nativeAccountTrialAvailable
                            ? "Sua primeira consulta gratuita está disponível."
                            : patientPlan.data?.identityRequired === true
                              ? "Para conferir se há consulta gratuita e quais planos estão disponíveis, precisamos confirmar seu CPF. Essa confirmação ajuda a proteger seu atendimento."
                              : trialExplicitlyUnavailable
                                ? "Não foi possível liberar uma consulta gratuita neste momento. Consulte as opções de plano para encontrar o acesso adequado."
                                : trialEligibility.error ||
                                    trialEligibility.isLoading ||
                                    !trialEligibility.data
                                  ? "Estamos conferindo qual opção está disponível para você. Tente atualizar esta tela em instantes."
                                  : "Para conferir as opções disponíveis, precisamos confirmar sua identidade. Isso ajuda a proteger seu atendimento."}
                  </p>
                  {nativeAccountTrialAvailable || nativePaidCoverage ? (
                    <div className="patient-account-only-actions">
                      {renderPaAction("first-access")}
                    </div>
                  ) : null}
                  {freeVisitUsed && showFinance && isPatientBffEnabled() ? (
                    <PatientPlansPanel
                      key={`free-visit-used-${user?.id ?? "signed-out"}`}
                      covered={false}
                      onOpenFinance={() => selectSection("payments")}
                      onClinicalRefresh={() => {
                        void portal.refetch();
                        void trialEligibility.refetch();
                      }}
                    />
                  ) : trialExplicitlyUnavailable && showFinance ? (
                    <div className="patient-account-only-actions">
                      <button
                        type="button"
                        className="patient-account-only-button patient-account-only-primary"
                        onClick={() => selectSection("payments")}
                      >
                        Consultar planos <ArrowRight aria-hidden="true" />
                      </button>
                    </div>
                  ) : null}
                  {accessMessages}
                  {accountError ? (
                    <p className="patient-account-only-error" role="alert">
                      {accountError}
                    </p>
                  ) : null}
                  <div className="patient-account-only-help">
                    <p>Precisa de ajuda? Fale com a equipe MobiMedical.</p>
                    <PatientSupportLink />
                  </div>
                </div>
              </section>
            ) : null}

            {currentSection === "home" && !accountOnlyPending ? (
              <>
                <section
                  className="patient-hero"
                  aria-labelledby="pa-title"
                  ref={heroRef}
                  tabIndex={-1}
                >
                  <div className="patient-hero-main">
                    <h2 id="pa-title">
                      Pronto atendimento<span className="patient-dot">.</span>
                    </h2>
                    <p className="patient-hero-description">Fale com um médico por vídeo, agora.</p>
                    {canManageFamily && hasCoveredDependents ? (
                      // With dependents: one simple choice of who is seen now.
                      // Managing dependents lives in its own tab.
                      <fieldset className="patient-who">
                        <legend>Quem vai ser atendido?</legend>
                        <div className="patient-who-options">
                          {beneficiaryOptions.map((id) => (
                            <button
                              key={id}
                              type="button"
                              aria-pressed={selectedBeneficiaryId === id}
                              disabled={portalBusy && selectedBeneficiaryId !== id}
                              onClick={() => {
                                if (selectedBeneficiaryId !== id) selectBeneficiary(id);
                              }}
                            >
                              {selectedBeneficiaryId === id ? <Check aria-hidden="true" /> : null}
                              {beneficiaryLabel(id)}
                            </button>
                          ))}
                        </div>
                      </fieldset>
                    ) : null}
                    {uncoveredNotice ? (
                      <p className="patient-hero-notice" role="status">
                        Esta pessoa não está coberta pelo seu plano atual.
                      </p>
                    ) : null}
                    {canUseEmergency ? renderPaAction("hero") : null}
                    {/* An open visit still in the queue (e.g. the connection dropped) can be
                        ended here; afterwards a new one starts normally. */}
                    {scope && isMobiMedicalContext ? (
                      <PatientEmergencyCancel
                        key={scope.beneficiaryClientId}
                        scope={scope}
                        active={activeSession}
                        disabled={paPhase !== null || portalBusy || emergencyAwaitingReconciliation}
                        onPendingChange={setEmergencyCancelPending}
                        onClosed={() => {
                          setSessionClosedFor(scope.beneficiaryClientId);
                          emergencySession.reset();
                          setOpeningUrl(null);
                          setSessionFeedback(null);
                          // Read the readiness again now, so the next tap starts a new visit.
                          void refetchPortal();
                        }}
                      />
                    ) : null}
                  </div>
                  <div className="patient-plan-benefits" aria-live="polite">
                    {paidCoverage ? (
                      <>
                        <span className="patient-plan-benefits-icon" aria-hidden="true">
                          <ShieldCheck />
                        </span>
                        {patientPlan.data?.financial?.trial?.status === "ATIVA" ? (
                          // Degustação (sign-up or sale): the free consultation, not a plan.
                          <>
                            <h3>Primeira consulta grátis liberada</h3>
                            <p className="patient-plan-price">
                              Sua primeira consulta é por nossa conta.
                            </p>
                          </>
                        ) : (
                          <>
                            <h3>Pronto atendimento disponível no plano</h3>
                            <p className="patient-plan-price">Sem custo adicional.</p>
                          </>
                        )}
                      </>
                    ) : trialAvailable ? (
                      <>
                        <span className="patient-plan-benefits-icon" aria-hidden="true">
                          <HeartPulse />
                        </span>
                        <h3>Uma consulta gratuita</h3>
                        <p className="patient-plan-price">
                          Sua primeira consulta é por nossa conta.
                        </p>
                      </>
                    ) : activeSession ? (
                      <>
                        <span className="patient-plan-benefits-icon" aria-hidden="true">
                          <Video />
                        </span>
                        <h3>Continue seu pronto atendimento</h3>
                        <p className="patient-plan-price">Você pode voltar para a sua consulta.</p>
                      </>
                    ) : portal.isLoading ||
                      (isPatientBffEnabled() &&
                        (patientPlan.isLoading || trialEligibility.isLoading)) ? (
                      <>
                        <h3>Conferindo seu acesso…</h3>
                        <span className="patient-hero-skeleton" aria-hidden="true">
                          <span className="patient-skeleton" />
                          <span className="patient-skeleton" />
                        </span>
                      </>
                    ) : isDependent ? (
                      <>
                        <h3>Plano do titular sem cobertura agora</h3>
                        <p className="patient-plan-price">
                          Fale com o titular: o pronto atendimento volta quando o plano dele estiver
                          em dia.
                        </p>
                      </>
                    ) : patientPlan.data?.financial?.status === "ATRASADO" ? (
                      <>
                        <h3>Pagamento do plano em atraso</h3>
                        <p className="patient-plan-price">
                          Pague a mensalidade em aberto para voltar a usar.
                        </p>
                        {showFinance ? (
                          <button
                            type="button"
                            className="patient-button"
                            onClick={() => selectSection("payments")}
                          >
                            Abrir Financeiro
                          </button>
                        ) : null}
                      </>
                    ) : showFinance && isPatientBffEnabled() ? (
                      // No plan and no free visit left: contracting is the next step.
                      <>
                        <h3>Contrate um plano para usar</h3>
                        <p
                          className="patient-plan-price"
                          {...(freeVisitUsed
                            ? { role: "status", "data-testid": "patient-free-visit-used" }
                            : {})}
                        >
                          {freeVisitUsed
                            ? FREE_VISIT_USED_MESSAGE
                            : "O pronto atendimento fica disponível com um plano ativo."}
                        </p>
                        <button
                          type="button"
                          className="patient-button"
                          onClick={() => selectSection("payments")}
                        >
                          Escolher um plano
                        </button>
                      </>
                    ) : (
                      <>
                        <h3>Benefício ainda não disponível</h3>
                        <p className="patient-plan-price">
                          A equipe MobiMedical precisa confirmar seu cadastro. Chame a equipe no
                          WhatsApp: ela confere e diz o próximo passo.
                        </p>
                        <PatientSupportLink />
                      </>
                    )}
                  </div>
                </section>
                {accessMessages}

                {showFinance &&
                isPatientBffEnabled() &&
                beneficiary === null &&
                !nativeAccountTrialAvailable &&
                !portal.isLoading &&
                !portal.error ? (
                  <PatientPlansPanel
                    key={user?.id ?? "signed-out"}
                    // Free visit used: the plans with prices right here, not a link.
                    view={freeVisitUsed ? "finance" : "home"}
                    covered={paidCoverage}
                    onOpenFinance={() => selectSection("payments")}
                    onClinicalRefresh={() => {
                      void portal.refetch();
                      void trialEligibility.refetch();
                    }}
                  />
                ) : null}

                <nav className="patient-quick-links" aria-label="Outros serviços">
                  <button
                    type="button"
                    onClick={() => selectSection("appointments")}
                    {...warmSpecialties}
                  >
                    <span className="patient-quick-icon" aria-hidden="true">
                      <CalendarDays />
                    </span>
                    <span>Agendar consulta</span>
                    <ChevronRight aria-hidden="true" />
                  </button>
                  {canManageFamily && hasDependents ? (
                    <button type="button" onClick={() => selectSection("dependents")}>
                      <span className="patient-quick-icon" aria-hidden="true">
                        <Users />
                      </span>
                      <span>Gerenciar dependentes</span>
                      <ChevronRight aria-hidden="true" />
                    </button>
                  ) : null}
                </nav>
                <aside className="patient-emergency-note">
                  <span className="patient-quick-icon" aria-hidden="true">
                    <LifeBuoy />
                  </span>
                  <p>
                    <strong>Precisa de ajuda?</strong> Fale com a equipe MobiMedical.
                  </p>
                  <PatientSupportLink />
                </aside>
                <p className="patient-emergency-192">
                  <Phone aria-hidden="true" />
                  <span>
                    <strong>Emergência?</strong> Ligue 192.
                  </span>
                </p>
              </>
            ) : null}

            {bookingArea && accountOnlyPending ? (
              <section
                className="patient-account-only patient-account-only-compact"
                aria-labelledby="appointments-unavailable-title"
              >
                <span className="patient-account-only-icon" aria-hidden="true">
                  <ShieldCheck />
                </span>
                <div className="patient-account-only-content">
                  <h2 id="appointments-unavailable-title">Agendamentos ainda indisponíveis</h2>
                  <p>
                    Ainda não foi possível abrir a agenda para este acesso: ele ainda não está
                    ligado a um atendimento MobiMedical. Na tela inicial você vê o que já pode fazer
                    agora. Se você já contratou, chame a equipe no WhatsApp para liberar a agenda.
                  </p>
                  <div className="patient-account-only-actions">
                    <button
                      type="button"
                      className="patient-account-only-button patient-account-only-primary"
                      onClick={() => selectSection("home")}
                    >
                      Ver a tela inicial
                    </button>
                  </div>
                  <PatientSupportLink />
                </div>
              </section>
            ) : null}

            {bookingArea && !accountOnlyPending ? (
              <section className="patient-appointments" aria-label="Agendamento e consultas">
                {mentalHealthArea && isPatientBffEnabled() ? (
                  <PatientSessionPackage
                    onBookNext={bookNextSession}
                    scope={catalogScope}
                    beneficiaryClientId={snapshot?.beneficiaryClientId}
                    specialties={areaSpecialties}
                    usualDoctorFor={usualDoctorFor}
                  />
                ) : null}
                <section className="patient-card patient-request-card" hidden={hideRequestForm}>
                  <h2>Solicitar consulta</h2>
                  <p className="patient-muted">
                    {mentalHealthArea
                      ? "Psicologia e Psiquiatria, pagas à parte."
                      : "Consultas com especialistas, pagas à parte."}{" "}
                    Acompanhe a confirmação ao lado.
                  </p>
                  <div className="patient-form">
                    <div className="patient-form-field">
                      <label htmlFor="patient-specialty">Especialidade</label>
                      <select
                        id="patient-specialty"
                        className="patient-select"
                        value={specialty}
                        disabled={specialtiesLoading || !areaSpecialties?.length}
                        aria-busy={specialtiesLoading}
                        onChange={(event) => {
                          setSpecialty(event.target.value);
                          setDate("");
                          setTime("");
                          setDoctor("");
                        }}
                      >
                        <option value="">
                          {specialtiesLoading
                            ? "Carregando especialidades…"
                            : "Selecione a especialidade"}
                        </option>
                        {areaSpecialties?.map((item) => (
                          <option key={item.id} value={item.id}>
                            {item.name}
                          </option>
                        ))}
                      </select>
                      {areaSpecialties && !areaSpecialties.length && !specialtiesLoading ? (
                        <>
                          <p className="patient-form-note" data-testid="patient-area-empty">
                            {mentalHealthArea
                              ? "Nenhuma especialidade de Saúde mental disponível agora."
                              : "Nenhuma especialidade disponível agora."}
                          </p>
                          {mentalHealthArea ? (
                            <button
                              type="button"
                              className="patient-button-secondary"
                              onClick={() => selectSection("appointments")}
                            >
                              Ver Consultas
                            </button>
                          ) : null}
                        </>
                      ) : null}
                      {specialtiesLoading ? (
                        <span
                          className="patient-skeleton patient-skeleton-line"
                          aria-hidden="true"
                          data-testid="patient-specialties-skeleton"
                        />
                      ) : null}
                      {selectedSpecialty ? (
                        <p className="patient-form-note" data-testid="patient-specialty-price">
                          Valor da consulta: {formatSpecialtyPrice(selectedSpecialty)}.
                        </p>
                      ) : null}
                    </div>
                    <div className="patient-form-row">
                      <div className="patient-form-field">
                        <label htmlFor="patient-date">Data solicitada</label>
                        <select
                          id="patient-date"
                          className="patient-select"
                          value={date}
                          disabled={!specialty || days.isFetching || !days.data?.length}
                          onChange={(event) => {
                            setDate(event.target.value);
                            setTime("");
                            setDoctor("");
                          }}
                        >
                          <option value="">
                            {days.isFetching ? "Carregando dias…" : "Selecione a data"}
                          </option>
                          {days.data?.map((day) => (
                            <option key={day} value={day}>
                              {day.split("-").reverse().join("/")}
                            </option>
                          ))}
                        </select>
                      </div>
                      <div className="patient-form-field">
                        <label htmlFor="patient-time">Horário solicitado</label>
                        <select
                          id="patient-time"
                          className="patient-select"
                          value={time}
                          disabled={!date || times.isFetching || !times.data?.length}
                          onChange={(event) => {
                            setTime(event.target.value);
                            setDoctor("");
                          }}
                        >
                          <option value="">
                            {times.isFetching ? "Carregando horários…" : "Selecione o horário"}
                          </option>
                          {times.data?.map((slot) => (
                            <option key={slot} value={slot}>
                              {slot}
                            </option>
                          ))}
                        </select>
                      </div>
                    </div>
                    {time && usualDoctorInSlot ? (
                      <div className="patient-form-field">
                        <p className="patient-form-note" data-testid="patient-usual-doctor">
                          Mesmo profissional das suas sessões: {usualDoctorInSlot.name}.
                        </p>
                        <button
                          type="button"
                          className="patient-button"
                          onClick={() => {
                            setChangingDoctorFor(specialty);
                            setDoctor("");
                          }}
                        >
                          Trocar psicólogo
                        </button>
                      </div>
                    ) : time ? (
                      <div className="patient-form-field">
                        <label htmlFor="patient-doctor">
                          {psychologySelected ? "Psicólogo" : "Médico"}
                        </label>
                        <select
                          id="patient-doctor"
                          className="patient-select"
                          value={doctor}
                          disabled={doctors.isFetching}
                          onChange={(event) => setDoctor(event.target.value)}
                        >
                          <option value="">Profissional disponível</option>
                          {doctors.data
                            ?.filter((item) => typeof item.is_real === "boolean")
                            .map((item) => (
                              <option key={item.id} value={item.id}>
                                {item.name}
                              </option>
                            ))}
                        </select>
                        {keepingUsualDoctor && doctors.data && !doctors.isFetching ? (
                          <>
                            <p
                              className="patient-form-note"
                              data-testid="patient-usual-doctor-busy"
                            >
                              Seu psicólogo não tem vaga neste horário. Escolha outro horário para
                              manter o mesmo profissional ou selecione outro.
                            </p>
                            {usualDoctorBusy ? (
                              <button
                                type="button"
                                className="patient-button-secondary"
                                onClick={() => setChangingDoctorFor(specialty)}
                              >
                                Aceitar outro profissional
                              </button>
                            ) : null}
                          </>
                        ) : null}
                      </div>
                    ) : null}
                    {catalogError ? (
                      <p role="alert" className="patient-form-error">
                        Não foi possível consultar a agenda.{" "}
                        <button
                          className="patient-inline-link"
                          onClick={() => {
                            specialties.refetch();
                            if (specialty) days.refetch();
                            if (date) times.refetch();
                            if (time) doctors.refetch();
                          }}
                        >
                          Tentar novamente
                        </button>
                      </p>
                    ) : null}
                    {days.isSuccess && !days.data.length ? (
                      <p role="status" className="patient-form-note">
                        Sem dias disponíveis para esta especialidade.
                      </p>
                    ) : null}
                    {times.isSuccess && !times.data.length ? (
                      <p role="status" className="patient-form-note">
                        Sem horários disponíveis nesta data.
                      </p>
                    ) : null}
                    {requestAppointment.error ? (
                      <p role="alert" className="patient-form-error">
                        Não foi possível registrar a solicitação. Consulte seu estado antes de
                        tentar novamente.
                      </p>
                    ) : null}
                    {requestAppointment.isSuccess ? (
                      <p role="status" className="patient-form-success">
                        Solicitação registrada. Consulte o estado na lista abaixo; uma solicitação
                        nova fica aguardando verificação e ainda não confirma o agendamento.
                      </p>
                    ) : null}
                    <Button
                      className="patient-submit w-full"
                      onClick={submit}
                      disabled={
                        requestAppointment.isPending ||
                        !snapshot?.beneficiaryClientId ||
                        !identityReady ||
                        !selectionAvailable ||
                        specialties.isFetching ||
                        days.isFetching ||
                        times.isFetching ||
                        doctors.isFetching
                      }
                    >
                      Solicitar consulta
                    </Button>
                  </div>
                </section>

                <section className="patient-card patient-list-card">
                  <div className="patient-list-header">
                    <h2>Consultas e solicitações</h2>
                  </div>
                  {areaRequests?.length ? (
                    <ul className="patient-list">
                      {areaRequests.map((request, index) => (
                        <li key={String(request.id ?? index)} className="patient-list-row">
                          <span className="patient-list-icon" aria-hidden="true">
                            <CalendarDays />
                          </span>
                          <div className="patient-list-text">
                            <div className="patient-list-head">
                              <p className="patient-list-title">
                                {specialtyLabel(
                                  specialties.data,
                                  stringValue(request.requested_specialty),
                                ) || "Consulta"}
                              </p>
                              <span
                                className={`patient-badge patient-badge-${tone(request.status)}`}
                              >
                                {REQUEST_STATUS[stringValue(request.status)] ?? "Em análise"}
                              </span>
                            </div>
                            <p className="patient-list-meta">
                              {requestDate(request.requested_date)}
                              {stringValue(request.requested_time)
                                ? ` · ${stringValue(request.requested_time)}`
                                : ""}
                            </p>
                            {request.status === "UNKNOWN" ? (
                              <p className="patient-list-meta">
                                Ainda não confirmamos o resultado com a clínica. A equipe vai
                                conferir; não é preciso pedir de novo.
                              </p>
                            ) : null}
                            {isPatientBffEnabled() &&
                            typeof request.id === "string" &&
                            ["AWAITING_PROVIDER_RECHECK", "AVAILABILITY_CONFIRMED"].includes(
                              stringValue(request.status),
                            ) ? (
                              <PatientPaidConsultation
                                requestId={request.id}
                                onChanged={() => void portal.refetch()}
                              />
                            ) : null}
                          </div>
                        </li>
                      ))}
                    </ul>
                  ) : portal.error ? (
                    <div className="patient-empty" role="alert">
                      <span className="patient-empty-icon" aria-hidden="true">
                        <LifeBuoy />
                      </span>
                      <p>
                        Não foi possível carregar suas consultas. Atualize o portal para tentar
                        novamente.
                      </p>
                    </div>
                  ) : !snapshot || specialtiesLoading ? (
                    <div className="patient-list" aria-busy="true" aria-live="polite">
                      <span className="patient-visually-hidden">Conferindo suas consultas…</span>
                      {[0, 1].map((index) => (
                        <div key={index} className="patient-list-row" aria-hidden="true">
                          <span className="patient-list-icon patient-skeleton" />
                          <span className="patient-list-text">
                            <span className="patient-skeleton patient-skeleton-line" />
                            <span className="patient-skeleton patient-skeleton-short" />
                          </span>
                        </div>
                      ))}
                    </div>
                  ) : (
                    <div className="patient-empty">
                      <span className="patient-empty-icon" aria-hidden="true">
                        <CalendarDays />
                      </span>
                      <p>
                        <strong>Nenhuma solicitação ainda.</strong>
                      </p>
                      <p className="patient-muted">
                        As consultas que você solicitar aparecem aqui com o andamento.
                      </p>
                    </div>
                  )}
                </section>
                <PatientConsultationHistory />
              </section>
            ) : null}

            {currentSection === "dependents" && canManageFamily ? (
              <div className="patient-account-grid">
                <section className="patient-card" aria-labelledby="patient-family-title">
                  <span className="patient-soft-icon" aria-hidden="true">
                    <Users />
                  </span>
                  <h2 id="patient-family-title">Pessoas do plano</h2>
                  <div className="patient-family-list">
                    {allBeneficiaryOptions.map((id) =>
                      uncoveredIds.includes(id) ? (
                        <div key={id} className="patient-family-member" aria-disabled="true">
                          <span className="patient-avatar">
                            <UserRound aria-hidden="true" />
                          </span>
                          <span>
                            <strong>{beneficiaryLabel(id)}</strong>
                            <small>Esta pessoa não está coberta pelo seu plano atual.</small>
                          </span>
                        </div>
                      ) : (
                        <button
                          key={id}
                          type="button"
                          onClick={() => selectBeneficiary(id)}
                          className="patient-family-member"
                          data-selected={selectedBeneficiaryId === id ? "true" : undefined}
                        >
                          <span className="patient-avatar">
                            <UserRound aria-hidden="true" />
                          </span>
                          <span>
                            <strong>{beneficiaryLabel(id)}</strong>
                            <small>
                              {selectedBeneficiaryId === id
                                ? "Selecionado para atendimento"
                                : "Atender"}
                            </small>
                          </span>
                          {selectedBeneficiaryId === id ? (
                            <Check aria-label="Selecionado" />
                          ) : (
                            <ChevronRight aria-hidden="true" />
                          )}
                        </button>
                      ),
                    )}
                  </div>
                  {!hasDependents ? (
                    <p className="patient-muted">Nenhum dependente vinculado a esta conta.</p>
                  ) : null}
                  {showFinance ? (
                    // Adding a dependent's CPF lives in Financeiro (Meu plano).
                    <div className="patient-family-note">
                      <p className="patient-muted">
                        Para incluir um dependente, informe o CPF dele em Financeiro, em Meu plano.
                      </p>
                      <button
                        type="button"
                        className="patient-text-link"
                        onClick={() => selectSection("payments")}
                      >
                        Abrir Financeiro
                      </button>
                    </div>
                  ) : null}
                </section>
              </div>
            ) : null}

            {currentSection === "payments" && showFinance ? (
              <div className="patient-finance">
                {/* Sections: Propostas para você, Meu plano, Faturas, Pagamentos. */}
                {isPatientBffEnabled() ? <PatientProposalsSection /> : null}
                <h2 className="patient-finance-heading">Meu plano</h2>
                {clinicBenefitOnly ? (
                  <section className="patient-card" aria-labelledby="patient-clinic-benefit-title">
                    <h3 id="patient-clinic-benefit-title">Pronto atendimento liberado</h3>
                    <p className="patient-muted">
                      Seu benefício de pronto atendimento está ativo. Use o botão no Início para
                      falar com um médico por vídeo.
                    </p>
                  </section>
                ) : null}
                {isPatientBffEnabled() ? (
                  <>
                    <PatientPlansPanel
                      key={user?.id ?? "signed-out"}
                      covered={paidCoverage}
                      planChoiceBlocked={hasOpenProposal}
                      onClinicalRefresh={() => {
                        void portal.refetch();
                        void trialEligibility.refetch();
                      }}
                    />
                    <PatientContractsSection />
                    <PatientInvoicesSection />
                    <PatientCompanyLivesSection />
                  </>
                ) : null}
                {snapshot?.canViewPayments ? (
                  <>
                    <h2 className="patient-finance-heading">Pagamentos</h2>
                    <PatientPaymentsPanel
                      payments={payments}
                      pendingPlanContracts={patientPlan.data?.pendingContracts}
                    />
                  </>
                ) : null}
              </div>
            ) : null}

            {currentSection === "profile" && canManageFamily ? (
              // Phones have no Dependentes tab (the bar keeps room for the
              // central action); this row is the way there. Hidden on desktop.
              <button
                type="button"
                className="patient-family-shortcut"
                onClick={() => selectSection("dependents")}
              >
                <span className="patient-soft-icon" aria-hidden="true">
                  <Users />
                </span>
                <span>
                  <strong>Meus dependentes</strong>
                  <small>Escolha para quem é o atendimento.</small>
                </span>
                <ChevronRight aria-hidden="true" />
              </button>
            ) : null}
            {currentSection === "profile" ? (
              <PatientProfilePanel
                key={user?.id ?? "signed-out"}
                user={user}
                dark={dark}
                onThemeChange={changeTheme}
                onSignOut={() => void changeAccount()}
                accountError={accountError}
              />
            ) : null}
          </main>
          <footer className="patient-footer">
            <span className="patient-footer-brand">
              MobiMedical <span aria-hidden="true">·</span> Saúde Digital, Cuidado Real.
            </span>
            <span>
              <ShieldCheck aria-hidden="true" /> Seus dados ficam protegidos no seu acesso.
            </span>
          </footer>
        </div>
      </div>
      {queuePopupPhase && scope ? (
        <PatientQueueModal
          phase={queuePopupPhase}
          scope={scope}
          canRetry={queueSessionError?.reason !== "NO_COVERAGE"}
          onClose={() => setQueuePopupDismissed(true)}
          onRetry={() => {
            emergencySession.reset();
            setSessionFeedback(null);
            startEmergencySession();
          }}
          onCancelled={() => {
            // The pending request must not open the old link when it answers.
            requestGeneration.current += 1;
            trialOperationPending.current = false;
            emergencySession.reset();
            setOpeningUrl(null);
            setSessionFeedback(null);
            setQueuePopupDismissed(true);
            void refetchPortal();
          }}
        />
      ) : null}
    </div>
  );
}
