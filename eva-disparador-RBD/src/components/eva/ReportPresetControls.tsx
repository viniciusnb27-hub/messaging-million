import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Bookmark } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Skeleton } from "@/components/ui/skeleton";
import type { ReportFilters } from "@/hooks/useReports";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useAuthStore } from "@/stores/authStore";
import {
  listReportPresets,
  restoreReportFilters,
  saveReportPreset,
} from "@/lib/eva/report-presets";

export function ReportPresetControls({
  filters,
  onApply,
}: {
  filters: ReportFilters;
  onApply: (filters: ReportFilters) => void;
}) {
  const [open, setOpen] = useState(false);
  const [name, setName] = useState("");
  const runtime = useEvaV11Runtime();
  const user = useAuthStore((state) => state.user);
  const empresaId = runtime.data?.empresaId;
  const queryClient = useQueryClient();
  const hasContext = Boolean(user?.id && (filters.channel === "email" || empresaId));
  const queryKey = ["report-presets", user?.id, empresaId, filters.channel];
  const presets = useQuery({
    queryKey,
    enabled: open && hasContext,
    queryFn: () => listReportPresets(filters.channel, empresaId),
    retry: false,
  });
  const save = useMutation({
    mutationFn: () => saveReportPreset(name, filters, empresaId),
    onSuccess: async () => {
      setName("");
      await queryClient.invalidateQueries({ queryKey });
      toast.success("Relatório salvo.");
    },
    onError: () => toast.error("Não foi possível salvar o relatório. Tente novamente."),
  });

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button variant="outline" size="sm" className="min-h-11">
          <Bookmark className="mr-2 h-4 w-4" aria-hidden="true" />
          Relatórios salvos
        </Button>
      </DialogTrigger>
      <DialogContent className="max-h-[85vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>Relatórios salvos</DialogTitle>
          <DialogDescription>
            Guarde os filtros atuais e use-os novamente nesta operação.
          </DialogDescription>
        </DialogHeader>
        {!hasContext ? (
          <p className="text-sm text-muted-foreground">
            Selecione uma operação para consultar e salvar relatórios.
          </p>
        ) : (
          <>
            <form
              className="space-y-3"
              onSubmit={(event) => {
                event.preventDefault();
                if (name.trim() && !save.isPending) save.mutate();
              }}
            >
              <Label htmlFor="report-preset-name">Nome do relatório</Label>
              <Input
                id="report-preset-name"
                value={name}
                onChange={(event) => setName(event.target.value)}
                maxLength={100}
                autoComplete="off"
                placeholder="Ex.: Campanhas desta semana"
              />
              <Button type="submit" className="min-h-11" disabled={!name.trim() || save.isPending}>
                {save.isPending ? "Salvando..." : "Salvar filtros atuais"}
              </Button>
            </form>
            <div className="space-y-2 border-t border-border pt-4" aria-live="polite">
              {presets.isLoading ? (
                <>
                  <Skeleton className="h-11 w-full" />
                  <Skeleton className="h-11 w-full" />
                </>
              ) : presets.isError ? (
                <div className="space-y-2">
                  <p className="text-sm text-muted-foreground">
                    Não foi possível carregar os relatórios salvos.
                  </p>
                  <Button variant="outline" className="min-h-11" onClick={() => presets.refetch()}>
                    Tentar novamente
                  </Button>
                </div>
              ) : presets.data?.length ? (
                presets.data.map((preset) => (
                  <Button
                    key={preset.id}
                    variant="outline"
                    className="h-auto min-h-11 w-full justify-start whitespace-normal text-left"
                    onClick={() => {
                      onApply(restoreReportFilters(preset));
                      setOpen(false);
                    }}
                  >
                    {preset.name}
                  </Button>
                ))
              ) : (
                <p className="text-sm text-muted-foreground">Nenhum relatório salvo neste canal.</p>
              )}
            </div>
          </>
        )}
      </DialogContent>
    </Dialog>
  );
}
