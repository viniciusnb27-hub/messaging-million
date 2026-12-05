import { useCallback, useEffect, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Switch } from "@/components/ui/switch";
import { Badge } from "@/components/ui/badge";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { toast } from "sonner";
import {
  Loader2,
  Plus,
  Trash2,
  ListChecks,
  CheckCircle2,
  Repeat,
  Phone,
  MessageCircle,
  Mail,
  CalendarClock,
  ClipboardCheck,
  type LucideIcon,
} from "lucide-react";

const ICON_OPTIONS: { key: string; label: string; cmp: LucideIcon }[] = [
  { key: "CheckCircle2", label: "Check", cmp: CheckCircle2 },
  { key: "Repeat", label: "Follow-up", cmp: Repeat },
  { key: "Phone", label: "Telefone", cmp: Phone },
  { key: "MessageCircle", label: "WhatsApp", cmp: MessageCircle },
  { key: "Mail", label: "E-mail", cmp: Mail },
  { key: "CalendarClock", label: "Agendar", cmp: CalendarClock },
  { key: "ClipboardCheck", label: "Registrar", cmp: ClipboardCheck },
  { key: "ListChecks", label: "Lista", cmp: ListChecks },
];

function IconByKey({ name, className }: { name: string; className?: string }) {
  const Cmp = ICON_OPTIONS.find((i) => i.key === name)?.cmp ?? CheckCircle2;
  return <Cmp className={className} />;
}

type Template = {
  id: string;
  title: string;
  icon: string;
  position: number;
  is_active: boolean;
};

type Props = {
  open: boolean;
  onOpenChange: (v: boolean) => void;
};

export function ActivityTemplatesDialog({ open, onOpenChange }: Props) {
  const [items, setItems] = useState<Template[]>([]);
  const [loading, setLoading] = useState(true);
  const [newTitle, setNewTitle] = useState("");
  const [newIcon, setNewIcon] = useState("CheckCircle2");
  const [creating, setCreating] = useState(false);

  const load = useCallback(async () => {
    setLoading(true);
    const { data, error } = await supabase.from("activity_templates").select("*").order("position");
    if (error) toast.error(error.message);
    setItems((data as Template[]) ?? []);
    setLoading(false);
  }, []);

  useEffect(() => {
    if (open) load();
  }, [open, load]);

  const create = async () => {
    if (!newTitle.trim()) return;
    setCreating(true);
    const maxPos = items.reduce((m, t) => Math.max(m, t.position), 0);
    const { error } = await supabase.from("activity_templates").insert({
      title: newTitle.trim(),
      icon: newIcon,
      position: maxPos + 10,
    });
    setCreating(false);
    if (error) return toast.error(error.message);
    setNewTitle("");
    load();
  };

  const toggleActive = async (t: Template) => {
    const next = !t.is_active;
    setItems((prev) => prev.map((i) => (i.id === t.id ? { ...i, is_active: next } : i)));
    const { error } = await supabase
      .from("activity_templates")
      .update({ is_active: next })
      .eq("id", t.id);
    if (error) {
      toast.error(error.message);
      load();
    }
  };

  const rename = async (t: Template, title: string) => {
    setItems((prev) => prev.map((i) => (i.id === t.id ? { ...i, title } : i)));
    await supabase.from("activity_templates").update({ title }).eq("id", t.id);
  };

  const remove = async (t: Template) => {
    if (!confirm(`Excluir "${t.title}"? Tarefas já criadas em leads permanecerão.`)) return;
    const { error } = await supabase.from("activity_templates").delete().eq("id", t.id);
    if (error) return toast.error(error.message);
    setItems((prev) => prev.filter((i) => i.id !== t.id));
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-w-2xl">
        <DialogHeader>
          <DialogTitle>Gestão de Atividades</DialogTitle>
          <DialogDescription>
            Catálogo global de tarefas padrão que aparecem em cada lead do CRM. Somente Super Admin.
          </DialogDescription>
        </DialogHeader>

        {loading ? (
          <div className="flex items-center justify-center py-10 text-sm text-muted-foreground">
            <Loader2 className="mr-2 h-4 w-4 animate-spin" />
            Carregando…
          </div>
        ) : (
          <div className="space-y-4">
            <ul className="space-y-2 max-h-[45vh] overflow-y-auto pr-1">
              {items.map((t) => (
                <li key={t.id} className="flex items-center gap-2 rounded-lg border p-2">
                  <div className="flex h-9 w-9 shrink-0 items-center justify-center rounded-md bg-primary/10 text-primary">
                    <IconByKey name={t.icon} className="h-4 w-4" />
                  </div>
                  <Input
                    defaultValue={t.title}
                    onBlur={(e) => {
                      const v = e.target.value.trim();
                      if (v && v !== t.title) rename(t, v);
                    }}
                    className="h-8 flex-1 text-sm"
                  />
                  <Badge variant={t.is_active ? "secondary" : "outline"} className="text-[10px]">
                    {t.is_active ? "Ativa" : "Inativa"}
                  </Badge>
                  <Switch checked={t.is_active} onCheckedChange={() => toggleActive(t)} />
                  <Button
                    variant="ghost"
                    size="icon"
                    className="h-8 w-8 text-muted-foreground hover:text-destructive"
                    onClick={() => remove(t)}
                  >
                    <Trash2 className="h-3.5 w-3.5" />
                  </Button>
                </li>
              ))}
              {items.length === 0 && (
                <li className="rounded-md border border-dashed p-6 text-center text-sm text-muted-foreground">
                  Nenhuma atividade no catálogo.
                </li>
              )}
            </ul>

            <div className="rounded-lg border border-dashed p-3">
              <p className="mb-2 text-xs font-medium uppercase tracking-wider text-muted-foreground">
                Nova atividade padrão
              </p>
              <div className="flex flex-wrap items-end gap-2">
                <div className="flex-1 min-w-[180px] space-y-1">
                  <Label className="text-xs">Título</Label>
                  <Input
                    placeholder="Ex.: Enviar contrato"
                    value={newTitle}
                    onChange={(e) => setNewTitle(e.target.value)}
                    onKeyDown={(e) => {
                      if (e.key === "Enter") {
                        e.preventDefault();
                        create();
                      }
                    }}
                  />
                </div>
                <div className="w-40 space-y-1">
                  <Label className="text-xs">Ícone</Label>
                  <Select value={newIcon} onValueChange={setNewIcon}>
                    <SelectTrigger>
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      {ICON_OPTIONS.map((opt) => (
                        <SelectItem key={opt.key} value={opt.key}>
                          <div className="flex items-center gap-2">
                            <opt.cmp className="h-3.5 w-3.5" />
                            {opt.label}
                          </div>
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
                <Button onClick={create} disabled={!newTitle.trim() || creating}>
                  {creating ? (
                    <Loader2 className="mr-1 h-4 w-4 animate-spin" />
                  ) : (
                    <Plus className="mr-1 h-4 w-4" />
                  )}
                  Adicionar
                </Button>
              </div>
              <p className="mt-2 text-[11px] text-muted-foreground">
                Novas atividades ativas serão criadas automaticamente nos leads a partir do próximo
                acesso à aba Tarefas.
              </p>
            </div>
          </div>
        )}
      </DialogContent>
    </Dialog>
  );
}
