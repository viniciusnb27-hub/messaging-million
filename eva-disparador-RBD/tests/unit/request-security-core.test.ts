import { describe, expect, it } from "vitest";
import {
  browserOriginAllowList,
  isAllowedBrowserOrigin,
  isRecentTimestamp,
  safeError,
  sanitizeLogContext,
} from "../../supabase/functions/_shared/request-security-core";

describe("request-security core", () => {
  it("allows only the exact first-party CRM and patient origins alongside configured origins", () => {
    const allowList = browserOriginAllowList("https://app.eva.example");

    expect(isAllowedBrowserOrigin("https://app.eva.example", allowList)).toBe(true);
    expect(isAllowedBrowserOrigin("https://crm.yattatecnologia.com", allowList)).toBe(true);
    expect(isAllowedBrowserOrigin("https://app.mobimedical.com.br", allowList)).toBe(true);
    expect(isAllowedBrowserOrigin("https://agenda.app.mobimedical.com.br", allowList)).toBe(false);
    expect(
      isAllowedBrowserOrigin("https://app.mobimedical.com.br.attacker.example", allowList),
    ).toBe(false);
    expect(isAllowedBrowserOrigin("https://attacker.example", allowList)).toBe(false);
  });

  it("allows only configured browser origins and local development", () => {
    expect(
      isAllowedBrowserOrigin(
        "https://app.eva.example",
        "https://app.eva.example,https://staging.eva.example",
      ),
    ).toBe(true);
    expect(isAllowedBrowserOrigin("https://attacker.example", "https://app.eva.example")).toBe(
      false,
    );
    expect(isAllowedBrowserOrigin("http://localhost:5173", "")).toBe(true);
    expect(isAllowedBrowserOrigin("http://75.119.151.19:4500", "")).toBe(false);
    expect(isAllowedBrowserOrigin("http://75.119.151.19:4501", "")).toBe(false);
  });

  it("[HIGH_RISK:webhook_signature_timestamp_replay_dedupe] rejects stale or malformed webhook timestamps", () => {
    const now = 1_700_000_000_000;
    expect(isRecentTimestamp("1700000000", now)).toBe(true);
    expect(isRecentTimestamp("1699999000", now)).toBe(false);
    expect(isRecentTimestamp("not-a-timestamp", now)).toBe(false);
  });

  it("[HIGH_RISK:secrets_only_secret_store_never_query_string] redacts secrets and personal data from structured logs", () => {
    expect(
      sanitizeLogContext({
        device_id: "device-1",
        api_token: "secret",
        phone: "5511",
        raw: { body: "x" },
      }),
    ).toEqual({
      device_id: "device-1",
      api_token: "[redacted]",
      phone: "[redacted]",
      raw: "[omitted]",
    });
  });

  it("does not expose unexpected error details", () => {
    expect(safeError(new Error("provider token leaked"))).toEqual({
      code: "internal_error",
      message: "Ocorreu um erro interno.",
    });
  });
});
