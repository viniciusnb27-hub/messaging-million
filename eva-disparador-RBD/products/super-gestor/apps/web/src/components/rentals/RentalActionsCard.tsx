import { useState, type FormEvent, type ReactNode } from "react";
import { Plus, Trash2 } from "lucide-react";
import { Button, Card, Field } from "../ui";
import { currencyToCents } from "../../lib/asset-operations";
import {
  defaultDriverShareBasisPoints,
  splitDeposit,
  trafficFineChargeCents,
  type DepositAction,
} from "./rental-rules";
import { previewClose, previewExcessMileage } from "./rental-preview";
import { brl, km } from "./rental-labels";
import type {
  DamageSeverity,
  RentalDamage,
  RentalOperationAction,
  RentalOperationView,
} from "./rental-types";
import { useRentalAction } from "./use-rental-operation";

type Tab =
  | "delivery"
  | "mileage"
  | "deposit"
  | "fine"
  | "charge"
  | "swap"
  | "block"
  | "settings"
  | "close"
  | "refund";

const tabLabels: Record<Tab, string> = {
  delivery: "Entrega",
  mileage: "Km e vistoria",
  deposit: "Caução",
  fine: "Multa",
  charge: "Cobrança avulsa",
  swap: "Troca de veículo",
  block: "Bloqueio",
  settings: "Regras",
  close: "Devolução e acerto",
  refund: "Devolver caução",
};

function availableTabs(view: RentalOperationView): Tab[] {
  const { operationalStatus, deposit } = view.detail;
  const depositTab: Tab[] = ["NONE", "NOT_CHARGED"].includes(deposit.status) ? ["deposit"] : [];
  const refundTab: Tab[] = deposit.refundStatus === "PENDING" ? ["refund"] : [];
  switch (operationalStatus) {
    case "AWAITING_DELIVERY":
      return ["delivery", ...depositTab, "block", "settings"];
    case "ON_RENT":
      return ["mileage", ...depositTab, "fine", "charge", "swap", "block", "settings", "close"];
    case "SETTLEMENT_PENDING":
      return [...refundTab, "fine", "charge", "block"];
    default:
      return [...refundTab, "fine", "charge"];
  }
}

const fuelOptions = Array.from({ length: 9 }, (_, value) => value);

function today(): string {
  const now = new Date();
  return new Date(now.getTime() - now.getTimezoneOffset() * 60_000).toISOString().slice(0, 10);
}

function moneyOrNull(value: string): bigint | null {
  try {
    return value.trim() ? BigInt(currencyToCents(value)) : null;
  } catch {
    return null;
  }
}

function FuelSelect({
  label,
  value,
  onChange,
}: {
  label: string;
  value: number;
  onChange: (value: number) => void;
}) {
  return (
    <Field label={label}>
      <select value={value} onChange={(event) => onChange(Number(event.target.value))}>
        {fuelOptions.map((option) => (
          <option key={option} value={option}>
            {option === 8 ? "Cheio (8/8)" : option === 0 ? "Vazio (0/8)" : `${option}/8`}
          </option>
        ))}
      </select>
    </Field>
  );
}

function DamagesEditor({
  damages,
  onChange,
}: {
  damages: RentalDamage[];
  onChange: (damages: RentalDamage[]) => void;
}) {
  const update = (index: number, patch: Partial<RentalDamage>) =>
    onChange(
      damages.map((damage, current) => (current === index ? { ...damage, ...patch } : damage)),
    );
  return (
    <fieldset className="rental-damages-editor">
      <legend>Avarias</legend>
      {damages.length === 0 && <p className="muted-text">Nenhuma avaria apontada.</p>}
      {damages.map((damage, index) => (
        <div className="rental-damage-row" key={index}>
          <input
            aria-label="Local da avaria"
            placeholder="Local (ex.: porta dianteira)"
            value={damage.area}
            onChange={(event) => update(index, { area: event.target.value })}
          />
          <input
            aria-label="Descrição da avaria"
            placeholder="Descrição"
            value={damage.description}
            onChange={(event) => update(index, { description: event.target.value })}
          />
          <select
            aria-label="Gravidade"
            value={damage.severity}
            onChange={(event) => update(index, { severity: event.target.value as DamageSeverity })}
          >
            <option value="LOW">Leve</option>
            <option value="MEDIUM">Média</option>
            <option value="HIGH">Grave</option>
          </select>
          <button
            type="button"
            className="icon-button"
            aria-label="Remover avaria"
            onClick={() => onChange(damages.filter((_, current) => current !== index))}
          >
            <Trash2 size={15} />
          </button>
        </div>
      ))}
      <Button
        size="sm"
        variant="ghost"
        onClick={() => onChange([...damages, { area: "", description: "", severity: "LOW" }])}
      >
        <Plus size={14} /> Adicionar avaria
      </Button>
    </fieldset>
  );
}

function cleanDamages(damages: RentalDamage[]): RentalDamage[] {
  return damages
    .map((damage) => ({
      ...damage,
      area: damage.area.trim(),
      description: damage.description.trim(),
    }))
    .filter((damage) => damage.area && damage.description);
}

function Form({
  onSubmit,
  pending,
  submit,
  children,
  danger = false,
}: {
  onSubmit: () => void;
  pending: boolean;
  submit: string;
  children: ReactNode;
  danger?: boolean;
}) {
  function handle(event: FormEvent) {
    event.preventDefault();
    onSubmit();
  }
  return (
    <form className="rental-form" onSubmit={handle}>
      {children}
      <div className="wizard-actions">
        <Button type="submit" variant={danger ? "danger" : "primary"} disabled={pending}>
          {pending ? "Salvando…" : submit}
        </Button>
      </div>
    </form>
  );
}

export function RentalActionsCard({ view }: { view: RentalOperationView }) {
  const { detail } = view;
  const tabs = availableTabs(view);
  const [selected, setSelected] = useState<Tab>(tabs[0] ?? "fine");
  const tab = tabs.includes(selected) ? selected : (tabs[0] ?? "fine");
  const mutation = useRentalAction(detail.id);
  const [error, setError] = useState<string | null>(null);

  const run: Run = (input) => {
    setError(null);
    mutation.mutate(input);
  };

  function fail(message: string) {
    setError(message);
  }

  return (
    <Card title="Ações do contrato" description="Operação do dia a dia da locação.">
      <div className="tabs rental-tabs" role="tablist">
        {tabs.map((item) => (
          <button
            key={item}
            type="button"
            role="tab"
            aria-selected={item === tab}
            className={item === tab ? "rental-chip rental-chip-active" : "rental-chip"}
            onClick={() => {
              setError(null);
              setSelected(item);
            }}
          >
            {tabLabels[item]}
          </button>
        ))}
      </div>
      {error && (
        <p className="field-error" role="alert">
          {error}
        </p>
      )}
      {tab === "delivery" && <DeliveryForm view={view} run={run} pending={mutation.isPending} />}
      {tab === "mileage" && (
        <MileageForm view={view} run={run} fail={fail} pending={mutation.isPending} />
      )}
      {tab === "deposit" && (
        <DepositForm view={view} run={run} fail={fail} pending={mutation.isPending} />
      )}
      {tab === "fine" && (
        <FineForm view={view} run={run} fail={fail} pending={mutation.isPending} />
      )}
      {tab === "charge" && <ChargeForm run={run} fail={fail} pending={mutation.isPending} />}
      {tab === "swap" && (
        <SwapForm view={view} run={run} fail={fail} pending={mutation.isPending} />
      )}
      {tab === "block" && (
        <BlockForm view={view} run={run} fail={fail} pending={mutation.isPending} />
      )}
      {tab === "settings" && (
        <SettingsForm view={view} run={run} fail={fail} pending={mutation.isPending} />
      )}
      {tab === "close" && (
        <CloseForm view={view} run={run} fail={fail} pending={mutation.isPending} />
      )}
      {tab === "refund" && (
        <Form
          pending={mutation.isPending}
          submit="Confirmar devolução"
          onSubmit={() =>
            run({
              action: "confirm-deposit-refund",
              payload: {},
              success: "Devolução da caução confirmada.",
            })
          }
        >
          <p>
            Devolver ao motorista <strong>{brl(detail.deposit.refundCents)}</strong> de caução. A
            transferência é feita pelo parceiro; aqui só fica o registro.
          </p>
        </Form>
      )}
    </Card>
  );
}

type Run = (input: {
  action: RentalOperationAction;
  payload: Record<string, unknown>;
  success: string;
}) => void;

interface FormProps {
  view: RentalOperationView;
  run: Run;
  fail: (message: string) => void;
  pending: boolean;
}

function DeliveryForm({ view, run, pending }: Omit<FormProps, "fail">) {
  const [mileage, setMileage] = useState(String(view.detail.currentMileage));
  const [fuelLevel, setFuelLevel] = useState(8);
  const [damages, setDamages] = useState<RentalDamage[]>([]);
  const [notes, setNotes] = useState("");
  return (
    <Form
      pending={pending}
      submit="Registrar entrega"
      onSubmit={() =>
        run({
          action: "record-delivery",
          payload: {
            mileage: Number(mileage),
            fuelLevelEighths: fuelLevel,
            damages: cleanDamages(damages),
            notes,
          },
          success: "Entrega registrada. O calendário semanal foi atualizado.",
        })
      }
    >
      <div className="form-grid">
        <Field label="Km na entrega">
          <input
            inputMode="numeric"
            value={mileage}
            onChange={(event) => setMileage(event.target.value)}
          />
        </Field>
        <FuelSelect label="Combustível" value={fuelLevel} onChange={setFuelLevel} />
      </div>
      <DamagesEditor damages={damages} onChange={setDamages} />
      <Field label="Observações">
        <textarea value={notes} onChange={(event) => setNotes(event.target.value)} rows={2} />
      </Field>
      <p className="muted-text">As fotos são adicionadas na vistoria depois de salva.</p>
    </Form>
  );
}

function MileageForm({ view, run, fail, pending }: FormProps) {
  const [mileage, setMileage] = useState("");
  const [withInspection, setWithInspection] = useState(false);
  const [fuelLevel, setFuelLevel] = useState(8);
  const [damages, setDamages] = useState<RentalDamage[]>([]);
  const [chargeExcess, setChargeExcess] = useState(view.detail.excessMileageMode === "PER_PERIOD");
  const value = Number(mileage);
  const preview =
    mileage && Number.isInteger(value) && value >= view.detail.currentMileage
      ? previewExcessMileage(view, value, today())
      : null;
  return (
    <Form
      pending={pending}
      submit={withInspection ? "Registrar vistoria" : "Registrar km"}
      onSubmit={() => {
        if (!Number.isInteger(value) || value < view.detail.currentMileage) {
          fail(`Informe um km igual ou maior que ${km(view.detail.currentMileage)}.`);
          return;
        }
        run({
          action: withInspection ? "record-inspection" : "record-mileage",
          payload: {
            mileage: value,
            chargeExcess,
            ...(withInspection
              ? { fuelLevelEighths: fuelLevel, damages: cleanDamages(damages) }
              : {}),
          },
          success: withInspection ? "Vistoria registrada." : "Leitura de km registrada.",
        });
      }}
    >
      <div className="form-grid">
        <Field
          label="Km atual do veículo"
          hint={`Última leitura: ${km(view.detail.currentMileage)}`}
        >
          <input
            inputMode="numeric"
            value={mileage}
            onChange={(event) => setMileage(event.target.value)}
          />
        </Field>
        <label className="checkbox-row">
          <input
            type="checkbox"
            checked={chargeExcess}
            onChange={(event) => setChargeExcess(event.target.checked)}
          />
          Cobrar excedente agora
        </label>
      </div>
      {preview && (
        <p className="summary-box">
          Franquia acumulada de {km(preview.allowanceKm)} em {preview.periods} semana(s) desde a
          entrega; excedente a cobrar {km(preview.excessKm)} ={" "}
          <strong>{brl(preview.amountCents)}</strong>
          {chargeExcess ? "" : " (só será cobrado na devolução)"}
        </p>
      )}
      <label className="checkbox-row">
        <input
          type="checkbox"
          checked={withInspection}
          onChange={(event) => setWithInspection(event.target.checked)}
        />
        Registrar também uma vistoria periódica
      </label>
      {withInspection && (
        <>
          <FuelSelect label="Combustível" value={fuelLevel} onChange={setFuelLevel} />
          <DamagesEditor damages={damages} onChange={setDamages} />
        </>
      )}
    </Form>
  );
}

function DepositForm({ view, run, fail, pending }: FormProps) {
  const [amount, setAmount] = useState(
    view.detail.deposit.amountCents > 0n
      ? (Number(view.detail.deposit.amountCents) / 100).toFixed(2).replace(".", ",")
      : "",
  );
  const [parts, setParts] = useState(1);
  const [firstDueDate, setFirstDueDate] = useState(today());
  const cents = moneyOrNull(amount);
  const split = cents && cents > 0n ? splitDeposit(cents, parts) : [];
  return (
    <Form
      pending={pending}
      submit="Lançar caução"
      onSubmit={() => {
        if (!cents || cents <= 0n) {
          fail("Informe o valor da caução.");
          return;
        }
        run({
          action: "charge-deposit",
          payload: { amountCents: cents.toString(), parts, firstDueDate },
          success: "Caução lançada nas cobranças.",
        });
      }}
    >
      <div className="form-grid">
        <Field label="Valor da caução">
          <input
            value={amount}
            onChange={(event) => setAmount(event.target.value)}
            placeholder="R$ 0,00"
          />
        </Field>
        <Field label="Parcelas semanais">
          <select value={parts} onChange={(event) => setParts(Number(event.target.value))}>
            {Array.from({ length: 12 }, (_, index) => index + 1).map((value) => (
              <option key={value} value={value}>
                {value}x
              </option>
            ))}
          </select>
        </Field>
        <Field label="Primeiro vencimento">
          <input
            type="date"
            value={firstDueDate}
            onChange={(event) => setFirstDueDate(event.target.value)}
          />
        </Field>
      </div>
      {split.length > 1 && (
        <p className="muted-text">
          {split.length} parcelas: {split.map((value) => brl(value)).join(" + ")}
        </p>
      )}
      <p className="muted-text">
        Na devolução, a caução paga compensa débitos em aberto e o restante é devolvido ou retido.
      </p>
    </Form>
  );
}

function FineForm({ view, run, fail, pending }: FormProps) {
  const [noticeNumber, setNoticeNumber] = useState("");
  const [infractionAt, setInfractionAt] = useState("");
  const [description, setDescription] = useState("");
  const [location, setLocation] = useState("");
  const [amount, setAmount] = useState("");
  const [adminFee, setAdminFee] = useState("");
  const [share, setShare] = useState(
    String(defaultDriverShareBasisPoints(view.detail.trafficFineResponsibility) / 100),
  );
  const [dueDate, setDueDate] = useState("");
  const amountCents = moneyOrNull(amount);
  const shareBasisPoints = Math.round(Number(share.replace(",", ".")) * 100);
  const charge =
    amountCents && amountCents > 0n && shareBasisPoints >= 0 && shareBasisPoints <= 10000
      ? trafficFineChargeCents(amountCents, shareBasisPoints, moneyOrNull(adminFee) ?? 0n)
      : null;
  return (
    <Form
      pending={pending}
      submit="Registrar multa"
      onSubmit={() => {
        if (!noticeNumber.trim() || !infractionAt || !description.trim() || !amountCents) {
          fail("Informe auto de infração, data e hora, descrição e valor.");
          return;
        }
        run({
          action: "register-traffic-fine",
          payload: {
            noticeNumber: noticeNumber.trim().toUpperCase(),
            infractionAt: new Date(infractionAt).toISOString(),
            description: description.trim(),
            location: location.trim(),
            amountCents: amountCents.toString(),
            adminFeeCents: (moneyOrNull(adminFee) ?? 0n).toString(),
            driverShareBasisPoints: shareBasisPoints,
            ...(dueDate ? { dueDate } : {}),
          },
          success: "Multa registrada.",
        });
      }}
    >
      <div className="form-grid">
        <Field label="Auto de infração (AIT)">
          <input value={noticeNumber} onChange={(event) => setNoticeNumber(event.target.value)} />
        </Field>
        <Field label="Data e hora da infração">
          <input
            type="datetime-local"
            value={infractionAt}
            onChange={(event) => setInfractionAt(event.target.value)}
          />
        </Field>
        <Field label="Infração">
          <input value={description} onChange={(event) => setDescription(event.target.value)} />
        </Field>
        <Field label="Local">
          <input value={location} onChange={(event) => setLocation(event.target.value)} />
        </Field>
        <Field label="Valor da multa">
          <input
            value={amount}
            onChange={(event) => setAmount(event.target.value)}
            placeholder="R$ 0,00"
          />
        </Field>
        <Field label="Taxa administrativa">
          <input
            value={adminFee}
            onChange={(event) => setAdminFee(event.target.value)}
            placeholder="R$ 0,00"
          />
        </Field>
        <Field label="Parte do motorista (%)" hint="Pela cláusula do contrato.">
          <input
            inputMode="decimal"
            value={share}
            onChange={(event) => setShare(event.target.value)}
          />
        </Field>
        <Field label="Vencimento da cobrança" hint="Padrão: em 7 dias.">
          <input type="date" value={dueDate} onChange={(event) => setDueDate(event.target.value)} />
        </Field>
      </div>
      {charge !== null && (
        <p className="summary-box">
          Cobrança avulsa ao motorista: <strong>{brl(charge)}</strong>
          {charge === 0n ? " (multa fica por conta da locadora)" : ""}
        </p>
      )}
    </Form>
  );
}

function ChargeForm({ run, fail, pending }: Omit<FormProps, "view">) {
  const [kind, setKind] = useState("DAMAGE");
  const [description, setDescription] = useState("");
  const [amount, setAmount] = useState("");
  const [dueDate, setDueDate] = useState(today());
  return (
    <Form
      pending={pending}
      submit="Lançar cobrança"
      onSubmit={() => {
        const cents = moneyOrNull(amount);
        if (!description.trim() || !cents || cents <= 0n) {
          fail("Informe descrição e valor.");
          return;
        }
        run({
          action: "add-charge",
          payload: {
            kind,
            description: description.trim(),
            amountCents: cents.toString(),
            dueDate,
          },
          success: "Cobrança avulsa lançada.",
        });
      }}
    >
      <div className="form-grid">
        <Field label="Tipo">
          <select value={kind} onChange={(event) => setKind(event.target.value)}>
            <option value="DAMAGE">Avaria</option>
            <option value="FUEL">Combustível</option>
            <option value="CLEANING">Limpeza</option>
            <option value="OTHER">Outros</option>
          </select>
        </Field>
        <Field label="Descrição">
          <input value={description} onChange={(event) => setDescription(event.target.value)} />
        </Field>
        <Field label="Valor">
          <input
            value={amount}
            onChange={(event) => setAmount(event.target.value)}
            placeholder="R$ 0,00"
          />
        </Field>
        <Field label="Vencimento">
          <input type="date" value={dueDate} onChange={(event) => setDueDate(event.target.value)} />
        </Field>
      </div>
    </Form>
  );
}

function SwapForm({ view, run, fail, pending }: FormProps) {
  const [newAssetId, setNewAssetId] = useState(view.availableVehicles[0]?.id ?? "");
  const target = view.availableVehicles.find((vehicle) => vehicle.id === newAssetId);
  const [outMileage, setOutMileage] = useState("");
  const [outFuel, setOutFuel] = useState(8);
  const [outDamages, setOutDamages] = useState<RentalDamage[]>([]);
  const [inMileage, setInMileage] = useState("");
  const [inFuel, setInFuel] = useState(8);
  const [reason, setReason] = useState("");
  const [previousStatus, setPreviousStatus] = useState("MAINTENANCE");
  const [newAmount, setNewAmount] = useState("");
  if (view.availableVehicles.length === 0) {
    return <p className="muted-text">Nenhum veículo disponível na frota para troca.</p>;
  }
  return (
    <Form
      pending={pending}
      submit="Trocar veículo"
      onSubmit={() => {
        const out = Number(outMileage);
        if (
          !Number.isInteger(out) ||
          out < view.detail.currentMileage ||
          !reason.trim() ||
          !target
        ) {
          fail(
            `Informe o veículo novo, o motivo e o km de saída (mínimo ${km(view.detail.currentMileage)}).`,
          );
          return;
        }
        const amountCents = moneyOrNull(newAmount);
        run({
          action: "swap-vehicle",
          payload: {
            newAssetId,
            outMileage: out,
            outFuelLevelEighths: outFuel,
            outDamages: cleanDamages(outDamages),
            inMileage: inMileage ? Number(inMileage) : target.mileage,
            inFuelLevelEighths: inFuel,
            reason: reason.trim(),
            previousVehicleStatus: previousStatus,
            ...(amountCents ? { newWeeklyAmountCents: amountCents.toString() } : {}),
          },
          success: "Veículo trocado.",
        });
      }}
    >
      <div className="form-grid">
        <Field label="Novo veículo">
          <select value={newAssetId} onChange={(event) => setNewAssetId(event.target.value)}>
            {view.availableVehicles.map((vehicle) => (
              <option key={vehicle.id} value={vehicle.id}>
                {vehicle.name} · {km(vehicle.mileage)}
              </option>
            ))}
          </select>
        </Field>
        <Field label="Motivo">
          <input
            value={reason}
            onChange={(event) => setReason(event.target.value)}
            placeholder="Ex.: manutenção do motor"
          />
        </Field>
        <Field label={`Km de saída do ${view.detail.vehicle}`}>
          <input
            inputMode="numeric"
            value={outMileage}
            onChange={(event) => setOutMileage(event.target.value)}
          />
        </Field>
        <FuelSelect label="Combustível na saída" value={outFuel} onChange={setOutFuel} />
        <Field
          label="Km de entrada do novo"
          hint={target ? `Cadastro: ${km(target.mileage)}` : undefined}
        >
          <input
            inputMode="numeric"
            value={inMileage}
            onChange={(event) => setInMileage(event.target.value)}
          />
        </Field>
        <FuelSelect label="Combustível na entrada" value={inFuel} onChange={setInFuel} />
        <Field label="Veículo antigo vai para">
          <select
            value={previousStatus}
            onChange={(event) => setPreviousStatus(event.target.value)}
          >
            <option value="MAINTENANCE">Manutenção</option>
            <option value="AVAILABLE">Disponível</option>
          </select>
        </Field>
        <Field
          label="Novo valor semanal (opcional)"
          hint={`Atual: ${brl(view.detail.weeklyAmountCents)}`}
        >
          <input
            value={newAmount}
            onChange={(event) => setNewAmount(event.target.value)}
            placeholder="R$ 0,00"
          />
        </Field>
      </div>
      <DamagesEditor damages={outDamages} onChange={setOutDamages} />
      <p className="muted-text">
        O novo valor vale para as semanas que começam a partir da troca e ainda não foram emitidas.
      </p>
    </Form>
  );
}

function BlockForm({ view, run, fail, pending }: FormProps) {
  const [reason, setReason] = useState("");
  const blocked = view.detail.isBlocked;
  return (
    <Form
      pending={pending}
      danger={!blocked}
      submit={blocked ? "Desbloquear contrato" : "Bloquear contrato"}
      onSubmit={() => {
        if (!reason.trim()) {
          fail("Informe o motivo.");
          return;
        }
        run({
          action: "set-block",
          payload: { blocked: !blocked, reason: reason.trim() },
          success: blocked ? "Contrato desbloqueado." : "Contrato bloqueado.",
        });
      }}
    >
      <p className="muted-text">
        O bloqueio automático acontece após {view.detail.blockAfterDaysLate} dia(s) de atraso e sai
        sozinho quando o motorista regulariza. O bloqueio manual só sai por aqui. Nenhum dos dois
        executa ação no veículo.
      </p>
      <Field label="Motivo">
        <input value={reason} onChange={(event) => setReason(event.target.value)} />
      </Field>
    </Form>
  );
}

function SettingsForm({ view, run, fail, pending }: FormProps) {
  const [weeksAhead, setWeeksAhead] = useState(view.detail.weeksAhead);
  const [blockAfter, setBlockAfter] = useState(String(view.detail.blockAfterDaysLate));
  const [mode, setMode] = useState<string>(view.detail.excessMileageMode);
  const [fuelCharge, setFuelCharge] = useState(
    (Number(view.detail.fuelChargePerEighthCents) / 100).toFixed(2).replace(".", ","),
  );
  return (
    <Form
      pending={pending}
      submit="Salvar regras"
      onSubmit={() => {
        const days = Number(blockAfter);
        const cents = moneyOrNull(fuelCharge);
        if (!Number.isInteger(days) || days < 1 || days > 90 || cents === null) {
          fail("Dias para bloqueio de 1 a 90 e valor por oitavo válido.");
          return;
        }
        run({
          action: "update-settings",
          payload: {
            weeksAhead,
            blockAfterDaysLate: days,
            excessMileageMode: mode,
            fuelChargePerEighthCents: cents.toString(),
          },
          success: "Regras atualizadas.",
        });
      }}
    >
      <div className="form-grid">
        <Field label="Semanas geradas à frente">
          <select
            value={weeksAhead}
            onChange={(event) => setWeeksAhead(Number(event.target.value))}
          >
            {Array.from({ length: 12 }, (_, index) => index + 1).map((value) => (
              <option key={value} value={value}>
                {value}
              </option>
            ))}
          </select>
        </Field>
        <Field label="Bloquear após (dias de atraso)">
          <input
            inputMode="numeric"
            value={blockAfter}
            onChange={(event) => setBlockAfter(event.target.value)}
          />
        </Field>
        <Field label="Excedente de km">
          <select value={mode} onChange={(event) => setMode(event.target.value)}>
            <option value="ON_RETURN">Cobrar na devolução</option>
            <option value="PER_PERIOD">Cobrar a cada leitura</option>
          </select>
        </Field>
        <Field label="Combustível por oitavo faltante">
          <input value={fuelCharge} onChange={(event) => setFuelCharge(event.target.value)} />
        </Field>
      </div>
    </Form>
  );
}

interface ExtraCharge {
  kind: string;
  description: string;
  amount: string;
}

function CloseForm({ view, run, fail, pending }: FormProps) {
  const [returnDate, setReturnDate] = useState(today());
  const [mileage, setMileage] = useState("");
  const [fuelLevel, setFuelLevel] = useState(8);
  const [damages, setDamages] = useState<RentalDamage[]>([]);
  const [extras, setExtras] = useState<ExtraCharge[]>([]);
  const [depositAction, setDepositAction] = useState<DepositAction>("APPLY");
  const [notes, setNotes] = useState("");
  const value = Number(mileage);
  const validMileage =
    mileage !== "" && Number.isInteger(value) && value >= view.detail.currentMileage;
  const extraCents = extras.map((extra) => moneyOrNull(extra.amount) ?? 0n);
  const preview = validMileage
    ? previewClose(view, {
        returnDate,
        mileage: value,
        fuelLevelEighths: fuelLevel,
        extraChargesCents: extraCents,
        depositAction,
      })
    : null;

  return (
    <Form
      pending={pending}
      danger
      submit="Registrar devolução e acerto"
      onSubmit={() => {
        if (!validMileage) {
          fail(`Informe o km de devolução (mínimo ${km(view.detail.currentMileage)}).`);
          return;
        }
        const invalid = extras.some(
          (extra) => !extra.description.trim() || !moneyOrNull(extra.amount),
        );
        if (invalid) {
          fail("Preencha descrição e valor de cada cobrança de devolução.");
          return;
        }
        run({
          action: "close-rental",
          payload: {
            returnedAt: `${returnDate}T12:00:00-03:00`,
            mileage: value,
            fuelLevelEighths: fuelLevel,
            damages: cleanDamages(damages),
            extraCharges: extras.map((extra) => ({
              kind: extra.kind,
              description: extra.description.trim(),
              amountCents: (moneyOrNull(extra.amount) ?? 0n).toString(),
            })),
            depositAction,
            notes,
          },
          success: "Devolução registrada com acerto final.",
        });
      }}
    >
      <div className="form-grid">
        <Field label="Data da devolução">
          <input
            type="date"
            value={returnDate}
            onChange={(event) => setReturnDate(event.target.value)}
          />
        </Field>
        <Field label="Km na devolução" hint={`Última leitura: ${km(view.detail.currentMileage)}`}>
          <input
            inputMode="numeric"
            value={mileage}
            onChange={(event) => setMileage(event.target.value)}
          />
        </Field>
        <FuelSelect label="Combustível" value={fuelLevel} onChange={setFuelLevel} />
        <Field label="Caução">
          <select
            value={depositAction}
            onChange={(event) => setDepositAction(event.target.value as DepositAction)}
          >
            <option value="APPLY">Compensar débitos e devolver o restante</option>
            <option value="RETAIN_ALL">Compensar débitos e reter o restante</option>
            <option value="REFUND_ALL">Devolver tudo sem compensar</option>
          </select>
        </Field>
      </div>
      <DamagesEditor damages={damages} onChange={setDamages} />
      <fieldset className="rental-damages-editor">
        <legend>Cobranças da devolução</legend>
        {extras.map((extra, index) => (
          <div className="rental-damage-row" key={index}>
            <select
              aria-label="Tipo"
              value={extra.kind}
              onChange={(event) =>
                setExtras(
                  extras.map((item, current) =>
                    current === index ? { ...item, kind: event.target.value } : item,
                  ),
                )
              }
            >
              <option value="DAMAGE">Avaria</option>
              <option value="CLEANING">Limpeza</option>
              <option value="FUEL">Combustível</option>
              <option value="OTHER">Outros</option>
            </select>
            <input
              aria-label="Descrição"
              placeholder="Descrição"
              value={extra.description}
              onChange={(event) =>
                setExtras(
                  extras.map((item, current) =>
                    current === index ? { ...item, description: event.target.value } : item,
                  ),
                )
              }
            />
            <input
              aria-label="Valor"
              placeholder="R$ 0,00"
              value={extra.amount}
              onChange={(event) =>
                setExtras(
                  extras.map((item, current) =>
                    current === index ? { ...item, amount: event.target.value } : item,
                  ),
                )
              }
            />
            <button
              type="button"
              className="icon-button"
              aria-label="Remover cobrança"
              onClick={() => setExtras(extras.filter((_, current) => current !== index))}
            >
              <Trash2 size={15} />
            </button>
          </div>
        ))}
        <Button
          size="sm"
          variant="ghost"
          onClick={() => setExtras([...extras, { kind: "DAMAGE", description: "", amount: "" }])}
        >
          <Plus size={14} /> Adicionar cobrança
        </Button>
      </fieldset>
      <Field label="Observações">
        <textarea value={notes} onChange={(event) => setNotes(event.target.value)} rows={2} />
      </Field>

      {preview && (
        <dl className="rental-settlement" aria-label="Prévia do acerto final">
          <div>
            <dt>Excedente de km</dt>
            <dd>
              {km(preview.excess.excessKm)} · {brl(preview.excess.amountCents)}
            </dd>
          </div>
          <div>
            <dt>Combustível</dt>
            <dd>{brl(preview.fuelChargeCents)}</dd>
          </div>
          <div>
            <dt>Cobranças da devolução</dt>
            <dd>{brl(preview.extraChargesCents)}</dd>
          </div>
          <div>
            <dt>Semanas futuras canceladas</dt>
            <dd>{preview.cancelledFutureRent}</dd>
          </div>
          <div>
            <dt>Débitos antes da caução</dt>
            <dd>{brl(preview.settlement.openBalanceBeforeOffsetCents)}</dd>
          </div>
          <div>
            <dt>Caução paga</dt>
            <dd>{brl(preview.depositPaidCents)}</dd>
          </div>
          <div>
            <dt>Caução compensada</dt>
            <dd>{brl(preview.settlement.depositAppliedCents)}</dd>
          </div>
          <div>
            <dt>Caução retida</dt>
            <dd>{brl(preview.settlement.depositRetainedCents)}</dd>
          </div>
          <div>
            <dt>Caução a devolver</dt>
            <dd>{brl(preview.settlement.depositRefundCents)}</dd>
          </div>
          <div className="rental-settlement-total">
            <dt>Saldo final do motorista</dt>
            <dd>{brl(preview.settlement.remainingDueCents)}</dd>
          </div>
        </dl>
      )}
      <p className="muted-text">
        A semana em curso é devida inteira; semanas que começam depois da devolução são canceladas.
        Parcelas com cobrança já emitida não são compensadas com a caução.
      </p>
    </Form>
  );
}
