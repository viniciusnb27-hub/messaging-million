import type { ComponentType } from "react";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { Textarea } from "@/components/ui/textarea";
import {
  CONDICAO_CAMPO_LABEL,
  CONDICAO_OPERADOR_LABEL,
  FIM_RESULTADO_LABEL,
  FINANCEIRO_ACAO_LABEL,
  GATILHO_EVENTO_LABEL,
} from "@/lib/eva/fluxos/node-catalog";
import type {
  FluxoGraphNode,
  FluxoNodeConfigMap,
  FluxoNodeType,
  FluxoResumo,
} from "@/lib/eva/fluxos/types";

/**
 * PONTO DE EXTENSÃO DA W5 (editores por tipo de nó).
 *
 * A W5 registra um editor por tipo com `registerFluxoNodeEditor("agente", EditorDeAgente)`;
 * o painel lateral passa a usar esse componente no lugar do editor padrão abaixo. O editor
 * recebe o nó, a função `onChange` (grava `label`/`config` no grafo em memória) e `readOnly`
 * (celular). Para nós "SISTEMA", o editor da W5 é quem grava na configuração real (ex.: horas
 * do follow-up em `eva_followup_settings`) além do grafo.
 */
export type FluxoNodeEditorProps<T extends FluxoNodeType = FluxoNodeType> = {
  node: FluxoGraphNode<T>;
  flow: FluxoResumo | null;
  readOnly: boolean;
  onChange: (patch: { label?: string; config?: Partial<FluxoNodeConfigMap[T]> }) => void;
};

const registry = new Map<FluxoNodeType, ComponentType<FluxoNodeEditorProps>>();

export function registerFluxoNodeEditor<T extends FluxoNodeType>(
  type: T,
  Component: ComponentType<FluxoNodeEditorProps<T>>,
) {
  registry.set(type, Component as ComponentType<FluxoNodeEditorProps>);
}

export function getFluxoNodeEditor(type: FluxoNodeType): ComponentType<FluxoNodeEditorProps> {
  return registry.get(type) ?? EditorPadrao;
}

/** Só para testes: limpa os editores registrados. */
export function resetFluxoNodeEditors() {
  registry.clear();
}

/* ------------------------------------------------------------------------------------------ */
/* Editor padrão: campos simples por tipo, suficiente para a tela funcionar hoje.             */
/* ------------------------------------------------------------------------------------------ */

function Campo({ id, label, children }: { id: string; label: string; children: React.ReactNode }) {
  return (
    <div className="space-y-1.5">
      <Label htmlFor={id} className="text-xs text-muted-foreground">
        {label}
      </Label>
      {children}
    </div>
  );
}

function Opcoes<T extends string>({
  id,
  label,
  value,
  options,
  disabled,
  onChange,
}: {
  id: string;
  label: string;
  value: T;
  options: Record<T, string>;
  disabled: boolean;
  onChange: (value: T) => void;
}) {
  return (
    <Campo id={id} label={label}>
      <select
        id={id}
        value={value}
        disabled={disabled}
        onChange={(event) => onChange(event.target.value as T)}
        className="h-10 w-full rounded-xl border border-input bg-background/60 px-3 text-sm text-foreground outline-none focus-visible:ring-2 focus-visible:ring-ring disabled:opacity-60"
      >
        {(Object.keys(options) as T[]).map((key) => (
          <option key={key} value={key}>
            {options[key]}
          </option>
        ))}
      </select>
    </Campo>
  );
}

export function EditorPadrao({ node, readOnly, onChange }: FluxoNodeEditorProps) {
  const id = `no-${node.id}`;
  const set = (config: Record<string, unknown>) => onChange({ config: config as never });

  return (
    <div className="space-y-4">
      <Campo id={`${id}-label`} label="Nome do passo">
        <Input
          id={`${id}-label`}
          value={node.label}
          disabled={readOnly}
          onChange={(event) => onChange({ label: event.target.value })}
        />
      </Campo>

      {node.type === "gatilho" ? (
        <Opcoes
          id={`${id}-event`}
          label="Começa quando"
          value={(node.config as FluxoNodeConfigMap["gatilho"]).event}
          options={GATILHO_EVENTO_LABEL}
          disabled={readOnly}
          onChange={(event) => set({ event })}
        />
      ) : null}

      {node.type === "agente" ? (
        <>
          <Campo id={`${id}-agent`} label="Agente (código)">
            <Input
              id={`${id}-agent`}
              value={(node.config as FluxoNodeConfigMap["agente"]).agent_id ?? ""}
              placeholder="Escolha o agente na aba Agentes"
              disabled={readOnly}
              onChange={(event) => set({ agent_id: event.target.value || null })}
            />
          </Campo>
          <Campo id={`${id}-objetivo`} label="Objetivo da conversa">
            <Textarea
              id={`${id}-objetivo`}
              rows={3}
              value={(node.config as FluxoNodeConfigMap["agente"]).objetivo}
              disabled={readOnly}
              onChange={(event) => set({ objetivo: event.target.value })}
            />
          </Campo>
        </>
      ) : null}

      {node.type === "mensagem" ? (
        <>
          <Opcoes
            id={`${id}-canal`}
            label="Canal"
            value={(node.config as FluxoNodeConfigMap["mensagem"]).canal}
            options={{ whatsapp: "WhatsApp", email: "E-mail" }}
            disabled={readOnly}
            onChange={(canal) => set({ canal })}
          />
          <Campo id={`${id}-template`} label="Modelo pronto (opcional)">
            <Input
              id={`${id}-template`}
              value={(node.config as FluxoNodeConfigMap["mensagem"]).template_key ?? ""}
              disabled={readOnly}
              onChange={(event) => set({ template_key: event.target.value || undefined })}
            />
          </Campo>
          <Campo id={`${id}-texto`} label="Texto livre">
            <Textarea
              id={`${id}-texto`}
              rows={3}
              value={(node.config as FluxoNodeConfigMap["mensagem"]).texto ?? ""}
              disabled={readOnly}
              onChange={(event) => set({ texto: event.target.value })}
            />
          </Campo>
          <div className="flex items-center justify-between rounded-xl border border-border/60 px-3 py-2">
            <Label htmlFor={`${id}-voz`} className="text-sm">
              Enviar também em voz
            </Label>
            <Switch
              id={`${id}-voz`}
              checked={(node.config as FluxoNodeConfigMap["mensagem"]).voz}
              disabled={readOnly}
              onCheckedChange={(voz) => set({ voz })}
            />
          </div>
        </>
      ) : null}

      {node.type === "espera" ? (
        <div className="grid grid-cols-2 gap-3">
          <Campo id={`${id}-horas`} label="Horas">
            <Input
              id={`${id}-horas`}
              type="number"
              min={0}
              value={(node.config as FluxoNodeConfigMap["espera"]).horas ?? ""}
              disabled={readOnly}
              onChange={(event) =>
                set({ horas: event.target.value === "" ? undefined : Number(event.target.value) })
              }
            />
          </Campo>
          <Campo id={`${id}-dias`} label="Dias">
            <Input
              id={`${id}-dias`}
              type="number"
              min={0}
              value={(node.config as FluxoNodeConfigMap["espera"]).dias ?? ""}
              disabled={readOnly}
              onChange={(event) =>
                set({ dias: event.target.value === "" ? undefined : Number(event.target.value) })
              }
            />
          </Campo>
        </div>
      ) : null}

      {node.type === "condicao" ? (
        <>
          <Opcoes
            id={`${id}-campo`}
            label="Olhar para"
            value={(node.config as FluxoNodeConfigMap["condicao"]).campo}
            options={CONDICAO_CAMPO_LABEL}
            disabled={readOnly}
            onChange={(campo) => set({ campo })}
          />
          <Opcoes
            id={`${id}-operador`}
            label="Comparação"
            value={(node.config as FluxoNodeConfigMap["condicao"]).operador}
            options={CONDICAO_OPERADOR_LABEL}
            disabled={readOnly}
            onChange={(operador) => set({ operador })}
          />
          <Campo id={`${id}-valor`} label="Valor">
            <Input
              id={`${id}-valor`}
              value={String((node.config as FluxoNodeConfigMap["condicao"]).valor ?? "")}
              disabled={readOnly}
              onChange={(event) => set({ valor: coerceValor(event.target.value) })}
            />
          </Campo>
        </>
      ) : null}

      {node.type === "etapa_crm" ? (
        <Campo id={`${id}-funnel`} label="Etapa do funil">
          <Input
            id={`${id}-funnel`}
            value={(node.config as FluxoNodeConfigMap["etapa_crm"]).funnel_key}
            disabled={readOnly}
            onChange={(event) => set({ funnel_key: event.target.value })}
          />
        </Campo>
      ) : null}

      {node.type === "financeiro" ? (
        <Opcoes
          id={`${id}-acao`}
          label="Ação"
          value={(node.config as FluxoNodeConfigMap["financeiro"]).acao}
          options={FINANCEIRO_ACAO_LABEL}
          disabled={readOnly}
          onChange={(acao) => set({ acao })}
        />
      ) : null}

      {node.type === "humano" ? (
        <div className="grid grid-cols-2 gap-3">
          <Campo id={`${id}-fila`} label="Fila">
            <Input
              id={`${id}-fila`}
              value={(node.config as FluxoNodeConfigMap["humano"]).fila ?? ""}
              disabled={readOnly}
              onChange={(event) => set({ fila: event.target.value || undefined })}
            />
          </Campo>
          <Campo id={`${id}-vendedor`} label="Vendedor">
            <Input
              id={`${id}-vendedor`}
              value={(node.config as FluxoNodeConfigMap["humano"]).vendedor ?? ""}
              disabled={readOnly}
              onChange={(event) => set({ vendedor: event.target.value || undefined })}
            />
          </Campo>
        </div>
      ) : null}

      {node.type === "vendedor" ? (
        <EditorVendedor node={node as FluxoGraphNode<"vendedor">} readOnly={readOnly} set={set} />
      ) : null}

      {node.type === "fim" ? (
        <Opcoes
          id={`${id}-resultado`}
          label="Resultado"
          value={(node.config as FluxoNodeConfigMap["fim"]).resultado}
          options={FIM_RESULTADO_LABEL}
          disabled={readOnly}
          onChange={(resultado) => set({ resultado })}
        />
      ) : null}
    </div>
  );
}

function EditorVendedor({
  node,
  readOnly,
  set,
}: {
  node: FluxoGraphNode<"vendedor">;
  readOnly: boolean;
  set: (config: Record<string, unknown>) => void;
}) {
  const id = `no-${node.id}`;
  const c = node.config;
  const setCriterio = (patch: Partial<typeof c.criterios>) =>
    set({ criterios: { ...c.criterios, ...patch } });
  return (
    <div className="space-y-4">
      <p className="text-xs font-semibold uppercase tracking-[0.18em] text-muted-foreground">
        Quando entra
      </p>
      <div className="grid grid-cols-2 gap-3">
        <Campo id={`${id}-vidas`} label="Vidas (mínimo)">
          <Input
            id={`${id}-vidas`}
            type="number"
            min={1}
            value={c.criterios.vidas_minimas}
            disabled={readOnly}
            onChange={(event) => setCriterio({ vidas_minimas: Number(event.target.value) || 1 })}
          />
        </Campo>
        <Campo id={`${id}-objecoes`} label="Objeções sem resolver">
          <Input
            id={`${id}-objecoes`}
            type="number"
            min={1}
            value={c.criterios.objecoes_maximas}
            disabled={readOnly}
            onChange={(event) => setCriterio({ objecoes_maximas: Number(event.target.value) || 1 })}
          />
        </Campo>
        <Campo id={`${id}-parada`} label="Proposta parada (horas)">
          <Input
            id={`${id}-parada`}
            type="number"
            min={0}
            value={c.criterios.proposta_parada_horas ?? ""}
            disabled={readOnly}
            onChange={(event) =>
              setCriterio({
                proposta_parada_horas:
                  event.target.value === "" ? null : Number(event.target.value),
              })
            }
          />
        </Campo>
        <Campo id={`${id}-valor`} label="Valor alto (R$)">
          <Input
            id={`${id}-valor`}
            type="number"
            min={0}
            value={
              c.criterios.valor_minimo_cents === null ? "" : c.criterios.valor_minimo_cents / 100
            }
            disabled={readOnly}
            onChange={(event) =>
              setCriterio({
                valor_minimo_cents:
                  event.target.value === "" ? null : Math.round(Number(event.target.value) * 100),
              })
            }
          />
        </Campo>
      </div>
      <div className="flex items-center justify-between rounded-xl border border-border/60 px-3 py-2">
        <Label htmlFor={`${id}-pediu`} className="text-sm">
          Pessoa pediu para falar com humano
        </Label>
        <Switch
          id={`${id}-pediu`}
          checked={c.criterios.pediu_humano}
          disabled={readOnly}
          onCheckedChange={(pediu_humano) => setCriterio({ pediu_humano })}
        />
      </div>
      <div className="flex items-center justify-between rounded-xl border border-border/60 px-3 py-2">
        <Label htmlFor={`${id}-revenda`} className="text-sm">
          Contato de revenda ou franquia
        </Label>
        <Switch
          id={`${id}-revenda`}
          checked={c.criterios.lead_de_revenda}
          disabled={readOnly}
          onCheckedChange={(lead_de_revenda) => setCriterio({ lead_de_revenda })}
        />
      </div>
      <p className="text-xs font-semibold uppercase tracking-[0.18em] text-muted-foreground">
        Prazo e responsável
      </p>
      <div className="grid grid-cols-2 gap-3">
        <Campo id={`${id}-sla`} label="SLA (horas)">
          <Input
            id={`${id}-sla`}
            type="number"
            min={1}
            value={c.sla_horas}
            disabled={readOnly}
            onChange={(event) => set({ sla_horas: Number(event.target.value) || 1 })}
          />
        </Campo>
        <Campo id={`${id}-comissao`} label="Comissão prevista (%)">
          <Input
            id={`${id}-comissao`}
            type="number"
            min={0}
            max={100}
            value={c.comissao_percentual ?? ""}
            disabled={readOnly}
            onChange={(event) =>
              set({
                comissao_percentual: event.target.value === "" ? null : Number(event.target.value),
              })
            }
          />
        </Campo>
      </div>
      <Opcoes
        id={`${id}-estourar`}
        label="Se o prazo estourar"
        value={c.ao_estourar_sla}
        options={{
          volta_para_eva: "Volta para a EVA",
          sobe_para_diretoria: "Sobe para a Diretoria",
        }}
        disabled={readOnly}
        onChange={(ao_estourar_sla) => set({ ao_estourar_sla })}
      />
      <Campo id={`${id}-resp`} label="Responsável (vazio = vendedor da unidade)">
        <Input
          id={`${id}-resp`}
          value={c.responsavel ?? ""}
          disabled={readOnly}
          onChange={(event) => set({ responsavel: event.target.value || null })}
        />
      </Campo>
    </div>
  );
}

function coerceValor(value: string): string | number | boolean {
  const v = value.trim().toLowerCase();
  if (v === "sim" || v === "true") return true;
  if (v === "não" || v === "nao" || v === "false") return false;
  if (v !== "" && !Number.isNaN(Number(v))) return Number(v);
  return value;
}
