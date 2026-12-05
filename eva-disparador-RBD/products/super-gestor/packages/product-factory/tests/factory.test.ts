import { describe, expect, it } from "vitest";
import { planWorkflowTransition, validateDynamicForm } from "../src/index.js";

describe("product factory", () => {
  it("validates required custom fields", () => {
    const issues = validateDynamicForm({
      fields: [
        {
          code: "plate",
          label: "Placa",
          entityType: "VEHICLE",
          fieldType: "TEXT",
          required: true,
          searchable: true,
          sensitive: false,
        },
      ],
      form: {
        code: "vehicle",
        entityType: "VEHICLE",
        version: 1,
        name: "Veículo",
        status: "ACTIVE",
        sections: [
          {
            code: "main",
            title: "Principal",
            sortOrder: 1,
            fields: [{ fieldCode: "plate", width: 6, sortOrder: 1 }],
          },
        ],
      },
      values: {},
    });
    expect(issues[0]?.code).toBe("REQUIRED");
  });

  it("plans a deterministic workflow action", () => {
    const planned = planWorkflowTransition({
      definition: {
        code: "vehicle_sale",
        version: 1,
        entityType: "AGREEMENT",
        initialState: "DRAFT",
        states: [
          { code: "DRAFT", name: "Rascunho", terminal: false },
          { code: "ACTIVE", name: "Ativo", terminal: false },
        ],
        transitions: [
          {
            code: "activate",
            name: "Ativar",
            fromState: "DRAFT",
            toState: "ACTIVE",
            allowedRoles: ["ADMIN"],
            requirements: [
              {
                code: "signed",
                fieldPath: "signed",
                operator: "EQUALS",
                expected: true,
                message: "Contrato precisa estar assinado.",
              },
            ],
            actions: [
              {
                code: "receivables",
                actionType: "CREATE_RECEIVABLES",
                configuration: {},
                sortOrder: 1,
              },
            ],
          },
        ],
      },
      instance: {
        workflowCode: "vehicle_sale",
        workflowVersion: 1,
        state: "DRAFT",
        entityId: "1",
        data: { signed: true },
      },
      transitionCode: "activate",
      actorRoles: ["ADMIN"],
    });
    expect(planned.nextState).toBe("ACTIVE");
  });
});
