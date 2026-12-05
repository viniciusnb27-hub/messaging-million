import { describe, expect, it } from "vitest";
import {
  buildTeamManagementView,
  normalizeTeamManagementSummary,
} from "@/lib/eva/v11/team-management";

describe("EVA V11 team management", () => {
  it("builds an operational organization view from the existing read model", () => {
    const summary = normalizeTeamManagementSummary({
      units: [
        { id: "unit-a", code: "COM", name: "Comercial", unitType: "department", active: true },
        { id: "unit-b", name: "Inativa", active: false },
      ],
      people: [
        { positionId: "lead", userId: "u1", name: "Juliana", unitId: "unit-a", active: true },
        {
          positionId: "seller",
          userId: "u2",
          name: "Angelica",
          unitId: "unit-a",
          reportsToPositionId: "lead",
          active: true,
        },
        { positionId: "unassigned", userId: "u3", name: "Pessoa sem unidade", active: true },
        { positionId: "inactive", userId: "u4", name: "Inativa", active: false },
      ],
    });

    const view = buildTeamManagementView(summary);

    expect(view.metrics).toEqual({
      activeUnits: 1,
      activePeople: 3,
      activePositions: 3,
      leadershipPositions: 1,
      unassignedPeople: 1,
    });
    expect(view.units[0]).toMatchObject({
      id: "unit-a",
      peopleCount: 2,
      unitType: "Departamento",
      code: null,
    });
    expect(view.people.find((person) => person.positionId === "seller")).toMatchObject({
      managerName: "Juliana",
      unitName: "Comercial",
    });
  });

  it("counts people once even when one person holds two positions", () => {
    // Em produção 9 cargos vigentes eram 7 pessoas (CEO, CTO e jurídico acumulam cargos).
    const view = buildTeamManagementView(
      normalizeTeamManagementSummary({
        units: [{ id: "unit-a", name: "Tecnologia", active: true }],
        people: [
          {
            positionId: "ceo",
            userId: "u1",
            name: "Dono",
            unitId: "unit-a",
            primary: true,
            active: true,
          },
          { positionId: "cto", userId: "u1", name: "Dono", unitId: "unit-a", active: true },
          { positionId: "dev", userId: "u2", name: "Dev", active: true },
          { positionId: "dev2", userId: "u2", name: "Dev", active: true },
        ],
      }),
    );

    expect(view.metrics).toMatchObject({
      activePeople: 2,
      activePositions: 4,
      unassignedPeople: 1,
    });
    expect(view.units[0]?.peopleCount).toBe(1);
    expect(view.people).toHaveLength(4);
  });

  it("ignores malformed rows instead of leaking an invalid read-model payload into the UI", () => {
    const summary = normalizeTeamManagementSummary({
      units: [{ id: "", name: "Sem id", active: true }, null],
      people: [{ positionId: "missing-user", name: "Sem usuario", active: true }, "invalid"],
    });

    expect(summary).toEqual({ units: [], people: [] });
  });
});
