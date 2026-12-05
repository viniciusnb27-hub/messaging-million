import { cleanup, render, screen, within } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import EvaManualV11Page from "@/pages/v11/EvaManualV11Page";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";
import {
  CLIENT_STATUS_CARDS,
  COMMERCIAL_RULES,
  RULE_STATE_LABEL,
  type RuleState,
} from "@/lib/eva/commercial-rules";
import { getManualChapter, searchManual, splitManualBlocks } from "@/lib/eva/manual";

const CHAPTER = "status-e-leads";
const STATUS_ORDER = [
  "Degustação",
  "Cortesia",
  "Pagante",
  "Dependente",
  "Inadimplente",
  "Suspenso",
  "Cancelado",
  "Oportunidade",
];

beforeEach(() => {
  Element.prototype.scrollIntoView = vi.fn();
  window.scrollTo = vi.fn() as unknown as typeof window.scrollTo;
});
afterEach(cleanup);

describe("commercial rules content", () => {
  it("builds the 8 status cards from docs/empresa and the seal file", () => {
    expect(CLIENT_STATUS_CARDS.map((card) => card.name)).toEqual(STATUS_ORDER);
    for (const card of CLIENT_STATUS_CARDS) {
      expect(card.rule.length, card.id).toBeGreaterThan(10);
      expect(card.generates.length, card.id).toBeGreaterThan(10);
      expect(card.billing, card.id).not.toBe("");
      expect(card.messages, card.id).not.toBe("");
      expect(card.lsx, card.id).not.toBe("");
      expect(Object.keys(RULE_STATE_LABEL)).toContain(card.state);
    }
  });

  it("gives every rule a known seal and a section the chapter shows", () => {
    const chapter = getManualChapter(CHAPTER)!;
    const shown = new Set(
      splitManualBlocks(chapter.markdown).flatMap((segment) =>
        segment.kind === "rules" ? [segment.section] : [],
      ),
    );
    for (const rule of COMMERCIAL_RULES) {
      expect(Object.keys(RULE_STATE_LABEL), rule.id).toContain(rule.state as RuleState);
      expect(shown.has(rule.section), `${rule.id} → ${rule.section}`).toBe(true);
    }
    for (const section of shown) {
      expect(
        COMMERCIAL_RULES.some((rule) => rule.section === section),
        section,
      ).toBe(true);
    }
  });

  it("is a chapter of accordions, findable by search", () => {
    const chapter = getManualChapter(CHAPTER)!;
    expect(chapter.kind).toBe("secoes");
    expect(chapter.sections.map((section) => section.title).filter(Boolean)).toEqual([
      "Status do cliente",
      "Cortesia",
      "Degustação",
      "Leads e canais",
      "Comissão",
      "Captação por anúncios",
      "Eva como fonte do cadastro",
    ]);
    expect(searchManual("degustacao 7 dias").some((hit) => hit.chapter.slug === CHAPTER)).toBe(
      true,
    );
  });

  it("has a shortcut in the Diretoria hub", () => {
    const hub = C_LEVEL_SPACES.find((space) => space.id === "dashboard")!;
    expect(hub.items.some((item) => item.href === `/sistema/manual/${CHAPTER}`)).toBe(true);
  });
});

describe("commercial rules on the Manual page", () => {
  it("shows status cards with seals, the status table and the rule lists", () => {
    render(
      <MemoryRouter initialEntries={[`/sistema/manual/${CHAPTER}`]}>
        <Routes>
          <Route path="/sistema/manual/:capitulo" element={<EvaManualV11Page />} />
        </Routes>
      </MemoryRouter>,
    );
    for (const card of CLIENT_STATUS_CARDS) {
      const element = screen.getByTestId(`status-card-${card.id}`);
      expect(within(element).getByText(card.name)).toBeInTheDocument();
    }
    expect(screen.getAllByText("Em construção").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Em produção").length).toBeGreaterThan(0);
    expect(screen.getByTestId("status-matrix")).toBeInTheDocument();
    expect(screen.getByTestId("rules-cortesia")).toBeInTheDocument();
    expect(document.querySelectorAll("details[data-section]")).toHaveLength(7);
  });
});
