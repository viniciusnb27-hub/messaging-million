import type { RuntimeSceneId } from "../asset-registry";
import type { RuntimeProfilerSnapshot } from "../runtime-profiler";

export type OverlayState = {
  sceneId?: RuntimeSceneId;
  loading: {
    active: boolean;
    progress: number;
    label?: string;
  };
  hint: {
    message: string | null;
    emphasis: "info" | "warning" | "success";
  };
  interaction: {
    active: boolean;
    interactionId?: string;
    actorId?: string;
  };
  profiler?: RuntimeProfilerSnapshot;
  error?: string;
};

export interface OverlayStore {
  getState(): OverlayState;
  setState(patch: Partial<OverlayState>): OverlayState;
  update(updater: (state: OverlayState) => OverlayState): OverlayState;
  reset(nextState?: Partial<OverlayState>): OverlayState;
  subscribe(listener: (state: OverlayState) => void): () => void;
}

const defaultState: OverlayState = {
  loading: {
    active: false,
    progress: 0,
  },
  hint: {
    message: null,
    emphasis: "info",
  },
  interaction: {
    active: false,
  },
};

export function createOverlayStore(initialState: Partial<OverlayState> = {}): OverlayStore {
  let state: OverlayState = {
    ...defaultState,
    ...initialState,
    loading: {
      ...defaultState.loading,
      ...initialState.loading,
    },
    hint: {
      ...defaultState.hint,
      ...initialState.hint,
    },
    interaction: {
      ...defaultState.interaction,
      ...initialState.interaction,
    },
  };
  const listeners = new Set<(state: OverlayState) => void>();

  const publish = () => {
    listeners.forEach((listener) => listener(state));
    return state;
  };

  return {
    getState() {
      return state;
    },
    setState(patch) {
      state = {
        ...state,
        ...patch,
        loading: patch.loading ? { ...state.loading, ...patch.loading } : state.loading,
        hint: patch.hint ? { ...state.hint, ...patch.hint } : state.hint,
        interaction: patch.interaction ? { ...state.interaction, ...patch.interaction } : state.interaction,
      };
      return publish();
    },
    update(updater) {
      state = updater(state);
      return publish();
    },
    reset(nextState = {}) {
      state = {
        ...defaultState,
        ...nextState,
        loading: {
          ...defaultState.loading,
          ...nextState.loading,
        },
        hint: {
          ...defaultState.hint,
          ...nextState.hint,
        },
        interaction: {
          ...defaultState.interaction,
          ...nextState.interaction,
        },
      };
      return publish();
    },
    subscribe(listener) {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
  };
}
