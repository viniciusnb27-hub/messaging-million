import { Link } from "react-router-dom";
import { cn } from "@/lib/utils";
import { evaBrandAssets, type EvaBrandAsset } from "@/components/eva/assets";

type BrandMarkProps = {
  compact?: boolean;
  href?: string;
  subtitle?: string;
  label?: string;
  asset?: EvaBrandAsset;
  className?: string;
};

export function BrandMark({
  compact = false,
  href = "/",
  subtitle = "Ecossistema de Vendas Autônomas",
  label = "EVA",
  asset = compact ? "favicon" : "wordmarkWhite",
  className,
}: BrandMarkProps) {
  const source = evaBrandAssets[asset];

  return (
    <Link
      to={href}
      aria-label={`${label} - início`}
      className={cn(
        "group inline-flex items-center gap-3 outline-none focus-visible:ring-2 focus-visible:ring-ring",
        className,
      )}
    >
      <span
        className={cn(
          "grid shrink-0 place-items-center overflow-hidden border border-white/10 bg-white/[0.04] shadow-[0_18px_48px_rgba(0,0,0,0.3)] backdrop-blur-xl transition group-hover:border-white/20",
          compact ? "size-11 rounded-[1rem]" : "size-14 rounded-[1.25rem] sm:size-16",
        )}
      >
        <img
          src={source}
          alt=""
          className={cn("h-full w-full object-contain", compact ? "p-1.5" : "p-2")}
          draggable={false}
        />
      </span>
      {!compact ? (
        <span className="min-w-0">
          <span className="block text-[0.7rem] font-semibold uppercase tracking-[0.28em] text-primary/90">
            {label}
          </span>
          <span className="mt-1 block text-sm leading-5 text-muted-foreground">{subtitle}</span>
        </span>
      ) : null}
    </Link>
  );
}
