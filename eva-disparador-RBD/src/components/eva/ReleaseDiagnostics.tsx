import { useEffect, useState } from "react";
import { Badge } from "@/components/ui/badge";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import {
  buildReleaseSha,
  normalizeReleaseSha,
  releaseIdentityStatus,
} from "@/lib/release-identity";

type RuntimeState = { status: "loading" | "ready" | "unavailable"; releaseSha: string | null };

export function ReleaseDiagnostics() {
  const [runtime, setRuntime] = useState<RuntimeState>({ status: "loading", releaseSha: null });

  useEffect(() => {
    const controller = new AbortController();
    void fetch("/readyz", { cache: "no-store", signal: controller.signal })
      .then((response) => {
        if (!response.ok) throw new Error("runtime_not_ready");
        setRuntime({
          status: "ready",
          releaseSha: normalizeReleaseSha(response.headers.get("x-eva-release")),
        });
      })
      .catch(() => {
        if (!controller.signal.aborted) setRuntime({ status: "unavailable", releaseSha: null });
      });
    return () => controller.abort();
  }, []);

  const status = releaseIdentityStatus({
    buildSha: buildReleaseSha,
    runtimeSha: runtime.releaseSha,
  });
  const label =
    runtime.status === "loading"
      ? "Verificando"
      : status === "verified"
        ? "Verificado"
        : status === "mismatch"
          ? "Divergente"
          : "Pendente";
  const variant =
    status === "verified" ? "default" : status === "mismatch" ? "destructive" : "secondary";

  return (
    <Card data-testid="release-diagnostics">
      <CardHeader>
        <CardTitle className="flex items-center justify-between gap-3">
          Diagnóstico de versão
          <Badge variant={variant}>{label}</Badge>
        </CardTitle>
      </CardHeader>
      <CardContent className="space-y-2 text-sm">
        <p>
          <span className="text-muted-foreground">Build:</span>{" "}
          <code>{buildReleaseSha ?? "não informado"}</code>
        </p>
        <p>
          <span className="text-muted-foreground">Runtime:</span>{" "}
          <code>
            {runtime.status === "loading"
              ? "verificando"
              : (runtime.releaseSha ?? "não disponível")}
          </code>
        </p>
        <p className="text-xs text-muted-foreground">
          Este painel confirma somente a identidade do build publicado; não exibe segredos nem
          altera dados, permissões ou integrações.
        </p>
      </CardContent>
    </Card>
  );
}
