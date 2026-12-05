import { Card, EmptyState } from "../ui";
import { StatusBadge } from "../StatusBadge";
import { dateTimeBR, rentalTimelineTypeLabel } from "./rental-labels";
import type { RentalTimelineEvent } from "./rental-types";

export function RentalTimelineCard({ events }: { events: RentalTimelineEvent[] }) {
  const sorted = [...events].sort((left, right) => right.occurredAt.localeCompare(left.occurredAt));
  return (
    <Card
      title="Linha do tempo"
      description="Tudo o que aconteceu no contrato, do mais recente ao mais antigo."
    >
      {sorted.length === 0 ? (
        <EmptyState
          title="Sem eventos"
          description="Os eventos aparecem conforme a operação acontece."
        />
      ) : (
        <ol className="timeline rental-timeline">
          {sorted.map((event) => (
            <li key={event.id}>
              <span>{dateTimeBR(event.occurredAt)}</span>
              <div>
                <StatusBadge status={rentalTimelineTypeLabel(event.type)} /> {event.summary}
              </div>
            </li>
          ))}
        </ol>
      )}
    </Card>
  );
}
