import { Lock } from "lucide-react";
import { Link } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { EmptyState } from "@/components/eva/primitives";

/**
 * Shown in place of an owner-only screen when the runtime does not confirm the
 * caller as the C-Level owner. Replaces silent redirects so the person knows
 * why the screen did not open.
 */
export function OwnerOnlyNotice({ title = "Acesso restrito ao proprietário" }: { title?: string }) {
  return (
    <div className="pb-10">
      <EmptyState
        icon={Lock}
        title={title}
        description="Esta área só abre para o proprietário confirmado da empresa. Se você precisa deste acesso, fale com quem administra a EVA."
        action={
          <Button asChild variant="outline">
            <Link to="/sistema">Voltar ao Sistema EVA</Link>
          </Button>
        }
      />
    </div>
  );
}
