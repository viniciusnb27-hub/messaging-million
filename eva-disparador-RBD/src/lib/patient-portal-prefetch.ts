export const loadPatientPortal = () => import("@/pages/ClientHealthPortalPage");

let portalPrefetched = false;

/**
 * The portal chunk used to start downloading only after the session check
 * answered. On the patient host it now downloads alongside that check (portal
 * address) or once the login screen is idle, so the home opens right away.
 */
export function prefetchPatientPortal(pathname: string) {
  if (typeof window === "undefined" || portalPrefetched) return;
  portalPrefetched = true;
  const load = () => void loadPatientPortal().catch(() => undefined);
  if (pathname === "/cliente/saude") load();
  else if (pathname === "/login") window.setTimeout(load, 1500);
}
