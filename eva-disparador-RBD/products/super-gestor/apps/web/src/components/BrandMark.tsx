import { useState } from "react";
import type { TenantConfig } from "@yatta/tenant-config";
import { brandInitials } from "../config/branding";

/** Selo da marca do parceiro: logo do tenant ou, sem logo, as iniciais. */
export function BrandMark({
  branding,
  size = "default",
}: {
  branding: TenantConfig["branding"];
  size?: "default" | "large";
}) {
  const [logoFailed, setLogoFailed] = useState(false);
  const className = size === "large" ? "brand-mark brand-mark-large" : "brand-mark";

  if (branding.logoUrl && !logoFailed) {
    return (
      <div className={`${className} brand-mark-logo`}>
        <img
          src={branding.logoUrl}
          alt={`Logo ${branding.shortName}`}
          onError={() => setLogoFailed(true)}
        />
      </div>
    );
  }

  return (
    <div className={className} aria-hidden="true">
      {brandInitials(branding.shortName)}
    </div>
  );
}
