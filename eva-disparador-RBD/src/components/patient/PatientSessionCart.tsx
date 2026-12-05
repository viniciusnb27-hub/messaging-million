import { useEffect, useRef, useState } from "react";
import { type CatalogSpecialty, isPsychologySpecialty } from "@/lib/eva/clinic-catalog";
import {
  type ClinicCatalogScope,
  fetchClinicAvailableTimes,
  useClinicCatalog,
} from "@/lib/eva/clinic-client";
import {
  type PatientSessionPackageBuyResult,
  usePatientSessionPackageBuy,
  usePatientSessionPackageContext,
} from "@/lib/patient-session-package-client";

function money(cents: number) {
  return new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(cents / 100);
}

const slotLabel = (date: string, time: string) =>
  `${date.split("-").reverse().join("/")} às ${time}`;

const ERRORS: Record<string, string> = {
  patient_session_package_quote_changed:
    "O valor mudou. Confira o novo valor e gere o PIX de novo.",
  patient_session_package_pending:
    "Já existe um PIX de sessões em aberto com outros horários. Pague esse primeiro.",
  patient_session_package_requires_plan:
    "Para comprar pelo portal é preciso ter um plano ativo. Fale com a equipe.",
  patient_session_package_disabled: "A compra de sessões ainda não está disponível pelo portal.",
  patient_session_package_invalid:
    "Confira os horários: cada sessão precisa de um horário próprio.",
  patient_session_package_specialty_mismatch:
    "Os horários não são da especialidade escolhida. Monte o carrinho de novo.",
  clinic_catalog_unavailable: "A agenda da clínica não respondeu. Tente de novo em instantes.",
};

type Row = { id: number; date: string; time: string; doctor: string; doctorTouched: boolean };

const emptyRow = (id: number): Row => ({
  id,
  date: "",
  time: "",
  doctor: "",
  doctorTouched: false,
});

/** Um par data e horário (e profissional) por sessão, com a agenda ao vivo como na consulta avulsa. */
function SessionSlotRow({
  row,
  position,
  scope,
  specialty,
  psychology,
  usualDoctor,
  takenTimes,
  onChange,
}: {
  row: Row;
  position: number;
  scope: ClinicCatalogScope | undefined;
  specialty: string;
  psychology: boolean;
  usualDoctor: string;
  takenTimes: string[];
  onChange: (patch: Partial<Row>) => void;
}) {
  const days = useClinicCatalog<string>(scope, "business_days", { specialty }, Boolean(specialty));
  const times = useClinicCatalog<string>(
    scope,
    "available_times",
    { specialty, date: row.date },
    Boolean(specialty && row.date),
  );
  const doctors = useClinicCatalog<{ id: string | number; name: string; is_real: boolean }>(
    scope,
    "doctors",
    { specialty, date: row.date, time: row.time },
    Boolean(specialty && row.date && row.time),
  );
  // Terapia segue com o mesmo psicólogo quando ele tem vaga neste horário.
  const usualInSlot = doctors.data?.some(
    (item) => String(item.id) === usualDoctor && item.is_real === true,
  );
  useEffect(() => {
    if (usualDoctor && usualInSlot && !row.doctor && !row.doctorTouched)
      onChange({ doctor: usualDoctor });
  }, [usualDoctor, usualInSlot, row.doctor, row.doctorTouched, onChange]);

  const dateId = `patient-session-date-${row.id}`;
  const timeId = `patient-session-time-${row.id}`;
  const doctorId = `patient-session-doctor-${row.id}`;
  return (
    <fieldset className="patient-session-cart-row">
      <legend>{`Sessão ${position}`}</legend>
      <div className="patient-form-row">
        <div className="patient-form-field">
          <label htmlFor={dateId}>Data</label>
          <select
            id={dateId}
            className="patient-select"
            value={row.date}
            disabled={days.isFetching || !days.data?.length}
            onChange={(event) =>
              onChange({ date: event.target.value, time: "", doctor: "", doctorTouched: false })
            }
          >
            <option value="">{days.isFetching ? "Carregando dias…" : "Selecione a data"}</option>
            {days.data?.map((day) => (
              <option key={day} value={day}>
                {day.split("-").reverse().join("/")}
              </option>
            ))}
          </select>
        </div>
        <div className="patient-form-field">
          <label htmlFor={timeId}>Horário</label>
          <select
            id={timeId}
            className="patient-select"
            value={row.time}
            disabled={!row.date || times.isFetching || !times.data?.length}
            onChange={(event) =>
              onChange({ time: event.target.value, doctor: "", doctorTouched: false })
            }
          >
            <option value="">
              {times.isFetching ? "Carregando horários…" : "Selecione o horário"}
            </option>
            {times.data
              ?.filter((slot) => slot === row.time || !takenTimes.includes(slot))
              .map((slot) => (
                <option key={slot} value={slot}>
                  {slot}
                </option>
              ))}
          </select>
        </div>
      </div>
      {row.time ? (
        <div className="patient-form-field">
          <label htmlFor={doctorId}>{psychology ? "Psicólogo" : "Médico"}</label>
          <select
            id={doctorId}
            className="patient-select"
            value={row.doctor}
            disabled={doctors.isFetching}
            onChange={(event) => onChange({ doctor: event.target.value, doctorTouched: true })}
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
        </div>
      ) : null}
      {times.isSuccess && !times.data.length ? (
        <p role="status" className="patient-form-note">
          Sem horários disponíveis nesta data.
        </p>
      ) : null}
    </fieldset>
  );
}

/**
 * Carrinho de sessões de Saúde mental: especialidade, quantidade (+ e -), um horário por sessão e
 * um PIX só. Os totais vêm do servidor; o horário só vira pedido depois do pagamento.
 */
export default function PatientSessionCart({
  scope,
  beneficiaryClientId,
  specialties,
  usualDoctorFor,
  onCreated,
  onBookWithCredit,
}: {
  scope: ClinicCatalogScope | undefined;
  beneficiaryClientId: string | undefined;
  specialties: CatalogSpecialty[] | undefined;
  usualDoctorFor: (specialtyId: string) => string;
  onCreated: (result: PatientSessionPackageBuyResult) => void;
  onBookWithCredit: (specialtyName: string) => void;
}) {
  const [specialty, setSpecialty] = useState("");
  const nextId = useRef(1);
  const [rows, setRows] = useState<Row[]>([emptyRow(0)]);
  const [checking, setChecking] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const buy = usePatientSessionPackageBuy();
  const selected = specialties?.find((item) => String(item.id) === specialty);
  const quote = usePatientSessionPackageContext(selected?.name, Boolean(selected));
  const data = quote.data?.enabled ? quote.data : null;
  const option = data?.options.find((item) => item.sessions === rows.length);
  const maxSessions = data?.options.at(-1)?.sessions ?? 1;
  const complete = rows.every((row) => row.date && row.time);
  const busy = checking || buy.isPending;

  const changeRow = (id: number, patch: Partial<Row>) =>
    setRows((current) => current.map((row) => (row.id === id ? { ...row, ...patch } : row)));
  const changeSpecialty = (next: string) => {
    setSpecialty(next);
    setRows((current) => current.map((row) => emptyRow(row.id)));
    setMessage(null);
  };

  const pay = async () => {
    if (!selected || !option || !complete || !beneficiaryClientId || !scope || busy) return;
    setMessage(null);
    setChecking(true);
    try {
      // Sem reserva na clínica: confere a agenda antes de cobrar. O que sair depois vira crédito.
      const dates = [...new Set(rows.map((row) => row.date))];
      const open = new Map(
        await Promise.all(
          dates.map(
            async (date) =>
              [date, await fetchClinicAvailableTimes(scope, specialty, date)] as const,
          ),
        ),
      );
      const gone = rows.filter((row) => !open.get(row.date)?.includes(row.time));
      if (gone.length) {
        setRows((current) =>
          current.map((row) =>
            gone.some((item) => item.id === row.id)
              ? { ...row, time: "", doctor: "", doctorTouched: false }
              : row,
          ),
        );
        setMessage(
          `${gone.map((row) => slotLabel(row.date, row.time)).join(", ")}: horário não está mais disponível. Escolha outro; nada foi cobrado.`,
        );
        return;
      }
      const created = await buy.mutateAsync({
        sessions: option.sessions,
        totalCents: option.totalCents,
        specialtyName: selected.name,
        slots: rows.map((row) => ({
          beneficiaryClientId,
          specialty,
          date: row.date,
          time: row.time,
          doctor: row.doctor || null,
        })),
      });
      onCreated(created);
    } catch (error) {
      setMessage(
        ERRORS[error instanceof Error ? error.message : ""] ??
          "Não foi possível gerar o PIX agora. Tente de novo em instantes.",
      );
    } finally {
      setChecking(false);
    }
  };

  return (
    <div className="patient-session-cart">
      <h3>Marcar sessões</h3>
      <div className="patient-form-field">
        <label htmlFor="patient-session-specialty">Especialidade</label>
        <select
          id="patient-session-specialty"
          className="patient-select"
          value={specialty}
          disabled={!specialties?.length}
          onChange={(event) => changeSpecialty(event.target.value)}
        >
          <option value="">Selecione a especialidade</option>
          {specialties?.map((item) => (
            <option key={item.id} value={item.id}>
              {item.name}
            </option>
          ))}
        </select>
      </div>

      {selected && data ? (
        <>
          {data.matchingCredits > 0 ? (
            <div>
              <p className="patient-muted">
                Você já tem crédito para esta especialidade. Use antes de comprar mais.
              </p>
              <button
                type="button"
                className="patient-button-secondary"
                onClick={() => onBookWithCredit(selected.name)}
              >
                Marcar com crédito
              </button>
            </div>
          ) : null}
          <div className="patient-session-cart-stepper" role="group" aria-label="Quantidade">
            <button
              type="button"
              className="patient-button-secondary"
              aria-label="Tirar uma sessão"
              disabled={rows.length <= 1 || busy}
              onClick={() => setRows((current) => current.slice(0, -1))}
            >
              -
            </button>
            <strong aria-live="polite">{`${rows.length} ${rows.length === 1 ? "sessão" : "sessões"}`}</strong>
            <button
              type="button"
              className="patient-button-secondary"
              aria-label="Adicionar uma sessão"
              disabled={rows.length >= maxSessions || busy}
              onClick={() => {
                const id = nextId.current;
                nextId.current += 1;
                setRows((current) => [...current, emptyRow(id)]);
              }}
            >
              +
            </button>
          </div>
          <p className="patient-muted">
            {`${money(data.unitCents)} por sessão${data.subscriber ? " (preço de assinante)" : ""}. O crédito vale 12 meses.`}
          </p>
          {rows.map((row, index) => (
            <SessionSlotRow
              key={row.id}
              row={row}
              position={index + 1}
              scope={scope}
              specialty={specialty}
              psychology={isPsychologySpecialty(selected.name)}
              usualDoctor={isPsychologySpecialty(selected.name) ? usualDoctorFor(specialty) : ""}
              takenTimes={rows
                .filter((item) => item.id !== row.id && item.date === row.date)
                .map((item) => item.time)}
              onChange={(patch) => changeRow(row.id, patch)}
            />
          ))}
          {option ? (
            <p>
              Total: <strong>{money(option.totalCents)}</strong>
            </p>
          ) : null}
          <button
            type="button"
            className="patient-button"
            disabled={!option || !complete || busy || !beneficiaryClientId}
            onClick={() => void pay()}
          >
            {busy
              ? "Conferindo horários…"
              : option
                ? `Pagar ${money(option.totalCents)} com PIX`
                : "Pagar com PIX"}
          </button>
          <p className="patient-muted">
            Se um horário sair antes de confirmar, o valor dele fica como crédito para marcar outro.
          </p>
        </>
      ) : null}
      {selected && quote.isFetching && !data ? <p role="status">Conferindo o valor…</p> : null}
      {selected && quote.isError ? (
        <p role="alert" className="patient-form-error">
          Não foi possível conferir o valor agora. Tente de novo em instantes.
        </p>
      ) : null}
      {message ? <p role="status">{message}</p> : null}
    </div>
  );
}
