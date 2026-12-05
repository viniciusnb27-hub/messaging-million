import "server-only";

import type { AcademySession } from "@/lib/auth/central-types";

function parsePilotIds() {
  return new Set(
    (process.env.MOBIMEDICAL_GAMING_PILOT_USER_IDS ?? "")
      .split(",")
      .map((value) => value.trim())
      .filter(Boolean)
  );
}

export function canAccessMobiMedicalGaming(session: AcademySession) {
  if (process.env.NODE_ENV !== "production") return true;
  if (session.access.isRootAdmin) return true;
  if (process.env.MOBIMEDICAL_GAMING_ENABLED === "true") return true;
  return parsePilotIds().has(session.user.id);
}
