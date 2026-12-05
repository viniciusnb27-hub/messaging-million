import { AlertCircle, Info, Loader2 } from "lucide-react";
import type { ReactNode } from "react";

export function ErrorNotice({
  title = "Não deu certo",
  children,
}: {
  title?: string;
  children: ReactNode;
}) {
  return (
    <div className="sc-notice sc-notice-error" role="alert">
      <AlertCircle size={20} aria-hidden />
      <div>
        <strong>{title}</strong>
        <span>{children}</span>
      </div>
    </div>
  );
}

export function InfoNotice({ title, children }: { title?: string; children: ReactNode }) {
  return (
    <div className="sc-notice sc-notice-info">
      <Info size={20} aria-hidden />
      <div>
        {title && <strong>{title}</strong>}
        <span>{children}</span>
      </div>
    </div>
  );
}

export function LoadingState({ label }: { label: string }) {
  return (
    <div className="sc-loading" role="status" aria-live="polite">
      <Loader2 size={28} className="sc-spin" aria-hidden />
      <span>{label}</span>
    </div>
  );
}

export function Spinner() {
  return <Loader2 size={18} className="sc-spin" aria-hidden />;
}
