import { create } from "zustand";
import type { User, Session } from "@supabase/supabase-js";
import { clearVenderLocalData } from "@/lib/eva/vender/local-data";

interface AuthState {
  user: User | null;
  session: Session | null;
  loading: boolean;
  hasBootstrapped: boolean;
  setUser: (user: User | null) => void;
  setSession: (session: Session | null) => void;
  setLoading: (loading: boolean) => void;
  setBootstrapped: (v: boolean) => void;
}

export const useAuthStore = create<AuthState>((set, get) => ({
  user: null,
  session: null,
  loading: true,
  hasBootstrapped: false,
  setUser: (user) => set({ user }),
  setSession: (session) => {
    const current = get().session;
    if (current?.access_token === session?.access_token) return;
    // Logout ou troca de usuário: rascunhos e pins do vendedor anterior não ficam para o próximo.
    const previousUserId = get().user?.id;
    if (previousUserId && previousUserId !== session?.user?.id) clearVenderLocalData();
    set({ session, user: session?.user ?? null });
  },
  setLoading: (loading) => set({ loading }),
  setBootstrapped: (hasBootstrapped) => set({ hasBootstrapped }),
}));
