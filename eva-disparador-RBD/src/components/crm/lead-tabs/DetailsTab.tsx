import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import type { Lead, Stage } from "../types";
import { LeadOrigin } from "./LeadOrigin";

type Props = {
  draft: Lead;
  stages: Stage[];
  onChange: (next: Lead) => void;
};

export function DetailsTab({ draft, stages, onChange }: Props) {
  return (
    <section className="grid gap-4 sm:grid-cols-2">
      {draft.id && draft.empresa_id ? (
        <LeadOrigin empresaId={draft.empresa_id} leadId={draft.id} />
      ) : null}
      <div className="space-y-2">
        <Label htmlFor="lead-name">Nome</Label>
        <Input
          id="lead-name"
          value={draft.contact_name}
          onChange={(e) => onChange({ ...draft, contact_name: e.target.value })}
        />
      </div>
      <div className="space-y-2">
        <Label>Etapa</Label>
        <Select
          value={draft.stage_id}
          onValueChange={(stage_id) => onChange({ ...draft, stage_id })}
        >
          <SelectTrigger>
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            {stages.map((stage) => (
              <SelectItem key={stage.id} value={stage.id}>
                {stage.name}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      </div>
      <div className="space-y-2">
        <Label htmlFor="lead-phone">Telefone</Label>
        <Input
          id="lead-phone"
          inputMode="tel"
          value={draft.contact_number ?? ""}
          onChange={(e) => onChange({ ...draft, contact_number: e.target.value })}
          placeholder="(11) 99999-9999"
        />
      </div>
      <div className="space-y-2">
        <Label htmlFor="lead-email">E-mail</Label>
        <Input
          id="lead-email"
          type="email"
          value={draft.primary_email ?? ""}
          onChange={(e) => onChange({ ...draft, primary_email: e.target.value || null })}
          placeholder="contato@empresa.com"
        />
      </div>
      <div className="space-y-2">
        <Label>Status</Label>
        <Select
          value={draft.lifecycle_status}
          onValueChange={(lifecycle_status) =>
            onChange({
              ...draft,
              lifecycle_status: lifecycle_status as Lead["lifecycle_status"],
            })
          }
        >
          <SelectTrigger>
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            <SelectItem value="active">Ativo</SelectItem>
            <SelectItem value="qualified">Qualificado</SelectItem>
            <SelectItem value="converted">Convertido</SelectItem>
            <SelectItem value="lost">Perdido</SelectItem>
            <SelectItem value="archived">Arquivado</SelectItem>
          </SelectContent>
        </Select>
      </div>
      <div className="space-y-2">
        <Label htmlFor="lead-value">Valor</Label>
        <Input
          id="lead-value"
          type="number"
          min="0"
          step="0.01"
          value={draft.value ?? ""}
          onChange={(e) =>
            onChange({
              ...draft,
              value: e.target.value === "" ? null : Number(e.target.value),
            })
          }
          placeholder="0,00"
        />
      </div>
      <div className="space-y-2 sm:col-span-2">
        <Label htmlFor="lead-notes">Notas</Label>
        <Textarea
          id="lead-notes"
          value={draft.notes}
          onChange={(e) => onChange({ ...draft, notes: e.target.value })}
          rows={4}
        />
      </div>
    </section>
  );
}
