import { z } from "zod";
import { kitchenMissionExternalId } from "@/features/mobimedical/gaming/mission-definition";

export const citySurfaceSchema = z.enum(["desktop", "mobile"]);

export const cityRouteSchema = z.object({
  id: z.enum(["hub", "restaurants"]),
  label: z.string().min(1),
  normalizedHref: z.string().startsWith("/"),
  desktopHref: z.string().startsWith("/"),
  mobileHref: z.string().startsWith("/"),
  prefetchHref: z.string().startsWith("/"),
  durationMs: z.number().int().positive(),
  desktop: z.array(z.object({
    x: z.number().min(0).max(100),
    y: z.number().min(0).max(100),
    scale: z.number().positive(),
    rotation: z.number(),
  }).strict()).min(2),
  mobile: z.array(z.object({
    x: z.number().min(0).max(100),
    y: z.number().min(0).max(100),
    scale: z.number().positive(),
    rotation: z.number(),
  }).strict()).min(2),
}).strict();

export type CitySurface = z.infer<typeof citySurfaceSchema>;
export type CityRoute = z.infer<typeof cityRouteSchema>;

export type CityRouteMap = {
  hub: CityRoute;
  restaurants: CityRoute;
};

export function createCityRoutes(missionExternalId = kitchenMissionExternalId): CityRouteMap {
  const restaurantsHref = `/app/gaming/missoes/${missionExternalId}`;

  return {
    hub: cityRouteSchema.parse({
      id: "hub",
      label: "Central do gaming",
      normalizedHref: "/app/gaming",
      desktopHref: "/app/gaming",
      mobileHref: "/app/gaming",
      prefetchHref: "/app/gaming",
      durationMs: 500,
      desktop: [
        { x: 47, y: 67, scale: 1, rotation: 0 },
        { x: 47, y: 67, scale: 1, rotation: 0 },
      ],
      mobile: [
        { x: 50, y: 70, scale: 1, rotation: 0 },
        { x: 50, y: 70, scale: 1, rotation: 0 },
      ],
    }),
    restaurants: cityRouteSchema.parse({
      id: "restaurants",
      label: "Distrito Restaurantes",
      normalizedHref: restaurantsHref,
      desktopHref: restaurantsHref,
      mobileHref: restaurantsHref,
      prefetchHref: restaurantsHref,
      durationMs: 2300,
      desktop: [
        { x: 47, y: 67, scale: 1, rotation: -12 },
        { x: 41, y: 64, scale: 0.96, rotation: -24 },
        { x: 34, y: 61, scale: 0.9, rotation: -38 },
        { x: 26, y: 58, scale: 0.82, rotation: -52 },
        { x: 18, y: 56, scale: 0.75, rotation: -58 },
      ],
      mobile: [
        { x: 50, y: 70, scale: 1, rotation: -8 },
        { x: 43, y: 66, scale: 0.94, rotation: -22 },
        { x: 34, y: 61, scale: 0.86, rotation: -38 },
        { x: 24, y: 57, scale: 0.78, rotation: -52 },
      ],
    }),
  };
}

export function getCityRouteHref(route: CityRoute, surface: CitySurface) {
  return surface === "mobile" ? route.mobileHref : route.desktopHref;
}

export function resolveCitySurface(isMobile: boolean): CitySurface {
  return citySurfaceSchema.parse(isMobile ? "mobile" : "desktop");
}

export function getCurrentCitySurface() {
  return resolveCitySurface(typeof window !== "undefined" && window.matchMedia("(max-width: 767px)").matches);
}
