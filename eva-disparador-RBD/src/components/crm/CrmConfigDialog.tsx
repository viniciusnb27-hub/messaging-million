import { useEffect, useState } from "react";
import { ChevronDown, ChevronUp, GripVertical, Pencil, Plus, Trash2, Users } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { toast } from "sonner";
import type { Pipeline, PipelineSeller, Seller, Stage } from "./types";

type Props = {
  open: boolean;
  pipelines: Pipeline[];
  selectedId: string;
  stages: Stage[];
  memberships: PipelineSeller[];
  onOpenChange: (open: boolean) => void;
  onRefresh: (preferredId?: string) => Promise<void>;
};
const colors = ["slate", "blue", "mint", "amber", "red"];

export function CrmConfigDialog({
  open,
  pipelines,
  selectedId,
  stages,
  memberships,
  onOpenChange,
  onRefresh,
}: Props) {
  const [pipelineId, setPipelineId] = useState(selectedId);
  const [pipelineName, setPipelineName] = useState("");
  const [newStage, setNewStage] = useState("");
  const [newColor, setNewColor] = useState("slate");
  const [sellers, setSellers] = useState<Seller[]>([]);
  const [deletePipeline, setDeletePipeline] = useState(false);

  const pipeline = pipelines.find((item) => item.id === pipelineId);
  const pipelineStages = stages
    .filter((item) => item.pipeline_id === pipelineId)
    .sort((a, b) => a.position - b.position);
  const pipelineMembers = memberships
    .filter((item) => item.pipeline_id === pipelineId)
    .sort((a, b) => a.position - b.position);

  useEffect(() => {
    if (selectedId) setPipelineId(selectedId);
  }, [selectedId]);
  useEffect(() => {
    setPipelineName(pipeline?.name ?? "");
  }, [pipeline?.id, pipeline?.name]);
  useEffect(() => {
    if (!open) return;
    supabase.functions
      .invoke("admin-create-user", { body: { action: "list-sellers" } })
      .then(({ data }) => {
        setSellers((data?.sellers ?? []) as Seller[]);
      });
  }, [open]);

  const createPipeline = async () => {
    const {
      data: { user },
    } = await supabase.auth.getUser();
    if (!user) return;
    const { data, error } = await supabase
      .from("pipelines")
      .insert({ name: "Novo pipeline", owner_id: user.id, position: pipelines.length })
      .select()
      .single();
    if (error) return toast.error(error.message);
    const names = ["Novo", "Em contato", "Negociação", "Fechado"];
    const { error: stagesError } = await supabase.from("pipeline_stages").insert(
      names.map((name, position) => ({
        pipeline_id: data.id,
        name,
        position,
        color: colors[position + 1] ?? "slate",
      })),
    );
    if (stagesError) return toast.error(stagesError.message);
    setPipelineId(data.id);
    await onRefresh(data.id);
    toast.success("Pipeline criado com etapas padrão");
  };

  const renamePipeline = async () => {
    if (!pipeline || !pipelineName.trim()) return;
    const { error } = await supabase
      .from("pipelines")
      .update({ name: pipelineName.trim() })
      .eq("id", pipeline.id);
    if (error) return toast.error(error.message);
    await onRefresh(pipeline.id);
    toast.success("Pipeline renomeado");
  };

  const addStage = async () => {
    if (!pipeline || !newStage.trim()) return;
    const { error } = await supabase.from("pipeline_stages").insert({
      pipeline_id: pipeline.id,
      name: newStage.trim(),
      color: newColor,
      position: pipelineStages.length,
    });
    if (error) return toast.error(error.message);
    setNewStage("");
    await onRefresh(pipeline.id);
  };

  const updateStage = async (stage: Stage, patch: Partial<Pick<Stage, "name" | "color">>) => {
    const { error } = await supabase.from("pipeline_stages").update(patch).eq("id", stage.id);
    if (error) return toast.error(error.message);
    await onRefresh(pipelineId);
  };

  const moveStage = async (index: number, delta: number) => {
    const target = index + delta;
    if (target < 0 || target >= pipelineStages.length) return;
    const a = pipelineStages[index];
    const b = pipelineStages[target];
    const [{ error: aError }, { error: bError }] = await Promise.all([
      supabase.from("pipeline_stages").update({ position: b.position }).eq("id", a.id),
      supabase.from("pipeline_stages").update({ position: a.position }).eq("id", b.id),
    ]);
    if (aError || bError) return toast.error((aError ?? bError)?.message);
    await onRefresh(pipelineId);
  };

  const removeStage = async (stage: Stage) => {
    const { error } = await supabase.from("pipeline_stages").delete().eq("id", stage.id);
    if (error)
      return toast.error(
        stage.funnel_key
          ? `A etapa "${stage.name}" faz parte do funil da MobiMedical e não pode ser apagada.`
          : "Mova os leads desta etapa antes de excluí-la.",
      );
    await onRefresh(pipelineId);
  };

  const toggleSeller = async (sellerId: string, checked: boolean) => {
    const current = pipelineMembers.find((item) => item.seller_id === sellerId);
    const result = checked
      ? await supabase.from("pipeline_sellers").insert({
          pipeline_id: pipelineId,
          seller_id: sellerId,
          position: pipelineMembers.length,
        })
      : await supabase
          .from("pipeline_sellers")
          .delete()
          .eq("pipeline_id", pipelineId)
          .eq("seller_id", sellerId);
    if (result.error)
      return toast.error(
        current ? "Reatribua os leads antes de remover o vendedor." : result.error.message,
      );
    await onRefresh(pipelineId);
  };

  const moveSeller = async (index: number, delta: number) => {
    const target = index + delta;
    if (target < 0 || target >= pipelineMembers.length) return;
    const a = pipelineMembers[index];
    const b = pipelineMembers[target];
    await Promise.all([
      supabase
        .from("pipeline_sellers")
        .update({ position: b.position })
        .eq("pipeline_id", pipelineId)
        .eq("seller_id", a.seller_id),
      supabase
        .from("pipeline_sellers")
        .update({ position: a.position })
        .eq("pipeline_id", pipelineId)
        .eq("seller_id", b.seller_id),
    ]);
    await onRefresh(pipelineId);
  };

  const confirmDeletePipeline = async () => {
    const { error } = await supabase.from("pipelines").delete().eq("id", pipelineId);
    if (error) return toast.error(error.message);
    setDeletePipeline(false);
    setPipelineId("");
    await onRefresh();
  };

  return (
    <>
      <Dialog open={open} onOpenChange={onOpenChange}>
        <DialogContent className="max-h-[90vh] overflow-y-auto sm:max-w-3xl">
          <DialogHeader>
            <DialogTitle>Configurar CRM</DialogTitle>
            <DialogDescription>
              Gerencie pipelines, colunas e a ordem do rodízio de vendedores.
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-col gap-3 sm:flex-row">
            <Select value={pipelineId} onValueChange={setPipelineId}>
              <SelectTrigger className="flex-1" aria-label="Pipeline">
                <SelectValue placeholder="Selecione um pipeline" />
              </SelectTrigger>
              <SelectContent>
                {pipelines.map((item) => (
                  <SelectItem key={item.id} value={item.id}>
                    {item.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            <Button variant="outline" onClick={createPipeline}>
              <Plus className="mr-2 h-4 w-4" />
              Novo pipeline
            </Button>
          </div>
          {!pipeline ? (
            <div className="rounded-md border border-dashed p-10 text-center text-sm text-muted-foreground">
              Crie um pipeline para começar.
            </div>
          ) : (
            <Tabs defaultValue="stages">
              <TabsList className="grid w-full grid-cols-3">
                <TabsTrigger value="pipeline">Pipeline</TabsTrigger>
                <TabsTrigger value="stages">Etapas</TabsTrigger>
                <TabsTrigger value="sellers">Vendedores</TabsTrigger>
              </TabsList>
              <TabsContent value="pipeline" className="space-y-4 pt-3">
                <div className="space-y-2">
                  <Label>Nome do pipeline</Label>
                  <div className="flex gap-2">
                    <Input value={pipelineName} onChange={(e) => setPipelineName(e.target.value)} />
                    <Button onClick={renamePipeline}>
                      <Pencil className="mr-2 h-4 w-4" />
                      Salvar
                    </Button>
                  </div>
                </div>
                <Button variant="destructive" onClick={() => setDeletePipeline(true)}>
                  <Trash2 className="mr-2 h-4 w-4" />
                  Excluir pipeline
                </Button>
              </TabsContent>
              <TabsContent value="stages" className="space-y-4 pt-3">
                <div className="flex gap-2">
                  <Input
                    value={newStage}
                    onChange={(e) => setNewStage(e.target.value)}
                    placeholder="Nome da nova etapa"
                  />
                  <Select value={newColor} onValueChange={setNewColor}>
                    <SelectTrigger className="w-32">
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      {colors.map((color) => (
                        <SelectItem key={color} value={color}>
                          {color}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                  <Button onClick={addStage}>
                    <Plus className="h-4 w-4" />
                  </Button>
                </div>
                <div className="space-y-2">
                  {pipelineStages.map((stage, index) => (
                    <div key={stage.id} className="flex items-center gap-2 rounded-md border p-2">
                      <GripVertical className="h-4 w-4 text-muted-foreground" />
                      <Input
                        defaultValue={stage.name}
                        onBlur={(e) =>
                          e.target.value.trim() &&
                          e.target.value !== stage.name &&
                          updateStage(stage, { name: e.target.value.trim() })
                        }
                      />
                      <Select
                        value={stage.color}
                        onValueChange={(color) => updateStage(stage, { color })}
                      >
                        <SelectTrigger className="w-28">
                          <SelectValue />
                        </SelectTrigger>
                        <SelectContent>
                          {colors.map((color) => (
                            <SelectItem key={color} value={color}>
                              {color}
                            </SelectItem>
                          ))}
                        </SelectContent>
                      </Select>
                      <Button
                        variant="ghost"
                        size="icon"
                        onClick={() => moveStage(index, -1)}
                        disabled={index === 0}
                      >
                        <ChevronUp className="h-4 w-4" />
                      </Button>
                      <Button
                        variant="ghost"
                        size="icon"
                        onClick={() => moveStage(index, 1)}
                        disabled={index === pipelineStages.length - 1}
                      >
                        <ChevronDown className="h-4 w-4" />
                      </Button>
                      <Button
                        variant="ghost"
                        size="icon"
                        className="text-destructive"
                        onClick={() => removeStage(stage)}
                      >
                        <Trash2 className="h-4 w-4" />
                      </Button>
                    </div>
                  ))}
                </div>
              </TabsContent>
              <TabsContent value="sellers" className="space-y-3 pt-3">
                <p className="text-sm text-muted-foreground">
                  Marque os vendedores e use as setas para definir a ordem do round-robin.
                </p>
                {sellers.length === 0 ? (
                  <div className="rounded-md border border-dashed p-6 text-center text-sm text-muted-foreground">
                    Nenhum vendedor ativo cadastrado.
                  </div>
                ) : (
                  sellers.map((seller) => {
                    const index = pipelineMembers.findIndex((item) => item.seller_id === seller.id);
                    const checked = index >= 0;
                    return (
                      <div
                        key={seller.id}
                        className="flex items-center gap-3 rounded-md border p-3"
                      >
                        <Checkbox
                          checked={checked}
                          onCheckedChange={(value) => toggleSeller(seller.id, value === true)}
                        />
                        <Users className="h-4 w-4 text-muted-foreground" />
                        <div className="min-w-0 flex-1">
                          <p className="truncate text-sm font-medium">
                            {seller.name || seller.email}
                          </p>
                          <p className="truncate text-xs text-muted-foreground">{seller.email}</p>
                        </div>
                        {checked && (
                          <>
                            <span className="text-xs font-semibold text-muted-foreground">
                              #{index + 1}
                            </span>
                            <Button
                              variant="ghost"
                              size="icon"
                              onClick={() => moveSeller(index, -1)}
                              disabled={index === 0}
                            >
                              <ChevronUp className="h-4 w-4" />
                            </Button>
                            <Button
                              variant="ghost"
                              size="icon"
                              onClick={() => moveSeller(index, 1)}
                              disabled={index === pipelineMembers.length - 1}
                            >
                              <ChevronDown className="h-4 w-4" />
                            </Button>
                          </>
                        )}
                      </div>
                    );
                  })
                )}
              </TabsContent>
            </Tabs>
          )}
          <DialogFooter>
            <Button variant="outline" onClick={() => onOpenChange(false)}>
              Concluir
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
      <AlertDialog open={deletePipeline} onOpenChange={setDeletePipeline}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Excluir “{pipeline?.name}”?</AlertDialogTitle>
            <AlertDialogDescription>
              Todos os leads e configurações deste pipeline serão excluídos permanentemente.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancelar</AlertDialogCancel>
            <AlertDialogAction
              onClick={confirmDeletePipeline}
              className="bg-destructive text-destructive-foreground hover:bg-destructive/90"
            >
              Excluir pipeline
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}
