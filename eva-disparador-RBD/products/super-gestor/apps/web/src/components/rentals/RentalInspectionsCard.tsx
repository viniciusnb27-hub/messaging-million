import { useState, type ChangeEvent } from "react";
import { Camera, Fuel, Gauge } from "lucide-react";
import { toast } from "sonner";
import { useQueryClient } from "@tanstack/react-query";
import { Button, Card, EmptyState } from "../ui";
import { StatusBadge } from "../StatusBadge";
import { env } from "../../lib/env";
import { useTenantRuntime } from "../../config/TenantRuntime";
import { fetchInspectionPhotoUrls, uploadInspectionPhoto } from "./rental-api";
import { dateTimeBR, fuel, km, rentalInspectionKindLabel } from "./rental-labels";
import type { RentalInspection } from "./rental-types";
import { rentalErrorMessage, rentalOperationKey } from "./use-rental-operation";

const severityLabel = { LOW: "leve", MEDIUM: "média", HIGH: "grave" } as const;
const acceptedTypes = ["image/jpeg", "image/png", "image/webp", "image/heic"];

function InspectionPhotos({
  agreementId,
  inspection,
}: {
  agreementId: string;
  inspection: RentalInspection;
}) {
  const { tenant } = useTenantRuntime();
  const queryClient = useQueryClient();
  const [urls, setUrls] = useState<Record<string, string>>({});
  const [uploading, setUploading] = useState(false);

  async function loadPhotos() {
    try {
      setUrls(await fetchInspectionPhotoUrls(tenant.slug, agreementId, inspection.id));
    } catch (error) {
      toast.error(rentalErrorMessage(error));
    }
  }

  async function onFiles(event: ChangeEvent<HTMLInputElement>) {
    const files = Array.from(event.target.files ?? []);
    event.target.value = "";
    if (!files.length) return;
    if (env.useMocks) {
      toast.info("No modo demonstração as fotos não são enviadas.");
      return;
    }
    setUploading(true);
    try {
      for (const file of files) {
        if (!acceptedTypes.includes(file.type))
          throw new Error("Envie fotos JPG, PNG, WEBP ou HEIC.");
        if (file.size > 10 * 1024 * 1024) throw new Error("Cada foto pode ter no máximo 10 MB.");
        await uploadInspectionPhoto(tenant.slug, agreementId, inspection.id, file, file.name);
      }
      toast.success("Fotos enviadas.");
      await queryClient.invalidateQueries({ queryKey: rentalOperationKey(agreementId) });
    } catch (error) {
      toast.error(rentalErrorMessage(error));
    } finally {
      setUploading(false);
    }
  }

  const uploaded = inspection.photos.filter((photo) => photo.status === "UPLOADED");
  return (
    <div className="rental-photos">
      <span className="muted-text">
        <Camera size={14} aria-hidden="true" /> {uploaded.length} foto(s)
      </span>
      {uploaded.length > 0 && Object.keys(urls).length === 0 && (
        <Button size="sm" variant="ghost" onClick={() => void loadPhotos()}>
          Ver fotos
        </Button>
      )}
      <div className="rental-photo-grid">
        {uploaded
          .filter((photo) => urls[photo.id])
          .map((photo) => (
            <a key={photo.id} href={urls[photo.id]} target="_blank" rel="noreferrer">
              <img src={urls[photo.id]} alt={photo.caption ?? "Foto da vistoria"} />
            </a>
          ))}
      </div>
      <label className="rental-upload">
        <input
          type="file"
          accept={acceptedTypes.join(",")}
          multiple
          disabled={uploading}
          onChange={(event) => void onFiles(event)}
        />
        {uploading ? "Enviando…" : "Adicionar fotos"}
      </label>
    </div>
  );
}

export function RentalInspectionsCard({
  agreementId,
  inspections,
}: {
  agreementId: string;
  inspections: RentalInspection[];
}) {
  return (
    <Card
      title="Vistorias"
      description="Entrega, trocas, vistorias periódicas e devolução, com km, combustível, avarias e fotos."
    >
      {inspections.length === 0 ? (
        <EmptyState
          title="Nenhuma vistoria registrada"
          description="Registre a vistoria de entrega quando o motorista retirar o carro."
        />
      ) : (
        <ul className="rental-inspections">
          {inspections.map((inspection) => (
            <li key={inspection.id}>
              <header>
                <StatusBadge status={rentalInspectionKindLabel(inspection.kind)} />
                <strong>{inspection.vehicle}</strong>
                <span className="muted-text">{dateTimeBR(inspection.performedAt)}</span>
              </header>
              <div className="rental-inspection-facts">
                <span>
                  <Gauge size={14} aria-hidden="true" /> {km(inspection.mileage)}
                </span>
                <span>
                  <Fuel size={14} aria-hidden="true" /> {fuel(inspection.fuelLevelEighths)}
                </span>
                <span
                  className="rental-fuel-bar"
                  role="img"
                  aria-label={`Combustível ${inspection.fuelLevelEighths} de 8`}
                >
                  <span style={{ width: `${(inspection.fuelLevelEighths / 8) * 100}%` }} />
                </span>
              </div>
              {inspection.damages.length > 0 ? (
                <ul className="rental-damages">
                  {inspection.damages.map((damage, index) => (
                    <li key={`${damage.area}-${index}`}>
                      <strong>{damage.area}</strong>: {damage.description} (
                      {severityLabel[damage.severity]})
                    </li>
                  ))}
                </ul>
              ) : (
                <p className="muted-text">Sem avarias apontadas.</p>
              )}
              {inspection.notes && <p className="muted-text">{inspection.notes}</p>}
              <InspectionPhotos agreementId={agreementId} inspection={inspection} />
            </li>
          ))}
        </ul>
      )}
    </Card>
  );
}
