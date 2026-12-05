import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { useTenantRuntime } from "../../config/TenantRuntime";
import { fetchRentalOperation, invokeRentalOperation } from "./rental-api";
import type { RentalOperationAction } from "./rental-types";

export const rentalOperationKey = (agreementId: string) => [
  "vehicle-rental-operation",
  agreementId,
];

export function useRentalOperation(agreementId: string | undefined) {
  return useQuery({
    queryKey: rentalOperationKey(agreementId ?? ""),
    queryFn: () => fetchRentalOperation(agreementId ?? ""),
    enabled: Boolean(agreementId),
  });
}

/** Mensagens do banco (em inglês, estáveis) traduzidas para a operação. */
const errorMessages: [RegExp, string][] = [
  [/permission/i, "Você não tem permissão para operar locações."],
  [/module is not enabled/i, "O módulo de locação de veículos não está habilitado."],
  [/already delivered/i, "O veículo já foi entregue nesta locação."],
  [/must be active before delivery/i, "Ative o contrato (assinatura) antes da entrega."],
  [/mileage cannot decrease/i, "A quilometragem não pode ser menor que a última leitura."],
  [
    /requires a delivered rental|only a delivered rental/i,
    "Registre a entrega do veículo primeiro.",
  ],
  [/deposit was already charged/i, "A caução já foi cobrada."],
  [/vehicle is not available/i, "O veículo escolhido não está disponível."],
  [/before the rental started/i, "A infração é anterior ao início da locação."],
  [/after the vehicle was returned/i, "A infração é posterior à devolução do veículo."],
  [/another rental/i, "Este auto de infração já está em outra locação."],
  [/fuel level/i, "Informe o combustível de 0 a 8 oitavos."],
];

export function rentalErrorMessage(error: unknown): string {
  const message = error instanceof Error ? error.message : typeof error === "string" ? error : "";
  return errorMessages.find(([pattern]) => pattern.test(message))?.[1] ?? message;
}

export function useRentalAction(agreementId: string) {
  const { tenant } = useTenantRuntime();
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (input: {
      action: RentalOperationAction;
      payload: Record<string, unknown>;
      success: string;
    }) => {
      await invokeRentalOperation(input.action, tenant.slug, { agreementId, ...input.payload });
      return input.success;
    },
    onSuccess: async (message) => {
      toast.success(message);
      await queryClient.invalidateQueries({ queryKey: rentalOperationKey(agreementId) });
      await queryClient.invalidateQueries({ queryKey: ["vehicle-rentals"] });
    },
    onError: (error) => {
      toast.error(rentalErrorMessage(error));
    },
  });
}
