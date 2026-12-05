import { describe, expect, it } from "vitest";
import {
  buildAuthUrl,
  buildRegularHours,
  buildSpecialHours,
  buildStoreLink,
  GoogleBusinessError,
  mapGoogleReviews,
  nationalHolidays,
  pushProfile,
  type Fetcher,
  type SyncTarget,
} from "../../supabase/functions/_shared/google-business";

const baseTarget: SyncTarget = {
  restaurant_id: "r",
  slug: "loja-x",
  google_account_name: "accounts/1",
  google_location_name: "locations/2",
  phone: "+5511999998888",
  sync_hours: true,
  sync_phone: true,
  sync_menu_link: true,
  sync_order_link: true,
  hours: [{ day_of_week: 1, is_closed: false, opens_at: "11:00", closes_at: "23:00" }],
  special_days: [{ day: "2026-12-25", closed: true, opens_at: null, closes_at: null }],
};

describe("google-business link", () => {
  it("monta o link de pedido por loja com UTM de origem google", () => {
    const url = new URL(buildStoreLink("pizzaria-boa", "order"));
    expect(url.origin + url.pathname).toBe(
      "https://pedidos.yattatecnologia.com/store/pizzaria-boa",
    );
    expect(url.searchParams.get("utm_source")).toBe("google");
    expect(url.searchParams.get("utm_campaign")).toBe("order_with_google");
    expect(new URL(buildStoreLink("pizzaria-boa", "menu")).searchParams.get("utm_campaign")).toBe(
      "google_menu",
    );
  });

  it("recusa slug fora do formato", () => {
    expect(() => buildStoreLink("../x?y", "order")).toThrow(GoogleBusinessError);
  });
});

describe("google-business horário", () => {
  it("converte horário semanal e pula dia fechado", () => {
    const { periods } = buildRegularHours([
      { day_of_week: 0, is_closed: true, opens_at: null, closes_at: null },
      { day_of_week: 1, is_closed: false, opens_at: "11:00", closes_at: "23:00" },
    ]);
    expect(periods).toEqual([
      {
        openDay: "MONDAY",
        openTime: { hours: 11, minutes: 0 },
        closeDay: "MONDAY",
        closeTime: { hours: 23, minutes: 0 },
      },
    ]);
  });

  it("vira o dia de fechamento quando passa da meia-noite", () => {
    const { periods } = buildRegularHours([
      { day_of_week: 6, is_closed: false, opens_at: "18:00", closes_at: "02:00" },
    ]);
    expect(periods[0].openDay).toBe("SATURDAY");
    expect(periods[0].closeDay).toBe("SUNDAY");
  });

  it("feriado fechado e dia com horário próprio", () => {
    const { specialHourPeriods } = buildSpecialHours([
      { day: "2026-12-25", closed: true, opens_at: null, closes_at: null },
      { day: "2026-12-31", closed: false, opens_at: "10:00", closes_at: "18:00" },
    ]);
    expect(specialHourPeriods[0]).toEqual({
      startDate: { year: 2026, month: 12, day: 25 },
      endDate: { year: 2026, month: 12, day: 25 },
      closed: true,
    });
    expect(specialHourPeriods[1].closed).toBe(false);
    expect(specialHourPeriods[1].openTime).toEqual({ hours: 10, minutes: 0 });
  });

  it("calcula feriados nacionais de 2026 (Páscoa em 5 de abril)", () => {
    const days = Object.fromEntries(nationalHolidays(2026).map((h) => [h.label, h.day]));
    expect(days["Sexta-feira Santa"]).toBe("2026-04-03");
    expect(days["Corpus Christi"]).toBe("2026-06-04");
    expect(days["Natal"]).toBe("2026-12-25");
  });
});

describe("google-business avaliações", () => {
  it("mapeia estrelas e resposta; descarta item sem id", () => {
    const rows = mapGoogleReviews({
      reviews: [
        {
          reviewId: "abc",
          reviewer: { displayName: "Ana" },
          starRating: "FOUR",
          comment: "Bom",
          createTime: "2026-11-01T10:00:00Z",
          reviewReply: { comment: "Valeu", updateTime: "2026-11-02T10:00:00Z" },
        },
        { starRating: "FIVE", createTime: "2026-11-01T10:00:00Z" },
      ],
    });
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ external_review_id: "abc", rating: 4, reply_text: "Valeu" });
  });

  it("resposta sem lista vira vazio", () => {
    expect(mapGoogleReviews({})).toEqual([]);
  });
});

describe("google-business OAuth e envio", () => {
  it("pede acesso offline e leva o state, sem o secret", () => {
    const url = new URL(
      buildAuthUrl(
        { clientId: "cid", clientSecret: "segredo-x", redirectUri: "https://x/cb" },
        "s".repeat(64),
      ),
    );
    expect(url.searchParams.get("access_type")).toBe("offline");
    expect(url.searchParams.get("state")).toBe("s".repeat(64));
    expect(url.toString()).not.toContain("segredo-x");
  });

  it("sincroniza horário, telefone, cardápio e botão de pedido", async () => {
    const calls: { method: string; url: string; body: unknown }[] = [];
    const fetcher: Fetcher = async (url, init) => {
      calls.push({
        method: String(init.method),
        url,
        body: init.body ? JSON.parse(String(init.body)) : null,
      });
      return new Response(JSON.stringify(init.method === "GET" ? { placeActionLinks: [] } : {}), {
        status: 200,
      });
    };
    await pushProfile(fetcher, "tok", baseTarget);
    expect(calls[0].url).toContain("locations/2?updateMask=regularHours,specialHours,phoneNumbers");
    expect(calls.some((c) => c.url.includes("attributes/url_menu"))).toBe(true);
    const created = calls.find((c) => c.method === "POST");
    expect(created?.body).toMatchObject({ placeActionType: "FOOD_ORDERING", isPreferred: true });
    expect(JSON.stringify(created?.body)).toContain("utm_source=google");
  });

  it("não chama o Google quando tudo está desligado", async () => {
    const fetcher: Fetcher = async () => {
      throw new Error("não deveria chamar");
    };
    await pushProfile(fetcher, "tok", {
      ...baseTarget,
      sync_hours: false,
      sync_phone: false,
      sync_menu_link: false,
      sync_order_link: false,
    });
  });

  it("403 do Google vira código fixo", async () => {
    const fetcher: Fetcher = async () => new Response("{}", { status: 403 });
    await expect(
      pushProfile(fetcher, "tok", {
        ...baseTarget,
        sync_hours: false,
        sync_menu_link: false,
        sync_order_link: false,
      }),
    ).rejects.toThrow("google_forbidden");
  });
});
