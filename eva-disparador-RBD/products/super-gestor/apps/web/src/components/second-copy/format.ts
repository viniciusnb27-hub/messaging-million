import { formatBRL } from "@yatta/domain";

/** Converte centavos (string ou número inteiros) em bigint. Valor inválido vira `undefined`. */
export function parseCents(value: unknown): bigint | undefined {
  if (typeof value === "bigint") return value;
  if (typeof value === "number" && Number.isInteger(value)) return BigInt(value);
  if (typeof value === "string" && /^-?\d+$/.test(value.trim())) return BigInt(value.trim());
  return undefined;
}

export function formatCents(value: bigint): string {
  // formatBRL usa espaço comum entre "R$" e o número; mantemos assim.
  return formatBRL(value);
}

/** "2026-10-20" -> "20/10/2026". Não passa por Date para não sofrer com fuso. */
export function formatDateBR(value: string | undefined): string {
  if (!value) return "";
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  if (!match) return value;
  return `${match[3]}/${match[2]}/${match[1]}`;
}

/** Aceita ISO ("2026-10-20T23:59:59-03:00") e o formato do Asaas ("2026-10-20 23:59:59"). */
export function parseDateTime(value: string | undefined): Date | undefined {
  if (!value) return undefined;
  const normalized = /^\d{4}-\d{2}-\d{2} \d/.test(value) ? value.replace(" ", "T") : value;
  const date = new Date(normalized);
  return Number.isNaN(date.getTime()) ? undefined : date;
}

/** "20/10/2026 às 23:59" no horário local de quem está vendo. */
export function formatDateTimeBR(value: string | undefined): string {
  const date = parseDateTime(value);
  if (!date) return "";
  const pad = (part: number) => String(part).padStart(2, "0");
  return `${pad(date.getDate())}/${pad(date.getMonth() + 1)}/${date.getFullYear()} às ${pad(
    date.getHours(),
  )}:${pad(date.getMinutes())}`;
}

const PLATE_PATTERN = /\b([A-Z]{3})-?(\d[A-Z0-9]\d{2})\b/i;

/** Placa mascarada: mostra as três letras e os dois últimos caracteres. "RTA4F21" -> "RTA-**21". */
export function maskPlate(plate: string): string {
  const compact = plate.replace(/[\s-]/g, "").toUpperCase();
  if (/[*•]/.test(compact)) return plate.toUpperCase();
  if (compact.length < 5) return "***";
  return `${compact.slice(0, 3)}-**${compact.slice(-2)}`;
}

/**
 * Modelo e placa mascarada para a lista. Usa os campos próprios quando vierem;
 * caso contrário procura uma placa dentro do nome do bem e mascara.
 */
export function describeVehicle(input: {
  assetName: string;
  vehicleModel?: string;
  vehiclePlate?: string;
}): { model: string; plate?: string } {
  if (input.vehicleModel || input.vehiclePlate) {
    return {
      model: (input.vehicleModel ?? input.assetName).trim(),
      ...(input.vehiclePlate ? { plate: maskPlate(input.vehiclePlate) } : {}),
    };
  }
  const match = PLATE_PATTERN.exec(input.assetName);
  if (!match) return { model: input.assetName.trim() };
  const model = input.assetName
    .replace(match[0], "")
    .replace(/[\s·•|,–—-]+$/u, "")
    .replace(/^[\s·•|,–—-]+/u, "")
    .replace(/\s*[(][\s)]*$/, "")
    .trim();
  return { model: model || "Veículo", plate: maskPlate(match[0]) };
}

const AGREEMENT_LABELS: Record<string, string> = {
  VEHICLE_SALE: "Compra parcelada",
  VEHICLE_RENTAL: "Locação de veículo",
  VEHICLE_RENT: "Locação de veículo",
  PROPERTY_LEASE: "Aluguel de imóvel",
  PROPERTY_RENT: "Aluguel de imóvel",
  STANDALONE_CHARGE: "Cobrança avulsa",
  FUNERAL_PLAN: "Plano",
};

export function agreementLabel(type: string): string {
  return AGREEMENT_LABELS[type] ?? "Contrato";
}

export function isVehicleAgreement(type: string): boolean {
  return type.startsWith("VEHICLE");
}

export type DueSituation = { tone: "late" | "today" | "ok"; label: string };

export function dueSituation(input: { daysLate: number; daysUntilDue?: number }): DueSituation {
  if (input.daysLate > 0) {
    return {
      tone: "late",
      label: input.daysLate === 1 ? "Vencida há 1 dia" : `Vencida há ${input.daysLate} dias`,
    };
  }
  if (input.daysUntilDue === 0) return { tone: "today", label: "Vence hoje" };
  return { tone: "ok", label: "Em dia" };
}

/** Só deixa passar links https (e http em localhost) para evitar `javascript:` e afins. */
export function safeExternalUrl(value: string | undefined): string | undefined {
  if (!value) return undefined;
  try {
    const url = new URL(value);
    if (url.protocol === "https:") return url.toString();
    if (url.protocol === "http:" && ["localhost", "127.0.0.1"].includes(url.hostname)) {
      return url.toString();
    }
  } catch {
    return undefined;
  }
  return undefined;
}

/** Monta o `src` da imagem do QR a partir do base64 PNG (ou de um data URL de imagem). */
export function pixImageSrc(encodedImage: string | undefined): string | undefined {
  if (!encodedImage) return undefined;
  const trimmed = encodedImage.trim();
  if (/^data:image\/(png|jpeg|gif|webp);base64,[A-Za-z0-9+/=\s]+$/.test(trimmed)) return trimmed;
  if (/^[A-Za-z0-9+/=\s]+$/.test(trimmed))
    return `data:image/png;base64,${trimmed.replace(/\s/g, "")}`;
  return undefined;
}
