import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import InfrastructureControlV11Page from "@/pages/v11/InfrastructureControlV11Page";
import { INFRA_DEMO_NODES } from "@/lib/eva/infrastructure/fixtures";

describe("InfrastructureControlV11Page", () => {
  it("renders EVA and LLM local demo nodes without promising live telemetry", () => {
    render(<InfrastructureControlV11Page />);
    expect(screen.getByTestId("infra-node-eva-vps")).toHaveTextContent("EVA VPS");
    expect(screen.getByTestId("infra-node-llm-vps")).toHaveTextContent("LLM VPS");
    expect(screen.getByText("DEMO_DATA")).toBeInTheDocument();
    expect(screen.getByText("READ_ONLY")).toBeInTheDocument();
    expect(screen.getByText("false")).toBeInTheDocument();
    expect(screen.getByText(/Link demonstrativo/)).toBeInTheDocument();
  });

  it("shows stale, unknown and unavailable as distinct states", () => {
    render(
      <InfrastructureControlV11Page
        observations={[
          { ...INFRA_DEMO_NODES[0]!, observedAt: "2026-08-30T11:58:00.000Z" },
          { ...INFRA_DEMO_NODES[1]!, observedAt: null, reachable: null },
          {
            ...INFRA_DEMO_NODES[0]!,
            serverId: "offline-vps",
            displayName: "Offline VPS",
            reachable: false,
          },
        ]}
      />,
    );
    expect(screen.getByText("STALE")).toBeInTheDocument();
    expect(screen.getAllByText("UNKNOWN").length).toBeGreaterThan(0);
    expect(screen.getByText("UNAVAILABLE")).toBeInTheDocument();
    expect(screen.getByText(/TELEMETRY_STALE/)).toBeInTheDocument();
    expect(screen.getByText(/SERVER_UNREACHABLE/)).toBeInTheDocument();
  });
});
