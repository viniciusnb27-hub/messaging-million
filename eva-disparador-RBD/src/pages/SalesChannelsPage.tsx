import { CalendarCheck, ChevronRight, Inbox, Mail, UserCheck } from "lucide-react";
import { Link } from "react-router-dom";
import { PageHeader } from "@/components/eva";
import { isHiddenWorkspaceHref } from "@/lib/eva/v11/hidden-workspaces";

const channels = [
  {
    value: "whatsapp",
    href: "/inbox",
    icon: Inbox,
    title: "Conversas pelo WhatsApp",
    description:
      "Atenda contatos, acompanhe respostas e mantenha as conversas da equipe em um unico lugar.",
  },
  {
    value: "email",
    href: "/emails",
    icon: Mail,
    title: "Campanhas e e-mails",
    description:
      "Crie, acompanhe e mantenha as comunicacoes por e-mail dentro da mesma operacao comercial.",
  },
  {
    value: "appointments",
    href: "/appointments",
    icon: CalendarCheck,
    title: "Agendamentos",
    description: "Acompanhe confirmacoes, lembretes e os proximos atendimentos da operacao.",
  },
  {
    value: "transferred",
    href: "/inbox?aba=transferencias",
    icon: UserCheck,
    title: "Transferidos",
    description: "Revise os contatos transferidos para atendimento humano ou para outra equipe.",
  },
];

export default function SalesChannelsPage() {
  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Operação comercial"
        title="Canais de Venda"
        description="Centralize os canais de relacionamento e acompanhe cada contato pelo meio certo."
      />

      <section className="rounded-3xl border border-border/70 bg-card/40 p-4 sm:p-6">
        <div className="mb-5">
          <h2 className="text-lg font-semibold text-foreground">Escolha um canal</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            Selecione o card para abrir a area de trabalho correspondente.
          </p>
        </div>

        <div className="grid gap-4 md:grid-cols-2">
          {channels
            .filter((channel) => !isHiddenWorkspaceHref(channel.href))
            .map((channel) => {
              const Icon = channel.icon;

              return (
                <Link
                  key={channel.value}
                  to={channel.href}
                  aria-label={`Abrir ${channel.title}`}
                  className="group relative flex min-h-48 flex-col justify-between overflow-hidden rounded-2xl border border-border/70 bg-background/45 p-5 transition duration-200 hover:-translate-y-0.5 hover:border-primary/60 hover:bg-primary/[0.07] focus:outline-none focus:ring-2 focus:ring-primary focus:ring-offset-2 focus:ring-offset-background"
                >
                  <span className="absolute inset-x-0 top-0 h-1 origin-left scale-x-0 bg-primary transition-transform duration-200 group-hover:scale-x-100 group-focus-visible:scale-x-100" />
                  <span className="grid size-12 place-items-center rounded-2xl border border-primary/25 bg-primary/10 text-primary transition group-hover:bg-primary group-hover:text-primary-foreground">
                    <Icon className="size-6" />
                  </span>
                  <span className="mt-5">
                    <span className="block text-lg font-semibold text-foreground">
                      {channel.title}
                    </span>
                    <span className="mt-2 block text-sm leading-6 text-muted-foreground">
                      {channel.description}
                    </span>
                  </span>
                  <span className="mt-5 inline-flex items-center gap-1.5 text-sm font-semibold text-primary">
                    Selecionar canal
                    <ChevronRight className="size-4 transition-transform group-hover:translate-x-1" />
                  </span>
                </Link>
              );
            })}
        </div>
      </section>
    </div>
  );
}
