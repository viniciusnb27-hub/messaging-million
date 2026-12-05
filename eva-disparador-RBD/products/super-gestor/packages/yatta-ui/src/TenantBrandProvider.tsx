import { useEffect, type CSSProperties, type ReactNode } from "react";

export interface TenantBrand {
  primaryColor: string;
  secondaryColor: string;
  accentColor: string;
  backgroundColor: string;
}

export function TenantBrandProvider({
  brand,
  children,
}: {
  brand: TenantBrand;
  children: ReactNode;
}) {
  useEffect(() => {
    const root = document.documentElement;
    root.style.setProperty("--tenant-primary", brand.primaryColor);
    root.style.setProperty("--tenant-secondary", brand.secondaryColor);
    root.style.setProperty("--tenant-accent", brand.accentColor);
    root.style.setProperty("--tenant-background", brand.backgroundColor);
  }, [brand]);

  const style = {
    "--tenant-primary": brand.primaryColor,
    "--tenant-secondary": brand.secondaryColor,
    "--tenant-accent": brand.accentColor,
    "--tenant-background": brand.backgroundColor,
  } as CSSProperties;

  return (
    <div style={style} data-yatta-theme="tenant">
      {children}
    </div>
  );
}
