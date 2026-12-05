import { setChipPoolStage, type ChipPoolOverview } from "@/lib/eva/chip-pool-client";
import {
  automindResultMessage,
  enrollChipInAutomind,
  releaseChipForSales,
  resolveAutomindUnknown,
  setWarmupPool,
  type WarmupOverview,
} from "@/lib/eva/warmup-client";
import type { ChipAction, ChipView } from "@/lib/eva/chips-unified";

/**
 * Executa uma ação da tela Chips usando só o que já existe: a Edge de aquecimento e as RPCs do
 * grupo de chips. Não há formulário de "pool": para aquecer um chip novo, a própria Eva o coloca
 * no grupo de aquecimento e o inscreve. Devolve a frase do aviso de sucesso.
 */
export type ChipActionInput = {
  action: ChipAction;
  view: ChipView;
  empresaId: string;
  warmup: WarmupOverview | null;
  pool: ChipPoolOverview | null;
  /** Observação do dono (vai para o histórico). Sem ela, vale o texto padrão. */
  note?: string;
  /** Só para "Registrar conferência": o chip está ou não no aquecimento. */
  inWarmup?: boolean;
};

const DEFAULT_REASON = "Decidido pela tela Chips";

export async function runChipAction(input: ChipActionInput): Promise<string> {
  const { action, view, empresaId, warmup, pool } = input;
  const reason = input.note?.trim() || DEFAULT_REASON;
  const member = warmup?.pool.find((row) => row.deviceId === view.deviceId);
  const stage = pool?.chips.find((chip) => chip.deviceId === view.deviceId)?.capacity;

  switch (action) {
    case "warm": {
      if (!member || !member.active) {
        await setWarmupPool({
          empresaId,
          deviceId: view.deviceId,
          active: true,
          personaName: view.name.trim() || "Chip",
          reason,
        });
      }
      const { automind } = await enrollChipInAutomind(empresaId, view.deviceId);
      return automindResultMessage(automind);
    }
    case "release": {
      if (view.state === "warming" && member) {
        await releaseChipForSales({
          empresaId,
          deviceId: view.deviceId,
          released: true,
          reason,
        });
        return "Chip liberado para venda. A Eva tira do aquecimento e passa a usar o chip.";
      }
      await setChipPoolStage({
        empresaId,
        deviceId: view.deviceId,
        stage: "rampa",
        dailyLimitOverride: null,
        reason,
      });
      return "Chip liberado para venda, com volume reduzido até a Eva ganhar confiança.";
    }
    case "retire": {
      let message = "Chip aposentado.";
      if (member?.active) {
        const result = await setWarmupPool({
          empresaId,
          deviceId: view.deviceId,
          active: false,
          personaName: member.persona,
          reason,
        });
        if (result.automind) message = `Chip aposentado. ${automindResultMessage(result.automind)}`;
      }
      if (stage?.inPool && stage.stage !== "aposentado") {
        await setChipPoolStage({
          empresaId,
          deviceId: view.deviceId,
          stage: "aposentado",
          dailyLimitOverride: null,
          reason,
        });
      }
      return message;
    }
    case "resolve": {
      if (typeof input.inWarmup !== "boolean") throw new Error("Diga se o chip está aquecendo.");
      await resolveAutomindUnknown({
        empresaId,
        deviceId: view.deviceId,
        status: input.inWarmup ? "enrolled" : "removed",
        reason,
      });
      return input.inWarmup
        ? "Registrado: o chip está aquecendo."
        : "Registrado: o chip não está aquecendo.";
    }
    default:
      throw new Error("Esta ação é feita pelo QR, na própria tela.");
  }
}
