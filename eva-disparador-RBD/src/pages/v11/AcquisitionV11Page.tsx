import { useState } from "react";
import { PageHeader } from "@/components/eva";
import { AdsPerformancePanel } from "@/components/eva/ads/AdsPerformancePanel";
import { TrackingLinksTool } from "@/components/eva/ads/TrackingLinksTool";
import { FunilCampanhaPanel } from "@/components/eva/ads/FunilCampanhaPanel";
import { StalledLeadsPanel } from "@/components/eva/ads/StalledLeadsPanel";
import { MetaAdsPanel } from "@/components/eva/MetaAdsPanel";
import { OwnerOnlyNotice } from "@/components/eva/OwnerOnlyNotice";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { hasEvaV11Capability } from "@/lib/eva/v11/runtime";
import { useAuthStore } from "@/stores/authStore";

type AcquisitionTab = "painel" | "meta" | "links" | "parados";

/**
 * Aquisição = painel de gestão de anúncios. As conexões (Meta, Google, pixel, site) ficam em
 * Integrações; a lista de contatos fica no Comercial/CRM.
 */
export default function AcquisitionV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const { user } = useAuthStore();
  const [tab, setTab] = useState<AcquisitionTab>("painel");
  const allowed =
    Boolean(context) &&
    (context?.ownerCLevel === true || hasEvaV11Capability(context, "campaigns:manage"));

  if (runtime.isLoading) return <V11ReadModelLoading />;
  if (!allowed) return <OwnerOnlyNotice />;

  return (
    <div className="space-y-5 pb-10" data-testid="acquisition-page">
      <PageHeader
        eyebrow="Comercial"
        title="Aquisição"
        description="Quanto os anúncios custam, quantos contatos e vendas trazem e o retorno de cada canal."
      />
      <Tabs value={tab} onValueChange={(v) => setTab(v as AcquisitionTab)}>
        <TabsList aria-label="Seções de Aquisição" className="h-auto w-full flex-wrap sm:w-auto">
          <TabsTrigger value="painel" className="min-h-9 flex-1 sm:flex-none">
            Painel
          </TabsTrigger>
          <TabsTrigger value="meta" className="min-h-9 flex-1 sm:flex-none">
            Campanhas Meta
          </TabsTrigger>
          <TabsTrigger value="links" className="min-h-9 flex-1 sm:flex-none">
            Links de rastreio
          </TabsTrigger>
          <TabsTrigger value="parados" className="min-h-9 flex-1 sm:flex-none">
            Contatos parados
          </TabsTrigger>
        </TabsList>
        <TabsContent value="painel" className="mt-4 space-y-5">
          <FunilCampanhaPanel empresaId={context?.empresaId} />
          <AdsPerformancePanel empresaId={context?.empresaId} userId={user?.id} />
        </TabsContent>
        <TabsContent value="meta" className="mt-4" data-testid="acq-meta-ads">
          <MetaAdsPanel empresaId={context?.empresaId} />
        </TabsContent>
        <TabsContent value="links" className="mt-4">
          <TrackingLinksTool />
        </TabsContent>
        <TabsContent value="parados" className="mt-4" data-testid="acq-stalled-leads">
          <StalledLeadsPanel empresaId={context?.empresaId} />
        </TabsContent>
      </Tabs>
    </div>
  );
}
