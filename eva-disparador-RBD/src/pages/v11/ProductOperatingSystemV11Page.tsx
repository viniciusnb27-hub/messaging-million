import { useQueries, useQuery } from "@tanstack/react-query";
import { Suspense, lazy, type ReactNode } from "react";
import {
  ArrowLeft,
  ArrowRight,
  GraduationCap,
  HeartPulse,
  Layers3,
  Shield,
  Store,
  UtensilsCrossed,
  type LucideIcon,
} from "lucide-react";
import { Link, useSearchParams } from "react-router-dom";
import { EmptyState, GlassCard, PageHeader, StatusBadge } from "@/components/eva";
import { ClinicCourtesyImportBatch } from "@/components/eva/ClinicCourtesyImportBatch";
import { ClinicDegustacaoSettingsCard } from "@/components/eva/ClinicDegustacaoSettingsCard";
import { LsxReferenceReadOnly } from "@/components/eva/LsxReferenceReadOnly";
import { Button } from "@/components/ui/button";
import { MOBIPEDIDOS_PUBLIC_BASE_URL } from "@/lib/eva/mobipedidos-backoffice";
import { fetchEvaProductByCode, type EvaProduct } from "@/lib/eva/operating-core";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  EVA_PORTFOLIO_PRODUCTS,
  cruzeiroLifeFacts,
  getEvaPortfolioProduct,
  type EvaPortfolioProductCode,
} from "@/lib/eva/product-portfolio";
import {
  productBlocks,
  productCodeFromSlug,
  productSettingHref,
  type ProductSettingCard,
} from "@/lib/eva/product-settings";

const MobiMedicalPlansV11Page = lazy(() => import("@/pages/v11/MobiMedicalPlansV11Page"));
const AcademyAdminV11Page = lazy(() => import("@/pages/v11/AcademyAdminV11Page"));

export type EvaProductCode = EvaPortfolioProductCode;

const PRODUCT_ICONS: Record<EvaPortfolioProductCode, LucideIcon> = {
  MOBIMEDICAL: HeartPulse,
  MOBIPEDIDOS: UtensilsCrossed,
  FREEMOBI: Store,
  CRUZEIRO_LIFE: Shield,
  ACADEMY: GraduationCap,
};

/** Not informed is shown as such: the screen never guesses a missing fact. */
const NOT_INFORMED = "Ainda não informado";

function productStatusLabel(status: EvaProduct["status"] | string | null | undefined) {
  switch (status) {
    case "active":
      return "Ativo";
    case "suspended":
      return "Suspenso";
    case "retired":
      return "Encerrado";
    default:
      return "Em preparação";
  }
}

function statusTone(status: string | null | undefined) {
  if (status === "active") return "success" as const;
  if (status === "suspended") return "danger" as const;
  return "warning" as const;
}

function useProduct(code: EvaPortfolioProductCode) {
  return useQuery({
    queryKey: ["eva-business-product", code],
    queryFn: () => fetchEvaProductByCode(code),
    staleTime: 30_000,
    retry: false,
  });
}

export default function ProductOperatingSystemV11Page({
  productCode,
}: {
  productCode?: EvaProductCode;
}) {
  const [params] = useSearchParams();
  const code = productCode ?? productCodeFromSlug(params.get("produto"));
  return code ? <ProductPage code={code} setting={params.get("ajuste")} /> : <ProductsGrid />;
}

/* ------------------------------------------------------------------ */
/* Grade de produtos                                                   */
/* ------------------------------------------------------------------ */

function ProductsGrid() {
  const queries = useQueries({
    queries: EVA_PORTFOLIO_PRODUCTS.map((product) => ({
      queryKey: ["eva-business-product", product.code],
      queryFn: () => fetchEvaProductByCode(product.code),
      staleTime: 30_000,
      retry: false,
    })),
  });
  return (
    <div className="space-y-6 pb-10">
      <PageHeader eyebrow="Produtos" title="Produtos" />
      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-3" aria-label="Produtos da EVA">
        {EVA_PORTFOLIO_PRODUCTS.map((product, index) => {
          const Icon = PRODUCT_ICONS[product.code];
          const status = queries[index]?.data?.status;
          return (
            <Link
              key={product.code}
              to={productSettingHref(product.code)}
              data-testid={`produto-${product.code.toLowerCase()}`}
              className="group block rounded-[1.75rem] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary"
            >
              <GlassCard className="flex h-full min-h-[9rem] flex-col gap-4 p-5 transition-colors group-hover:border-primary/40">
                <div className="flex items-start justify-between gap-3">
                  <div className="grid size-11 shrink-0 place-items-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
                    <Icon className="size-5" />
                  </div>
                  <StatusBadge tone={statusTone(status)}>{productStatusLabel(status)}</StatusBadge>
                </div>
                <div className="min-w-0 flex-1">
                  <h2 className="text-lg font-semibold">{product.name}</h2>
                  <p className="mt-1 text-sm text-muted-foreground">{product.description}</p>
                </div>
                <span className="inline-flex items-center gap-1 text-sm font-medium text-primary">
                  Abrir ajustes
                  <ArrowRight className="size-4 transition-transform group-hover:translate-x-0.5" />
                </span>
              </GlassCard>
            </Link>
          );
        })}
      </section>
    </div>
  );
}

/* ------------------------------------------------------------------ */
/* Página do produto                                                   */
/* ------------------------------------------------------------------ */

function ProductPage({ code, setting }: { code: EvaPortfolioProductCode; setting: string | null }) {
  const product = useProduct(code);
  const name = getEvaPortfolioProduct(code)?.name ?? code;
  const status = product.data?.status;
  const blocks = productBlocks(code);
  const open = setting
    ? blocks.flatMap((block) => block.cards).find((card) => card.key === setting && card.edit)
    : undefined;

  if (open) {
    return (
      <div className="space-y-6 pb-10">
        <Link
          to={productSettingHref(code)}
          className="inline-flex items-center gap-1.5 text-sm font-medium text-primary hover:underline"
        >
          <ArrowLeft className="size-4" />
          {name}
        </Link>
        <PageHeader eyebrow={name} title={open.title} description={open.description} />
        <SettingEditor card={open} product={product.data ?? null} failed={product.isError} />
      </div>
    );
  }

  const empty = blocks.every((block) => block.cards.length === 0);
  return (
    <div className="space-y-8 pb-10">
      <div className="space-y-3">
        <Link
          to="/produtos"
          className="inline-flex items-center gap-1.5 text-sm font-medium text-primary hover:underline"
        >
          <ArrowLeft className="size-4" />
          Produtos
        </Link>
        <PageHeader
          eyebrow="Produtos"
          title={name}
          description={getEvaPortfolioProduct(code)?.description}
          actions={
            <StatusBadge tone={statusTone(status)}>{productStatusLabel(status)}</StatusBadge>
          }
        />
      </div>
      {product.isError ? (
        <p role="alert" className="text-sm text-destructive">
          Não foi possível carregar o estado deste produto agora. Atualize a página para tentar de
          novo.
        </p>
      ) : null}
      {empty ? (
        <EmptyState
          icon={Layers3}
          title="Ajustes em preparação"
          description="Este produto ainda não tem ajustes liberados. Eles aparecem aqui assim que estiverem prontos."
        />
      ) : null}
      {blocks
        .filter((block) => block.cards.length > 0)
        .map((block) => (
          <section key={block.key} aria-labelledby={`bloco-${block.key}`} className="space-y-3">
            <div>
              <h2 id={`bloco-${block.key}`} className="text-base font-semibold">
                {block.title}
              </h2>
              <p className="text-sm text-muted-foreground">{block.description}</p>
            </div>
            <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
              {block.cards.map((card) => (
                <SettingLink key={card.key} code={code} card={card} />
              ))}
            </div>
          </section>
        ))}
    </div>
  );
}

function SettingLink({ code, card }: { code: EvaPortfolioProductCode; card: ProductSettingCard }) {
  const to = card.edit ? productSettingHref(code, card.key) : (card.to ?? "/produtos");
  return (
    <Link
      to={to}
      data-testid={`ajuste-${card.key}`}
      className="group block rounded-[1.75rem] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary"
    >
      <GlassCard className="flex h-full min-h-[6.5rem] items-center gap-3 p-4 transition-colors group-hover:border-primary/40 sm:p-5">
        <div className="min-w-0 flex-1">
          <h3 className="font-semibold">{card.title}</h3>
          <p className="mt-1 text-sm text-muted-foreground">{card.description}</p>
        </div>
        <ArrowRight className="size-4 shrink-0 text-muted-foreground transition-transform group-hover:translate-x-0.5" />
      </GlassCard>
    </Link>
  );
}

/* ------------------------------------------------------------------ */
/* Editores (um lugar só para cada ajuste)                             */
/* ------------------------------------------------------------------ */

function SettingEditor({
  card,
  product,
  failed,
}: {
  card: ProductSettingCard;
  product: EvaProduct | null;
  failed: boolean;
}) {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const fallback = <p className="text-sm text-muted-foreground">Carregando…</p>;
  let content: ReactNode = null;
  switch (card.edit) {
    case "planos":
      content = (
        <Suspense fallback={fallback}>
          <MobiMedicalPlansV11Page embedded />
        </Suspense>
      );
      break;
    case "degustacao":
      content =
        empresaId && runtime.data?.ownerCLevel === true ? (
          <ClinicDegustacaoSettingsCard empresaId={empresaId} />
        ) : (
          <p className="text-sm text-muted-foreground">Só a Diretoria altera a degustação.</p>
        );
      break;
    case "cortesia":
      content = empresaId ? (
        <div className="space-y-4">
          <p className="text-sm text-muted-foreground">
            Para ligar ou desligar a cortesia de um paciente, abra a ficha dele em{" "}
            <Link to="/crm/clientes" className="text-primary underline">
              Clientes
            </Link>
            .
          </p>
          <ClinicCourtesyImportBatch empresaId={empresaId} />
        </div>
      ) : null;
      break;
    case "lsx":
      // Só leitura: o custo por vida mora no cartão do fornecedor (Integrações → LSX).
      content = <LsxReferenceReadOnly empresaId={empresaId} />;
      break;
    case "academy":
      content = (
        <Suspense fallback={fallback}>
          <AcademyAdminV11Page embedded />
        </Suspense>
      );
      break;
    case "pedidos":
      content = <PedidosSettings product={product} error={failed} />;
      break;
    case "cruzeiro":
      content = <CruzeiroLifeFacts product={product} />;
      break;
    default:
      content = null;
  }
  return <div data-testid={`editor-${card.key}`}>{content}</div>;
}

function PedidosSettings({ product, error }: { product: EvaProduct | null; error: boolean }) {
  const registryAvailable = Boolean(product) && !error;
  return (
    <GlassCard className="space-y-3 p-5" as="section">
      <div className="grid gap-2 text-sm sm:grid-cols-3">
        <Fact label="Endereço público" value={MOBIPEDIDOS_PUBLIC_BASE_URL} />
        <Fact
          label="Plano e uso"
          value={
            registryAvailable
              ? product?.billing_enabled
                ? "Cobrança ligada"
                : "Cobrança desligada"
              : "Sem informação"
          }
        />
        <Fact
          label="Integração EVA"
          value={registryAvailable ? productStatusLabel(product?.status) : "Sem informação"}
        />
      </div>
      <div className="flex flex-wrap items-center gap-3">
        <Button asChild size="sm" className="min-h-11">
          <Link to="/mobipedidos">Abrir gestão MobiPedidos</Link>
        </Button>
        <p className="text-xs leading-5 text-muted-foreground">
          O que ainda não foi cadastrado aparece como “ainda não informado”.
        </p>
      </div>
    </GlassCard>
  );
}

function CruzeiroLifeFacts({ product }: { product: EvaProduct | null }) {
  if (!product) return <p className="text-sm text-muted-foreground">Sem informação.</p>;
  const facts = cruzeiroLifeFacts(product.metadata);
  return (
    <GlassCard className="space-y-3 p-5" as="section">
      <p className="text-sm text-muted-foreground">
        Plano de luto da Luto Cruzeiro do Sul. Mensagens, cobrança e telemedicina só saem da EVA
        quando o dono ligar.
      </p>
      <div className="grid gap-2 text-sm sm:grid-cols-2">
        <Fact label="Empresa no GestorFlow" value={facts.company} />
        <Fact label="Mensagens" value={facts.messages} />
        <Fact label="Cobrança" value={facts.billing} />
        <Fact label="Telemedicina" value={facts.telemedicine} />
      </div>
      <Link
        to="/documentacao/cruzeiro-life-pendencias"
        className="block text-sm text-primary underline"
      >
        Perguntas em aberto com o cliente
      </Link>
    </GlassCard>
  );
}

function Fact({ label, value }: { label: string; value: string }) {
  return (
    <div className="rounded-xl border border-border/70 p-3">
      <p className="text-xs text-muted-foreground">{label}</p>
      <p className="mt-1 font-medium">{value}</p>
    </div>
  );
}
