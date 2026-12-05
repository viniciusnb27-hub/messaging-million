// @vitest-environment jsdom
import type { Session, User } from "@supabase/supabase-js";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { OPEN_LEADS_STORAGE_KEY } from "@/lib/eva/vender/contract";
import { clearVenderLocalData } from "@/lib/eva/vender/local-data";
import { useAuthStore } from "@/stores/authStore";

const session = (id: string): Session =>
  ({ access_token: `tok-${id}`, user: { id } as User }) as Session;

function seed() {
  window.localStorage.setItem(OPEN_LEADS_STORAGE_KEY, "{}");
  window.localStorage.setItem("eva.vender.draft.v1:l1", "{}");
  window.localStorage.setItem("eva.campo.lead-rascunho", "{}");
  window.sessionStorage.setItem("eva.vender.draft.v1:l1", "{}");
  window.sessionStorage.setItem("eva.campo.lead-rascunho", "{}");
  window.sessionStorage.setItem("eva.nova-venda.prefill.l1", "{}");
  window.localStorage.setItem("eva-theme-v3", "dark");
}

describe("clearVenderLocalData", () => {
  beforeEach(() => {
    window.localStorage.clear();
    window.sessionStorage.clear();
    useAuthStore.setState({ user: null, session: null });
  });

  it("remove as chaves do vendedor nos dois storages e preserva o resto", () => {
    seed();
    clearVenderLocalData();
    expect(window.localStorage.length).toBe(1);
    expect(window.localStorage.getItem("eva-theme-v3")).toBe("dark");
    expect(window.sessionStorage.length).toBe(0);
  });

  it("não lança com storage bloqueado", () => {
    vi.spyOn(window, "localStorage", "get").mockImplementation(() => {
      throw new Error("bloqueado");
    });
    expect(() => clearVenderLocalData()).not.toThrow();
    vi.restoreAllMocks();
  });

  it("logout (sessão some) limpa os dados do vendedor", () => {
    useAuthStore.getState().setSession(session("u1"));
    seed();
    useAuthStore.getState().setSession(null);
    expect(window.sessionStorage.length).toBe(0);
    expect(window.localStorage.getItem(OPEN_LEADS_STORAGE_KEY)).toBeNull();
  });

  it("troca de usuário limpa; primeiro login não limpa", () => {
    seed();
    useAuthStore.getState().setSession(session("u1"));
    expect(window.sessionStorage.length).toBe(3);
    useAuthStore.getState().setSession(session("u2"));
    expect(window.sessionStorage.length).toBe(0);
    expect(window.localStorage.getItem(OPEN_LEADS_STORAGE_KEY)).toBeNull();
  });

  it("renovar o token do mesmo usuário não limpa", () => {
    useAuthStore.getState().setSession(session("u1"));
    seed();
    useAuthStore
      .getState()
      .setSession({ access_token: "novo", user: { id: "u1" } as User } as Session);
    expect(window.sessionStorage.length).toBe(3);
  });
});
