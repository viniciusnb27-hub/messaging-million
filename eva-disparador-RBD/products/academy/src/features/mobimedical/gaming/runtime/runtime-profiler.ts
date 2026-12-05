type ProfilerNow = () => number;

export type RuntimeProfilerSnapshot = {
  framesSampled: number;
  averageFrameMs: number;
  slowestFrameMs: number;
  estimatedFps: number;
  counters: Record<string, number>;
  spans: Record<string, { count: number; averageDurationMs: number; maxDurationMs: number; lastDurationMs: number }>;
};

type SpanMetrics = {
  count: number;
  totalDurationMs: number;
  maxDurationMs: number;
  lastDurationMs: number;
};

function defaultNow() {
  if (typeof performance !== "undefined" && typeof performance.now === "function") {
    return performance.now();
  }
  return Date.now();
}

function roundMetric(value: number) {
  return Math.round(value * 100) / 100;
}

export class RuntimeProfiler {
  private readonly now: ProfilerNow;
  private frameCount = 0;
  private totalFrameMs = 0;
  private slowestFrameMs = 0;
  private readonly counters = new Map<string, number>();
  private readonly spanStarts = new Map<string, number>();
  private readonly spanMetrics = new Map<string, SpanMetrics>();

  constructor(now: ProfilerNow = defaultNow) {
    this.now = now;
  }

  beginSpan(name: string) {
    const startedAt = this.now();
    this.spanStarts.set(name, startedAt);
    return startedAt;
  }

  endSpan(name: string) {
    const startedAt = this.spanStarts.get(name);
    if (startedAt === undefined) return 0;
    this.spanStarts.delete(name);
    return this.recordDuration(name, this.now() - startedAt);
  }

  recordDuration(name: string, durationMs: number) {
    const safeDuration = Math.max(0, durationMs);
    const current = this.spanMetrics.get(name) ?? {
      count: 0,
      totalDurationMs: 0,
      maxDurationMs: 0,
      lastDurationMs: 0,
    };
    current.count += 1;
    current.totalDurationMs += safeDuration;
    current.maxDurationMs = Math.max(current.maxDurationMs, safeDuration);
    current.lastDurationMs = safeDuration;
    this.spanMetrics.set(name, current);
    return safeDuration;
  }

  recordFrame(deltaMs: number) {
    const safeDelta = Math.max(0, deltaMs);
    this.frameCount += 1;
    this.totalFrameMs += safeDelta;
    this.slowestFrameMs = Math.max(this.slowestFrameMs, safeDelta);
    return safeDelta;
  }

  incrementCounter(name: string, amount = 1) {
    this.counters.set(name, (this.counters.get(name) ?? 0) + amount);
    return this.counters.get(name) ?? 0;
  }

  reset() {
    this.frameCount = 0;
    this.totalFrameMs = 0;
    this.slowestFrameMs = 0;
    this.counters.clear();
    this.spanStarts.clear();
    this.spanMetrics.clear();
  }

  snapshot(): RuntimeProfilerSnapshot {
    const spans: RuntimeProfilerSnapshot["spans"] = {};
    for (const [name, metrics] of this.spanMetrics) {
      spans[name] = {
        count: metrics.count,
        averageDurationMs: roundMetric(metrics.totalDurationMs / metrics.count),
        maxDurationMs: roundMetric(metrics.maxDurationMs),
        lastDurationMs: roundMetric(metrics.lastDurationMs),
      };
    }

    return {
      framesSampled: this.frameCount,
      averageFrameMs: roundMetric(this.frameCount === 0 ? 0 : this.totalFrameMs / this.frameCount),
      slowestFrameMs: roundMetric(this.slowestFrameMs),
      estimatedFps: roundMetric(this.totalFrameMs === 0 ? 0 : (this.frameCount * 1000) / this.totalFrameMs),
      counters: Object.fromEntries(this.counters),
      spans,
    };
  }
}
