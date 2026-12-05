import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";

function capitalize(word: string): string {
  return word ? word.charAt(0).toUpperCase() + word.slice(1) : "";
}

/** Primeiro nome do perfil; sem nome, cai para o começo do e-mail, capitalizado. */
export function sellerFirstName(
  profileName: string | null | undefined,
  email: string | null | undefined,
): string {
  const fromName = (profileName ?? "").trim().split(/\s+/)[0] ?? "";
  if (fromName) return capitalize(fromName);
  const fromEmail = (email ?? "").split("@")[0]?.split(/[._-]/)[0] ?? "";
  return capitalize(fromEmail.trim());
}

/** Lê `profiles.name` do usuário logado (a saudação do Hoje). */
export function useSellerFirstName(
  userId: string | null | undefined,
  email: string | null | undefined,
): string {
  const profile = useQuery({
    queryKey: ["vender-seller-profile-name", userId],
    enabled: Boolean(userId),
    staleTime: 5 * 60_000,
    retry: false,
    queryFn: async () => {
      const { data } = await supabase
        .from("profiles")
        .select("name")
        .eq("id", userId as string)
        .maybeSingle();
      return (data?.name as string | null | undefined) ?? null;
    },
  });
  return sellerFirstName(profile.data, email);
}
