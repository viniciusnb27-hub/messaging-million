import { useState } from "react";
import { Stethoscope } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { GlassCard } from "@/components/eva";
import type { useClinicAdmin } from "@/lib/eva/clinic-admin";

type Clinic = ReturnType<typeof useClinicAdmin>;

export function ClinicEntitlementCard({
  productId,
  mutation,
}: {
  productId?: string;
  mutation: Clinic["upsertEntitlement"];
}) {
  const [entitlementClientId, setEntitlementClientId] = useState("");
  const [entitlementType, setEntitlementType] = useState("PA_24_7");

  return (
    <GlassCard className="space-y-3 p-5">
      <div className="flex items-center gap-2">
        <Stethoscope className="size-4 text-primary" />
        <h2 className="font-semibold">Direito de consulta</h2>
      </div>
      <Input
        value={entitlementClientId}
        onChange={(event) => setEntitlementClientId(event.target.value)}
        placeholder="Código do cliente"
      />
      <Input
        value={entitlementType}
        onChange={(event) => setEntitlementType(event.target.value)}
        placeholder="Tipo de benefício"
      />
      <Button
        className="w-full"
        disabled={!productId || !entitlementClientId || !entitlementType || mutation.isPending}
        onClick={() =>
          productId &&
          mutation.mutate({
            productId,
            clientId: entitlementClientId,
            entitlementType,
          })
        }
      >
        Ativar direito
      </Button>
    </GlassCard>
  );
}
