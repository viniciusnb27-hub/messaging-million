import AxeBuilder from "@axe-core/playwright";
import { expect, test, type Page } from "./network-guard";

// WCAG 2.1 A/AA (axe) and a clean console on the anonymous entry screens.
// Authenticated workspaces redirect here first, so these are the screens every
// visitor loads before anything else.
const publicRoutes: Array<{ path: string; ready: (page: Page) => Promise<void> }> = [
  {
    path: "/login",
    ready: (page) => expect(page.getByLabel("Senha")).toBeEnabled(),
  },
  {
    path: "/seller",
    ready: (page) => expect(page.getByRole("heading", { name: "Entrar na EVA" })).toBeVisible(),
  },
  {
    path: "/reset-password",
    ready: (page) => expect(page.locator("main, form").first()).toBeVisible(),
  },
  {
    path: "/email-preferences?status=unsubscribed",
    ready: (page) =>
      expect(page.getByRole("heading", { name: "Preferência atualizada" })).toBeVisible(),
  },
  {
    path: "/entrada-clinica",
    ready: (page) => expect(page.locator("h1").first()).toBeVisible(),
  },
];

function collectConsoleErrors(page: Page) {
  const errors: string[] = [];
  page.on("console", (message) => {
    if (message.type() === "error") errors.push(message.text());
  });
  page.on("pageerror", (error) => errors.push(`pageerror: ${error.message}`));
  return errors;
}

for (const route of publicRoutes) {
  test(`meets WCAG 2.1 AA without console errors: ${route.path}`, async ({ page }) => {
    const consoleErrors = collectConsoleErrors(page);

    await page.goto(route.path);
    await route.ready(page);
    await page.waitForLoadState("networkidle");

    const { violations } = await new AxeBuilder({ page })
      .withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa"])
      .analyze();
    const summary = violations.map((violation) => ({
      id: violation.id,
      impact: violation.impact,
      nodes: violation.nodes.map((node) => ({
        target: node.target.join(" "),
        // e.g. the measured colors and ratio for color-contrast.
        detail: node.any[0]?.message ?? node.failureSummary,
      })),
    }));

    expect(summary).toEqual([]);
    expect(consoleErrors).toEqual([]);
  });
}
