import { expect, test } from "./network-guard";

const protectedV11Routes = [
  "/seller",
  "/gestao",
  "/financeiro/dre",
  "/franquia",
  "/juridico/licitacoes",
];

for (const v11Route of protectedV11Routes) {
  test(`keeps the requested V11 route away from the legacy portal: ${v11Route}`, async ({
    page,
  }) => {
    const portalRequests: string[] = [];
    page.on("request", (request) => {
      const url = request.url();
      if (url.includes("www.yattatecnologia.com") || url.includes("/gestor-usuarios")) {
        portalRequests.push(url);
      }
    });

    await page.goto(v11Route);

    // These are protected EVA workspaces. An anonymous visitor must remain
    // inside EVA and retain the intended destination for the Supabase login.
    await expect(page).toHaveURL(
      new RegExp(`/login\\?next=${encodeURIComponent(v11Route).replace(/\//g, "%2F")}$`),
    );
    await expect(page.getByRole("heading", { name: "Entrar na EVA" })).toBeVisible();
    expect(portalRequests).toEqual([]);
  });
}
