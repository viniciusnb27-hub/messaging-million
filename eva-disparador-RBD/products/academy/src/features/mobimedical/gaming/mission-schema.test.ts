import { describe, expect, it } from "vitest";
import { kitchenMission } from "@/features/mobimedical/gaming/mission-definition";
import { gameMissionDefinitionSchema } from "@/features/mobimedical/gaming/mission-schema";

describe("Gaming mission schema", () => {
  it("valida a definição publicada da missão do restaurante", () => {
    expect(gameMissionDefinitionSchema.parse(kitchenMission)).toEqual(kitchenMission);
  });

  it("rejeita ação que referencia uma pista inexistente", () => {
    const invalid = structuredClone(kitchenMission);
    invalid.dialogueActions[0].factIds = ["missing-clue"];

    expect(gameMissionDefinitionSchema.safeParse(invalid).success).toBe(false);
  });

  it("rejeita identificadores de ação duplicados", () => {
    const invalid = structuredClone(kitchenMission);
    invalid.dialogueActions[1].id = invalid.dialogueActions[0].id;

    expect(gameMissionDefinitionSchema.safeParse(invalid).success).toBe(false);
  });
});
