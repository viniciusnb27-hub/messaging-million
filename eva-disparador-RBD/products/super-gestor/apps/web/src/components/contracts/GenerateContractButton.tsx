import { FileText } from "lucide-react";
import { useState } from "react";
import { toast } from "sonner";
import { Button } from "../ui";
import { generateVehicleContract, type VehicleContractKind } from "../../lib/vehicle-contracts";
import { openPrintWindow, printHtml } from "./print-document";

export interface GenerateContractButtonProps {
  agreementId: string;
  kind: VehicleContractKind;
  /** Texto do botão. Padrão: "Contrato". */
  label?: string;
}

const KIND_LABEL: Record<VehicleContractKind, string> = {
  VEHICLE_SALE: "contrato de compra e venda",
  VEHICLE_RENTAL: "contrato de locação",
};

/**
 * Gera o contrato (minuta) a partir do cadastro do acordo e abre a impressão
 * do navegador, onde o usuário imprime ou salva em PDF.
 */
export function GenerateContractButton({
  agreementId,
  kind,
  label = "Contrato",
}: GenerateContractButtonProps) {
  const [busy, setBusy] = useState(false);

  async function generate() {
    const target = openPrintWindow();
    setBusy(true);
    try {
      const document = await generateVehicleContract(agreementId, kind);
      printHtml(document.html, target);
    } catch (error) {
      target?.close();
      const message = error instanceof Error ? error.message : "Erro inesperado.";
      toast.error(`Não foi possível gerar o ${KIND_LABEL[kind]}.`, { description: message });
    } finally {
      setBusy(false);
    }
  }

  return (
    <Button
      variant="secondary"
      size="sm"
      disabled={busy}
      aria-busy={busy}
      aria-label={`Gerar ${KIND_LABEL[kind]} para impressão ou PDF`}
      title="Gerar minuta para imprimir ou salvar em PDF"
      onClick={() => void generate()}
    >
      <FileText size={15} aria-hidden="true" /> {busy ? "Gerando…" : label}
    </Button>
  );
}
