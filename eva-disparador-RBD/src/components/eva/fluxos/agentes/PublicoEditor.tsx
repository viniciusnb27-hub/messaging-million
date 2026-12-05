import { useState } from "react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  PORTES,
  configurePublico,
  parseCnaeInput,
  publicoToJson,
  publicosErrorText,
  type Publico,
  type PublicoPorte,
} from "@/lib/eva/publicos";

const NONE = "__nenhum__";

export type AgentChoice = { id: string; name: string };

/** Cria ou edita um público de venda (só C-level; a RPC confere de novo no banco). */
export function PublicoEditor({
  empresaId,
  publico,
  publicos,
  agents,
  onClose,
  onSaved,
}: {
  empresaId: string;
  /** null = público novo. */
  publico: Publico | null;
  publicos: Publico[];
  agents: AgentChoice[];
  onClose: () => void;
  onSaved: () => void;
}) {
  const [nome, setNome] = useState(publico?.nome ?? "");
  const [porte, setPorte] = useState<PublicoPorte>(publico?.porte ?? "qualquer");
  const [cnae, setCnae] = useState((publico?.cnaePrefixes ?? []).join(", "));
  const [parentId, setParentId] = useState(publico?.parentId ?? NONE);
  const [agentId, setAgentId] = useState(publico?.agentId ?? NONE);
  const [ativo, setAtivo] = useState(publico?.ativo ?? true);
  const [busy, setBusy] = useState(false);

  const parents = publicos.filter((p) => p.id !== publico?.id && p.papel === "venda");

  const save = async () => {
    if (!nome.trim()) {
      toast.error("Dê um nome ao público.");
      return;
    }
    setBusy(true);
    try {
      await configurePublico(
        empresaId,
        "upsert",
        publicoToJson({
          id: publico?.id,
          nome,
          papel: "venda",
          porte,
          cnaePrefixes: parseCnaeInput(cnae),
          parentId: parentId === NONE ? null : parentId,
          agentId: agentId === NONE ? null : agentId,
          ativo,
          ordem: publico?.ordem ?? 0,
        }),
        publico ? "Público editado na tela de agentes" : "Público criado na tela de agentes",
      );
      toast.success("Público salvo.");
      onSaved();
    } catch (e) {
      toast.error(publicosErrorText(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Dialog open onOpenChange={(open) => (!open && !busy ? onClose() : undefined)}>
      <DialogContent className="max-h-[90vh] overflow-y-auto sm:max-w-lg">
        <DialogHeader>
          <DialogTitle>{publico ? "Editar público" : "Novo público"}</DialogTitle>
          <DialogDescription>
            Diz qual agente atende esse tipo de lead. Sem agente próprio, o público herda do pai.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-4">
          <div className="space-y-1.5">
            <Label htmlFor="publico-nome">Nome</Label>
            <Input
              id="publico-nome"
              value={nome}
              maxLength={80}
              onChange={(e) => setNome(e.target.value)}
              placeholder="Ex.: Restaurantes MEI"
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="publico-porte">Porte</Label>
            <Select value={porte} onValueChange={(v) => setPorte(v as PublicoPorte)}>
              <SelectTrigger id="publico-porte">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {PORTES.map((p) => (
                  <SelectItem key={p.value} value={p.value}>
                    {p.label}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="publico-cnae">CNAEs (início do código)</Label>
            <Input
              id="publico-cnae"
              value={cnae}
              onChange={(e) => setCnae(e.target.value)}
              placeholder="Ex.: 5611, 5320202 (vazio = todos)"
            />
            <p className="text-xs text-muted-foreground">
              Vale o código mais longo que combinar. Só números, separados por vírgula.
            </p>
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="publico-pai">Público-pai</Label>
            <Select value={parentId} onValueChange={setParentId}>
              <SelectTrigger id="publico-pai">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value={NONE}>Nenhum (público principal)</SelectItem>
                {parents.map((p) => (
                  <SelectItem key={p.id} value={p.id}>
                    {p.nome}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="publico-agente">Agente</Label>
            <Select value={agentId} onValueChange={setAgentId}>
              <SelectTrigger id="publico-agente">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value={NONE}>Herdar do público-pai</SelectItem>
                {agents.map((a) => (
                  <SelectItem key={a.id} value={a.id}>
                    {a.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div className="flex items-center justify-between gap-3">
            <Label htmlFor="publico-ativo">Público ligado</Label>
            <Switch id="publico-ativo" checked={ativo} onCheckedChange={setAtivo} />
          </div>
        </div>
        <DialogFooter className="gap-2 sm:gap-0">
          <Button variant="outline" onClick={onClose} disabled={busy}>
            Cancelar
          </Button>
          <Button onClick={() => void save()} disabled={busy}>
            Salvar público
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
