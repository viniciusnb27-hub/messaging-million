import { useId, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import {
  STAFF_CANCEL_REASON_MAX,
  STAFF_CANCEL_REASON_MIN,
  type StaffCancelMessage,
  fetchStaffCancelAvailability,
  staffCancelMessage,
  staffCancelOpenPa,
  staffCancelReason,
} from "@/lib/eva/clinic-emergency-staff-cancel";

// "Encerrar pronto atendimento" on the client card of the CRM (20261031232910). Shown
// only to whoever has clinic.pa.cancel (the page passes `enabled`) and only while the
// server says this client has an open visit that can be ended here; otherwise the
// card renders nothing. The server checks everything again on the action.

export function ClinicEmergencyStaffCancelCard({
  empresaId,
  clientId,
  enabled,
}: {
  empresaId: string;
  clientId: string;
  enabled: boolean;
}) {
  const queryClient = useQueryClient();
  const reasonId = useId();
  const [reason, setReason] = useState("");
  const [message, setMessage] = useState<StaffCancelMessage | null>(null);
  const statusKey = ["eva-clinic-staff-cancel-status", empresaId, clientId];
  const availability = useQuery({
    queryKey: statusKey,
    enabled: Boolean(enabled && empresaId && clientId),
    retry: false,
    staleTime: 30_000,
    queryFn: () => fetchStaffCancelAvailability(empresaId, clientId),
  });
  const cancel = useMutation({
    retry: false,
    mutationFn: (text: string) => staffCancelOpenPa(empresaId, clientId, text),
    onSuccess: (result) => {
      setMessage(staffCancelMessage(result));
      setReason("");
    },
    onError: () => setMessage(staffCancelMessage("RETRY")),
    onSettled: () => {
      void queryClient.invalidateQueries({ queryKey: statusKey });
    },
  });

  const available = enabled && availability.data === true;
  if (!enabled || (!available && !message)) return null;
  const ready = staffCancelReason(reason) !== null;
  const busy = cancel.isPending;

  return (
    <GlassCard className="p-5">
      <div className="flex flex-wrap items-center gap-2">
        <h2 className="font-semibold">Pronto atendimento</h2>
        {available ? <StatusBadge tone="warning">Aberto</StatusBadge> : null}
      </div>
      {available ? (
        <>
          <p className="mt-2 text-sm text-muted-foreground">
            Este paciente tem um pronto atendimento aberto, esperando na fila. Se ele não vai mais
            entrar, você pode encerrar aqui.
          </p>
          <div className="mt-4">
            <AlertDialog>
              <AlertDialogTrigger asChild>
                <Button type="button" variant="outline" className="min-h-11" disabled={busy}>
                  {busy ? "Encerrando…" : "Encerrar pronto atendimento"}
                </Button>
              </AlertDialogTrigger>
              <AlertDialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
                <AlertDialogHeader>
                  <AlertDialogTitle>Encerrar pronto atendimento?</AlertDialogTitle>
                  <AlertDialogDescription>
                    O paciente sai da fila. Se o médico já estiver atendendo, nada é encerrado.
                  </AlertDialogDescription>
                </AlertDialogHeader>
                <div className="space-y-2">
                  <Label htmlFor={reasonId}>Motivo (obrigatório)</Label>
                  <Textarea
                    id={reasonId}
                    value={reason}
                    maxLength={STAFF_CANCEL_REASON_MAX}
                    onChange={(event) => setReason(event.target.value)}
                  />
                  <p className="text-xs text-muted-foreground">
                    De {STAFF_CANCEL_REASON_MIN} a {STAFF_CANCEL_REASON_MAX} caracteres. Não escreva
                    CPF, telefone nem dados de saúde.
                  </p>
                </div>
                <AlertDialogFooter className="gap-2">
                  <AlertDialogCancel>Cancelar</AlertDialogCancel>
                  <AlertDialogAction
                    disabled={!ready || busy}
                    className="bg-destructive text-destructive-foreground hover:bg-destructive/90"
                    onClick={() => {
                      setMessage(null);
                      cancel.mutate(reason);
                    }}
                  >
                    Encerrar pronto atendimento
                  </AlertDialogAction>
                </AlertDialogFooter>
              </AlertDialogContent>
            </AlertDialog>
          </div>
        </>
      ) : null}
      {message ? (
        <p
          role={message.tone === "alert" ? "alert" : "status"}
          className={
            message.tone === "alert"
              ? "mt-3 text-sm text-destructive"
              : "mt-3 text-sm text-muted-foreground"
          }
        >
          {message.text}
        </p>
      ) : null}
    </GlassCard>
  );
}
