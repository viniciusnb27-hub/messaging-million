"use client";

import Image from "next/image";
import Link from "next/link";
import { usePathname } from "next/navigation";
import {
  Bell,
  Bot,
  Gamepad2,
  GraduationCap,
  Home,
  Menu,
  Search,
  Settings2,
  Target,
  User,
} from "lucide-react";
import { Avatar, AvatarFallback } from "@/components/ui/avatar";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  Sheet,
  SheetContent,
  SheetDescription,
  SheetHeader,
  SheetTitle,
  SheetTrigger,
} from "@/components/ui/sheet";
import { getLeadAccess } from "@/lib/rules/scoring";
import type { Seller } from "@/lib/types";
import { cn } from "@/lib/utils";
import { SessionSellerProvider } from "@/components/yatta/session-context";

const immersiveNav = [
  { href: "/app/dashboard", label: "Início", icon: Home },
  { href: "/app/training", label: "Aprendizado", icon: GraduationCap },
  { href: "/app/simulations", label: "Simulações", icon: Bot },
  { href: "/app/gaming", label: "Gaming", icon: Gamepad2, gaming: true },
  { href: "/app/leads", label: "Leads", icon: Target },
  { href: "/app/profile", label: "Perfil", icon: User },
];

const mobileNav = [
  { href: "/app/dashboard", label: "Início", icon: Home },
  { href: "/app/training", label: "Aprender", icon: GraduationCap },
  { href: "/app/simulations", label: "Simular", icon: Bot },
  { href: "/app/leads", label: "Leads", icon: Target },
  { href: "/app/profile", label: "Perfil", icon: User },
];

function LogoMark({ compact = false }: { compact?: boolean }) {
  const imageWidth = compact ? 31 : 48;
  const imageHeight = compact ? 20 : 31;

  return (
    <Link
      href="/app/dashboard"
      aria-label="MobiMedical Academy início"
      className={cn(
        "flex items-center justify-center rounded-[28px] border border-[#31C8CE]/22 bg-[#06172C]/85 shadow-[0_0_60px_rgba(49,200,206,0.12)]",
        compact ? "size-14" : "size-[86px]"
      )}
    >
      <Image
        src="/brands/mobimedical/simbolo.png"
        alt="MobiMedical"
        width={imageWidth}
        height={imageHeight}
        className="h-auto w-auto"
        priority
      />
    </Link>
  );
}

function MobileBrand() {
  return (
    <Link href="/app/dashboard" aria-label="MobiMedical Academy - inicio" className="flex min-w-0 items-center gap-2 rounded-xl px-1 py-1">
      <span className="grid size-8 shrink-0 place-items-center rounded-xl border border-[#31C8CE]/25 bg-[#00A5BD]/12">
        <Image src="/brands/mobimedical/simbolo.png" alt="" width={20} height={13} className="h-auto w-auto" priority />
      </span>
      <span className="hidden text-sm font-semibold tracking-[0.01em] text-white min-[440px]:inline">MobiMedical</span>
    </Link>
  );
}

function ImmersiveNav({ onClick, variant = "rail", gamingEnabled = false }: { onClick?: () => void; variant?: "rail" | "drawer"; gamingEnabled?: boolean }) {
  const pathname = usePathname();
  const drawer = variant === "drawer";

  return (
    <nav className={cn("flex flex-col", drawer ? "gap-1" : "gap-3")} aria-label="Navegação principal">
      {immersiveNav.filter((item) => !item.gaming || gamingEnabled).map((item) => {
        const Icon = item.icon;
        const active = pathname === item.href || pathname.startsWith(`${item.href}/`);
        return (
          <Link
            key={item.href}
            href={item.href}
            onClick={onClick}
            className={cn(
              "group border transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#31C8CE]",
              drawer
                ? "flex min-h-12 items-center gap-3 rounded-2xl px-4 text-sm"
                : "flex min-h-[76px] flex-col items-center justify-center gap-2 rounded-[20px] px-2 text-xs",
              active
                ? "border-[#31C8CE]/55 bg-[#00A5BD]/16 text-white shadow-[0_0_34px_rgba(49,200,206,0.16)]"
                : "border-transparent text-slate-400 hover:border-white/10 hover:bg-white/[0.04] hover:text-white"
            )}
          >
            <Icon className={cn("size-6 transition", active ? "text-white" : "text-slate-400 group-hover:text-[#31C8CE]")} />
            <span className={cn(drawer ? "font-medium" : "leading-none")}>{item.label}</span>
          </Link>
        );
      })}
    </nav>
  );
}

export function AppShell({ children, seller, gamingEnabled = false }: { children: React.ReactNode; seller: Seller; gamingEnabled?: boolean }) {
  const pathname = usePathname();
  const access = getLeadAccess(seller);
  const initials = seller.name
    .split(" ")
    .slice(0, 2)
    .map((part) => part[0])
    .join("");

  if (/^\/app\/gaming\/missoes\/[^/]+\/jogar$/.test(pathname)) {
    return (
      <SessionSellerProvider seller={seller} gamingEnabled={gamingEnabled}>
        <main className="min-h-screen overflow-x-hidden bg-[#020B14] px-4 sm:px-6">{children}</main>
      </SessionSellerProvider>
    );
  }

  return (
    <div className={cn("academy-company academy-company-mobimedical academy-mobile-app min-h-screen pb-[calc(5.75rem+env(safe-area-inset-bottom))] lg:pb-0")}>
      <aside className="fixed inset-y-3 left-2 z-40 hidden w-[120px] flex-col rounded-[32px] border border-[#31C8CE]/18 bg-[#041321]/78 p-2 shadow-[0_24px_90px_rgba(0,0,0,0.42)] backdrop-blur-2xl lg:flex xl:left-3">
        <div className="flex justify-center pb-4 pt-1">
          <LogoMark />
        </div>
        <div className="min-h-0 flex-1 overflow-hidden">
          <ImmersiveNav gamingEnabled={gamingEnabled} />
        </div>
        {seller.role === "manager" || seller.role === "admin" || seller.role === "root_admin" ? (
          <Button asChild variant="ghost" size="icon-lg" className="mx-auto mb-2 rounded-2xl text-slate-400 hover:text-[#31C8CE]">
            <Link href="/app/admin" aria-label="Admin">
              <Settings2 className="size-5" />
            </Link>
          </Button>
        ) : null}
      </aside>

      <div className="lg:pl-[144px] xl:pl-[160px]">
        <header className="sticky top-0 z-30 border-b border-[#31C8CE]/10 bg-[#06172C]/82 backdrop-blur-2xl">
          <div className="mx-auto flex h-16 max-w-[1580px] items-center gap-3 px-4 sm:px-6 lg:h-[78px] lg:px-8">
            <div className="flex min-w-0 items-center gap-2 lg:hidden">
              <Sheet>
                <SheetTrigger asChild>
                  <Button variant="outline" size="icon" aria-label="Abrir menu" className="size-10 rounded-xl border-[#31C8CE]/20 bg-[#0A2239]/65 text-[#B8C9D3]">
                    <Menu className="size-5" />
                  </Button>
                </SheetTrigger>
                <SheetContent side="left" className="w-[min(88vw,320px)] border-[#31C8CE]/14 bg-[#06172C]">
                  <SheetHeader>
                    <SheetTitle className="flex items-center gap-3">
                      <LogoMark compact />
                      MobiMedical Academy
                    </SheetTitle>
                    <SheetDescription>Saúde digital. Cuidado real.</SheetDescription>
                  </SheetHeader>
                  <div className="px-4 pb-5">
                    <ImmersiveNav variant="drawer" gamingEnabled={gamingEnabled} />
                    {seller.role === "manager" || seller.role === "admin" || seller.role === "root_admin" ? (
                      <Button asChild variant="outline" className="mt-5 w-full rounded-2xl">
                        <Link href="/app/admin">Admin</Link>
                      </Button>
                    ) : null}
                  </div>
                </SheetContent>
              </Sheet>
              <MobileBrand />
            </div>

            <div className="ml-auto flex items-center gap-3">
              <div className="relative hidden w-[min(34vw,380px)] md:block">
                <Search className="pointer-events-none absolute left-4 top-1/2 size-5 -translate-y-1/2 text-slate-400" />
                <Input
                  aria-label="Buscar"
                  placeholder="Buscar algo..."
                  className="h-12 rounded-[18px] border-white/14 bg-white/[0.055] pl-12 pr-14 text-white shadow-[inset_0_1px_0_rgba(255,255,255,0.05)] placeholder:text-slate-500"
                />
                <kbd className="pointer-events-none absolute right-3 top-1/2 hidden -translate-y-1/2 rounded-lg bg-white/[0.06] px-2 py-1 text-xs text-slate-400 lg:block">
                  ⌘ K
                </kbd>
              </div>
              <Badge className="hidden border-[#31C8CE]/25 bg-[#00A5BD]/10 px-2.5 py-1 text-xs text-[#A7F4F5] min-[390px]:inline-flex" variant="outline">
                {access.level.shortTitle}
              </Badge>
              <Button variant="ghost" size="icon" aria-label="Notificações" className="size-10 rounded-xl text-slate-300">
                <Bell className="size-5" />
              </Button>
              <Link
                href="/app/profile"
                className={cn(
                  "flex items-center gap-3 rounded-xl p-1 pr-3 transition hover:bg-white/[0.05]",
                  pathname === "/app/profile" && "bg-white/[0.06]"
                )}
              >
                <Avatar className="size-10 border border-[#31C8CE]/55 md:size-12">
                  <AvatarFallback className="bg-[#00A5BD] text-white">{initials}</AvatarFallback>
                </Avatar>
                <span className="hidden leading-tight md:block">
                  <span className="block text-sm font-semibold text-white">{seller.name}</span>
                  <span className="block text-xs text-slate-400">MobiMedical</span>
                </span>
              </Link>
            </div>
          </div>
        </header>

        <main className="mx-auto max-w-[1580px] px-4 pb-6 sm:px-6 lg:px-8">
          <SessionSellerProvider seller={seller} gamingEnabled={gamingEnabled}>{children}</SessionSellerProvider>
        </main>
      </div>

      <nav className="fixed inset-x-0 bottom-0 z-40 border-t border-[#31C8CE]/14 bg-[#06172C]/95 px-2 pb-[calc(0.5rem+env(safe-area-inset-bottom))] pt-2 shadow-[0_-12px_36px_rgba(0,0,0,0.18)] backdrop-blur-2xl lg:hidden" aria-label="Navegação principal mobile">
        <div className="grid min-h-16 grid-cols-5 gap-1">
          {mobileNav.map((item) => {
            const Icon = item.icon;
            const active = pathname === item.href || pathname.startsWith(`${item.href}/`);
            const primaryAction = item.href === "/app/simulations";
            return (
              <Link
                key={item.href}
                href={item.href}
                className={cn(
                  "relative flex min-h-14 flex-col items-center justify-center gap-1 rounded-2xl text-[11px] font-medium transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#31C8CE]",
                  primaryAction && "-mt-5 pt-0",
                  active && !primaryAction ? "bg-[#00A5BD]/16 text-[#A7F4F5]" : !primaryAction ? "text-slate-400 hover:text-slate-200" : "text-[#A7F4F5]"
                )}
              >
                {primaryAction ? (
                  <span className={cn("grid size-12 place-items-center rounded-[18px] border shadow-[0_10px_28px_rgba(0,165,189,0.28)]", active ? "border-[#65D9DC]/70 bg-[#00A5BD] text-white" : "border-[#31C8CE]/45 bg-[#0A6E85] text-white")}>
                    <Icon className="size-5" />
                  </span>
                ) : <Icon className="size-5" />}
                {item.label}
              </Link>
            );
          })}
        </div>
      </nav>
    </div>
  );
}
