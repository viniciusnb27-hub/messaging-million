import { useId, useState, type KeyboardEvent } from "react";
import { useSearchParams } from "react-router-dom";
import { Card } from "../components/ui";
import { EarlyPayoffPanel } from "../components/receivable-ops/EarlyPayoffPanel";
import { RenegotiationPanel } from "../components/receivable-ops/RenegotiationPanel";
import { StandaloneChargeForm } from "../components/receivable-ops/StandaloneChargeForm";
import { useTenantRuntime } from "../config/TenantRuntime";
import { tenantHasVehicles } from "../lib/vehicle-content-guard";

const tabs = [
  {
    id: "avulsa",
    label: "Nova cobrança avulsa",
    description: "Multa, avaria, transferência ou outra cobrança ligada a um cliente.",
    neutralDescription: "Taxa, reembolso, caução ou outra cobrança ligada a um cliente.",
  },
  {
    id: "quitacao",
    label: "Quitação antecipada",
    description: "Simule e confirme a quitação de uma venda parcelada com redução de juros.",
    neutralDescription:
      "Simule e confirme a quitação de um contrato parcelado com redução de juros.",
  },
  {
    id: "renegociacao",
    label: "Renegociação",
    description: "Substitua as parcelas em aberto por um novo cronograma.",
    neutralDescription: "Substitua as parcelas em aberto por um novo cronograma.",
  },
] as const;

type TabId = (typeof tabs)[number]["id"];

function isTab(value: string | null): value is TabId {
  return tabs.some((tab) => tab.id === value);
}

/** /cobrancas/operacoes: cobrança avulsa, quitação antecipada e renegociação. */
export function ReceivableOperationsPage() {
  const [params, setParams] = useSearchParams();
  const requested = params.get("aba");
  const [active, setActive] = useState<TabId>(isTab(requested) ? requested : "avulsa");
  const baseId = useId();
  const current = tabs.find((tab) => tab.id === active) ?? tabs[0];
  const { hasModule } = useTenantRuntime();
  const description = tenantHasVehicles(hasModule)
    ? current.description
    : current.neutralDescription;

  function select(id: TabId) {
    setActive(id);
    setParams(
      (previous) => {
        const next = new URLSearchParams(previous);
        next.set("aba", id);
        return next;
      },
      { replace: true },
    );
  }

  function onKeyDown(event: KeyboardEvent<HTMLButtonElement>, index: number) {
    if (event.key !== "ArrowRight" && event.key !== "ArrowLeft") return;
    event.preventDefault();
    const offset = event.key === "ArrowRight" ? 1 : -1;
    const next = tabs[(index + offset + tabs.length) % tabs.length];
    if (!next) return;
    select(next.id);
    document.getElementById(`${baseId}-tab-${next.id}`)?.focus();
  }

  return (
    <div className="page-stack">
      <Card title="Operações de cobrança" description={description}>
        <div className="tabs mb-5" role="tablist" aria-label="Operações de cobrança">
          {tabs.map((tab, index) => {
            const selected = tab.id === active;
            return (
              <button
                key={tab.id}
                id={`${baseId}-tab-${tab.id}`}
                type="button"
                role="tab"
                aria-selected={selected}
                aria-controls={`${baseId}-panel-${tab.id}`}
                tabIndex={selected ? 0 : -1}
                className={`border-0 border-b-2 bg-transparent px-3 py-2.5 text-sm font-bold ${
                  selected
                    ? "border-[var(--blue)] text-[var(--navy)]"
                    : "border-transparent text-[var(--muted)]"
                }`}
                onClick={() => select(tab.id)}
                onKeyDown={(event) => onKeyDown(event, index)}
              >
                {tab.label}
              </button>
            );
          })}
        </div>

        <div
          role="tabpanel"
          id={`${baseId}-panel-${active}`}
          aria-labelledby={`${baseId}-tab-${active}`}
        >
          {active === "avulsa" && <StandaloneChargeForm />}
          {active === "quitacao" && <EarlyPayoffPanel />}
          {active === "renegociacao" && <RenegotiationPanel />}
        </div>
      </Card>
    </div>
  );
}
