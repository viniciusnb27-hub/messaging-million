import { describe, expect, it } from "vitest";
import {
  contractListState,
  advanceContractStage,
  validateContractDraft,
  type ContractStage,
} from "../src/pages/ContractsPage";

const contract = {
  number: "CL-DEMO-0001",
  customer: "Maria de Souza",
  type: "Plano funerário",
  status: "RASCUNHO",
  stage: "RASCUNHO" as ContractStage,
  version: "v1",
  versions: ["v1"],
  updatedAt: "22/09/2026",
};

describe("ContractsPage fake workflow", () => {
  it("distinguishes an empty base from filters with no results", () => {
    expect(contractListState(0, 0)).toBe("empty");
    expect(contractListState(3, 0)).toBe("no-results");
    expect(contractListState(3, 1)).toBe("ready");
  });
  it("requires customer and benefit type for a draft", () => {
    expect(validateContractDraft({ customer: "", type: "" })).toEqual({
      customer: "Informe o cliente do contrato.",
      type: "Selecione o tipo de benefício.",
    });
  });

  it("creates a version when moving through internal stages", () => {
    const inReview = advanceContractStage(contract, "EM REVISÃO");
    const approved = advanceContractStage(inReview, "APROVADO INTERNAMENTE");

    expect(inReview.stage).toBe("EM REVISÃO");
    expect(inReview.versions).toEqual(["v1", "v2"]);
    expect(approved.stage).toBe("APROVADO INTERNAMENTE");
    expect(approved.versions).toEqual(["v1", "v2", "v3"]);
  });
});
