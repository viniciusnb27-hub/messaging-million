import { useState } from "react";
import { Link2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { GlassCard } from "@/components/eva";
import { cpfDigits, formatCpf } from "@/lib/patient-document-format";
import { formatPatientPhone, patientPhoneDigits } from "@/lib/patient-phone-format";
import type { useClinicAdmin } from "@/lib/eva/clinic-admin";

type Clinic = ReturnType<typeof useClinicAdmin>;

export function ClinicDependentLinkCard({
  productId,
  mutation,
}: {
  productId?: string;
  mutation: Clinic["upsertRelationship"];
}) {
  const [responsibleClientId, setResponsibleClientId] = useState("");
  const [beneficiaryClientId, setBeneficiaryClientId] = useState("");
  const [dependentCpf, setDependentCpf] = useState("");
  const [dependentPhone, setDependentPhone] = useState("");

  return (
    <GlassCard className="space-y-3 p-5">
      <div className="flex items-center gap-2">
        <Link2 className="size-4 text-primary" />
        <h2 className="font-semibold">Titular e dependente</h2>
      </div>
      <Input
        value={responsibleClientId}
        onChange={(event) => setResponsibleClientId(event.target.value)}
        placeholder="Código do cliente titular (responsável)"
      />
      <Input
        value={beneficiaryClientId}
        onChange={(event) => setBeneficiaryClientId(event.target.value)}
        placeholder="Código do cliente dependente (beneficiário)"
      />
      <Input
        aria-label="CPF do dependente"
        inputMode="numeric"
        autoComplete="off"
        required
        value={formatCpf(dependentCpf)}
        onChange={(event) => setDependentCpf(cpfDigits(event.target.value))}
        placeholder="CPF do dependente (obrigatório)"
      />
      <Input
        aria-label="Celular do dependente"
        type="tel"
        inputMode="tel"
        autoComplete="off"
        required
        value={formatPatientPhone(dependentPhone)}
        onChange={(event) => setDependentPhone(patientPhoneDigits(event.target.value))}
        placeholder="Celular do dependente com DDD (obrigatório)"
      />
      <p className="text-xs text-muted-foreground">
        Se for menor sem celular, use o celular do titular.
      </p>
      <Button
        className="w-full"
        disabled={
          !productId ||
          !responsibleClientId ||
          !beneficiaryClientId ||
          !dependentCpf ||
          !dependentPhone ||
          mutation.isPending
        }
        onClick={() =>
          productId &&
          mutation.mutate(
            {
              productId,
              responsibleClientId,
              beneficiaryClientId,
              relationshipType: "DEPENDENT",
              dependentCpf,
              dependentPhone,
            },
            {
              onSuccess: () => {
                setDependentCpf("");
                setDependentPhone("");
              },
            },
          )
        }
      >
        Salvar dependente
      </Button>
    </GlassCard>
  );
}
