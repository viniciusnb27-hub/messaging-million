import { expect, test } from "./network-guard";

test("confirms an unsubscribe without exposing a recipient identity", async ({
  page,
}, testInfo) => {
  await page.goto("/email-preferences?status=unsubscribed");

  await expect(page.getByRole("heading", { name: "Preferência atualizada" })).toBeVisible();
  await expect(page.getByText(/não receberá mais mensagens de marketing/i)).toBeVisible();
  await expect(page.locator("body")).not.toContainText(/@/);

  const hasHorizontalOverflow = await page.evaluate(
    () => document.documentElement.scrollWidth > document.documentElement.clientWidth,
  );
  expect(hasHorizontalOverflow).toBe(false);

  await page.screenshot({ path: testInfo.outputPath("email-preferences.png"), fullPage: true });
});
