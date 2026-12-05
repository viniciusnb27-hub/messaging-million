import * as React from "react";
import { ThemeContext } from "@/hooks/useTheme";

export const THEME_STORAGE_KEY = "eva-theme-v3";
type ThemeMode = "dark" | "light";

function readStoredTheme(): ThemeMode | null {
  try {
    const stored = window.localStorage.getItem(THEME_STORAGE_KEY);
    return stored === "dark" || stored === "light" ? stored : null;
  } catch {
    return null;
  }
}

function systemTheme(): ThemeMode {
  return window.matchMedia?.("(prefers-color-scheme: dark)").matches ? "dark" : "light";
}

export function ThemeProvider({ children }: { children: React.ReactNode }) {
  const [theme, setThemeState] = React.useState<ThemeMode>("light");
  // Escolha explícita (chave eva-theme-v3) vence; sem escolha, segue o sistema.
  const explicitRef = React.useRef<ThemeMode | null>(null);

  const setTheme = React.useCallback((nextTheme: ThemeMode) => {
    explicitRef.current = nextTheme;
    try {
      window.localStorage.setItem(THEME_STORAGE_KEY, nextTheme);
    } catch {
      /* storage indisponível: vale só nesta sessão */
    }
    setThemeState(nextTheme);
  }, []);

  React.useEffect(() => {
    explicitRef.current = readStoredTheme();
    setThemeState(explicitRef.current ?? systemTheme());
    const media = window.matchMedia?.("(prefers-color-scheme: dark)");
    if (!media) return;
    const onChange = () => {
      if (!explicitRef.current) setThemeState(systemTheme());
    };
    media.addEventListener("change", onChange);
    return () => media.removeEventListener("change", onChange);
  }, []);

  React.useEffect(() => {
    const root = window.document.documentElement;
    root.classList.remove("dark", "light");
    root.classList.add(theme);
    root.style.colorScheme = theme;
  }, [theme]);

  return <ThemeContext.Provider value={{ theme, setTheme }}>{children}</ThemeContext.Provider>;
}
