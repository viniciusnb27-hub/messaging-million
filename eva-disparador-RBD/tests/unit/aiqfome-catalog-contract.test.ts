import { describe, expect, it } from "vitest";
import {
  assertAiqfomeSyncEnabled,
  parseAiqfomeCityDirectory,
  parseAiqfomeStoreSnapshot,
  parseAiqfomeStoreUrlsFromCityPage,
  reconcileAiqfomeStoreSnapshot,
} from "../../supabase/functions/_shared/aiqfome-catalog";

describe("Aiqfome public catalog contract", () => {
  const city = {
    sourceKey: "paranavai-pr",
    displayName: "Paranavaí",
    sourceUrl: "https://aiqfome.com/restaurantes/paranavai-PR",
  };

  it("maps only explicit public city records and normalizes their source URLs", () => {
    const cities = parseAiqfomeCityDirectory(`
      <script>window.cidades = [{"id":"guarapuava-pr","nome":"Guarapuava","url":"/cidade/guarapuava-pr"}]</script>
      <a href="/cidade/guarapuava-pr">Guarapuava</a>
      <a href="https://example.test/cidade/ignored">Ignored</a>
    `);
    expect(cities).toEqual([
      {
        sourceKey: "guarapuava-pr",
        displayName: "Guarapuava",
        sourceUrl: "https://aiqfome.com/cidade/guarapuava-pr",
      },
    ]);
  });

  it("rejects credentials, ports and lookalike catalog paths from the public source", () => {
    const cities = parseAiqfomeCityDirectory(`
      <a href="https://user:pass@aiqfome.com/cidade/guarapuava">Ignore</a>
      <a href="https://aiqfome.com:8443/cidade/guarapuava">Ignore</a>
      <a href="https://aiqfome.com/search?city=guarapuava">Ignore</a>
    `);
    expect(cities).toEqual([]);
  });

  it("keeps an observed open or closed state as a timestamped source fact", () => {
    const snapshot = parseAiqfomeStoreSnapshot({
      html: '<script>var restaurantenovo = {"id":129512,"nome":"San Diego Burger","slug":"san-diego-burger","cidade":{"slug":"paranavai"},"status":"Fechado"}</script>',
      city,
      sourceUrl: "https://aiqfome.com/PR/paranavai/san-diego-burger",
      observedAt: "2026-09-05T12:34:56-03:00",
    });
    expect(snapshot).toMatchObject({
      sourceStoreId: "129512",
      displayName: "San Diego Burger",
      sourceStatus: "CLOSED",
      city,
      rawStatus: "Fechado",
    });
    expect(snapshot?.observedAt).toBe("2026-09-05T15:34:56.000Z");
  });

  it("rejects a store URL unless its state/city/store path agrees with structured source identity", () => {
    const input = {
      city,
      observedAt: "2026-09-05T12:34:56-03:00",
      html: '<script>var restaurantenovo = {"id":129512,"nome":"San Diego Burger","slug":"san-diego-burger","cidade":{"slug":"paranavai"}}</script>',
    };
    expect(
      parseAiqfomeStoreSnapshot({
        ...input,
        sourceUrl: "https://aiqfome.com/PR/paranavai/other-store",
      }),
    ).toBeNull();
    expect(
      parseAiqfomeStoreSnapshot({
        ...input,
        sourceUrl: "https://aiqfome.com/PR/outra-cidade/san-diego-burger",
      }),
    ).toBeNull();
    expect(
      parseAiqfomeStoreSnapshot({
        ...input,
        sourceUrl: "https://aiqfome.com/restaurante/san-diego-burger/129512",
      }),
    ).toBeNull();
  });

  it("accepts only Aiqfome restaurant URLs published by a city page", () => {
    expect(
      parseAiqfomeStoreUrlsFromCityPage(
        '<a href="/PR/paranavai/san-diego-burger">San Diego</a><a href="https://other.test/restaurante/x">Ignored</a>',
        city.sourceUrl,
      ),
    ).toEqual(["https://aiqfome.com/PR/paranavai/san-diego-burger"]);
  });

  it("fails closed before source traffic until both future activation gates are present", () => {
    expect(() => assertAiqfomeSyncEnabled({})).toThrow("aiqfome_catalog_sync_disabled");
    expect(() => assertAiqfomeSyncEnabled({ AIQFOME_CATALOG_SYNC_ENABLED: "true" })).toThrow(
      "aiqfome_catalog_clinic_gate_unacknowledged",
    );
    expect(() =>
      assertAiqfomeSyncEnabled({
        AIQFOME_CATALOG_SYNC_ENABLED: "true",
        AIQFOME_CATALOG_SYNC_ACK: "CLINIC_FINALIZED",
      }),
    ).not.toThrow();
  });

  it.each([
    ["indisponível", "CLOSED"],
    ["indisponivel", "CLOSED"],
    ["disponível", "OPEN"],
    ["não disponível", "UNKNOWN"],
    ["reopening soon", "UNKNOWN"],
  ])("classifies exact status %s safely", (status, expected) => {
    const snapshot = parseAiqfomeStoreSnapshot({
      html: `<script>var restaurantenovo = ${JSON.stringify({ id: 42, nome: "Test", slug: "test-store", cidade: { slug: "paranavai" }, status })}</script>`,
      city,
      sourceUrl: "https://aiqfome.com/PR/paranavai/test-store",
      observedAt: "2026-09-07T00:00:00Z",
    });
    expect(snapshot?.sourceStatus).toBe(expected);
  });

  it("rejects nonnumeric IDs and contradictory authoritative identities even with one exact match", () => {
    const snapshot = {
      sourceStoreId: "42",
      displayName: "Test",
      sourceUrl: "https://aiqfome.com/PR/paranavai/test-store",
      sourceStatus: "CLOSED" as const,
      observedAt: "2026-09-07T00:00:00Z",
      city,
      rawStatus: "Fechado",
    };
    const exact = {
      leadId: "base_1",
      baseRevision: "r1",
      aiqfomeLink: {
        sourceStoreId: "42",
        citySourceKey: city.sourceKey,
        sourceUrl: snapshot.sourceUrl,
      },
    };
    for (const conflict of [
      { ...exact.aiqfomeLink, citySourceKey: "outra-pr" },
      { ...exact.aiqfomeLink, sourceUrl: "https://aiqfome.com/PR/paranavai/renamed" },
    ]) {
      expect(
        reconcileAiqfomeStoreSnapshot(snapshot, [
          exact,
          { ...exact, leadId: "base_2", aiqfomeLink: conflict },
        ]),
      ).toMatchObject({ outcome: "REVIEW_REQUIRED", reason: "source_identity_conflict" });
    }
    expect(reconcileAiqfomeStoreSnapshot({ ...snapshot, sourceStoreId: "abc" }, [])).toEqual({
      outcome: "REJECTED",
      reason: "invalid_snapshot",
    });
    expect(
      reconcileAiqfomeStoreSnapshot({ ...snapshot, sourceUrl: `${snapshot.sourceUrl}#fragment` }, [
        exact,
      ]),
    ).toEqual({ outcome: "REJECTED", reason: "invalid_snapshot" });
  });

  it("emits an append-only version only for a pre-established exact source link", () => {
    const snapshot = parseAiqfomeStoreSnapshot({
      html: '<script>var restaurantenovo = {"id":129512,"nome":"San Diego Burger","slug":"san-diego-burger","cidade":{"slug":"paranavai"},"status":"Aberto"}</script>',
      city,
      sourceUrl: "https://aiqfome.com/PR/paranavai/san-diego-burger",
      observedAt: "2026-09-06T12:34:56-03:00",
    });
    expect(snapshot).not.toBeNull();
    expect(
      reconcileAiqfomeStoreSnapshot(snapshot!, [
        {
          leadId: "lead_42",
          baseRevision: "base-revision-9",
          aiqfomeLink: {
            sourceStoreId: "129512",
            citySourceKey: "paranavai-pr",
            sourceUrl: "https://aiqfome.com/PR/paranavai/san-diego-burger",
          },
        },
      ]),
    ).toEqual({
      outcome: "APPEND_ENRICHMENT_VERSION",
      leadId: "lead_42",
      baseRevision: "base-revision-9",
      enrichment: {
        kind: "aiqfome_store_observation_v1",
        versionKey: "aiqfome:paranavai-pr:129512:2026-09-06T15:34:56.000Z",
        source: {
          provider: "AIQFOME",
          sourceStoreId: "129512",
          citySourceKey: "paranavai-pr",
          sourceUrl: "https://aiqfome.com/PR/paranavai/san-diego-burger",
          observedAt: "2026-09-06T15:34:56.000Z",
        },
        attributes: {
          displayName: "San Diego Burger",
          sourceStatus: "OPEN",
          rawStatus: "Aberto",
        },
        externalEffects: false,
      },
    });
  });

  it("does not infer a base match from a name, city, or an absent source link", () => {
    const snapshot = parseAiqfomeStoreSnapshot({
      html: '<script>var restaurantenovo = {"id":129512,"nome":"San Diego Burger","slug":"san-diego-burger","cidade":{"slug":"paranavai"},"status":"Aberto"}</script>',
      city,
      sourceUrl: "https://aiqfome.com/PR/paranavai/san-diego-burger",
      observedAt: "2026-09-06T12:34:56-03:00",
    });
    expect(snapshot).not.toBeNull();
    expect(
      reconcileAiqfomeStoreSnapshot(snapshot!, [
        { leadId: "lead_named_like_store", baseRevision: "base-revision-9" },
      ]),
    ).toEqual({ outcome: "NO_MATCH", reason: "source_link_missing" });
  });

  it("requires review for duplicate, changed, or malformed established links", () => {
    const snapshot = parseAiqfomeStoreSnapshot({
      html: '<script>var restaurantenovo = {"id":129512,"nome":"San Diego Burger","slug":"san-diego-burger","cidade":{"slug":"paranavai"},"status":"Fechado"}</script>',
      city,
      sourceUrl: "https://aiqfome.com/PR/paranavai/san-diego-burger",
      observedAt: "2026-09-06T12:34:56-03:00",
    });
    expect(snapshot).not.toBeNull();
    const validLink = {
      sourceStoreId: "129512",
      citySourceKey: "paranavai-pr",
      sourceUrl: "https://aiqfome.com/PR/paranavai/san-diego-burger",
    };
    expect(
      reconcileAiqfomeStoreSnapshot(snapshot!, [
        { leadId: "lead_a", baseRevision: "r1", aiqfomeLink: validLink },
        { leadId: "lead_b", baseRevision: "r2", aiqfomeLink: validLink },
      ]),
    ).toEqual({
      outcome: "REVIEW_REQUIRED",
      reason: "multiple_authoritative_links",
      leadIds: ["lead_a", "lead_b"],
    });
    expect(
      reconcileAiqfomeStoreSnapshot(snapshot!, [
        {
          leadId: "lead_a",
          baseRevision: "r1",
          aiqfomeLink: {
            ...validLink,
            sourceUrl: "https://aiqfome.com/PR/paranavai/renamed",
          },
        },
      ]),
    ).toEqual({
      outcome: "REVIEW_REQUIRED",
      reason: "source_url_changed",
      leadIds: ["lead_a"],
    });
    expect(
      reconcileAiqfomeStoreSnapshot(snapshot!, [
        {
          leadId: "lead_a",
          baseRevision: "r1",
          aiqfomeLink: {
            ...validLink,
            sourceUrl: "https://other.example/PR/paranavai/san-diego-burger",
          },
        },
      ]),
    ).toEqual({
      outcome: "REVIEW_REQUIRED",
      reason: "malformed_base_link",
      leadIds: ["lead_a"],
    });
    expect(
      reconcileAiqfomeStoreSnapshot(snapshot!, [
        {
          leadId: "lead_a",
          baseRevision: "r1",
          aiqfomeLink: { ...validLink, sourceUrl: "https://aiqfome.com/cidade/paranavai-pr" },
        },
      ]),
    ).toEqual({
      outcome: "REVIEW_REQUIRED",
      reason: "malformed_base_link",
      leadIds: ["lead_a"],
    });
  });
});
