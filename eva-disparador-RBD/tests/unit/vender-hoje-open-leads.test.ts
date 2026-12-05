// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  OPEN_LEADS_MAX,
  OPEN_LEADS_STORAGE_KEY,
  type OpenLeadPin,
} from "@/lib/eva/vender/contract";
import {
  addPin,
  closeOpenLead,
  getOpenLeads,
  parsePins,
  pinOpenLead,
  removePin,
  resetOpenLeadsCache,
} from "@/lib/eva/vender/open-leads";
import { useAuthStore } from "@/stores/authStore";
import type { User } from "@supabase/supabase-js";

const USER_A = { id: "user-a" } as User;
const USER_B = { id: "user-b" } as User;

const pin = (n: number): OpenLeadPin => ({
  leadId: `lead-${n}`,
  name: `Lead ${n}`,
  productCode: "MOBIMEDICAL",
  openedAt: "2026-11-09T12:00:00.000Z",
});

describe("pins dos atendimentos abertos", () => {
  beforeEach(() => {
    window.localStorage.clear();
    useAuthStore.setState({ user: USER_A });
    resetOpenLeadsCache();
  });
  afterEach(() => {
    vi.restoreAllMocks();
    useAuthStore.setState({ user: null });
    resetOpenLeadsCache();
  });

  it("respeita o limite e descarta o mais antigo", () => {
    let list: OpenLeadPin[] = [];
    for (let i = 1; i <= OPEN_LEADS_MAX + 2; i += 1) list = addPin(list, pin(i));
    expect(list).toHaveLength(OPEN_LEADS_MAX);
    expect(list[0]?.leadId).toBe(`lead-${OPEN_LEADS_MAX + 2}`);
    expect(list.some((item) => item.leadId === "lead-1")).toBe(false);
  });

  it("não duplica: lead repetido sobe para o topo", () => {
    const list = addPin(addPin(addPin([], pin(1)), pin(2)), pin(1));
    expect(list.map((item) => item.leadId)).toEqual(["lead-1", "lead-2"]);
  });

  it("fecha um pin", () => {
    expect(removePin([pin(1), pin(2)], "lead-1").map((item) => item.leadId)).toEqual(["lead-2"]);
  });

  it("grava no localStorage e relê", () => {
    pinOpenLead(pin(1));
    pinOpenLead(pin(2));
    const saved = parsePins(window.localStorage.getItem(OPEN_LEADS_STORAGE_KEY), "user-a");
    expect(saved.map((item) => item.leadId)).toEqual(["lead-2", "lead-1"]);
    resetOpenLeadsCache();
    expect(getOpenLeads().map((item) => item.leadId)).toEqual(["lead-2", "lead-1"]);
    closeOpenLead("lead-2");
    expect(getOpenLeads().map((item) => item.leadId)).toEqual(["lead-1"]);
  });

  it("texto salvo estragado vira lista vazia, sem lançar", () => {
    const wrap = (pins: unknown[]) => JSON.stringify({ userId: "user-a", pins });
    expect(parsePins("{nao é json", "user-a")).toEqual([]);
    expect(parsePins('{"a":1}', "user-a")).toEqual([]);
    expect(parsePins(wrap([{ leadId: 1 }, pin(1), pin(1)]), "user-a")).toHaveLength(1);
    expect(parsePins(null, "user-a")).toEqual([]);
  });

  it("troca de usuário descarta os pins do anterior", () => {
    pinOpenLead(pin(1));
    expect(JSON.parse(window.localStorage.getItem(OPEN_LEADS_STORAGE_KEY) ?? "{}")).toMatchObject({
      userId: "user-a",
    });
    useAuthStore.setState({ user: USER_B });
    expect(getOpenLeads()).toEqual([]);
    expect(window.localStorage.getItem(OPEN_LEADS_STORAGE_KEY)).toBeNull();
    useAuthStore.setState({ user: USER_A });
    expect(getOpenLeads()).toEqual([]);
  });

  it("formato antigo (lista sem dono) é descartado", () => {
    window.localStorage.setItem(OPEN_LEADS_STORAGE_KEY, JSON.stringify([pin(1)]));
    resetOpenLeadsCache();
    expect(getOpenLeads()).toEqual([]);
  });

  it("sem usuário logado não lê nem grava", () => {
    useAuthStore.setState({ user: null });
    resetOpenLeadsCache();
    pinOpenLead(pin(1));
    expect(window.localStorage.getItem(OPEN_LEADS_STORAGE_KEY)).toBeNull();
  });

  it("sem localStorage (acesso lança) a lista segue na memória", () => {
    vi.spyOn(window, "localStorage", "get").mockImplementation(() => {
      throw new Error("bloqueado");
    });
    resetOpenLeadsCache();
    expect(() => pinOpenLead(pin(1))).not.toThrow();
    expect(getOpenLeads().map((item) => item.leadId)).toEqual(["lead-1"]);
    expect(() => closeOpenLead("lead-1")).not.toThrow();
    expect(getOpenLeads()).toEqual([]);
  });

  it("storage cheio (setItem lança) não quebra", () => {
    vi.spyOn(Storage.prototype, "setItem").mockImplementation(() => {
      throw new Error("QuotaExceededError");
    });
    expect(() => pinOpenLead(pin(1))).not.toThrow();
    expect(getOpenLeads()).toHaveLength(1);
  });
});
