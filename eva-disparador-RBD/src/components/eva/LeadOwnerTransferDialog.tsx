import { useState } from "react";
import { ArrowRightLeft } from "lucide-react";
import { useQueryClient } from "@tanstack/react-query";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Textarea } from "@/components/ui/textarea";
import { useRevendaManagement } from "@/lib/eva/revenda-client";
import { transferLeadOwner, type LeadAttribution } from "@/lib/eva/lead-ownership";

/**
 * Repasse do lead pela Diretoria: Eva ou revenda. O banco confere quem pode, grava quem
 * passou, quando e o motivo, e mantém o vendedor do lead coerente com o novo dono.
 */
export function LeadOwnerTransferDialog({
  empresaId,
  leadId,
  leadName,
  attribution,
}: {
  empresaId: string | null | undefined;
  leadId: string;
  leadName: string;
  attribution: LeadAttribution | null;
}) {
  const [open, setOpen] = useState(false);
  const [toOwner, setToOwner] = useState("");
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const queryClient = useQueryClient();
  const revendas = useRevendaManagement(open ? empresaId : null);
  const options = [
    { value: "EVA_INTERNO", label: "Eva (interno, sem comissão)" },
    ...(revendas.data?.revendas ?? [])
      .filter((revenda) => revenda.active)
      .map((revenda) => ({ value: `REVENDA:${revenda.id}`, label: `Revenda: ${revenda.name}` })),
  ].filter((option) => option.value !== attribution?.owner);

  async function submit() {
    setError(null);
    setSaving(true);
    try {
      await transferLeadOwner(leadId, toOwner, reason.trim());
      await queryClient.invalidateQueries({ queryKey: ["eva-lead-portfolio"] });
      await queryClient.invalidateQueries({ queryKey: ["crm-lead-attribution"] });
      setOpen(false);
      setToOwner("");
      setReason("");
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Não foi possível trocar o dono do lead.");
    } finally {
      setSaving(false);
    }
  }

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm" variant="ghost" className="w-full sm:w-auto">
          <ArrowRightLeft className="mr-2 size-4" aria-hidden="true" />
          Trocar dono
        </Button>
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Trocar dono de {leadName}</DialogTitle>
          <DialogDescription>
            O repasse fica registrado com quem passou, quando e o motivo. Lead da Eva não gera
            comissão; lead de revenda paga 30% de (recebido − imposto − custo LSX).
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor={`lead-owner-${leadId}`}>Novo dono</Label>
            <Select value={toOwner} onValueChange={setToOwner}>
              <SelectTrigger id={`lead-owner-${leadId}`} aria-label="Escolher novo dono do contato">
                <SelectValue
                  placeholder={revendas.isLoading ? "Carregando revendas…" : "Escolha o novo dono"}
                />
              </SelectTrigger>
              <SelectContent>
                {options.map((option) => (
                  <SelectItem key={option.value} value={option.value}>
                    {option.label}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div className="space-y-2">
            <Label htmlFor={`lead-owner-reason-${leadId}`}>Motivo</Label>
            <Textarea
              id={`lead-owner-reason-${leadId}`}
              value={reason}
              onChange={(event) => setReason(event.target.value)}
              placeholder="Ex.: cliente da região da revenda"
              maxLength={500}
            />
          </div>
          {error ? (
            <p role="alert" className="text-sm text-destructive">
              {error}
            </p>
          ) : null}
        </div>
        <DialogFooter>
          <Button
            onClick={() => void submit()}
            disabled={saving || !toOwner || reason.trim().length < 3}
          >
            {saving ? "Salvando…" : "Confirmar repasse"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
