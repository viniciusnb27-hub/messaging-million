import { useId, useMemo } from "react";
import { cn } from "@/lib/utils";
import { layoutFlowchart, type FlowChart, type FlowNode } from "@/lib/eva/manual-flowchart";

const NODE_TONE: Record<string, string> = {
  start: "fill-primary/12 stroke-primary",
  end: "fill-success/15 stroke-success",
  decision: "fill-warning/15 stroke-warning",
  step: "fill-muted stroke-border",
};

function nodeTone(node: FlowNode) {
  if (node.shape === "decision") return NODE_TONE.decision;
  return NODE_TONE[node.role];
}

function NodeShape({ node }: { node: FlowNode }) {
  const left = node.x - node.width / 2;
  const top = node.y - node.height / 2;
  const className = cn("stroke-[1.5]", nodeTone(node));
  switch (node.shape) {
    case "decision":
      return (
        <polygon
          className={className}
          points={`${node.x},${top} ${left + node.width},${node.y} ${node.x},${top + node.height} ${left},${node.y}`}
        />
      );
    case "circle":
      return (
        <ellipse
          className={className}
          cx={node.x}
          cy={node.y}
          rx={node.width / 2}
          ry={node.height / 2}
        />
      );
    case "database":
      return (
        <g className={className}>
          <rect x={left} y={top} width={node.width} height={node.height} rx={12} />
          <path
            d={`M ${left} ${top + 10} Q ${node.x} ${top + 22} ${left + node.width} ${top + 10}`}
            fill="none"
          />
        </g>
      );
    default:
      return (
        <rect
          className={className}
          x={left}
          y={top}
          width={node.width}
          height={node.height}
          rx={node.shape === "stadium" ? node.height / 2 : node.shape === "round" ? 14 : 8}
        />
      );
  }
}

function describe(chart: FlowChart) {
  const label = new Map(chart.nodes.map((node) => [node.id, node.lines.join(" ")]));
  return chart.edges.map(
    (edge) =>
      `${label.get(edge.from)} → ${edge.label ? `(${edge.label}) ` : ""}${label.get(edge.to)}`,
  );
}

/**
 * Draws a ```mermaid flowchart of the manual as inline SVG. If the text is not
 * a flowchart the renderer understands, it shows the source instead of failing.
 */
export function ManualFlowchart({ source, title }: { source: string; title?: string }) {
  const chart = useMemo(() => layoutFlowchart(source), [source]);
  const markerId = `manual-arrow-${useId().replace(/[^a-zA-Z0-9-]/g, "")}`;

  if (!chart) {
    return (
      <pre className="overflow-x-auto rounded-lg bg-muted p-3 text-xs leading-5">
        <code>{source}</code>
      </pre>
    );
  }

  const steps = describe(chart);
  return (
    <figure className="eva-manual-diagram space-y-2" data-testid="manual-diagram">
      <div className="overflow-x-auto rounded-2xl border border-border/70 bg-background/60 p-3">
        <svg
          role="img"
          aria-label={title ?? `Diagrama com ${chart.nodes.length} etapas`}
          viewBox={`0 0 ${chart.width} ${chart.height}`}
          width="100%"
          style={{ maxWidth: chart.width, minWidth: Math.min(chart.width, 520) }}
          className="mx-auto block h-auto text-foreground"
        >
          <defs>
            <marker
              id={markerId}
              viewBox="0 0 10 10"
              refX="9"
              refY="5"
              markerWidth="7"
              markerHeight="7"
              orient="auto-start-reverse"
            >
              <path d="M 0 0 L 10 5 L 0 10 z" className="fill-muted-foreground" />
            </marker>
          </defs>
          {chart.edges.map((edge, index) => (
            <path
              key={`edge-${index}`}
              d={edge.path}
              fill="none"
              className={cn(
                "stroke-muted-foreground/70",
                edge.style === "thick" ? "stroke-[2.5]" : "stroke-[1.4]",
              )}
              strokeDasharray={edge.style === "dotted" ? "4 4" : undefined}
              markerEnd={edge.style === "line" ? undefined : `url(#${markerId})`}
            />
          ))}
          {chart.nodes.map((node) => (
            <g key={node.id}>
              <NodeShape node={node} />
              <text
                x={node.x}
                y={node.y - ((node.lines.length - 1) * 16) / 2}
                textAnchor="middle"
                dominantBaseline="middle"
                className="fill-foreground text-[12px] font-medium"
              >
                {node.lines.map((line, index) => (
                  <tspan key={index} x={node.x} dy={index ? 16 : 0}>
                    {line}
                  </tspan>
                ))}
              </text>
            </g>
          ))}
          {chart.edges
            .filter((edge) => edge.label)
            .map((edge, index) => {
              const width = Math.min(edge.label.length, 28) * 6 + 12;
              return (
                <g key={`label-${index}`}>
                  <rect
                    x={edge.labelX - width / 2}
                    y={edge.labelY - 9}
                    width={width}
                    height={18}
                    rx={9}
                    className="fill-background stroke-border"
                  />
                  <text
                    x={edge.labelX}
                    y={edge.labelY}
                    textAnchor="middle"
                    dominantBaseline="middle"
                    className="fill-muted-foreground text-[10.5px]"
                  >
                    {edge.label.length > 28 ? `${edge.label.slice(0, 27)}…` : edge.label}
                  </text>
                </g>
              );
            })}
        </svg>
      </div>
      <details className="text-xs text-muted-foreground print:hidden">
        <summary className="cursor-pointer select-none">Ver o diagrama em texto</summary>
        <ol className="mt-2 list-decimal space-y-0.5 pl-5">
          {steps.map((step, index) => (
            <li key={index}>{step}</li>
          ))}
        </ol>
      </details>
    </figure>
  );
}
