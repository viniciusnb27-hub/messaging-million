// Pre-registration on the public site → portal sign-up (20261031150000). The site opens
// /login?cadastro=1#h=<token>, where the token is the single-use handoff EVA issued for this
// person. The fragment never reaches a server; it is removed from the address bar on the first
// render and the token is exchanged once, through the patient BFF, for the name and the mobile
// number the person typed on the site. Nothing is confirmed by it: the phone is still confirmed
// only by the WhatsApp code of the sign-up.
import { patientAuthRequest } from "@/lib/patient-auth-client";
import { patientWhatsAppPhone } from "@/lib/patient-phone-format";

export type PortalHandoffPrefill = { fullName: string; phone: string };

const HANDOFF_HASH = /^#h=([A-Za-z0-9_-]{43})$/;
// Longer than the BFF's own 10 s wait for the database, so a slow answer that already spent the
// token still reaches the sign-up instead of being dropped here.
const REDEEM_TIMEOUT_MS = 15_000;

// Kept per module only between the first render and the exchange, so React Strict Mode (render
// and effects twice) neither loses the token nor redeems it twice. The token is consumed when the
// exchange starts and the cached exchange is dropped once it settles: a later visit to /login in
// the same tab (for example after "Sair" on a shared phone) never sees the previous person's data.
let capturedToken: string | null = null;
const redemptions = new Map<string, Promise<PortalHandoffPrefill | null>>();

/**
 * Reads #h=<token>, removes any #h= fragment from the address bar (history.replaceState, same
 * entry) and returns the token kept for this page. A malformed fragment is removed too.
 */
export function capturePortalHandoffToken(win: Window = window): string | null {
  try {
    const hash = win.location.hash;
    if (hash.startsWith("#h=")) {
      const match = HANDOFF_HASH.exec(hash);
      win.history.replaceState(
        win.history.state,
        "",
        `${win.location.pathname}${win.location.search}`,
      );
      if (match) capturedToken = match[1];
    }
  } catch {
    // No location or history (tests, sandboxed frames): there is nothing to read.
  }
  return capturedToken;
}

/** The answer of /registration/handoff, or null when it is empty or does not fit the wizard. */
export function parsePortalHandoffPrefill(value: unknown): PortalHandoffPrefill | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const { fullName, phone } = value as Record<string, unknown>;
  if (typeof fullName !== "string" || typeof phone !== "string") return null;
  const name = fullName.trim().replace(/\s+/g, " ");
  const whatsapp = patientWhatsAppPhone(phone);
  if (name.length < 3 || name.length > 160 || !/\p{L}/u.test(name) || !whatsapp.ok) return null;
  return { fullName: name, phone: whatsapp.national };
}

/**
 * Exchanges the token once (the same promise for callers while it runs). Any refusal, error or
 * no answer in 15 s is null: the sign-up then opens empty, as without the site.
 */
export function redeemPortalHandoff(token: string): Promise<PortalHandoffPrefill | null> {
  let pending = redemptions.get(token);
  if (!pending) {
    if (capturedToken === token) capturedToken = null;
    let timer: ReturnType<typeof setTimeout> | undefined;
    pending = Promise.race([
      patientAuthRequest<Record<string, unknown>>("/registration/handoff", { token }).then(
        parsePortalHandoffPrefill,
        () => null,
      ),
      new Promise<null>((resolve) => {
        timer = setTimeout(() => resolve(null), REDEEM_TIMEOUT_MS);
      }),
    ]).finally(() => {
      clearTimeout(timer);
      redemptions.delete(token);
    });
    redemptions.set(token, pending);
  }
  return pending;
}

/** Forgets any token and exchange of this page (also used by the tests as a fresh page load). */
export function forgetPortalHandoff() {
  capturedToken = null;
  redemptions.clear();
}
