import { describe, expect, it } from "vitest";
import { createCityRoutes, getCityRouteHref, resolveCitySurface } from "./city-routes";

describe("city routes", () => {
  it("keeps desktop and mobile travel paths normalized", () => {
    const route = createCityRoutes("cozinha-nao-pode-parar").restaurants;

    for (const point of [...route.desktop, ...route.mobile]) {
      expect(point.x).toBeGreaterThanOrEqual(0);
      expect(point.x).toBeLessThanOrEqual(100);
      expect(point.y).toBeGreaterThanOrEqual(0);
      expect(point.y).toBeLessThanOrEqual(100);
    }
    expect(route.desktop).not.toEqual(route.mobile);
  });

  it("resolves the mission route consistently across surfaces", () => {
    const route = createCityRoutes("cozinha-nao-pode-parar").restaurants;

    expect(getCityRouteHref(route, resolveCitySurface(false))).toBe("/app/gaming/missoes/cozinha-nao-pode-parar");
    expect(getCityRouteHref(route, resolveCitySurface(true))).toBe("/app/gaming/missoes/cozinha-nao-pode-parar");
  });
});
