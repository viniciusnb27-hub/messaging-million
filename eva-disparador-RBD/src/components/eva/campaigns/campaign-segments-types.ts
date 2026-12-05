import { useMutation, useQueryClient } from "@tanstack/react-query";
import {
  campaignLiveQueryKey,
  controlCampaignSegment,
  type CampaignSegmentLive,
  type CampaignSegmentName,
  type CampaignSegmentStatus,
} from "@/lib/eva/campaign-launch-client";

/** Formato de `eva_campaign_live().segments` (contrato campanha-segmentos); a fonte é o cliente. */
export type { CampaignSegmentLive, CampaignSegmentStatus };
export type CampaignSegmentKey = CampaignSegmentName;
export type CampaignSegmentAction = "start" | "pause";
export type CampaignSegmentTarget = CampaignSegmentKey | "all";

export type CampaignSegmentControl = (
  segmento: CampaignSegmentTarget,
  action: CampaignSegmentAction,
) => Promise<unknown>;

/** Lê `segments` do painel ao vivo; vazio quando a campanha não usa segmentos. */
export function liveSegments(live: unknown): CampaignSegmentLive[] {
  const list = (live as { segments?: unknown } | null | undefined)?.segments;
  return Array.isArray(list) ? (list as CampaignSegmentLive[]) : [];
}

/** Inicia ou pausa um segmento (ou os três) e atualiza o painel ao vivo. */
export function useCampaignSegmentControl(campaignId: string) {
  const queryClient = useQueryClient();
  const mutation = useMutation({
    mutationFn: (input: { segmento: CampaignSegmentTarget; action: CampaignSegmentAction }) =>
      controlCampaignSegment(campaignId, input.segmento, input.action),
    onSettled: () => {
      void queryClient.invalidateQueries({ queryKey: campaignLiveQueryKey(campaignId) });
      void queryClient.invalidateQueries({ queryKey: ["eva", "campaigns"] });
    },
  });
  const onControl: CampaignSegmentControl = (segmento, action) =>
    mutation.mutateAsync({ segmento, action });
  return { onControl, busy: mutation.isPending };
}
