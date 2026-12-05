import type { ReactNode } from "react";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { FLAG_CLINIC_BACKOFFICE } from "@/lib/eva/clinic-backoffice";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";

/** Flag `eva.clinic_backoffice`: desligada mostra a tela de hoje; ligada, a casca com abas. */
export function ClinicaFlagRoute({ legacy, casca }: { legacy: ReactNode; casca: ReactNode }) {
  const runtime = useEvaV11Runtime();
  if (runtime.isLoading) return <V11ReadModelLoading />;
  return <>{hasEvaV11Flag(runtime.data, FLAG_CLINIC_BACKOFFICE) ? casca : legacy}</>;
}
