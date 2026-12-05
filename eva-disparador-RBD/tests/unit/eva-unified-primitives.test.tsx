import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { NextActionCard } from "@/components/eva/unified/NextActionCard";
import { ReadinessStateCard } from "@/components/eva/unified/ReadinessStateCard";
import { SourceFreshnessBadge } from "@/components/eva/unified/SourceFreshnessBadge";
import { StatusGrammarBadge } from "@/components/eva/unified/StatusGrammarBadge";

describe("EVA unified primitives", () => {
  it("renders known grammar and fail-closed unknown status", () => {
    render(
      <>
        <StatusGrammarBadge status="ready" />
        <StatusGrammarBadge status="not-a-status" />
      </>,
    );
    expect(screen.getByText("Pronto")).toBeInTheDocument();
    expect(screen.getByText("Indisponível")).toBeInTheDocument();
  });

  it("renders readiness, freshness, and next action states", () => {
    render(
      <>
        <ReadinessStateCard
          title="Release"
          description="Estado"
          state="blocked"
          detail="Aguardando"
        />
        <SourceFreshnessBadge freshness="stale" />
        <NextActionCard
          title="Próximo passo"
          description="Validar"
          action={<button>Validar</button>}
        />
      </>,
    );
    expect(screen.getByText("Bloqueado")).toBeInTheDocument();
    expect(screen.getByText("Fonte desatualizada")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Validar" })).toBeInTheDocument();
  });
});
