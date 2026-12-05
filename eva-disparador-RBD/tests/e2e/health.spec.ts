import { expect, test } from "./network-guard";

test("reports a non-cacheable health status", async ({ request }) => {
  const response = await request.get("/healthz");

  expect(response.ok()).toBe(true);
  expect(response.headers()["cache-control"]).toContain("no-store");
  await expect(response.json()).resolves.toEqual({ status: "ok" });
});
