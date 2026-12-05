// @vitest-environment jsdom
import { afterEach, describe, expect, it } from "vitest";
import {
  EVA_PATIENT_HOST,
  EVA_PATIENT_HOST_META,
  configuredPatientHost,
  isEvaPatientHost,
} from "@/lib/patient-host";

const HOMOLOG_HOST = "paciente-homolog.yattatecnologia.com";

function setMeta(content: string) {
  const meta = document.createElement("meta");
  meta.name = EVA_PATIENT_HOST_META;
  meta.content = content;
  document.head.append(meta);
}

afterEach(() => {
  document.head.innerHTML = "";
});

describe("patient host in the browser bundle", () => {
  it("uses the host SSR wrote into the page", () => {
    setMeta(HOMOLOG_HOST);
    expect(configuredPatientHost()).toBe(HOMOLOG_HOST);
    expect(isEvaPatientHost(HOMOLOG_HOST)).toBe(true);
    expect(isEvaPatientHost(EVA_PATIENT_HOST)).toBe(false);
  });

  it("falls back to production without the tag or with a wildcard", () => {
    expect(configuredPatientHost()).toBe(EVA_PATIENT_HOST);
    setMeta("*.yattatecnologia.com");
    expect(configuredPatientHost()).toBe(EVA_PATIENT_HOST);
    expect(isEvaPatientHost("x.yattatecnologia.com")).toBe(false);
  });
});
