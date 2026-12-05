import { BadgeDollarSign, ImagePlus, Lock, LockOpen, ShoppingCart, X } from "lucide-react";
import { useEffect, useId, useRef, useState, type FormEvent } from "react";
import { Link } from "react-router-dom";
import { toast } from "sonner";
import { formatBRL } from "@yatta/domain";
import { useAssetCustomers } from "../../data/assets-platform-data";
import { Badge, Button, Field } from "../ui";
import {
  ACCEPTED_PHOTO_TYPES,
  useInventoryMutations,
  useVehiclePhotos,
  validatePhotoFile,
  type InventoryVehicle,
} from "./inventory-data";
import {
  addDays,
  canStartSale,
  canTransition,
  centsToInput,
  formatBasisPoints,
  inventoryStatusLabels,
  MAX_RESERVATION_DAYS,
  parseMoneyInput,
  saleOperationPath,
  todayInSaoPaulo,
  validatePriceDraft,
  validateReservationDraft,
} from "./inventory-rules";
import { formatMileage, stockAgeTone } from "./VehicleCard";
import { VehicleGallery } from "./VehicleGallery";

type Panel = "none" | "price" | "reserve" | "photos";

function formatDate(iso: string | null): string {
  if (!iso) return "—";
  const [year, month, day] = iso.split("-");
  return year && month && day ? `${day}/${month}/${year}` : iso;
}

function money(value: bigint | null): string {
  return value === null ? "—" : formatBRL(value);
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : "Não foi possível concluir a operação.";
}

function PriceForm({ vehicle, onDone }: { vehicle: InventoryVehicle; onDone: () => void }) {
  const { updatePrice } = useInventoryMutations();
  const [listed, setListed] = useState(centsToInput(vehicle.listedPriceCents));
  const [minimum, setMinimum] = useState(centsToInput(vehicle.minimumPriceCents));
  const [purchase, setPurchase] = useState(centsToInput(vehicle.purchasePriceCents));
  const [entry, setEntry] = useState(vehicle.stockEntryDate);
  const [errors, setErrors] = useState<Record<string, string>>({});

  const submit = (event: FormEvent) => {
    event.preventDefault();
    let draft;
    try {
      draft = {
        listedPriceCents: parseMoneyInput(listed),
        minimumPriceCents: parseMoneyInput(minimum),
        purchasePriceCents: parseMoneyInput(purchase),
        stockEntryDate: entry,
      };
    } catch {
      setErrors({ form: "Confira os valores: use o formato 45.900,00." });
      return;
    }
    const found = validatePriceDraft(draft, todayInSaoPaulo());
    setErrors(found);
    if (Object.keys(found).length) return;
    updatePrice.mutate(
      { assetId: vehicle.id, draft },
      {
        onSuccess: () => {
          toast.success("Preço atualizado.");
          onDone();
        },
        onError: (error) => setErrors({ form: errorMessage(error) }),
      },
    );
  };

  return (
    <form className="vehicle-action-form" onSubmit={submit} noValidate>
      <div className="vehicle-action-grid">
        <Field label="Preço anunciado" error={errors.listedPrice}>
          <input
            inputMode="decimal"
            value={listed}
            onChange={(event) => setListed(event.target.value)}
            required
          />
        </Field>
        <Field
          label="Preço mínimo"
          hint="Opcional. Limite para negociação."
          error={errors.minimumPrice}
        >
          <input
            inputMode="decimal"
            value={minimum}
            onChange={(event) => setMinimum(event.target.value)}
          />
        </Field>
        <Field label="Preço de compra" error={errors.purchasePrice}>
          <input
            inputMode="decimal"
            value={purchase}
            onChange={(event) => setPurchase(event.target.value)}
          />
        </Field>
        <Field label="Entrada no estoque" error={errors.stockEntryDate}>
          <input
            type="date"
            value={entry}
            max={todayInSaoPaulo()}
            onChange={(event) => setEntry(event.target.value)}
            required
          />
        </Field>
      </div>
      {errors.form && (
        <p className="field-error" role="alert">
          {errors.form}
        </p>
      )}
      <div className="vehicle-action-buttons">
        <Button type="button" variant="ghost" onClick={onDone}>
          Cancelar
        </Button>
        <Button type="submit" disabled={updatePrice.isPending}>
          {updatePrice.isPending ? "Salvando…" : "Salvar preço"}
        </Button>
      </div>
    </form>
  );
}

function ReserveForm({ vehicle, onDone }: { vehicle: InventoryVehicle; onDone: () => void }) {
  const { reserve } = useInventoryMutations();
  const customers = useAssetCustomers();
  const today = todayInSaoPaulo();
  const [counterpartyId, setCounterpartyId] = useState("");
  const [reservedUntil, setReservedUntil] = useState(addDays(today, 3));
  const [notes, setNotes] = useState("");
  const [errors, setErrors] = useState<Record<string, string>>({});

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const found = validateReservationDraft(
      { counterpartyId, reservedUntil },
      vehicle.inventoryStatus,
      today,
    );
    setErrors(found);
    if (Object.keys(found).length) return;
    reserve.mutate(
      { assetId: vehicle.id, input: { counterpartyId, reservedUntil, notes } },
      {
        onSuccess: () => {
          toast.success("Veículo reservado.");
          onDone();
        },
        onError: (error) => setErrors({ form: errorMessage(error) }),
      },
    );
  };

  return (
    <form className="vehicle-action-form" onSubmit={submit} noValidate>
      <div className="vehicle-action-grid">
        <Field label="Cliente" error={errors.counterpartyId}>
          <select
            value={counterpartyId}
            onChange={(event) => setCounterpartyId(event.target.value)}
            required
          >
            <option value="">{customers.isLoading ? "Carregando…" : "Selecione"}</option>
            {(customers.data ?? []).map((customer) => (
              <option key={customer.id} value={customer.id}>
                {customer.name} — {customer.document}
              </option>
            ))}
          </select>
        </Field>
        <Field
          label="Reservado até"
          hint={`De hoje até ${MAX_RESERVATION_DAYS} dias.`}
          error={errors.reservedUntil}
        >
          <input
            type="date"
            value={reservedUntil}
            min={today}
            max={addDays(today, MAX_RESERVATION_DAYS)}
            onChange={(event) => setReservedUntil(event.target.value)}
            required
          />
        </Field>
      </div>
      <Field label="Observação">
        <textarea
          rows={2}
          maxLength={500}
          value={notes}
          onChange={(event) => setNotes(event.target.value)}
        />
      </Field>
      {(errors.form ?? errors.status) && (
        <p className="field-error" role="alert">
          {errors.form ?? errors.status}
        </p>
      )}
      <div className="vehicle-action-buttons">
        <Button type="button" variant="ghost" onClick={onDone}>
          Cancelar
        </Button>
        <Button type="submit" disabled={reserve.isPending}>
          {reserve.isPending ? "Reservando…" : "Confirmar reserva"}
        </Button>
      </div>
    </form>
  );
}

function PhotoForm({ vehicle, onDone }: { vehicle: InventoryVehicle; onDone: () => void }) {
  const { uploadPhotos } = useInventoryMutations();
  const [files, setFiles] = useState<File[]>([]);
  const [firstAsCover, setFirstAsCover] = useState(vehicle.photoCount === 0);
  const [error, setError] = useState("");
  const inputId = useId();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!files.length) {
      setError("Escolha ao menos uma foto.");
      return;
    }
    const invalid = files.map(validatePhotoFile).find(Boolean);
    if (invalid) {
      setError(invalid);
      return;
    }
    setError("");
    uploadPhotos.mutate(
      { assetId: vehicle.id, files, firstAsCover },
      {
        onSuccess: () => {
          toast.success(
            files.length === 1 ? "Foto adicionada." : `${files.length} fotos adicionadas.`,
          );
          onDone();
        },
        onError: (failure) => setError(errorMessage(failure)),
      },
    );
  };

  return (
    <form className="vehicle-action-form" onSubmit={submit} noValidate>
      <label className="field" htmlFor={inputId}>
        <span className="field-label">Fotos (JPG, PNG ou WebP, até 10 MB cada)</span>
        <input
          id={inputId}
          type="file"
          accept={ACCEPTED_PHOTO_TYPES.join(",")}
          multiple
          onChange={(event) => setFiles(Array.from(event.target.files ?? []))}
        />
      </label>
      <label className="vehicle-checkbox">
        <input
          type="checkbox"
          checked={firstAsCover}
          onChange={(event) => setFirstAsCover(event.target.checked)}
        />
        Usar a primeira foto como capa
      </label>
      {error && (
        <p className="field-error" role="alert">
          {error}
        </p>
      )}
      <div className="vehicle-action-buttons">
        <Button type="button" variant="ghost" onClick={onDone}>
          Cancelar
        </Button>
        <Button type="submit" disabled={uploadPhotos.isPending}>
          {uploadPhotos.isPending ? "Enviando…" : "Enviar fotos"}
        </Button>
      </div>
    </form>
  );
}

export function VehicleDetail({
  vehicle,
  onClose,
}: {
  vehicle: InventoryVehicle;
  onClose: () => void;
}) {
  const photos = useVehiclePhotos(vehicle.id);
  const { release } = useInventoryMutations();
  const [panel, setPanel] = useState<Panel>("none");
  const [confirmRelease, setConfirmRelease] = useState(false);
  const titleId = useId();
  const closeRef = useRef<HTMLButtonElement>(null);
  const status = inventoryStatusLabels[vehicle.inventoryStatus];
  const title = `${vehicle.make} ${vehicle.model} ${vehicle.modelYear}`;
  const marginNegative = (vehicle.estimatedMarginCents ?? 0n) < 0n;
  const canReserve = canTransition(vehicle.inventoryStatus, "RESERVADO");
  const canRelease =
    vehicle.inventoryStatus === "RESERVADO" && vehicle.reservationSource === "MANUAL";
  const saleAllowed = canStartSale(vehicle.inventoryStatus);

  useEffect(() => {
    closeRef.current?.focus();
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") onClose();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);

  useEffect(() => {
    setPanel("none");
    setConfirmRelease(false);
  }, [vehicle.id]);

  const doRelease = () => {
    release.mutate(
      { assetId: vehicle.id, reason: "Liberada pela tela de estoque" },
      {
        onSuccess: () => {
          toast.success("Reserva liberada.");
          setConfirmRelease(false);
        },
        onError: (error) => toast.error(errorMessage(error)),
      },
    );
  };

  return (
    <div className="vehicle-detail-backdrop" onClick={onClose}>
      <section
        className="vehicle-detail"
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        onClick={(event) => event.stopPropagation()}
      >
        <header className="vehicle-detail-header">
          <div>
            <span className="eyebrow">{vehicle.code}</span>
            <h2 id={titleId}>{title}</h2>
            <p>
              {vehicle.trim ?? vehicle.name} · {vehicle.color ?? "Cor não informada"} ·{" "}
              {formatMileage(vehicle.mileage)} · placa {vehicle.plateMasked ?? "—"}
            </p>
          </div>
          <div className="vehicle-detail-header-actions">
            <Badge tone={status.tone}>{status.label}</Badge>
            <button
              ref={closeRef}
              type="button"
              className="icon-button"
              aria-label="Fechar detalhe"
              onClick={onClose}
            >
              <X size={18} aria-hidden="true" />
            </button>
          </div>
        </header>

        <div className="vehicle-detail-body">
          <VehicleGallery photos={photos.data ?? []} loading={photos.isLoading} label={title} />

          <div className="vehicle-detail-side">
            <div className="vehicle-detail-price">
              <span>Preço anunciado</span>
              <strong>{money(vehicle.listedPriceCents)}</strong>
              {vehicle.minimumPriceCents !== null && (
                <small>Mínimo {money(vehicle.minimumPriceCents)}</small>
              )}
            </div>

            <dl className="vehicle-detail-facts">
              <div>
                <dt>Preço de compra</dt>
                <dd>{money(vehicle.purchasePriceCents)}</dd>
              </div>
              <div>
                <dt>Custos de preparação</dt>
                <dd>{money(vehicle.preparationCostCents)}</dd>
              </div>
              <div>
                <dt>Custo total</dt>
                <dd>{money(vehicle.totalCostCents)}</dd>
              </div>
              <div>
                <dt>Margem estimada</dt>
                <dd className={marginNegative ? "is-negative" : undefined}>
                  {money(vehicle.estimatedMarginCents)} (
                  {formatBasisPoints(vehicle.estimatedMarginBasisPoints)})
                </dd>
              </div>
              {vehicle.minimumMarginCents !== null && (
                <div>
                  <dt>Margem no preço mínimo</dt>
                  <dd className={vehicle.minimumMarginCents < 0n ? "is-negative" : undefined}>
                    {money(vehicle.minimumMarginCents)}
                  </dd>
                </div>
              )}
              <div>
                <dt>Entrada no estoque</dt>
                <dd>{formatDate(vehicle.stockEntryDate)}</dd>
              </div>
              <div>
                <dt>Dias em estoque</dt>
                <dd>
                  <Badge tone={stockAgeTone(vehicle.daysInStock)}>{vehicle.daysInStock} dias</Badge>
                </dd>
              </div>
            </dl>

            {vehicle.inventoryStatus === "RESERVADO" && (
              <div className="notice vehicle-reservation" role="status">
                {vehicle.reservationSource === "MANUAL" ? (
                  <>
                    <strong>Reservado para {vehicle.reservedCustomer ?? "cliente"}</strong>
                    <span>
                      Até {formatDate(vehicle.reservedUntil)}
                      {vehicle.reservationExpired ? " — reserva vencida" : ""}
                    </span>
                    {vehicle.reservationNotes && <span>{vehicle.reservationNotes}</span>}
                  </>
                ) : (
                  <span>Reservado por contrato aguardando assinatura.</span>
                )}
              </div>
            )}

            <div className="vehicle-detail-actions">
              {saleAllowed ? (
                <Link
                  className="button button-primary vehicle-sell"
                  to={saleOperationPath(vehicle.id)}
                >
                  <ShoppingCart size={16} aria-hidden="true" /> Vender
                </Link>
              ) : (
                <Button type="button" disabled title="Só veículo disponível pode ser vendido.">
                  <ShoppingCart size={16} aria-hidden="true" /> Vender
                </Button>
              )}
              <Button
                type="button"
                variant="secondary"
                disabled={vehicle.inventoryStatus === "VENDIDO"}
                onClick={() => setPanel(panel === "price" ? "none" : "price")}
              >
                <BadgeDollarSign size={16} aria-hidden="true" /> Editar preço
              </Button>
              {canRelease ? (
                <Button type="button" variant="secondary" onClick={() => setConfirmRelease(true)}>
                  <LockOpen size={16} aria-hidden="true" /> Liberar reserva
                </Button>
              ) : (
                <Button
                  type="button"
                  variant="secondary"
                  disabled={!canReserve}
                  onClick={() => setPanel(panel === "reserve" ? "none" : "reserve")}
                >
                  <Lock size={16} aria-hidden="true" /> Reservar
                </Button>
              )}
              <Button
                type="button"
                variant="secondary"
                onClick={() => setPanel(panel === "photos" ? "none" : "photos")}
              >
                <ImagePlus size={16} aria-hidden="true" /> Adicionar fotos
              </Button>
            </div>
            {!saleAllowed && vehicle.inventoryStatus === "RESERVADO" && (
              <p className="field-hint">
                Para vender, libere a reserva ou conclua o contrato pendente.
              </p>
            )}

            {confirmRelease && (
              <div className="vehicle-confirm" role="alertdialog" aria-label="Confirmar liberação">
                <span>
                  Liberar a reserva de {vehicle.reservedCustomer ?? "cliente"}? O veículo volta a
                  ficar disponível.
                </span>
                <div className="vehicle-action-buttons">
                  <Button type="button" variant="ghost" onClick={() => setConfirmRelease(false)}>
                    Manter reserva
                  </Button>
                  <Button
                    type="button"
                    variant="danger"
                    disabled={release.isPending}
                    onClick={doRelease}
                  >
                    {release.isPending ? "Liberando…" : "Liberar"}
                  </Button>
                </div>
              </div>
            )}

            {panel === "price" && <PriceForm vehicle={vehicle} onDone={() => setPanel("none")} />}
            {panel === "reserve" && (
              <ReserveForm vehicle={vehicle} onDone={() => setPanel("none")} />
            )}
            {panel === "photos" && <PhotoForm vehicle={vehicle} onDone={() => setPanel("none")} />}
          </div>
        </div>
      </section>
    </div>
  );
}
