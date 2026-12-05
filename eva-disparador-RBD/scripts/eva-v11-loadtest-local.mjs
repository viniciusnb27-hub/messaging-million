import { createFakeProvider } from "../workers/eva-queue/src/providers/fake-provider.ts";

const sizes = (process.env.EVA_LOADTEST_SIZES || "1000,5000,25000,50000,100000,250000")
  .split(",")
  .map((value) => Number(value.trim()))
  .filter((value) => Number.isInteger(value) && value > 0);

const concurrency = Math.max(1, Number(process.env.EVA_LOADTEST_CONCURRENCY || 500));
const mode = process.env.EVA_FAKE_PROVIDER_MODE || "success";
const provider = createFakeProvider({ mode, latencyMs: 0 });

async function run(size) {
  let confirmed = 0;
  let rejected = 0;
  let unknown = 0;
  const started = performance.now();

  for (let offset = 0; offset < size; offset += concurrency) {
    const count = Math.min(concurrency, size - offset);
    const results = await Promise.all(
      Array.from({ length: count }, (_, index) => {
        const sequence = offset + index + 1;
        return provider.sendText({ sequence, destinationRef: `lead-${sequence}` });
      }),
    );
    for (const result of results) {
      if (result.outcome === "confirmed") confirmed += 1;
      else if (result.outcome === "unknown") unknown += 1;
      else rejected += 1;
    }
  }

  const elapsedMs = performance.now() - started;
  const jobsPerSecond = size / Math.max(elapsedMs / 1000, 0.001);
  return {
    size,
    mode,
    concurrency,
    elapsedMs: Math.round(elapsedMs),
    jobsPerSecond: Number(jobsPerSecond.toFixed(2)),
    confirmed,
    rejected,
    unknown,
    invariant: confirmed + rejected + unknown === size,
  };
}

console.log("EVA V11 synthetic local load test — fake provider only");
for (const size of sizes) {
  const result = await run(size);
  console.log(JSON.stringify(result));
  if (!result.invariant) process.exit(2);
}
