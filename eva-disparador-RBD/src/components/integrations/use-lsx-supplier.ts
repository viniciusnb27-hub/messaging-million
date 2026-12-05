import { useQuery } from "@tanstack/react-query";
import { fetchLsxSupplierStatus } from "@/lib/eva/lsx-supplier";

export const lsxSupplierQueryKey = (empresaId: string | null | undefined) =>
  ["eva-lsx-supplier", empresaId] as const;

/** Leitura agregada da LSX como fornecedor (só contagens, datas e códigos fixos). */
export function useLsxSupplierStatus(empresaId: string | null | undefined) {
  return useQuery({
    queryKey: lsxSupplierQueryKey(empresaId),
    enabled: Boolean(empresaId),
    retry: false,
    staleTime: 30_000,
    queryFn: () => fetchLsxSupplierStatus(empresaId!),
  });
}

export type LsxSupplierQuery = ReturnType<typeof useLsxSupplierStatus>;
