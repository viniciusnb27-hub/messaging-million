import { z } from "zod";
import { resolveGameAssetUrl } from "@/features/mobimedical/gaming/asset-loader";
import type { GameAssetHotspot, GameAssetManifest } from "@/features/mobimedical/gaming/asset-manifest-schema";
import { kitchenMissionExternalId } from "@/features/mobimedical/gaming/mission-definition";
import { createCityRoutes, cityRouteSchema } from "@/features/mobimedical/gaming/city/city-routes";

const resolvedAssetSchema = z.string().min(1);

const cityLayerSchema = z.object({
  id: z.string().min(1),
  label: z.string().min(1),
  artStatus: z.enum(["fallback-composite", "clean-plate-ready"]),
  depth: z.number().min(0).max(1),
  opacity: z.number().min(0).max(1),
  desktopSrc: resolvedAssetSchema,
  mobileSrc: resolvedAssetSchema,
  fallbackSrc: resolvedAssetSchema,
  alt: z.string().min(1),
  className: z.string().min(1).optional(),
}).strict();

const cityHotspotSchema = z.object({
  id: z.string().min(1),
  label: z.string().min(1),
  x: z.number().min(0).max(100),
  y: z.number().min(0).max(100),
  available: z.boolean(),
  route: cityRouteSchema,
  ctaLabel: z.string().min(1),
}).strict();

export const citySceneSchema = z.object({
  id: z.literal("mobimedical-city"),
  title: z.string().min(1),
  ariaLabel: z.string().min(1),
  artNotice: z.string().min(1),
  initialAvatarPosition: z.object({
    x: z.number().min(0).max(100),
    y: z.number().min(0).max(100),
  }).strict(),
  layers: z.array(cityLayerSchema).min(1),
  hotspots: z.array(cityHotspotSchema).min(1),
}).strict();

export type CityScene = z.infer<typeof citySceneSchema>;
export type CitySceneLayer = z.infer<typeof cityLayerSchema>;
export type CitySceneHotspot = z.infer<typeof cityHotspotSchema>;

function resolveHotspotRoute(hotspot: GameAssetHotspot, missionExternalId: string) {
  const routes = createCityRoutes(missionExternalId);
  return hotspot.id === "restaurants" ? routes.restaurants : routes.hub;
}

function normalizeHotspot(hotspot: GameAssetHotspot, missionExternalId: string): CitySceneHotspot {
  return cityHotspotSchema.parse({
    id: hotspot.id,
    label: hotspot.label,
    x: hotspot.x,
    y: hotspot.y,
    available: hotspot.available,
    route: resolveHotspotRoute(hotspot, missionExternalId),
    ctaLabel: hotspot.id === "restaurants"
      ? "Entrar no distrito Restaurantes"
      : `Abrir distrito ${hotspot.label}`,
  });
}

export function buildCitySceneModel(
  manifest: GameAssetManifest,
  missionExternalId = kitchenMissionExternalId
) {
  const city = manifest.scenes.city;

  return citySceneSchema.parse({
    id: "mobimedical-city",
    title: "Operação Cuidado Real",
    ariaLabel: "Cidade 2.5D da Operação Cuidado Real",
    artNotice: "Fallback temporário; clean plate e layers ainda aguardam aprovação",
    initialAvatarPosition: { x: 47, y: 67 },
    layers: [
      {
        id: "city-fallback-plate",
        label: "Composição temporária da cidade",
        artStatus: "fallback-composite",
        depth: 0.18,
        opacity: 1,
        desktopSrc: resolveGameAssetUrl(manifest, city.hybrid.desktopBackground),
        mobileSrc: resolveGameAssetUrl(manifest, city.hybrid.mobileBackground),
        fallbackSrc: resolveGameAssetUrl(manifest, city.hybrid.desktopFallback),
        alt: "Cidade noturna com distritos de restaurantes, logística, indústria, saúde e serviços",
      },
    ],
    hotspots: city.hotspots.map((hotspot) => normalizeHotspot(hotspot, missionExternalId)),
  });
}
