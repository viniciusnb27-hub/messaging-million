import { useEffect, useRef, type ReactNode } from "react";

/**
 * Título de cada etapa. Ao trocar de etapa, o foco vai para o título para que
 * leitores de tela anunciem a nova tela.
 */
export function StepHeading({
  eyebrow,
  title,
  description,
  focusOnMount = false,
}: {
  eyebrow?: string;
  title: string;
  description?: ReactNode;
  focusOnMount?: boolean;
}) {
  const ref = useRef<HTMLHeadingElement>(null);
  useEffect(() => {
    if (focusOnMount) ref.current?.focus();
  }, [focusOnMount]);
  return (
    <div className="sc-step-heading">
      {eyebrow && <p className="sc-eyebrow">{eyebrow}</p>}
      <h1 ref={ref} tabIndex={-1}>
        {title}
      </h1>
      {description && <p className="sc-muted">{description}</p>}
    </div>
  );
}
