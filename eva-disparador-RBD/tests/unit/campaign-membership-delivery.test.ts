import { hasActiveCampaignMembership } from "../../supabase/functions/_shared/optout.ts";
import { describe, expect, it, vi } from "vitest";

function membershipClient(row: unknown, error: unknown = null) {
  const maybeSingle = vi.fn().mockResolvedValue({ data: row, error });
  const active = vi.fn().mockReturnValue({ maybeSingle });
  const user = vi.fn().mockReturnValue({ eq: active });
  const empresa = vi.fn().mockReturnValue({ eq: user });
  const select = vi.fn().mockReturnValue({ eq: empresa });
  const from = vi.fn().mockReturnValue({ select });
  return { from, empresa, user, active, maybeSingle };
}

describe("campaign membership provider gate", () => {
  it("denies a revoked member using the real query chain before a provider sink", async () => {
    const client = membershipClient(null);
    await expect(hasActiveCampaignMembership(client as never, "empresa-1", "user-1")).resolves.toBe(
      false,
    );
    expect(client.from).toHaveBeenCalledWith("crm_empresa_members");
    expect(client.empresa).toHaveBeenCalledWith("empresa_id", "empresa-1");
    expect(client.user).toHaveBeenCalledWith("user_id", "user-1");
    expect(client.active).toHaveBeenCalledWith("active", true);
  });
});
