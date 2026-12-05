import { act, cleanup, render } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

type Session = { access_token: string; user: { id: string } };

const getSessionMock = vi.fn();
const unsubscribeMock = vi.fn();
let authListener: ((event: string, session: Session | null) => void) | null = null;

vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    auth: {
      getSession: () => getSessionMock(),
      onAuthStateChange: (cb: (event: string, session: Session | null) => void) => {
        authListener = cb;
        return { data: { subscription: { unsubscribe: unsubscribeMock } } };
      },
    },
  },
}));

vi.mock("@tanstack/react-query", () => ({ useQueryClient: () => ({}) }));
vi.mock("@/lib/empresa-selection", () => ({ clearSelectedEmpresaId: vi.fn() }));
vi.mock("@/lib/eva/vender/local-data", () => ({ clearVenderLocalData: vi.fn() }));

import { AUTH_BOOTSTRAP_TIMEOUT_MS, AuthInitializer } from "@/hooks/useAuth";
import { useAuthStore } from "@/stores/authStore";

const session: Session = { access_token: "tok-1", user: { id: "u1" } };

function resetStore() {
  useAuthStore.setState({ user: null, session: null, loading: true, hasBootstrapped: false });
}

function deferred<T>() {
  let resolve!: (v: T) => void;
  let reject!: (e: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

describe("AuthInitializer bootstrap", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    getSessionMock.mockReset();
    unsubscribeMock.mockReset();
    authListener = null;
    resetStore();
  });

  afterEach(() => {
    cleanup();
    vi.useRealTimers();
  });

  it("usa o mesmo teto do client (30s), não 8s", () => {
    expect(AUTH_BOOTSTRAP_TIMEOUT_MS).toBe(30_000);
  });

  it("token válido: libera o bootstrap com a sessão assim que getSession responde", async () => {
    getSessionMock.mockResolvedValue({ data: { session } });
    render(<AuthInitializer />);
    await act(async () => {});
    const state = useAuthStore.getState();
    expect(state.hasBootstrapped).toBe(true);
    expect(state.user?.id).toBe("u1");
  });

  it("token vencido com refresh lento (12s): segue carregando e termina logado", async () => {
    const pending = deferred<{ data: { session: Session | null } }>();
    getSessionMock.mockReturnValue(pending.promise);
    render(<AuthInitializer />);

    await act(async () => {
      await vi.advanceTimersByTimeAsync(12_000);
    });
    // passou dos 8s antigos e continua sem liberar (sem redirecionar ao login)
    expect(useAuthStore.getState().hasBootstrapped).toBe(false);
    expect(useAuthStore.getState().loading).toBe(true);

    await act(async () => {
      pending.resolve({ data: { session } });
    });
    const state = useAuthStore.getState();
    expect(state.hasBootstrapped).toBe(true);
    expect(state.user?.id).toBe("u1");
  });

  it("refresh falho (sem sessão): libera sem usuário", async () => {
    getSessionMock.mockResolvedValue({ data: { session: null } });
    render(<AuthInitializer />);
    await act(async () => {});
    const state = useAuthStore.getState();
    expect(state.hasBootstrapped).toBe(true);
    expect(state.user).toBeNull();
  });

  it("getSession rejeita (erro definitivo): libera sem usuário", async () => {
    getSessionMock.mockRejectedValue(new Error("refresh_token_not_found"));
    render(<AuthInitializer />);
    await act(async () => {});
    expect(useAuthStore.getState().hasBootstrapped).toBe(true);
    expect(useAuthStore.getState().user).toBeNull();
  });

  it("refresh que nunca responde: libera só aos 30s", async () => {
    getSessionMock.mockReturnValue(new Promise(() => {}));
    render(<AuthInitializer />);

    await act(async () => {
      await vi.advanceTimersByTimeAsync(29_999);
    });
    expect(useAuthStore.getState().hasBootstrapped).toBe(false);

    await act(async () => {
      await vi.advanceTimersByTimeAsync(1);
    });
    expect(useAuthStore.getState().hasBootstrapped).toBe(true);
    expect(useAuthStore.getState().user).toBeNull();
  });

  it("sessão que chega depois dos 30s ainda entra no store", async () => {
    const pending = deferred<{ data: { session: Session | null } }>();
    getSessionMock.mockReturnValue(pending.promise);
    render(<AuthInitializer />);

    await act(async () => {
      await vi.advanceTimersByTimeAsync(30_000);
    });
    expect(useAuthStore.getState().hasBootstrapped).toBe(true);
    expect(useAuthStore.getState().user).toBeNull();

    await act(async () => {
      await vi.advanceTimersByTimeAsync(10_000);
      pending.resolve({ data: { session } });
    });
    expect(useAuthStore.getState().user?.id).toBe("u1");
  });

  it("evento de auth (INITIAL_SESSION) também libera o bootstrap", async () => {
    getSessionMock.mockReturnValue(new Promise(() => {}));
    render(<AuthInitializer />);
    await act(async () => {
      authListener?.("INITIAL_SESSION", session);
    });
    expect(useAuthStore.getState().hasBootstrapped).toBe(true);
    expect(useAuthStore.getState().user?.id).toBe("u1");
  });
});
