import { expect, test } from "./network-guard";

test("renders an expiring shared report without individual contact data", async ({
  page,
}, testInfo) => {
  await page.addInitScript(
    (responseBody) => {
      const nativeFetch = window.fetch.bind(window);
      window.fetch = (input, init) => {
        const url =
          typeof input === "string" ? input : input instanceof Request ? input.url : input.url;
        return url.includes("/functions/v1/report-share")
          ? Promise.resolve(
              new Response(JSON.stringify(responseBody), {
                headers: { "content-type": "application/json" },
              }),
            )
          : nativeFetch(input, init);
      };
    },
    {
      snapshot: {
        channel: "whatsapp",
        generated_at: "2026-07-14T12:00:00.000Z",
        summary: { prospected: 16, replies: 4, reply_rate: 25, clinic_accounts: 1 },
        by_geography: [{ ddd: "41", state: "PR", macro_region: "sul", prospected: 16, replies: 4 }],
      },
    },
  );

  await page.goto(`/reports/shared/${"a".repeat(64)}`);

  await expect(page.getByRole("heading", { name: "Resumo de WhatsApp" })).toBeVisible();
  await expect(page.getByText("Apenas dados agregados")).toBeVisible();
  await expect(page.getByText(/sem contatos individuais/i)).toBeVisible();
  await expect(page.locator("body")).not.toContainText("@example");
  await expect(page.locator("body")).not.toContainText("5541");
  await page.screenshot({ path: testInfo.outputPath("shared-report.png"), fullPage: true });
});
