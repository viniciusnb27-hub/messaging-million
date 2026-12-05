import { Component, type ErrorInfo, type ReactNode } from "react";
import { V11ReadModelError } from "@/components/eva/V11ReadModelState";
import { handleStaleChunkError } from "@/lib/stale-chunk-reload";

type State = { failed: boolean; key: number };

/**
 * Keeps the EVA shell (menu, header) on screen when one page throws while
 * rendering, for example when a read model arrives without a field the page
 * expects. The owner sees "Não foi possível carregar esta tela" with
 * "Tentar novamente" instead of the whole-app 500 screen.
 */
export class PageErrorBoundary extends Component<{ children: ReactNode }, State> {
  state: State = { failed: false, key: 0 };

  static getDerivedStateFromError(): Partial<State> {
    return { failed: true };
  }

  componentDidCatch(error: Error, info: ErrorInfo) {
    // Arquivo da versão anterior sumiu no deploy: recarrega para pegar a versão nova.
    if (handleStaleChunkError(error)) return;
    console.error("[page] render failed", error, info.componentStack);
  }

  render() {
    if (this.state.failed) {
      return (
        <div className="py-6">
          <V11ReadModelError
            onRetry={() => this.setState((s) => ({ failed: false, key: s.key + 1 }))}
          />
        </div>
      );
    }
    return <div key={this.state.key}>{this.props.children}</div>;
  }
}
