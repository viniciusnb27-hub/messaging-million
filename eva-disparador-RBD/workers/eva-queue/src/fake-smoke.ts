import { createFakeProvider } from "./providers/fake-provider";

if (process.env.OUTBOUND_MESSAGES_ENABLED === "true") {
  throw new Error("fake_smoke_refuses_external_effects");
}

const provider = createFakeProvider({ mode: "success" });
const health = await provider.health();
if (health.status !== "connected") throw new Error("fake_provider_not_ready");

const assignments = Array.from({ length: 12 }, (_, index) => ({
  sequence: index + 1,
  seller: index % 2 === 0 ? "seller-a" : "seller-b",
  destinationRef: `synthetic-${String(index + 1).padStart(2, "0")}`,
}));

const results = await Promise.all(
  assignments.map(async (assignment) => ({
    ...assignment,
    result: await provider.sendText({
      sequence: assignment.sequence,
      destinationRef: assignment.destinationRef,
    }),
  })),
);

if (results.some(({ result }) => !result.confirmed || !result.messageId)) {
  throw new Error("fake_delivery_not_confirmed");
}

const uniqueMessages = new Set(results.map(({ result }) => result.messageId));
if (uniqueMessages.size !== results.length) throw new Error("fake_delivery_duplicate");

const distribution = Object.fromEntries(
  ["seller-a", "seller-b"].map((seller) => [
    seller,
    results.filter((item) => item.seller === seller).length,
  ]),
);

if (distribution["seller-a"] !== 6 || distribution["seller-b"] !== 6) {
  throw new Error("fake_distribution_unbalanced");
}

console.log(
  JSON.stringify({
    event: "eva_queue_fake_smoke_passed",
    provider: "fake",
    externalEffects: false,
    total: results.length,
    uniqueMessages: uniqueMessages.size,
    distribution,
  }),
);
