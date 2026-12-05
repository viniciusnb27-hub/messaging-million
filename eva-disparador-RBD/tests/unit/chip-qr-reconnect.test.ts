import { describe, expect, it } from "vitest";
import {
  needsReconnect,
  qrImageSrc,
  qrRefreshMs,
  reconnectDeviceFromSearch,
  reconnectStage,
} from "@/lib/eva/chip-qr-reconnect";

describe("reconexão de chip por QR", () => {
  it("accepts data URIs and raw base64, rejects anything else", () => {
    expect(qrImageSrc("data:image/png;base64,AAAA")).toBe("data:image/png;base64,AAAA");
    expect(qrImageSrc("iVBORw0KGgo=")).toBe("data:image/png;base64,iVBORw0KGgo=");
    expect(qrImageSrc("  ")).toBeNull();
    expect(qrImageSrc(null)).toBeNull();
    expect(qrImageSrc("javascript:alert(1)")).toBeNull();
    expect(qrImageSrc("https://evil.example/qr.png")).toBeNull();
  });

  it("refreshes the QR before it expires", () => {
    expect(qrRefreshMs("uazapi")).toBe(40_000);
    expect(qrRefreshMs("evolution")).toBe(30_000);
  });

  it("moves from requesting to scan to connected", () => {
    expect(reconnectStage({ status: "connecting", qr: null, failed: false })).toBe("requesting");
    expect(
      reconnectStage({ status: "connecting", qr: "data:image/png;base64,AA", failed: false }),
    ).toBe("scan");
    expect(reconnectStage({ status: "connected", qr: null, failed: true })).toBe("connected");
    expect(reconnectStage({ status: "disconnected", qr: null, failed: true })).toBe("error");
  });

  it("opens straight from the campaign link only for a valid id", () => {
    const id = "e8241000-0000-4000-8000-000000000021";
    expect(reconnectDeviceFromSearch(`?reconectar=${id}`)).toBe(id);
    expect(reconnectDeviceFromSearch("?reconectar=../../etc")).toBeNull();
    expect(reconnectDeviceFromSearch("")).toBeNull();
  });

  it("offers the QR on every chip that is not connected", () => {
    expect(needsReconnect("disconnected")).toBe(true);
    expect(needsReconnect("error")).toBe(true);
    expect(needsReconnect("connected")).toBe(false);
  });
});
