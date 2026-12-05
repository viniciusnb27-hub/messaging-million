import type { RuntimeEventBus, GamingRuntimeEventMap } from "../runtime-events";
import type { OverlayStore } from "./store";

export function createOverlayBridge(events: RuntimeEventBus<GamingRuntimeEventMap>, store: OverlayStore) {
  const disposers = [
    events.on("scene:load-start", (payload) => {
      store.setState({
        sceneId: payload.sceneId,
        error: undefined,
        loading: {
          active: true,
          progress: 0,
          label: `${payload.sceneId}:${payload.mode}`,
        },
      });
    }),
    events.on("scene:load-progress", (payload) => {
      store.setState({
        loading: {
          active: true,
          progress: payload.progress,
        },
      });
    }),
    events.on("scene:ready", (payload) => {
      store.setState({
        sceneId: payload.sceneId,
        loading: {
          active: false,
          progress: 100,
        },
      });
    }),
    events.on("scene:error", (payload) => {
      store.setState({
        error: payload.error,
        loading: {
          active: false,
          progress: 100,
        },
      });
    }),
    events.on("interaction:started", (payload) => {
      store.setState({
        interaction: {
          active: true,
          interactionId: payload.interactionId,
          actorId: payload.actorId,
        },
      });
    }),
    events.on("interaction:completed", (payload) => {
      store.setState({
        interaction: {
          active: false,
          interactionId: payload.interactionId,
          actorId: payload.actorId,
        },
      });
    }),
    events.on("overlay:hint", (payload) => {
      store.setState({
        hint: {
          message: payload.message,
          emphasis: payload.emphasis ?? "info",
        },
      });
    }),
    events.on("profiler:updated", (payload) => {
      store.setState({
        profiler: payload,
      });
    }),
  ];

  return {
    dispose() {
      disposers.forEach((dispose) => dispose());
    },
  };
}
