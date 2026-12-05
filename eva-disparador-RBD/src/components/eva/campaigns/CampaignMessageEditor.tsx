import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { Pencil, Plus, Trash2 } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { campaignLaunchQueryKey } from "@/lib/eva/campaign-launch-client";
import { saveAgentMessages } from "@/lib/eva/campaigns/campaign-actions-client";
import {
  MAX_MESSAGE_LENGTH,
  MAX_VARIATIONS,
  agentMessagesIssue,
  cleanVariations,
  variationLetter,
} from "@/lib/eva/campaigns/campaign-wizard";
import { describeError } from "@/lib/eva/conversation-errors";

/**
 * Edita, no painel Aprovar e disparar, as variações da mensagem de prospecção do agente.
 * Salva em agent_config (vale para as próximas mensagens desse agente) e confere a prévia de novo.
 */
export function CampaignMessageEditor({
  campaignId,
  agentId,
  messages,
}: {
  campaignId: string;
  agentId: string;
  messages: string[];
}) {
  const queryClient = useQueryClient();
  const [open, setOpen] = useState(false);
  const [draft, setDraft] = useState<string[]>([]);

  const save = useMutation({
    mutationFn: () => saveAgentMessages(agentId, cleanVariations(draft)),
    onSuccess: () => {
      toast.success("Mensagem salva. Vale para os próximos envios deste agente.");
      setOpen(false);
      void queryClient.invalidateQueries({ queryKey: campaignLaunchQueryKey(campaignId) });
      void queryClient.invalidateQueries({ queryKey: ["eva", "campaign-product-agents"] });
    },
    onError: (error) => toast.error(describeError(error, "Não foi possível salvar a mensagem.")),
  });

  if (!open) {
    return (
      <Button
        type="button"
        variant="outline"
        size="sm"
        className="mt-2"
        onClick={() => {
          setDraft(messages.length ? messages.slice(0, MAX_VARIATIONS) : [""]);
          setOpen(true);
        }}
      >
        <Pencil className="mr-1 h-3.5 w-3.5" /> Editar mensagem
      </Button>
    );
  }

  const issue = agentMessagesIssue(draft);
  const update = (index: number, value: string) =>
    setDraft((current) => current.map((item, i) => (i === index ? value : item)));

  return (
    <div className="mt-3 space-y-3">
      {draft.map((value, index) => (
        <div key={index} className="space-y-1">
          <div className="flex items-center justify-between">
            <Label htmlFor={`launch-message-${index}`}>
              {draft.length > 1 ? `Versão ${variationLetter(index)}` : "Mensagem"}
            </Label>
            {draft.length > 1 ? (
              <Button
                type="button"
                variant="ghost"
                size="sm"
                aria-label={`Remover versão ${variationLetter(index)}`}
                onClick={() => setDraft((current) => current.filter((_, i) => i !== index))}
              >
                <Trash2 className="h-3.5 w-3.5" />
              </Button>
            ) : null}
          </div>
          <Textarea
            id={`launch-message-${index}`}
            value={value}
            rows={6}
            maxLength={MAX_MESSAGE_LENGTH}
            onChange={(event) => update(index, event.target.value)}
          />
        </div>
      ))}
      <p className="text-xs text-muted-foreground">
        Use {"{{nome_contato}}"}, {"{{nome_agente}}"} e {"{{empresa}}"}. Mantenha o “responda SAIR”.
      </p>
      {issue ? <p className="text-xs text-destructive">{issue}</p> : null}
      <div className="flex flex-wrap gap-2">
        {draft.length < MAX_VARIATIONS ? (
          <Button
            type="button"
            variant="outline"
            size="sm"
            onClick={() => setDraft((current) => [...current, ""])}
          >
            <Plus className="mr-1 h-3.5 w-3.5" /> Versão
          </Button>
        ) : null}
        <Button
          type="button"
          size="sm"
          disabled={Boolean(issue) || save.isPending}
          onClick={() => save.mutate()}
        >
          {save.isPending ? "Salvando…" : "Salvar mensagem"}
        </Button>
        <Button
          type="button"
          variant="ghost"
          size="sm"
          disabled={save.isPending}
          onClick={() => setOpen(false)}
        >
          Cancelar
        </Button>
      </div>
    </div>
  );
}
